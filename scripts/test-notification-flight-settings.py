#!/usr/bin/env python3
"""Static UI/build contracts for NotificationFlight settings; not UIKit execution."""
from pathlib import Path
import importlib.util
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('package_checker', ROOT / 'scripts/check-package.py')
CHECKER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECKER)
CONTROLLER = (ROOT / 'prefs/ICNotificationFlightListController.m').read_text()
RUNTIME_ASM = (ROOT / 'tools/notification-flight-runtime/Native/Host.S').read_text()
RUNTIME_ANIMATION = (ROOT / 'src/ICNIFIslandAnimation.m').read_text()


class NotificationFlightSettingsContracts(unittest.TestCase):
    def test_home_direct_route_and_dynamic_controller_build_membership(self):
        root = plistlib.loads((ROOT / 'prefs/Resources/Root.plist').read_bytes())
        routes = [(x.get('detail'), x.get('label'), x.get('ICHomeIcon'))
                  for x in root['items'] if x.get('cell') == 'PSLinkCell']
        self.assertEqual(routes[-1], ('ICNotificationFlightListController', '通知弹幕独立设置', 'NotificationFlight'))
        makefile = (ROOT / 'prefs/Makefile').read_text()
        self.assertIn('BUNDLE_NAME = IslandCanvasPrefs', makefile)
        self.assertIn('IslandCanvasPrefs_RESOURCE_DIRS = Resources', makefile)
        self.assertIn('ICNotificationFlightListController.m', makefile)
        self.assertFalse((ROOT / 'prefs/Resources/NotificationFlight.plist').exists())

    def test_runtime_domain_keys_and_changed_notification_match(self):
        domain = 'com.jsxl.islandcanvas.notificationflight'
        self.assertIn(domain, CONTROLLER)
        self.assertIn(domain + '/changed', RUNTIME_ASM)
        self.assertIn('stringByAppendingString:@"/changed"', CONTROLLER)
        for key in ('Enabled', 'IslandEnabled', 'FlightTrailEnabledV3', 'FlightCount'):
            with self.subTest(key=key):
                self.assertIn(key, CONTROLLER)
                self.assertIn(key, RUNTIME_ASM)
        self.assertIn('FlightTrailStyleV10', CONTROLLER)
        self.assertIn('FlightTrailStyleV10', RUNTIME_ANIMATION)

    def test_three_switches_are_explicitly_off_by_default(self):
        self.assertEqual(CONTROLLER.count('BOOL def=NO;'), 1)
        self.assertEqual(CONTROLLER.count('type:0 key:'), 3)
        self.assertIn('NSInteger count=[_prefs objectForKey:key]?[_prefs integerForKey:key]:3', CONTROLLER)

    def test_source_provenance_retained_but_author_not_in_visible_strings(self):
        self.assertIn('author/maintainer saoqiang', CONTROLLER)
        self.assertIn('ThirdParty/NotificationIconFlight/NOTICE.md', CONTROLLER)
        visible = re.findall(r'@"([^"\n]*)"', CONTROLLER)
        self.assertTrue(visible)
        self.assertFalse(any('saoqiang' in item.lower() for item in visible))

    def test_centered_home_footer_is_root_only(self):
        source = (ROOT / 'prefs/ICRootListController.m').read_text()
        self.assertIn('willDisplayFooterView:', source)
        self.assertIn('self.class == ICRootListController.class', source)
        self.assertIn('textAlignment = NSTextAlignmentCenter', source)

    def test_original_notification_resources_have_expected_identity(self):
        for filename, (points, digest) in CHECKER.NOTIFICATION_ASSETS.items():
            path = ROOT / 'prefs/Resources/NotificationFlight' / filename
            data = path.read_bytes()
            self.assertEqual(CHECKER.hashlib.sha256(data).hexdigest(), digest)
            self.assertEqual(CHECKER.struct.unpack('>II', data[16:24]), (points, points))
        notice = ROOT / 'ThirdParty/NotificationIconFlight/NOTICE.md'
        self.assertEqual(CHECKER.hashlib.sha256(notice.read_bytes()).hexdigest(),
                         CHECKER.NOTIFICATION_NOTICE_SHA256)


if __name__ == '__main__':
    unittest.main(verbosity=2)
