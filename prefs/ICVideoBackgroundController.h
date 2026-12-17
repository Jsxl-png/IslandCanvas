// SPDX-License-Identifier: MIT
#import <Preferences/PSListController.h>
#import <UIKit/UIKit.h>
#import "../Shared/ICVideoBackground.h"
@class PSSpecifier;

@interface ICVideoBackgroundController : PSListController
/* Subclass presentation only; persistence remains on the verified serial flow. */
- (NSString *)videoSettingsResourceName;
- (NSString *)videoSettingsTitle;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)openLibrary;
- (void)openMainLibrary;
- (void)openCompactLibrary;
- (void)openExpandedLibrary;
- (void)openSideLibrary;
- (void)openLockScreenLibrary;
- (void)openAppPicker;
- (void)openMainMaterialDirectory;
- (void)openLockScreenMaterialDirectory;
- (void)reloadConfiguration;
- (void)openSharedMaterialDirectory;
- (void)openCompactMaterialDirectory;
- (void)openExpandedMaterialDirectory;
- (void)openSideMaterialDirectory;
@end

@interface ICVideoBackgroundListController : ICVideoBackgroundController
@end

@interface ICControlCenterVideoController : ICVideoBackgroundController
- (void)openControlCenterLibrary;
- (void)openControlCenterMaterialDirectory;
@end

@interface ICVideoBackgroundLibraryController : UIViewController
- (instancetype)initWithScope:(ICVideoBackgroundLibraryScope)scope;
+ (void)openDirectoryForScope:(ICVideoBackgroundLibraryScope)scope presentingFrom:(UIViewController *)controller;
@end
