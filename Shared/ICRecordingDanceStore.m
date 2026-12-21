// SPDX-License-Identifier: MIT
#import "ICRecordingDanceStore.h"
#import "ICDecorations.h" // Actor gate only; no legacy settings are read or written.
#import <CoreFoundation/CoreFoundation.h>
#import <pthread.h>
#import <math.h>
#include <string.h>

NSString * const ICRecordingDanceDomain = @"com.jsxl.islandcanvas.recordingdance";
NSString * const ICRecordingDanceChangedNotification = @"com.jsxl.islandcanvas.recordingdance.changed";

#define IC_DANCE_BOOL_FIELDS(X) \
    X(recordingDanceEnabled, YES) \
    X(recordingDanceClockwiseEnabled, YES) \
    X(recordingDanceCounterclockwiseEnabled, NO) \
    X(recordingDanceHeartbeatEnabled, NO)
#define IC_DANCE_NUMBER_FIELDS(X) \
    X(recordingDanceRotationSpeed, 1.0, 0.25, 3.0) \
    X(recordingDanceHeartbeatSpeed, 1.0, 0.1, 3.0) \
    X(recordingDanceShortcutScale, 1.0, 0.5, 5.0) \
    X(recordingDanceShortcutOffset, 0.0, -5.0, 5.0) \
    X(recordingDanceCCLeftScale, 1.0, 0.5, 5.0) \
    X(recordingDanceCCRightScale, 1.0, 0.5, 5.0) \
    X(recordingDanceCCOffset, -1.0, -5.0, 5.0)
#define IC_DANCE_SELECTION_KEY @"recordingDanceSelectedID"

// BEGIN PORTABLE RECORDING-DANCE HELPERS (compiled by local contract tests)
static int ICDanceFinite(double value) { return isfinite(value); }
static double ICDanceBound(double value, double low, double high) {
    return fmin(high, fmax(low, value));
}
static int ICDanceBoolean(double value) {
    return ICDanceFinite(value) && (value == 0.0 || value == 1.0);
}
static int ICDanceUUID(const char *value) {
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
// END PORTABLE RECORDING-DANCE HELPERS

static pthread_mutex_t ICDanceMutex = PTHREAD_MUTEX_INITIALIZER;

NSDictionary<NSString *, id> *ICDanceDefaults(void) {
    static NSDictionary *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
#define IC_DANCE_DEFAULT_BOOL(key, value) d[@#key] = @(value);
        IC_DANCE_BOOL_FIELDS(IC_DANCE_DEFAULT_BOOL)
#undef IC_DANCE_DEFAULT_BOOL
#define IC_DANCE_DEFAULT_NUMBER(key, value, low, high) d[@#key] = @(value);
        IC_DANCE_NUMBER_FIELDS(IC_DANCE_DEFAULT_NUMBER)
#undef IC_DANCE_DEFAULT_NUMBER
        d[IC_DANCE_SELECTION_KEY] = @"";
        defaults = [d copy];
    });
    return defaults;
}

NSDictionary<NSString *, id> *ICDanceNormalize(id input) {
    if (![input isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *raw = input;
    NSDictionary *defaults = ICDanceDefaults();
    for (id key in raw) {
        if (![key isKindOfClass:NSString.class] || defaults[key] == nil) return nil;
    }
    NSMutableDictionary *result = [defaults mutableCopy];
#define IC_DANCE_NORMAL_BOOL(key, initial) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSNumber.class] || !ICDanceBoolean([value doubleValue])) return nil; \
        result[@#key] = @([value boolValue]); \
    } \
} while (0);
    IC_DANCE_BOOL_FIELDS(IC_DANCE_NORMAL_BOOL)
#undef IC_DANCE_NORMAL_BOOL
#define IC_DANCE_NORMAL_NUMBER(key, initial, low, high) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSNumber.class] || !ICDanceFinite([value doubleValue])) return nil; \
        result[@#key] = @(ICDanceBound([value doubleValue], low, high)); \
    } \
} while (0);
    IC_DANCE_NUMBER_FIELDS(IC_DANCE_NORMAL_NUMBER)
#undef IC_DANCE_NORMAL_NUMBER
    id selection = raw[IC_DANCE_SELECTION_KEY];
    if (selection) {
        if (![selection isKindOfClass:NSString.class]) return nil;
        if ([selection length] && ([selection length] != 36 || !ICDanceUUID([selection UTF8String]))) return nil;
        result[IC_DANCE_SELECTION_KEY] = [selection lowercaseString];
    }
    return [result copy];
}

