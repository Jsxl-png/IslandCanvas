// SPDX-License-Identifier: MIT
#import "ICRecordingRightStore.h"
#import "ICDecorations.h" // Actor gate only; no legacy settings are read or written.
#import <CoreFoundation/CoreFoundation.h>
#import <pthread.h>
#import <math.h>
#include <string.h>

NSString * const ICRecordingRightDomain = @"com.jsxl.islandcanvas.recordingright";
NSString * const ICRecordingRightChangedNotification = @"com.jsxl.islandcanvas.recordingright.changed";

#define IC_RIGHT_BOOL_FIELDS(X) \
    X(recordingRightEnabled, YES) \
    X(recordingRightClockwiseEnabled, YES) \
    X(recordingRightCounterclockwiseEnabled, NO) \
    X(recordingRightHeartbeatEnabled, NO)
#define IC_RIGHT_NUMBER_FIELDS(X) \
    X(recordingRightRotationSpeed, 1.0, 0.25, 3.0) \
    X(recordingRightHeartbeatSpeed, 1.0, 0.1, 3.0) \
    X(recordingRightPlaybackSpeed, 1.0, 0.25, 4.0) \
    X(recordingRightOpacity, 1.0, 0.25, 1.0) \
    X(recordingRightScale, 1.0, 0.5, 5.0) \
    X(recordingRightOffset, 0.0, -5.0, 5.0)
#define IC_RIGHT_SELECTION_KEY @"recordingRightSelectedID"

// BEGIN PORTABLE RECORDING-RIGHT HELPERS (compiled by local contract tests)
static int ICRightFinite(double value) { return isfinite(value); }
static double ICRightBound(double value, double low, double high) {
    return fmin(high, fmax(low, value));
}
static int ICRightBoolean(double value) {
    return ICRightFinite(value) && (value == 0.0 || value == 1.0);
}
static int ICRightUUID(const char *value) {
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
// END PORTABLE RECORDING-RIGHT HELPERS

static pthread_mutex_t ICRightMutex = PTHREAD_MUTEX_INITIALIZER;

NSDictionary<NSString *, id> *ICRightDefaults(void) {
    static NSDictionary *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
#define IC_RIGHT_DEFAULT_BOOL(key, value) d[@#key] = @(value);
        IC_RIGHT_BOOL_FIELDS(IC_RIGHT_DEFAULT_BOOL)
#undef IC_RIGHT_DEFAULT_BOOL
#define IC_RIGHT_DEFAULT_NUMBER(key, value, low, high) d[@#key] = @(value);
        IC_RIGHT_NUMBER_FIELDS(IC_RIGHT_DEFAULT_NUMBER)
#undef IC_RIGHT_DEFAULT_NUMBER
        d[IC_RIGHT_SELECTION_KEY] = @"";
        defaults = [d copy];
    });
    return defaults;
}

