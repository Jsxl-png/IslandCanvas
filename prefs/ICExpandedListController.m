// SPDX-License-Identifier: MIT
#import "ICExpandedListController.h"
#import "ICLibraryController.h"
#import "../Shared/ICShared.h"
#import <Preferences/PSSpecifier.h>
#import <math.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>

// Keep the descriptor from open through validation and reading: no path-based
// re-open after a stat check. One extra byte detects growth beyond the limit.
enum { ICExpandedStatusLimit = 16384 };
static ssize_t ICReadExpandedStatusBytes(const char *path, uint8_t *bytes, size_t capacity) {
    if (!path || !bytes || capacity != ICExpandedStatusLimit + 1) return -1;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) < 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > ICExpandedStatusLimit) {
        close(fd);
        return -1;
    }
    size_t total = 0;
    while (total < capacity) {
        ssize_t count = read(fd, bytes + total, capacity - total);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) { close(fd); return -1; }
        if (count == 0) break;
        total += (size_t)count;
    }
    close(fd);
    return total > 0 && total <= ICExpandedStatusLimit ? (ssize_t)total : -1;
}

// Only schema-defined, bounded scalars reach the UI/clipboard. Do not forward
// unknown fields or nested objects (song metadata, names, IDs, paths, etc.).
static NSDictionary *ICExpandedSafeStatus(id parsed) {
    if (![parsed isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *raw = parsed;
    NSMutableDictionary *safe = [NSMutableDictionary dictionary];
    NSDictionary *characters = @{
        @"version": @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-",
        @"reason": @"abcdefghijklmnopqrstuvwxyz0123456789-",
        @"bridgeReadState": @"abcdefghijklmnopqrstuvwxyz-",
        @"requestStage": @"abcdefghijklmnopqrstuvwxyz-",
        @"targetClass": @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.$",
        @"containerBounds": @"0123456789{}.,-+ none"
    };
    for (NSString *key in characters) {
        id value = raw[key];
        NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:characters[key]].invertedSet;
        if ([value isKindOfClass:NSString.class] && [value length] > 0 && [value length] <= 128 &&
            [value rangeOfCharacterFromSet:invalid].location == NSNotFound) safe[key] = value;
    }
    /* Schema 3 is a closed vocabulary, not arbitrary caller error text. */
    NSDictionary *categories = @{
        @"requestRootStage":@[@"not-attempted", @"path", @"container-shape", @"container-open", @"container-identity", @"library-open", @"caches-open", @"mirror-open", @"mirror-create", @"mirror-stat", @"mirror-mode", @"mirror-owner", @"ready"],
        @"readRootStage":@[@"not-attempted", @"path", @"container-shape", @"container-open", @"container-identity", @"library-open", @"caches-open", @"mirror-open", @"mirror-create", @"mirror-stat", @"mirror-mode", @"mirror-owner", @"ready"],
        @"requestRootError":@[@"none", @"denied", @"missing", @"symlink", @"not-directory", @"invalid", @"changed", @"io", @"resource", @"unsupported", @"other"],
        @"readRootError":@[@"none", @"denied", @"missing", @"symlink", @"not-directory", @"invalid", @"changed", @"io", @"resource", @"unsupported", @"other"],
        @"readStage":@[@"not-read", @"thread", @"process", @"open-root", @"endpoint-before", @"shared-read", @"endpoint-after", @"root-reopen", @"root-identity", @"asset-identity", @"final-lock", @"final-snapshot", @"ack-format", @"success"]
    };
    [categories enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSArray *allowed, BOOL *stop) {
        (void)stop;
        id value = raw[key];
        if ([value isKindOfClass:NSString.class] && [allowed containsObject:value]) safe[key] = value;
    }];
    for (NSString *key in @[@"diagnosticSchema", @"timestamp", @"enabled", @"assetSelected", @"playbackAllowed",
        @"locked", @"hostCount", @"ready", @"hidden", @"outputVisible", @"bridgeFresh", @"rootHook", @"waveHook",
        @"bridgeAwaitingAck", @"bridgeAckRequired", @"requestPersisted", @"requestNotified"]) {
        id value = raw[key];
        if ([value isKindOfClass:NSNumber.class] && isfinite([value doubleValue])) safe[key] = value;
    }
    return safe.count ? [safe copy] : nil;
}

