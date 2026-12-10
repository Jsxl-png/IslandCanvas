# IslandCanvas 0.1.0 beta 1 — device test matrix

**No rows below are marked passed on a real device.** Compiler, linker, archive and package checks do not satisfy these tests.

## Environments

| OS / hardware | Preferred mode | Status |
|---|---|---|
| iOS 15.x iPhone (no native island) | Floating compatibility pill | Not device-tested |
| iPadOS 15.x–17.0 | Floating compatibility pill | Not device-tested |
| iOS 16.x–17.0 iPhone without native island | Floating compatibility pill | Not device-tested |
| iOS 16.x native island iPhone | Native attachment, or floating fail-closed fallback | Not device-tested |
| iOS 17.0 native island iPhone | Native attachment, or floating fail-closed fallback | Not device-tested |
| Rootless bootstrap | Install only matching rootless package | Package structure checked by CI |
| RootHide bootstrap | Install only matching roothide package | Package structure checked by CI |

## Start safely

1. Install only the package matching the jailbreak environment. Dependencies: firmware >=15.0, mobilesubstrate-compatible hook provider, PreferenceLoader.
2. Restart SpringBoard through the jailbreak's normal interface. The default master switch is **off**; enabling requires choosing an imported asset.
3. Open Settings → IslandCanvas → material library. Import a small static PNG first; select it, return to the root page and enable.
4. Use automatic mode initially. On hardware without a native island, expect a custom floating display, not a system Dynamic Island.
5. To recover from runtime issues use the jailbreak's safe mode and remove `com.jsxl.islandcanvas`. No install-time script modifies SpringBoard files.

## Functional cases (all require a real device)

- Photos picker: PNG, JPEG, still image with orientation; animated GIF; short MP4/MOV; cancel; unsupported or >100 MiB file. No partial catalog item should remain after failure.
- Files picker: local file, iCloud/security-scoped file, revoked/unavailable URL, GIF with misleading extension. The source file must remain unchanged.
- Library: thumbnail and kind badge, detail preview, select, rename including Unicode, delete selected item with confirmation, rapid import and delete, return from picker after app backgrounding.
- Playback: GIF/frame timing and muted video loop at 0.25×, 1× and 4×; fit/fill; size, offsets and opacity. No audio session activation or music route change.
- Lifecycle: music start/pause/resume/stop; show-when-paused both ways; screen lock/unlock; always-on display; rotation and iPad multitasking; Settings app suspension; memory warning.
- Native match: compact music island only; expanded island, calls, timers, navigation and nonmusic live activities must not have portal content hidden. Disabling, changing mode, removing asset or detaching host must restore every changed original layer property.
- Floating mode: must not become key window, receive touches, cover lock screen or prevent status/system UI interactions.
- Filesystem: settings/assets readable by Settings and SpringBoard; imported media remains in `/var/mobile/Library/IslandCanvas`. Removal of the tweak intentionally preserves user media; delete through library or remove this directory manually if desired.

## Reporting a result

Provide OS build, device family, jailbreak/bootstrap, package scheme, package version, chosen mode, media kind, repeatable steps and crash log if available. Do not report a whole OS family as supported from one successful device run.
