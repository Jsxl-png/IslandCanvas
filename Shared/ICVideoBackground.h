// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString * const ICVideoBackgroundDomain;
FOUNDATION_EXPORT NSString * const ICVideoBackgroundChangedNotification;

/* Shared is the beta18 flat-root compatibility library. Compact/Expanded/Side use
 * independent roots unless sharedBackground is enabled. Main shares the physical
 * Shared root but has independent selection; deleting a shared-root asset clears
 * only matching Main/legacy Shared selection values. */
typedef NS_ENUM(NSInteger, ICVideoBackgroundLibraryScope) {
    ICVideoBackgroundLibraryScopeShared = 0,
    ICVideoBackgroundLibraryScopeCompact = 1,
    ICVideoBackgroundLibraryScopeExpanded = 2,
    ICVideoBackgroundLibraryScopeSide = 3,
    ICVideoBackgroundLibraryScopeMain = 4,
    ICVideoBackgroundLibraryScopeLockScreen = 5,
};
/* Source-compatible aliases for callers using the shorter beta20 spelling. */
typedef ICVideoBackgroundLibraryScope ICVideoBackgroundScope;
#define ICVideoBackgroundScopeShared ICVideoBackgroundLibraryScopeShared
#define ICVideoBackgroundScopeCompact ICVideoBackgroundLibraryScopeCompact
#define ICVideoBackgroundScopeExpanded ICVideoBackgroundLibraryScopeExpanded
#define ICVideoBackgroundScopeSide ICVideoBackgroundLibraryScopeSide
#define ICVideoBackgroundScopeMain ICVideoBackgroundLibraryScopeMain
#define ICVideoBackgroundScopeLockScreen ICVideoBackgroundLibraryScopeLockScreen
/* Main uses the legacy Shared files under an independent mainSelectedID key;
 * Side and LockScreen keep their own roots/selection keys. */

/* Canonical settings: sharedBackground=YES, selectedSharedID (also projected as
 * sharedSelectedID and selectedID), mainSelectedID (falls back to the legacy
 * shared selection only when its own stored key is absent), compactSelectedID,
 * expandedSelectedID, selectedSideID, lockScreenSelectedID, sideEnabled=NO,
 * hideBlackPill=YES. Main shares the existing Shared directory while storing
 * an independent selection. Side and LockScreen use independent selection
 * keys; LockScreen always uses its own fixed directory. Shared-root deletion
 * clears only selection aliases matching that deleted ID. Video policy defaults:
 * mainEnabled=YES, notificationEnabled=NO, lockScreenEnabled=NO, glassEnabled=NO,
 * loopEnabled=YES, diagnosticLogging=NO, triggerMode=0, selectedApps=[]. Legacy
 * banner-background values are ignored. Obsolete speed is removed; playback is
 * fixed at 1x. */
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ICVideoBackgroundDefaults(void);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICVideoBackgroundReadSettings(void);
/* Same fail-closed read, with a value-free failure reason for the settings UI.
 * Empty schema-key copies are valid; failed sync/copy/schema checks are not. */
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICVideoBackgroundReadSettingsWithError(
    NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL ICVideoBackgroundWriteSettings(NSDictionary *patch,
    NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSString *ICVideoBackgroundSelectionKeyForScope(ICVideoBackgroundLibraryScope scope,
    BOOL sharedBackground);
FOUNDATION_EXPORT NSString * _Nullable ICVideoBackgroundSelectedIDForScope(
    NSDictionary<NSString *, id> *settings, ICVideoBackgroundLibraryScope scope);
/* New UI/runtime callers use these for Main/Side/LockScreen, bypassing the
 * legacy sharedBackground projection. Unsupported scopes return nil/empty. */
FOUNDATION_EXPORT NSString *ICVideoBackgroundIndependentSelectionKeyForScope(
    ICVideoBackgroundLibraryScope scope);
FOUNDATION_EXPORT NSString * _Nullable ICVideoBackgroundSelectedIDForIndependentScope(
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
/* UI cancellation lease: evaluated on the serial worker before staging and
 * immediately before final linkat commit. Must not touch UIKit; nil preserves
 * the legacy API. A rejected commit cleans its staging files, not other assets. */
typedef BOOL (^ICVideoBackgroundImportAuthorization)(void);
FOUNDATION_EXPORT void ICVideoBackgroundImportAuthorizedURL(NSURL *url,
    ICVideoBackgroundLibraryScope scope, ICVideoBackgroundImportAuthorization _Nullable authorization,
    ICVideoBackgroundImportCompletion completion);
FOUNDATION_EXPORT BOOL ICVideoBackgroundDeleteMaterial(ICVideoBackgroundLibraryScope scope,
    NSString *identifier, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSURL * _Nullable ICVideoBackgroundMaterialURL(
    ICVideoBackgroundLibraryScope scope, NSString *identifier);
FOUNDATION_EXPORT NSString * _Nullable ICVideoBackgroundDirectoryPathForScope(
    ICVideoBackgroundLibraryScope scope);
FOUNDATION_EXPORT NSString * _Nullable ICVideoBackgroundDirectoryPath(void);

NS_ASSUME_NONNULL_END
