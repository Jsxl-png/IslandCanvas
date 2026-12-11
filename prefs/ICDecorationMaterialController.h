// SPDX-License-Identifier: MIT
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Independent SOURCE-library PNG/GIF picker. It never writes compact/expanded
// settings or enables a feature. Invalid selection keys return nil.
@interface ICDecorationMaterialController : UITableViewController
- (nullable instancetype)initWithSelectionKey:(NSString *)selectionKey;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)name bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
