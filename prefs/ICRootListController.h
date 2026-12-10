// SPDX-License-Identifier: MIT
#import <Preferences/PSListController.h>
@class PSSpecifier;

@interface ICRootListController : PSListController
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)showRuntimeStatus;
- (void)openLibrary;
@end
