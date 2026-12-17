// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString * const ICDecorationsDomain;
FOUNDATION_EXPORT NSString * const ICDecorationsChangedNotification;

// Closed schema. BOOL keys accept only NSNumber 0/1. Direction is -1 (counter-
// clockwise), 0 (off), 1 (clockwise), never two competing switches. Album's
// albumRotation switch additionally gates rotation without losing its direction.
#define IC_DECORATION_BOOL_FIELDS(X) \
    X(enabled, NO) X(independentSwitches, NO) X(recordingEnabled, NO) X(recordingSyncCompactPlayback, NO) X(heartbeatEnabled, NO) \
    X(albumModuleEnabled, NO) X(albumEnabled, NO) X(albumReplacementEnabled, NO) \
    X(albumExpandedReplacementEnabled, YES) X(albumExpandedSyncPlayback, NO) \
    X(albumExpandedHeartbeatEnabled, NO) X(albumExpandedEnabled, NO) X(albumHideBackdrop, NO) \
    X(albumSideHideBackdrop, NO) \
    X(albumSyncPlayback, NO) X(albumHeartbeatEnabled, NO) \
    X(albumCircle, YES) X(albumRotation, YES) \
    X(albumExpandedCircle, NO) X(albumExpandedRotation, NO) \
    X(albumExpandedHideBackdrop, NO)
#define IC_DECORATION_NUMBER_FIELDS(X) \
    X(recordingPlaybackSpeed, 1.0, 0.25, 4.0) \
    X(recordingOpacity, 1.0, 0.25, 1.0) \
    X(albumPlaybackSpeed, 1.0, 0.25, 4.0) \
    X(albumOpacity, 1.0, 0.0, 1.0) \
    X(rotationSpeed, 1.0, 0.25, 3.0) \
    X(heartbeatSpeed, 1.0, 0.1, 3.0) \
    X(shortcutScale, 1.0, 0.5, 5.0) \
    X(shortcutOffset, 0.0, -5.0, 5.0) \
    X(ccLeftScale, 1.0, 0.5, 5.0) \
    X(ccRightScale, 1.0, 0.5, 5.0) \
    X(ccOffset, -1.0, -5.0, 5.0) \
    X(albumSpeed, 0.25, 0.1, 3.0) \
    X(albumSyncPlaybackSpeed, 1.0, 0.25, 4.0) \
    X(albumHeartbeatSpeed, 1.0, 0.1, 3.0) \
    X(albumLeftScale, 1.0, 0.5, 1.5) \
    X(albumRightScale, 1.0, 0.5, 1.5) \
    X(albumSideScale, 1.0, 0.5, 1.5) \
    X(albumLeftOffset, 0.0, -5.0, 5.0) \
    X(albumExpandedRightScale, 1.0, 0.5, 5.0) \
    X(albumExpandedHeartbeatSpeed, 1.0, 0.1, 3.0) \
    X(albumExpandedSpeed, 0.25, 0.1, 3.0) \
    X(albumExpandedPlaybackSpeed, 1.0, 0.25, 4.0) \
    X(albumExpandedOpacity, 1.0, 0.0, 1.0) \
    X(albumExpandedScale, 1.0, 0.5, 5.0) \
    X(albumExpandedOffsetX, 0.0, -5.0, 5.0) \
    X(albumExpandedOffsetY, 0.0, -5.0, 5.0)
#define IC_DECORATION_DIRECTION_FIELDS(X) \
    X(rotationDirection, 1) X(albumRotationDirection, 1) X(albumExpandedRotationDirection, 1)
#define IC_DECORATION_SELECTION_FIELDS(X) \
    X(recordingSelectedID) X(albumSelectedID) X(albumExpandedSelectedID)

// Pure, immutable, independent of filesystem, process identity and preferences.
// Normalize accepts a partial dictionary, fills defaults and clamps finite real
// numbers to the ranges above. Unknown keys, bad types, NaN/Inf, invalid enums or
// IDs return nil. IDs must be empty or a hyphenated UUID (lowercase output).
// No materialData, paths, URLs, PNG/GIF bytes or legacy direction booleans.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ICDecorationDefaults(void);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICNormalizeDecorations(id _Nullable input);

// Source access is only for mobile real/effective UID + exact bundle identifier,
// process name AND dyld executable path of Preferences / SpringBoard. MRUI and
// root are refused. Fixed custom applicationID, CurrentUser, AnyHost: NOT
// kCFPreferencesCurrentApplication, AnyUser or root's preference domain.
FOUNDATION_EXPORT BOOL ICDecorationsCanAccessSource(void);
// Sync APIs: callers doing UI work must use a background serial queue.
// Missing domain returns defaults; identity/sync/schema failure returns nil.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICReadDecorations(void);
// Validates the entire partial patch before touching storage, merges with a
// validated current snapshot, then writes ONLY changed keys. Disjoint processes
// cannot clobber one another's unrelated keys; same-key conflicts are last-write
// wins (CFPreferences offers no cross-process transaction). Successful sync only
// posts the Darwin notification. A sync failure reports NO (no notification);
// CFPreferences cannot promise transactional rollback on an I/O failure.
FOUNDATION_EXPORT BOOL ICWriteDecorations(NSDictionary<NSString *, id> *patch,
                                         NSError * _Nullable * _Nullable error);
NS_ASSUME_NONNULL_END
