# Notification flight runtime integration status

## Integrated target

The already-prepared IslandCanvas notification-flight runtime is included in the root `IslandCanvas` tweak target (not the preferences subproject). The five native translation units are listed in the root `Makefile` before `tweak.mk`; `CoreFoundation` is added to the framework list and the project's existing `substrate` linkage and ARC flags are retained.

`Danmu.png` is staged beside `IslandCanvas.dylib` at:

`layout/Library/MobileSubstrate/DynamicLibraries/IslandCanvasNotificationFlight.bundle/Danmu.png`

Both supported package schemes use the repository's normal Theos `layout/` staging convention. The runtime resolves its bundle relative to the containing dylib with `dladdr`, and does not hard-code `/var/jb` or a roothide prefix.

The universal `src/ICNIFHost.S` is generated from the checked-in DSL and minimal generator inputs under `tools/notification-flight-runtime/`. Reproduce it with:

```sh
python3 tools/notification-flight-runtime/Tools/native_build.py --emit-universal src/ICNIFHost.S
```

## Isolation and source review

The runtime retains the exact mobile UID/effective-UID, SpringBoard bundle, process and executable checks, rejects MediaRemoteUI, and calls the repository's supported device/OS policy. Both `Enabled` (bundled Danmu image) and `IslandEnabled` are independent opt-ins in `com.jsxl.islandcanvas.notificationflight`; failed preference synchronization clears enable state. Notification interception invokes the original implementation before dispatching visual work to the main queue. The bridge validates the one-request method signature and materializes inherited implementations only on the selected class before calling `MSHookMessageEx`; it does not mutate a superclass implementation.

The fixed bundled `Danmu.png` behavior is preserved; notification title/body text is not used as the banner. The flight helper creates six island trajectories; `FlightCount` controls the separate horizontal burst. The port also retains its bounded notification deduplication/age filtering and captured-batch cleanup.

No author name is displayed in the settings UI. The pre-existing beta20 notification preference controller contains provenance only in a source comment; OCR of its NotificationFlight image resources detected no text. The upstream `ThirdParty/NotificationIconFlight/NOTICE.md` is unchanged (SHA-256 `63c7dc5434574031c0251e013959263f8ce119385689bc8eaa4f97ffc1fa30e2`); third-party material is not relicensed as MIT.

## Verification and limits

Run the notification-runtime-specific check:

```sh
python3 scripts/test-notification-flight-runtime.py --clang clang-16 --sdk /tmp/pw-sdk-syntax/iPhoneOS16.5.sdk
```

It checks root target inclusion/linkage, dylib-adjacent resource staging and asset identity, NOTICE identity, generator-to-checked-in-source byte equivalence, source safety contracts, Python generator syntax, and Objective-C plus generated-assembly syntax for arm64 and arm64e.

This is source/assembler validation only. No dylib link, Theos package build, codesigning, package/install, or device/SpringBoard execution was performed. Private notification selectors, fallback selector behavior, arm64e PAC/Substrate chaining, overlay visibility/scene teardown, lock/rotation behavior, and notification-storm performance remain device-validation items. In particular, the source's unknown-screen-state branch intentionally fails open for visuals and is not a proven device behavior.
