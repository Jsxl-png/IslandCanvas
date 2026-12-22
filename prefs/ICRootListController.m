// SPDX-License-Identifier: MIT
#import "ICRootListController.h"
#import "ICLibraryController.h"
#import "../Shared/ICShared.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICBuildVersion.h"
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import <UIKit/UIKit.h>
#import <math.h>
#import <objc/runtime.h>
#import <sys/stat.h>

#import "ICHomeStatusCell.h"

@interface ICSliderCell : PSTableCell
@property(nonatomic, strong) UILabel *caption;
@property(nonatomic, strong) UILabel *valueLabel;
@property(nonatomic, strong) UISlider *slider;
@end

@implementation ICSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:identifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.textLabel.hidden = YES;
    _caption = [UILabel new];
    _caption.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _caption.adjustsFontForContentSizeCategory = YES;
    _caption.numberOfLines = 0;
    _valueLabel = [UILabel new];
    _valueLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _valueLabel.adjustsFontForContentSizeCategory = YES;
    _valueLabel.textColor = UIColor.secondaryLabelColor;
    [_valueLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _slider = [UISlider new];
    [_slider addTarget:self action:@selector(changed:) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(commit:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    UIStackView *heading = [[UIStackView alloc] initWithArrangedSubviews:@[_caption, _valueLabel]];
    heading.axis = UILayoutConstraintAxisHorizontal;
    heading.alignment = UIStackViewAlignmentCenter;
    heading.spacing = 12;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[heading, _slider]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:stack];
    UILayoutGuide *m = self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:m.topAnchor constant:5],
        [stack.bottomAnchor constraintEqualToAnchor:m.bottomAnchor constant:-5],
        [_slider.heightAnchor constraintGreaterThanOrEqualToConstant:34]
    ]];
    [self refreshCellContentsWithSpecifier:specifier];
    return self;
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    if (!self.slider) return;
    self.caption.text = specifier.name;
    self.slider.minimumValue = [[specifier propertyForKey:@"min"] floatValue];
    self.slider.maximumValue = [[specifier propertyForKey:@"max"] floatValue];
    self.slider.value = [[(ICRootListController *)specifier.target readPreferenceValue:specifier] floatValue];
    self.slider.accessibilityLabel = specifier.name;
    [self updateValue];
}
- (void)updateValue {
    NSString *key = [self.specifier propertyForKey:@"key"];
    float v = self.slider.value;
    if ([key isEqualToString:@"speed"] || [key isEqualToString:@"expandedSpeed"] ||
        [key isEqualToString:@"expandedRightSpeed"] || [key isEqualToString:@"albumHeartbeatSpeed"])
        self.valueLabel.text = [NSString stringWithFormat:@"%.2f×", v];
    else if ([key isEqualToString:@"opacity"] || [key isEqualToString:@"expandedOpacity"] ||
             [key isEqualToString:@"expandedRightOpacity"])
        self.valueLabel.text = [NSString stringWithFormat:@"%.0f%%", v * 100];
    else if ([key isEqualToString:@"expandedRotationDuration"] || [key isEqualToString:@"expandedRightRotationDuration"])
        self.valueLabel.text = [NSString stringWithFormat:@"%.0f 秒", v];
    else self.valueLabel.text = [NSString stringWithFormat:@"%.0f 点", v];
    self.slider.accessibilityValue = self.valueLabel.text;
}
- (void)changed:(UISlider *)slider {
    NSString *key = [self.specifier propertyForKey:@"key"];
    BOOL speed = [key isEqualToString:@"speed"] || [key isEqualToString:@"expandedSpeed"] ||
        [key isEqualToString:@"expandedRightSpeed"] || [key isEqualToString:@"albumHeartbeatSpeed"];
    BOOL opacity = [key isEqualToString:@"opacity"] || [key isEqualToString:@"expandedOpacity"] ||
        [key isEqualToString:@"expandedRightOpacity"];
    double step = speed ? 0.05 : (opacity ? 0.01 : 1.0);
    slider.value = round(slider.value / step) * step;
    [self updateValue];
    // VoiceOver/keyboard changes do not deliver a touch-up event.
    if (!slider.tracking) [self commit:slider];
}
- (void)commit:(UISlider *)slider {
    [(ICRootListController *)self.specifier.target setPreferenceValue:@(slider.value) specifier:self.specifier];
}
@end

