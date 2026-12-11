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
        self.assertEqual(CONTROL['Version'], '0.1.0~beta9')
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

    def test_settings_icons_share_design_and_normal_point_size(self):
        source = (ROOT / 'branding/icon.png').read_bytes()
        self.assertEqual(hashlib.sha256(source).hexdigest(), ICON_SHA)
        for scale in (1, 2, 3):
            suffix = '' if scale == 1 else f'@{scale}x'
            name = f'IslandCanvas{suffix}.png'
            bundle = (ROOT / 'prefs/Resources' / name).read_bytes()
            loader = (ROOT / 'layout/Library/PreferenceLoader/Preferences' / name).read_bytes()
            self.assertEqual(bundle, loader)
            self.assertEqual(bundle[:8], b'\x89PNG\r\n\x1a\n')
            self.assertEqual(struct.unpack('>IIBB', bundle[16:26]), (29*scale, 29*scale, 8, 2))
            self.assertNotEqual(bundle, source)  # Never load a raw 512px image as a Settings row icon.
        generator = (ROOT / 'branding/render-settings-icons.py').read_text()
        self.assertIn("Image.open(ROOT / 'branding/icon.png')", generator)
        self.assertIn('Image.Resampling.LANCZOS', generator)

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
        self.assertEqual(info['CFBundleShortVersionString'], '0.1.0-beta.9')
        self.assertEqual(info['CFBundleVersion'], '9')

    def test_store_icon_is_same_tagged_source_not_other_asset(self):
        self.assertEqual(CONTROL['Icon'],
                         'https://raw.githubusercontent.com/Jsxl-png/IslandCanvas/v0.1.0-beta.9/branding/icon.png')

    def test_beta9_display_labels_and_ci_branch(self):
        root = plist('prefs/Resources/Root.plist')
        labels = {item.get('label') for item in root['items']}
        self.assertIn('运行诊断 · beta 9', labels)
        self.assertTrue(any('0.1.0-beta.9' in item.get('footerText', '') for item in root['items']))
        controller = (ROOT / 'prefs/ICRootListController.m').read_text()
        self.assertIn('此页面来自 beta 9', controller)
        self.assertIn(NAME + ' beta 9 运行状态', controller)
        readme = (ROOT / 'README.md').read_text()
        self.assertIn('0.1.0-beta.9', readme)
        self.assertIn('branch%3Abeta9-expanded-bootstrap', readme)
        self.assertIn('docs/BETA9-BOOTSTRAP.md', readme)
        self.assertTrue((ROOT / 'docs/BETA9-BOOTSTRAP.md').is_file())
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        self.assertIn('gh release create v0.1.0-beta.9', publish)
        self.assertIn('IslandCanvas-0.1.0-beta.9-$scheme.deb', publish)
        self.assertIn('IslandCanvas-0.1.0-beta.9-source.zip', publish)
        self.assertIn('push|workflow_dispatch) ;;', publish)
        self.assertIn('*) printf', publish)
        self.assertIn('git ls-remote --tags origin refs/tags/v0.1.0-beta.9', publish)
        self.assertIn('test ! -s /tmp/beta9-existing-tag.txt', publish)
        self.assertLess(publish.index('test ! -s /tmp/beta9-existing-tag.txt'),
                        publish.index('gh release create v0.1.0-beta.9'))
        for token in ('test "$(jq -r .head_sha /tmp/build.json)" = "$GITHUB_SHA"',
                      'test "$(git rev-parse HEAD)" = "$BUILD_SHA"',
                      'python3 scripts/check-package.py "$scheme" "${packages[0]}"'):
            self.assertIn(token, publish)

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
