#!/usr/bin/env python3
"""Explicit, optimization-safe contracts for independent video preferences."""
from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]
PREFS = ROOT / "prefs"
VIDEO_PATH = PREFS / "Resources/VideoBackground.plist"
ROOT_PATH = PREFS / "Resources/Root.plist"
PLIST = plistlib.loads(VIDEO_PATH.read_bytes())
ROOT_PLIST = plistlib.loads(ROOT_PATH.read_bytes())
SOURCE = (PREFS / "ICVideoBackgroundController.m").read_text()
HEADER = (PREFS / "ICVideoBackgroundController.h").read_text()
items = PLIST["items"]
keys = {item.get("key") for item in items if item.get("key")}
actions = {item.get("action") for item in items if item.get("action")}

def require(condition, message="independent video UI contract failed"):
    if not condition:
        raise AssertionError(message)

def keyed(key):
    matches = [item for item in items if item.get("key") == key]
    require(len(matches) == 1, f"expected one preference: {key}")
    return matches[0]

expected = {"enabled", "mainEnabled", "compactEnabled", "expandedEnabled", "sideEnabled",
    "notificationEnabled", "lockScreenEnabled", "hideWhenLocked", "hideBlackPill",
    "glassEnabled", "loopEnabled", "opacity", "diagnosticLogging", "triggerMode"}
require(keys == expected, f"unexpected/missing interactive settings: {keys ^ expected}")
require(not any("legacyCompatibility" in item for item in items), "no hidden legacy UI switch")
require("legacyCompatibility" not in SOURCE, "legacy settings are not hidden via a plist filter")
require("sharedBackground" not in keys, "legacy routing must not be a live video UI switch")
require("sharedBackground" not in SOURCE.split("@implementation ICVideoBackgroundController", 1)[1].split("@end", 1)[0],
        "settings page does not map Main through legacy sharing")

for key in sorted(expected):
    item = keyed(key)
    require(item.get("defaults") == "com.jsxl.islandcanvas.videobackground", f"{key}: explicit settings domain")
    require(item.get("get") == "readPreferenceValue:" and item.get("set") == "setPreferenceValue:specifier:",
            f"{key}: explicit preference accessors")
    require(item.get("default") is not None, f"{key}: explicit default")

for key, value in {"enabled": False, "mainEnabled": True, "compactEnabled": True,
                   "expandedEnabled": True, "sideEnabled": False, "notificationEnabled": False,
                   "lockScreenEnabled": False, "hideWhenLocked": True, "hideBlackPill": True,
                   "glassEnabled": False, "loopEnabled": True, "diagnosticLogging": False}.items():
    require(keyed(key)["default"] is value, f"incorrect default for {key}")
require(keyed("opacity")["default"] == 1.0 and keyed("opacity").get("min") == 0.0 and
        keyed("opacity").get("max") == 1.0 and keyed("opacity").get("cellClass") == "ICVideoOpacitySliderCell",
        "opacity slider contract")
trigger = keyed("triggerMode")
require(trigger.get("cell") == "PSLinkListCell" and trigger.get("default") == 0 and
        trigger.get("validValues") == [0, 1, 2] and
        trigger.get("validTitles") == ["原生可见", "仅媒体播放中", "指定来源 App"],
        "three native trigger modes are selectable")
require(trigger.get("defaults") == "com.jsxl.islandcanvas.videobackground")
require("selectedApps" not in keys, "allow-list is edited only in the verified app picker")
require('if([key isEqualToString:@"selectedApps"]){ICVBPresentError' in SOURCE,
        "generic plist setter rejects source allow-list writes")
require("openAppPicker" in actions and re.search(r"-\s*\(void\)openAppPicker\b", SOURCE),
        "selector has a live controller route")
require("openAppPicker" in HEADER)
for method in ("defaultWorkspace", "allApplications", "applicationIdentifier", "localizedName"):
    require(f'@"{method}"' in SOURCE, f"runtime-verified LaunchServices selector {method}")
