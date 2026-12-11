# IslandCanvas independent album-decoration runtime

`src/ICAlbumDecorations.m` is an isolated MediaRemoteUI presenter. It imports the
pure `ICNormalizeDecorations` schema, shared root capability, media decoder and
independent decoration bridge; it does not call source preference APIs, player
metadata, compact/expanded settings reads, or the existing expanded mirror.

## Authorization and lifecycle

The constructor accepts only iOS 16+ with real and effective UID 501, exact
`com.apple.MediaRemoteUI` bundle, `MediaRemoteUI` process name and an absolute
dyld executable path whose basename is `MediaRemoteUI` (the system framework
location is not hard-coded). It schedules initialization on main. Main first calls the
idempotent `ICUseExpandedRemoteStore`; failure returns without any bridge read,
request or source fallback. After success, every background read is serialized
and begins with `ICDecorationRequest` for the current canonical `NSUUID.UUIDString`, followed
by `ICDecorationReadEnvelope` for that exact UUID. The bridge validates its
fixed own-cache root, file shape, nonce/ack and six-second publication lease.
The runtime independently requires schema 1, exactly five keys, normalized
configuration, bounded data, matching UUID and a fresh wall-clock publication.
A changed independent source-configuration notification revokes presentation
and restores owned changes before incrementing the generation, generating a
new UUID and issuing a fresh read. Bridge-change notifications merely wake a
read: notification delivery alone never authorizes display and does not rotate
the nonce. Main accepts a result only when both its request UUID and generation
still match. Reads run on a private serial background queue. PNG/GIF decoding
runs there only when material bytes change; nil, empty or malformed material
never blanks the system cover. A monotonic main-queue deadline independently
fails closed, bounded by the verified envelope age at read completion. Presentation
revocation clears the adopted configuration/frames and invalidates the timer, but
retains the current request epoch's publication high-water mark, earliest
monotonic deadline and sticky exhausted flag. Rereading the same publication can
only shorten its deadline, never recalculate its budget, including after revoke
and wall-clock rollback; an older publication cannot replace that high-water mark.
Only a strictly newer verified publication can receive a new lease. A newer
publication already exhausted during decode also leaves a tombstone. Freshness
requires an adopted configuration, not merely retained history. A new request
epoch revokes first, increments generation, then clears history and creates its
canonical UUID; stale in-flight results must pass both generation and UUID checks
before touching history or presentation. A two-second timer refreshes the lease,
retries class discovery and reconciles live states.

The bridge protocol validates fixed-root ownership, request acknowledgement,
format and lease. A same-UID process able to rewrite that root is outside what
this file protocol proves: it is not a cryptographic publisher signature. This
runtime does not claim otherwise.

## Hooks, target and tree matching

Only the exact runtime class `MRUActivityArtworkView` may be considered. It must
have a direct `UIView` superview whose runtime class is exactly
`MRUActivityAccessoryView`, belong to a visible `SBUISystemApertureSecureWindow`,
and have exactly one direct `CCUICAPackageView` child. No child-order fallback
is used for multiple matches. Installation checks the Objective-C method return,
argument count, object/self/selector arguments and `setCurrentImage:animated:`
BOOL ABI before changing any implementation. It adds class-local hooks for
`layoutSubviews`, `updatePackageState`, `setCurrentImage:animated:` and
`didMoveToWindow`; hooks run on main, preserve the animated BOOL, restore before
calling the saved implementation, then apply to its new snapshot in `@finally`.
Nested original calls defer presentation until the outer call completes. A
reused, reclassified or unmatched object still restores any state it previously
owned; discovery eligibility is not a precondition for restoration.

Compact scale/offset requires a finite, positive root rectangle at most 50 by
30 points. The unique package center is converted into its window and compared
with the window's own horizontal midpoint; exact midpoint and invalid geometry
fail closed. Side-specific album scale applies on either side; album left offset
applies only to the left. These geometry changes, the rotater circle and album
rotation are gated by both the global `enabled` and `albumEnabled` settings.
Replacement has its own `albumReplacementEnabled` gate under global `enabled`
and intentionally does not depend on `albumEnabled`. A matching square named
`front`/`back` directly under `rotater` gets a half-minimum-dimension circular
mask, if enabled. The square `albumart-front`/`albumart-back` child directly
under its corresponding `front`/`back` layer rotates at `albumSpeed` cycles per
second, with the back face turning the opposite direction. Direction zero or a
rotation switch off disables spin. A still layer is also eligible to rotate
when material is empty or replacement is disabled. Layer discovery is
breadth-first from the package layer, depth 0 through 7, no more than 20 nodes at
each depth and no more than 160 total. Restoration is independent of this scan
limit: weak per-layer ownership and per-view states retain every layer changed.

## Reversibility and animation

Snapshots retain the original values and the exact value written for transform,
corner radius, masks-to-bounds, view clipping and contents. Restore acts only
while the layer remains associated with this runtime's ownership token and the
current property still equals the exact written value; a newer system mutation
is not overwritten. Only the runtime's two namespaced animation keys are
removed, and only if their animation carries the owned per-snapshot token. No
`removeAllAnimations` is used. Weak ownership registries plus `dealloc` cleanup,
pre-original hook restoration, failed-match handling, periodic lifecycle
reconciliation and lease/configuration revocation make restoration independent
of whether the current hierarchy is still square, named or discoverable.

`ICDecorationFrames.keyTimes` contains `N+1` frame boundaries with exact 0 and
1 endpoints. The runtime validates that schema and the decoder's 160-frame
limit, supplies `N` decoded contents values plus the last frame as the terminal
value, and uses the decoder's duration and boundaries for a discrete keyframe
animation. This holds the final GIF frame for its delay. Front/back contents
animations share a verified animation epoch; lease refreshes do not restart
either rotation phase or GIF time base. Empty/decode-failed material leaves
original contents alone while circle, geometry or rotation settings can still
apply independently.

## Local verification

Run from the repository root:

```sh
python3 scripts/test-album-decorations.py
python3 -O scripts/test-album-decorations.py
```

The suite extracts these exact production C helpers from the Objective-C source,
compiles them as shared libraries at both `-O0` and `-O2` with `-Wall -Wextra
-Werror`, and exercises actor identity, finite geometry, window-relative side,
layer roles, traversal budgets, front/back spin, six-second lease bounds and
stale generation/UUID decisions. The production lease/history helpers also run
expiry plus wall-clock rollback, revoke and identical/older rereads, deadline
shortening, older-publication replay against a newer high-water mark, newer
publication renewal, decode-time exhaustion, configuration-free freshness,
epoch reset and stale in-flight ticket regressions at both optimization levels.
Separate source contracts protect bridge ordering, no-fallback boundaries, ABI
and restore ownership. It does not execute
UIKit, validate private classes on a device, or establish behavior in any live
player. There is deliberately no claim of on-device or multi-player testing.

The project Makefile includes this runtime, its independent snapshot bridge,
the isolated configuration schema, and the bounded PNG/GIF media module.
