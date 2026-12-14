#!/usr/bin/env python3
"""Static source regression contracts; these are NOT Objective-C/device tests."""
import pathlib
import plistlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
PREFS = (ROOT / 'prefs/ICRootListController.m').read_text()
TWEAK = (ROOT / 'src/Tweak.m').read_text()
PLIST = plistlib.loads((ROOT / 'prefs/Resources/Compact.plist').read_bytes())
HOME = plistlib.loads((ROOT / 'prefs/Resources/Root.plist').read_bytes())


class SourceContracts(unittest.TestCase):
    def test_pslistcontroller_does_not_use_tableview_selector(self):
        # PSListController lacks this getter on the reported iOS 16.3 device.
        self.assertNotRegex(PREFS, r'self\s*\.\s*tableView\b|\[\s*self\s+tableView\s*\]')

    def test_slider_refresh_uses_public_view_hierarchy(self):
        method = PREFS.split('- (void)refreshPreferences {', 1)[1].split('- (id)readPreferenceValue:', 1)[0]
        self.assertIn('arrayWithObject:self.view', method)
        self.assertIn('((UISlider *)view).tracking', method)
        self.assertIn('if (pending.count) return;', method)

    def test_resolved_cellclass_is_not_treated_as_string(self):
        self.assertIn('object_isClass(cellClass)', PREFS)
        self.assertIn('isKindOfClass:NSString.class', PREFS)

    def test_button_actions_have_implementations(self):
        actions = [x['action'] for x in PLIST['items'] if 'action' in x]
        self.assertIn('showRuntimeStatus', actions)
        self.assertIn('openLibrary', actions)
        for action in actions:
            self.assertRegex(PREFS, r'-\s*\(void\)' + re.escape(action) + r'\s*\{')

    def test_slider_bounds(self):
        sliders = [x for x in PLIST['items'] if x.get('cellClass') == 'ICSliderCell']
        self.assertEqual({x['key'] for x in sliders},
                         {'speed', 'size', 'opacity', 'offsetX', 'offsetY', 'rotationDuration',
                          'albumHeartbeatSpeed'})
        for item in sliders:
            self.assertLessEqual(item['min'], item['default'])
            self.assertLessEqual(item['default'], item['max'])
            self.assertEqual(item['set'], 'setPreferenceValue:specifier:')

    def test_runtime_status_reasons_have_labels(self):
        reasons = set(re.findall(r'reason\s*=\s*@"([a-z-]+)"', TWEAK))
        reasons.add('exception')
        for reason in reasons:
            self.assertIn('@"' + reason + '":@"', PREFS)
        self.assertIn('runtime-status.plist', PREFS)
        self.assertIn('runtime-status.plist', TWEAK)

    def test_structural_match_remains_audio_gated(self):
        self.assertIn('positive || (ICPlaybackAllowed() && ICHostHasLargeRemoteAudioLayer(state, attachments))', TWEAK)
        self.assertIn('if (!attachments.count || !ICHostSaysMusic(state, attachments)) continue;', TWEAK)
        self.assertRegex(TWEAK, r'if \(stack\.count\) \{ ICNote\(state, @"identity", @"budget-limit"\); return NO; \}')
        self.assertRegex(TWEAK, r'if \(result\.count > 1\) \{ ICNote\(state, @"attachment", @"multiple-candidates"\); return @\[\]; \}')
        self.assertIn('bounds.size.width > 64', TWEAK)
        self.assertIn('CGRectGetMinX(r) < CGRectGetMidX(host.bounds)', TWEAK)

    def test_diagnostics_are_bounded_and_attachment_gates_remain_strict(self):
        for token in ('raw-size', 'converted-size', 'not-right', 'outside-container',
                      'depth-limit', 'budget-limit', 'multiple-candidates',
                      'no-typed-layer', 'source-unavailable', 'explicit-deny'):
            self.assertIn('@"' + token + '"', TWEAK)
        self.assertIn('data.length <= 16384', TWEAK)
        self.assertIn('samples.count >= 6', TWEAK)
        self.assertIn('notes.count < 16 || notes[code]', TWEAK)
        self.assertIn('return (stack.count || incomplete) ? @[] : result;', TWEAK)
        apply = TWEAK.split('static void ICApplyNative(', 1)[1].split('#pragma mark', 1)[0]
        self.assertLess(apply.index('if (!ICPresentationReady(state))'), apply.index('a.layer.hidden = YES'))


if __name__ == '__main__':
    unittest.main(verbosity=2)
