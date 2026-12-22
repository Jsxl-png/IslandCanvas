#!/usr/bin/env python3
"""Execute production plist checker across XML/binary staging and bad content.
This does not compile a package or execute UIKit. Run with normal Python and -O.
"""
import copy
import importlib.util
from pathlib import Path
import plistlib
import shutil
import tempfile
import unittest
from xml.parsers.expat import ExpatError

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('package_checker', ROOT / 'scripts/check-package.py')
CHECKER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECKER)
NAMES = ('Root.plist', 'Expanded.plist', 'ExpandedRight.plist', 'RecordingStyle.plist', 'RecordingRight.plist', 'RecordingRightAnimation.plist', 'RecordingRightPosition.plist', 'AlbumStyle.plist', 'ExpandedAlbumStyle.plist', 'Compact.plist', 'VideoBackground.plist')


class PlistResourceContracts(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='ic-package-plist-')
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / 'staged.plist'
        self.source = ROOT / 'prefs/Resources/RecordingStyle.plist'
        self.document = plistlib.loads(self.source.read_bytes())

    def write(self, value, fmt=plistlib.FMT_BINARY):
        self.path.write_bytes(plistlib.dumps(value, fmt=fmt, sort_keys=False))

    def test_source_xml_passes_for_every_resource(self):
        for name in NAMES:
            with self.subTest(name=name):
                source = ROOT / 'prefs/Resources' / name
                self.path.write_bytes(source.read_bytes())
                CHECKER.check_plist_resource(self.path, source)

    def test_binary_conversion_passes_for_every_resource(self):
        for name in NAMES:
            with self.subTest(name=name):
                source = ROOT / 'prefs/Resources' / name
                value = plistlib.loads(source.read_bytes())
                self.write(value)
                self.assertNotEqual(self.path.read_bytes(), source.read_bytes())
                self.assertEqual(CHECKER.check_plist_resource(self.path, source), value)

    def test_dictionary_order_and_xml_whitespace_do_not_matter(self):
        value = dict(reversed(list(self.document.items())))
        self.write(value, plistlib.FMT_XML)
        self.path.write_bytes(self.path.read_bytes().replace(b'\t', b'    '))
        CHECKER.check_plist_resource(self.path, self.source)

    def test_changed_label_is_rejected(self):
        for name in NAMES:
            with self.subTest(name=name):
                source = ROOT / 'prefs/Resources' / name
                value = plistlib.loads(source.read_bytes())
                value['items'][0]['label'] = 'Unreviewed replacement'
                self.write(value)
                with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, source)

    def test_missing_nested_field_is_rejected(self):
        value = copy.deepcopy(self.document)
        del value['items'][0][next(iter(value['items'][0]))]
        self.write(value)
        with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, self.source)

    def test_extra_nested_field_is_rejected(self):
        value = copy.deepcopy(self.document)
        value['items'][0]['unexpectedField'] = True
        self.write(value)
        with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, self.source)

    def test_item_order_is_significant(self):
        value = copy.deepcopy(self.document)
        self.assertGreater(len(value['items']), 1)
        value['items'].reverse()
        self.write(value)
        with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, self.source)

    def test_bool_integer_and_real_types_are_distinct(self):
        expected = Path(self.tmp.name) / 'expected.plist'
        for original, replacement in ((True, 1), (False, 0), (True, 1.0),
                                      (False, 0.0), (1, 1.0), (0, 0.0)):
            with self.subTest(original=type(original), replacement=type(replacement)):
                expected.write_bytes(plistlib.dumps({'items': [{'default': original}]}))
                self.write({'items': [{'default': replacement}]})
                # Native Python container equality would wrongly accept these.
                self.assertEqual(plistlib.loads(expected.read_bytes()), plistlib.loads(self.path.read_bytes()))
                with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, expected)

    def test_malformed_xml_and_binary_are_rejected(self):
        for data in (b'', b'<plist><dict>', b'bplist00broken', b'not a plist'):
            with self.subTest(data=data):
                self.path.write_bytes(data)
                with self.assertRaises((ValueError, plistlib.InvalidFileException, ExpatError)):
                    CHECKER.check_plist_resource(self.path, self.source)

    def test_wrong_top_level_or_items_shape_is_rejected(self):
        for value in ([], {'items': {}}, {'items': 'list'}, {}):
            with self.subTest(value=value):
                self.write(value)
                with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, self.source)

    def test_missing_or_symlinked_resource_is_rejected(self):
        with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, self.source)
        self.path.symlink_to(self.source)
        with self.assertRaises(ValueError): CHECKER.check_plist_resource(self.path, self.source)

    def test_home_branding_resource_is_packaged_and_validated(self):
        source=(ROOT/'prefs/Resources/HomeBadge.png').read_bytes()
        self.assertEqual(source,(ROOT/'branding/icon.png').read_bytes())
        checker=(ROOT/'scripts/check-package.py').read_text()
        self.assertIn("bundle / 'HomeBadge.png'",checker)
        self.assertIn('home_badge.read_bytes()',checker)

    def test_notification_assets_match_packaged_identity_and_reject_mutation(self):
        root = Path(self.tmp.name) / 'fixture'
        (root / 'NotificationFlight').parent.mkdir(parents=True)
        shutil.copytree(ROOT / 'prefs/Resources/NotificationFlight', root / 'NotificationFlight')
        CHECKER.check_notification_assets(root, ROOT)
        target = root / 'NotificationFlight' / 'custom-icon.png'
        target.write_bytes(target.read_bytes() + b'changed')
        with self.assertRaises(ValueError): CHECKER.check_notification_assets(root, ROOT)

    def test_missing_notification_asset_is_rejected(self):
        root = Path(self.tmp.name) / 'fixture'
        (root / 'NotificationFlight').mkdir(parents=True)
        with self.assertRaises(ValueError): CHECKER.check_notification_assets(root, ROOT)

    def test_package_loop_checks_all_eleven_resources(self):
        source = (ROOT / 'scripts/check-package.py').read_text()
        self.assertIn("for name in ('Root.plist', 'Expanded.plist', 'ExpandedRight.plist', 'RecordingStyle.plist', 'RecordingRight.plist', 'RecordingRightAnimation.plist', 'RecordingRightPosition.plist', 'AlbumStyle.plist', 'ExpandedAlbumStyle.plist', 'Compact.plist', 'VideoBackground.plist'):", source)
        self.assertIn("b'ICExpandedRightListController'", source)
        self.assertIn("b'ICRecordingRightListController'", source)
        self.assertIn("b'ICRecordingRightAnimationListController'", source)
        self.assertIn("b'ICRecordingRightPositionListController'", source)
        self.assertIn("bundle / 'VideoBackground.plist'", source)
        self.assertIn("b'ICVideoBackgroundController'", source)
        self.assertIn("'NotificationFlight'", source)
        self.assertIn("b'ICNotificationFlightListController'", source)
        self.assertIn('check_notification_assets(bundle, source_root)', source)
        self.assertIn("check_plist_resource(bundle / name, source_root / 'prefs/Resources' / name)", source)
        self.assertNotRegex(source, r'(?m)^\s*assert ')


if __name__ == '__main__':
    unittest.main(verbosity=2)