static CFStringRef ICDanceApplicationID(void) {
    return (__bridge CFStringRef)ICRecordingDanceDomain;
}
static BOOL ICDanceSynchronize(void) {
    return CFPreferencesSynchronize(ICDanceApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}
static NSDictionary *ICDanceCopyValues(NSArray *keys) {
    CFDictionaryRef values = CFPreferencesCopyMultiple((__bridge CFArrayRef)keys,
        ICDanceApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!values) return @{}; // An absent fixed domain is the valid defaults-only state.
    id raw = CFBridgingRelease(values);
    return [raw isKindOfClass:NSDictionary.class] ? raw : nil;
}
static NSDictionary *ICDanceReadLocked(void) {
    if (!ICDanceSynchronize()) return nil;
    CFDictionaryRef allValues = CFPreferencesCopyMultiple(NULL, ICDanceApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSDictionary *raw = allValues ? CFBridgingRelease(allValues) : ICDanceCopyValues(ICDanceDefaults().allKeys);
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    for (NSString *key in ICDanceDefaults()) if (raw[key]) known[key] = raw[key];
    return ICDanceNormalize(known);
}

NSDictionary<NSString *, id> *ICDanceRead(void) {
    if (NSThread.isMainThread || !ICDecorationsCanAccessSource()) return nil;
    pthread_mutex_lock(&ICDanceMutex);
    NSDictionary *snapshot = ICDanceReadLocked();
    pthread_mutex_unlock(&ICDanceMutex);
    return snapshot;
}

static BOOL ICDanceFailure(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:ICRecordingDanceDomain code:code
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}

BOOL ICDanceWrite(NSDictionary *patch, NSError **error) {
    if (error) *error = nil;
    if (NSThread.isMainThread)
        return ICDanceFailure(error, 1, @"录屏跳舞配置必须在后台队列读写。");
    if (!ICDecorationsCanAccessSource())
        return ICDanceFailure(error, 2, @"仅允许授权的系统设置与 SpringBoard 访问录屏跳舞配置。");
    NSDictionary *validated = ICDanceNormalize(patch);
    if (!validated)
        return ICDanceFailure(error, 3, @"录屏跳舞配置字段、类型或素材 UUID 无效；未保存。");
    if (!patch.count) return YES;

    pthread_mutex_lock(&ICDanceMutex);
    if (!ICDanceSynchronize()) {
        pthread_mutex_unlock(&ICDanceMutex);
        return ICDanceFailure(error, 4, @"无法同步录屏跳舞配置；未保存。");
    }
    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:patch.count];
    for (NSString *key in patch) [keys addObject:key];
    NSDictionary *current = ICDanceCopyValues(keys);
    if (!current) {
        pthread_mutex_unlock(&ICDanceMutex);
        return ICDanceFailure(error, 5, @"无法读取录屏跳舞配置；未保存。");
    }
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (NSString *key in patch) {
        id next = validated[key];
        id old = current[key];
        if (!old || ![old isEqual:next]) changes[key] = next;
    }
    if (!changes.count) {
        pthread_mutex_unlock(&ICDanceMutex);
        return YES;
    }
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL,
        ICDanceApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICDanceSynchronize();
    pthread_mutex_unlock(&ICDanceMutex);
    if (!saved) return ICDanceFailure(error, 6, @"录屏跳舞配置同步失败；未发出变更通知，请重新读取后重试。");
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICRecordingDanceChangedNotification, NULL, NULL, true);
    return YES;
}

