// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ICVideoBackgroundDomain;
FOUNDATION_EXPORT NSString * const ICVideoBackgroundChangedNotification;
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ICVideoBackgroundDefaults(void);
/* All settings/list/path/delete calls below are synchronous and MUST be made
 * off-main (prefer a serial utility queue). They are authorized only for the
 * exact mobile Preferences and SpringBoard executable gates shared by the
 * existing independent decorations API. Preferences are isolated in
 * com.jsxl.islandcanvas.videobackground; no other setting/switch is touched.
 * Returned dictionaries are immutable snapshots. */
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICVideoBackgroundReadSettings(void);
FOUNDATION_EXPORT BOOL ICVideoBackgroundWriteSettings(NSDictionary *patch,
    NSError * _Nullable * _Nullable error);
/* Metadata only: id, filename, kind and bytes; never caller-controlled paths. */
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable ICVideoBackgroundListMaterials(void);
/* Begins access immediately, performs all copies/validation off-main on the
 * module's serial queue, and invokes completion on main. Picker URLs are never
 * persisted. The built-in runtime reader must keep players muted/no audio session. */
typedef void (^ICVideoBackgroundImportCompletion)(NSString * _Nullable identifier,
    NSError * _Nullable error);
FOUNDATION_EXPORT void ICVideoBackgroundImportURL(NSURL *url,
    ICVideoBackgroundImportCompletion completion);
/* Deletes only the canonical ID's owned file; clears only matching selectedID. */
FOUNDATION_EXPORT BOOL ICVideoBackgroundDeleteMaterial(NSString *identifier,
    NSError * _Nullable * _Nullable error);
/* A validated URL within the fixed library only. Call off-main, then revalidate
 * in the utility queue immediately before creating the AVURLAsset/player. */
FOUNDATION_EXPORT NSURL * _Nullable ICVideoBackgroundMaterialURL(NSString *identifier);
FOUNDATION_EXPORT NSString *ICVideoBackgroundDirectoryPath(void);

NS_ASSUME_NONNULL_END
