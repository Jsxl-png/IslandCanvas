# NotificationIconFlight 1.6.3 integration notice

Original author/maintainer: **saoqiang**. Supplied by the user as
`NotificationIconFlight-1.6.3-source.zip` on 2026-12-15. The user explicitly
selected the option confirming permission to modify, integrate and
redistribute the author's code and artwork. No public license was included
in the supplied archive. This notice does not independently establish or
expand that permission; third-party files/assets are **not relicensed under
IslandCanvas's MIT license**. Retain original attribution.

Integrated page and animations derive from the supplied Prefs/Native files.
The page and runtime use `com.jsxl.islandcanvas.notificationflight` instead
of the separate package's preferences domain. No third-party DEB binary or
package-manager mirror payload is included. Original control/README metadata
are inconsistent (1.2.2/1.2.5 versus 1.6.3); no binary reproducibility claim
is made. Dynamic Island/source-to-device behavior remains unverified.

The source's `文字弹幕` uses bundled `Danmu.png` rather than reading the
notification title/body. This port preserves that behavior, not an invented
promise of live notification-text scrolling. The icon-flight helper creates
six trajectories; original FlightCount (1–10) governs the separate horizontal
burst. Both feature switches are independently opt-in (default off) here.
