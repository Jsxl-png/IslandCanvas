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
        self.assertEqual(CONTROL['Version'], '0.1.0~beta14')
        for dependency in ('firmware (>= 16.0)', 'firmware (<= 17.3.1)', 'mobilesubstrate', 'preferenceloader'):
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
        self.assertEqual(info['CFBundleShortVersionString'], '0.1.0-beta.14')
        info = plist('prefs/Resources/Info.plist')
        self.assertEqual(info['MinimumOSVersion'], '16.0')
        self.assertEqual(info['CFBundleShortVersionString'], '0.1.0-beta.14')
        self.assertEqual(info['CFBundleVersion'], '14')

    def test_store_icon_is_same_tagged_source_not_other_asset(self):
        self.assertEqual(CONTROL['Icon'],
                         'https://raw.githubusercontent.com/Jsxl-png/IslandCanvas/v0.1.0-beta.14/branding/icon.png')

    def test_beta14_display_labels_and_ci_branch(self):
        root = plist('prefs/Resources/Root.plist')
        labels = {item.get('label') for item in root['items']}
        self.assertIn('运行诊断 · beta 14', labels)
        self.assertTrue(any('0.1.0-beta.14' in item.get('footerText', '') for item in root['items']))
        controller = (ROOT / 'prefs/ICRootListController.m').read_text()
        self.assertIn('此页面来自 beta 14', controller)
        self.assertIn(NAME + ' beta 14 运行状态', controller)
        readme = (ROOT / 'README.md').read_text()
        self.assertIn('0.1.0-beta.14', readme)
        self.assertIn('branch%3Abeta14-waveform-subtree-diagnostics', readme)
        self.assertIn('docs/BETA11-LIVE-DIAGNOSTICS.md', readme)
        self.assertTrue((ROOT / 'docs/BETA11-LIVE-DIAGNOSTICS.md').is_file())
        checker = (ROOT / 'scripts/check-package.py').read_text()
        self.assertIn("version == '0.1.0~beta14'", checker)
        self.assertIn("info['CFBundleShortVersionString'] == '0.1.0-beta.14'", checker)
        self.assertIn("info['CFBundleVersion'] == '14'", checker)

    def test_publish_keeps_exact_build_assets_and_refuses_every_existing_tag(self):
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        triggers = publish.split('permissions:', 1)[0]
        self.assertIn('  workflow_dispatch:', triggers)
        self.assertNotIn('  push:', triggers)
        self.assertNotIn('  pull_request', triggers)
        self.assertIn('gh release create v0.1.0-beta.14', publish)
        self.assertIn('IslandCanvas-0.1.0-beta.14-$scheme.deb', publish)
        self.assertIn('IslandCanvas-0.1.0-beta.14-source.zip', publish)
        self.assertIn('push|workflow_dispatch) ;;', publish)
        self.assertIn('*) printf', publish)
        self.assertIn('git ls-remote --tags origin refs/tags/v0.1.0-beta.14', publish)
        self.assertIn("'refs/tags/v0.1.0-beta.14^{}'", publish)
        self.assertIn('test ! -s /tmp/beta14-existing-tag.txt', publish)
        self.assertLess(publish.index('test ! -s /tmp/beta14-existing-tag.txt'),
                        publish.index('gh release create v0.1.0-beta.14'))
        self.assertNotIn('gh release upload', publish)
        self.assertNotIn('--clobber', publish)
        self.assertNotIn('git tag -f', publish)
        self.assertNotIn('git push', publish)
        for token in ('test "$(jq -r .status /tmp/build.json)" = completed',
                      'test "$(jq -r .conclusion /tmp/build.json)" = success',
                      'test "$(jq -r .path /tmp/build.json)" = .github/workflows/build.yml',
                      'test "$(jq -r .head_repository.full_name /tmp/build.json)" = "$REPOSITORY"',
                      'test "$(jq -r .head_sha /tmp/build.json)" = "$GITHUB_SHA"',
                      'test "$GITHUB_REF" = refs/heads/beta14-waveform-subtree-diagnostics',
                      'test "$(jq -r .head_branch /tmp/build.json)" = beta14-waveform-subtree-diagnostics',
                      'test "$(git rev-parse HEAD)" = "$BUILD_SHA"',
                      'test -z "$(git status --porcelain)"',
                      'run-id: ${{ inputs.run_id }}',
                      'ref: ${{ github.sha }}',
                      'python3 scripts/check-package.py "$scheme" "${packages[0]}"',
                      'BUILD-SOURCE.txt', 'SOURCE-MANIFEST.json',
                      'sha256sum *.deb *.zip BUILD-SOURCE.txt > SHA256SUMS.txt',
                      '--target "$BUILD_SHA" --prerelease'):
            self.assertIn(token, publish)

    def test_beta14_notes_are_an_unverified_candidate_with_bounded_evidence(self):
        readme = (ROOT / 'README.md').read_text()
        doc = (ROOT / 'docs/BETA11-LIVE-DIAGNOSTICS.md').read_text()
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        for text in (readme, doc, publish):
            for token in ('SpringBoard', 'MediaRemoteUI', '64-bit', 'notify',
                          'source/config', 'remote adopted', 'own-cache', 'foreign sidecar',
                          'stale', '汽水', '酷狗', 'QQ', '系统音乐', '网易云', 'Spotify'):
                self.assertIn(token.lower(), text.lower())
        self.assertIn('未验证', doc)
        self.assertIn('unauthenticated', publish)
        self.assertIn('independent timestamps', publish)
        self.assertIn('independently of bridge success', publish)
        self.assertIn('no postinst', publish)
        self.assertNotIn('375 tests each', publish)
        self.assertNotIn('14 strict arm64/arm64e object compiles', publish)
        self.assertNotIn('pending the actual final run', publish)
        self.assertIn('test "$(find release -mindepth 1 -maxdepth 1 | wc -l)" -eq 5', publish)
        self.assertIn('sha256sum --check SHA256SUMS.txt', publish)
        self.assertTrue((ROOT / 'docs/BETA12-SUPPORT.md').is_file())
        self.assertIn('docs/BETA12-SUPPORT.md', publish)
        for token in ('iOS 16.0–17.3.1', 'iPhone15,2', '30 MiB', '31457280 bytes',
                      'old videos are rejected', 'stored legacy mode is not rewritten'):
            self.assertIn(token, publish)
        self.assertNotIn('Full candidate scope and evidence: https://github.com/$REPOSITORY/blob/$BUILD_SHA/docs/BETA11-LIVE-DIAGNOSTICS.md', publish)

    def test_beta14_subtree_scope_is_diagnostic_not_a_visual_success_claim(self):
        readme = (ROOT / 'README.md').read_text()
        doc = (ROOT / 'docs/BETA14-SUBTREE-DIAGNOSTICS.md').read_text()
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        self.assertIn('docs/BETA14-SUBTREE-DIAGNOSTICS.md', readme)
        self.assertIn('https://github.com/$REPOSITORY/blob/$BUILD_SHA/docs/BETA14-SUBTREE-DIAGNOSTICS.md', publish)
        for text in (readme, doc, publish):
            for token in ('expanded-waveform-subtree-unverified', 'control', 'view-budget',
                          'layer-nonfinite', 'layer-nonpositive', 'layer-outside',
                          'layer-depth', 'layer-budget', 'scalar', 'BOOL', 'acknowledged'):
                self.assertIn(token, text)
        for text in (readme, doc):
            for token in ('未设备验收', '定位候选', '不保证视觉修好', '已有异步', '冻结',
                          'iPhone15,2', 'iPhone15,3', 'iPhone15,4', 'iPhone15,5',
                          'iPhone16,1', 'iPhone16,2', '六秒', 'bootstrap'):
                self.assertIn(token, text)
        self.assertIn('NOT a restored-visuals claim', publish)
        self.assertIn('The BOOL gate remains fail-closed', publish)
        self.assertIn('cannot authorize display', publish)
        self.assertIn('existing asynchronous file snapshot', publish)
        root = plist('prefs/Resources/Root.plist')
        self.assertIn('不保证视觉修好', str(root))

    def test_beta14_assets_remain_exactly_five_and_postinst_has_fixed_hosts(self):
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        expected = ('expected=(IslandCanvas-0.1.0-beta.14-rootless.deb '
                    'IslandCanvas-0.1.0-beta.14-roothide.deb '
                    'IslandCanvas-0.1.0-beta.14-source.zip BUILD-SOURCE.txt SHA256SUMS.txt)')
        self.assertIn(expected, publish)
        postinst = (ROOT / 'layout/DEBIAN/postinst').read_text()
        self.assertEqual([line for line in postinst.splitlines() if line.startswith('refresh_host ')],
                         ['refresh_host Preferences', 'refresh_host MediaRemoteUI', 'refresh_host SpringBoard'])
        self.assertEqual(postinst.count('"$killall_path" -TERM "$1"'), 1)
        self.assertEqual(postinst.count('IslandCanvas beta 14:'), 3)
        self.assertNotIn('IslandCanvas beta 13:', postinst)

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
