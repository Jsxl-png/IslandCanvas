#!/usr/bin/env python3
"""Contracts for the replacement source-shaped homepage video module."""
from pathlib import Path
import plistlib
import re

ROOT=Path(__file__).resolve().parents[1]
PREFS=ROOT/'prefs'
HOME_PATH=PREFS/'Resources/VideoBackgroundHome.plist'
ROOT_PATH=PREFS/'Resources/Root.plist'
PLIST=plistlib.loads(HOME_PATH.read_bytes())
ROOT_PLIST=plistlib.loads(ROOT_PATH.read_bytes())
SOURCE=(PREFS/'ICVideoBackgroundHomeController.m').read_text()
BASE=(PREFS/'ICVideoBackgroundController.m').read_text()
HEADER=(PREFS/'ICVideoBackgroundController.h').read_text()

def require(condition,message='source-shaped homepage video UI contract failed'):
    if not condition: raise AssertionError(message)

require(PLIST['title']=='视频背景')
items=PLIST['items']; keys={i.get('key') for i in items if i.get('key')}; actions={i.get('action') for i in items if i.get('action')}
require(not keys,'the source page uses its inline header, not copied static switches')
require({'openLibrary','openMainMaterialDirectory','reloadConfiguration'} <= actions)
for phrase in ('共用背景','展开时的背景','小型灵动岛'):
    require(phrase in str(PLIST),phrase)
for token in ('启用灵动岛视频背景','预览','共用背景','展开时的背景','小型灵动岛',
              '使用共用背景','隐藏系统边框','VideoIslandEnabled','VideoIslandHideBlackRim'):
    require(token in SOURCE,token)
require('ICVideoBackgroundLibraryScopeExpanded' in SOURCE)
require('ICVideoBackgroundLibraryScopeCompact' in SOURCE)
require('expandedSelectedID' in SOURCE and 'compactSelectedID' in SOURCE)
require('writeSourcePatch' in SOURCE and 'ICVideoBackgroundWriteSettings' in SOURCE)
require('@{key:@""}' in SOURCE,'use shared must clear safe override to Main')
require('ICVideoBackgroundHomeController' in HEADER)
require('ICVideoBackgroundListController' not in HEADER)
require('ICControlCenterVideoController' not in HEADER)
require('ICVideoBackgroundHomeController.m' in (PREFS/'Makefile').read_text())
require('ICControlCenterVideoController' not in (PREFS/'Makefile').read_text())
require('ICVideoBackgroundHomeController' in ROOT_PLIST['items'][8].get('detail',''))
links=[i for i in ROOT_PLIST['items'] if i.get('cell')=='PSLinkCell']
require(len(links)==7)
require(links[5]['label']=='视频背景独立设置' and links[5]['detail']=='ICVideoBackgroundHomeController' and links[5]['ICHomeIcon']=='VideoBackgroundHome')
require(not (PREFS/'Resources/VideoBackground.plist').exists())
require(not (PREFS/'Resources/ControlCenterVideoBackground.plist').exists())
require(not any('ICControlCenterVideoController' in p.read_text(errors='ignore') for p in [PREFS/'Makefile',PREFS/'ICVideoBackgroundController.h']))
require('videoSettingsResourceName' in BASE)
print('video-background source-shaped homepage UI: OK')
