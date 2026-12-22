// SPDX-License-Identifier: MIT
#import "ICDecorationsListController.h"
#import "ICDecorationMaterialController.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICRecordingRightStore.h"
#import "../Shared/ICShared.h"
#import "../Shared/ICBuildVersion.h"
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import <UIKit/UIKit.h>
#import <notify.h>
#import <math.h>

// Existing cell is implemented in ICRootListController.m. Only declare the
// surface reused here; do not change that implementation or its old behavior.
@interface ICSliderCell : PSTableCell
@property(nonatomic, strong) UILabel *valueLabel;
@property(nonatomic, strong) UISlider *slider;
- (void)updateValue;
- (void)changed:(UISlider *)slider;
- (void)commit:(UISlider *)slider;
@end
@interface ICDecorationSliderCell : ICSliderCell
@end
@implementation ICDecorationSliderCell
- (void)updateValue {
    self.valueLabel.text = [NSString stringWithFormat:@"%.2f", self.slider.value];
    self.slider.accessibilityValue = self.valueLabel.text;
}
- (void)changed:(UISlider *)slider {
    slider.value = fmin(slider.maximumValue, fmax(slider.minimumValue,
        round(slider.value * 100.0) / 100.0));
    [self updateValue];
    if (!slider.tracking) [self commit:slider];
}
- (void)commit:(UISlider *)slider {
    // Canonical doubles avoid float noise versus the precise-number editor.
    // The inherited touch-up/cancel targets already call this method.
    double low = [[self.specifier propertyForKey:@"min"] doubleValue];
    double high = [[self.specifier propertyForKey:@"max"] doubleValue];
    double value = fmin(high, fmax(low, round(slider.value * 100.0) / 100.0));
    [(ICDecorationsListController *)self.specifier.target setPreferenceValue:@(value) specifier:self.specifier];
}
@end

// Recovered page's labelled, precise value affordance, isolated to the new
// recording-right sliders so the pre-existing pages retain their old cells.
@interface ICRecordingRightSliderCell : ICDecorationSliderCell
@end
@implementation ICRecordingRightSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (!self) return nil;
    self.valueLabel.userInteractionEnabled = YES;
    [self.valueLabel addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(beginPreciseInput:)]];
    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(beginPreciseInput:)];
    [self.valueLabel addGestureRecognizer:longPress];
    return self;
}
- (void)beginPreciseInput:(id)sender {
    if ([sender isKindOfClass:UILongPressGestureRecognizer.class] &&
        ((UILongPressGestureRecognizer *)sender).state != UIGestureRecognizerStateBegan) return;
    UIResponder *responder = self;
    while (responder && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
    UIViewController *host = (UIViewController *)responder;
    if (!host || host.presentedViewController) return;
    double low = [[self.specifier propertyForKey:@"min"] doubleValue];
    double high = [[self.specifier propertyForKey:@"max"] doubleValue];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:self.specifier.name
        message:[NSString stringWithFormat:@"范围 %.2f ～ %.2f", low, high]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        field.text = [NSString stringWithFormat:@"%.4f", self.slider.value];
        field.accessibilityLabel = self.specifier.name;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *raw = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSScanner *scanner = [NSScanner scannerWithString:raw ?: @""];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        double number = 0;
        BOOL valid = raw.length && [scanner scanDouble:&number] && scanner.isAtEnd && isfinite(number);
        if (!valid) return;
        number = fmin(high, fmax(low, number));
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) cell = weakSelf;
            if (!cell) return;
            cell.slider.value = number;
            [cell updateValue];
            [(ICDecorationsListController *)cell.specifier.target setPreferenceValue:@(number) specifier:cell.specifier];
        });
    }]];
    [host presentViewController:alert animated:YES completion:nil];
}
@end

