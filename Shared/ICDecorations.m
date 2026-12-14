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
// Caller owns the mutex and has passed the actor gate. Missing domain is an
// empty dictionary; NULL/error is not treated as permission to replace data.
static NSDictionary *ICReadDecorationsLocked(void) {
    if (!ICDecorationSynchronize()) return nil;
    CFDictionaryRef values = CFPreferencesCopyMultiple(NULL, ICDecorationApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!values) return nil;
    NSDictionary *raw = CFBridgingRelease(values);
    NSDictionary *stored = ICNormalizeDecorations(raw);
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
    NSDictionary *current = ICReadDecorationsLocked();
    if (!current) {
        pthread_mutex_unlock(&ICDecorationsMutex);
        return ICDecorationFailure(error, 3, @"无法读取现有独立配置；为保留原数据已取消保存。");
    }
    NSMutableDictionary *merged = [current mutableCopy];
    [merged addEntriesFromDictionary:changes];
    // The old wire bit is derived, never a shared user control. Material and
    // style-only patches neither arm nor disable any of the three modules.
    if (changes[@"albumModuleEnabled"] || changes[@"albumExpandedEnabled"] || changes[@"recordingEnabled"]) {
        if (![current[@"independentSwitches"] boolValue]) {
            for (NSString *key in @[@"albumModuleEnabled", @"albumExpandedEnabled", @"recordingEnabled"])
                changes[key] = merged[key];
            changes[@"independentSwitches"] = merged[@"independentSwitches"] = @YES;
        }
        changes[@"enabled"] = merged[@"enabled"] = @([merged[@"albumModuleEnabled"] boolValue] ||
            [merged[@"albumExpandedEnabled"] boolValue] || [merged[@"recordingEnabled"] boolValue]);
    }
    NSDictionary *normalized = ICNormalizeDecorations(merged);
    if (!normalized) {
        pthread_mutex_unlock(&ICDecorationsMutex);
        return ICDecorationFailure(error, 2, @"合并配置无效；未覆盖原配置。");
    }
    for (NSString *key in changes.allKeys) changes[key] = normalized[key];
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
