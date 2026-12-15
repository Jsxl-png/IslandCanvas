/* Third-party source port: NotificationIconFlight 1.6.3, author/maintainer saoqiang.
 * User confirmed permission to modify, integrate and redistribute on 2026-12-15.
 * Original source has no public license grant; NOT covered by IslandCanvas MIT.
 * See ThirdParty/NotificationIconFlight/NOTICE.md for scope and provenance.
 */
#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <CoreFoundation/CoreFoundation.h>

@interface ICNotificationFlightListController : PSListController
@end

@implementation ICNotificationFlightListController {
    UIScrollView *_scroll;
    UIStackView *_stack;
    NSUserDefaults *_prefs;
    UIView *_expandedChooser;
    NSString *_expandedKey;
}
static NSString *const kDomain = @"com.jsxl.islandcanvas.notificationflight";
static UIColor *RGB(CGFloat r,CGFloat g,CGFloat b){return [UIColor colorWithRed:r/255. green:g/255. blue:b/255. alpha:1];}
- (void)loadView {
    UIView *root=[UIView new]; root.backgroundColor=RGB(244,244,248); UIViewController *baseController=self; baseController.view=root; self.title=@"通知弹幕独立设置";
    _prefs=[[NSUserDefaults alloc] initWithSuiteName:kDomain];
    _scroll=[UIScrollView new]; _scroll.translatesAutoresizingMaskIntoConstraints=NO; _scroll.alwaysBounceVertical=YES; _scroll.backgroundColor=root.backgroundColor;
    [root addSubview:_scroll];
    [NSLayoutConstraint activateConstraints:@[[ _scroll.topAnchor constraintEqualToAnchor:root.safeAreaLayoutGuide.topAnchor],[ _scroll.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],[ _scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],[ _scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor]]];
    _stack=[[UIStackView alloc] init]; _stack.axis=UILayoutConstraintAxisVertical; _stack.spacing=0; _stack.translatesAutoresizingMaskIntoConstraints=NO;
    [_scroll addSubview:_stack];
    [NSLayoutConstraint activateConstraints:@[[ _stack.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:18],[ _stack.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-22],[ _stack.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:18],[ _stack.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-18],[ _stack.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-36]]];
    [self buildPanel];
}
- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color {
    UILabel *l=[UILabel new]; l.text=text; l.font=[UIFont systemFontOfSize:size weight:weight]; l.textColor=color; l.numberOfLines=1; return l;
}
- (UIView *)header {
    UIView *card=[UIView new];card.translatesAutoresizingMaskIntoConstraints=NO;card.backgroundColor=RGB(27,30,40);card.layer.cornerRadius=24;card.layer.masksToBounds=YES;
    UIImageView *avatar=[UIImageView new];avatar.translatesAutoresizingMaskIntoConstraints=NO;avatar.image=[UIImage imageNamed:@"NotificationFlight/avatar" inBundle:[NSBundle bundleForClass:self.class] compatibleWithTraitCollection:nil];avatar.contentMode=UIViewContentModeScaleAspectFill;avatar.layer.cornerRadius=14;avatar.layer.masksToBounds=YES;
    UILabel *title=[self label:@"通知弹幕" size:26 weight:UIFontWeightSemibold color:UIColor.whiteColor];
    UILabel *sub=[self label:@"Notification Icon Flight" size:14 weight:UIFontWeightMedium color:RGB(142,210,197)];
    UIStackView *texts=[[UIStackView alloc] initWithArrangedSubviews:@[title,sub]];texts.axis=UILayoutConstraintAxisVertical;texts.spacing=5;texts.translatesAutoresizingMaskIntoConstraints=NO;
    [card addSubview:avatar];[card addSubview:texts];
    [NSLayoutConstraint activateConstraints:@[[card.heightAnchor constraintEqualToConstant:126],[avatar.widthAnchor constraintEqualToConstant:60],[avatar.heightAnchor constraintEqualToConstant:60],[avatar.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:22],[avatar.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],[texts.leadingAnchor constraintEqualToAnchor:avatar.trailingAnchor constant:16],[texts.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],[texts.trailingAnchor constraintLessThanOrEqualToAnchor:card.trailingAnchor constant:-12]]];
    return card;
}
- (void)addSection:(NSString *)title { UILabel *l=[self label:title size:16 weight:UIFontWeightSemibold color:RGB(77,125,118)];l.translatesAutoresizingMaskIntoConstraints=NO;[_stack addArrangedSubview:l];[l.heightAnchor constraintEqualToConstant:42].active=YES; }
- (UIView *)row:(NSString *)title subtitle:(NSString *)subtitle type:(NSInteger)type key:(NSString *)key options:(NSArray *)options {
    UIView *row=[UIView new];row.backgroundColor=UIColor.whiteColor;row.layer.cornerRadius=18;row.layer.masksToBounds=YES;row.translatesAutoresizingMaskIntoConstraints=NO;
    UILabel *main=[self label:title size:18 weight:UIFontWeightMedium color:RGB(34,36,42)];
    UILabel *detail=[self label:subtitle size:13 weight:UIFontWeightRegular color:RGB(135,137,145)];
    if([key isEqualToString:@"FlightTrailStyleV10"]){NSArray *names=@[@"蓝色拖尾",@"紫色星屑",@"金色火花",@"冰蓝流星"];NSInteger v=[_prefs integerForKey:key];if(v<0||v>=names.count)v=0;detail.text=names[v];}
    UIStackView *labels=[[UIStackView alloc] initWithArrangedSubviews:@[main,detail]];labels.axis=UILayoutConstraintAxisVertical;labels.spacing=3;labels.translatesAutoresizingMaskIntoConstraints=NO;[row addSubview:labels];
    [NSLayoutConstraint activateConstraints:@[[row.heightAnchor constraintEqualToConstant:78],[labels.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:18],[labels.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]]];
    if(type==0){
        UISwitch *sw=[UISwitch new];sw.onTintColor=RGB(42,187,151);sw.translatesAutoresizingMaskIntoConstraints=NO;sw.accessibilityIdentifier=key;
        BOOL def=NO; // Explicit opt-in: both notification visuals default off.
        [sw setOn:[_prefs objectForKey:key]?[_prefs boolForKey:key]:def animated:NO];[sw addTarget:self action:@selector(toggleChanged:) forControlEvents:UIControlEventValueChanged];[row addSubview:sw];
        [NSLayoutConstraint activateConstraints:@[[sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-18],[sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],[labels.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-12]]];
    } else {
        row.accessibilityIdentifier=key;
        UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];button.translatesAutoresizingMaskIntoConstraints=NO;button.accessibilityIdentifier=key;button.tag=type;[button setTitle:(type==1?@"›":subtitle) forState:UIControlStateNormal];button.titleLabel.font=[UIFont systemFontOfSize:18 weight:UIFontWeightMedium];[button setTitleColor:RGB(111,116,124) forState:UIControlStateNormal];button.contentHorizontalAlignment=UIControlContentHorizontalAlignmentRight;
        if(type==2){NSInteger count=[_prefs objectForKey:key]?[_prefs integerForKey:key]:3;if(count<1||count>10)count=3;[button setTitle:[NSString stringWithFormat:@"%ld",(long)count] forState:UIControlStateNormal];}
        [button addTarget:self action:@selector(optionTapped:) forControlEvents:UIControlEventTouchUpInside];[row addSubview:button];
        [NSLayoutConstraint activateConstraints:@[[button.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],[button.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],[button.topAnchor constraintEqualToAnchor:row.topAnchor],[button.bottomAnchor constraintEqualToAnchor:row.bottomAnchor]]];
    }
    [_stack addArrangedSubview:row];return row;
}
- (void)toggleChanged:(UISwitch *)sw { NSString *key=sw.accessibilityIdentifier;[_prefs setBool:sw.isOn forKey:key];[_prefs synchronize];CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),(__bridge CFStringRef)[kDomain stringByAppendingString:@"/changed"],NULL,NULL,YES); }
- (void)optionTapped:(UIButton *)button {
    NSString *key=button.accessibilityIdentifier;
    if(_expandedChooser && [_expandedKey isEqualToString:key]) {
        [_stack removeArrangedSubview:_expandedChooser]; [_expandedChooser removeFromSuperview]; _expandedChooser=nil; _expandedKey=nil; return;
    }
    if(_expandedChooser) { [_stack removeArrangedSubview:_expandedChooser]; [_expandedChooser removeFromSuperview]; _expandedChooser=nil; _expandedKey=nil; }
    BOOL countMode=(button.tag==2); NSArray *choices;
    if(countMode){NSMutableArray *items=[NSMutableArray array];for(NSInteger n=1;n<=10;n++)[items addObject:[NSString stringWithFormat:@"%ld",(long)n]];choices=items;}
    else choices=@[@"蓝色拖尾",@"紫色星屑",@"金色火花",@"冰蓝流星"];
    NSInteger selected=countMode?([_prefs objectForKey:key]?[_prefs integerForKey:key]:3):([_prefs objectForKey:key]?[_prefs integerForKey:key]:0);
    if(countMode){if(selected<1||selected>10)selected=3;}else if(selected<0||selected>=choices.count)selected=0;
    UIView *box=[UIView new];box.backgroundColor=UIColor.whiteColor;box.layer.cornerRadius=18;box.clipsToBounds=YES;box.translatesAutoresizingMaskIntoConstraints=NO;
    UIStackView *list=[UIStackView new];list.axis=UILayoutConstraintAxisVertical;list.spacing=0;list.translatesAutoresizingMaskIntoConstraints=NO;[box addSubview:list];
    [NSLayoutConstraint activateConstraints:@[[list.topAnchor constraintEqualToAnchor:box.topAnchor constant:6],[list.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-6],[list.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:12],[list.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-12]]];
    for(NSUInteger i=0;i<choices.count;i++){
        UIButton *choice=[UIButton buttonWithType:UIButtonTypeSystem];choice.translatesAutoresizingMaskIntoConstraints=NO;choice.accessibilityIdentifier=key;choice.tag=countMode?(NSInteger)i+1:(NSInteger)i;choice.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeft;choice.titleLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightMedium];[choice setTitleColor:RGB(42,48,55) forState:UIControlStateNormal];
        BOOL active=countMode?((NSInteger)i+1==selected):((NSInteger)i==selected);NSString *title=active?[NSString stringWithFormat:@"✓   %@",choices[i]]:[NSString stringWithFormat:@"      %@",choices[i]];[choice setTitle:title forState:UIControlStateNormal];
        [choice addTarget:self action:@selector(chooseInlineOption:) forControlEvents:UIControlEventTouchUpInside];[list addArrangedSubview:choice];[choice.heightAnchor constraintEqualToConstant:42].active=YES;
    }
    NSUInteger rowIndex=[_stack.arrangedSubviews indexOfObject:button.superview];if(rowIndex==NSNotFound)return;
    _expandedChooser=box;_expandedKey=[key copy];[_stack insertArrangedSubview:box atIndex:rowIndex+1];
    [box.heightAnchor constraintEqualToConstant:choices.count*42+12].active=YES;
}
- (void)chooseInlineOption:(UIButton *)choice {
    NSString *key=choice.accessibilityIdentifier;BOOL countMode=[key isEqualToString:@"FlightCount"];NSInteger value=choice.tag;
    [_prefs setInteger:value forKey:key];[_prefs synchronize];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),(__bridge CFStringRef)[kDomain stringByAppendingString:@"/changed"],NULL,NULL,YES);
    for(UIView *row in _stack.arrangedSubviews)if([row.accessibilityIdentifier isEqualToString:key]){
        for(UIView *child in row.subviews){
            if([child isKindOfClass:UIButton.class]){UIButton *b=(UIButton *)child;if(countMode)[b setTitle:[NSString stringWithFormat:@"%ld",(long)value] forState:UIControlStateNormal];}
            if(!countMode&&[child isKindOfClass:UIStackView.class]){UIStackView *labels=(UIStackView *)child;if(labels.arrangedSubviews.count>1&&[labels.arrangedSubviews[1] isKindOfClass:UILabel.class]){NSArray *names=@[@"蓝色拖尾",@"紫色星屑",@"金色火花",@"冰蓝流星"];((UILabel *)labels.arrangedSubviews[1]).text=names[value];}}
        }
        break;
    }
    if(_expandedChooser){[_stack removeArrangedSubview:_expandedChooser];[_expandedChooser removeFromSuperview];_expandedChooser=nil;_expandedKey=nil;}
}
- (void)buildPanel {
    [_stack addArrangedSubview:[self header]];
    UIView *space=[UIView new];[space.heightAnchor constraintEqualToConstant:22].active=YES;[_stack addArrangedSubview:space];
    [self addSection:@"动画开关"];
    [self row:@"文字弹幕" subtitle:@"沿用原版图文弹幕" type:0 key:@"Enabled" options:nil];
    UIView *gap=[UIView new];[gap.heightAnchor constraintEqualToConstant:10].active=YES;[_stack addArrangedSubview:gap];
    [self row:@"灵动岛飞舞动画" subtitle:@"图标沿曲线飞行" type:0 key:@"IslandEnabled" options:nil];
    UIView *g2=[UIView new];[g2.heightAnchor constraintEqualToConstant:18].active=YES;[_stack addArrangedSubview:g2];
    [self addSection:@"粒子与拖尾"];
    [self row:@"粒子效果" subtitle:@"蓝色拖尾" type:1 key:@"FlightTrailStyleV10" options:nil];
    UIView *g3=[UIView new];[g3.heightAnchor constraintEqualToConstant:10].active=YES;[_stack addArrangedSubview:g3];
    [self row:@"飞行拖尾" subtitle:@"图标后方连续柔光尾迹" type:0 key:@"FlightTrailEnabledV3" options:nil];
    UIView *g4=[UIView new];[g4.heightAnchor constraintEqualToConstant:18].active=YES;[_stack addArrangedSubview:g4];
    [self addSection:@"显示设置"];
    [self row:@"图标数量" subtitle:@"1–10 个" type:2 key:@"FlightCount" options:nil];
    UIView *gap5=[UIView new];[gap5.heightAnchor constraintEqualToConstant:18].active=YES;[_stack addArrangedSubview:gap5];
    UIView *footer=[UIView new];footer.backgroundColor=RGB(232,233,238);footer.layer.cornerRadius=18;footer.layer.masksToBounds=YES;footer.translatesAutoresizingMaskIntoConstraints=NO;UILabel *title=[self label:@"通知弹幕 · 图标飞舞" size:16 weight:UIFontWeightSemibold color:RGB(65,69,78)];UILabel *info=[self label:@"图标飞舞 · 独立设置" size:14 weight:UIFontWeightRegular color:RGB(125,129,138)];UIStackView *stack=[[UIStackView alloc]initWithArrangedSubviews:@[title,info]];stack.axis=UILayoutConstraintAxisVertical;stack.spacing=7;stack.translatesAutoresizingMaskIntoConstraints=NO;[footer addSubview:stack];[NSLayoutConstraint activateConstraints:@[[footer.heightAnchor constraintEqualToConstant:84],[stack.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:18],[stack.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor]]];[_stack addArrangedSubview:footer];
}
@end
