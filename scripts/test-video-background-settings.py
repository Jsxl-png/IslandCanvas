#!/usr/bin/env python3
"""Source contracts for the source-shaped homepage video module."""
from pathlib import Path
import plistlib

ROOT=Path(__file__).resolve().parents[1]
shared=(ROOT/'Shared/ICVideoBackground.m').read_text()
header=(ROOT/'Shared/ICVideoBackground.h').read_text()
controller=(ROOT/'prefs/ICVideoBackgroundController.m').read_text()
home_controller=(ROOT/'prefs/ICVideoBackgroundHomeController.m').read_text()
prefs_header=(ROOT/'prefs/ICVideoBackgroundController.h').read_text()
makefile=(ROOT/'prefs/Makefile').read_text()
plist=plistlib.loads((ROOT/'prefs/Resources/VideoBackgroundHome.plist').read_bytes())
items=plist['items']
actions={item.get('action') for item in items if item.get('action')}

def require(value,message='video-background homepage source contract failed'):
    if not value: raise AssertionError(message)

# Existing storage remains strict and supports the source's three slots.
for token in ('com.jsxl.islandcanvas.videobackground','ICVideoBackgroundDirectoryPath',
              'Application Support','IslandCanvas/VideoBackground','CFPreferencesCopyMultiple',
              'CFPreferencesSetMultiple','O_NOFOLLOW_ANY','S_ISREG','st_nlink == 1',
              'loadValuesAsynchronouslyForKeys','startAccessingSecurityScopedResource',
              'ICVideoBackgroundWriteSettings','ICVideoBackgroundMaterialURL',
              'ICVideoBackgroundDeleteMaterial','ICVideoBackgroundImportAuthorizedURL'):
    require(token in shared or token in header or token in controller,token)
require('60u * 1024u * 1024u' in shared and 'duration>600' in shared and '8294400' in shared)
require('ICVideoBackgroundSelectedIDForIndependentScope' in controller)
require('player.muted=YES' in controller and 'player.volume=0' in controller)
require('ICVideoBackgroundReadSettingsWithError(&readError)' in controller)
require('self.videoSnapshot=snapshot?:ICVideoBackgroundDefaults()' not in controller)
require('ICVideoBackgroundLibraryController' in prefs_header)
require('ICVideoBackgroundHomeController' in prefs_header)
require('ICVideoBackgroundHomeController.m' in makefile)
require('ICVideoBackgroundController.m' in makefile and '../Shared/ICVideoBackground.m' in makefile)
require('AVFoundation' in makefile and 'AVKit' in makefile)

# The plist is intentionally only the source module's navigation shell; the
# real switch/preview/segmented controls live in the module header.
require(plist['title']=='视频背景')
require(not any(item.get('key') for item in items))
require({'openLibrary','openMainMaterialDirectory','reloadConfiguration'} <= actions)
footer=str(items[0].get('footerText',''))
for phrase in ('共用背景','展开时的背景','小型灵动岛'):
    require(phrase in footer or phrase in str(plist),phrase)

# Source UI labels and three-slot mapping are explicit and reviewable.
for phrase in ('启用灵动岛视频背景','共用背景','展开时的背景','小型灵动岛',
               '使用共用背景','隐藏系统边框','VideoIslandEnabled','VideoIslandHideBlackRim'):
    require(phrase in home_controller,phrase)
require('self.activeSlot==1?ICVideoBackgroundLibraryScopeExpanded' in home_controller)
require('self.activeSlot==2?ICVideoBackgroundLibraryScopeCompact' in home_controller)
require('expandedSelectedID' in home_controller and 'compactSelectedID' in home_controller)
require('sourceSelectionKey' in home_controller and 'writeSourcePatch' in home_controller)
require('@{key:@""}' in home_controller)
require('ICVideoBackgroundHomeController.m' in makefile)
require('ICVideoBackgroundListController' not in prefs_header)
require('ICControlCenterVideoController' not in prefs_header and 'ICControlCenterVideoController' not in makefile)
require('VideoBackground.plist' not in (ROOT/'scripts/check-package.py').read_text())
require('ControlCenterVideoBackground.plist' not in (ROOT/'scripts/check-package.py').read_text())
print('video-background source-shaped homepage contracts passed')
