/*
 * MIT License
 * Copyright (c) 2026 IslandCanvas contributors
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#import <UIKit/UIKit.h>
#import "ICOwnCacheBootstrap.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ICSettingsNotification;
FOUNDATION_EXPORT NSString * const ICSettingsPath;

/* MediaRemoteUI only: call on the main queue before ANY shared-store operation.
 * The expanded runtime applies bounded retries of the SAME checks before the
 * first success; this shared API does not schedule or enforce a retry budget.
 * Failure leaves the root unchanged; no caller-supplied path or creation. */
FOUNDATION_EXPORT BOOL ICUseExpandedRemoteStore(void);
/* Last actual initialization attempt only, not a heartbeat or authorization.
 * Closed stage/error/flags, no raw paths, UUIDs or NSError descriptions. */
FOUNDATION_EXPORT ICOwnCacheInitStatus ICExpandedOwnCacheInitializationStatus(void);
/* Own-process capability, initialized ONLY by the gate above. Before success,
 * path is nil and open fails; neither API initializes or accepts a path.
 * The snapshot is readonly/canonical. Open revalidates no-follow fullpath,
 * directory/owner and process-lifetime pinned dev/inode; caller closes its fd.
 * No MCM sidecar is needed for this own capability. Foreign-container bridge
 * discovery/publication must continue to verify its MCM sidecar separately. */
FOUNDATION_EXPORT NSString * _Nullable ICExpandedOwnCachePath(void);
FOUNDATION_EXPORT int ICOpenExpandedOwnCache(void);
/* Pure, immutable path snapshot: never opens, creates or locks the store. */
FOUNDATION_EXPORT NSString *ICRootDirectoryPath(void);
FOUNDATION_EXPORT NSString *ICRootDirectory(void);
FOUNDATION_EXPORT NSDictionary *ICReadSettings(void);
/* Pure, immutable display projection for the current expanded mode. */
FOUNDATION_EXPORT NSDictionary *ICExpandedDisplaySettings(NSDictionary *settings);
/* Dedicated right-waveform profile, independent from the generic expanded
 * material profile. When right is enabled it takes precedence at runtime. */
FOUNDATION_EXPORT NSDictionary *ICExpandedRightDisplaySettings(NSDictionary *settings);
FOUNDATION_EXPORT NSDictionary *ICExpandedEffectiveDisplaySettings(NSDictionary *settings);
/* Partial updates are merged with current settings and normalized. */
FOUNDATION_EXPORT BOOL ICWriteSettings(NSDictionary *settings, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSArray<NSDictionary *> *ICReadLibrary(void);
FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedAsset(void);
/* Separate selections reuse the media store/validation; neither inherits compact. */
FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedExpandedAsset(void);
FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedExpandedRightAsset(void);
/* Only a canonical UUID and the library's own manifest determine these paths. */
FOUNDATION_EXPORT NSString * _Nullable ICAssetPath(NSDictionary *asset);
FOUNDATION_EXPORT UIImage * _Nullable ICAssetThumbnail(NSDictionary *asset);
/* Synchronous: call on a background queue. Only this entry point reads an
 * external file URL; the original URL is never saved. Input must be a regular,
 * non-symlink file, at most 30 MiB (31,457,280 bytes). Only supported static
 * images/GIF are accepted. No library item is overwritten on failure. */
FOUNDATION_EXPORT NSDictionary * _Nullable ICImportAsset(NSURL *fileURL,
    NSString * _Nullable displayName, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL ICRenameAsset(NSString *assetID, NSString *name,
    NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL ICDeleteAsset(NSString *assetID,
    NSError * _Nullable * _Nullable error);

/* Variant for independent selection owners. cleanup runs synchronously under
 * the store lock AFTER the item is hidden and compact/expanded clears saved,
 * but BEFORE logical deletion commits. It must not call any library/store API.
 * Return NO with an error to roll back the item and compact/expanded settings.
 * The caller must persist ONLY references matching assetID, never switches.
 * The legacy entry point above is exactly this operation with no cleanup. */
FOUNDATION_EXPORT BOOL ICDeleteAssetWithCleanup(NSString *assetID,
    BOOL (^ _Nullable cleanup)(NSError * _Nullable * _Nullable error),
    NSError * _Nullable * _Nullable error);

/* Conditional deletion helper implemented by ICDecorations.m under its SAME
 * write mutex as ICWriteDecorations. Compare current recording/album IDs with
 * assetID and clear ONLY matching keys; unrelated selections and all switches
 * survive. On read/sync failure return NO and attempt best-effort restoration.
 * Weak import keeps callers fail-closed if linked without the writer. This is
 * process-local coordination, not a cross-process CFPreferences transaction. */
FOUNDATION_EXPORT BOOL ICClearDecorationSelectionsMatchingAsset(NSString *assetID,
    NSError * _Nullable * _Nullable error) __attribute__((weak_import));

/* UIKit properties are main-thread API. Setters and loadAsset: also marshal
 * calls made off-main to the main queue. Loading/decoding occurs off-main.
 * active defaults to YES; use it when an ancestor hides/obscures this view.
 * Playback also pauses for hidden/detached views and inactive applications. */
@interface ICMediaView : UIView
@property(nonatomic) double speed; /* Clamped to .25 ... 4; default 1. */
@property(nonatomic) BOOL synchronizedPlayback; /* Uses shared monotonic GIF phase when enabled. */
@property(nonatomic) BOOL rotatesImages; /* Ready images/GIFs only; default NO. */
@property(nonatomic) double rotationDuration; /* Seconds/turn at speed 1; clamped 2 ... 30; default 8. */
@property(nonatomic, getter=isActive) BOOL active;
@property(nonatomic) NSInteger fitMode; /* 0 aspectFit, 1 aspectFill. */
/* Native handoff can decode/buffer offscreen without stopping playback.
 * Preview/floating callers keep contentVisible=YES (the default).
 * readyToPresent excludes visibility suppression; callback runs on main. */
@property(nonatomic) BOOL contentVisible;
@property(nonatomic, readonly) BOOL readyToPresent;
@property(nonatomic, copy, nullable) void (^contentReadyChanged)(void);
- (void)loadAsset:(nullable NSDictionary *)asset; /* nil cancels and clears. */
@end

NS_ASSUME_NONNULL_END