static NSDictionary *ICExpandedPreferenceDefaults(void) {
    return @{@"expandedEnabled": @NO, @"expandedSelectedID": @"", @"expandedSpeed": @1,
             @"expandedSize": @28, @"expandedOffsetX": @0, @"expandedOffsetY": @0,
             @"expandedOpacity": @1, @"expandedFitMode": @0, @"expandedShowWhenPaused": @NO,
             @"expandedRotateArtwork": @NO, @"expandedRotationDuration": @8};
}

@implementation ICExpandedListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"展开态独立设置";
}
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"Expanded" target:self];
    // Preserve the parent's dynamic slider heights and Class/string cellClass guard.
    return [super specifiers];
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    id fallback = key.length ? ICExpandedPreferenceDefaults()[key] : nil;
    if (!fallback) return nil;
    return ICReadSettings()[key] ?: fallback;
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || !ICExpandedPreferenceDefaults()[key] || !value) return;
    NSDictionary *ranges = @{@"expandedSpeed": @[@0.25, @4], @"expandedSize": @[@16, @64],
                             @"expandedOffsetX": @[@(-120), @120], @"expandedOffsetY": @[@(-60), @160],
                             @"expandedOpacity": @[@0, @1], @"expandedFitMode": @[@0, @1],
                             @"expandedRotationDuration": @[@2, @30]};
    NSArray *range = ranges[key];
    if (range) {
        if (![value respondsToSelector:@selector(doubleValue)]) return;
        double number = [value doubleValue];
        if (!isfinite(number)) return;
        number = fmin([range[1] doubleValue], fmax([range[0] doubleValue], number));
        if ([key isEqualToString:@"expandedFitMode"]) number = round(number);
        value = @(number);
    } else if ([key isEqualToString:@"expandedSelectedID"]) {
        if (![value isKindOfClass:NSString.class]) return;
    } else {
        if (![value respondsToSelector:@selector(boolValue)]) return;
        value = @([value boolValue]);
    }
    // Parent writes only this key through Shared and retains its save-error UI.
    // Never remap to compact keys or make expandedEnabled depend on enabled.
    [super setPreferenceValue:value specifier:specifier];
}
- (void)showExpandedRuntimeStatus {
    if (self.presentedViewController) return;
    NSString *path = [ICRootDirectory() stringByAppendingPathComponent:@"expanded-runtime-status.plist"];
    uint8_t bytes[ICExpandedStatusLimit + 1];
    ssize_t count = ICReadExpandedStatusBytes(path.fileSystemRepresentation, bytes, sizeof(bytes));
    NSData *data = count > 0 ? [NSData dataWithBytes:bytes length:(NSUInteger)count] : nil;
    id parsed = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    NSDictionary *status = ICExpandedSafeStatus(parsed);
    NSData *json = status && [NSJSONSerialization isValidJSONObject:status] ?
        [NSJSONSerialization dataWithJSONObject:status options:NSJSONWritingPrettyPrinted error:NULL] : nil;
    NSString *diagnostics = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
    NSString *message = diagnostics ?: @"尚未载入展开态进程，或正在等待桥同步。请先播放音乐并展开展示音乐岛后重试。";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"展开态运行状态" message:message preferredStyle:UIAlertControllerStyleAlert];
    if (diagnostics.length) [alert addAction:[UIAlertAction actionWithTitle:@"复制展开态诊断" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = diagnostics;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)openLibrary {
    ICLibraryController *library = [[ICLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    library.expandedSelection = YES;
    [self.navigationController pushViewController:library animated:YES];
}
@end
