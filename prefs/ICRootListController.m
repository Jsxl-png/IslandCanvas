// SPDX-License-Identifier: MIT
#import "ICRootListController.h"
#import "ICLibraryController.h"
#import "../Shared/ICShared.h"
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import <UIKit/UIKit.h>
#import <math.h>
#import <objc/runtime.h>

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
    if ([key isEqualToString:@"speed"]) self.valueLabel.text = [NSString stringWithFormat:@"%.2f×", v];
    else if ([key isEqualToString:@"opacity"]) self.valueLabel.text = [NSString stringWithFormat:@"%.0f%%", v * 100];
    else self.valueLabel.text = [NSString stringWithFormat:@"%.0f 点", v];
    self.slider.accessibilityValue = self.valueLabel.text;
}
- (void)changed:(UISlider *)slider {
    NSString *key = [self.specifier propertyForKey:@"key"];
    double step = [key isEqualToString:@"speed"] ? 0.05 : ([key isEqualToString:@"opacity"] ? 0.01 : 1.0);
    slider.value = round(slider.value / step) * step;
    [self updateValue];
    // VoiceOver/keyboard changes do not deliver a touch-up event.
    if (!slider.tracking) [self commit:slider];
}
- (void)commit:(UISlider *)slider {
    [(ICRootListController *)self.specifier.target setPreferenceValue:@(slider.value) specifier:self.specifier];
}
@end

@implementation ICRootListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"IslandCanvas";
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
            NSString *symbol = [s propertyForKey:@"ICSymbol"];
            if (symbol.length) [s setProperty:[UIImage systemImageNamed:symbol] forKey:@"iconImage"];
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
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSpecifiers];
}
- (void)refreshPreferences {
    if (self.isViewLoaded && self.view.window && !self.presentedViewController && self.navigationController.topViewController == self) {
        // Do not destroy a slider while the user is dragging it.
        for (UITableViewCell *cell in self.tableView.visibleCells) {
            if ([cell isKindOfClass:ICSliderCell.class] && [(ICSliderCell *)cell slider].tracking) return;
        }
        [self reloadSpecifiers];
    }
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    return key.length ? (ICReadSettings()[key] ?: [specifier propertyForKey:@"default"]) : nil;
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || !value) return;
    NSDictionary *ranges = @{@"speed": @[@0.25, @4], @"size": @[@16, @64], @"offsetX": @[@(-120), @120],
                             @"offsetY": @[@(-60), @160], @"opacity": @[@0, @1], @"mode": @[@0, @2], @"fitMode": @[@0, @1]};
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
- (void)openLibrary {
    [self.navigationController pushViewController:[[ICLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}
@end
