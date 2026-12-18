// SPDX-License-Identifier: MIT
#import "ICDecorations.h"
#import <CoreFoundation/CoreFoundation.h>
#import <mach-o/dyld.h>
#import <dispatch/dispatch.h>
#import <pthread.h>
#import <unistd.h>
#import <limits.h>
#import <math.h>
#import <string.h>

NSString * const ICDecorationsDomain = @"com.jsxl.islandcanvas.decorations";
NSString * const ICDecorationsChangedNotification = @"com.jsxl.islandcanvas.decorations.changed";

// BEGIN PORTABLE DECORATIONS HELPERS (executed by local C contract tests)
static int ICDecorationFinite(double value) { return isfinite(value); }
static double ICDecorationBound(double value, double low, double high) {
    return fmin(high, fmax(low, value));
}
static int ICDecorationBoolean(double value) {
    return ICDecorationFinite(value) && (value == 0.0 || value == 1.0);
}
static int ICDecorationDirection(double value) {
    return ICDecorationFinite(value) && (value == -1.0 || value == 0.0 || value == 1.0);
}
static int ICDecorationUUID(const char *value) {
    if (!value || strlen(value) != 36) return 0;
    for (unsigned i = 0; i < 36; ++i) {
        char c = value[i];
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (c != '-') return 0;
        } else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
                     (c >= 'A' && c <= 'F'))) return 0;
    }
    return 1;
}
static int ICDecorationActor(const char *bundle, const char *process,
                             const char *executable, unsigned realUID, unsigned effectiveUID) {
    // iOS mobile is UID 501. Both credentials must match; root is not authority.
    if (realUID != 501 || effectiveUID != 501 || !bundle || !process || !executable) return 0;
    if (!strcmp(bundle, "com.apple.Preferences") && !strcmp(process, "Preferences"))
        return !strcmp(executable, "/Applications/Preferences.app/Preferences");
    if (!strcmp(bundle, "com.apple.springboard") && !strcmp(process, "SpringBoard"))
        return !strcmp(executable, "/System/Library/CoreServices/SpringBoard.app/SpringBoard");
    return 0;
}
// Values are -1 (invalid), 0 (missing/false), 1 (true). Only dependencies
// actually needed for this module patch are inspected; dormant style corruption
// must not prevent an unrelated stop command. Bits: album, expanded, recording.
static int ICDecorationPlanModules(const int stored[7], unsigned patchMask,
                                    unsigned patchValues, unsigned *writeMask,
                                    unsigned *moduleValues) {
    if (stored[0] < 0 || stored[1] < 0 || !patchMask || (patchMask & ~7u)) return 0;
    unsigned active = 0;
    if (stored[0]) {
        for (unsigned i = 0; i < 3; ++i) {
            unsigned bit = 1u << i;
            if (patchMask & bit) continue;
            int value = stored[i + 2];
            if (i == 0 && !stored[1]) {
                if (stored[5] < 0 || stored[6] < 0) return 0;
                value = stored[5] || stored[6];
            }
            if (value < 0) return 0;
            if (value) active |= bit;
        }
    }
    *moduleValues = active | (patchValues & patchMask);
    *writeMask = stored[1] ? patchMask : 7u;
    return 1;
}
// END PORTABLE DECORATIONS HELPERS

NSDictionary<NSString *, id> *ICDecorationDefaults(void) {
    static NSDictionary *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
#define IC_DEFAULT_BOOL(key, value) d[@#key] = @(value);
        IC_DECORATION_BOOL_FIELDS(IC_DEFAULT_BOOL)
#undef IC_DEFAULT_BOOL
#define IC_DEFAULT_NUMBER(key, value, low, high) d[@#key] = @(value);
        IC_DECORATION_NUMBER_FIELDS(IC_DEFAULT_NUMBER)
#undef IC_DEFAULT_NUMBER
#define IC_DEFAULT_DIRECTION(key, value) d[@#key] = @(value);
        IC_DECORATION_DIRECTION_FIELDS(IC_DEFAULT_DIRECTION)
#undef IC_DEFAULT_DIRECTION
#define IC_DEFAULT_SELECTION(key) d[@#key] = @"";
        IC_DECORATION_SELECTION_FIELDS(IC_DEFAULT_SELECTION)
#undef IC_DEFAULT_SELECTION
        defaults = [d copy];
    });
    return defaults;
}

