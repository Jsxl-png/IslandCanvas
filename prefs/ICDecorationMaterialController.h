// SPDX-License-Identifier: MIT
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Independent SOURCE-library PNG/GIF picker and shared-file manager. Metadata
// lists precede lazy, bounded thumbnails/preview. Photos can explicitly convert
// static JPEG/HEIC/HEIF to PNG; animated representations are never flattened.
// It never writes compact/expanded settings or enables a feature. Invalid
// selection keys return nil; cancel-selection mutates ONLY the supplied slot.
@interface ICDecorationMaterialController : UITableViewController
- (nullable instancetype)initWithSelectionKey:(NSString *)selectionKey;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)name bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
