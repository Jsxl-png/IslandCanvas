#!/usr/bin/env python3
"""Source contracts for the independent IslandCanvas video-background module."""

def require(condition, message='video-background source contract failed'):
    if not condition:
        raise AssertionError(message)
from pathlib import Path
import plistlib
import re
ROOT = Path(__file__).resolve().parents[1]
shared = (ROOT / 'Shared/ICVideoBackground.m').read_text()
header = (ROOT / 'Shared/ICVideoBackground.h').read_text()
controller = (ROOT / 'prefs/ICVideoBackgroundController.m').read_text()
prefs_header = (ROOT / 'prefs/ICVideoBackgroundController.h').read_text()
makefile = (ROOT / 'prefs/Makefile').read_text()
plist = plistlib.loads((ROOT / 'prefs/Resources/VideoBackground.plist').read_bytes())
require('com.jsxl.islandcanvas.videobackground' in shared)
for key in ('enabled', 'selectedID', 'opacity', 'speed', 'compactEnabled', 'expandedEnabled', 'fitMode', 'hideWhenLocked'):
    require(f'@"{key}"' in shared, key)
require('@"enabled":@NO' in shared)
require('@"opacity":@1.0' in shared and '@"speed":@1.0' not in shared)
require('@"compactEnabled":@YES' in shared and '@"expandedEnabled":@YES' in shared)
require('@"fitMode":@0' in shared and '@"hideWhenLocked":@YES' in shared)
require('ICDecorationsCanAccessSource()' in shared)
require('CFPreferencesCopyMultiple' in shared and 'CFPreferencesSetMultiple' in shared)
require('ICWriteSettings(' not in shared and 'ICWriteDecorations(' not in shared)
require('ICVideoBackgroundDirectoryPath' in shared)
require('Application Support' in shared and 'IslandCanvas/VideoBackground' in shared)
require('O_NOFOLLOW_ANY' in shared and 'O_NOFOLLOW' in shared)
require('S_ISREG' in shared and 'st_nlink == 1' in shared)
require('60u * 1024u * 1024u' in shared)
require('duration>600' in shared and '8294400' in shared and ('3840' in shared))
require('loadValuesAsynchronouslyForKeys' in shared)
require('CGImageSourceCreateWithURL' in shared and 'CGImageDestinationCreateWithURL' in shared)
require('startAccessingSecurityScopedResource' in shared)
require('linkat(root' in shared and 'renameat(root' not in shared)
require('ICVideoBackgroundWriteSettings' in header)
require('ICVideoBackgroundMaterialURL' in header)
require('NSThread.isMainThread' in shared)
require('ICVideoBackgroundListController' in prefs_header)
require('ICVideoBackgroundLibraryController' in prefs_header)
require('ICVideoBackgroundWriteSettings' in controller)
require('ICVideoBackgroundImportURL' in controller)
require('ICVideoBackgroundDeleteMaterial' in controller)
require('player.muted=YES' in controller and 'player.volume=0' in controller)
require('ICVideoBackgroundDefaults()' in controller)
require('VideoBackgroundController.m' in makefile)
require('../Shared/ICVideoBackground.m' in makefile)
require('AVKit' in makefile)
items = plist['items']
keys = {item.get('key') for item in items if 'key' in item}
require({'enabled', 'compactEnabled', 'expandedEnabled'} <= keys)
require('fitMode' not in keys and 'fitMode' in shared)
require('AVLayerVideoGravityResizeAspectFill' in (ROOT/'src/ICVideoBackgroundRuntime.m').read_text())
require('UIViewContentModeScaleAspectFill' in (ROOT/'src/ICVideoBackgroundRuntime.m').read_text())
require('fitMode' not in (ROOT/'src/ICVideoBackgroundRuntime.m').read_text())
require({'openCompactLibrary','openExpandedLibrary','openSideLibrary'} <= {item.get('action') for item in items})
require(any(i.get('cellClass')=='ICVideoOpacitySliderCell' and i.get('key')=='opacity' for i in items))
require('speed' not in keys and 'editSpeed' not in controller)
require('ICVBUseProxy' in shared and 'AVAssetExportSession' in shared)
require('ICVBOptimizeMovie' in shared and 'ICVBValidateVideo(output' in shared)
require('ICVBListLocked' not in shared.split('static NSURL *ICVBURLForID(',1)[1].split('\n}',1)[0])
for key in ('sideEnabled','sharedBackground','hideBlackPill'):
    expected = key in ('sharedBackground','hideBlackPill')
    require([i.get('default') for i in items if i.get('key') in ({key,'shareBackground'} if key=='sharedBackground' else {key})]==[expected],key)
require('hideNotificationBackground' not in {i.get('key') for i in items})
require('hideNotificationBackground' not in str(items))
require('hideNotificationBackground' in shared and 'hideNotificationBackground' not in shared.split('NSDictionary<NSString *, id> *ICVideoBackgroundDefaults',1)[1].split('\n}',1)[0])
locked = [item for item in items if item.get('key') == 'hideWhenLocked']
require(len(locked) == 1 and locked[0]['default'] is True)
require(locked[0]['defaults'] == 'com.jsxl.islandcanvas.videobackground')
print('video-background settings source contracts passed')