NSDictionary<NSString *, id> *ICNormalizeDecorations(id input) {
    if (![input isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *raw = input;
    NSDictionary *defaults = ICDecorationDefaults();
    if (raw.count > defaults.count) return nil;
    for (id key in raw) {
        if (![key isKindOfClass:NSString.class] || !defaults[key]) return nil;
    }
    NSMutableDictionary *result = [defaults mutableCopy];
#define IC_NORMAL_BOOL(key, initial) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSNumber.class] || !ICDecorationBoolean([value doubleValue])) return nil; \
        result[@#key] = @([value boolValue]); \
    } \
} while (0);
    IC_DECORATION_BOOL_FIELDS(IC_NORMAL_BOOL)
#undef IC_NORMAL_BOOL
#define IC_NORMAL_NUMBER(key, initial, low, high) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSNumber.class] || !ICDecorationFinite([value doubleValue])) return nil; \
        result[@#key] = @(ICDecorationBound([value doubleValue], low, high)); \
    } \
} while (0);
    IC_DECORATION_NUMBER_FIELDS(IC_NORMAL_NUMBER)
#undef IC_NORMAL_NUMBER
#define IC_NORMAL_DIRECTION(key, initial) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSNumber.class] || !ICDecorationDirection([value doubleValue])) return nil; \
        result[@#key] = @([value integerValue]); \
    } \
} while (0);
    IC_DECORATION_DIRECTION_FIELDS(IC_NORMAL_DIRECTION)
#undef IC_NORMAL_DIRECTION
#define IC_NORMAL_SELECTION(key) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSString.class]) return nil; \
        if ([value length] && ([value length] != 36 || !ICDecorationUUID([value UTF8String]))) return nil; \
        result[@#key] = [value lowercaseString]; \
    } \
} while (0);
    IC_DECORATION_SELECTION_FIELDS(IC_NORMAL_SELECTION)
#undef IC_NORMAL_SELECTION
    return [result copy];
}

BOOL ICDecorationsCanAccessSource(void) {
    char executable[PATH_MAX];
    uint32_t capacity = sizeof(executable);
    if (_NSGetExecutablePath(executable, &capacity) != 0) return NO;
    return ICDecorationActor(NSBundle.mainBundle.bundleIdentifier.UTF8String,
        NSProcessInfo.processInfo.processName.UTF8String, executable, getuid(), geteuid());
}

