#!/usr/bin/env python3
"""Control Center scope is isolated; no unverified runtime attachment."""
from pathlib import Path
import importlib.util
import plistlib
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('package_checker',ROOT/'scripts/check-package.py')
checker=importlib.util.module_from_spec(spec); spec.loader.exec_module(checker)
header=(ROOT/'Shared/ICVideoBackground.h').read_text()
storage=(ROOT/'Shared/ICVideoBackground.m').read_text()
runtime=(ROOT/'src/ICVideoBackgroundRuntime.m').read_text()
controller=(ROOT/'prefs/ICControlCenterVideoController.m').read_text()
make=(ROOT/'prefs/Makefile').read_text()
root=plistlib.loads((ROOT/'prefs/Resources/Root.plist').read_bytes())
video=plistlib.loads((ROOT/'prefs/Resources/VideoBackground.plist').read_bytes())
page=plistlib.loads((ROOT/'prefs/Resources/ControlCenterVideoBackground.plist').read_bytes())
assert 'ICVideoBackgroundLibraryScopeControlCenter = 6' in header
assert 'controlCenterSelectedID' in storage and 'controlCenterEnabled' in storage
assert 'return "ControlCenter"' in storage
assert 'ICVideoBackgroundLibraryScopeControlCenter' in storage
assert 'ICControlCenterVideoController' in make
assert any(item.get('detail')=='ICControlCenterVideoController' for item in video['items'])
items=page['items']
cc_switch=next(item for item in items if item.get('key')=='controlCenterEnabled')
assert cc_switch['default'] is False
assert any(item.get('action')=='openControlCenterLibrary' for item in items)
assert 'initWithScope:ICVideoBackgroundLibraryScopeControlCenter' in controller
assert 'openDirectoryForScope:ICVideoBackgroundLibraryScopeControlCenter' in controller
assert '仅配置' in next(item['label'] for item in video['items'] if item.get('detail')=='ICControlCenterVideoController')
assert '不会挂载背景' in items[0]['footerText']
checker.check_control_center_video_settings(page)
bad=dict(page); bad['items']=[dict(item) for item in items]
next(item for item in bad['items'] if item.get('key')=='controlCenterEnabled')['default']=True
try: checker.check_control_center_video_settings(bad)
except ValueError: pass
else: raise AssertionError('package checker accepted default-on Control Center')
# No CC host discovery/hook is allowed until an exact supported host is proven.
assert 'ControlCenter' not in runtime and 'CCUIOverlayWindow' not in runtime
print('video control-center isolated settings/storage OK; runtime intentionally not attached')