// Draw the seven home tiles at Settings' native point size and current display scale.
static UIColor *ICHomeRGB(unsigned rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0
                           blue:(rgb & 255) / 255.0 alpha:1];
}
static void ICHomeRoundRect(CGRect rect, CGFloat radius, unsigned rgb) {
    [ICHomeRGB(rgb) setFill];
    [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius] fill];
}
static void ICHomeDisc(CGContextRef c, CGFloat x, CGFloat y, CGFloat radius, unsigned rgb) {
    CGContextSetFillColorWithColor(c, ICHomeRGB(rgb).CGColor);
    CGContextFillEllipseInRect(c, CGRectMake(x - radius, y - radius, 2 * radius, 2 * radius));
}
static UIImage *ICHomeTile(unsigned top, unsigned bottom, void (^drawGlyph)(CGContextRef)) {
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(29, 29)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef c = context.CGContext;
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 29, 29) cornerRadius:6.5] addClip];
        NSArray *colors = @[(__bridge id)ICHomeRGB(top).CGColor, (__bridge id)ICHomeRGB(bottom).CGColor];
        CGGradientRef gradient = CGGradientCreateWithColors(NULL, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(c, gradient, CGPointMake(6, 0), CGPointMake(23, 29),
            kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(gradient);
        drawGlyph(c);
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}
static UIImage *ICHomeIcon(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return nil;
    if ([name isEqualToString:@"Compact"]) {
        // Midnight island with a miniature cover and a five-bar waveform.
        return ICHomeTile(0x54E9FF, 0x2163F6, ^(CGContextRef c) {
            ICHomeRoundRect(CGRectMake(2.5, 9, 24, 11), 5.5, 0x081D42);
            ICHomeDisc(c, 8.5, 14.5, 3.25, 0x77FDE4);
            ICHomeDisc(c, 8.5, 14.5, 1.25, 0x1677BA);
            const CGFloat heights[] = {3, 6, 4, 7, 3};
            for (int i = 0; i < 5; i++) {
                CGFloat h = heights[i];
                ICHomeRoundRect(CGRectMake(14 + 2 * i, 14.5 - h / 2, 1.25, h), .625, 0xEBFEFF);
            }
        });
    }
    if ([name isEqualToString:@"Expanded"]) {
        // Full player card with a play glyph, track lines and a scrubber.
        return ICHomeTile(0xB78BFF, 0x5834DB, ^(CGContextRef c) {
            ICHomeRoundRect(CGRectMake(4, 6, 21, 17), 4, 0xFFFFFF);
            CGPoint play[] = {{7.5, 9}, {7.5, 16}, {13, 12.5}};
            CGContextSetFillColorWithColor(c, ICHomeRGB(0x673BE0).CGColor);
            CGContextAddLines(c, play, 3);
            CGContextFillPath(c);
            ICHomeRoundRect(CGRectMake(15, 10, 7, 2), 1, 0x8554DB);
            ICHomeRoundRect(CGRectMake(15, 13.5, 5, 1.5), .75, 0xC1A3FE);
            ICHomeRoundRect(CGRectMake(7, 18.5, 15, 1.5), .75, 0xDFD5FF);
            ICHomeRoundRect(CGRectMake(7, 18.5, 9, 1.5), .75, 0x7744EC);
            ICHomeDisc(c, 16, 19.25, 1.5, 0x7744EC);
        });
    }
    if ([name isEqualToString:@"ExpandedRight"]) {
        // Distinct sound-wave badge for the expanded right-only profile.
        return ICHomeTile(0x66E5D5, 0x126E91, ^(CGContextRef c) {
            ICHomeRoundRect(CGRectMake(3, 8, 23, 13), 6, 0x102B43);
            ICHomeDisc(c, 8, 14.5, 2.6, 0xA6FFE7);
            const CGFloat heights[] = {4, 8, 5, 10, 6};
            for (int i = 0; i < 5; ++i)
                ICHomeRoundRect(CGRectMake(13 + 2*i, 14.5 - heights[i]/2, 1.3, heights[i]), .65, 0xE9FFF8);
        });
    }
    if ([name isEqualToString:@"ExpandedAlbumStyle"]) {
        // A sunset sleeve with a vinyl record peeking out of the right edge.
        return ICHomeTile(0xFFCA58, 0xFF603B, ^(CGContextRef c) {
            ICHomeDisc(c, 17.5, 14.5, 9, 0x332047);
            ICHomeDisc(c, 17.5, 14.5, 6.5, 0x62508A);
            ICHomeDisc(c, 17.5, 14.5, 5.5, 0x332047);
            ICHomeDisc(c, 17.5, 14.5, 3, 0xFFBD50);
            ICHomeRoundRect(CGRectMake(3, 6, 15, 17), 2.5, 0xFFF5D9);
            ICHomeDisc(c, 13, 11, 2.5, 0xFF8D35);
            CGPoint peaks[] = {{5, 18}, {9, 12}, {13, 17}, {16, 14}, {16, 21}, {5, 21}};
            CGContextSetFillColorWithColor(c, ICHomeRGB(0xE7555A).CGColor);
            CGContextAddLines(c, peaks, 6);
            CGContextFillPath(c);
        });
    }
    if ([name isEqualToString:@"RecordingRight"]) {
        return ICHomeTile(0xFFAD57, 0xE62E78, ^(CGContextRef c) {
            CGContextSetStrokeColorWithColor(c, UIColor.whiteColor.CGColor);
            CGContextSetLineWidth(c, 1.8);
            CGContextSetLineCap(c, kCGLineCapRound);
            CGContextAddArc(c, 14.5, 14.5, 8, .3, 5.55, 0);
            CGContextStrokePath(c);
            CGPoint arrowA[] = {{20.8, 8.3}, {24, 8.5}, {22.2, 11.1}};
            CGPoint arrowB[] = {{8.2, 20.7}, {5, 20.5}, {6.8, 17.9}};
            CGContextSetFillColorWithColor(c, UIColor.whiteColor.CGColor);
            CGContextAddLines(c, arrowA, 3); CGContextFillPath(c);
            CGContextAddLines(c, arrowB, 3); CGContextFillPath(c);
            ICHomeDisc(c, 14.5, 14.5, 3.25, 0xFFFFFF);
        });
    }
    if ([name isEqualToString:@"RecordingStyle"]) {
        return ICHomeTile(0xFF7165, 0xE00050, ^(CGContextRef c) {
            CGContextSetStrokeColorWithColor(c, UIColor.whiteColor.CGColor);
            CGContextSetLineWidth(c, 2);
            CGContextStrokeEllipseInRect(c, CGRectMake(5, 5, 19, 19));
            ICHomeDisc(c, 14.5, 14.5, 5.75, 0xFFFFFF);
        });
    }
    if ([name isEqualToString:@"NotificationFlight"]) {
        NSBundle *bundle=[NSBundle bundleForClass:ICRootListController.class];
        return [[UIImage imageNamed:@"NotificationFlight/ListIcon" inBundle:bundle compatibleWithTraitCollection:nil]
                imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    if ([name isEqualToString:@"VideoBackground"]) {
        return ICHomeTile(0x8F86FF, 0x134FC3, ^(CGContextRef c) {
            ICHomeRoundRect(CGRectMake(3, 7, 23, 15), 6.5, 0x0A2349);
            ICHomeRoundRect(CGRectMake(5, 9, 19, 11), 5, 0x47D4E1);
            CGPoint play[] = {{12, 10.5}, {12, 18.5}, {18, 14.5}};
            CGContextSetFillColorWithColor(c, UIColor.whiteColor.CGColor);
            CGContextAddLines(c, play, 3); CGContextFillPath(c);
        });
    }
    if ([name isEqualToString:@"AlbumStyle"]) {
        // Iridescent grooves and two opposing highlights around a yellow label.
        return ICHomeTile(0x4AE6B7, 0x009DAD, ^(CGContextRef c) {
            ICHomeDisc(c, 14.5, 14.5, 10.5, 0x123654);
            ICHomeDisc(c, 14.5, 14.5, 8, 0x29617A);
            ICHomeDisc(c, 14.5, 14.5, 7, 0x123654);
            CGContextSetLineCap(c, kCGLineCapRound);
            CGContextSetLineWidth(c, 1.5);
            CGContextSetStrokeColorWithColor(c, ICHomeRGB(0x8CFFEC).CGColor);
            for (int i = 0; i < 2; i++) {
                CGContextAddArc(c, 14.5, 14.5, 8, .35 + i * M_PI, 1.2 + i * M_PI, 0);
                CGContextStrokePath(c);
            }
            ICHomeDisc(c, 14.5, 14.5, 4.5, 0xFFDA64);
            ICHomeDisc(c, 14.5, 14.5, 1.5, 0x123654);
        });
    }
    return nil;
}

@implementation ICRootListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"鹏的灵动岛跳舞";
    ICInstallPreferencesObserver();
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(refreshPreferences) name:ICPrefsLibraryDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(refreshPreferences) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(refreshPreferences) name:UIContentSizeCategoryDidChangeNotification object:nil];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        for (PSSpecifier *s in _specifiers) {
            UIImage *icon = ICHomeIcon([s propertyForKey:@"ICHomeIcon"]);
            if (icon) [s setProperty:icon forKey:@"iconImage"];
        }
    }
    CGFloat sliderHeight = MAX(100, [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledValueForValue:100]);
    for (PSSpecifier *specifier in _specifiers) {
        /* PreferenceLoader resolves cellClass to an Objective-C Class on iOS 16.
         * The old code sent -isEqualToString: directly to that Class, which
         * raises an unrecognized-selector exception while PSListController's
         * viewDidLoad is loading the pane. Accept both the resolved Class and
         * the raw plist string without messaging a non-string object. */
        id cellClass = [specifier propertyForKey:@"cellClass"];
        BOOL isSlider = cellClass == ICSliderCell.class;
        if (!isSlider && !object_isClass(cellClass) && [cellClass isKindOfClass:NSString.class])
            isSlider = [cellClass isEqualToString:NSStringFromClass(ICSliderCell.class)];
        if (isSlider) [specifier setProperty:@(sliderHeight) forKey:@"height"];
    }
    return _specifiers;
}
- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    // The homepage's module summary and version footer are centered; do not
    // change footer alignment on the existing independent settings subclasses.
    if (self.class == ICRootListController.class && [view isKindOfClass:UITableViewHeaderFooterView.class])
        ((UITableViewHeaderFooterView *)view).textLabel.textAlignment = NSTextAlignmentCenter;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSpecifiers];
}
- (void)refreshPreferences {
    /* PSListController is not UITableViewController. iOS 16 does not implement
     * -tableView even though some third-party SDK headers declare it. The
     * notification after every write used to crash here. Inspect the public
     * view hierarchy instead, and keep an actively dragged slider alive. */
    if (!self.isViewLoaded || !self.view.window || self.presentedViewController ||
        self.navigationController.topViewController != self) return;
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:self.view];
    NSUInteger budget = 256;
    while (pending.count && budget--) {
        UIView *view = pending.lastObject;
        [pending removeLastObject];
        if ([view isKindOfClass:UISlider.class] && ((UISlider *)view).tracking) return;
        [pending addObjectsFromArray:view.subviews];
    }
    if (pending.count) return;
    [self reloadSpecifiers];
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:@"albumSyncPlayback"] || [key isEqualToString:@"albumHeartbeatEnabled"] ||
        [key isEqualToString:@"albumHeartbeatSpeed"])
        return ICReadDecorations()[key] ?: [specifier propertyForKey:@"default"];
    return key.length ? (ICReadSettings()[key] ?: [specifier propertyForKey:@"default"]) : nil;
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || !value) return;
    if ([key isEqualToString:@"albumSyncPlayback"] || [key isEqualToString:@"albumHeartbeatEnabled"] ||
        [key isEqualToString:@"albumHeartbeatSpeed"]) {
        NSError *decorationError = nil;
        if (!ICWriteDecorations(@{key:value}, &decorationError)) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法保存设置"
                message:decorationError.localizedDescription ?: @"请检查独立装饰设置权限。"
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            if (!self.presentedViewController) [self presentViewController:alert animated:YES completion:nil];
            [self reloadSpecifiers];
        }
        return;
    }
    NSDictionary *ranges = @{@"speed": @[@0.25, @4], @"size": @[@16, @64], @"offsetX": @[@(-120), @120],
                             @"offsetY": @[@(-60), @160], @"opacity": @[@0, @1], @"mode": @[@1, @1], @"fitMode": @[@0, @1],
                             @"rotationDuration": @[@2, @30]};
    NSArray *range = ranges[key];
    if (range) {
        double number = [value doubleValue];
        if (!isfinite(number)) return;
        number = fmin([range[1] doubleValue], fmax([range[0] doubleValue], number));
        if ([key isEqualToString:@"mode"] || [key isEqualToString:@"fitMode"]) number = round(number);
        value = @(number);
    }
    NSError *error = nil;
    // Send only the changed key: Shared merges under its store lock so another
    // process's selectedID or other preferences cannot be overwritten here.
    // Never use CFPreferences, NSUserDefaults or [super setPreferenceValue:...].
    if (!ICWriteSettings(@{key:value}, &error)) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法保存设置" message:error.localizedDescription ?: @"请检查 IslandCanvas 目录的写入权限。" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        if (!self.presentedViewController) [self presentViewController:alert animated:YES completion:nil];
        [self reloadSpecifiers];
    }
}
- (void)showRuntimeStatus {
    NSString *path = [ICRootDirectory() stringByAppendingPathComponent:@"runtime-status.plist"];
    struct stat st;
    NSData *data = nil;
    if (lstat(path.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode) &&
        st.st_size > 0 && st.st_size <= 16384)
        data = [NSData dataWithContentsOfFile:path];
    id parsed = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    NSDictionary *status = [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
    NSDictionary *reasons = @{
        @"disabled":@"总开关未启用", @"no-selected-asset":@"没有有效的已选素材：请先导入并在详情页选用",
        @"locked":@"设备已锁定", @"transparent":@"透明度为零",
        @"media-remote-unavailable":@"无法加载系统播放状态接口",
        @"playback-unverified":@"尚未确认正在播放的音频（或播放状态已过期）",
        @"native-ready":@"原生右侧附件已匹配，替换素材已就绪",
        @"native-loading":@"原生附件已匹配，首帧或同步交接尚未完成（见交接原因）",
        @"native-layout-unstable":@"系统布局持续变化，已恢复原生显示，等待下一次心跳重试",
        @"compatibility-mode":@"当前仅兼容模式，不替换原生波形",
        @"hook-unavailable":@"未找到可用的 SAUIElementView 加载入口",
        @"no-compact-host":@"未发现可见的紧凑音乐岛宿主",
        @"no-unique-right-attachment":@"找不到唯一且尺寸匹配的右侧波形门户",
        @"music-identity-unverified":@"宿主缺少足够的音乐身份或结构证据",
        @"no-native-match":@"原生几何匹配未通过", @"exception":@"运行时遇到异常，已保留系统界面"
    };
    NSString *message = [NSString stringWithFormat:@"没有运行状态文件。此页面来自 %@，但设置版本不能确认 SpringBoard 或 MediaRemoteUI 已加载该版本。请使用越狱工具/包管理器的正常重载方式，再分别检查紧凑快照和展开态请求端/读取端实时心跳。", @IC_BUILD_VERSION];
    if (status) {
        id stamp = status[@"timestamp"];
        NSDate *date = [stamp isKindOfClass:NSNumber.class] ? [NSDate dateWithTimeIntervalSince1970:[stamp doubleValue]] : nil;
        NSString *reason = [status[@"reason"] isKindOfClass:NSString.class] ? status[@"reason"] : @"unknown";
        message = [NSString stringWithFormat:@"运行时版本：%@\n记录时间：%@\n状态：%@\n宿主/紧凑/右附件/音乐：%@ / %@ / %@ / %@\n开关：%@  素材：%@  播放通过：%@\n\n计数是依次门控，前项未过时后项不会检测；不代表各播放器已验证。",
            status[@"version"] ?: @"未知", date.description ?: @"未知", reasons[reason] ?: reason,
            status[@"hostCount"] ?: @0, status[@"compactCount"] ?: @0,
            status[@"attachmentCount"] ?: @0, status[@"musicCount"] ?: @0,
            status[@"enabled"] ?: @0, status[@"assetSelected"] ?: @0, status[@"playbackAllowed"] ?: @0];
    }
    NSDictionary *visibility = [status[@"nativeVisibility"] isKindOfClass:NSDictionary.class] ? status[@"nativeVisibility"] : nil;
    if (visibility) {
        message = [message stringByAppendingFormat:@"\n原层已隐藏/持有：%@ / %@\n布局恢复/同步重新隐藏/拒绝：%@ / %@ / %@\n最近离开就绪状态：%@",
            visibility[@"hiddenCount"] ?: @0, visibility[@"ownedCount"] ?: @0,
            visibility[@"layoutRestoreCount"] ?: @0, visibility[@"layoutReapplyCount"] ?: @0,
            visibility[@"layoutRejectCount"] ?: @0, visibility[@"lastNativeExitReason"] ?: @"none"];
    }
    NSDictionary *playback = [status[@"playback"] isKindOfClass:NSDictionary.class] ? status[@"playback"] : nil;
    NSDictionary *media = [status[@"nativeMedia"] isKindOfClass:NSDictionary.class] ? status[@"nativeMedia"] : nil;
    if (playback) message = [message stringByAppendingFormat:@"\n播放事件/最近撤销：%@ / %@\n信息/播放/播放器通知：%@ / %@ / %@\n采样超时/过期结果丢弃：%@ / %@",
        playback[@"lastEvent"] ?: @"none", playback[@"lastInvalidation"] ?: @"none",
        playback[@"infoEvents"] ?: @0, playback[@"playingEvents"] ?: @0,
        playback[@"applicationEvents"] ?: @0, playback[@"probeTimeouts"] ?: @0,
        playback[@"supersededProbes"] ?: @0];
    if (media) message = [message stringByAppendingFormat:@"\n交接原因：%@\n首帧/输出：%@ / %@\n加载/缓存复用：%@ / %@",
        media[@"applyReason"] ?: @"none", media[@"ready"] ?: @0, media[@"outputVisible"] ?: @0,
        media[@"loadCount"] ?: @0, media[@"reuseCount"] ?: @0];
    if (self.presentedViewController) return;
    NSArray *samples = [status[@"gateSamples"] isKindOfClass:NSArray.class] ? status[@"gateSamples"] : @[];
    NSMutableString *details = [NSMutableString string];
    NSUInteger shown = 0;
    for (id entry in samples) {
        if (![entry isKindOfClass:NSDictionary.class] || shown >= 3) break;
        NSDictionary *sample = entry;
        [details appendFormat:@"\n\n样本 %lu：%@ [%@]\n容器：%@ [%@]",
            (unsigned long)++shown, sample[@"element"] ?: @"?", sample[@"elementBounds"] ?: @"?",
            sample[@"containerClass"] ?: @"未匹配", sample[@"containerBounds"] ?: @"?"];
        for (NSString *gate in @[@"container", @"attachment", @"identity"])
            if ([sample[gate] isKindOfClass:NSDictionary.class])
                [details appendFormat:@"\n%@：%@", gate, sample[gate]];
        if (details.length > 2200) break;
    }
    if (details.length) message = [message stringByAppendingString:details];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"鹏的灵动岛跳舞 %@ 运行状态", @IC_BUILD_VERSION] message:message preferredStyle:UIAlertControllerStyleAlert];
    if (status) [alert addAction:[UIAlertAction actionWithTitle:@"复制完整诊断" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSData *json = [NSJSONSerialization dataWithJSONObject:status options:NSJSONWritingPrettyPrinted error:NULL];
        NSString *text = json.length <= 32768 ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
        if (text.length) UIPasteboard.generalPasteboard.string = text;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)openLibrary {
    ICLibraryController *library = [[ICLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    library.expandedSelection = NO;
    [self.navigationController pushViewController:library animated:YES];
}
@end

@implementation ICCompactListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"缩小态独立设置";
}
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"Compact" target:self];
    return [super specifiers];
}
@end
