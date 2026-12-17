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
        self.assertEqual(CONTROL['Version'], '0.1.0~beta23')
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

    def test_home_badge_is_original_branding_art_and_package_checked(self):
        badge=(ROOT/'prefs/Resources/HomeBadge.png').read_bytes()
        self.assertEqual(badge,(ROOT/'branding/icon.png').read_bytes())
        source=(ROOT/'prefs/ICHomeStatusCell.h').read_text()
        self.assertIn('imageNamed:@"HomeBadge"',source)
        checker=(ROOT/'scripts/check-package.py').read_text()
        self.assertIn("home_badge = bundle / 'HomeBadge.png'",checker)
        self.assertIn("home_badge.read_bytes() == (source_root / 'prefs/Resources/HomeBadge.png').read_bytes()",checker)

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
        self.assertEqual(info['CFBundleShortVersionString'], '0.1.0-beta.23')
        info = plist('prefs/Resources/Info.plist')
        self.assertEqual(info['MinimumOSVersion'], '16.0')
        self.assertEqual(info['CFBundleShortVersionString'], '0.1.0-beta.23')
        self.assertEqual(info['CFBundleVersion'], '23')

    def test_store_icon_is_same_tagged_source_not_other_asset(self):
        self.assertEqual(CONTROL['Icon'],
                         'https://raw.githubusercontent.com/Jsxl-png/IslandCanvas/v0.1.0-beta.23/branding/icon.png')

    def test_beta20_display_labels_and_ci_branch(self):
        root = plist('prefs/Resources/Root.plist')
        labels = {item.get('label') for item in root['items']}
        self.assertNotIn('查看运行状态', labels)
        self.assertNotIn('showRuntimeStatus', str(root))
        self.assertTrue(any('0.1.0-beta.23' in item.get('footerText', '') for item in root['items']))
        controller = (ROOT / 'prefs/ICRootListController.m').read_text()
        self.assertIn('此页面来自 beta 23', controller)
        self.assertIn(NAME + ' beta 23 运行状态', controller)
        readme = (ROOT / 'README.md').read_text()
        self.assertIn('0.1.0-beta.23', readme)
        self.assertIn('Beta 23 双包候选（`fix/video-background-source-port`）', readme)
        self.assertIn('docs/BETA17-CHANGES.md', readme)
        self.assertIn('docs/BETA11-LIVE-DIAGNOSTICS.md', readme)
        self.assertTrue((ROOT / 'docs/BETA11-LIVE-DIAGNOSTICS.md').is_file())
        checker = (ROOT / 'scripts/check-package.py').read_text()
        self.assertIn("version == '0.1.0~beta23'", checker)
        self.assertIn("info['CFBundleShortVersionString'] == '0.1.0-beta.23'", checker)
        self.assertIn('info[\'CFBundleVersion\'] == \'23\'', checker)

    def test_publish_keeps_exact_build_assets_and_refuses_every_existing_tag(self):
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        triggers = publish.split('permissions:', 1)[0]
        self.assertIn('  workflow_dispatch:', triggers)
        self.assertNotIn('  push:', triggers)
        self.assertNotIn('  pull_request', triggers)
        self.assertIn('gh release create v0.1.0-beta.23', publish)
        self.assertIn('IslandCanvas-0.1.0-beta.23-$scheme.deb', publish)
        self.assertIn('IslandCanvas-0.1.0-beta.23-source.zip', publish)
        archive = 'python3 scripts/source-archive.py "$RUNNER_TEMP/IslandCanvas-0.1.0-beta.23-source.zip"'
        self.assertEqual(publish.count('python3 scripts/source-archive.py'), 1)
        self.assertLess(publish.index('test -z "$(git status --porcelain)"'), publish.index(archive))
        self.assertLess(publish.index(archive), publish.index('uses: actions/download-artifact@'))
        self.assertIn('cp "$RUNNER_TEMP/IslandCanvas-0.1.0-beta.23-source.zip" release/', publish)
        self.assertIn('push|workflow_dispatch) ;;', publish)
        self.assertIn('*) printf', publish)
        self.assertIn('git ls-remote --tags origin refs/tags/v0.1.0-beta.23', publish)
        self.assertIn("'refs/tags/v0.1.0-beta.23^{}'", publish)
        self.assertIn('test ! -s /tmp/beta23-existing-tag.txt', publish)
        self.assertLess(publish.index('test ! -s /tmp/beta23-existing-tag.txt'),
                        publish.index('gh release create v0.1.0-beta.23'))
        self.assertNotIn('gh release upload', publish)
        self.assertNotIn('--clobber', publish)
        self.assertNotIn('git tag -f', publish)
        self.assertNotIn('git push', publish)
        for token in ('test "$(jq -r .status /tmp/build.json)" = completed',
                      'test "$(jq -r .conclusion /tmp/build.json)" = success',
                      'test "$(jq -r .path /tmp/build.json)" = .github/workflows/build.yml',
                      'test "$(jq -r .head_repository.full_name /tmp/build.json)" = "$REPOSITORY"',
                      'test "$(jq -r .head_sha /tmp/build.json)" = "$GITHUB_SHA"',
                      'test "$GITHUB_REF" = refs/heads/fix/video-background-source-port',
                      'test "$(jq -r .head_branch /tmp/build.json)" = fix/video-background-source-port',
                      'test "$(git rev-parse HEAD)" = "$BUILD_SHA"',
                      'test -z "$(git status --porcelain)"',
                      'run-id: ${{ inputs.run_id }}',
                      'ref: ${{ github.sha }}',
                      'python3 scripts/check-package.py "$scheme" "${packages[0]}"',
                      'BUILD-SOURCE.txt', 'SOURCE-MANIFEST.json',
                      'sha256sum -- IslandCanvas-0.1.0-beta.23-rootless.deb IslandCanvas-0.1.0-beta.23-roothide.deb IslandCanvas-0.1.0-beta.23-source.zip BUILD-SOURCE.txt',
                      '--target "$BUILD_SHA" --prerelease'):
            self.assertIn(token, publish)

    def test_beta20_notes_are_an_unverified_candidate_with_bounded_evidence(self):
        readme = (ROOT / 'README.md').read_text()
        doc = (ROOT / 'docs/BETA11-LIVE-DIAGNOSTICS.md').read_text()
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        for text in (readme, doc):
            for token in ('SpringBoard', 'MediaRemoteUI', '64-bit', 'notify',
                          'source/config', 'remote adopted', 'own-cache', 'foreign sidecar',
                          'stale', '汽水', '酷狗', 'QQ', '系统音乐', '网易云', 'Spotify'):
                self.assertIn(token.lower(), text.lower())
        self.assertIn('未验证', doc)
        self.assertIn('unauthenticated', (ROOT / 'docs/BETA12-SUPPORT.md').read_text())
        self.assertIn('Beta 23 is a local video-background home-module candidate', publish)
        self.assertIn('No device installation/injection', publish)
        self.assertIn('no postinst', readme.lower())
        self.assertNotIn('375 tests each', publish)
        self.assertNotIn('14 strict arm64/arm64e object compiles', publish)
        self.assertNotIn('pending the actual final run', publish)
        self.assertIn('test "$(find release -mindepth 1 -maxdepth 1 | wc -l)" -eq 5', publish)
        self.assertIn('sha256sum --check SHA256SUMS.txt', publish)
        self.assertTrue((ROOT / 'docs/BETA12-SUPPORT.md').is_file())
        self.assertIn('docs/BETA12-SUPPORT.md', publish)
        self.assertIn('docs/BETA17-CHANGES.md', publish)
        self.assertIn('docs/BETA18-CHANGES.md', publish)
        self.assertIn('docs/BETA19-CHANGES.md', publish)
        self.assertIn('docs/BETA20-CHANGES.md', publish)
        self.assertTrue((ROOT / 'docs/BETA20-CHANGES.md').is_file())
        self.assertIn('Beta 20 media-continuity behavior is inherited context only', publish)
        self.assertIn('Beta 20', publish)
        history = (ROOT / 'docs/BETA20-CHANGES.md').read_text()
        for token in ('iOS 16.0–17.3.1', 'iPhone15,2', '30 MiB', '31457280 bytes'):
            self.assertIn(token, readme)
        self.assertIn('旧视频拒绝加载', (ROOT / 'docs/BETA15-EMPTY-CONTAINERS.md').read_text())
        self.assertIn('保留旧版扁平目录和选择', history)
        self.assertIn('no postinst', readme.lower())
        self.assertNotIn('Full candidate scope and evidence: https://github.com/$REPOSITORY/blob/$BUILD_SHA/docs/BETA11-LIVE-DIAGNOSTICS.md', publish)

    def test_beta20_subtree_scope_is_diagnostic_not_a_visual_success_claim(self):
        readme = (ROOT / 'README.md').read_text()
        doc = (ROOT / 'docs/BETA15-EMPTY-CONTAINERS.md').read_text()
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        self.assertIn('docs/BETA15-EMPTY-CONTAINERS.md', readme)
        self.assertIn('https://github.com/$REPOSITORY/blob/$BUILD_SHA/docs/BETA15-EMPTY-CONTAINERS.md', publish)
        for token in ('expanded-waveform-subtree-unverified', 'control', 'view-budget',
                     'layer-nonfinite', 'layer-nonpositive', 'layer-outside',
                     'layer-depth', 'layer-budget', 'scalar', 'BOOL', 'acknowledged'):
            self.assertIn(token, doc)
        for text in (doc,):
            for token in ('未设备验收', '定位候选', '不保证视觉修好', '已有异步', '冻结',
                          'iPhone15,2', 'iPhone15,3', 'iPhone15,4', 'iPhone15,5',
                          'iPhone16,1', 'iPhone16,2', '六秒', 'bootstrap'):
                self.assertIn(token, text)
        self.assertIn('No device installation/injection', publish)
        self.assertIn('private API certification', publish)
        self.assertIn('Scope and evidence limits:', publish)
        self.assertNotIn('restored-visuals claim is made', publish)
        root = plist('prefs/Resources/Root.plist')
        self.assertIn('ICHomeStatusCell', str(root))
        self.assertNotIn('已实测通过', str(root))

    def test_beta20_empty_container_scope_never_skips_descendants_or_claims_visual_success(self):
        readme = (ROOT / 'README.md').read_text()
        doc = (ROOT / 'docs/BETA15-EMPTY-CONTAINERS.md').read_text()
        device = (ROOT / 'docs/DEVICE-TESTS.md').read_text()
        report = (ROOT / 'docs/BUILD-REPORT.md').read_text().split('---', 1)[0]
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        for text in (doc, device, report):
            for token in ('flags=29', 'depth=1', 'layer-nonpositive',
                          'plain 空 CALayer 中间容器', '无自身绘制、无变换/动画/副作用',
                          '继续完整遍历子层', 'UIControl', 'protected views',
                          '预算', '深度', '几何', 'ack', '不保证视觉修好'):
                self.assertIn(token, text)
            self.assertIn('新截图确已展开', text)
            self.assertIn('原生波形', text)
            self.assertIn('旧采样', text)
        history = (ROOT / 'docs/BETA20-CHANGES.md').read_text()
        for token in ('0.1.0-beta.20', '尚未实测', '旧版高分辨率视频不会自动转码',
                      '录屏点可跟随缩小态专辑的实际 GIF 播放速度', '实际两个岛的变速效果仍须真机验收'):
            self.assertIn(token, history)
        self.assertIn('No device installation/injection', publish)
        self.assertIn('docs/BETA21-CHANGES.md', publish)
        for text, main_contract in ((readme, 'main 未触碰'), (doc, 'main 不变'),
                                    (report, 'main 不变')):
            self.assertIn(main_contract, text)
        self.assertIn('当前本地候选尚未触发本轮新 CI／发布', readme)
        self.assertIn('不代表提交后的 Actions 状态', readme)
        self.assertIn('展开快照 schema 为 `6`', doc)
        self.assertIn('`subtreeContainerChecked` 与 `subtreeContainerPassed` 成对传递', doc)
        self.assertIn('不是对所有内部绘制机制、无键动画或未来变化的完备证明', doc)
        self.assertIn('原 baseline 紧凑哈希及精确逆变换不能重置', doc)
        self.assertIn('空叶', doc)
        self.assertIn('非 plain 子类', doc)
        self.assertIn('The offline/source/package checks do not demonstrate runtime display', publish)
        # Keep the historical diagnostic scope available, not rewritten as beta20.
        historical = (ROOT / 'docs/BETA14-SUBTREE-DIAGNOSTICS.md').read_text()
        self.assertIn('0.1.0-beta.14', historical)
        self.assertNotIn('0.1.0-beta.17', historical)
        self.assertNotIn('0.1.0-beta.19', historical)
        self.assertNotIn('0.1.0-beta.20', historical)
        self.assertIn('docs/BETA14-SUBTREE-DIAGNOSTICS.md', readme)
        self.assertIn('docs/BETA14-SUBTREE-DIAGNOSTICS.md', publish)

    def test_beta20_material_library_scope_and_claim_boundaries(self):
        readme = (ROOT / 'README.md').read_text()
        doc = (ROOT / 'docs/BETA15-MATERIAL-LIBRARY.md').read_text()
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        self.assertIn('docs/BETA15-MATERIAL-LIBRARY.md', readme)
        self.assertIn('https://github.com/$REPOSITORY/blob/$BUILD_SHA/docs/BETA15-MATERIAL-LIBRARY.md', publish)
        self.assertIn('docs/BETA21-CHANGES.md', publish)
        self.assertIn('Scope and evidence limits:', publish)
        for token in ('manifest 元数据', 'thumbnail.png', '30 MiB', 'NSFileCoordinator',
                      'loadDataRepresentation', '同一 `ICDecorationsMutex`',
                      'CFPreferences 事务', '不自动选择', 'fail-closed'):
            self.assertIn(token, doc)
        self.assertIn('不代表设备上已证明零卡顿或零闪现', readme)

    def test_beta20_assets_remain_exactly_five_and_postinst_has_fixed_hosts(self):
        build = (ROOT / '.github/workflows/build.yml').read_text()
        self.assertIn('runs-on: macos-15', build)
        self.assertIn("packages=()", build)
        self.assertIn('while IFS= read -r file; do packages+=("$file"); done < <(find packages -mindepth 1 -maxdepth 1 -type f -name \'*.deb\' -print)', build)
        self.assertIn('test "${#packages[@]}" -eq 1', build)
        build_triggers = build.split('permissions:', 1)[0]
        self.assertIn("branches: ['**']", build_triggers)
        self.assertNotIn('tags:', build_triggers)
        self.assertNotIn('  release:', build)
        self.assertNotIn('softprops/action-gh-release', build)
        self.assertNotIn('contents: write', build)
        self.assertIn('workflow_dispatch:', build_triggers)
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        self.assertIn('dispatch ref 与 build branch 均精确限制为 `fix/video-background-source-port`', (ROOT / 'README.md').read_text())
        self.assertIn('test "$GITHUB_REF" = refs/heads/fix/video-background-source-port', publish)
        expected = ('expected=(IslandCanvas-0.1.0-beta.23-rootless.deb '
                    'IslandCanvas-0.1.0-beta.23-roothide.deb '
                    'IslandCanvas-0.1.0-beta.23-source.zip BUILD-SOURCE.txt SHA256SUMS.txt)')
        self.assertIn(expected, publish)
        postinst = (ROOT / 'layout/DEBIAN/postinst').read_text()
        self.assertEqual([line for line in postinst.splitlines() if line.startswith('refresh_host ')],
                         ['refresh_host Preferences', 'refresh_host MediaRemoteUI', 'refresh_host SpringBoard'])
        self.assertEqual(postinst.count('"$killall_path" -TERM "$1"'), 1)
        self.assertEqual(postinst.count('IslandCanvas beta 23:'), 3)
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
