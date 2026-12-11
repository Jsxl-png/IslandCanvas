#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ICExpandedBridgeChangedNotification;

/* SpringBoard only; idempotent, asynchronous. A gated constructor also starts
 * it. The main-run-loop timer merely coalesces background work every 2 s. */
FOUNDATION_EXPORT void ICExpandedBridgeStart(void);

/* MediaRemoteUI background queue only, AFTER ICUseExpandedRemoteStore().
 * requestID must be a canonical UUID. Atomically writes a <= 4 KiB request
 * into this process's validated, fixed Caches mirror under its .lock, then
 * notifies SpringBoard. Returns YES only when BOTH persistence and notification
 * succeed; NO can still mean the request was persisted (notification failed).
 * Never use a changed notification, revision or lease alone as a settings ack.
 * Compatibility wrapper for ICExpandedRequestMirrorWithStatus(requestID, NULL). */
FOUNDATION_EXPORT BOOL ICExpandedRequestMirror(NSString *requestID);

/* Same preconditions and BOOL semantics as ICExpandedRequestMirror. If status
 * is non-NULL, EVERY return replaces it with exactly five sanitized keys:
 *   requestStage: one of gate, thread, process, invalid-id, open-root, lock,
 *                 clock, write, notify, success (fixed strings, <= 10 chars);
 *   requestRootStage: fixed root substage, or not-attempted/ready;
 *   requestRootError: none/denied/missing/symlink/not-directory/invalid/changed/
 *                    io/resource/unsupported/other (never raw errno);
 *   requestPersisted: NSNumber BOOL, atomic request write succeeded;
 *   requestNotified: NSNumber BOOL, persisted AND notify_post succeeded.
 * gate means Shared has not initialized its own-cache capability, or the fixed
 * mirror path does not match that capability. open-root includes subsequent
 * no-follow/cache-pin/root validation failures; own access does not read MCM
 * metadata. SpringBoard foreign publication still requires its MCM sidecar.
 * thread/process are rejected before gate; no I/O occurs until all guards pass.
 * No path, request UUID, errno, error text or other caller data is returned.
 * Status is per-call diagnostics, never proof of a publisher acknowledgment. */
FOUNDATION_EXPORT BOOL ICExpandedRequestMirrorWithStatus(NSString *requestID,
    NSDictionary * _Nullable * _Nullable status);

/* Explicit diagnostic WRITE, MRUI background queue only. Bounded plist, fixed
 * filename, same verified own root and bridge lock as requests. May create only
 * the fixed mirror/lock; validation failure never falls back to a raw path. */
FOUNDATION_EXPORT BOOL ICExpandedWriteRuntimeStatus(NSDictionary *status);

/* MediaRemoteUI background queue only, AFTER ICUseExpandedRemoteStore().
 * Fail closed: all out parameters are cleared on failure. Successful settings
 * are Shared-normalized (compact defaults OFF), never a compact fallback.
 * A disabled/unavailable expanded selection legitimately returns a nil asset.
 * Lease: 0 <= wall-clock age <= 6 s. No caller-controlled filesystem paths.
 * acknowledgedRequestID is from the final verified manifest. A malformed
 * present requestID rejects the entire read; it is never converted to missing.
 * A caller may accept nil ONLY during startup bootstrap, before ANY settings event; it must
 * latch ack-required before requesting a settings refresh and NEVER clear that
 * latch in this process. A present ack must always match its current request
 * UUID, including at startup. Discard reads started before the current request/
 * settings generation, even on the same revision. All reader validation and
 * the lease remain mandatory for bootstrap as well as acknowledged snapshots. */
FOUNDATION_EXPORT BOOL ICExpandedReadMirror(
    NSDictionary * _Nullable * _Nullable allSettings,
    NSDictionary * _Nullable * _Nullable asset,
    NSString * _Nullable * _Nullable revision,
    NSTimeInterval * _Nullable publishedAt,
    NSString * _Nullable * _Nullable acknowledgedRequestID);

/* Identical read semantics; every return replaces status with exactly three
 * sanitized fields: readStage, readRootStage and readRootError. Stages and
 * errors are fixed categories; no paths, UUIDs, errno numbers or text escape.
 * A successful read does not imply current ack, host matching or visibility. */
FOUNDATION_EXPORT BOOL ICExpandedReadMirrorWithStatus(
    NSDictionary * _Nullable * _Nullable allSettings,
    NSDictionary * _Nullable * _Nullable asset,
    NSString * _Nullable * _Nullable revision,
    NSTimeInterval * _Nullable publishedAt,
    NSString * _Nullable * _Nullable acknowledgedRequestID,
    NSDictionary * _Nullable * _Nullable status);

NS_ASSUME_NONNULL_END
