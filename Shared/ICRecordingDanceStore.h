// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ICRecordingDanceDomain;
FOUNDATION_EXPORT NSString * const ICRecordingDanceChangedNotification;

/* Recording-only configuration excerpt. This namespace deliberately does not
 * contain album artwork, music-library values, or legacy decoration switches. */
FOUNDATION_EXPORT NSDictionary<NSString *, id> *ICDanceDefaults(void);
/* Accepts a partial dictionary, fills defaults, clamps finite numeric values,
 * rejects unknown keys and invalid types, and canonicalizes UUIDs to lowercase. */
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICDanceNormalize(id _Nullable input);
/* Synchronous preference I/O is rejected on the main thread. Missing domain is
 * defaults; a synchronization/read failure returns nil. */
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ICDanceRead(void);
/* Strict partial patch; only changed keys are saved. No unrelated keys are
 * removed or rewritten. The changed notification follows successful sync only. */
FOUNDATION_EXPORT BOOL ICDanceWrite(NSDictionary *patch,
    NSError * _Nullable * _Nullable error);
/* Conditional deletion cleanup for the shared material library. `cleared` is
 * set only when this call actually cleared a matching dance selection. */
FOUNDATION_EXPORT BOOL ICDanceClearSelectionMatchingAsset(NSString *assetID,
    BOOL * _Nullable cleared, NSError * _Nullable * _Nullable error);
/* Best-effort compare-and-restore after another domain vetoes the deletion;
 * restores only if the current dance selection is still empty. */
FOUNDATION_EXPORT BOOL ICDanceRestoreSelectionIfEmpty(NSString *assetID,
    NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
