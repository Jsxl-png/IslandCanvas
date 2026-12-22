// SPDX-License-Identifier: MIT
#import "ICExpandedListController.h"
#import "ICLibraryController.h"
#import "../Shared/ICShared.h"
#import "../Shared/ICExpandedDiagnostics.h"
#import "../Shared/ICBuildVersion.h"
#import "../Shared/ICWaveformDiagnostics.h"
#import <notify.h>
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
    id subtreeResult = raw[@"subtreeResult"];
    if ([subtreeResult isKindOfClass:NSString.class]) {
        for (unsigned result = ICWNotSampled; result <= ICWLayerBudget; ++result) {
            const char *name = ICWName(result);
            if (name && [subtreeResult isEqualToString:[NSString stringWithUTF8String:name]]) {
                safe[@"subtreeResult"] = subtreeResult; break;
            }
        }
    }
    /* These two fields form one bounded observation, never permission. */
    id checked = raw[@"subtreeContainerChecked"], passed = raw[@"subtreeContainerPassed"];
    if ([checked isKindOfClass:NSNumber.class] && [passed isKindOfClass:NSNumber.class] &&
        ICWContainerMasksValid([checked doubleValue],[passed doubleValue])) {
        safe[@"subtreeContainerChecked"] = checked; safe[@"subtreeContainerPassed"] = passed;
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
        @"bridgeAwaitingAck", @"bridgeAckRequired", @"requestPersisted", @"requestNotified",
        @"subtreeSampleTimestamp", @"subtreeViews", @"subtreeLayers", @"subtreeDepth", @"subtreeFlags"]) {
        id value = raw[key];
        if (![value isKindOfClass:NSNumber.class]) continue;
        double number = [value doubleValue];
        if (!isfinite(number) || ([key hasPrefix:@"subtree"] && !ICWScalarValid(key.UTF8String,number))) continue;
        safe[key] = value;
    }
    return safe.count ? [safe copy] : nil;
}

