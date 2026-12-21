// SPDX-License-Identifier: MIT
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Immutable, fully decoded RGBA frames. images has N entries; keyTimes has N+1
// frame boundaries (first 0, last 1). duration includes the LAST frame's delay.
// No filesystem, preferences, timers or lazy decoding are retained by this object.
@interface ICDecorationFrames : NSObject
@property(nonatomic, copy, readonly) NSArray<UIImage *> *images;
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *keyTimes;
@property(nonatomic, readonly) NSTimeInterval duration;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

// Both functions are synchronous BACKGROUND-ONLY APIs; main-thread calls fail
// closed with nil. ReadMaterial accepts only a UUID in the existing SOURCE
// library, never a path or a remote-store ID. Decode inspects bytes with ImageIO,
// not filenames. Only static PNG / GIF, up to 30MB (31457280 bytes).
// Encoded-byte acceptance does NOT guarantee decode: existing frame, dimension,
// cumulative canvas-pixel and RGBA budgets still apply. Animated PNG is rejected.
// Input must not be mutated concurrently with the call.
FOUNDATION_EXPORT NSData * _Nullable ICDecorationReadMaterial(NSString *uuid);
FOUNDATION_EXPORT ICDecorationFrames * _Nullable ICDecorationDecode(NSData *data);

// Immutable asset identity is canonical selection UUID AND exact encoded bytes,
// never filename, mtime or UUID alone. One previous asset bounds each caller's
// decode cache (including failed decodes). Preparation is background-only.
@interface ICDecorationAsset : NSObject
@property(nonatomic, copy, readonly) NSString *identifier;
@property(nonatomic, copy, readonly) NSData *material;
@property(nonatomic, strong, readonly, nullable) ICDecorationFrames *frames;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end
FOUNDATION_EXPORT ICDecorationAsset * _Nullable ICDecorationPrepareAsset(
    NSString *identifier, NSData *material, ICDecorationAsset * _Nullable previous);
// Shared monotonic clock for compact left-album/right-artwork synchronization.
FOUNDATION_EXPORT CFTimeInterval ICDecorationSynchronizedPlaybackEpoch(void);
FOUNDATION_EXPORT double ICDecorationAdvancePhase(double phase, double rate, double elapsed);

// All UIKit access, including ALL setters, MUST be on the main thread. Debug
// builds assert; release builds ignore off-main setter calls. No dispatch_sync.
// Defaults: direction=0, rotationsPerSecond=1, heartbeat=NO,
// heartbeatSpeed=1, playbackSpeed=1, active=YES. Spin and beat: .1 ... 3.
// Pausing/detaching removes ONLY this class's three namespaced animation keys
// and displays the first frame. Reattaching automatically restores animations.
@interface ICDecorationImageView : UIView
@property(nonatomic, strong, nullable) ICDecorationFrames *frames;
@property(nonatomic) NSInteger direction; // -1 / 0 / 1; other values become 0.
@property(nonatomic) double playbackSpeed; // GIF only, 0.25 ... 4; changes preserve phase.
@property(nonatomic) double rotationsPerSecond;
@property(nonatomic) BOOL heartbeat;
@property(nonatomic) double heartbeatSpeed;
/* Recording previews retain a visibility floor; album previews use the
 * configured opacity exactly, including zero, to match album runtime. */
@property(nonatomic) BOOL heartbeatUsesVisibilityFloor;
/* Exact recovered RecordEyeX dual-pulse key times; off for existing modules. */
@property(nonatomic) BOOL heartbeatUsesRecordEyeXTiming;
@property(nonatomic) BOOL active;
@end

NS_ASSUME_NONNULL_END
