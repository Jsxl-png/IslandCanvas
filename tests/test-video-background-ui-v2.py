#!/usr/bin/env python3
"""Static regression checks for beta19 video preference UI v2."""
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

video_items = VIDEO_PLIST["items"]
video_keys = {item.get("key") for item in video_items}
video_actions = {item.get("action") for item in video_items}
root_actions = {item.get("action") for item in ROOT_PLIST["items"]}
recording_items = RECORDING["items"]
recording_switch = next(item for item in recording_items if item.get("key") == "recordingSyncCompactPlayback")

required_keys = {
    "enabled", "compactEnabled", "expandedEnabled", "sideEnabled", "hideWhenLocked",
    "sharedBackground", "opacity", "fitMode", "hideBlackPill", "hideNotificationBackground",
}
assert required_keys <= video_keys, f"missing video preference keys: {required_keys - video_keys}"
assert "ICVideoBackgroundSelectionKeyForScope" in VIDEO
assert "speed" not in video_keys and "speed" not in VIDEO and "editSpeed" not in HEADER
assert any(item.get("cellClass") == "ICVideoOpacitySliderCell" and item.get("key") == "opacity"
           and item.get("min") == 0.0 and item.get("max") == 1.0 for item in video_items)
assert {"openCompactLibrary", "openExpandedLibrary", "openSideLibrary"} <= video_actions
assert {"openCompactVideoLibrary", "openExpandedVideoLibrary", "openSideVideoLibrary",
        "chooseVideoBackgroundDirectory"} <= root_actions
assert "ICVideoBackgroundLibraryScopeCompact" in VIDEO and "ICVideoBackgroundLibraryScopeExpanded" in VIDEO
assert "ICVideoBackgroundLibraryScopeSide" in VIDEO and "ICVideoBackgroundLibraryScopeShared" in VIDEO
assert "ICVideoBackgroundListMaterials(scope)" in VIDEO
assert "ICVideoBackgroundImportURL(stableURL,scope" in VIDEO
assert "ICVideoBackgroundImportURL(url,scope" in VIDEO
assert "ICVideoBackgroundDeleteMaterial(scope,identifier" in VIDEO
assert "ICVideoBackgroundMaterialURL(scope," in VIDEO
assert "ICVideoBackgroundDirectoryPathForScope(scope)" in VIDEO
assert "UICollectionViewFlowLayout" in VIDEO and "(width-24-10)/2" in VIDEO
assert "NSCache<NSString *,UIImage *>" in VIDEO and "thumbnailQueue" in VIDEO
assert "UILongPressGestureRecognizer" in VIDEO and "minus.circle.fill" in VIDEO
assert "finishEditing" in VIDEO and "confirmDeleteItem" in VIDEO
assert "PHPickerViewControllerDelegate" in VIDEO and "PHPickerFilter.imagesFilter" in VIDEO
assert "PHPickerFilter.videosFilter" in VIDEO and "UIDocumentPickerViewController" in VIDEO
provider = VIDEO.index("loadFileRepresentationForTypeIdentifier:type completionHandler:")
copy = VIDEO.index("ICVBStablePhotoCopy(temporaryURL,type", provider)
import_call = VIDEO.index("[self importStableURL:stableURL scope:scope]", copy)
assert provider < copy < import_call, "Photo provider URL must be copied before deferred import"
assert "NSFilePosixPermissions:@0700" in VIDEO
assert "[self writeSelection:self.materials" in VIDEO
write_selection = VIDEO[VIDEO.index("- (void)writeSelection:"):VIDEO.index("- (void)confirmDeleteItem:")]
assert "enabled" not in write_selection, "selecting media must not enable the module"
assert "canOpenURL:url" in VIDEO and "openURL:url" in VIDEO
assert "filza://view/" in VIDEO and "stringByAddingPercentEncodingWithAllowedCharacters:unreserved" in VIDEO
assert "复制路径" in VIDEO and "UIPasteboard.generalPasteboard.string=path" in VIDEO
assert "LSApplicationQueriesSchemes" in INFO and "filza" in INFO["LSApplicationQueriesSchemes"]
assert "透明横幅背景" in str(video_items) and "横幅文字和触控操作保留" in str(video_items)
assert "移除黑色胶囊背景" in str(video_items) and "隐私指示器、内容和命中区域都保留" in str(video_items)
assert recording_switch["default"] is False
assert recording_switch.get("get") == "readPreferenceValue:"
assert recording_switch.get("set") == "setPreferenceValue:specifier:"
assert "录屏点 GIF/动画与缩小态专辑同速" in recording_switch.get("footerText", "") or \
       "录屏点 GIF/动画与缩小态专辑同速" in next(item.get("footerText", "") for item in recording_items
           if item.get("label") == "播放速度同步")
assert "此开关不会启用录屏点模块" in next(item.get("footerText", "") for item in recording_items
       if item.get("label") == "播放速度同步")
print("video-background-ui-v2: OK")
