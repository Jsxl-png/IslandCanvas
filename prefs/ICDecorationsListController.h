// SPDX-License-Identifier: MIT
#import <Preferences/PSListController.h>
@class PSSpecifier;

NS_ASSUME_NONNULL_BEGIN
// Shared implementation for the three direct decoration pages.
@interface ICDecorationsListController : PSListController
@property(nonatomic, readonly) NSString *pageName;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)openRecordingLibrary;
- (void)openRecordingRightLibrary;
- (void)openAlbumLibrary;
- (void)openExpandedAlbumLibrary;
- (void)editNumericValue;
@end
@interface ICRecordingStyleListController : ICDecorationsListController
@end
@interface ICAlbumStyleListController : ICDecorationsListController
@end
@interface ICExpandedAlbumStyleListController : ICDecorationsListController
@end
@interface ICRecordingRightListController : ICDecorationsListController
@end
@interface ICRecordingRightAnimationListController : ICDecorationsListController
@end
@interface ICRecordingRightPositionListController : ICDecorationsListController
@end
NS_ASSUME_NONNULL_END
