// SPDX-License-Identifier: MIT
#import <Preferences/PSListController.h>
#import <UIKit/UIKit.h>
@class PSSpecifier;

@interface ICVideoBackgroundController : PSListController
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)openLibrary;
- (void)editOpacity;
- (void)editSpeed;
@end

@interface ICVideoBackgroundListController : ICVideoBackgroundController
@end

@interface ICVideoBackgroundLibraryController : UITableViewController
@end
