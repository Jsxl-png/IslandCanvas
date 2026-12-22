#!/usr/bin/env python3
"""Contracts for the compact recording-right settings port.

Static source/resource checks only; UIKit and SpringBoard are not executed.
"""
from pathlib import Path
import plistlib
import unittest
ROOT=Path(__file__).resolve().parents[1]
def text(path): return (ROOT/path).read_text()
def plist(path): return plistlib.loads((ROOT/path).read_bytes())

class RecordingRightPort(unittest.TestCase):
    def test_home_entry_and_existing_recording_entry(self):
        links=[x for x in plist('prefs/Resources/Root.plist')['items'] if x.get('cell')=='PSLinkCell']
        mapping={x['label']:(x.get('detail'),x.get('ICHomeIcon')) for x in links}
        self.assertEqual(mapping['录屏样式独立设置'],('ICRecordingStyleListController','RecordingStyle'))
        self.assertEqual(mapping['录屏右侧独立设置'],('ICRecordingRightListController','RecordingRight'))
        self.assertIn('if ([name isEqualToString:@"RecordingRight"])',text('prefs/ICRootListController.m'))

    def test_page_only_exposes_right_recording_controls(self):
        pages=[plist('prefs/Resources/'+n+'.plist')['items'] for n in
               ('RecordingRight','RecordingRightAnimation','RecordingRightPosition')]
        items=[i for page in pages for i in page]
        keyed={i['key']:i for i in items if 'key' in i}
        self.assertEqual(set(keyed),{'recordingRightEnabled','recordingRightClockwiseEnabled',
            'recordingRightCounterclockwiseEnabled','recordingRightHeartbeatEnabled',
            'recordingRightHeartbeatSpeed','recordingRightRotationSpeed','recordingRightPlaybackSpeed',
            'recordingRightOpacity','recordingRightScale','recordingRightOffset'})
        self.assertTrue(all(i['defaults']=='com.jsxl.islandcanvas.recordingright' for i in keyed.values()))
        self.assertTrue(all('recordingRightShortcut' not in i['key'] and 'recordingRightCC' not in i['key'] for i in keyed.values()))
        self.assertIn('只替换灵动岛缩小录屏时右侧',str(items))

    def test_separate_selection_store_and_shared_library(self):
        store=text('Shared/ICRecordingRightStore.m'); prefs=text('prefs/ICDecorationsListController.m')
        material=text('prefs/ICDecorationMaterialController.m'); runtime=text('src/ICRecordingDecorations.m')
        self.assertIn('#define IC_RIGHT_SELECTION_KEY @"recordingRightSelectedID"',store)
        self.assertIn('initWithSelectionKey:@"recordingRightSelectedID"',prefs)
        self.assertIn('ICRightWrite(@{key:uuid}, &error)',material)
        self.assertIn('ICRightClearSelectionMatchingAsset(uuid, &rightCleared, cleanupError)',material)
        self.assertIn('ICRightRestoreSelectionIfEmpty(uuid, NULL)',material)
        self.assertIn('ICRecordingRightChangedNotification',runtime)
        self.assertNotIn('recordingRightSelectedID',text('Shared/ICDecorations.h'))

    def test_only_distinct_compact_minimal_slot_is_new_route(self):
        runtime=text('src/ICRecordingDecorations.m')
        self.assertIn('ICRRightCompactBinding',runtime)
        self.assertIn('ICRCompactRightSlot(host != nil, leading.host == host)',runtime)
        self.assertIn('ICRRightRefreshElement(self);',runtime.split('static id ICRPillMinimal',1)[1].split('\n}',1)[0])
        self.assertNotIn('ICRRightRefreshElement(self);',runtime.split('static id ICRSceneMinimal',1)[1].split('\n}',1)[0])
        self.assertFalse((ROOT/'Shared/ICRecordingDanceStore.m').exists())
        self.assertFalse((ROOT/'prefs/Resources/RecordingDance.plist').exists())

if __name__=='__main__': unittest.main(verbosity=2)
