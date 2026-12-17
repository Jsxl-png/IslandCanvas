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
NAMES = ('Root.plist', 'Expanded.plist', 'RecordingStyle.plist', 'AlbumStyle.plist', 'ExpandedAlbumStyle.plist', 'Compact.plist', 'VideoBackground.plist', 'ControlCenterVideoBackground.plist')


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

    def test_package_loop_checks_all_eight_resources(self):
        source = (ROOT / 'scripts/check-package.py').read_text()
        self.assertIn("for name in ('Root.plist', 'Expanded.plist', 'RecordingStyle.plist', 'AlbumStyle.plist', 'ExpandedAlbumStyle.plist', 'Compact.plist', 'VideoBackground.plist', 'ControlCenterVideoBackground.plist'):", source)
        self.assertIn("bundle / 'ControlCenterVideoBackground.plist'", source)
        self.assertIn("b'ICControlCenterVideoController'", source)
        self.assertIn("b'ICVideoBackgroundController'", source)
        self.assertIn("'NotificationFlight'", source)
        self.assertIn("b'ICNotificationFlightListController'", source)
        self.assertIn('check_notification_assets(bundle, source_root)', source)
        self.assertIn("check_plist_resource(bundle / name, source_root / 'prefs/Resources' / name)", source)
        self.assertNotRegex(source, r'(?m)^\s*assert ')


class HomeSettingsPackageContracts(unittest.TestCase):
    def setUp(self):
        self.document = plistlib.loads((ROOT / 'prefs/Resources/Root.plist').read_bytes())

    def check_formats(self, value, rejected=False):
        for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            with self.subTest(format=fmt):
                parsed = plistlib.loads(plistlib.dumps(value, fmt=fmt))
                if rejected:
                    with self.assertRaises(ValueError): CHECKER.check_home_settings(parsed)
                else:
                    CHECKER.check_home_settings(parsed)

    def test_reviewed_labels_and_order_accept_xml_and_binary(self):
        self.check_formats(self.document)

    def test_old_order_or_labels_only_swap_are_rejected(self):
        for labels_only in (False, True):
            value = copy.deepcopy(self.document)
            links = [item for item in value['items'] if item.get('cell') == 'PSLinkCell']
            if labels_only:
                links[3]['label'], links[4]['label'] = links[4]['label'], links[3]['label']
            else:
                a, b = value['items'].index(links[3]), value['items'].index(links[4])
                value['items'][a], value['items'][b] = value['items'][b], value['items'][a]
            self.check_formats(value, rejected=True)

    def test_each_wrong_label_route_and_icon_is_rejected(self):
        for index in range(7):
            for field in ('label', 'detail', 'ICHomeIcon'):
                value = copy.deepcopy(self.document)
                links = [item for item in value['items'] if item.get('cell') == 'PSLinkCell']
                links[index][field] = 'Wrong binding'
                self.check_formats(value, rejected=True)

    def test_missing_duplicate_and_non_navigation_controls_are_rejected(self):
        first = next(item for item in self.document['items'] if item.get('cell') == 'PSLinkCell')
        value = copy.deepcopy(self.document)
        value['items'].remove(first)
        self.check_formats(value, rejected=True)
        value = copy.deepcopy(self.document)
        value['items'].append(copy.deepcopy(first))
        self.check_formats(value, rejected=True)
        for field in ('key', 'action'):
            value = copy.deepcopy(self.document)
            value['items'][0][field] = 'Unrequested mutation'
            self.check_formats(value, rejected=True)

    def test_production_package_check_calls_home_contract(self):
        import ast
        tree = ast.parse((ROOT / 'scripts/check-package.py').read_text())
        production = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == 'check')
        self.assertTrue(any(isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and
                            node.func.id == 'check_home_settings' for node in ast.walk(production)))


class ControlCenterVideoSettingsPackageContracts(unittest.TestCase):
    def setUp(self):
        self.document = plistlib.loads((ROOT / 'prefs/Resources/ControlCenterVideoBackground.plist').read_bytes())

    def test_xml_and_binary_settings_are_accepted(self):
        for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            CHECKER.check_control_center_video_settings(plistlib.loads(plistlib.dumps(self.document, fmt=fmt)))

    def test_default_on_is_rejected(self):
        value = copy.deepcopy(self.document)
        next(item for item in value['items'] if item.get('key') == 'controlCenterEnabled')['default'] = True
        with self.assertRaises(ValueError): CHECKER.check_control_center_video_settings(value)

    def test_required_library_route_and_runtime_disclosure(self):
        for action in ('openControlCenterLibrary', 'openControlCenterMaterialDirectory', 'reloadConfiguration'):
            value = copy.deepcopy(self.document)
            value['items'] = [item for item in value['items'] if item.get('action') != action]
            with self.assertRaises(ValueError): CHECKER.check_control_center_video_settings(value)
        value = copy.deepcopy(self.document)
        value['items'][0]['footerText'] = 'runtime is ready'
        with self.assertRaises(ValueError): CHECKER.check_control_center_video_settings(value)

    def test_actual_package_flow_calls_control_center_contract(self):
        import ast
        tree = ast.parse((ROOT / 'scripts/check-package.py').read_text())
        production = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == 'check')
        self.assertTrue(any(isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and
                            node.func.id == 'check_control_center_video_settings' and len(node.args) == 1 and
                            isinstance(node.args[0], ast.Name) and node.args[0].id == 'cc_video_settings'
                            for node in ast.walk(production)))


