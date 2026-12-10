#!/usr/bin/env python3
"""Static branding/package resource contracts, not a Preferences/device test.
No Pillow, renderer or network dependency; unittest checks also run under -O.
"""
import hashlib
from pathlib import Path
import plistlib
import struct
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
NAME = '鹏的灵动岛跳舞'
ICON_SHA = '728fe7f110c0a2395389503a9c7a6910d837705cb611444d658bd6bb14161b50'
CONTROL = dict(line.split(': ', 1) for line in (ROOT / 'control').read_text().splitlines() if ': ' in line)
LOADER_PATH = 'layout/Library/PreferenceLoader/Preferences/IslandCanvas.plist'


def plist(path):
    return plistlib.loads((ROOT / path).read_bytes())


class BrandingContracts(unittest.TestCase):
    def test_upgrade_identity_and_dependencies_stay_stable(self):
        self.assertEqual(CONTROL['Package'], 'com.jsxl.islandcanvas')
        self.assertEqual(CONTROL['Version'], '0.1.0~beta6')
        for dependency in ('firmware (>= 15.0)', 'mobilesubstrate', 'preferenceloader'):
            self.assertIn(dependency, CONTROL['Depends'])

    def test_package_and_preferences_share_brand_author(self):
        self.assertEqual(CONTROL['Name'], NAME)
        self.assertEqual(CONTROL['Author'], 'Pgg')
        self.assertEqual(CONTROL['Maintainer'], 'Pgg')
        self.assertEqual(plist(LOADER_PATH)['entry']['label'], NAME)
        self.assertEqual(plist('prefs/Resources/Info.plist')['CFBundleDisplayName'], NAME)
        self.assertEqual(plist('prefs/Resources/Root.plist')['title'], NAME)
        self.assertIn('self.title = @"' + NAME + '";', (ROOT / 'prefs/ICRootListController.m').read_text())

    def test_three_icon_copies_are_identical_original_png(self):
        source = (ROOT / 'branding/icon.png').read_bytes()
        self.assertEqual(hashlib.sha256(source).hexdigest(), ICON_SHA)
        for path in ('prefs/Resources/IslandCanvas.png',
                     'layout/Library/PreferenceLoader/Preferences/IslandCanvas.png'):
            self.assertEqual((ROOT / path).read_bytes(), source)

    def test_icon_is_real_512_rgb_png_not_renamed_jpeg(self):
        data = (ROOT / 'branding/icon.png').read_bytes()
        self.assertEqual(data[:8], b'\x89PNG\r\n\x1a\n')
        self.assertEqual(data[12:16], b'IHDR')
        self.assertEqual(struct.unpack('>IIBB', data[16:26]), (512, 512, 8, 2))

    def test_loader_and_bundle_resolve_local_packaged_icon(self):
        entry = plist(LOADER_PATH)['entry']
        self.assertEqual(entry['icon'], 'IslandCanvas.png')
        self.assertEqual(entry['bundle'], 'IslandCanvasPrefs')
        self.assertEqual(entry['detail'], 'ICRootListController')
        info = plist('prefs/Resources/Info.plist')
        self.assertEqual(info['CFBundleIconFile'], entry['icon'])
        self.assertEqual(info['CFBundleIdentifier'], 'com.jsxl.islandcanvas.preferences')
        self.assertEqual(info['CFBundleExecutable'], 'IslandCanvasPrefs')
        self.assertEqual(info['CFBundleVersion'], '6')

    def test_store_icon_is_same_tagged_source_not_other_asset(self):
        self.assertEqual(CONTROL['Icon'],
                         'https://raw.githubusercontent.com/Jsxl-png/IslandCanvas/v0.1.0-beta.6/branding/icon.png')

    def test_editable_original_vector_and_reproducer_exist(self):
        svg = ET.fromstring((ROOT / 'branding/icon.svg').read_bytes())
        self.assertEqual(svg.tag, '{http://www.w3.org/2000/svg}svg')
        self.assertEqual(svg.attrib['viewBox'], '0 0 512 512')
        self.assertIn('Pgg', ''.join(svg.itertext()))
        script = (ROOT / 'branding/render-icon.py').read_text()
        self.assertIn('Image.Resampling.LANCZOS', script)
        self.assertIn('image.convert("RGB")', script)


if __name__ == '__main__':
    unittest.main(verbosity=2)