static pthread_mutex_t ICDecorationsMutex = PTHREAD_MUTEX_INITIALIZER;
static CFStringRef ICDecorationApplicationID(void) {
    return (__bridge CFStringRef)ICDecorationsDomain;
}
static BOOL ICDecorationSynchronize(void) {
    return CFPreferencesSynchronize(ICDecorationApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}
// Caller owns the mutex and has passed the actor gate. An explicit-key copy
// returns a dictionary even for an initially empty domain. A second NULL is a
// read failure, NOT permission to synthesize defaults or overwrite the domain.
static NSDictionary *ICCopyDecorationValuesLocked(NSArray *keys) {
    CFDictionaryRef values = CFPreferencesCopyMultiple((__bridge CFArrayRef)keys,
        ICDecorationApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!values) return nil;
    id raw = CFBridgingRelease(values);
    return [raw isKindOfClass:NSDictionary.class] ? raw : nil;
}
static int ICDecorationStoredBoolean(id value) {
    if (!value) return 0;
    if (![value isKindOfClass:NSNumber.class] || !ICDecorationBoolean([value doubleValue])) return -1;
    return [value boolValue] ? 1 : 0;
}
static NSDictionary *ICReadDecorationsLocked(void) {
    if (!ICDecorationSynchronize()) return nil;
    CFDictionaryRef values = CFPreferencesCopyMultiple(NULL, ICDecorationApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSDictionary *raw = values ? CFBridgingRelease(values) :
        ICCopyDecorationValuesLocked(ICDecorationDefaults().allKeys);
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    // Unknown/future keys are not part of our schema, but remain in storage.
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    for (NSString *key in ICDecorationDefaults()) if (raw[key]) known[key] = raw[key];
    NSDictionary *stored = ICNormalizeDecorations(known);
    if (!stored) return nil;
    // Legacy master-off must not resurrect dormant modules on the first toggle.
    // Source reads alone adapt legacy keys; never rewrite selections on read.
    NSMutableDictionary *active = [stored mutableCopy];
    if (![stored[@"enabled"] boolValue]) {
        active[@"recordingEnabled"] = active[@"albumModuleEnabled"] = active[@"albumExpandedEnabled"] = @NO;
    } else if (![stored[@"independentSwitches"] boolValue]) {
        active[@"albumModuleEnabled"] = @([stored[@"albumEnabled"] boolValue] || [stored[@"albumReplacementEnabled"] boolValue]);
    }
    return [active copy];
}
NSDictionary<NSString *, id> *ICReadDecorations(void) {
    if (!ICDecorationsCanAccessSource()) return nil;
    pthread_mutex_lock(&ICDecorationsMutex);
    NSDictionary *snapshot = ICReadDecorationsLocked();
    pthread_mutex_unlock(&ICDecorationsMutex);
    return snapshot;
}
static BOOL ICDecorationFailure(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:ICDecorationsDomain code:code
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
BOOL ICWriteDecorations(NSDictionary<NSString *, id> *patch, NSError **error) {
    if (error) *error = nil;
    if (!ICDecorationsCanAccessSource())
        return ICDecorationFailure(error, 1, @"仅允许 mobile 身份的系统设置与 SpringBoard 访问独立配置。");
    NSDictionary *validated = ICNormalizeDecorations(patch);
    if (!validated) return ICDecorationFailure(error, 2, @"设置类型、方向或素材 UUID 无效；未覆盖原配置。");
    // Copy mutable caller objects into the already-normalized scalar snapshot.
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (NSString *key in patch) changes[key] = validated[key];
    if (!changes.count) return YES; // No mutation, no notification.
    pthread_mutex_lock(&ICDecorationsMutex);
    // Ordinary style/material patches need no full-domain read or merge. The
    // validated patch is the entire write set; unknown and unrelated malformed
    // stored values must neither block it nor be rewritten as defaults.
    if (changes[@"albumModuleEnabled"] || changes[@"albumExpandedEnabled"] || changes[@"recordingEnabled"]) {
        NSArray *keys = @[@"enabled", @"independentSwitches", @"albumModuleEnabled",
            @"albumExpandedEnabled", @"recordingEnabled", @"albumEnabled", @"albumReplacementEnabled"];
        NSDictionary *current = ICDecorationSynchronize() ? ICCopyDecorationValuesLocked(keys) : nil;
        int stored[7];
        for (NSUInteger i = 0; i < keys.count; ++i) stored[i] = ICDecorationStoredBoolean(current[keys[i]]);
        unsigned mask = 0, values = 0, writeMask = 0, moduleValues = 0;
        for (unsigned i = 0; i < 3; ++i) {
            id value = changes[keys[i + 2]];
            if (value) { mask |= 1u << i; if ([value boolValue]) values |= 1u << i; }
        }
        if (!current || !ICDecorationPlanModules(stored, mask, values, &writeMask, &moduleValues)) {
            pthread_mutex_unlock(&ICDecorationsMutex);
            return ICDecorationFailure(error, 3, @"无法读取模块开关依赖；为保留原数据已取消保存。");
        }
        // First module edit freezes the legacy active state, never dormant
        // selections/style or modules hidden by a legacy master-off state.
        for (unsigned i = 0; i < 3; ++i)
            if (writeMask & (1u << i)) changes[keys[i + 2]] = @((moduleValues & (1u << i)) != 0);
        if (!stored[1]) changes[@"independentSwitches"] = @YES;
        changes[@"enabled"] = @(moduleValues != 0);
    }
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL, ICDecorationApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICDecorationSynchronize();
    pthread_mutex_unlock(&ICDecorationsMutex);
    if (!saved) return ICDecorationFailure(error, 4, @"独立配置同步失败；未发出变更通知，请重新读取后重试。");
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICDecorationsChangedNotification, NULL, NULL, true);
    return YES;
}

BOOL ICClearDecorationSelectionsMatchingAsset(NSString *assetID, NSError **error) {
    if (error) *error = nil;
    if (!ICDecorationsCanAccessSource())
        return ICDecorationFailure(error, 1, @"仅允许 mobile 身份的系统设置与 SpringBoard 修改独立选择。");

    NSUUID *parsed = [assetID isKindOfClass:NSString.class] && assetID.length == 36
        ? [[NSUUID alloc] initWithUUIDString:assetID] : nil;
    NSString *canonical = parsed.UUIDString;
    if (!canonical)
        return ICDecorationFailure(error, 2, @"素材 UUID 无效；未更改独立选择。");

    pthread_mutex_lock(&ICDecorationsMutex);
    NSDictionary *current = ICReadDecorationsLocked();
    if (!current) {
        pthread_mutex_unlock(&ICDecorationsMutex);
        return ICDecorationFailure(error, 3, @"无法读取独立选择；已取消素材删除。");
    }

    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    NSMutableDictionary *restore = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"recordingSelectedID", @"albumSelectedID", @"albumExpandedSelectedID"]) {
        NSString *selected = current[key];
        if (selected.length && [selected caseInsensitiveCompare:canonical] == NSOrderedSame) {
            changes[key] = @"";
            restore[key] = selected;
        }
    }
    if (!changes.count) {
        pthread_mutex_unlock(&ICDecorationsMutex);
        return YES;
    }

    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL,
        ICDecorationApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICDecorationSynchronize();
    BOOL restored = YES;
    if (!saved) {
        CFPreferencesSetMultiple((__bridge CFDictionaryRef)restore, NULL,
            ICDecorationApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        restored = ICDecorationSynchronize();
    }
    pthread_mutex_unlock(&ICDecorationsMutex);

    if (!saved)
        return ICDecorationFailure(error, 4, restored
            ? @"独立选择同步失败，已尝试恢复原选择并取消删除。"
            : @"独立选择同步和恢复均失败；删除已取消，请重新读取选择。");

    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICDecorationsChangedNotification, NULL, NULL, true);
    return YES;
}