BOOL ICDanceClearSelectionMatchingAsset(NSString *assetID, BOOL *cleared, NSError **error) {
    if (error) *error = nil;
    if (cleared) *cleared = NO;
    if (NSThread.isMainThread)
        return ICDanceFailure(error, 7, @"录屏跳舞选择必须在后台队列清理。");
    if (!ICDecorationsCanAccessSource())
        return ICDanceFailure(error, 8, @"仅允许授权的系统设置与 SpringBoard 清理录屏跳舞选择。");
    NSDictionary *validatedID = ICDanceNormalize(@{IC_DANCE_SELECTION_KEY:assetID ?: @""});
    NSString *canonical = validatedID[IC_DANCE_SELECTION_KEY];
    if (!canonical.length)
        return ICDanceFailure(error, 9, @"素材 UUID 无效；未更改录屏跳舞选择。");

    pthread_mutex_lock(&ICDanceMutex);
    if (!ICDanceSynchronize()) {
        pthread_mutex_unlock(&ICDanceMutex);
        return ICDanceFailure(error, 10, @"无法读取录屏跳舞选择；已取消素材删除。");
    }
    NSDictionary *current = ICDanceCopyValues(@[IC_DANCE_SELECTION_KEY]);
    if (!current) {
        pthread_mutex_unlock(&ICDanceMutex);
        return ICDanceFailure(error, 10, @"无法读取录屏跳舞选择；已取消素材删除。");
    }
    id stored = current[IC_DANCE_SELECTION_KEY];
    NSString *selected = @"";
    if (stored) {
        NSDictionary *validated = ICDanceNormalize(@{IC_DANCE_SELECTION_KEY:stored});
        if (!validated) {
            pthread_mutex_unlock(&ICDanceMutex);
            return ICDanceFailure(error, 11, @"录屏跳舞选择无法验证；已取消素材删除。");
        }
        selected = validated[IC_DANCE_SELECTION_KEY];
    }
    if ([selected caseInsensitiveCompare:canonical] != NSOrderedSame) {
        pthread_mutex_unlock(&ICDanceMutex);
        return YES;
    }
    NSDictionary *changes = @{IC_DANCE_SELECTION_KEY:@""};
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL,
        ICDanceApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICDanceSynchronize();
    pthread_mutex_unlock(&ICDanceMutex);
    if (!saved)
        return ICDanceFailure(error, 12, @"录屏跳舞选择同步失败；已取消素材删除。");
    if (cleared) *cleared = YES;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICRecordingDanceChangedNotification, NULL, NULL, true);
    return YES;
}

BOOL ICDanceRestoreSelectionIfEmpty(NSString *assetID, NSError **error) {
    if (error) *error = nil;
    if (NSThread.isMainThread)
        return ICDanceFailure(error, 13, @"录屏跳舞选择必须在后台队列恢复。");
    if (!ICDecorationsCanAccessSource())
        return ICDanceFailure(error, 14, @"仅允许授权的系统设置与 SpringBoard 恢复录屏跳舞选择。");
    NSDictionary *validatedID = ICDanceNormalize(@{IC_DANCE_SELECTION_KEY:assetID ?: @""});
    NSString *canonical = validatedID[IC_DANCE_SELECTION_KEY];
    if (!canonical.length)
        return ICDanceFailure(error, 15, @"素材 UUID 无效；未恢复录屏跳舞选择。");
    pthread_mutex_lock(&ICDanceMutex);
    if (!ICDanceSynchronize()) {
        pthread_mutex_unlock(&ICDanceMutex);
        return ICDanceFailure(error, 16, @"无法读取录屏跳舞选择；恢复未执行。");
    }
    NSDictionary *current = ICDanceCopyValues(@[IC_DANCE_SELECTION_KEY]);
    if (!current) {
        pthread_mutex_unlock(&ICDanceMutex);
        return ICDanceFailure(error, 16, @"无法读取录屏跳舞选择；恢复未执行。");
    }
    id stored = current[IC_DANCE_SELECTION_KEY];
    NSString *selected = @"";
    if (stored) {
        NSDictionary *validated = ICDanceNormalize(@{IC_DANCE_SELECTION_KEY:stored});
        if (!validated) {
            pthread_mutex_unlock(&ICDanceMutex);
            return ICDanceFailure(error, 17, @"当前录屏跳舞选择无法验证；未覆盖。");
        }
        selected = validated[IC_DANCE_SELECTION_KEY];
    }
    if (selected.length && [selected caseInsensitiveCompare:canonical] != NSOrderedSame) {
        pthread_mutex_unlock(&ICDanceMutex);
        return YES; // A newer independent choice wins; never overwrite it.
    }
    if ([selected caseInsensitiveCompare:canonical] == NSOrderedSame) {
        pthread_mutex_unlock(&ICDanceMutex);
        return YES;
    }
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)@{IC_DANCE_SELECTION_KEY:canonical}, NULL,
        ICDanceApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICDanceSynchronize();
    pthread_mutex_unlock(&ICDanceMutex);
    if (!saved) return ICDanceFailure(error, 18, @"录屏跳舞选择恢复同步失败。");
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICRecordingDanceChangedNotification, NULL, NULL, true);
    return YES;
}