// Reads and writes share a process-local serial queue across the panes.
// Each controller admits at most one I/O operation and one bounded pending
// dictionary (plus a bounded stop-command fence); never one block per event.
// CFPreferences I/O never runs from a UI getter or on the main thread here.
static dispatch_queue_t ICDecorationPreferencesQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.jsxl.islandcanvas.decorations.prefs", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
static BOOL ICDecorationIsStopCommand(NSString *key, id value) {
    static NSSet *stopKeys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        stopKeys = [NSSet setWithArray:@[@"enabled", @"recordingEnabled", @"recordingRightEnabled", @"recordingShortcutSyncMaterial", @"heartbeatEnabled", @"recordingRightHeartbeatEnabled",
            @"albumModuleEnabled", @"albumEnabled", @"albumReplacementEnabled", @"albumExpandedEnabled",
            @"albumExpandedReplacementEnabled", @"albumExpandedSyncPlayback", @"albumExpandedHeartbeatEnabled",
            @"albumHideBackdrop", @"albumRotation", @"albumExpandedRotation", @"albumExpandedHideBackdrop", @"albumExpandedRotationDirection", @"albumExpandedOpacity",
            @"albumSyncPlayback", @"albumHeartbeatEnabled", @"rotationDirection", @"albumRotationDirection"]];
    });
    return [stopKeys containsObject:key] && [value doubleValue] == 0;
}
static BOOL ICDecorationPageUsesRightStore(NSString *pageName) {
    return [@[@"RecordingRight", @"RecordingRightAnimation", @"RecordingRightPosition"] containsObject:pageName];
}
static NSDictionary *ICDecorationPageDefaults(BOOL recordingRight) {
    return recordingRight ? ICRightDefaults() : ICDecorationDefaults();
}
static NSDictionary *ICReadDecorationPage(BOOL recordingRight) {
    return recordingRight ? ICRightRead() : ICReadDecorations();
}
static NSDictionary *ICNormalizeDecorationPage(BOOL recordingRight, id patch) {
    return recordingRight ? ICRightNormalize(patch) : ICNormalizeDecorations(patch);
}
static BOOL ICWriteDecorationPage(BOOL recordingRight, NSDictionary *patch, NSError **error) {
    return recordingRight ? ICRightWrite(patch, error) : ICWriteDecorations(patch, error);
}
@interface ICDecorationsListController ()
@property(nonatomic, copy) NSDictionary *decorationSnapshot;
@property(nonatomic, copy) NSDictionary *confirmedDecorationSnapshot;
@property(nonatomic, strong) NSMutableDictionary *pendingDecorationPatch;
@property(nonatomic, strong) NSMutableDictionary *pendingDecorationStops;
@property(nonatomic, readonly) NSUInteger pendingWrites;
@property(nonatomic) BOOL decorationWriteInFlight;
@property(nonatomic) BOOL decorationReadInFlight;
@property(nonatomic) BOOL decorationDrainScheduled;
@property(nonatomic) BOOL decorationRefreshRequested;
@property(nonatomic) BOOL decorationNeedsReload;
@property(nonatomic) NSUInteger refreshGeneration;
@property(nonatomic) int decorationNotifyToken;
@property(nonatomic) BOOL hasDecorationNotifyToken;
@property(nonatomic) BOOL sourceReadFailed;
@property(nonatomic, copy) NSString *pendingDecorationError;
@property(nonatomic, weak) UINavigationController *decorationErrorNavigationController;
- (void)drainDecorationIO;
- (void)scheduleDecorationIO;
- (void)flushDecorationEdits;
- (void)presentPendingDecorationError;
@end

static BOOL ICFiniteDiagnosticNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]);
}
static NSDictionary *ICRecordingRuntimeAssessment(NSDictionary *runtime, NSString *reporterBuild) {
    id schema = runtime[@"schema"];
    id build = runtime[@"build"];
    id timestamp = runtime[@"timestamp"];
    BOOL schemaValid = [schema isKindOfClass:NSNumber.class] && [schema integerValue] == 1;
    BOOL buildPresent = [build isKindOfClass:NSString.class] && [build length] != 0;
    BOOL timestampValid = ICFiniteDiagnosticNumber(timestamp) && [timestamp doubleValue] > 0;
    BOOL buildMatches = buildPresent && [build isEqualToString:reporterBuild];
    NSString *state = !schemaValid || !buildPresent || !timestampValid ? @"invalid" :
        (buildMatches ? @"available" : @"build-mismatch");
    NSString *reason = !schemaValid ? @"schema-invalid" :
        (!buildPresent ? @"runtime-build-missing" :
        (!timestampValid ? @"timestamp-invalid" :
        (buildMatches ? @"validated-fields-only" : @"runtime-build-differs-from-reporter")));
    NSMutableDictionary *assessment = [@{
        @"state":state, @"reason":reason,
        @"schemaValid":@(schemaValid), @"reporterBuild":reporterBuild,
        @"runtimeBuild":buildPresent ? build : @"",
        @"runtimeBuildMatchesReporter":@(buildMatches),
        @"timestampValid":@(timestampValid),
        @"freshness":timestampValid ? @"unknown" : @"invalid",
        @"freshnessReason":timestampValid ? @"event-driven-snapshot-has-no-heartbeat" : @"timestamp-missing-or-nonfinite"
    } mutableCopy];
    if (timestampValid) {
        double age = NSDate.date.timeIntervalSince1970 - [timestamp doubleValue];
        if (isfinite(age)) {
            assessment[@"sampleAgeSeconds"] = @(age);
            if (age < -300) assessment[@"freshnessReason"] = @"clock-skew-or-future-timestamp";
        }
    }
    return assessment;
}

