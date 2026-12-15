// SPDX-License-Identifier: MIT
#import <Preferences/PSListController.h>
#import <UIKit/UIKit.h>
#import "../Shared/ICVideoBackground.h"
@class PSSpecifier;

@interface ICVideoBackgroundController : PSListController
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)openLibrary;
- (void)openCompactLibrary;
- (void)openExpandedLibrary;
- (void)openSideLibrary;
- (void)openSharedMaterialDirectory;
- (void)openCompactMaterialDirectory;
- (void)openExpandedMaterialDirectory;
- (void)openSideMaterialDirectory;
@end

@interface ICVideoBackgroundListController : ICVideoBackgroundController
@end

@interface ICVideoBackgroundLibraryController : UIViewController
- (instancetype)initWithScope:(ICVideoBackgroundLibraryScope)scope;
+ (void)openDirectoryForScope:(ICVideoBackgroundLibraryScope)scope presentingFrom:(UIViewController *)controller;
@end
