// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString * const ICVideoBackgroundDomain;
FOUNDATION_EXPORT NSString * const ICVideoBackgroundChangedNotification;

/* Shared is the beta18 flat-root compatibility library. Compact/Expanded/Side use
 * independent roots unless sharedBackground is enabled. */
typedef NS_ENUM(NSInteger, ICVideoBackgroundLibraryScope) {
    ICVideoBackgroundLibraryScopeShared = 0,
    ICVideoBackgroundLibraryScopeCompact = 1,
    ICVideoBackgroundLibraryScopeExpanded = 2,
    ICVideoBackgroundLibraryScopeSide = 3,
};
/* Source-compatible aliases for callers using the shorter beta20 spelling. */
typedef ICVideoBackgroundLibraryScope ICVideoBackgroundScope;
#define ICVideoBackgroundScopeShared ICVideoBackgroundLibraryScopeShared
#define ICVideoBackgroundScopeCompact ICVideoBackgroundLibraryScopeCompact
#define ICVideoBackgroundScopeExpanded ICVideoBackgroundLibraryScopeExpanded
#define ICVideoBackgroundScopeSide ICVideoBackgroundLibraryScopeSide

/* Canonical settings: sharedBackground=YES, selectedSharedID (also projected
 * as sharedSelectedID), compactSelectedID, expandedSelectedID, selectedSideID,
 * sideEnabled=NO, hideBlackPill=YES. Legacy banner-background values are ignored. Legacy selectedID reads as
 * the shared selection. Obsolete speed is removed; playback is fixed at 1x. */
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ICVideoBackgroundDefaults(void);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICVideoBackgroundReadSettings(void);
FOUNDATION_EXPORT BOOL ICVideoBackgroundWriteSettings(NSDictionary *patch,
    NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSString *ICVideoBackgroundSelectionKeyForScope(ICVideoBackgroundLibraryScope scope,
    BOOL sharedBackground);
FOUNDATION_EXPORT NSString * _Nullable ICVideoBackgroundSelectedIDForScope(
    NSDictionary<NSString *, id> *settings, ICVideoBackgroundLibraryScope scope);
/* Synchronous settings, library enumeration, path and deletion APIs MUST be
 * called off-main. Access retains the existing exact Preferences/SpringBoard
 * process gates and returns immutable metadata without caller-controlled paths. */
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
ICVideoBackgroundListMaterials(ICVideoBackgroundLibraryScope scope);
typedef void (^ICVideoBackgroundImportCompletion)(NSString * _Nullable identifier,
    NSError * _Nullable error);
/* Copies a stable local Photos-provider/Files URL immediately on a serial queue;
 * completion is always delivered on main. */
FOUNDATION_EXPORT void ICVideoBackgroundImportURL(NSURL *url,
    ICVideoBackgroundLibraryScope scope, ICVideoBackgroundImportCompletion completion);
FOUNDATION_EXPORT BOOL ICVideoBackgroundDeleteMaterial(ICVideoBackgroundLibraryScope scope,
    NSString *identifier, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSURL * _Nullable ICVideoBackgroundMaterialURL(
    ICVideoBackgroundLibraryScope scope, NSString *identifier);
FOUNDATION_EXPORT NSString * _Nullable ICVideoBackgroundDirectoryPathForScope(
    ICVideoBackgroundLibraryScope scope);
FOUNDATION_EXPORT NSString * _Nullable ICVideoBackgroundDirectoryPath(void);

NS_ASSUME_NONNULL_END
