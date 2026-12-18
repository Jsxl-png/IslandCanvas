// SPDX-License-Identifier: MIT
#import "../Shared/ICDecorations.h"
#import "../Shared/ICDeviceSupport.h"
#import "../Shared/ICVideoBackground.h"
#import "../Shared/ICBuildVersion.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreFoundation/CoreFoundation.h>
@interface ICHomeStatusCell : PSTableCell
@property(nonatomic,strong) CAGradientLayer *gradient;
@property(nonatomic,strong) NSArray<UILabel *> *chips;
@property(nonatomic) NSUInteger generation;
@end
@implementation ICHomeStatusCell
static UILabel *ICHomeText(NSString *text, CGFloat size, CGFloat weight) {
    UILabel *label = [UILabel new]; label.text = text; label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:size weight:weight];
    label.adjustsFontSizeToFitWidth = YES; label.minimumScaleFactor = .72;
    return label;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuse specifier:(PSSpecifier *)spec {
    if (!(self=[super initWithStyle:style reuseIdentifier:reuse specifier:spec])) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.textLabel.hidden = YES;
    self.contentView.clipsToBounds = YES; self.contentView.layer.cornerRadius = 18;
    _gradient = [CAGradientLayer layer];
    _gradient.colors = @[(id)[UIColor colorWithRed:.09 green:.13 blue:.29 alpha:1].CGColor,
                        (id)[UIColor colorWithRed:.24 green:.13 blue:.33 alpha:1].CGColor];
    _gradient.startPoint = CGPointZero; _gradient.endPoint = CGPointMake(1,1);
    [self.contentView.layer insertSublayer:_gradient atIndex:0];
    UILabel *tag = ICHomeText(@"支持范围：iOS 16.0–17.3.1 原生灵动岛机型",12,UIFontWeightSemibold);
    tag.textColor = UIColor.systemMintColor;
    UILabel *version = ICHomeText([NSString stringWithFormat:@"iOS %@  ·  %@",UIDevice.currentDevice.systemVersion,@IC_BUILD_VERSION],12,UIFontWeightMedium);
    version.textAlignment=NSTextAlignmentRight;
    UIStackView *meta = [[UIStackView alloc] initWithArrangedSubviews:@[tag,version]];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"HomeBadge" inBundle:[NSBundle bundleForClass:self.class] compatibleWithTraitCollection:nil]];
    icon.clipsToBounds = YES; icon.layer.cornerRadius = 13;
    [icon.widthAnchor constraintEqualToConstant:54].active=YES;
    [icon.heightAnchor constraintEqualToConstant:54].active=YES;
    UILabel *title=ICHomeText(@"让灵动岛跟着节拍跳舞",22,UIFontWeightBold);
    UILabel *subtitle=ICHomeText(@"选一张喜欢的图，搭配自己的节奏。",13,UIFontWeightRegular);
    subtitle.textColor=[UIColor colorWithWhite:1 alpha:.85];
    UIStackView *copyStack=[[UIStackView alloc] initWithArrangedSubviews:@[title,subtitle]];
    copyStack.axis=UILayoutConstraintAxisVertical; copyStack.spacing=5;
    UIStackView *intro=[[UIStackView alloc] initWithArrangedSubviews:@[icon,copyStack]];
    intro.alignment=UIStackViewAlignmentCenter; intro.spacing=12;
    NSMutableArray *chips=[NSMutableArray array];
    for (NSString *name in @[@"缩小态",@"展开态",@"展专辑",@"录屏点",@"专辑",@"视频背景",@"通知弹幕"]) {
        UILabel *chip=ICHomeText(name,13,UIFontWeightMedium);
        chip.adjustsFontSizeToFitWidth=YES; chip.minimumScaleFactor=.68; chip.textAlignment=NSTextAlignmentCenter; chip.accessibilityLabel=name;
        chip.backgroundColor=[UIColor colorWithWhite:1 alpha:.1];
        chip.clipsToBounds=YES; chip.layer.cornerRadius=10; [chips addObject:chip];
    }
    self.chips=chips;
    UIStackView *status=[[UIStackView alloc] initWithArrangedSubviews:chips];
    status.spacing=5; status.distribution=UIStackViewDistributionFillEqually;
    [status.heightAnchor constraintEqualToConstant:34].active=YES;
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[meta,intro,status]];
    stack.axis=UILayoutConstraintAxisVertical; stack.distribution=UIStackViewDistributionEqualSpacing;
    stack.translatesAutoresizingMaskIntoConstraints=NO; [self.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:17],
        [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-17]]];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews]; [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.gradient.frame=self.contentView.bounds; [CATransaction commit];
}
- (void)didMoveToWindow {
    [super didMoveToWindow]; if (self.window) [self loadSwitches];
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)spec {
    [super refreshCellContentsWithSpecifier:spec]; if (self.chips) [self loadSwitches];
}
static NSNumber *ICHomeNotificationEnabled(void) {
    CFStringRef domain=CFSTR("com.jsxl.islandcanvas.notificationflight");
    if (!CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)) return nil;
    CFDictionaryRef copy=CFPreferencesCopyMultiple((__bridge CFArrayRef)@[@"Enabled"],domain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (!copy) return nil;
    NSDictionary *values=CFBridgingRelease(copy);
    id value=values[@"Enabled"];
    if (!value) return @NO;
    if (![value isKindOfClass:NSNumber.class] || ([value doubleValue]!=0 && [value doubleValue]!=1)) return nil;
    return @([value boolValue]);
}
- (void)loadSwitches {
    NSUInteger token=++self.generation;
    __weak typeof(self) weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *settings=ICReadSettings(), *d=ICReadDecorations();
        NSDictionary *video=ICVideoBackgroundReadSettings();
        NSNumber *notification=ICHomeNotificationEnabled();
        NSArray *values=@[settings[@"enabled"] ?: @NO, settings[@"expandedEnabled"] ?: @NO,
            d[@"albumExpandedEnabled"] ?: @NO,
            d[@"recordingEnabled"] ?: @NO,
            d[@"albumModuleEnabled"] ?: @NO,
            video[@"enabled"] ?: @NO, notification ?: @NO];
        dispatch_async(dispatch_get_main_queue(), ^{
            ICHomeStatusCell *cell=weakSelf; if (!cell || token!=cell.generation) return;
            NSUInteger i=0;
            for (UILabel *chip in cell.chips) {
                BOOL known=i<2 ? settings!=nil : (i==5 ? video!=nil : (i==6 ? notification!=nil : d!=nil));
                BOOL on=[values[i++] boolValue];
                NSString *name=chip.accessibilityLabel;
                NSMutableAttributedString *text=[[NSMutableAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@  %@",known?@"●":@"?",name]];
                [text addAttribute:NSForegroundColorAttributeName value:on ? UIColor.systemMintColor : UIColor.lightGrayColor range:NSMakeRange(0,1)];
                chip.attributedText=text; chip.accessibilityValue=known ? (on ? @"开关已开" : @"开关已关") : @"读取失败";
            }
        });
    });
}
@end