// Unauthenticated hints: never display authorization or proof of process identity.
static NSDictionary *ICExpandedHint(unsigned kind, NSTimeInterval now) {
    const char *topics[] = {ICD_REQUEST_TOPIC,ICD_READ_TOPIC,ICD_HEALTH_TOPIC,ICD_CAPABILITY_TOPIC,ICD_OWN_INIT_TOPIC};
    if (kind >= 5) return @{};
    int token = -1; uint64_t packet = 0;
    if (notify_register_check(topics[kind],&token) != NOTIFY_STATUS_OK) return @{@"state":@"unavailable"};
    uint32_t result = notify_get_state(token,&packet);
    notify_cancel(token);
    if (result != NOTIFY_STATUS_OK || !ICDValid(packet,kind)) return @{@"state":@"no-valid-sample"};
    uint32_t stamp = (uint32_t)(packet>>32);
    unsigned build = (unsigned)((packet>>24)&255u);
    BOOL fresh = isfinite(now) && now > 0 && now <= UINT32_MAX && ICDFresh(packet,kind,(uint32_t)now);
    NSMutableDictionary *hint = [@{@"state":fresh ? @"recent-unverified-hint" : @"stale-or-future-hint",
        @"fresh":@(fresh), @"timestamp":@(stamp), @"ageSeconds":@(floor(now)-(double)stamp),
        @"reportedBuild":@(build), @"identityAuthenticated":@NO} mutableCopy];
    if (kind < 2) {
        hint[@"stage"] = @(ICDName(kind,(unsigned)((packet>>20)&15u)));
        hint[@"rootStage"] = @(ICDName(2,(unsigned)((packet>>16)&15u)));
        hint[@"rootError"] = @(ICDName(3,(unsigned)((packet>>12)&15u)));
        unsigned flags = (unsigned)(packet&31u);
        hint[@"requestPersistedAtSample"] = @((flags&ICDPersisted)!=0);
        hint[@"requestNotifiedAtSample"] = @((flags&ICDNotified)!=0);
        hint[@"ackRequiredAtSample"] = @((flags&ICDAckRequired)!=0);
        hint[@"awaitingBridgeAtSample"] = @((flags&ICDAwaiting)!=0);
        hint[@"bridgeFreshAtSample"] = @((flags&ICDBridgeFresh)!=0);
    } else if (kind == 2) {
        hint[@"reason"] = @(ICDName(4,(unsigned)((packet>>18)&63u)));
        hint[@"hostCountCapped63"] = @((packet>>12)&63u);
        unsigned flags = (unsigned)(packet&1023u);
        NSArray *names = @[@"adoptedEnabled",@"adoptedAsset",@"playbackAllowed",@"locked",@"ready",@"hidden",@"outputVisible",@"bridgeFresh",@"rootHook",@"waveHook"];
        for (unsigned i=0; i<names.count; ++i) hint[names[i]] = @((flags&(1u<<i))!=0);
    } else if (kind == 3) {
        hint[@"observedRootCountCapped63"] = @((packet>>16)&63u);
        unsigned selected = (unsigned)((packet>>22)&3u);
        hint[@"sampleSelection"] = @[@"none",@"first-observed",@"window-visible"][selected];
        unsigned flags = ICDCapabilityFlags(packet);
        NSArray *names = @[@"rootObserved",@"rootBoundsEligible",@"rootVisible",@"controllerGetter",@"controllerClass",@"controllerDirectOwner",@"semanticGetters",@"expanded",@"onScreen",@"waveGetter",@"waveClass",@"waveDescendant",@"waveVisible",@"waveRectEligible"];
        for (unsigned i=0; i<names.count; ++i) hint[names[i]] = @((flags&(1u<<i))!=0);
        hint[@"displayAuthorization"] = @"none-read-only-capabilities";
    } else {
        hint[@"stage"] = @(ICDName(5,(unsigned)((packet>>19)&31u)));
        hint[@"error"] = @(ICDName(6,(unsigned)((packet>>15)&15u)));
        hint[@"attemptCountCapped7"] = @((packet>>12)&7u);
        unsigned flags = (unsigned)(packet&1023u);
        NSArray *names = @[@"errnoKnown",@"retryable",@"pinned",@"homeApplication",@"homeMobile",@"cacheURLPresent",@"cacheRelated",@"waiting",@"retriesExhausted",@"delayedAckRequired"];
        for (unsigned i=0; i<names.count; ++i) hint[names[i]] = @((flags&(1u<<i))!=0);
        // A successful pin may be old: this timestamps the initialization attempt,
        // not ongoing liveness. Notify contents never establish identity or access.
        hint[@"sampleSemantics"] = @"initialization-attempt-not-heartbeat";
    }
    return hint;
}
static NSDictionary *ICExpandedReadStatusAt(NSString *path) {
    uint8_t bytes[ICExpandedStatusLimit + 1];
    ssize_t count = ICReadExpandedStatusBytes(path.fileSystemRepresentation,bytes,sizeof(bytes));
    NSData *data = count > 0 ? [NSData dataWithBytes:bytes length:(NSUInteger)count] : nil;
    id parsed = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    return ICExpandedSafeStatus(parsed);
}
static NSString *ICExpandedBoundedVersion(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 64) return nil;
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"].invertedSet;
    return [value rangeOfCharacterFromSet:invalid].location == NSNotFound ? value : nil;
}
static NSDictionary *ICExpandedDiskBundleMetadata(NSBundle *bundle) {
    /* Bypass NSBundle's infoDictionary cache. This reads bounded metadata only,
     * never certifies the on-disk executable or a running host's identity. */
    NSString *path = [bundle.bundlePath stringByAppendingPathComponent:@"Info.plist"];
    uint8_t bytes[ICExpandedStatusLimit + 1];
    ssize_t count = path.length ? ICReadExpandedStatusBytes(path.fileSystemRepresentation,
        bytes, sizeof(bytes)) : -1;
    id parsed = count > 0 ? [NSPropertyListSerialization propertyListWithData:
        [NSData dataWithBytes:bytes length:(NSUInteger)count] options:0 format:NULL error:NULL] : nil;
    NSMutableDictionary *result = [@{@"state":@"unreadable-or-invalid", @"source":@"direct-bounded-Info.plist-read",
        @"packagePayloadVerified":@NO} mutableCopy];
    if (![parsed isKindOfClass:NSDictionary.class]) return result;
    for (NSString *key in @[@"CFBundleShortVersionString", @"CFBundleVersion"]) {
        if (!ICExpandedBoundedVersion(parsed[key])) return result;
    }
    result[@"state"] = @"read-metadata-not-executable";
    result[@"version"] = parsed[@"CFBundleShortVersionString"];
    result[@"build"] = parsed[@"CFBundleVersion"];
    return [result copy];
}
static NSDictionary *ICExpandedFileEvidence(NSDictionary *status, NSTimeInterval now, NSString *reporter) {
    if (!status) return @{@"state":@"no-readable-record",@"currentProcessVersionConfirmed":@NO};
    double stamp = [status[@"timestamp"] doubleValue], age = now-stamp;
    BOOL recent = stamp > 0 && isfinite(age) && age >= 0 && age <= 10;
    BOOL same = [status[@"version"] isEqualToString:reporter];
    return @{@"state":recent ? @"recent-file-snapshot-not-live" : @"old-or-future-file-snapshot",
        @"ageSeconds":@(isfinite(age) ? age : -1), @"freshFileSnapshot":@(recent),
        @"matchesCompiledReporterVersion":@(same),
        @"currentProcessVersionConfirmed":@NO, @"snapshot":status};
}

