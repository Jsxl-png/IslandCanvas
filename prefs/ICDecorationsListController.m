// SPDX-License-Identifier: MIT
#import "ICDecorationsListController.h"
#import "ICDecorationMaterialController.h"
#import "../Shared/ICDecorations.h"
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
@end

// Reads and writes share a process-local serial queue across all three panes.
// CFPreferences I/O never runs from a UI getter or on the main thread here.
static dispatch_queue_t ICDecorationPreferencesQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.jsxl.islandcanvas.decorations.prefs", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
@interface ICDecorationsListController ()
@property(nonatomic, copy) NSDictionary *decorationSnapshot;
@property(nonatomic) NSUInteger pendingWrites;
@property(nonatomic) NSUInteger refreshGeneration;
@property(nonatomic) int decorationNotifyToken;
@property(nonatomic) BOOL hasDecorationNotifyToken;
@property(nonatomic) BOOL sourceReadFailed;
@end

@implementation ICDecorationsListController
@synthesize pageName = _pageName;
- (NSString *)pageName { return _pageName ?: @"Decorations"; }
- (void)setPageName:(NSString *)pageName {
    if (![@[@"Decorations", @"RecordingStyle", @"AlbumStyle"] containsObject:pageName]) return;
    if ([_pageName isEqualToString:pageName]) return;
    _pageName = [pageName copy];
    _specifiers = nil;
    if (self.isViewLoaded) [self reloadSpecifiers];
}
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:self.pageName target:self];
    return _specifiers;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.decorationSnapshot = ICDecorationDefaults();
    self.title = [self.pageName isEqualToString:@"RecordingStyle"] ? @"录屏点样式" :
        ([self.pageName isEqualToString:@"AlbumStyle"] ? @"专辑样式" : @"独立装饰设置");
    __weak typeof(self) weakSelf = self;
    int token = -1;
    if (notify_register_dispatch(ICDecorationsChangedNotification.UTF8String, &token,
        dispatch_get_main_queue(), ^(__unused int observedToken) {
            [weakSelf refreshDecorationSnapshot];
        }) == NOTIFY_STATUS_OK) {
        self.decorationNotifyToken = token;
        self.hasDecorationNotifyToken = YES;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshDecorationSnapshot)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [self refreshDecorationSnapshot];
}
- (void)dealloc {
    if (_hasDecorationNotifyToken) notify_cancel(_decorationNotifyToken);
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshDecorationSnapshot];
}
- (BOOL)hasTrackingSlider {
    if (!self.isViewLoaded) return NO;
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:self.view];
    NSUInteger budget = 512;
    while (views.count && budget--) {
        UIView *view = views.lastObject;
        [views removeLastObject];
        if ([view isKindOfClass:UISlider.class] && ((UISlider *)view).tracking) return YES;
        [views addObjectsFromArray:view.subviews];
    }
    return views.count > 0;
}
- (void)reloadDecorationsWhenIdle {
    if (!self.isViewLoaded || !self.view.window || self.presentedViewController ||
        self.pendingWrites || [self hasTrackingSlider]) return;
    [self reloadSpecifiers];
}
- (void)refreshDecorationSnapshot {
    if (self.pendingWrites) return;
    NSUInteger generation = ++self.refreshGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDecorationPreferencesQueue(), ^{
        NSDictionary *snapshot = ICReadDecorations();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || generation != strongSelf.refreshGeneration || strongSelf.pendingWrites) return;
            strongSelf.sourceReadFailed = !snapshot;
            strongSelf.navigationItem.prompt = snapshot ? nil : @"独立源配置暂不可读；保存时会重新验证";
            if (snapshot) strongSelf.decorationSnapshot = snapshot;
            [strongSelf reloadDecorationsWhenIdle];
        });
    });
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (![key isKindOfClass:NSString.class]) return nil;
    return (self.decorationSnapshot ?: ICDecorationDefaults())[key];
}
- (void)showDecorationError:(NSString *)message {
    if (self.presentedViewController || !self.view.window) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"独立设置未保存"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (![key isKindOfClass:NSString.class] || !value) return;
    NSDictionary *validated = ICNormalizeDecorations(@{key:value});
    if (!validated) { [self showDecorationError:@"数值、方向或素材标识无效；没有保存。"]; return; }
    NSDictionary *patch = @{key:validated[key]};
    NSMutableDictionary *optimistic = [(self.decorationSnapshot ?: ICDecorationDefaults()) mutableCopy];
    [optimistic addEntriesFromDictionary:patch];
    self.decorationSnapshot = [optimistic copy];
    ++self.pendingWrites;
    ++self.refreshGeneration; // Invalidate reads queued before this edit.
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDecorationPreferencesQueue(), ^{
        NSError *error = nil;
        BOOL saved = ICWriteDecorations(patch, &error);
        NSDictionary *snapshot = ICReadDecorations();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (strongSelf.pendingWrites) --strongSelf.pendingWrites;
            if (!strongSelf.pendingWrites) {
                strongSelf.sourceReadFailed = !snapshot;
                strongSelf.navigationItem.prompt = snapshot ? nil : @"独立源配置暂不可读；保存时会重新验证";
                // A failed read must not leave an optimistic enabled value shown.
                strongSelf.decorationSnapshot = snapshot ?: ICDecorationDefaults();
                [strongSelf reloadDecorationsWhenIdle];
            }
            if (!saved) [strongSelf showDecorationError:error.localizedDescription ?: @"配置同步失败，请重新读取后重试。"]; 
        });
    });
}
- (void)openRecordingLibrary {
    ICDecorationMaterialController *library = [[ICDecorationMaterialController alloc]
        initWithSelectionKey:@"recordingSelectedID"];
    [self.navigationController pushViewController:library animated:YES];
}
- (void)openAlbumLibrary {
    ICDecorationMaterialController *library = [[ICDecorationMaterialController alloc]
        initWithSelectionKey:@"albumSelectedID"];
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
            if (key) [weakSelf setPreferenceValue:@(number) specifier:specifier];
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
- (instancetype)init {
    if ((self = [super init])) self.pageName = @"RecordingStyle";
    return self;
}
@end
@implementation ICAlbumStyleListController
- (instancetype)init {
    if ((self = [super init])) self.pageName = @"AlbumStyle";
    return self;
}
@end
