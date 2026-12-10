#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ICExpandedBridgeChangedNotification;

/* SpringBoard only; idempotent, asynchronous. A gated constructor also starts
 * it. The main-run-loop timer merely coalesces background work every 2 s. */
FOUNDATION_EXPORT void ICExpandedBridgeStart(void);

/* MediaRemoteUI background queue only, AFTER ICUseExpandedRemoteStore().
 * requestID must be a canonical UUID. Atomically writes a <= 4 KiB request
 * into this process's validated, fixed Caches mirror under its .lock, then
 * notifies SpringBoard. NO means no usable request was confirmed. Never use
 * a changed notification, revision or lease alone as a settings-event ack. */
FOUNDATION_EXPORT BOOL ICExpandedRequestMirror(NSString *requestID);

/* MediaRemoteUI background queue only, AFTER ICUseExpandedRemoteStore().
 * Fail closed: all out parameters are cleared on failure. Successful settings
 * are Shared-normalized (compact defaults OFF), never a compact fallback.
 * A disabled/unavailable expanded selection legitimately returns a nil asset.
 * Lease: 0 <= wall-clock age <= 6 s. No caller-controlled filesystem paths.
 * acknowledgedRequestID is from the final verified manifest; nil is valid for
 * ordinary startup diagnostics, but cannot release a settings invalidation.
 * The caller must compare it with its current request UUID AND discard reads
 * started before that request/settings generation, even on the same revision. */
FOUNDATION_EXPORT BOOL ICExpandedReadMirror(
    NSDictionary * _Nullable * _Nullable allSettings,
    NSDictionary * _Nullable * _Nullable asset,
    NSString * _Nullable * _Nullable revision,
    NSTimeInterval * _Nullable publishedAt,
    NSString * _Nullable * _Nullable acknowledgedRequestID);

NS_ASSUME_NONNULL_END
