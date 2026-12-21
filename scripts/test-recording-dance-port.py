#!/usr/bin/env python3
"""Contracts for the clean, isolated recording-dance port.

Static checks only; UIKit, SpringBoard and device rendering are not executed.
"""
from pathlib import Path
import plistlib
import unittest
ROOT=Path(__file__).resolve().parents[1]

def text(path): return (ROOT/path).read_text()
def plist(path): return plistlib.loads((ROOT/path).read_bytes())

class RecordingDancePort(unittest.TestCase):
    def test_home_entry_is_additive_and_old_page_stays(self):
        items=plist('prefs/Resources/Root.plist')['items']
        links=[x for x in items if x.get('cell')=='PSLinkCell']
        mapping={x['label']:(x.get('detail'),x.get('ICHomeIcon')) for x in links}
        self.assertEqual(mapping['录屏样式独立设置'],('ICRecordingStyleListController','RecordingStyle'))
        self.assertEqual(mapping['录屏跳舞独立设置'],('ICRecordingDanceListController','RecordingDance'))
        self.assertEqual(mapping['视频背景独立设置'],('ICVideoBackgroundListController','VideoBackground'))
        icon=text('prefs/ICRootListController.m')
        self.assertIn('if ([name isEqualToString:@"RecordingDance"])',icon)

    def test_reference_page_controls_are_separate_and_ranges_match(self):
        root=plist('prefs/Resources/RecordingDance.plist')['items']
        animation=plist('prefs/Resources/RecordingDanceAnimation.plist')['items']
        position=plist('prefs/Resources/RecordingDancePosition.plist')['items']
        keyed={i['key']:i for page in (root,animation,position) for i in page if 'key' in i}
        self.assertEqual(set(keyed),{
            'recordingDanceEnabled','recordingDanceClockwiseEnabled','recordingDanceCounterclockwiseEnabled',
            'recordingDanceHeartbeatEnabled','recordingDanceHeartbeatSpeed','recordingDanceRotationSpeed',
            'recordingDanceShortcutScale','recordingDanceShortcutOffset','recordingDanceCCLeftScale',
            'recordingDanceCCRightScale','recordingDanceCCOffset'})
        self.assertEqual(keyed['recordingDanceEnabled']['default'],True)
        self.assertEqual(keyed['recordingDanceClockwiseEnabled']['default'],True)
        self.assertEqual(keyed['recordingDanceCounterclockwiseEnabled']['default'],False)
        ranges={'recordingDanceRotationSpeed':(1.0,.25,3.0),'recordingDanceHeartbeatSpeed':(1.0,.1,3.0),
                'recordingDanceShortcutScale':(1.0,.5,5.0),'recordingDanceShortcutOffset':(0.0,-5.0,5.0),
                'recordingDanceCCLeftScale':(1.0,.5,5.0),'recordingDanceCCRightScale':(1.0,.5,5.0),
                'recordingDanceCCOffset':(-1.0,-5.0,5.0)}
        for key,(default,low,high) in ranges.items():
            self.assertEqual((keyed[key]['default'],keyed[key]['min'],keyed[key]['max']),(default,low,high))
            self.assertEqual(keyed[key]['cellClass'],'ICRecordingDanceSliderCell')
        self.assertTrue(all(i.get('defaults')=='com.jsxl.islandcanvas.recordingdance' for i in keyed.values()))
        self.assertNotIn('albumArtwork',str(keyed))

    def test_selection_isolated_and_picker_uses_shared_safe_library(self):
        h=text('Shared/ICDecorations.h'); prefs=text('prefs/ICDecorationsListController.m')
        material=text('prefs/ICDecorationMaterialController.m')
        self.assertIn('#define IC_DANCE_SELECTION_KEY @"recordingDanceSelectedID"',text('Shared/ICRecordingDanceStore.m'))
        self.assertIn('initWithSelectionKey:@"recordingDanceSelectedID"',prefs)
        self.assertIn('BOOL danceKey = [selectionKey isEqualToString:@"recordingDanceSelectedID"]',material)
        self.assertIn('ICDanceWrite(@{key:uuid}, &error)',material)
        self.assertIn('ICDanceClearSelectionMatchingAsset(uuid, &danceCleared, cleanupError)',material)
        self.assertIn('ICDanceRestoreSelectionIfEmpty(uuid, NULL)',material)
        self.assertIn('ICClearDecorationSelectionsMatchingAsset(uuid, cleanupError)',material)
        self.assertIn('if (!legacyCleared && danceCleared)',material)
        self.assertNotIn('recordingDanceSelectedID',text('Shared/ICDecorations.h'))

    def test_single_existing_hook_owner_routes_new_profile(self):
        runtime=text('src/ICRecordingDecorations.m')
        self.assertIn('return [settings[@"recordingDanceEnabled"] boolValue] &&',runtime)
        dance_gate=runtime.split('static BOOL ICRDanceProfileEnabled(',1)[1].split('static NSString *ICRMaterialID(',1)[0]
        self.assertNotIn('settings[@"enabled"]',dance_gate)
        self.assertNotIn('settings[@"recordingEnabled"]',dance_gate)
        direction=runtime.split('static NSInteger ICRDanceDirection(',1)[1].split('static double ICRProfileNumber(',1)[0]
        self.assertIn('return clockwise ? 1 : (counterclockwise ? -1 : 0);',direction)
        for clockwise,counterclockwise,expected in ((True,False,1),(False,True,-1),(False,False,0),(True,True,1)):
            actual=1 if clockwise else (-1 if counterclockwise else 0)
            self.assertEqual(actual,expected)
        self.assertIn('ICRMasterEnabled(settings)',runtime)
        self.assertIn('ICRRecordingProfileEnabled(settings)',runtime)
        self.assertIn('ICRecordingDanceChangedNotification',runtime)
        self.assertIn('ICDanceRead()',runtime)
        self.assertNotIn('recordingDanceSelectedID',text('Shared/ICDecorations.h'))
        self.assertIn('static BOOL ICRRecordingProfileEnabled',runtime)
        self.assertIn('static NSInteger ICRDanceDirection',runtime)
        self.assertIn('ICRProfileNumber(settings, @"recordingDanceShortcutScale", @"shortcutScale")',runtime)
        self.assertIn('ICRProfileNumber(settings, @"recordingDanceCCOffset", @"ccOffset")',runtime)
        self.assertIn('ICRProfileHeartbeat(settings)',runtime)
        self.assertNotIn('RecordEyeXInstallHooks',runtime)
        self.assertEqual(runtime.count('ICRHook(@"SBSystemApertureSceneElement"'),2)
        self.assertIn('ICRHook(@"SBSystemApertureSceneElementAccessoryView"',runtime)
        self.assertIn('ICRShortcutSyncEnabled(settings)',runtime)

    def test_reference_heartbeat_timing_is_opt_in(self):
        media=text('Shared/ICDecorationMedia.m'); header=text('Shared/ICDecorationMedia.h')
        self.assertIn('@property(nonatomic) BOOL heartbeatUsesRecordEyeXTiming;',header)
        self.assertIn('@[@0, @0.181818, @0.363636, @0.68, @1]',media)
        self.assertIn('animation.values = @[@(opacity), @(low), @(opacity), @(lower), @(opacity)]',media)
        self.assertIn('_heartbeatUsesRecordEyeXTiming == value',media)
        self.assertIn('overlay.heartbeatUsesRecordEyeXTiming = danceProfile',text('src/ICRecordingDecorations.m'))
        self.assertIn('self.preview.heartbeatUsesRecordEyeXTiming = dance',text('prefs/ICDecorationMaterialController.m'))

if __name__=='__main__': unittest.main(verbosity=2)