NSDictionary<NSString *, id> *ICRightNormalize(id input) {
    if (![input isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *raw = input;
    NSDictionary *defaults = ICRightDefaults();
    for (id key in raw) {
        if (![key isKindOfClass:NSString.class] || defaults[key] == nil) return nil;
    }
    NSMutableDictionary *result = [defaults mutableCopy];
#define IC_RIGHT_NORMAL_BOOL(key, initial) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSNumber.class] || !ICRightBoolean([value doubleValue])) return nil; \
        result[@#key] = @([value boolValue]); \
    } \
} while (0);
    IC_RIGHT_BOOL_FIELDS(IC_RIGHT_NORMAL_BOOL)
#undef IC_RIGHT_NORMAL_BOOL
#define IC_RIGHT_NORMAL_NUMBER(key, initial, low, high) do { \
    id value = raw[@#key]; \
    if (value) { \
        if (![value isKindOfClass:NSNumber.class] || !ICRightFinite([value doubleValue])) return nil; \
        result[@#key] = @(ICRightBound([value doubleValue], low, high)); \
    } \
} while (0);
    IC_RIGHT_NUMBER_FIELDS(IC_RIGHT_NORMAL_NUMBER)
#undef IC_RIGHT_NORMAL_NUMBER
    id selection = raw[IC_RIGHT_SELECTION_KEY];
    if (selection) {
        if (![selection isKindOfClass:NSString.class]) return nil;
        if ([selection length] && ([selection length] != 36 || !ICRightUUID([selection UTF8String]))) return nil;
        result[IC_RIGHT_SELECTION_KEY] = [selection lowercaseString];
    }
    return [result copy];
}

static CFStringRef ICRightApplicationID(void) {
    return (__bridge CFStringRef)ICRecordingRightDomain;
}
static BOOL ICRightSynchronize(void) {
    return CFPreferencesSynchronize(ICRightApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}
static NSDictionary *ICRightCopyValues(NSArray *keys) {
    CFDictionaryRef values = CFPreferencesCopyMultiple((__bridge CFArrayRef)keys,
        ICRightApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!values) return @{}; // An absent fixed domain is the valid defaults-only state.
    id raw = CFBridgingRelease(values);
    return [raw isKindOfClass:NSDictionary.class] ? raw : nil;
}
static NSDictionary *ICRightReadLocked(void) {
    if (!ICRightSynchronize()) return nil;
    CFDictionaryRef allValues = CFPreferencesCopyMultiple(NULL, ICRightApplicationID(),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSDictionary *raw = allValues ? CFBridgingRelease(allValues) : ICRightCopyValues(ICRightDefaults().allKeys);
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    for (NSString *key in ICRightDefaults()) if (raw[key]) known[key] = raw[key];
    return ICRightNormalize(known);
}

NSDictionary<NSString *, id> *ICRightRead(void) {
    if (NSThread.isMainThread || !ICDecorationsCanAccessSource()) return nil;
    pthread_mutex_lock(&ICRightMutex);
    NSDictionary *snapshot = ICRightReadLocked();
    pthread_mutex_unlock(&ICRightMutex);
    return snapshot;
}

static BOOL ICRightFailure(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:ICRecordingRightDomain code:code
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}

BOOL ICRightWrite(NSDictionary *patch, NSError **error) {
    if (error) *error = nil;
    if (NSThread.isMainThread)
        return ICRightFailure(error, 1, @"录屏右侧配置必须在后台队列读写。");
    if (!ICDecorationsCanAccessSource())
        return ICRightFailure(error, 2, @"仅允许授权的系统设置与 SpringBoard 访问录屏右侧配置。");
    NSDictionary *validated = ICRightNormalize(patch);
    if (!validated)
        return ICRightFailure(error, 3, @"录屏右侧配置字段、类型或素材 UUID 无效；未保存。");
    if (!patch.count) return YES;

    pthread_mutex_lock(&ICRightMutex);
    if (!ICRightSynchronize()) {
        pthread_mutex_unlock(&ICRightMutex);
        return ICRightFailure(error, 4, @"无法同步录屏右侧配置；未保存。");
    }
    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:patch.count];
    for (NSString *key in patch) [keys addObject:key];
    NSDictionary *current = ICRightCopyValues(keys);
    if (!current) {
        pthread_mutex_unlock(&ICRightMutex);
        return ICRightFailure(error, 5, @"无法读取录屏右侧配置；未保存。");
    }
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (NSString *key in patch) {
        id next = validated[key];
        id old = current[key];
        if (!old || ![old isEqual:next]) changes[key] = next;
    }
    if (!changes.count) {
        pthread_mutex_unlock(&ICRightMutex);
        return YES;
    }
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL,
        ICRightApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICRightSynchronize();
    pthread_mutex_unlock(&ICRightMutex);
    if (!saved) return ICRightFailure(error, 6, @"录屏右侧配置同步失败；未发出变更通知，请重新读取后重试。");
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICRecordingRightChangedNotification, NULL, NULL, true);
    return YES;
}

BOOL ICRightClearSelectionMatchingAsset(NSString *assetID, BOOL *cleared, NSError **error) {
    if (error) *error = nil;
    if (cleared) *cleared = NO;
    if (NSThread.isMainThread)
        return ICRightFailure(error, 7, @"录屏右侧素材选择必须在后台队列清理。");
    if (!ICDecorationsCanAccessSource())
        return ICRightFailure(error, 8, @"仅允许授权的系统设置与 SpringBoard 清理录屏右侧素材选择。");
    NSDictionary *validatedID = ICRightNormalize(@{IC_RIGHT_SELECTION_KEY:assetID ?: @""});
    NSString *canonical = validatedID[IC_RIGHT_SELECTION_KEY];
    if (!canonical.length)
        return ICRightFailure(error, 9, @"素材 UUID 无效；未更改录屏右侧素材选择。");

    pthread_mutex_lock(&ICRightMutex);
    if (!ICRightSynchronize()) {
        pthread_mutex_unlock(&ICRightMutex);
        return ICRightFailure(error, 10, @"无法读取录屏右侧素材选择；已取消素材删除。");
    }
    NSDictionary *current = ICRightCopyValues(@[IC_RIGHT_SELECTION_KEY]);
    if (!current) {
        pthread_mutex_unlock(&ICRightMutex);
        return ICRightFailure(error, 10, @"无法读取录屏右侧素材选择；已取消素材删除。");
    }
    id stored = current[IC_RIGHT_SELECTION_KEY];
    NSString *selected = @"";
    if (stored) {
        NSDictionary *validated = ICRightNormalize(@{IC_RIGHT_SELECTION_KEY:stored});
        if (!validated) {
            pthread_mutex_unlock(&ICRightMutex);
            return ICRightFailure(error, 11, @"录屏右侧素材选择无法验证；已取消素材删除。");
        }
        selected = validated[IC_RIGHT_SELECTION_KEY];
    }
    if ([selected caseInsensitiveCompare:canonical] != NSOrderedSame) {
        pthread_mutex_unlock(&ICRightMutex);
        return YES;
    }
    NSDictionary *changes = @{IC_RIGHT_SELECTION_KEY:@""};
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL,
        ICRightApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICRightSynchronize();
    pthread_mutex_unlock(&ICRightMutex);
    if (!saved)
        return ICRightFailure(error, 12, @"录屏右侧素材选择同步失败；已取消素材删除。");
    if (cleared) *cleared = YES;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICRecordingRightChangedNotification, NULL, NULL, true);
    return YES;
}

BOOL ICRightRestoreSelectionIfEmpty(NSString *assetID, NSError **error) {
    if (error) *error = nil;
    if (NSThread.isMainThread)
        return ICRightFailure(error, 13, @"录屏右侧素材选择必须在后台队列恢复。");
    if (!ICDecorationsCanAccessSource())
        return ICRightFailure(error, 14, @"仅允许授权的系统设置与 SpringBoard 恢复录屏右侧素材选择。");
    NSDictionary *validatedID = ICRightNormalize(@{IC_RIGHT_SELECTION_KEY:assetID ?: @""});
    NSString *canonical = validatedID[IC_RIGHT_SELECTION_KEY];
    if (!canonical.length)
        return ICRightFailure(error, 15, @"素材 UUID 无效；未恢复录屏右侧素材选择。");
    pthread_mutex_lock(&ICRightMutex);
    if (!ICRightSynchronize()) {
        pthread_mutex_unlock(&ICRightMutex);
        return ICRightFailure(error, 16, @"无法读取录屏右侧素材选择；恢复未执行。");
    }
    NSDictionary *current = ICRightCopyValues(@[IC_RIGHT_SELECTION_KEY]);
    if (!current) {
        pthread_mutex_unlock(&ICRightMutex);
        return ICRightFailure(error, 16, @"无法读取录屏右侧素材选择；恢复未执行。");
    }
    id stored = current[IC_RIGHT_SELECTION_KEY];
    NSString *selected = @"";
    if (stored) {
        NSDictionary *validated = ICRightNormalize(@{IC_RIGHT_SELECTION_KEY:stored});
        if (!validated) {
            pthread_mutex_unlock(&ICRightMutex);
            return ICRightFailure(error, 17, @"当前录屏右侧素材选择无法验证；未覆盖。");
        }
        selected = validated[IC_RIGHT_SELECTION_KEY];
    }
    if (selected.length && [selected caseInsensitiveCompare:canonical] != NSOrderedSame) {
        pthread_mutex_unlock(&ICRightMutex);
        return YES; // A newer independent choice wins; never overwrite it.
    }
    if ([selected caseInsensitiveCompare:canonical] == NSOrderedSame) {
        pthread_mutex_unlock(&ICRightMutex);
        return YES;
    }
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)@{IC_RIGHT_SELECTION_KEY:canonical}, NULL,
        ICRightApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL saved = ICRightSynchronize();
    pthread_mutex_unlock(&ICRightMutex);
    if (!saved) return ICRightFailure(error, 18, @"录屏右侧素材选择恢复同步失败。");
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICRecordingRightChangedNotification, NULL, NULL, true);
    return YES;
}