for token in ("objc_getClass", "class_getClassMethod", "class_getInstanceMethod", "method_getTypeEncoding",
              "numberOfArguments", "@catch", "isKindOfClass:proxyClass", "ICVBBundleIdentifierIsValid",
              "inspected++>=2048", "ICVBPreferencesQueue", "maximum 128"):
    require(token in SOURCE or token == "maximum 128" and "最多选择 128 个" in SOURCE,
            f"safe app-list/picker behavior: {token}")
require("UIApplication sharedApplication" not in SOURCE and "foregroundApplication" not in SOURCE,
        "source identity must not be inferred from frontmost app")
require("不会清除已保存的允许列表" in SOURCE and "手动添加" in SOURCE,
        "unavailable LaunchServices list preserves allowlist and exposes manual fallback")
require("ICVideoBackgroundWriteSettings(@{@\"selectedApps\":selected},&error)" in SOURCE,
        "allow-list persisted only through validated independent settings writer")
require("selectedApps" in SOURCE and "ICVideoBackgroundWriteSettings" in SOURCE)
require("NSUInteger generation=++self.loadGeneration" in SOURCE and "generation!=self.loadGeneration" in SOURCE,
        "async app enumeration/save callbacks reject stale view generations")

expected_routes = {"openMainLibrary": "ICVideoBackgroundLibraryScopeMain",
                   "openSideLibrary": "ICVideoBackgroundLibraryScopeSide",
                   "openLockScreenLibrary": "ICVideoBackgroundLibraryScopeLockScreen"}
require(set(expected_routes) <= actions)
for selector, scope in expected_routes.items():
    require(re.search(rf"-\s*\(void\){selector}\b", SOURCE), selector)
    require(scope in SOURCE, scope)
require("ICVideoBackgroundIndependentSelectionKeyForScope(scope)" in SOURCE)
require("ICVideoBackgroundSelectedIDForIndependentScope(self.settings,scope)" in SOURCE)
require("ICVBSharedBackground(settings)" in SOURCE, "legacy compact/expanded mapping remains scoped to old route")
for scope in ("Main", "Side", "LockScreen"):
    require(f"ICVideoBackgroundLibraryScope{scope}" in SOURCE)
require("requestedScope!=ICVideoBackgroundLibraryScopeMain" in SOURCE and
        "requestedScope!=ICVideoBackgroundLibraryScopeSide" in SOURCE and
        "requestedScope!=ICVideoBackgroundLibraryScopeLockScreen" in SOURCE,
        "new Main/Side/LockScreen libraries bypass legacy sharing")
for action in actions:
    require(re.search(rf"-\s*\(void\){re.escape(action)}\b", SOURCE), f"unhandled plist action {action}")
require("legacyCompatibility" not in str(PLIST))

root_items = ROOT_PLIST["items"]
links = [item for item in root_items if item.get("cell") == "PSLinkCell"]
require(len(links) == 7, "preserve existing seven homepage routes")
require([item.get("detail") for item in links] == [
    "ICCompactListController", "ICExpandedListController", "ICExpandedAlbumStyleListController",
    "ICAlbumStyleListController", "ICRecordingStyleListController", "ICVideoBackgroundListController",
    "ICNotificationFlightListController"])
require([item.get("label") for item in links] == [
    "右侧波形独立设置", "展开波形独立设置", "展开专辑独立设置", "专辑样式独立设置",
    "录屏样式独立设置", "视频背景独立设置", "通知弹幕独立设置"], "reviewed homepage labels and album/recording order")
require(ROOT_PLIST["title"] == "鹏的灵动岛跳舞" and PLIST["title"] == "视频背景独立设置")
require(not any(word in str(PLIST) for word in ("DynamicFX", "作者", "授权码", "激活")))
print("video-background-independent-ui: OK")
