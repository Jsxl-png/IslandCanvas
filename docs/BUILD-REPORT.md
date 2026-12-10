# IslandCanvas 0.1.0 beta 1 — build evidence

Date: 2026-12-10. **No device installation, injection or runtime validation was performed.**

## Source and CI

- Build source commit: `011d60a757a2` (full SHA can be inspected from the run below).
- Successful build: <https://github.com/Jsxl-png/IslandCanvas/actions/runs/48500469845>
- Successful publication: <https://github.com/Jsxl-png/IslandCanvas/actions/runs/48501256206>
- Public prerelease: <https://github.com/Jsxl-png/IslandCanvas/releases/tag/v0.1.0-beta.1>
- Both `Build rootless package` and `Build roothide package`: install toolchain, compile/link, package, static validation and artifact upload all succeeded.

## Package verification

Both release `.deb` files were downloaded again. File sizes and SHA-256 matched GitHub Release asset metadata. The checked-in `scripts/check-package.py` was also run locally on both downloaded files.

| Package | Bytes | SHA-256 |
|---|---:|---|
| `IslandCanvas-0.1.0-beta.1-rootless.deb` | 118528 | `718e710b7c4574a118806a45735291e70d319aa8bd25695f2bce563a79f90d66` |
| `IslandCanvas-0.1.0-beta.1-roothide.deb` | 118516 | `b6037e887c6398cf4170622b51d9ec33a95cae33e15347d3a25f49c70b8c6090` |

Confirmed:

- Rootless package architecture `iphoneos-arm64`, payload under `/var/jb/Library`.
- RootHide package architecture `iphoneos-arm64e`, payload relative to `Library`.
- Runtime dylib and Preferences executable each contain arm64 and arm64e Mach-O slices.
- Every slice has iOS 15.0 minimum target and a nonempty `LC_CODE_SIGNATURE` data range.
- Runtime injection filter, Settings bundle, root preference specifiers and PreferenceLoader entry are present and nonempty.
- Preferences executable name/principal class and loader bundle name match.
- These are static checks. Signature presence does not certify successful loading by a specific device/bootstrap.

## Source verification

The complete build source is public in the repository and the release tag. A separately generated source ZIP was re-opened and checked against its per-file SHA-256 manifest (25 tracked files).

- Filename: `IslandCanvas-0.1.0-beta.1-source.zip`
- SHA-256: `530b60b3d084a1cb5c36772d2e0970283881c35c291f5be32959de87b03ffd57`
- The ZIP corresponds to the build commit, before this evidence report was added. GitHub's automatically generated Source code archives have different ZIP metadata/hashes.

## Important corrections completed before building

- Completed the previously missing `ICMediaView` implementation and confirmed import/rename/delete and media-view symbols, not merely successful object generation.
- Completed bounded GIF decoding and muted video looping, transactional asset imports and Photos/Files URL lifetime handling.
- Restored native attachments on ambiguity, disable, lock, removal or failed decoding; added original-IMP recursion protection and conservative host discovery.
- Wired the pause-display preference and corrected SpringBoard's nonforeground application state so it does not unconditionally pause system-overlay playback.
- Corrected framework linkage, package-prefix handling, scheme-specific tooling and the GitHub `runner` context scope.

## Remaining acceptance work

All device tests in [DEVICE-TESTS.md](DEVICE-TESTS.md) remain unverified. iOS/iPadOS 15.0–17.0 is a target, not an all-device guarantee. Native music-island attachment recognition may fail closed; automatic mode then uses the custom compatibility display. Hidden temporary asset directories can remain after abrupt process termination; no whole-library disk quota or crash-recovery sweeper is included in beta 1.
