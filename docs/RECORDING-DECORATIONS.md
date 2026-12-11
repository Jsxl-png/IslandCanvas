# IslandCanvas independent recording-indicator decoration

`src/ICRecordingDecorations.m` implements only the two observed SpringBoard
recording attachment paths. The feature is off by default and uses its own
`com.jsxl.islandcanvas.decorations` settings and `recordingSelectedID`; it does
not reuse compact or expanded selection. Media import and ImageIO decoding are
bounded by `Shared/ICDecorationMedia.m` and performed away from the main queue.

## Scope and matching

- Exact SpringBoard bundle/process/absolute executable identity, mobile real and
effective UID, and iOS 16+ are required before installing hooks.
- The status-bar pill `leadingView`/`minimalView` getters are accepted only when
the returned object is an image view and the element identifier contains
`ScreenReplayRecording` case-insensitively.
- The scene-element getters require the exact
`systemApertureElementIdentifierScreenRecording` identifier. Their getter source
marks leading/left and minimal/right; no coordinate guessing is used.
- The fifth hook is only the exact accessory host's `layoutSubviews`, used to
reconcile its one unique, direct, exact-class recording portal child.
- Camera, microphone and every non-recording identifier are out of scope. The
original getters and layout methods remain callable; method encodings are
checked before hooks are installed.

A selected PNG/GIF is rendered in a noninteractive 20-point square scaled from
0.5 to 5, centered in the host. Shortcut and control-center leading offset are
independent; minimal/right has no horizontal offset. Rotation direction is a
single choice and is independent of GIF frame timing. Heartbeat is the source
animation's opacity double pulse, not audio-reactive movement.

## Reversal and reload

Native image, clipping and portal hidden values are tracked independently from
the overlay animation. Setter observation records later system writes. Restore
is compare-and-restore and only relinquishes values the runtime still owns;
resign-active/background, disabled settings, invalid/deleted material, changed
identity, host reuse, ambiguous portal, detachment and observer/view cleanup
remove the overlay and restore owned native changes. The overlay never treats
its own `active = NO` as proof that native state was restored. No global
`UIView` swizzle or broad hierarchy search is used.

Repeated reconciliation excludes the currently-owned transparent placeholder
from native-image sampling; disabling restores the saved native image instead
of an earlier placeholder. A non-recording getter result retires the old host
identity and both getter bindings, not just the overlay. Native suppression is
rechecked after UIKit insertion in case it re-entered a getter and retired or
rebound the host. Restore requests during mutation are retained as a pending
revoke and fulfilled after the final native setter/animation activation, before
returning, so a setter-triggered reuse cannot strand suppressed native content.

Both independent settings and shared-library notifications revoke the snapshot
and increment the decode generation before scheduling I/O. Library events are
material invalidations, not decoration configuration. Becoming active reloads
rather than briefly reusing stale frames. While foreground and holding a valid
snapshot, a non-overlapping two-second background check rereads the bounded
encoded material and compares bytes; unchanged material does not redecode or
restart the animation. A mismatch or missing file revokes and reloads. This is
a bounded best-effort detection fallback, not instantaneous deletion detection
or a fresh per-frame file authorization.

## Verification and limits

```sh
python3 scripts/test-recording-decorations.py
python3 -O scripts/test-recording-decorations.py
```

The portable C helpers compile and execute at `-O0` and `-O2`; eighteen source
contracts check process gating, identifier matching, bounded settings,
reversibility and narrow hooks. The C harness exercises the production capture
and generation predicates in repeat-layout/deletion models; it does not execute
Objective-C host bindings or UIKit lifecycles. No device test has
confirmed the private SpringBoard classes, portal layout, visible rendering or
OS-version compatibility. The feature does not control whether screen
recording starts/stops and does not suppress Apple's other privacy indicators.
