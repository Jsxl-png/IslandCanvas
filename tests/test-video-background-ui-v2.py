#!/usr/bin/env python3
"""Static regression contracts for the native video preference UI."""
from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]
PREFS = ROOT / "prefs"
VIDEO = (PREFS / "ICVideoBackgroundController.m").read_text()
HEADER = (PREFS / "ICVideoBackgroundController.h").read_text()
ROOT_M = (PREFS / "ICRootListController.m").read_text()
VIDEO_PLIST = plistlib.loads((PREFS / "Resources/VideoBackground.plist").read_bytes())
ROOT_PLIST = plistlib.loads((PREFS / "Resources/Root.plist").read_bytes())
INFO = plistlib.loads((PREFS / "Resources/Info.plist").read_bytes())
RECORDING = plistlib.loads((PREFS / "Resources/RecordingStyle.plist").read_bytes())

def require(condition, message="video-background UI v2 contract failed"):
    if not condition:
        raise AssertionError(message)

video_items = VIDEO_PLIST["items"]
video_keys = {item.get("key") for item in video_items}
video_actions = {item.get("action") for item in video_items}
root_actions = {item.get("action") for item in ROOT_PLIST["items"]}
recording_items = RECORDING["items"]
recording_switch = next(item for item in recording_items if item.get("key") == "recordingSyncCompactPlayback")

require({"enabled", "mainEnabled", "compactEnabled", "expandedEnabled", "sideEnabled", "hideWhenLocked",
         "notificationEnabled", "lockScreenEnabled", "triggerMode", "opacity", "hideBlackPill",
         "glassEnabled", "loopEnabled", "diagnosticLogging"} <= video_keys)
require("ICVideoBackgroundSelectionKeyForScope" in VIDEO)
require("fitMode" not in video_keys and "speed" not in video_keys and "speed" not in VIDEO and "editSpeed" not in HEADER)
require("fitMode" not in (ROOT / "src/ICVideoBackgroundRuntime.m").read_text())
require("triggerMode" in video_keys and "selectedApps" not in video_keys)
require(next(item for item in video_items if item.get("key") == "triggerMode").get("validValues") == [0, 1, 2])
require({"openMainLibrary", "openSideLibrary", "openLockScreenLibrary", "openAppPicker"} <= video_actions)
require("ICVideoBackgroundIndependentSelectionKeyForScope(scope)" in VIDEO)
require("ICVideoBackgroundSelectedIDForIndependentScope(self.settings,scope)" in VIDEO)
require(not (root_actions - {None}), f"homepage actions should be empty: {root_actions}")
require("openCompactVideoLibrary" not in ROOT_M and "chooseVideoBackgroundDirectory" not in ROOT_M)
require("ICVideoBackgroundLibraryScopeCompact" in VIDEO and "ICVideoBackgroundLibraryScopeExpanded" in VIDEO)
require("ICVideoBackgroundLibraryScopeSide" in VIDEO and "ICVideoBackgroundLibraryScopeShared" in VIDEO)
require("ICVideoBackgroundListMaterials(scope)" in VIDEO)
require("ICVideoBackgroundImportAuthorizedURL(stableURL,scope" in VIDEO)
require("ICVideoBackgroundImportAuthorizedURL(url,scope" in VIDEO)
require("ICVideoBackgroundDeleteMaterial(scope,identifier" in VIDEO)
require("ICVideoBackgroundMaterialURL(scope," in VIDEO)
require("ICVideoBackgroundDirectoryPathForScope(scope)" in VIDEO)
require("UICollectionViewFlowLayout" in VIDEO and "(width-24-10)/2" in VIDEO)
require("NSCache<NSString *,UIImage *>" in VIDEO and "thumbnailQueue" in VIDEO)
require("UILongPressGestureRecognizer" in VIDEO and "minus.circle.fill" in VIDEO)
require("finishEditing" in VIDEO and "confirmDeleteItem" in VIDEO)
require("PHPickerViewControllerDelegate" in VIDEO and "PHPickerFilter.imagesFilter" in VIDEO)
require("PHPickerFilter.videosFilter" in VIDEO and "UIDocumentPickerViewController" in VIDEO)
provider = VIDEO.index("loadFileRepresentationForTypeIdentifier:type completionHandler:")
copy = VIDEO.index("ICVBStablePhotoCopy(temporaryURL,type", provider)
import_call = VIDEO.index("[self importStableURL:stableURL scope:scope]", copy)
require(provider < copy < import_call, "photo provider URL must be copied before deferred import")
require("NSFilePosixPermissions:@0700" in VIDEO)
require("[self writeSelection:self.materials" in VIDEO)
write_selection = VIDEO[VIDEO.index("- (void)writeSelection:"):VIDEO.index("- (void)confirmDeleteItem:")]
require("enabled" not in write_selection, "selecting media must not enable the module")
require("canOpenURL:url" in VIDEO and "openURL:url" in VIDEO)
require("filza://view/" in VIDEO and "stringByAddingPercentEncodingWithAllowedCharacters:unreserved" in VIDEO)
require("复制路径" in VIDEO and "UIPasteboard.generalPasteboard.string=path" in VIDEO)
require("LSApplicationQueriesSchemes" in INFO and "filza" in INFO["LSApplicationQueriesSchemes"])
require("hideNotificationBackground" not in video_keys)
require("hideBlackPill" in video_keys)
require(any(item.get("label") == "隐藏黑色药丸" and item.get("key") == "hideBlackPill" for item in video_items))
require("hideNotificationBackground" not in (ROOT / "src/ICVideoBackgroundRuntime.m").read_text())
require("ICVBInstallBanner" not in (ROOT / "src/ICVideoBackgroundRuntime.m").read_text())
require(recording_switch["default"] is False)
require(recording_switch.get("get") == "readPreferenceValue:")
require(recording_switch.get("set") == "setPreferenceValue:specifier:")
require("录屏点 GIF/动画与缩小态专辑同速" in recording_switch.get("footerText", "") or
        "录屏点 GIF/动画与缩小态专辑同速" in next(item.get("footerText", "") for item in recording_items
           if item.get("label") == "播放速度同步"))
require("此开关不会启用录屏点模块" in next(item.get("footerText", "") for item in recording_items
       if item.get("label") == "播放速度同步"))
require("ICVBInstalledApplications" in VIDEO and "ICVBMethodHasShape" in VIDEO)
require("applicationIdentifier" in VIDEO and "localizedName" in VIDEO)
require("openAppPicker" in HEADER and "最多选择 128 个" in VIDEO)
require("ICVideoBackgroundWriteSettings(@{@\"selectedApps\":selected},&error)" in VIDEO)
require("不会清除已保存的允许列表" in VIDEO)
require("legacyCompatibility" not in VIDEO and "legacyCompatibility" not in str(VIDEO_PLIST))
require("defaults" in VIDEO_PLIST["items"][1])
require(all(item.get("defaults") == "com.jsxl.islandcanvas.videobackground"
            for item in video_items if item.get("key")))
print("video-background-ui-v2: OK")
