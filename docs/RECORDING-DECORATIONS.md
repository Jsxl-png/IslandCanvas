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
`systemApertureElementIdentifierScreenRecording` identifier. Normally their
getter source maps leading/left and minimal/right. If both getters return the
same accessory view instance, that host has one binding slot: leading is
preferred; minimal takes ownership only after an explicit nil-leading handoff.
This avoids treating one native view as two simultaneous island roles.
- The fifth hook is only the exact accessory host's `layoutSubviews`, used to
reconcile its one unique, direct, exact-class recording portal child.
- Camera, microphone and every non-recording identifier are out of scope. The
original getters and layout methods remain callable; method encodings are
checked before hooks are installed. The same recorded material snapshot feeds
both accepted scene roles; no per-island material selection is introduced.

A selected PNG/GIF is rendered in a noninteractive 20-point square scaled from
0.5 to 5, centered in the host. Shortcut and control-center leading offset are
independent; minimal/right has no horizontal offset. Rotation direction is a
single choice and is independent of GIF frame timing. Heartbeat is the source
animation's opacity double pulse, not audio-reactive movement.

## Reversal and reload

Native image, clipping and portal hidden values are tracked independently from
the overlay animation. Setter observation records later system writes. Restore
is compare-and-restore and only relinquishes values the runtime still owns.
Actual background entry, disabled or unreadable settings, invalid material,
changed identity, ambiguous portal, detachment and observer cleanup restore
owned changes. Resign-active alone does not stop a still-visible attachment.
The overlay never treats its own `active = NO` as proof of restoration. There
is no global `UIView` swizzle or broad hierarchy search.

Repeated reconciliation excludes our transparent placeholder from native-image
sampling. A non-recording getter result retires the old host identity and both
bindings. Native suppression is checked again after insertion and after the
last setter; reentrant restores are retained through `pendingRestore`.

The same native host reused by a different element first retires its old owner
and clears the old element's slots, before any new binding is installed. Only
the same verified element may retain an already-visible overlay during a role
change. The delayed nil-handoff callback checks the exact binding object before
acting; a newer binding or cleared slot invalidates it.

Independent-settings and shared-library notifications increment the decode
generation and schedule reloads without eagerly clearing the still-authorized
snapshot. A separate serial authorization lane handles stops without waiting
for GIF decoding. The candidate's settings and effective playback speed are
rechecked after preparation; only the accepted generation commits frames to
all registered hosts. Invalid candidates restore native content. The two-second
fallback rechecks current authorization, selection, settings, speed and material
bytes off the main thread. It is best-effort recovery, not instantaneous file
revocation, an atomic cross-process transaction or a fixed completion deadline.

## Candidate shared-host repair

The former scene gate rejected `leading.host == minimal.host` unconditionally,
while getter callbacks could assign both slots and alternate the single host's
role. That source-level reuse case repeatedly restored the native dot. The
candidate uses one authoritative slot instead: leading wins duplicate results;
an explicit nil-leading handoff permits minimal to take over atomically. Both
roles still render the same `recordingSelectedID`/`ICRCurrent.frames` snapshot.

This repairs a provable source path, not a device-confirmed diagnosis of the
2026-12-16 video. That video shows the native red dot in the long left island
while music remains in the small right island, but does not reveal the actual
getter, element identifier, native host class or portal on iOS 16.3. Leading
priority is a binding policy, not evidence of physical position. No speculative
identity, generic descendant renderer or new `trailingView`/`detachedMinimalView`
binding was added; unfinished diagnostic probes were removed.

## Verification and limits

```sh
python3 scripts/test-recording-decorations.py
python3 -O scripts/test-recording-decorations.py
```

The portable production helpers compile and run at `-O0` and `-O2`, including
slot ownership, both getter orders, duplicate minimal returns and nil-leading
handoff. Thirty-nine source contracts and eleven in-memory mutation cases cover
authorization, reload ordering, exact identity, cross-element retirement,
slot clearing, same-owner retention and stale-callback fencing. Python `-O`
does not disable these checks. C assertions remain enabled in both builds.

These are not Objective-C/UIKit executions. In particular, source guards do not
execute native setters, portal leases or the delayed blocks. Independent static
review found no additional mandatory runtime defect in the recorded patch;
that is not hardware acceptance.

Device retest must include: play music, suppress the shortcut-recording activity,
start ordinary system recording, toggle the recording-style setting and change
its selected material; repeat with the recording attachment on either island,
same-host role reuse, new-host replacement and rapid start/stop. Confirm native
restoration on disable, loss of eligibility or missing/ambiguous portal. If the
left dot still remains native, capture the actual bounded getter/host trace
before extending binding coverage. This feature does not control recording
start/stop, the third-party suppression setting, or other privacy indicators.
