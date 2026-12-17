#!/usr/bin/env python3
"""Static contracts for the source-shaped homepage video module."""
from pathlib import Path
import plistlib
ROOT=Path(__file__).resolve().parents[1]
PREFS=ROOT/'prefs'
VIDEO=(PREFS/'ICVideoBackgroundController.m').read_text()
HOME=(PREFS/'ICVideoBackgroundHomeController.m').read_text()
HEADER=(PREFS/'ICVideoBackgroundController.h').read_text()
ROOT_M=(PREFS/'ICRootListController.m').read_text()
VIDEO_PLIST=plistlib.loads((PREFS/'Resources/VideoBackgroundHome.plist').read_bytes())
ROOT_PLIST=plistlib.loads((PREFS/'Resources/Root.plist').read_bytes())
INFO=plistlib.loads((PREFS/'Resources/Info.plist').read_bytes())

def require(condition,message='video-background source homepage contract failed'):
    if not condition: raise AssertionError(message)
items=VIDEO_PLIST['items']; actions={i.get('action') for i in items if i.get('action')}
require(VIDEO_PLIST['title']=='视频背景')
require(not {i.get('key') for i in items if i.get('key')})
require({'openLibrary','openMainMaterialDirectory','reloadConfiguration'} <= actions)
for token in ('启用灵动岛视频背景','预览','共用背景','展开时的背景','小型灵动岛','使用共用背景','隐藏系统边框','VideoIslandEnabled','VideoIslandHideBlackRim'):
    require(token in HOME,token)
require('ICVideoBackgroundLibraryScopeExpanded' in HOME and 'ICVideoBackgroundLibraryScopeCompact' in HOME)
require('expandedSelectedID' in HOME and 'compactSelectedID' in HOME and 'sourceSelectionKey' in HOME)
require('writeSourcePatch' in HOME and 'ICVideoBackgroundWriteSettings' in HOME)
require('@{key:@""}' in HOME)
for token in ('ICVideoBackgroundImportAuthorizedURL(stableURL,scope','ICVideoBackgroundDeleteMaterial(scope,identifier','ICVideoBackgroundMaterialURL(scope,identifier)','UICollectionViewFlowLayout','PHPickerViewControllerDelegate','UIDocumentPickerViewController','UILongPressGestureRecognizer','minus.circle.fill'):
    require(token in VIDEO,token)
require('ICVideoBackgroundHomeController' in HEADER and 'ICVideoBackgroundListController' not in HEADER)
require('ICVideoBackgroundHomeController.m' in (PREFS/'Makefile').read_text())
links=[i for i in ROOT_PLIST['items'] if i.get('cell')=='PSLinkCell']
require(len(links)==7 and links[5]['detail']=='ICVideoBackgroundHomeController' and links[5]['ICHomeIcon']=='VideoBackgroundHome')
require('VideoBackgroundHome' in ROOT_M and 'VideoBackgroundHome' in ROOT_M)
require('LSApplicationQueriesSchemes' in INFO and 'filza' in INFO['LSApplicationQueriesSchemes'])
require(not (PREFS/'Resources/VideoBackground.plist').exists())
require(not (PREFS/'Resources/ControlCenterVideoBackground.plist').exists())
print('video-background-ui-v2: OK')
