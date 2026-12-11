// SPDX-License-Identifier: MIT
#import <Preferences/PSListController.h>
@class PSSpecifier;

NS_ASSUME_NONNULL_BEGIN
// Independent preferences controller. Only these three page names are accepted:
// Decorations, RecordingStyle, AlbumStyle. No root controller/runtime dependency.
@interface ICDecorationsListController : PSListController
@property(nonatomic, copy) NSString *pageName;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)openRecordingLibrary;
- (void)openAlbumLibrary;
- (void)editNumericValue;
@end
@interface ICRecordingStyleListController : ICDecorationsListController
@end
@interface ICAlbumStyleListController : ICDecorationsListController
@end
NS_ASSUME_NONNULL_END
