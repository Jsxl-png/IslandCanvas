#!/usr/bin/env python3
"""Compact artwork synchronization/heartbeat contracts; static, not UIKit execution."""
from pathlib import Path
import plistlib
import unittest

ROOT = Path(__file__).resolve().parents[1]
def text(path): return (ROOT / path).read_text()
def page(name): return plistlib.loads((ROOT / f'prefs/Resources/{name}.plist').read_bytes())

class CompactSyncHeartbeat(unittest.TestCase):
    def test_both_pages_expose_the_same_shared_switches(self):
        compact = {x['key']: x for x in page('Compact')['items'] if 'key' in x}
        album = {x['key']: x for x in page('AlbumStyle')['items'] if 'key' in x}
        for key, default in [('albumSyncPlayback', False), ('albumHeartbeatEnabled', False), ('albumHeartbeatSpeed', 1.0)]:
            with self.subTest(key=key):
                self.assertIn(key, compact); self.assertIn(key, album)
                self.assertEqual(compact[key]['default'], default)
                self.assertEqual(album[key]['default'], default)
                self.assertEqual(compact[key]['defaults'], 'com.jsxl.islandcanvas.decorations')
                self.assertEqual(album[key]['defaults'], 'com.jsxl.islandcanvas.decorations')
                self.assertEqual(compact[key]['get'], album[key]['get'])
                self.assertEqual(compact[key]['set'], album[key]['set'])
        self.assertEqual((compact['albumHeartbeatSpeed']['min'], compact['albumHeartbeatSpeed']['max']), (.1, 3.0))
        self.assertEqual((album['albumHeartbeatSpeed']['min'], album['albumHeartbeatSpeed']['max']), (.1, 3.0))

    def test_compact_controller_reads_and_writes_one_decoration_store_value(self):
        source = text('prefs/ICRootListController.m')
        for key in ('albumSyncPlayback', 'albumHeartbeatEnabled', 'albumHeartbeatSpeed'):
            self.assertIn('@"' + key + '"', source)
        self.assertIn('return ICReadDecorations()[key]', source)
        self.assertIn('ICWriteDecorations(@{key:value}', source)

    def test_right_artwork_uses_common_clock_only_when_enabled(self):
        shared = text('Shared/ICShared.m')
        media = text('Shared/ICDecorationMedia.m')
        tweak = text('src/Tweak.m')
        self.assertIn('view.synchronizedPlayback = [ICSettings[@"albumSyncPlayback"] boolValue]', tweak)
        self.assertIn('if (self.synchronizedPlayback)', shared)
        self.assertIn('fmod(elapsed * self.speed, gif.duration)', shared)
        self.assertIn('ICDecorationSynchronizedPlaybackEpoch()', shared)
        self.assertIn('else if (self.lastTimestamp > 0)', shared)
        self.assertIn('return 1.0;', media)
        self.assertIn('CACurrentMediaTime()', media)
        self.assertNotIn('static CFTimeInterval epoch;', media)

    def test_left_album_follows_right_speed_and_exact_shared_epoch(self):
        bridge = text('src/ICDecorationBridge.m')
        album = text('src/ICAlbumDecorations.m')
        self.assertIn('effectiveConfig[@"albumSyncPlaybackSpeed"]', bridge)
        self.assertIn('compactSettings[@"speed"]', bridge)
        self.assertIn('speedStable', bridge); self.assertIn('lockedSpeedStable', bridge)
        self.assertIn('BOOL syncPlayback = [config[state.expanded ? @"albumExpandedSyncPlayback" : @"albumSyncPlayback"] boolValue]', album)
        self.assertIn('[config[@"albumSyncPlaybackSpeed"] doubleValue]', album)
        self.assertIn('syncPlayback ? ICDecorationSynchronizedPlaybackEpoch()', album)
        self.assertIn('sameFrames = snapshot.frames == frames && snapshot.playback == playback && snapshot.synchronizedPlayback == syncPlayback', album)

    def test_heartbeat_is_compact_only_owned_and_restored(self):
        album = text('src/ICAlbumDecorations.m')
        self.assertIn('static NSString * const ICADHeartbeatKey', album)
        self.assertIn('applyHeartbeat:(BOOL)enabled speed:(double)speed', album)
        self.assertIn('albumHeartbeatEnabled', album); self.assertIn('albumHeartbeatSpeed', album)
        self.assertIn('[config[state.expanded ? @"albumExpandedHeartbeatEnabled" : @"albumHeartbeatEnabled"] boolValue]', album)
        self.assertIn('ICADAnimationOwnerKey', album)
        self.assertIn('[self restoreHeartbeat]', album)
        self.assertIn('self.heartbeatOpacity == base', album)
        self.assertIn('self.heartbeatOpacity = base', album)
        self.assertIn('animation.values = @[@(base), @(base * .18), @(base), @(base * .35), @(base)]', album)
        self.assertIn('self.heartbeatOpacity == base', album)
        self.assertIn('expandedAlbum ? @"albumExpandedHeartbeatEnabled"',
                      text('prefs/ICDecorationMaterialController.m'))

if __name__ == '__main__': unittest.main(verbosity=2)
