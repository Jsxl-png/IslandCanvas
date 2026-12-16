#!/usr/bin/env python3
"""beta16 removal contracts: active source graph/UI and real staging cleanup.

No package build, Objective-C execution, UIKit or device access. The archived
expanded algorithms keep their existing tests; saved settings remain intact.
"""
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


def text(path):
    return (ROOT / path).read_text()


def sources(makefile, target):
    document = text(makefile).replace('\\\n', ' ')
    matches = re.findall(r'^' + re.escape(target) + r'_FILES\s*[:+?]?=\s*([^\n#]*)',
                         document, re.M)
    if len(matches) != 1:
        raise ValueError('Expected exactly one explicit source list: ' + target)
    return {(ROOT / makefile).parent.joinpath(p).resolve()
            for p in matches[0].split()}


def source_graph(files):
    """Follow all local quoted includes/imports, including included .m files."""
    visited = set()
    pending = list(files)
    while pending:
        path = pending.pop()
        if path in visited:
            continue
        visited.add(path)
        document = path.read_text()
        for name in re.findall(r'^\s*#\s*(?:import|include)\s*"([^"]+)"', document, re.M):
            dependency = (path.parent / name).resolve()
            if dependency.is_file() and dependency.is_relative_to(ROOT):
                pending.append(dependency)
    return visited