static NSDictionary *ICExpandedPreferenceDefaults(void) {
    return @{ @"expandedEnabled": @NO, @"expandedSelectedID": @"", @"expandedSpeed": @1,
             @"expandedSize": @28, @"expandedOffsetX": @0, @"expandedOffsetY": @0,
             @"expandedOpacity": @1, @"expandedFitMode": @0, @"expandedShowWhenPaused": @NO,
             @"expandedRotateArtwork": @NO, @"expandedRotationDuration": @8,
             @"expandedRightEnabled": @NO, @"expandedRightSelectedID": @"", @"expandedRightSpeed": @1,
             @"expandedRightSize": @28, @"expandedRightOffsetX": @0, @"expandedRightOffsetY": @0,
             @"expandedRightOpacity": @1, @"expandedRightFitMode": @0, @"expandedRightShowWhenPaused": @NO,
             @"expandedRightRotateArtwork": @NO, @"expandedRightRotationDuration": @8};
}

@implementation ICExpandedListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"展开态独立设置";
}
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"Expanded" target:self];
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
                             @"expandedRotationDuration": @[@2, @30],
                             @"expandedRightSpeed": @[@0.25, @4], @"expandedRightSize": @[@16, @64],
                             @"expandedRightOffsetX": @[@(-120), @120], @"expandedRightOffsetY": @[@(-60), @160],
                             @"expandedRightOpacity": @[@0, @1], @"expandedRightFitMode": @[@0, @1],
                             @"expandedRightRotationDuration": @[@2, @30]};
    NSArray *range = ranges[key];
    if (range) {
        if (![value respondsToSelector:@selector(doubleValue)]) return;
        double number = [value doubleValue];
        if (!isfinite(number)) return;
        number = fmin([range[1] doubleValue], fmax([range[0] doubleValue], number));
        if ([key isEqualToString:@"expandedFitMode"]) number = round(number);
        value = @(number);
    } else if ([key isEqualToString:@"expandedSelectedID"] || [key isEqualToString:@"expandedRightSelectedID"]) {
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
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSString *reporter = @IC_BUILD_VERSION;
    NSBundle *reporterBundle = [NSBundle bundleForClass:ICExpandedListController.class];
    NSString *bundleVersion = ICExpandedBoundedVersion([reporterBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]) ?: @"unknown";
    NSString *bundleBuild = ICExpandedBoundedVersion([reporterBundle objectForInfoDictionaryKey:@"CFBundleVersion"]) ?: @"unknown";
    NSDictionary *diskMetadata = ICExpandedDiskBundleMetadata(reporterBundle);
    NSDictionary *settings = ICReadSettings();
    NSString *source = ICRootDirectory();
    NSDictionary *lastExpanded = ICExpandedReadStatusAt([source stringByAppendingPathComponent:@"expanded-runtime-status.plist"]);
    NSDictionary *lastCompact = ICExpandedReadStatusAt([source stringByAppendingPathComponent:@"runtime-status.plist"]);
    NSDictionary *request = ICExpandedHint(0,now), *read = ICExpandedHint(1,now);
    NSDictionary *health = ICExpandedHint(2,now), *capability = ICExpandedHint(3,now);
    NSDictionary *ownCacheInitialization = ICExpandedHint(4,now);
    NSDictionary *report = @{@"reportSchema":@2, @"generatedAt":@(now),
        @"reporter":@{@"compiledVersion":reporter, @"compiledBuild":@(IC_BUILD_NUMBER)},
        @"loadedPreferencesBundleMetadata":@{@"source":@"NSBundle-metadata-cache-possible",
            @"version":bundleVersion, @"build":bundleBuild},
        @"diskPreferencesBundleMetadata":diskMetadata,
        @"diskPackage":@{@"state":@"not-inspected-by-reporter", @"packagePayloadVerified":@NO},
        @"sourceConfiguration":@{@"expandedEnabled":@([settings[@"expandedEnabled"] boolValue]),
            @"expandedSelectionPresent":@([settings[@"expandedSelectedID"] length] > 0),
            @"expandedRightEnabled":@([settings[@"expandedRightEnabled"] boolValue]),
            @"expandedRightSelectionPresent":@([settings[@"expandedRightSelectedID"] length] > 0),
            @"activeProfile":[settings[@"expandedRightEnabled"] boolValue] ? @"expanded-right" :
                ([settings[@"expandedEnabled"] boolValue] ? @"expanded-general" : @"none")},
        @"liveDiagnosticHints":@{@"request":request,@"read":read,@"health":health,@"hostCapabilities":capability,
            @"ownCacheInitialization":ownCacheInitialization},
        @"lastRelayedExpandedFile":ICExpandedFileEvidence(lastExpanded,now,reporter),
        @"lastCompactFile":ICExpandedFileEvidence(lastCompact,now,reporter),
        @"limits":@"Notify hints are unauthenticated and sampled separately; files are snapshots, not current process identity. No diagnostic grants display permission. Own-cache initialization timestamps describe attempts, not heartbeats."};
    NSData *json = [NSJSONSerialization isValidJSONObject:report] ?
        [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:NULL] : nil;
    NSString *diagnostics = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
    NSString *live = [health[@"fresh"] boolValue] ? [NSString stringWithFormat:@"最近提示：build %@，%@（未认证）",health[@"reportedBuild"],health[@"reason"]] :
        @"当前展开宿主版本未确认：没有近期有效提示；可能尚未加载、通知访问受限，或宿主需要刷新。";
    NSString *profile = [settings[@"expandedRightEnabled"] boolValue] ? @"右侧优先" :
        ([settings[@"expandedEnabled"] boolValue] ? @"通用展开态" : @"无模式");
    NSString *message = [NSString stringWithFormat:@"报告器编译版本：%@\nBundle 元数据：%@（可能缓存）\n磁盘元数据：%@（不是可执行文件认证）\n源设置：通用展开%@／%@；右侧独立%@／%@；有效优先级：%@\n%@\n请求：%@ / %@ / %@\n读取：%@ / %@ / %@\nown-cache 初始化：%@ / %@（独立样本，非心跳，未认证）\n旧文件：%@\n\n源设置与宿主已采用状态分开记录；旧文件不代表当前进程。版本与新鲜度分开，任何诊断都不授予显示权限。",reporter,bundleVersion,diskMetadata[@"version"] ?: diskMetadata[@"state"],
        [settings[@"expandedEnabled"] boolValue] ? @"已开" : @"未开",[settings[@"expandedSelectedID"] length] ? @"已选素材" : @"未选素材",
        [settings[@"expandedRightEnabled"] boolValue] ? @"已开" : @"未开",[settings[@"expandedRightSelectedID"] length] ? @"已选素材" : @"未选素材",profile,live,
        request[@"stage"] ?: request[@"state"],request[@"rootStage"] ?: @"unknown",request[@"rootError"] ?: @"unknown",
        read[@"stage"] ?: read[@"state"],read[@"rootStage"] ?: @"unknown",read[@"rootError"] ?: @"unknown",
        ownCacheInitialization[@"stage"] ?: ownCacheInitialization[@"state"],ownCacheInitialization[@"error"] ?: @"unknown",lastExpanded[@"version"] ?: @"无记录"];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"展开右侧·分层诊断" message:message preferredStyle:UIAlertControllerStyleAlert];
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
- (void)openRightLibrary {
    ICLibraryController *library = [[ICLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    library.expandedRightSelection = YES;
    [self.navigationController pushViewController:library animated:YES];
}
@end

@implementation ICExpandedRightListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"展开态右侧音波独立设置";
}
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"ExpandedRight" target:self];
    return [super specifiers];
}
- (void)openLibrary { [self openRightLibrary]; }
@end