class VideoSettingsPackageContracts(unittest.TestCase):
    def setUp(self):
        self.document = plistlib.loads((ROOT / 'prefs/Resources/VideoBackground.plist').read_bytes())

    def check_both_formats(self, document):
        for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            CHECKER.check_video_settings(plistlib.loads(plistlib.dumps(document, fmt=fmt)))

    def reject_both_formats(self, document):
        for fmt in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            with self.subTest(format=fmt):
                with self.assertRaises(ValueError):
                    CHECKER.check_video_settings(plistlib.loads(plistlib.dumps(document, fmt=fmt)))

    def test_real_packaged_video_contract_accepts_xml_and_binary(self):
        self.check_both_formats(self.document)
        keys = {item['key'] for item in self.document['items'] if 'key' in item}
        self.assertTrue({'selectedApps', 'mainSelectedID', 'selectedSideID',
                         'lockScreenSelectedID'}.isdisjoint(keys))

    def test_actual_deb_checker_calls_the_exercised_contract(self):
        import ast
        tree = ast.parse((ROOT / 'scripts/check-package.py').read_text())
        production = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == 'check')
        self.assertTrue(any(isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and
                            node.func.id == 'check_video_settings' and len(node.args) == 1 and
                            isinstance(node.args[0], ast.Name) and node.args[0].id == 'video_settings'
                            for node in ast.walk(production)))

    def test_each_missing_control_is_rejected(self):
        for original in self.document['items']:
            if 'key' not in original:
                continue
            with self.subTest(key=original['key']):
                value = copy.deepcopy(self.document)
                value['items'] = [item for item in value['items'] if item.get('key') != original['key']]
                self.reject_both_formats(value)

    def test_every_dynamic_route_is_required(self):
        for original in self.document['items']:
            if 'action' not in original:
                continue
            with self.subTest(action=original['action']):
                value = copy.deepcopy(self.document)
                value['items'] = [item for item in value['items'] if item.get('action') != original['action']]
                self.reject_both_formats(value)

    def test_storage_only_fields_are_not_static_controls(self):
        for key in ('selectedApps', 'mainSelectedID', 'selectedSideID', 'lockScreenSelectedID'):
            with self.subTest(key=key):
                value = copy.deepcopy(self.document)
                value['items'].append({'key': key, 'default': ''})
                self.reject_both_formats(value)

    def test_duplicate_control_is_rejected(self):
        value = copy.deepcopy(self.document)
        value['items'].append(copy.deepcopy(next(item for item in value['items'] if 'key' in item)))
        self.reject_both_formats(value)

    def test_all_defaults_and_their_scalar_types_are_enforced(self):
        for original in self.document['items']:
            if 'key' not in original:
                continue
            old = original['default']
            replacements = (not old, int(old)) if isinstance(old, bool) else ((0, False) if isinstance(old, float) else (1, False))
            for replacement in replacements:
                with self.subTest(key=original['key'], replacement=replacement):
                    value = copy.deepcopy(self.document)
                    target = next(item for item in value['items'] if item.get('key') == original['key'])
                    target['default'] = replacement
                    self.reject_both_formats(value)

    def test_preference_domains_and_accessors_are_enforced(self):
        for original in self.document['items']:
            if 'key' not in original:
                continue
            for field in ('defaults', 'get', 'set'):
                with self.subTest(key=original['key'], field=field):
                    value = copy.deepcopy(self.document)
                    target = next(item for item in value['items'] if item.get('key') == original['key'])
                    target[field] = 'wrong'
                    self.reject_both_formats(value)

    def test_malformed_document_is_rejected(self):
        for document in ([], {}, {'items': {}}, {'items': ['not a dictionary']}):
            with self.subTest(document=document):
                with self.assertRaises(ValueError): CHECKER.check_video_settings(document)


if __name__ == '__main__':
    unittest.main(verbosity=2)