class ExpandedRemoval(unittest.TestCase):
    def test_retired_runtime_and_bridge_are_not_in_active_source_graph(self):
        graph = source_graph(sources('Makefile', 'IslandCanvas'))
        for name in ('ICExpandedRuntime.m', 'ICExpandedBridge.m', 'ICExpandedBridge.h'):
            self.assertNotIn(ROOT / 'src' / name, graph)
        active = '\n'.join(path.read_text() for path in graph)
        self.assertNotRegex(active, r'\b(?:ICExpandedBridgeStart|ICExpandedInitialize|'
                            r'ICExpandedRequestMirror(?:WithStatus)?|ICExpandedReadMirror(?:WithStatus)?|'
                            r'ICExpandedWriteRuntimeStatus|ICExpandedBridgeChangedNotification|'
                            r'ICExpandedState|ICExpandedMediaView)\b')
        # No constructor/bridge remains to honor even a saved expandedEnabled=true.
        for name in ('ICExpandedRuntime.m', 'ICExpandedBridge.m'):
            self.assertTrue((ROOT / 'src' / name).is_file())

    def test_compact_recording_and_album_sources_are_still_built(self):
        runtime = sources('Makefile', 'IslandCanvas')
        for name in ('src/Tweak.m', 'src/ICDecorationBridge.m', 'src/ICRecordingDecorations.m',
                     'src/ICAlbumDecorations.m', 'Shared/ICShared.m',
                     'Shared/ICDecorations.m', 'Shared/ICDecorationMedia.m'):
            self.assertIn(ROOT / name, runtime)
        # This is album's independent expanded LEFT artwork, not the retired wave.
        album = text('src/ICAlbumDecorations.m')
        self.assertIn('albumExpandedEnabled', album)
        self.assertIn('ICUseExpandedRemoteStore()', album)
        page = plistlib.loads((ROOT / 'prefs/Resources/AlbumStyle.plist').read_bytes())
        self.assertTrue(any(item.get('key') == 'albumExpandedEnabled' for item in page['items']))

    def test_retired_preferences_class_is_not_compiled_or_locally_imported(self):
        graph = source_graph(sources('prefs/Makefile', 'IslandCanvasPrefs'))
        self.assertNotIn(ROOT / 'prefs/ICExpandedListController.m', graph)
        self.assertNotIn(ROOT / 'prefs/ICExpandedListController.h', graph)
        self.assertNotIn('ICExpandedListController', '\n'.join(p.read_text() for p in graph))
        for name in ('ICRootListController.m', 'ICLibraryController.m',
                     'ICDecorationsListController.m', 'ICDecorationMaterialController.m'):
            self.assertIn(ROOT / 'prefs' / name, graph)

    def test_home_row_and_orphan_group_are_gone(self):
        home = plistlib.loads((ROOT / 'prefs/Resources/Root.plist').read_bytes())
        links = [(i.get('detail'), i.get('label')) for i in home['items']
                 if i.get('cell') == 'PSLinkCell']
        self.assertEqual(links, [('ICCompactListController', '缩小态独立设置'),
                                 ('ICDecorationsListController', '录屏与专辑独立设置')])
        self.assertNotIn('展开态独立设置', str(home))
        self.assertNotIn('单独设置展开后的右侧动画。', str(home))
        for preview in (text('home-preview.html'),):
            self.assertNotIn('展开态独立设置', preview)
            self.assertNotIn('>展开态<', preview)

    def test_three_status_chips_use_the_correct_store_and_retain_album_toggle(self):
        home = text('prefs/ICHomeStatusCell.h')
        self.assertIn('@[@"缩小态",@"录屏点",@"专辑"]', home)
        self.assertNotIn('@"展开态"', home)
        self.assertNotIn('settings[@"expandedEnabled"]', home)
        self.assertIn('BOOL known=i==0 ? settings!=nil : d!=nil;', home)
        self.assertIn('settings[@"enabled"] ?: @NO', home)
        for key in ('recordingEnabled', 'albumEnabled', 'albumExpandedEnabled', 'albumReplacementEnabled'):
            self.assertIn('d[@"' + key + '"]', home)

    def test_real_after_stage_recipe_removes_only_expanded_resource_in_both_schemes(self):
        makefile = text('prefs/Makefile')
        hook = re.search(r'^after-IslandCanvasPrefs-stage::\n\t([^\n]+)', makefile, re.M)
        self.assertIsNotNone(hook)
        command = hook.group(1)
        self.assertEqual(command, 'rm -f "$(THEOS_STAGING_DIR)$(IslandCanvasPrefs_INSTALL_PATH)/'
                                  'IslandCanvasPrefs.bundle/Expanded.plist"')
        self.assertIn('IslandCanvasPrefs_INSTALL_PATH = /Library/PreferenceBundles', makefile)
        self.assertLess(makefile.index('include $(THEOS_MAKE_PATH)/bundle.mk'), hook.start())
        with tempfile.TemporaryDirectory(prefix='ic-expanded-removal-') as tmp:
            for scheme in ('rootless', 'roothide'):
                with self.subTest(scheme=scheme):
                    stage = Path(tmp) / (scheme + ' staging')
                    if scheme == 'rootless':
                        stage /= 'var/jb'
                    bundle = stage / 'Library/PreferenceBundles/IslandCanvasPrefs.bundle'
                    bundle.mkdir(parents=True)
                    old = bundle / 'Expanded.plist'
                    old.write_bytes((ROOT / 'prefs/Resources/Expanded.plist').read_bytes())
                    # Model an upgrade's existing user config separately from staging.
                    user = Path(tmp) / scheme / 'user/settings.plist'
                    user.parent.mkdir(parents=True)
                    user.write_bytes(plistlib.dumps({'expandedEnabled': True,
                                                    'expandedSelectedID': 'legacy-selection',
                                                    'enabled': True}, fmt=plistlib.FMT_BINARY))
                    keep = {user: user.read_bytes()}
                    for name in ('Root.plist', 'Compact.plist', 'Decorations.plist',
                                 'RecordingStyle.plist', 'AlbumStyle.plist', 'Info.plist'):
                        path = bundle / name
                        path.write_bytes((ROOT / 'prefs/Resources' / name).read_bytes())
                        keep[path] = path.read_bytes()
                    recipe = command.replace('$(THEOS_STAGING_DIR)', str(stage)).replace(
                        '$(IslandCanvasPrefs_INSTALL_PATH)', '/Library/PreferenceBundles')
                    for _ in range(2):  # Safe when stale resource exists or is already absent.
                        result = subprocess.run(['sh', '-eu', '-c', recipe], capture_output=True, text=True)
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertFalse(old.exists())
                        for path, data in keep.items():
                            self.assertEqual(path.read_bytes(), data)
                    self.assertIs(plistlib.loads(user.read_bytes())['expandedEnabled'], True)

    def test_package_checker_rejects_expanded_module_payload(self):
        checker = text('scripts/check-package.py')
        self.assertIn("not (bundle / 'Expanded.plist').exists()", checker)
        self.assertIn("b'ICExpandedListController' not in prefs.read_bytes()", checker)
        self.assertIn("marker not in binary", checker)
        self.assertIn('Retired expanded runtime remains in slice', checker)
        self.assertIn('ICExpandedBridgeStart', checker)


if __name__ == '__main__':
    unittest.main(verbosity=2)
