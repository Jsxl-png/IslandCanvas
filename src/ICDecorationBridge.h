// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString * const ICDecorationBridgeChangedNotification;
FOUNDATION_EXPORT NSString * const ICDecorationBridgeNeedsRequestNotification;
// Separate fixed cache mirror and request file. Never grants expanded-waveform
// authorization, never reads MRUI's source CFPreferences, and has no bootstrap.
FOUNDATION_EXPORT void ICDecorationBridgeStart(void);
// MRUI background only, after the main-thread own-cache capability gate.
FOUNDATION_EXPORT BOOL ICDecorationRequest(NSString *requestID);
// Atomic bounded envelope: schema 1, canonical requestID, <=6s publishedAt,
// normalized configuration, and two independent PNG/GIF byte fields (`material`,
// `expandedMaterial`): each <=30 MiB, combined <=60 MiB; framing allowance is
// separate and cannot relax either raw-media cap. nil on any owner/mode/pin/
// request/freshness/format failure. No arbitrary path input.
FOUNDATION_EXPORT NSDictionary * _Nullable ICDecorationReadEnvelope(NSString *requestID);
// Same validation, with a narrowly typed pending-ack result. YES only when a
// fully validated fresh envelope acknowledges a DIFFERENT canonical request,
// while the locked own request and reopened root still match requestID. This
// never authorizes new config/bytes or renews a previously installed lease.
FOUNDATION_EXPORT NSDictionary * _Nullable ICDecorationReadEnvelopeStatus(
    NSString *requestID, BOOL * _Nullable awaitingAcknowledgement);
NS_ASSUME_NONNULL_END