@implementation ICDecorationsListController
- (NSString *)pageName { return @"RecordingStyle"; }
- (void)showRecordingPointDiagnostics {
    NSString *path = [ICRootDirectory() stringByAppendingPathComponent:@"recording-points-status.plist"];
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path];
    NSError *readError = nil, *parseError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&readError];
    id propertyList = data ? [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:&parseError] : nil;
    NSDictionary *runtime = [propertyList isKindOfClass:NSDictionary.class] ? propertyList : nil;
    NSDictionary *settings = self.decorationSnapshot ?: ICDecorationDefaults();
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    report[@"settings"] = @{
        @"recordingEnabled":@([settings[@"recordingEnabled"] boolValue]),
        @"syncMaterial":@([settings[@"recordingShortcutSyncMaterial"] boolValue]),
        @"selected":@([settings[@"recordingSelectedID"] length] != 0),
        @"shortcutScale":settings[@"shortcutScale"] ?: @1,
        @"leftScale":settings[@"ccLeftScale"] ?: @1,
        @"rightScale":settings[@"ccRightScale"] ?: @1
    };
    NSString *reporterBuild = @IC_BUILD_VERSION;
    report[@"reporter"] = @{ @"build":reporterBuild, @"page":@"RecordingStyle" };
    NSDictionary *assessment = nil;
    NSDictionary *runtimeFallback = nil;
    if (runtime) {
        assessment = ICRecordingRuntimeAssessment(runtime, reporterBuild);
    } else if (!data) {
        NSString *reason = !exists ? @"missing-runtime-status" :
            (readError ? @"runtime-status-read-failed" : @"runtime-status-empty");
        assessment = @{ @"state":@"unavailable", @"reason":reason,
            @"freshness":@"unknown", @"reporterBuild":reporterBuild };
        runtimeFallback = @{ @"state":@"unavailable", @"reason":reason };
    } else if (parseError) {
        assessment = @{ @"state":@"invalid", @"reason":@"plist-invalid",
            @"freshness":@"invalid", @"reporterBuild":reporterBuild };
        runtimeFallback = @{ @"state":@"invalid", @"reason":@"plist-invalid" };
    } else {
        assessment = @{ @"state":@"invalid", @"reason":@"runtime-not-dictionary",
            @"freshness":@"invalid", @"reporterBuild":reporterBuild };
        runtimeFallback = @{ @"state":@"invalid", @"reason":@"runtime-not-dictionary" };
    }
    report[@"runtime"] = runtime ?: runtimeFallback;
    report[@"runtimeAssessment"] = assessment;
    NSData *json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:NULL];
    NSString *text = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"诊断生成失败";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"录屏点诊断" message:text preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制诊断" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = text;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:self.pageName target:self];
    return _specifiers;
}
- (NSUInteger)pendingWrites {
    return (self.decorationWriteInFlight ? 1 : 0) +
        ((self.pendingDecorationPatch.count || self.pendingDecorationStops.count) ? 1 : 0);
}
- (void)updateDecorationPrompt {
    self.navigationItem.prompt = self.pendingDecorationError ?: (self.sourceReadFailed ?
        @"独立源配置暂不可读；保存时会重新验证" : nil);
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if (!self.decorationSnapshot) self.decorationSnapshot = ICDecorationPageDefaults(ICDecorationPageUsesRightStore(self.pageName));
    self.title = [self.pageName isEqualToString:@"ExpandedAlbumStyle"] ? @"展开态专辑独立设置" :
        ([self.pageName isEqualToString:@"AlbumStyle"] ? @"专辑样式独立设置" :
        ([self.pageName isEqualToString:@"RecordingRight"] ? @"录屏右侧独立设置" :
        ([self.pageName isEqualToString:@"RecordingRightAnimation"] ? @"右侧指示点动画" :
        ([self.pageName isEqualToString:@"RecordingRightPosition"] ? @"右侧位置大小调节" : @"录屏点样式独立设置"))));
    __weak typeof(self) weakSelf = self;
    int token = -1;
    const char *notification = ICDecorationPageUsesRightStore(self.pageName) ?
        ICRecordingRightChangedNotification.UTF8String : ICDecorationsChangedNotification.UTF8String;
    if (notify_register_dispatch(notification, &token,
        dispatch_get_main_queue(), ^(__unused int observedToken) {
            [weakSelf refreshDecorationSnapshot];
        }) == NOTIFY_STATUS_OK) {
        self.decorationNotifyToken = token;
        self.hasDecorationNotifyToken = YES;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshDecorationSnapshot)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(flushDecorationEdits)
        name:UIApplicationWillResignActiveNotification object:nil];
    [self refreshDecorationSnapshot];
}
- (void)dealloc {
    if (_hasDecorationNotifyToken) notify_cancel(_decorationNotifyToken);
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.decorationErrorNavigationController = self.navigationController;
    [self refreshDecorationSnapshot];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self reloadDecorationsWhenIdle];
    [self presentPendingDecorationError];
}
- (void)viewWillDisappear:(BOOL)animated {
    // Commit an interrupted gesture before the pane can be popped/deallocated.
    self.decorationErrorNavigationController = self.navigationController;
    [self flushDecorationEdits];
    [super viewWillDisappear:animated];
}
- (NSArray<UISlider *> *)trackingDecorationSliders {
    if (!self.isViewLoaded) return @[];
    NSMutableArray<UISlider *> *sliders = [NSMutableArray array];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:self.view];
    while (views.count) {
        UIView *view = views.lastObject;
        [views removeLastObject];
        if ([view isKindOfClass:UISlider.class] && ((UISlider *)view).tracking)
            [sliders addObject:(UISlider *)view];
        [views addObjectsFromArray:view.subviews];
    }
    return sliders;
}
- (BOOL)hasTrackingSlider { return self.trackingDecorationSliders.count != 0; }
- (void)flushDecorationEdits {
    for (UISlider *slider in self.trackingDecorationSliders)
        [slider sendActionsForControlEvents:UIControlEventTouchUpInside];
    [self drainDecorationIO]; // Dispatch final I/O now; never synchronously wait on main.
}
- (void)reloadDecorationsWhenIdle {
    if (!self.decorationNeedsReload || !self.isViewLoaded || !self.view.window ||
        self.presentedViewController || self.pendingWrites || [self hasTrackingSlider]) return;
    self.decorationNeedsReload = NO;
    [self reloadSpecifiers];
}
- (void)scheduleDecorationIO {
    if (self.decorationDrainScheduled) return;
    self.decorationDrainScheduled = YES;
    // One main-queue turn merges same-turn events; this is not a timed debounce.
    // Strong ownership also preserves edits if the controller is immediately popped.
    dispatch_async(dispatch_get_main_queue(), ^{
        self.decorationDrainScheduled = NO;
        [self drainDecorationIO];
    });
}
- (void)refreshDecorationSnapshot {
    ++self.refreshGeneration; // Newer source notifications supersede older reads too.
    self.decorationRefreshRequested = YES;
    [self scheduleDecorationIO];
}
- (void)acceptDecorationSnapshot:(NSDictionary *)snapshot {
    self.sourceReadFailed = !snapshot;
    self.confirmedDecorationSnapshot = snapshot;
    [self updateDecorationPrompt];
    NSMutableDictionary *display = [(snapshot ?: ICDecorationPageDefaults(ICDecorationPageUsesRightStore(self.pageName))) mutableCopy];
    // Acknowledging an older write must not overwrite newer user intent.
    [display addEntriesFromDictionary:self.pendingDecorationPatch ?: @{}];
    if (![self.decorationSnapshot isEqualToDictionary:display]) {
        // A different pane's unrelated key must not rebuild visible slider cells.
        for (PSSpecifier *specifier in self.specifiers) {
            NSString *key = [specifier propertyForKey:@"key"];
            if (key && ![self.decorationSnapshot[key] isEqual:display[key]]) {
                self.decorationNeedsReload = YES;
                break;
            }
        }
        self.decorationSnapshot = [display copy];
    }
}
- (void)drainDecorationIO {
    if (self.decorationWriteInFlight || self.decorationReadInFlight) return;
    if (self.pendingDecorationPatch.count || self.pendingDecorationStops.count) {
        NSMutableDictionary *candidate = [self.pendingDecorationStops mutableCopy] ?: [NSMutableDictionary dictionary];
        [self.pendingDecorationStops removeAllObjects];
        for (NSString *key in self.pendingDecorationPatch.allKeys) {
            id value = self.pendingDecorationPatch[key];
            // Stop fences are issued first. A subsequent enable stays pending.
            if (candidate[key] && ![candidate[key] isEqual:value]) continue;
            candidate[key] = value;
            [self.pendingDecorationPatch removeObjectForKey:key];
        }
        self.decorationWriteInFlight = YES;
        self.decorationRefreshRequested = NO; // The write validates/readbacks source.
        NSUInteger generation = self.refreshGeneration;
        dispatch_async(ICDecorationPreferencesQueue(), ^{
            NSDictionary *current = ICReadDecorationPage(ICDecorationPageUsesRightStore(self.pageName));
            NSMutableDictionary *changes = [candidate mutableCopy];
            NSMutableDictionary *failedStops = [NSMutableDictionary dictionary];
            for (NSString *key in candidate) {
                if ([current[key] isEqual:candidate[key]]) [changes removeObjectForKey:key];
                if (ICDecorationIsStopCommand(key, candidate[key])) failedStops[key] = candidate[key];
            }
            NSDictionary *patch = [changes copy];
            NSError *error = nil;
            // Skip equal source values, including duplicate touch-up/accessibility
            // commits and changes another pane has already persisted. No notify.
            BOOL saved = !patch.count || ICWriteDecorationPage(ICDecorationPageUsesRightStore(self.pageName), patch, &error);
            NSDictionary *snapshot = patch.count ? ICReadDecorationPage(ICDecorationPageUsesRightStore(self.pageName)) : current;
            dispatch_async(dispatch_get_main_queue(), ^{
                self.decorationWriteInFlight = NO;
                // If a stop was not saved/confirmed, do not replay an already
                // queued enable after it. No retry loop; require explicit retry.
                if (!saved || !snapshot) {
                    for (NSString *key in failedStops) {
                        id pendingValue = self.pendingDecorationPatch[key];
                        if (pendingValue && !ICDecorationIsStopCommand(key, pendingValue))
                            [self.pendingDecorationPatch removeObjectForKey:key];
                        // A newer explicit stop remains eligible for one save;
                        // never discard it or automatically retry the failed batch.
                    }
                }
                // A source notification may have arrived after this readback.
                // Let its coalesced fresh read win, without a stale-cell flash.
                if (!saved || !snapshot || !self.decorationRefreshRequested || generation == self.refreshGeneration)
                    [self acceptDecorationSnapshot:snapshot];
                if (!saved) [self showDecorationError:error.localizedDescription ?: @"配置同步失败，请重新读取后重试。"];
                else if (!snapshot) [self showDecorationError:@"保存后无法读取独立配置，不能确认最终值；请重新进入本页核对。"];
                [self drainDecorationIO];
            });
        });
        return;
    }
    if (self.decorationRefreshRequested) {
        self.decorationRefreshRequested = NO;
        self.decorationReadInFlight = YES;
        NSUInteger generation = self.refreshGeneration;
        // Keep the owner alive only until this bounded operation completes.
        ICDecorationsListController *strongSelf = self;
        dispatch_async(ICDecorationPreferencesQueue(), ^{
            NSDictionary *snapshot = ICReadDecorationPage(ICDecorationPageUsesRightStore(strongSelf.pageName));
            dispatch_async(dispatch_get_main_queue(), ^{
                strongSelf.decorationReadInFlight = NO;
                if (generation != strongSelf.refreshGeneration || strongSelf.pendingWrites) {
                    [strongSelf drainDecorationIO];
                    return;
                }
                [strongSelf acceptDecorationSnapshot:snapshot];
                [strongSelf drainDecorationIO];
            });
        });
        return;
    }
    [self reloadDecorationsWhenIdle];
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (![key isKindOfClass:NSString.class]) return nil;
    return (self.decorationSnapshot ?: ICDecorationPageDefaults(ICDecorationPageUsesRightStore(self.pageName)))[key];
}
- (void)presentPendingDecorationError {
    if (!self.pendingDecorationError.length) return;
    UINavigationController *navigation = self.decorationErrorNavigationController ?: self.navigationController;
    UIViewController *presenter = navigation.topViewController ?: self;
    if (!presenter.isViewLoaded || !presenter.view.window) return;
    NSString *message = self.pendingDecorationError;
    NSString *previousPrompt = presenter.navigationItem.prompt;
    NSString *failurePrompt = [@"独立设置未保存：" stringByAppendingString:message];
    presenter.navigationItem.prompt = failurePrompt;
    // The prompt remains visible even when another sheet prevents an alert.
    if (presenter.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"独立设置未保存"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        if ([self.pendingDecorationError isEqualToString:message]) self.pendingDecorationError = nil;
        if ([presenter.navigationItem.prompt isEqualToString:failurePrompt])
            presenter.navigationItem.prompt = previousPrompt;
        [self updateDecorationPrompt];
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}
- (void)showDecorationError:(NSString *)message {
    self.pendingDecorationError = message;
    [self updateDecorationPrompt];
    UINavigationController *navigation = self.decorationErrorNavigationController ?: self.navigationController;
    id<UIViewControllerTransitionCoordinator> transition = navigation.transitionCoordinator;
    if (transition && [transition animateAlongsideTransition:nil completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
        [self presentPendingDecorationError];
    }]) return;
    [self presentPendingDecorationError];
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (![key isKindOfClass:NSString.class] || !value) return;
    NSDictionary *validated = ICNormalizeDecorationPage(ICDecorationPageUsesRightStore(self.pageName), @{key:value});
    if (!validated) { [self showDecorationError:@"数值、方向或素材标识无效；没有保存。"]; return; }
    id normalizedValue = validated[key];
    // Do not suppress a retry after a read/save failure, or the first explicit
    // off command before any source read. Known-equal values are pure no-ops.
    if (self.confirmedDecorationSnapshot && !self.sourceReadFailed && !self.pendingDecorationError &&
        [self.decorationSnapshot[key] isEqual:normalizedValue]) {
        // Defer any previously blocked refresh until touch-up dispatch unwinds.
        [self scheduleDecorationIO];
        return;
    }
    NSMutableDictionary *optimistic = [(self.decorationSnapshot ?: ICDecorationPageDefaults(ICDecorationPageUsesRightStore(self.pageName))) mutableCopy];
    optimistic[key] = normalizedValue;
    self.decorationSnapshot = [optimistic copy];
    self.pendingDecorationError = nil;
    [self updateDecorationPrompt];
    if (!self.pendingDecorationPatch) self.pendingDecorationPatch = [NSMutableDictionary dictionary];
    if (!self.pendingDecorationStops) self.pendingDecorationStops = [NSMutableDictionary dictionary];
    self.pendingDecorationPatch[key] = normalizedValue;
    // Preserve a close command ahead of a later enable (including direction=0).
    // At most one stop fence per schema key: no unbounded event history.
    if (ICDecorationIsStopCommand(key, normalizedValue))
        self.pendingDecorationStops[key] = normalizedValue;
    ++self.refreshGeneration; // Invalidate reads queued before this edit.
    [self scheduleDecorationIO];
}
- (void)openRecordingLibrary {
    ICDecorationMaterialController *library = [[ICDecorationMaterialController alloc]
        initWithSelectionKey:@"recordingSelectedID"];
    [self.navigationController pushViewController:library animated:YES];
}
- (void)openRecordingRightLibrary {
    ICDecorationMaterialController *library = [[ICDecorationMaterialController alloc]
        initWithSelectionKey:@"recordingRightSelectedID"];
    [self.navigationController pushViewController:library animated:YES];
}
- (void)openAlbumLibrary {
    ICDecorationMaterialController *library = [[ICDecorationMaterialController alloc]
        initWithSelectionKey:@"albumSelectedID"];
    [self.navigationController pushViewController:library animated:YES];
}
- (void)openExpandedAlbumLibrary {
    ICDecorationMaterialController *library = [[ICDecorationMaterialController alloc]
        initWithSelectionKey:@"albumExpandedSelectedID"];
    [self.navigationController pushViewController:library animated:YES];
}
- (void)promptForDecorationNumber:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    double low = [[specifier propertyForKey:@"min"] doubleValue];
    double high = [[specifier propertyForKey:@"max"] doubleValue];
    UIAlertController *prompt = [UIAlertController alertControllerWithTitle:specifier.name
        message:[NSString stringWithFormat:@"允许范围：%.2f ～ %.2f。支持小数和负号，使用小数点。", low, high]
        preferredStyle:UIAlertControllerStyleAlert];
    [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.text = [NSString stringWithFormat:@"%.4g", [[self readPreferenceValue:specifier] doubleValue]];
        field.accessibilityLabel = specifier.name;
    }];
    [prompt addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakPrompt = prompt;
    [prompt addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [weakPrompt.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSScanner *scanner = [NSScanner scannerWithString:text ?: @""];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        double number = 0;
        BOOL valid = text.length && [scanner scanDouble:&number] && scanner.isAtEnd &&
            isfinite(number) && number >= low && number <= high;
        // The prompt dismisses before another alert is presented.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!valid) { [weakSelf showDecorationError:@"请输入范围内的有限数值；未保存。 "]; return; }
            if (key) {
                // Unlike direct slider gestures, the numeric sheet has not
                // updated its underlying cell; refresh once after final save.
                weakSelf.decorationNeedsReload = YES;
                [weakSelf setPreferenceValue:@(number) specifier:specifier];
            }
        });
    }]];
    [self presentViewController:prompt animated:YES completion:nil];
}
- (void)editNumericValue {
    UIAlertController *choice = [UIAlertController alertControllerWithTitle:@"精确输入数值"
        message:@"选择要编辑的参数；输入不会自动启用功能。" preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    for (PSSpecifier *specifier in self.specifiers) {
        if (![specifier propertyForKey:@"min"] || ![specifier propertyForKey:@"max"]) continue;
        [choice addAction:[UIAlertAction actionWithTitle:specifier.name style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf promptForDecorationNumber:specifier]; });
        }]];
    }
    [choice addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    choice.popoverPresentationController.sourceView = self.view;
    choice.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds),
        CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:choice animated:YES completion:nil];
}
@end

@implementation ICRecordingStyleListController
- (NSString *)pageName { return @"RecordingStyle"; }
@end
@implementation ICAlbumStyleListController
- (NSString *)pageName { return @"AlbumStyle"; }
@end
@implementation ICExpandedAlbumStyleListController
- (NSString *)pageName { return @"ExpandedAlbumStyle"; }
@end
@implementation ICRecordingRightListController
- (NSString *)pageName { return @"RecordingRight"; }
@end
@implementation ICRecordingRightAnimationListController
- (NSString *)pageName { return @"RecordingRightAnimation"; }
@end
@implementation ICRecordingRightPositionListController
- (NSString *)pageName { return @"RecordingRightPosition"; }
@end
