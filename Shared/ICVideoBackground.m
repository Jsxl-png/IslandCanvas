// SPDX-License-Identifier: MIT
#import "ICVideoBackground.h"
#import "ICVideoBudget.h"
#import "ICDecorations.h"
#import "ICShared.h"
#import <CoreFoundation/CoreFoundation.h>
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
#import <dispatch/dispatch.h>
#import <pthread.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>
#import <string.h>
#import <dirent.h>


NSString * const ICVideoBackgroundDomain = @"com.jsxl.islandcanvas.videobackground";
NSString * const ICVideoBackgroundChangedNotification = @"com.jsxl.islandcanvas.videobackground.changed";
static const NSUInteger ICVBMaxBytes = 60u * 1024u * 1024u;
static const uint64_t ICVBMaxImagePixels = 8294400u;
static const NSUInteger ICVBMaxGIFFrames = 40u;
static const uint64_t ICVBMaxGIFFramePixels = 2560000u;
static const uint64_t ICVBMaxGIFFullPixels = 10000000u;
static pthread_mutex_t ICVBSettingsLock = PTHREAD_MUTEX_INITIALIZER;

static dispatch_queue_t ICVBQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("com.jsxl.islandcanvas.videobackground.io", DISPATCH_QUEUE_SERIAL); });
    return q;
}
static NSError *ICVBError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:ICVideoBackgroundDomain code:code userInfo:@{NSLocalizedDescriptionKey:message}];
}
NSDictionary<NSString *, id> *ICVideoBackgroundDefaults(void) {
    return @{@"enabled":@NO, @"selectedID":@"", @"selectedSharedID":@"", @"sharedSelectedID":@"",
        @"mainSelectedID":@"", @"compactSelectedID":@"", @"expandedSelectedID":@"", @"selectedSideID":@"", @"lockScreenSelectedID":@"", @"controlCenterSelectedID":@"",
        @"sideEnabled":@NO, @"sharedBackground":@YES, @"shareBackground":@YES, @"opacity":@1.0,
        @"compactEnabled":@YES, @"expandedEnabled":@YES, @"fitMode":@0,
        @"hideWhenLocked":@YES, @"hideBlackPill":@YES,
        @"mainEnabled":@YES, @"notificationEnabled":@NO, @"lockScreenEnabled":@NO, @"controlCenterEnabled":@NO,
        @"glassEnabled":@NO, @"loopEnabled":@YES, @"diagnosticLogging":@NO,
        @"triggerMode":@0, @"selectedApps":@[]};
}
// Deliberately plain C so identifier grammar and byte bounds can be exercised
// directly by the storage contract test on hosts without Foundation.
static int ICVBValidBundleIDBytes(const unsigned char *s, size_t n) {
    if (!s || n < 3 || n > 255) return 0;
    size_t labelLength = 0;
    unsigned int labels = 0;
    unsigned char previous = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = s[i];
        if (c == '.') {
            if (!labelLength || previous == '-') return 0;
            labels++;
            labelLength = 0;
            previous = c;
            continue;
        }
        int alphanumeric = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
        if (!alphanumeric && c != '-') return 0;
        if (!labelLength && c == '-') return 0;
        if (++labelLength > 63) return 0;
        previous = c;
    }
    return labels > 0 && labelLength > 0 && previous != '-';
}
static int ICVBKnownScope(long long scope) { return scope >= 0 && scope <= 6; }
static int ICVBShouldUseLegacyMainSelection(int mainSelectionPresent) { return !mainSelectionPresent; }
static const char *ICVBChildFolderForScope(long long scope) {
    switch (scope) {
        case 0: case 4: return "";
        case 1: return "Compact";
        case 2: return "Expanded";
        case 3: return "Side";
        case 5: return "LockScreen";
        case 6: return "ControlCenter";
        default: return NULL;
    }
}
static int ICVBBytesEqual(const char *left, const char *right) {
    return left && right && strcmp(left,right) == 0;
}
enum {
    ICVBDeleteMainSelection = 0,
    ICVBDeleteSelectedSharedID = 1,
    ICVBDeleteSharedSelectedID = 2,
    ICVBDeleteSelectedID = 3,
    ICVBDeleteCompactSelection = 4,
    ICVBDeleteExpandedSelection = 5,
    ICVBDeleteSideSelection = 6,
    ICVBDeleteLockScreenSelection = 7,
    ICVBDeleteControlCenterSelection = 8,
    ICVBDeletePlanCount = 9
};
static void ICVBDeletedSelectionPlan(long long scope, const char *identifier,
    int mainPresent, const char *mainID,
    int selectedSharedPresent, const char *selectedSharedID,
    int sharedSelectedPresent, const char *sharedSelectedID,
    int selectedIDPresent, const char *selectedID,
    const char *compactID, const char *expandedID, const char *sideID,
    const char *lockScreenID, const char *controlCenterID, unsigned char *clear) {
    if (!clear) return;
    memset(clear,0,ICVBDeletePlanCount);
    if (!ICVBKnownScope(scope) || !identifier) return;
    if (scope == 0 || scope == 4) {
        const char *legacyID = selectedSharedPresent ? selectedSharedID :
            (sharedSelectedPresent ? sharedSelectedID : (selectedIDPresent ? selectedID : NULL));
        clear[ICVBDeleteMainSelection] = mainPresent ? ICVBBytesEqual(mainID,identifier) :
            ICVBBytesEqual(legacyID,identifier);
        clear[ICVBDeleteSelectedSharedID] = ICVBBytesEqual(selectedSharedID,identifier);
        clear[ICVBDeleteSharedSelectedID] = ICVBBytesEqual(sharedSelectedID,identifier);
        clear[ICVBDeleteSelectedID] = ICVBBytesEqual(selectedID,identifier);
    } else if (scope == 1) {
        clear[ICVBDeleteCompactSelection] = ICVBBytesEqual(compactID,identifier);
    } else if (scope == 2) {
        clear[ICVBDeleteExpandedSelection] = ICVBBytesEqual(expandedID,identifier);
    } else if (scope == 3) {
        clear[ICVBDeleteSideSelection] = ICVBBytesEqual(sideID,identifier);
    } else if (scope == 5) {
        clear[ICVBDeleteLockScreenSelection] = ICVBBytesEqual(lockScreenID,identifier);
    } else if (scope == 6) {
        clear[ICVBDeleteControlCenterSelection] = ICVBBytesEqual(controlCenterID,identifier);
    }
}
static int ICVBIntegerWithinRange(int isNumber, int isBoolean, int isFloating,
    double value, int minimum, int maximum, int *result) {
    if (!isNumber || isBoolean || isFloating || !isfinite(value) ||
        value < minimum || value > maximum || value != floor(value)) return 0;
    if (result) *result = (int)value;
    return 1;
}
static int ICVBLegacyFitModeNumber(int isNumber, int isBoolean, double value, int *result) {
    // Beta18/20's own writer stored @(double) for this retired UI option.
    // Accept only its exact 0/1 representation on read, never arbitrary floats.
    if (!isNumber || isBoolean || !isfinite(value) || (value != 0.0 && value != 1.0)) return 0;
    if (result) *result = (int)value;
    return 1;
}
static int ICVBValidSwitchNumber(int isNumber, int isBoolean, int isFloating, double value) {
    return (isBoolean || (isNumber && !isFloating)) && isfinite(value) &&
        (value == 0.0 || value == 1.0);
}
static BOOL ICVBValidSelectedApps(id raw) {
    if (![raw isKindOfClass:NSArray.class] || [raw count] > 128) return NO;
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:[raw count]];
    for (id item in (NSArray *)raw) {
        if (![item isKindOfClass:NSString.class] || [(NSString *)item length] > 255) return NO;
        NSData *ascii = [(NSString *)item dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
        if (!ascii || !ICVBValidBundleIDBytes(ascii.bytes, ascii.length)) return NO;
        if ([seen containsObject:item]) return NO;
        [seen addObject:item];
    }
    return YES;
}
static BOOL ICVBStrictInteger(id value, NSInteger minimum, NSInteger maximum, NSInteger *result) {
    if (![value isKindOfClass:NSNumber.class]) return NO;
    CFTypeID type = CFGetTypeID((__bridge CFTypeRef)value);
    BOOL isNumber = type == CFNumberGetTypeID();
    BOOL isBoolean = type == CFBooleanGetTypeID();
    BOOL isFloating = isNumber && CFNumberIsFloatType((__bridge CFNumberRef)value);
    int integer = 0;
    if (!ICVBIntegerWithinRange(isNumber,isBoolean,isFloating,[value doubleValue],
        (int)minimum,(int)maximum,&integer)) return NO;
    if (result) *result = integer;
    return YES;
}
static BOOL ICVBStrictSwitch(id value, BOOL *result) {
    if (![value isKindOfClass:NSNumber.class]) return NO;
    CFTypeID type = CFGetTypeID((__bridge CFTypeRef)value);
    BOOL isBoolean = type == CFBooleanGetTypeID();
    BOOL isNumber = type == CFNumberGetTypeID();
    BOOL isFloating = isNumber && CFNumberIsFloatType((__bridge CFNumberRef)value);
    double number = [value doubleValue];
    if (!ICVBValidSwitchNumber(isNumber,isBoolean,isFloating,number)) return NO;
    if (result) *result = (number != 0.0);
    return YES;
}
static NSSet *ICVBSettingKeys(void) {
    static NSSet *keys; static dispatch_once_t once;
    dispatch_once(&once, ^{ keys = [NSSet setWithArray:@[@"enabled",@"selectedID",@"selectedSharedID",@"sharedSelectedID",
        @"compactSelectedID",@"expandedSelectedID",@"selectedSideID",@"mainSelectedID",@"lockScreenSelectedID",@"controlCenterSelectedID",@"controlCenterEnabled",@"sideEnabled",
        @"sharedBackground",@"shareBackground",@"opacity",@"compactEnabled",@"expandedEnabled",@"fitMode",
        @"hideWhenLocked",@"hideBlackPill",@"hideNotificationBackground",@"mainEnabled",@"notificationEnabled",
        @"lockScreenEnabled",@"glassEnabled",@"loopEnabled",@"diagnosticLogging",@"triggerMode",@"selectedApps"]]; });
    return keys;
}
static NSString *ICVBCanonicalID(id raw, BOOL emptyAllowed) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSString *s = raw;
    if (!s.length && emptyAllowed) return @"";
    NSUUID *u = s.length == 36 ? [[NSUUID alloc] initWithUUIDString:s] : nil;
    return u && [u.UUIDString isEqualToString:s] ? s : nil;
}
static NSDictionary *ICVBNormalize(NSDictionary *raw) {
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *defaults = ICVideoBackgroundDefaults();
    NSMutableDictionary *result = [defaults mutableCopy];
    for (NSString *key in @[@"enabled",@"compactEnabled",@"expandedEnabled",@"sideEnabled",@"hideWhenLocked",
        @"hideBlackPill",@"mainEnabled",@"notificationEnabled",@"lockScreenEnabled",@"controlCenterEnabled",@"glassEnabled",
        @"loopEnabled",@"diagnosticLogging"]) {
        id value = raw[key]; if (value) {
            BOOL enabled = NO;
            if (!ICVBStrictSwitch(value,&enabled)) return nil;
            result[key] = @(enabled);
        }
    }
    // Validate even shadowed aliases: precedence is not a schema bypass.
    for (NSString *key in @[@"sharedBackground",@"shareBackground"]) {
        if (raw[key] && !ICVBStrictSwitch(raw[key],NULL)) return nil;
    }
    for (NSString *key in @[@"selectedSharedID",@"sharedSelectedID",@"selectedID"]) {
        if (raw[key] && !ICVBCanonicalID(raw[key],YES)) return nil;
    }
    id sharing = raw[@"sharedBackground"] ?: raw[@"shareBackground"];
    if (sharing) {
        BOOL enabled = NO;
        if (!ICVBStrictSwitch(sharing,&enabled)) return nil;
        result[@"sharedBackground"] = @(enabled);
    }
    result[@"shareBackground"] = result[@"sharedBackground"];
    for (NSString *key in @[@"compactSelectedID",@"expandedSelectedID",@"selectedSideID",@"mainSelectedID",@"lockScreenSelectedID",@"controlCenterSelectedID"]) {
        id value = raw[key]; if (value) { NSString *uuid = ICVBCanonicalID(value,YES); if (!uuid) return nil; result[key] = uuid; }
    }
    id selectedShared = raw[@"selectedSharedID"] ?: raw[@"sharedSelectedID"] ?: raw[@"selectedID"];
    if (selectedShared) { NSString *uuid = ICVBCanonicalID(selectedShared,YES); if (!uuid) return nil; result[@"selectedSharedID"] = uuid; }
    result[@"sharedSelectedID"] = result[@"selectedSharedID"];
    result[@"selectedID"] = result[@"selectedSharedID"];
    if (ICVBShouldUseLegacyMainSelection(raw[@"mainSelectedID"] != nil)) result[@"mainSelectedID"] = result[@"selectedSharedID"];
    id selectedApps = raw[@"selectedApps"];
    if (selectedApps) {
        if (!ICVBValidSelectedApps(selectedApps)) return nil;
        result[@"selectedApps"] = [selectedApps copy];
    }
    id triggerMode = raw[@"triggerMode"];
    if (triggerMode) {
        NSInteger mode = 0;
        if (!ICVBStrictInteger(triggerMode,0,2,&mode)) return nil;
        result[@"triggerMode"] = @(mode);
    }
    id opacity = raw[@"opacity"];
    if (opacity) {
        if (![opacity isKindOfClass:NSNumber.class] || !isfinite([opacity doubleValue])) return nil;
        result[@"opacity"] = @(fmin(1,fmax(0,[opacity doubleValue])));
    }
    id fit = raw[@"fitMode"];
    if (fit) {
        if (![fit isKindOfClass:NSNumber.class]) return nil;
        CFTypeID type = CFGetTypeID((__bridge CFTypeRef)fit);
        int mode = 0;
        if (!ICVBLegacyFitModeNumber(type == CFNumberGetTypeID(),type == CFBooleanGetTypeID(),
            [fit doubleValue],&mode)) return nil;
        result[@"fitMode"] = @(mode);
    }
    result[@"selectedID"] = result[@"sharedSelectedID"];
    return [result copy];
}
static BOOL ICVBAllowedActor(void) { return ICDecorationsCanAccessSource(); }
static BOOL ICVBSync(void) {
    return CFPreferencesSynchronize((__bridge CFStringRef)ICVideoBackgroundDomain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
}
// Keep the CF control flow plain C so the actual sync/copy/type/ownership
// branches can run against host test doubles, not a reimplemented model.
static CFDictionaryRef ICVBCopyRawPreferences(CFStringRef domain, CFArrayRef keys, int *failure) {
    if (failure) *failure = 0;
    if (!CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)) {
        if (failure) *failure = 4;
        return NULL;
    }
    CFDictionaryRef copied = CFPreferencesCopyMultiple(NULL,domain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (!copied) {
        // A schema-only retry must not turn a failed whole-domain read into a
        // partial snapshot. Enumerate and copy every stored key, including
        // unknown keys needed to preserve raw transaction/rollback evidence.
        if (!keys || CFArrayGetCount(keys) == 0) {
            if (failure) *failure = 3;
            return NULL;
        }
        CFArrayRef listed = CFPreferencesCopyKeyList(domain,
            kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
        if (listed && CFGetTypeID(listed) != CFArrayGetTypeID()) {
            CFRelease(listed);
            if (failure) *failure = 3;
            return NULL;
        }
        CFIndex count = listed ? CFArrayGetCount(listed) : 0;
        copied = CFPreferencesCopyMultiple(count ? listed : keys,domain,
            kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
        int complete = copied && CFGetTypeID(copied) == CFDictionaryGetTypeID() &&
            CFDictionaryGetCount(copied) == count;
        for (CFIndex index = 0; complete && index < count; ++index) {
            CFTypeRef key = CFArrayGetValueAtIndex(listed,index);
            complete = key && CFGetTypeID(key) == CFStringGetTypeID() &&
                CFDictionaryContainsKey(copied,key);
        }
        if (listed) CFRelease(listed);
        // Re-enumerate: additions/removals or a partial explicit-key copy are
        // not proof of an empty domain. Retry later instead of using defaults.
        CFArrayRef confirmed = complete ? CFPreferencesCopyKeyList(domain,
            kCFPreferencesCurrentUser,kCFPreferencesAnyHost) : NULL;
        if (complete) {
            complete = (!confirmed && count == 0) ||
                (confirmed && CFGetTypeID(confirmed) == CFArrayGetTypeID() &&
                 CFArrayGetCount(confirmed) == count);
            for (CFIndex index = 0; complete && index < count; ++index) {
                CFTypeRef key = CFArrayGetValueAtIndex(confirmed,index);
                complete = key && CFGetTypeID(key) == CFStringGetTypeID() &&
                    CFDictionaryContainsKey(copied,key);
            }
        }
        if (complete && !confirmed && count == 0) {
            // NULL key lists alone cannot distinguish empty from unreadable.
            // Require a successfully copied application list that positively
            // excludes this domain before accepting the schema-only empty copy.
            CFArrayRef domains = CFPreferencesCopyApplicationList(
                kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
            complete = domains && CFGetTypeID(domains) == CFArrayGetTypeID();
            for (CFIndex index = 0; complete && index < CFArrayGetCount(domains); ++index) {
                CFTypeRef item = CFArrayGetValueAtIndex(domains,index);
                complete = item && CFGetTypeID(item) == CFStringGetTypeID() && !CFEqual(item,domain);
            }
            if (domains) CFRelease(domains);
        }
        if (confirmed) CFRelease(confirmed);
        if (!complete) {
            if (copied) CFRelease(copied);
            if (failure) *failure = 3;
            return NULL;
        }
    }
    if (!copied) {
        if (failure) *failure = 3;
        return NULL;
    }
    if (CFGetTypeID(copied) != CFDictionaryGetTypeID()) {
        CFRelease(copied);
        if (failure) *failure = 3;
        return NULL;
    }
    return copied;
}
static NSDictionary *ICVBReadRawLockedWithError(NSError **error) {
    // Include the obsolete key so a failed explicit edit can restore its raw
    // value too. Reads never delete it, material selections or unknown keys.
    NSArray *keys = [[ICVBSettingKeys() allObjects] arrayByAddingObject:@"speed"];
    int failure = 0;
    CFDictionaryRef copied = ICVBCopyRawPreferences((__bridge CFStringRef)ICVideoBackgroundDomain,
        (__bridge CFArrayRef)keys,&failure);
    if (!copied) {
        if (error) *error = ICVBError(failure,failure == 4 ?
            @"视频背景配置同步失败，暂不可读取；没有清除或覆盖原配置。" :
            @"视频背景配置复制失败或格式异常；没有清除或覆盖原配置。");
        return nil;
    }
    return CFBridgingRelease(copied);
}
static NSDictionary *ICVBReadRawLocked(void) {
    return ICVBReadRawLockedWithError(NULL);
}
// Caller holds ICVBSettingsLock across read, commit and any rollback. A failed
// synchronize may leave dirty values in the process cache; restore only touched
// raw keys so a later successful read cannot silently commit the failed edit.
static BOOL ICVBApplySettingsLocked(NSDictionary *raw, NSDictionary *changes, NSArray *remove) {
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes,(__bridge CFArrayRef)remove,
        (__bridge CFStringRef)ICVideoBackgroundDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (ICVBSync()) return YES;
    NSMutableSet *touched = [NSMutableSet setWithArray:changes.allKeys];
    [touched addObjectsFromArray:remove];
    NSMutableDictionary *restore = [NSMutableDictionary dictionary];
    NSMutableArray *absent = [NSMutableArray array];
    for (NSString *key in touched) {
        if (raw[key]) restore[key] = raw[key]; else [absent addObject:key];
    }
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)restore,(__bridge CFArrayRef)absent,
        (__bridge CFStringRef)ICVideoBackgroundDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    (void)ICVBSync(); // Best effort disk rollback; never claim the failed edit succeeded.
    return NO;
}
static NSDictionary *ICVBReadLocked(NSError **error) {
    NSDictionary *raw = ICVBReadRawLockedWithError(error);
    if (!raw) return nil;
    NSDictionary *normal = ICVBNormalize(raw);
    if (!normal) {
        if (error) *error = ICVBError(2,@"视频背景已保存配置中存在不兼容的字段类型、数值或素材标识；原配置未更改。");
        return nil;
    }
    // Reads are side-effect free; unsupported raw keys are ignored and legacy
    // speed is removed only by a later explicit write.
    return normal;
}
NSDictionary *ICVideoBackgroundReadSettingsWithError(NSError **error) {
    if (error) *error = nil;
    if (NSThread.isMainThread || !ICVBAllowedActor()) {
        if (error) *error = ICVBError(1,@"视频背景配置仅允许 mobile 身份的系统设置与 SpringBoard 在后台读取；当前访问检查未通过。");
        return nil;
    }
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *settings = ICVBReadLocked(error);
    pthread_mutex_unlock(&ICVBSettingsLock);
    return settings;
}
NSDictionary *ICVideoBackgroundReadSettings(void) {
    return ICVideoBackgroundReadSettingsWithError(NULL);
}
BOOL ICVideoBackgroundWriteSettings(NSDictionary *patch, NSError **error) {
    if (error) *error = nil;
    if (NSThread.isMainThread || !ICVBAllowedActor()) {
        if (error) *error = ICVBError(1,@"视频背景设置仅允许 mobile 身份的 Preferences/SpringBoard 在后台读写。"); return NO;
    }
    if (![patch isKindOfClass:NSDictionary.class]) { if(error)*error=ICVBError(2,@"设置补丁类型无效。"); return NO; }
    for (id key in patch) if (![key isKindOfClass:NSString.class] ||
        (![ICVBSettingKeys() containsObject:key] && ![key isEqual:@"speed"])) {
        if(error)*error=ICVBError(2,@"配置字段、UUID 或值类型无效。"); return NO;
    }
    // New edits still obey the current strict integer schema; only reads of
    // the legacy writer's exact real 0/1 fitMode representation are adapted.
    if (patch[@"fitMode"] && !ICVBStrictInteger(patch[@"fitMode"],0,1,NULL)) {
        if (error) *error = ICVBError(2,@"新设置的 fitMode 必须是 0 或 1 的整数；原配置未更改。");
        return NO;
    }
    NSDictionary *valid = ICVBNormalize(patch);
    if (!valid) { if(error)*error=ICVBError(2,@"配置字段、UUID 或值类型无效。"); return NO; }
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (NSString *key in patch) {
        // Legacy beta20 values are accepted on input but are not persisted; in
        // particular, never pass an absent normalized value (or NSNull) on.
        if ([key isEqual:@"speed"] || [key isEqual:@"hideNotificationBackground"]) continue;
        if ([key isEqual:@"selectedID"] || [key isEqual:@"sharedSelectedID"])
            changes[@"selectedSharedID"] = valid[@"selectedSharedID"];
        else if ([key isEqual:@"shareBackground"])
            changes[@"sharedBackground"] = valid[@"sharedBackground"];
        else if (valid[key]) changes[key] = valid[key];
    }
    if (!changes.count) return YES;
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *currentRaw = ICVBReadRawLocked();
    NSDictionary *current = currentRaw ? ICVBNormalize(currentRaw) : nil;
    if (!current) { pthread_mutex_unlock(&ICVBSettingsLock); if(error)*error=ICVBError(3,@"无法读取现有配置；已取消以避免覆盖。"); return NO; }
    BOOL different = NO;
    for (NSString *key in changes) {
        // Persist explicit choices (including empty/default values) against raw
        // storage, not a default or legacy-alias projection. This also migrates a
        // legacy alias without treating the missing canonical key as a no-op.
        if (![currentRaw[key] isEqual:changes[key]]) { different = YES; break; }
    }
    if (!different) { pthread_mutex_unlock(&ICVBSettingsLock); return YES; }
    BOOL ok = ICVBApplySettingsLocked(currentRaw,changes,@[@"speed"]);
    pthread_mutex_unlock(&ICVBSettingsLock);
    if (!ok) { if(error)*error=ICVBError(4,@"视频背景配置同步失败。"); return NO; }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICVideoBackgroundChangedNotification,NULL,NULL,true);
    return YES;
}
static const char *ICVBRawStringBytes(NSDictionary *raw, NSString *key) {
    id value = raw[key];
    return [value isKindOfClass:NSString.class] ? [(NSString *)value UTF8String] : NULL;
}
static BOOL ICVBClearSelectionForDeletedMaterial(ICVideoBackgroundLibraryScope scope,
    NSString *identifier, NSError **error) {
    if (!ICVBKnownScope(scope) || !ICVBCanonicalID(identifier,NO)) return NO;
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *raw = ICVBReadRawLocked();
    if (!raw) {
        pthread_mutex_unlock(&ICVBSettingsLock);
        if (error) *error = ICVBError(25,@"文件已删除，但无法读取选择设置；重新选择不会影响其他设置。");
        return NO;
    }
    unsigned char clear[ICVBDeletePlanCount] = {0};
    ICVBDeletedSelectionPlan((long long)scope,identifier.UTF8String,
        raw[@"mainSelectedID"] != nil,ICVBRawStringBytes(raw,@"mainSelectedID"),
        raw[@"selectedSharedID"] != nil,ICVBRawStringBytes(raw,@"selectedSharedID"),
        raw[@"sharedSelectedID"] != nil,ICVBRawStringBytes(raw,@"sharedSelectedID"),
        raw[@"selectedID"] != nil,ICVBRawStringBytes(raw,@"selectedID"),
        ICVBRawStringBytes(raw,@"compactSelectedID"),ICVBRawStringBytes(raw,@"expandedSelectedID"),
        ICVBRawStringBytes(raw,@"selectedSideID"),ICVBRawStringBytes(raw,@"lockScreenSelectedID"),
        ICVBRawStringBytes(raw,@"controlCenterSelectedID"),clear);
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    NSMutableArray *remove = [NSMutableArray array];
    if (clear[ICVBDeleteMainSelection]) changes[@"mainSelectedID"] = @"";
    if (clear[ICVBDeleteSelectedSharedID]) changes[@"selectedSharedID"] = @"";
    if (clear[ICVBDeleteSharedSelectedID]) [remove addObject:@"sharedSelectedID"];
    if (clear[ICVBDeleteSelectedID]) [remove addObject:@"selectedID"];
    if (clear[ICVBDeleteCompactSelection]) changes[@"compactSelectedID"] = @"";
    if (clear[ICVBDeleteExpandedSelection]) changes[@"expandedSelectedID"] = @"";
    if (clear[ICVBDeleteSideSelection]) changes[@"selectedSideID"] = @"";
    if (clear[ICVBDeleteLockScreenSelection]) changes[@"lockScreenSelectedID"] = @"";
    if (clear[ICVBDeleteControlCenterSelection]) changes[@"controlCenterSelectedID"] = @"";
    if (!changes.count && !remove.count) {
        pthread_mutex_unlock(&ICVBSettingsLock);
        return YES;
    }
    BOOL ok = ICVBApplySettingsLocked(raw,changes,remove);
    pthread_mutex_unlock(&ICVBSettingsLock);
    if (!ok) {
        if (error) *error = ICVBError(25,@"文件已删除，但当前选择未能清除；重新选择不会影响其他设置。");
        return NO;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICVideoBackgroundChangedNotification,NULL,NULL,true);
    return YES;
}
NSString *ICVideoBackgroundIndependentSelectionKeyForScope(ICVideoBackgroundLibraryScope scope) {
    switch (scope) {
        case ICVideoBackgroundLibraryScopeMain: return @"mainSelectedID";
        case ICVideoBackgroundLibraryScopeCompact: return @"compactSelectedID";
        case ICVideoBackgroundLibraryScopeExpanded: return @"expandedSelectedID";
        case ICVideoBackgroundLibraryScopeSide: return @"selectedSideID";
        case ICVideoBackgroundLibraryScopeLockScreen: return @"lockScreenSelectedID";
        case ICVideoBackgroundLibraryScopeControlCenter: return @"controlCenterSelectedID";
        default: return @"";
    }
}
NSString *ICVideoBackgroundSelectedIDForIndependentScope(NSDictionary<NSString *,id> *settings, ICVideoBackgroundLibraryScope scope) {
    if (![settings isKindOfClass:NSDictionary.class]) return nil;
    NSString *key = ICVideoBackgroundIndependentSelectionKeyForScope(scope);
    if (!key.length) return nil;
    id value = settings[key];
    if (!value && scope == ICVideoBackgroundLibraryScopeMain)
        value = settings[@"selectedSharedID"] ?: settings[@"sharedSelectedID"] ?: settings[@"selectedID"];
    return ICVBCanonicalID(value,YES);
}
NSString *ICVideoBackgroundSelectionKeyForScope(ICVideoBackgroundScope scope, BOOL shared) {
    if (!ICVBKnownScope(scope)) return @"";
    if (scope == ICVideoBackgroundLibraryScopeMain || scope == ICVideoBackgroundLibraryScopeLockScreen ||
        scope == ICVideoBackgroundLibraryScopeControlCenter)
        return ICVideoBackgroundIndependentSelectionKeyForScope(scope);
    if (shared || scope == ICVideoBackgroundLibraryScopeShared) return @"selectedSharedID";
    switch (scope) {
        case ICVideoBackgroundLibraryScopeCompact: return @"compactSelectedID";
        case ICVideoBackgroundLibraryScopeExpanded: return @"expandedSelectedID";
        case ICVideoBackgroundLibraryScopeSide: return @"selectedSideID";
        default: return @"";
    }
}
NSString *ICVideoBackgroundSelectedIDForScope(NSDictionary<NSString *,id> *settings, ICVideoBackgroundScope scope) {
    if (![settings isKindOfClass:NSDictionary.class] || !ICVBKnownScope(scope)) return nil;
    NSString *key = ICVideoBackgroundSelectionKeyForScope(scope,[settings[@"sharedBackground"] boolValue]);
    id value = settings[key];
    if (!value && scope == ICVideoBackgroundLibraryScopeMain)
        value = settings[@"selectedSharedID"] ?: settings[@"sharedSelectedID"] ?: settings[@"selectedID"];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

NSString *ICVideoBackgroundDirectoryPath(void) {
    NSString *root = ICRootDirectoryPath();
    if (![root isEqualToString:@"/var/mobile/Library/IslandCanvas"]) return nil;
    NSString *library = [root stringByDeletingLastPathComponent];
    return [[library stringByAppendingPathComponent:@"Application Support"] stringByAppendingPathComponent:@"IslandCanvas/VideoBackground"];
}
static NSString *ICVBPathForScope(ICVideoBackgroundScope scope) {
    if (!ICVBKnownScope(scope)) return nil;
    NSString *base = ICVideoBackgroundDirectoryPath();
    if (!base) return nil;
    const char *folder = ICVBChildFolderForScope(scope);
    if (!folder) return nil;
    if (!folder[0]) return base;
    return [base stringByAppendingPathComponent:[NSString stringWithUTF8String:folder]];
}
static NSString *ICVBPhysical(NSString *p) { return [p hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:p] : p; }
static int ICVBOpenOwnedChild(int parent, const char *name, BOOL create, BOOL privateMode) {
    int fd = openat(parent,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
    if (fd < 0 && create && errno == ENOENT && (mkdirat(parent,name,0700) == 0 || errno == EEXIST))
        fd = openat(parent,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
    struct stat st;
    if (fd < 0 || fstat(fd,&st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid() ||
        (privateMode && (st.st_mode & 0077))) { if (fd >= 0) close(fd); return -1; }
    return fd;
}
static BOOL ICVBOpenRoot(ICVideoBackgroundScope scope, int *fdOut, NSError **error, BOOL create) {
    NSString *path = ICVideoBackgroundDirectoryPath();
    if (!path || !ICVBAllowedActor() || !ICVBKnownScope(scope)) {
        if(error)*error=ICVBError(5,@"视频背景目录不可访问或当前进程无授权。"); return NO;
    }
    int library = open("/private/var/mobile/Library",O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY);
    struct stat st;
    if (library < 0 || fstat(library,&st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid()) {
        if(library>=0)close(library); if(error)*error=ICVBError(6,@"无法安全打开 mobile Library。"); return NO;
    }
    int support = ICVBOpenOwnedChild(library,"Application Support",create,NO); close(library);
    int island = support < 0 ? -1 : ICVBOpenOwnedChild(support,"IslandCanvas",create,YES);
    if(support>=0)close(support);
    int root = island < 0 ? -1 : ICVBOpenOwnedChild(island,"VideoBackground",create,YES);
    if(island>=0)close(island);
    const char *child = ICVBChildFolderForScope(scope);
    if (root >= 0 && !child) { close(root); root = -1; }
    else if (root >= 0 && child[0]) {
        int scoped = ICVBOpenOwnedChild(root,child,create,YES); close(root); root=scoped;
    }
    if(root<0){if(error)*error=ICVBError(7,@"无法创建或验证 mobile 私有视频目录。");return NO;}
    *fdOut=root; return YES;
}
NSString *ICVideoBackgroundDirectoryPathForScope(ICVideoBackgroundScope scope) {
    int root = -1;
    if (NSThread.isMainThread || !ICVBOpenRoot(scope,&root,NULL,YES)) return nil;
    close(root); return ICVBPathForScope(scope);
}
static BOOL ICVBUUID(NSString *uuid) { return ICVBCanonicalID(uuid,NO)!=nil; }
static BOOL ICVBFileOK(int fd, struct stat *st) {
    return fstat(fd,st)==0 && S_ISREG(st->st_mode) && st->st_nlink == 1 && st->st_uid==geteuid() &&
        st->st_size>0 && (uint64_t)st->st_size<=ICVBMaxBytes;
}
static BOOL ICVBWriteAll(int fd,const uint8_t *bytes,size_t count) {
    while(count){ssize_t n=write(fd,bytes,count);if(n<0&&errno==EINTR)continue;if(n<=0)return NO;bytes+=n;count-=(size_t)n;}return YES;
}
static NSArray *ICVBListLocked(int root) {
    NSMutableArray *items=[NSMutableArray array]; int dupFD=dup(root); if(dupFD<0)return nil;
    DIR *dir=fdopendir(dupFD);if(!dir){close(dupFD);return nil;} struct dirent *entry;
    while((entry=readdir(dir))){
        NSString *name=[NSString stringWithUTF8String:entry->d_name];
        if(!name||name.length<40||name.length>41)continue;
        NSString *ext=name.pathExtension.lowercaseString;
        if(![@[@"png",@"mp4",@"mov",@"m4v",@"gif"] containsObject:ext])continue;
        NSString *uuid=[name substringToIndex:36]; if(!ICVBUUID(uuid))continue;
        int fd=openat(root,name.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
        struct stat st; BOOL ok=fd>=0&&ICVBFileOK(fd,&st); if(fd>=0)close(fd); if(!ok)continue;
        NSString *kind=([@[@"mp4",@"mov",@"m4v"] containsObject:ext])?@"video":([ext isEqual:@"gif"]?@"animated-image":@"image");
        [items addObject:@{@"id":uuid,@"filename":name,@"kind":kind,@"bytes":@(st.st_size)}];
    }
    closedir(dir);[items sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [a[@"id"] compare:b[@"id"]];}];return [items copy];
}
static NSURL *ICVBURLForID(int root,NSString *uuid,NSString *directory) {
    if(!ICVBUUID(uuid)||!directory)return nil;
    // A fixed number of probes, independent of library size. Never enumerate
    // or sort the full library for a thumbnail, host change or validation.
    for (NSString *ext in @[@"mp4",@"mov",@"m4v",@"png",@"gif"]) {
        NSString *name = [uuid stringByAppendingPathExtension:ext];
        int fd = openat(root,name.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
        if (fd < 0) continue;
        struct stat st; BOOL valid = ICVBFileOK(fd,&st) && !(st.st_mode & 0022); close(fd);
        if (valid) return [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:name]];
    }
    return nil;
}
NSArray<NSDictionary<NSString *,id> *> *ICVideoBackgroundListMaterials(ICVideoBackgroundLibraryScope scope) {
    if(NSThread.isMainThread||!ICVBAllowedActor())return nil;
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,NULL,NO))return @[];
    NSArray *items=ICVBListLocked(root);close(root);return items?:@[];
}
NSURL *ICVideoBackgroundMaterialURL(ICVideoBackgroundLibraryScope scope,NSString *identifier) {
    if(NSThread.isMainThread||!ICVBAllowedActor())return nil;
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,NULL,NO))return nil;
    NSURL *url=ICVBURLForID(root,identifier,ICVBPathForScope(scope));close(root);return url;
}

static BOOL ICVBCopyURLToFD(NSURL *url,int output,NSError **error) {
    if(!url.isFileURL){if(error)*error=ICVBError(10,@"请选择本地视频或图片文件。");return NO;}
    BOOL scoped=[url startAccessingSecurityScopedResource]; NSString *path=ICVBPhysical(url.path);
    int input=open(path.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW_ANY);struct stat before,after;
    if(input<0||!ICVBFileOK(input,&before)){if(input>=0)close(input);if(scoped)[url stopAccessingSecurityScopedResource];if(error)*error=ICVBError(11,@"文件非普通文件、含符号链接、为空或超过60 MiB。");return NO;}
    uint8_t buf[65536];NSUInteger total=0;BOOL ok=YES;
    for(;;){ssize_t n=read(input,buf,sizeof(buf));if(n<0&&errno==EINTR)continue;if(n<0){ok=NO;break;}if(!n)break;if((NSUInteger)n>ICVBMaxBytes-total||!ICVBWriteAll(output,buf,(size_t)n)){ok=NO;break;}total+=(NSUInteger)n;}
    if(fstat(input,&after)||before.st_dev!=after.st_dev||before.st_ino!=after.st_ino||before.st_size!=after.st_size||before.st_mtime!=after.st_mtime||total!=(NSUInteger)before.st_size)ok=NO;
    if(ok&&fsync(output)!=0)ok=NO;close(input);if(scoped)[url stopAccessingSecurityScopedResource];
    if(!ok&&error)*error=ICVBError(12,@"复制期间文件变化或暂存写入失败。");return ok;
}
static BOOL ICVBImageBounds(CGImageSourceRef source,BOOL gif,NSError **error) {
    size_t count=CGImageSourceGetCount(source); if(!count){if(error)*error=ICVBError(18,@"图片没有可解码帧。");return NO;}
    if(gif&&(count>ICVBMaxGIFFrames)){if(error)*error=ICVBError(18,@"GIF帧数超过40帧安全上限。");return NO;}
    if(!gif&&count!=1){if(error)*error=ICVBError(18,@"静态图片包含多个帧；仅支持单帧静态图片或受限GIF。");return NO;}
    uint64_t total=0;
    for(size_t i=0;i<count;i++){
        NSDictionary *p=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,i,NULL));
        id wi=p[(id)kCGImagePropertyPixelWidth],hi=p[(id)kCGImagePropertyPixelHeight];
        if(![wi respondsToSelector:@selector(unsignedLongLongValue)]||![hi respondsToSelector:@selector(unsignedLongLongValue)])return NO;
        uint64_t w=[wi unsignedLongLongValue],h=[hi unsignedLongLongValue];
        if(!w||!h||w>3840||h>3840||w>UINT64_MAX/h)return NO;
        uint64_t pixels=w*h;
        if(gif){if(w>1600||h>1600||pixels>ICVBMaxGIFFramePixels||pixels>ICVBMaxGIFFullPixels-total)return NO;}
        else if(pixels>ICVBMaxImagePixels)return NO;
        total+=pixels;
    }
    return YES;
}
static BOOL ICVBGIFValid(NSURL *url,NSError **error) {
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);if(!src)return NO;
    CFStringRef type=CGImageSourceGetType(src);BOOL ok=type&&CFEqual(type,CFSTR("com.compuserve.gif"))&&ICVBImageBounds(src,YES,error);
    size_t count=ok?CGImageSourceGetCount(src):0;
    for(size_t i=0;ok&&i<count;i++){
        CGImageRef frame=CGImageSourceCreateThumbnailAtIndex(src,i,(__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(id)kCGImageSourceThumbnailMaxPixelSize:@1600});
        if(!frame)ok=NO; if(frame)CGImageRelease(frame);
    }
    if(ok&&CGImageSourceGetStatus(src)!=kCGImageStatusComplete)ok=NO;CFRelease(src);
    if(!ok&&error&&!*error)*error=ICVBError(18,@"GIF无法完整解码或超出帧/像素/内存限制。");return ok;
}
static BOOL ICVBPNGValid(NSURL *url) {
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);if(!src)return NO;
    CFStringRef type=CGImageSourceGetType(src);BOOL ok=type&&CFEqual(type,CFSTR("public.png"))&&CGImageSourceGetStatus(src)==kCGImageStatusComplete&&ICVBImageBounds(src,NO,NULL);
    CGImageRef image=ok?CGImageSourceCreateImageAtIndex(src,0,NULL):NULL;if(!image)ok=NO;if(image)CGImageRelease(image);CFRelease(src);return ok;
}
static BOOL ICVBImageToPNG(NSURL *input,NSURL *output,NSError **error) {
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)input,NULL);if(!src)return NO;
    CFStringRef type=CGImageSourceGetType(src);BOOL accepted=NO;
    for(NSString *uti in @[@"public.jpeg",@"public.heic",@"public.heif",@"org.webmproject.webp",@"public.tiff",@"com.microsoft.bmp",@"public.png"])
        if(type&&CFStringCompare(type,(__bridge CFStringRef)uti,0)==kCFCompareEqualTo){accepted=YES;break;}
    BOOL bounded=accepted&&ICVBImageBounds(src,NO,error)&&CGImageSourceGetStatus(src)==kCGImageStatusComplete;
    CGImageRef image=bounded?CGImageSourceCreateImageAtIndex(src,0,NULL):NULL;CFRelease(src);if(!image)return NO;
    CGImageDestinationRef dst=CGImageDestinationCreateWithURL((__bridge CFURLRef)output,CFSTR("public.png"),1,NULL);
    BOOL ok=dst!=NULL;if(dst){CGImageDestinationAddImage(dst,image,NULL);ok=CGImageDestinationFinalize(dst);CFRelease(dst);}CGImageRelease(image);
    if(!ok||!ICVBPNGValid(output)){if(error&&!*error)*error=ICVBError(18,@"图片无法解码或转换；尺寸≤3840×3840且总像素≤8,294,400。");return NO;}return YES;
}
static BOOL ICVBValidateVideo(NSURL *url,NSString *extension,NSError **error) {
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
    dispatch_semaphore_t sem=dispatch_semaphore_create(0);__block BOOL tracksOK=NO;__block NSUInteger count=0;
    [asset loadValuesAsynchronouslyForKeys:@[@"tracks",@"duration"] completionHandler:^{NSError *e=nil;count=[[asset tracksWithMediaType:AVMediaTypeVideo] count];tracksOK=[asset statusOfValueForKey:@"tracks" error:&e]==AVKeyValueStatusLoaded&&[asset statusOfValueForKey:@"duration" error:&e]==AVKeyValueStatusLoaded;dispatch_semaphore_signal(sem);}];
    if(dispatch_semaphore_wait(sem,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(60*NSEC_PER_SEC)))||!tracksOK){if(error)*error=ICVBError(13,@"视频轨道不可播放或读取超时。");return NO;}
    if(count!=1||!asset.playable){if(error)*error=ICVBError(13,@"仅支持恰好包含一个视频轨道的 MP4/MOV/M4V 文件。");return NO;}
    double duration=CMTimeGetSeconds(asset.duration);if(!CMTIME_IS_NUMERIC(asset.duration)||!isfinite(duration)||duration<=0||duration>600){if(error)*error=ICVBError(14,@"视频时长须大于0且不超过600秒。");return NO;}
    AVAssetTrack *track=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;CGSize size=CGSizeApplyAffineTransform(track.naturalSize,track.preferredTransform);
    double w=fabs(size.width),h=fabs(size.height);if(!isfinite(w)||!isfinite(h)||w<1||h<1||w>3840||h>3840||w*h>ICVBMaxImagePixels){if(error)*error=ICVBError(15,@"视频画面尺寸超过3840×2160像素面积限制。");return NO;}
    if(![@[@"mp4",@"mov",@"m4v"] containsObject:extension]){if(error)*error=ICVBError(16,@"仅接受 MP4、MOV 或 M4V 视频。");return NO;}return YES;
}
// SPDX-License-Identifier: MIT
// Import-time derivative only: never transcode on a SpringBoard layout path.
// The picker source remains unchanged. A failed export never commits a partial file.
static BOOL ICVBOptimizeMovie(NSURL *input, NSURL *output, BOOL *converted, NSError **error) {
    *converted = NO;
    AVURLAsset *source = [AVURLAsset URLAssetWithURL:input options:nil];
    AVAssetTrack *track = [source tracksWithMediaType:AVMediaTypeVideo].firstObject;
    CGSize size = track.naturalSize;
    if (!track || !isfinite(size.width) || !isfinite(size.height) || size.width<1 || size.height<1) return NO;
    if (!ICVBUseProxy(size.width,size.height,track.nominalFrameRate)) return YES;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Preferences"]) return NO;
    AVMutableComposition *silent = [AVMutableComposition composition];
    AVMutableCompositionTrack *video = [silent addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    CMTimeRange range = track.timeRange;
    if (!CMTIMERANGE_IS_VALID(range) || ![video insertTimeRange:range ofTrack:track atTime:kCMTimeZero error:error]) return NO;
    CGRect rect = CGRectApplyAffineTransform((CGRect){CGPointZero,size},track.preferredTransform);
    if (!isfinite(rect.size.width) || !isfinite(rect.size.height) || rect.size.width<1 || rect.size.height<1) return NO;
    CGFloat scale = MIN(1,MIN(640/MAX(rect.size.width,rect.size.height),480/MIN(rect.size.width,rect.size.height)));
    CGSize renderSize = CGSizeMake(MAX(2,2*floor(rect.size.width*scale/2)),MAX(2,2*floor(rect.size.height*scale/2)));
    AVMutableVideoComposition *layout = [AVMutableVideoComposition videoComposition];
    layout.renderSize = renderSize;
    int fps = track.nominalFrameRate > 0 && track.nominalFrameRate < 24 ? MAX(1,(int)round(track.nominalFrameRate)) : 24;
    layout.frameDuration = CMTimeMake(1,fps);
    AVMutableVideoCompositionLayerInstruction *layer = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:video];
    CGAffineTransform origin = CGAffineTransformConcat(track.preferredTransform,CGAffineTransformMakeTranslation(-rect.origin.x,-rect.origin.y));
    [layer setTransform:CGAffineTransformConcat(origin,CGAffineTransformMakeScale(scale,scale)) atTime:kCMTimeZero];
    AVMutableVideoCompositionInstruction *instruction = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
    instruction.timeRange = CMTimeRangeMake(kCMTimeZero,silent.duration);
    instruction.layerInstructions = @[layer]; layout.instructions = @[instruction];
    AVAssetExportSession *exporter = [[AVAssetExportSession alloc] initWithAsset:silent presetName:AVAssetExportPresetHighestQuality];
    if (![exporter.supportedFileTypes containsObject:AVFileTypeMPEG4]) return NO;
    exporter.videoComposition = layout; exporter.outputFileType = AVFileTypeMPEG4;
    exporter.outputURL = output; exporter.fileLengthLimit = ICVBMaxBytes;
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    [exporter exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(finished); }];
    if (dispatch_semaphore_wait(finished,dispatch_time(DISPATCH_TIME_NOW,180LL*NSEC_PER_SEC))) {
        [exporter cancelExport]; if (error) *error = ICVBError(27,@"视频优化超时，请使用更短的视频。"); return NO;
    }
    if (exporter.status != AVAssetExportSessionStatusCompleted || !ICVBValidateVideo(output,@"mp4",error)) {
        if (error && !*error) *error = exporter.error ?: ICVBError(27,@"无法生成低负载视频，请改用较短的 MP4。");
        return NO;
    }
    struct stat st;
    int fd = open(ICVBPhysical(output.path).fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW_ANY);
    BOOL ok = fd>=0 && ICVBFileOK(fd,&st) && fchmod(fd,0600)==0;
    if (fd>=0) close(fd);
    *converted = ok; return ok;
}
static BOOL ICVBExtensionAllowed(NSString *ext) {
    return [@[@"png",@"jpg",@"jpeg",@"heic",@"heif",@"webp",@"tiff",@"tif",@"bmp",@"gif",@"mp4",@"mov",@"m4v"] containsObject:ext];
}
static NSString *ICVBImportStaged(NSURL *source,ICVideoBackgroundScope scope,
    ICVideoBackgroundImportAuthorization authorization,NSError **error) {
    if (authorization && !authorization()) { if(error)*error=ICVBError(25,@"素材导入授权已失效；未提交素材。"); return nil; }
    if (!ICVBKnownScope(scope)) { if(error)*error=ICVBError(17,@"素材范围无效。"); return nil; }
    if(NSThread.isMainThread||!ICVBAllowedActor()){if(error)*error=ICVBError(17,@"导入仅允许授权的后台进程。");return nil;}
    NSString *ext=source.pathExtension.lowercaseString;if(!ICVBExtensionAllowed(ext)){if(error)*error=ICVBError(17,@"文件扩展名不在支持列表内。");return nil;}
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,error,YES))return nil;
    NSString *directory=ICVBPathForScope(scope);
    NSString *stage=[NSString stringWithFormat:@".stage-%@.%@",NSUUID.UUID.UUIDString,ext];
    int out=openat(root,stage.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
    BOOL copied=out>=0&&ICVBCopyURLToFD(source,out,error);if(out>=0&&close(out))copied=NO;
    NSURL *staged=[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:stage]];
    NSString *finalExt=nil,*chosenStage=stage;BOOL valid=NO;NSString *result=nil;
    if(copied&&[@[@"mp4",@"mov",@"m4v"] containsObject:ext]){
        valid=ICVBValidateVideo(staged,ext,error); finalExt=ext;
        if (valid) {
            NSString *proxy = [NSString stringWithFormat:@".stage-%@.mp4",NSUUID.UUID.UUIDString];
            NSURL *output = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:proxy]];
            BOOL converted = NO;
            valid = ICVBOptimizeMovie(staged,output,&converted,error);
            if (valid && converted) { chosenStage=proxy; finalExt=@"mp4"; }
            else if (!valid) (void)unlinkat(root,proxy.fileSystemRepresentation,0);
        }
    }
    else if(copied&&[ext isEqual:@"gif"]){valid=ICVBGIFValid(staged,error);finalExt=@"gif";}
    else if(copied){
        NSString *pngStage=[NSString stringWithFormat:@".stage-%@.png",NSUUID.UUID.UUIDString];
        int pngFD=openat(root,pngStage.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
        if(pngFD>=0){close(pngFD);NSURL *pngURL=[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:pngStage]];
            valid=ICVBImageToPNG(staged,pngURL,error);struct stat st;
            if(valid&&(lstat(ICVBPhysical(pngURL.path).fileSystemRepresentation,&st)||!S_ISREG(st.st_mode)||st.st_uid!=geteuid()||st.st_nlink!=1||st.st_size<=0||(uint64_t)st.st_size>ICVBMaxBytes))valid=NO;
            if(valid){chosenStage=pngStage;finalExt=@"png";}else (void)unlinkat(root,pngStage.fileSystemRepresentation,0);
        }
    }
    if (valid && authorization && !authorization()) {
        valid=NO; if(error)*error=ICVBError(25,@"素材导入授权已失效；未提交素材。");
    }
    if(valid){NSString *uuid=NSUUID.UUID.UUIDString;NSString *name=[NSString stringWithFormat:@"%@.%@",uuid,finalExt];
        if(linkat(root,chosenStage.fileSystemRepresentation,root,name.fileSystemRepresentation,0)==0){(void)unlinkat(root,chosenStage.fileSystemRepresentation,0);if(![chosenStage isEqual:stage])(void)unlinkat(root,stage.fileSystemRepresentation,0);if(fsync(root)==0)result=uuid;else(void)unlinkat(root,name.fileSystemRepresentation,0);}
        if(!result&&error&&!*error)*error=ICVBError(20,@"提交素材失败；没有覆盖现有素材。");
    }
    if(!result){(void)unlinkat(root,stage.fileSystemRepresentation,0);if(![chosenStage isEqual:stage])(void)unlinkat(root,chosenStage.fileSystemRepresentation,0);}
    close(root);return result;
}
void ICVideoBackgroundImportURL(NSURL *url,ICVideoBackgroundLibraryScope scope,ICVideoBackgroundImportCompletion completion) {
    ICVideoBackgroundImportAuthorizedURL(url,scope,nil,completion);
}
void ICVideoBackgroundImportAuthorizedURL(NSURL *url,ICVideoBackgroundLibraryScope scope,
    ICVideoBackgroundImportAuthorization authorization,ICVideoBackgroundImportCompletion completion) {
    ICVideoBackgroundImportCompletion callback=[completion copy];
    ICVideoBackgroundImportAuthorization guard=[authorization copy];
    if (!ICVBKnownScope(scope)) {
        NSError *error=ICVBError(17,@"素材范围无效。");
        dispatch_async(dispatch_get_main_queue(),^{if(callback)callback(nil,error);});
        return;
    }
    BOOL scoped=[url startAccessingSecurityScopedResource];NSURL *stable=[url copy];
    dispatch_async(ICVBQueue(),^{@autoreleasepool{NSError *error=nil;NSString *identifier=ICVBImportStaged(stable,scope,guard,&error);if(scoped)[stable stopAccessingSecurityScopedResource];dispatch_async(dispatch_get_main_queue(),^{if(callback)callback(identifier,error);});}});
}
BOOL ICVideoBackgroundDeleteMaterial(ICVideoBackgroundLibraryScope scope,NSString *identifier,NSError **error) {
    if(error)*error=nil;if(NSThread.isMainThread||!ICVBAllowedActor()){if(error)*error=ICVBError(22,@"删除仅允许授权的后台进程。");return NO;}
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,error,NO))return NO;
    NSURL *url=ICVBURLForID(root,identifier,ICVBPathForScope(scope));
    if(!url){close(root);if(error)*error=ICVBError(23,@"素材不存在或ID无效。");return NO;}
    NSString *name=url.lastPathComponent;struct stat st;int fd=openat(root,name.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
    BOOL safe=fd>=0&&ICVBFileOK(fd,&st);if(fd>=0)close(fd);
    if(!safe||unlinkat(root,name.fileSystemRepresentation,0)){close(root);if(error)*error=ICVBError(24,@"素材删除失败或安全校验不通过。");return NO;}
    BOOL durable = fsync(root) == 0; close(root);
    // unlink already succeeded: even if directory durability fails, clear any
    // matching choices so neither Main nor a legacy alias can resurrect the ID.
    BOOL cleared = ICVBClearSelectionForDeletedMaterial(scope,identifier,error);
    if (!durable) {
        if (error && !*error) *error=ICVBError(24,@"素材已移除，但目录同步失败；请重新读取素材库。");
        return NO;
    }
    return cleared;
}
