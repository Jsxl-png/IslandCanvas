#!/usr/bin/env python3
"""beta15 decorations UI contracts and deterministic queue model.

Run with python3 and python3 -O. unittest checks survive -O. The model explores
scheduling/failures; source assertions tie its invariants to Objective-C. It is
NOT execution of UIKit, CFPreferences, Darwin notifications, or the ObjC queue.
Strict arm64/arm64e production-object compilation is a separate check.
"""
import pathlib
import plistlib
import random
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
PREFS = (ROOT / 'prefs/ICDecorationsListController.m').read_text()
HEADER = (ROOT / 'prefs/ICDecorationsListController.h').read_text()
SCHEMA = (ROOT / 'Shared/ICDecorations.h').read_text()
PAGES = {name: plistlib.loads((ROOT / ('prefs/Resources/' + name + '.plist')).read_bytes())
         for name in ('RecordingStyle', 'RecordingRight', 'RecordingRightAnimation', 'RecordingRightPosition', 'AlbumStyle', 'ExpandedAlbumStyle')}
NUMBERS = dict(recordingPlaybackSpeed=(1,.25,4), recordingOpacity=(1,.25,1),
               albumPlaybackSpeed=(1,.25,4), albumOpacity=(1,0,1), rotationSpeed=(1, .25, 3), heartbeatSpeed=(1, .1, 3),
               shortcutScale=(1, .5, 5), shortcutOffset=(0, -5, 5),
               ccLeftScale=(1, .5, 5), ccRightScale=(1, .5, 5), ccOffset=(-1, -5, 5),
               albumSpeed=(.25, .1, 3), albumLeftScale=(1, .5, 1.5),
               albumRightScale=(1, .5, 1.5), albumLeftOffset=(0, -5, 5),
               albumExpandedSpeed=(.25, .1, 3), albumExpandedPlaybackSpeed=(1, .25, 4),
               albumExpandedOpacity=(1, 0, 1), albumExpandedScale=(1, .5, 5),
               albumExpandedRightScale=(1, .5, 5), albumExpandedHeartbeatSpeed=(1, .1, 3),
               albumSyncPlaybackSpeed=(1, .25, 4), albumHeartbeatSpeed=(1, .1, 3),
               albumExpandedOffsetX=(0, -5, 5), albumExpandedOffsetY=(0, -5, 5))
BOOLS = dict(enabled=False, recordingEnabled=False,
             recordingSyncCompactPlayback=False, recordingShortcutSyncMaterial=True, heartbeatEnabled=False,
             albumModuleEnabled=False, albumEnabled=False, albumReplacementEnabled=False, albumExpandedEnabled=False, independentSwitches=False,
             albumExpandedReplacementEnabled=True, albumExpandedSyncPlayback=False, albumExpandedHeartbeatEnabled=False, albumHideBackdrop=False,
             albumSyncPlayback=False, albumHeartbeatEnabled=False, albumCircle=True, albumRotation=True,
             albumExpandedCircle=False, albumExpandedRotation=False, albumExpandedHideBackdrop=False)
DIRECTIONS = dict(rotationDirection=1, albumRotationDirection=1, albumExpandedRotationDirection=1)
STOPS = (set(BOOLS) - {'recordingSyncCompactPlayback', 'independentSwitches', 'albumCircle', 'albumExpandedCircle'}) | set(DIRECTIONS) | {'albumExpandedOpacity', 'recordingRightEnabled', 'recordingRightHeartbeatEnabled'}
DEFAULTS = dict(BOOLS, **{k: v[0] for k, v in NUMBERS.items()}, **DIRECTIONS,
                recordingSelectedID='', albumSelectedID='', albumExpandedSelectedID='')


def method(name):
    implementations = PREFS.split('@implementation ICDecorationSliderCell', 1)[1]
    implementations = implementations.split('@implementation ICDecorationsListController', 1)
    source = implementations[0] if name in ('void)changed:', 'void)commit:') else implementations[1]
    return source.split('- (' + name, 1)[1].split('\n- (', 1)[0]


class Flow:
    """Small main/I/O event-loop model, deliberately independent of real storage."""
    def __init__(self, confirmed=True, visible_keys=None, source=None):
        self.source = dict(DEFAULTS if source is None else source)
        self.snapshot = dict(self.source if confirmed else DEFAULTS)
        self.confirmed = confirmed
        self.read_failed = False
        self.pending, self.stops = {}, {}
        self.operation = None
        self.refresh = False
        self.generation = 0
        self.needs_reload = False
        self.visible_keys = set(DEFAULTS) if visible_keys is None else set(visible_keys)
        self.tracking = False
        self.visible = True
        self.errors, self.writes = [], []
        self.reloads = 0
        self.reads = 0

    def edit(self, key, value):
        if self.confirmed and not self.read_failed and not self.errors and self.snapshot[key] == value:
            self.reload_if_idle()
            return
        self.snapshot[key] = value
        self.errors.clear()
        self.pending[key] = value
        if key in STOPS and value == 0:
            self.stops[key] = value
        self.generation += 1

    def request_refresh(self):
        self.generation += 1
        self.refresh = True

    def drain(self):
        if self.operation is not None:
            return
        if self.pending or self.stops:
            candidate, self.stops = self.stops, {}
            for key in list(self.pending):
                value = self.pending[key]
                if key in candidate and candidate[key] != value:
                    continue
                candidate[key] = value
                del self.pending[key]
            self.operation = ('write', candidate, self.generation)
            self.refresh = False
        elif self.refresh:
            self.refresh = False
            self.operation = ('read', self.generation, dict(self.source))
            self.reads += 1
        else:
            self.reload_if_idle()

    def accept(self, snapshot):
        self.confirmed = snapshot is not None
        self.read_failed = snapshot is None
        display = dict(DEFAULTS if snapshot is None else snapshot)
        display.update(self.pending)
        if any(self.snapshot[key] != display[key] for key in self.visible_keys):
            self.needs_reload = True
        self.snapshot = display

    def complete(self, save_ok=True, read_ok=True):
        operation, self.operation = self.operation, None
        if operation[0] == 'write':
            candidate = operation[1]
            changes = {k: v for k, v in candidate.items() if not read_ok or self.source[k] != v}
            if save_ok and changes:
                self.source.update(changes)
                self.writes.append(dict(changes))
            if not save_ok or not read_ok:
                for key, value in candidate.items():
                    if key in STOPS and value == 0 and self.pending.get(key, 0) != 0:
                        del self.pending[key]
            if not save_ok or not read_ok or not self.refresh or operation[2] == self.generation:
                self.accept(dict(self.source) if read_ok else None)
            if not save_ok or not read_ok:
                self.errors.append('save/read failed')
        elif operation[1] == self.generation and not self.pending and not self.stops:
            self.accept(operation[2] if read_ok else None)
        self.drain()

    def reload_if_idle(self):
        if self.needs_reload and self.visible and not self.tracking and not self.pending and not self.stops and not self.operation:
            self.needs_reload = False
            self.reloads += 1

    def settle(self):
        self.drain()
        for _ in range(100):
            if self.operation is None:
                return
            self.complete()
        raise RuntimeError('unexpected unbounded drain')


class UIResourceContracts(unittest.TestCase):
    def test_no_background_page_and_original_navigation(self):
        # Clarification: compact parameters belong to the main agent's separate
        # “缩小态独立设置” / “启用缩小态替换”; not recording/album layout.
        self.assertFalse((ROOT / 'prefs/Resources/BackgroundStyle.plist').exists())
        self.assertNotIn('ICBackgroundStyleListController', PREFS + HEADER)
        for page in PAGES.values():
            self.assertFalse(any(i.get('detail') == 'ICBackgroundStyleListController' for i in page['items']))
        links = {i['detail'] for i in plistlib.loads((ROOT/'prefs/Resources/Root.plist').read_bytes())['items'] if i.get('cell') == 'PSLinkCell'}
        self.assertEqual(links, {'ICRecordingStyleListController', 'ICRecordingRightListController', 'ICAlbumStyleListController', 'ICExpandedAlbumStyleListController', 'ICCompactListController', 'ICExpandedListController', 'ICExpandedRightListController', 'ICVideoBackgroundListController', 'ICNotificationFlightListController'})

    def test_all_original_keys_exactly_once_and_schema_unchanged(self):
        items = [i for name, page in PAGES.items() if not name.startswith('RecordingRight') for i in page['items'] if 'key' in i]
        self.assertEqual(len(items), len(set(i['key'] for i in items)))
        keyed = {i['key']: i for i in items}
        right_items = [i for name, page in PAGES.items() if name.startswith('RecordingRight') for i in page['items'] if 'key' in i]
        self.assertTrue(right_items)
        self.assertTrue(all(i['defaults'] == 'com.jsxl.islandcanvas.recordingright' for i in right_items))
        public_numbers = set(NUMBERS) - {'albumSyncPlaybackSpeed'}
        self.assertEqual(set(keyed), (set(BOOLS) - {'enabled', 'independentSwitches'}) | public_numbers | set(DIRECTIONS))
        self.assertTrue(all(item['defaults'] == 'com.jsxl.islandcanvas.decorations' for item in keyed.values()))
        for key, item in keyed.items():
            self.assertEqual(item['get'], 'readPreferenceValue:')
            self.assertEqual(item['set'], 'setPreferenceValue:specifier:')
            self.assertEqual(item['default'], DEFAULTS[key])
        for key, (default, low, high) in NUMBERS.items():
            if key == 'albumSyncPlaybackSpeed': continue
            self.assertEqual((keyed[key]['default'], keyed[key]['min'], keyed[key]['max']), (default, low, high))
            self.assertEqual(keyed[key]['cellClass'], 'ICDecorationSliderCell')
            self.assertEqual(keyed[key]['height'], 100)
        numbers = re.findall(r'X\((\w+), ([\d.-]+), ([\d.-]+), ([\d.-]+)\)', SCHEMA)
        self.assertEqual({k: tuple(map(float, v)) for k, *v in numbers}, NUMBERS)
        self.assertNotIn('backgroundScale', SCHEMA)

    def test_context_groups_and_no_auto_enable_or_migration(self):
        recording = {i['key'] for i in PAGES['RecordingStyle']['items'] if 'key' in i}
        album = {i['key'] for i in PAGES['AlbumStyle']['items'] if 'key' in i}
        self.assertEqual(recording, {'recordingPlaybackSpeed', 'recordingOpacity', 'recordingEnabled', 'recordingSyncCompactPlayback', 'recordingShortcutSyncMaterial', 'heartbeatEnabled', 'rotationDirection',
                                    'rotationSpeed', 'heartbeatSpeed', 'shortcutScale', 'shortcutOffset',
                                    'ccLeftScale', 'ccRightScale', 'ccOffset'})
        self.assertEqual(album, {'albumPlaybackSpeed', 'albumOpacity', 'albumHideBackdrop', 'albumModuleEnabled', 'albumEnabled', 'albumReplacementEnabled', 'albumCircle', 'albumRotation',
                                'albumRotationDirection', 'albumSpeed', 'albumLeftScale', 'albumRightScale', 'albumLeftOffset',
                                'albumSyncPlayback', 'albumHeartbeatEnabled', 'albumHeartbeatSpeed'})
        self.assertTrue(recording.isdisjoint(album))
        expanded_album = {i['key'] for i in PAGES['ExpandedAlbumStyle']['items'] if 'key' in i}
        self.assertEqual(expanded_album, {'albumExpandedEnabled', 'albumExpandedReplacementEnabled',
            'albumExpandedSyncPlayback', 'albumExpandedRightScale', 'albumExpandedHeartbeatEnabled', 'albumExpandedHeartbeatSpeed', 'albumExpandedCircle', 'albumExpandedRotation',
            'albumExpandedRotationDirection', 'albumExpandedSpeed', 'albumExpandedPlaybackSpeed',
            'albumExpandedOpacity', 'albumExpandedScale', 'albumExpandedOffsetX', 'albumExpandedOffsetY',
            'albumExpandedHideBackdrop'})
        self.assertTrue(album.isdisjoint(expanded_album))
        for name, expected in [('RecordingStyle', {'快捷入口样式', '控制中心样式'}), ('AlbumStyle', {'专辑布局'}),
                               ('ExpandedAlbumStyle', {'展开态专辑独立样式'})]:
            groups = {i['label'] for i in PAGES[name]['items'] if i['cell'] == 'PSGroupCell'}
            self.assertTrue(expected.issubset(groups))
        for forbidden in ('ICReadSettings(', 'ICWriteSettings(', 'NSUserDefaults', 'CFPreferencesSet', 'notify_post('):
            self.assertNotIn(forbidden, PREFS)


class ProductionFlowContracts(unittest.TestCase):
    def test_slider_existing_touchup_no_extra_debounce(self):
        root = (ROOT / 'prefs/ICRootListController.m').read_text()
        self.assertIn('UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel', root)
        changed = method('void)changed:')
        self.assertIn('if (!slider.tracking) [self commit:slider]', changed)
        commit = method('void)commit:')
        self.assertIn('doubleValue', commit)
        self.assertIn('round(slider.value * 100.0) / 100.0', commit)
        self.assertIn('setPreferenceValue:@(value)', commit)
        for forbidden in ('dispatch_after', 'NSTimer', 'performSelector:', 'dispatch_sync'):
            self.assertNotIn(forbidden, PREFS)

    def test_io_is_bounded_coalesced_and_noop_filtered(self):
        setter = method('void)setPreferenceValue:')
        self.assertNotIn('dispatch_async(ICDecorationPreferencesQueue()', setter)
        self.assertIn('self.pendingDecorationPatch[key] = normalizedValue', setter)
        self.assertIn('self.pendingDecorationStops[key] = normalizedValue', setter)
        self.assertIn('self.confirmedDecorationSnapshot && !self.sourceReadFailed', setter)
        self.assertIn('[self.decorationSnapshot[key] isEqual:normalizedValue]', setter)
        drain = method('void)drainDecorationIO')
        self.assertIn('if (self.decorationWriteInFlight || self.decorationReadInFlight) return', drain)
        self.assertIn('candidate[key] && ![candidate[key] isEqual:value]', drain)
        self.assertIn('[current[key] isEqual:candidate[key]]', drain)
        self.assertIn('BOOL saved = !patch.count || ICWriteDecorationPage(ICDecorationPageUsesRightStore(self.pageName), patch, &error)', drain)
        self.assertIn('if (self.decorationDrainScheduled) return', method('void)scheduleDecorationIO'))
        self.assertEqual(PREFS.count('dispatch_async(ICDecorationPreferencesQueue()'), 2)

    def test_generation_overlay_and_changed_only_reload(self):
        drain = method('void)drainDecorationIO')
        self.assertIn('generation != strongSelf.refreshGeneration || strongSelf.pendingWrites', drain)
        self.assertIn('++self.refreshGeneration', method('void)setPreferenceValue:'))
        self.assertIn('++self.refreshGeneration', method('void)refreshDecorationSnapshot'))
        accept = method('void)acceptDecorationSnapshot:')
        self.assertIn('[display addEntriesFromDictionary:self.pendingDecorationPatch ?: @{}]', accept)
        self.assertIn('for (PSSpecifier *specifier in self.specifiers)', accept)
        self.assertIn('self.decorationSnapshot[key] isEqual:display[key]', accept)
        reload = method('void)reloadDecorationsWhenIdle')
        self.assertIn('!self.decorationNeedsReload', reload)
        self.assertIn('[self hasTrackingSlider]', reload)
        self.assertIn('self.pendingWrites', reload)
        self.assertNotIn('ICReadDecorations', method('id)readPreferenceValue:'))

    def test_leave_lifetime_error_and_failed_stop_contract(self):
        self.assertIn('[self flushDecorationEdits]', method('void)viewWillDisappear:'))
        self.assertIn('UIApplicationWillResignActiveNotification', PREFS)
        self.assertIn('sendActionsForControlEvents:UIControlEventTouchUpInside', method('void)flushDecorationEdits'))
        drain = method('void)drainDecorationIO')
        self.assertNotIn('weakSelf', drain)
        self.assertIn('if (!saved || !snapshot)', drain)
        self.assertIn('pendingValue && !ICDecorationIsStopCommand(key, pendingValue)', drain)
        self.assertIn('self.pendingDecorationError = message', method('void)showDecorationError:'))
        self.assertIn('navigation.topViewController ?: self', method('void)presentPendingDecorationError'))
        self.assertIn('animateAlongsideTransition:nil completion:', method('void)showDecorationError:'))
        keys = PREFS.split('static BOOL ICDecorationIsStopCommand', 1)[1].split('\n}', 1)[0]
        self.assertEqual(set(re.findall(r'@"(\w+)"', keys)), STOPS)


class FlowModelTests(unittest.TestCase):
    def test_equal_events_never_write_notify_or_reload(self):
        f = Flow()
        for _ in range(3000):
            f.edit('albumSpeed', .25)
            f.request_refresh()
        f.settle()
        self.assertEqual((len(f.writes), f.reloads), (0, 0))
        self.assertEqual(f.reads, 1)

    def test_same_turn_different_keys_merge_and_same_key_latest(self):
        f = Flow()
        for n in range(5000):
            f.edit('shortcutScale', 1 + n / 5000)
            f.edit('albumSpeed', .5)
            f.edit('ccOffset', -2)
        self.assertEqual(len(f.pending), 3)
        f.settle()
        self.assertEqual(len(f.writes), 1)
        self.assertEqual(f.writes[0], {'shortcutScale': 1 + 4999 / 5000, 'albumSpeed': .5, 'ccOffset': -2})
        self.assertEqual(f.reloads, 0)

    def test_inflight_has_only_one_pending_latest_patch(self):
        f = Flow()
        f.edit('albumSpeed', .5)
        f.drain()
        for n in range(10000):
            f.edit('albumSpeed', 1 + n / 10000)
            f.edit('ccOffset', -2)
        self.assertEqual(f.operation[0], 'write')
        self.assertEqual(len(f.pending), 2)
        f.settle()
        self.assertEqual(len(f.writes), 2)
        self.assertEqual(f.source['albumSpeed'], 1 + 9999 / 10000)
        self.assertEqual(f.source['ccOffset'], -2)

    def test_preflight_source_equal_does_not_notify(self):
        f = Flow()
        f.edit('ccOffset', -3)
        f.source['ccOffset'] = -3  # Another pane saved before dispatch.
        f.settle()
        self.assertEqual(f.writes, [])

    def test_close_fence_before_reenable_even_during_write(self):
        f = Flow()
        f.source['albumRotation'] = True
        f.edit('albumSpeed', .7)
        f.drain()
        f.edit('albumRotation', False)
        f.edit('albumRotation', True)
        f.complete()
        self.assertEqual(f.operation[1]['albumRotation'], False)
        f.complete()
        self.assertEqual(f.operation[1]['albumRotation'], True)
        f.complete()
        self.assertEqual([p['albumRotation'] for p in f.writes if 'albumRotation' in p], [False, True])

    def test_direction_zero_stop_fence_and_latest_off(self):
        f = Flow()
        f.edit('rotationDirection', 0)
        f.edit('rotationDirection', -1)
        f.edit('recordingEnabled', True)
        f.edit('recordingEnabled', False)
        f.settle()
        self.assertEqual([p['rotationDirection'] for p in f.writes if 'rotationDirection' in p], [0, -1])
        self.assertFalse(f.source['recordingEnabled'])
        self.assertFalse(f.pending)

    def test_stale_read_does_not_overwrite_new_edit(self):
        f = Flow()
        f.request_refresh()
        f.drain()
        f.edit('albumSpeed', .9)
        f.complete()
        self.assertEqual(f.snapshot['albumSpeed'], .9)
        f.settle()
        self.assertEqual(f.source['albumSpeed'], .9)

    def test_new_source_notification_invalidates_inflight_read(self):
        f = Flow()
        f.source['albumSpeed'] = 1.5
        f.request_refresh()
        f.drain()
        f.source['albumSpeed'] = 2.5
        f.request_refresh()
        f.complete()
        self.assertEqual(f.snapshot['albumSpeed'], .25)  # Old 1.5 was not presented.
        f.settle()
        self.assertEqual(f.snapshot['albumSpeed'], 2.5)
        self.assertEqual(f.reloads, 1)

    def test_notification_during_write_defers_to_fresh_read(self):
        f = Flow()
        f.edit('albumSpeed', 1.2)
        f.drain()
        f.request_refresh()
        f.complete()
        self.assertEqual(f.snapshot['albumSpeed'], 1.2)
        self.assertEqual(f.operation[0], 'read')
        f.settle()
        self.assertEqual(f.source['albumSpeed'], 1.2)
        self.assertEqual(f.reloads, 0)

    def test_old_write_completion_overlays_new_intent(self):
        f = Flow()
        f.edit('albumSpeed', .8)
        f.drain()
        f.edit('albumSpeed', 1.9)
        f.edit('ccOffset', -4)
        f.complete()
        self.assertEqual((f.snapshot['albumSpeed'], f.snapshot['ccOffset']), (1.9, -4))
        self.assertEqual(f.reloads, 0)
        f.settle()
        self.assertEqual(f.source['albumSpeed'], 1.9)

    def test_refresh_storm_is_single_pending_bit(self):
        f = Flow()
        f.request_refresh()
        f.drain()
        for _ in range(5000):
            f.request_refresh()
            f.drain()
        f.settle()
        self.assertEqual(f.reads, 2)
        self.assertEqual(f.reloads, 0)

    def test_foreign_key_change_does_not_rebuild_current_page(self):
        f = Flow(visible_keys={'albumSpeed', 'albumRotation'})
        f.source['shortcutScale'] = 2
        f.request_refresh()
        f.settle()
        self.assertEqual(f.reloads, 0)
        self.assertEqual(f.snapshot['shortcutScale'], 2)
        f.source['albumSpeed'] = 2
        f.request_refresh()
        f.settle()
        self.assertEqual(f.reloads, 1)

    def test_tracking_defers_reload_until_final_commit(self):
        f = Flow()
        f.tracking = True
        f.source['albumSpeed'] = 2
        f.request_refresh()
        f.settle()
        self.assertEqual(f.reloads, 0)
        f.tracking = False
        f.edit('albumSpeed', 2)
        self.assertEqual(f.reloads, 1)

    def test_leave_flush_preserves_final_command_and_error(self):
        f = Flow()
        f.edit('albumSpeed', .5)
        f.drain()
        f.edit('albumRotation', False)
        f.visible = False
        f.settle()
        self.assertFalse(f.source['albumRotation'])
        g = Flow()
        g.edit('recordingEnabled', True)
        g.drain()
        g.visible = False
        g.complete(save_ok=False)
        self.assertTrue(g.errors)
        self.assertFalse(g.snapshot['recordingEnabled'])
        self.assertEqual(g.reloads, 0)
        self.assertIsNone(g.operation)  # No automatic retry loop.

    def test_failed_stop_cannot_replay_queued_enable(self):
        f = Flow()
        f.edit('albumRotation', False)
        f.drain()
        f.edit('albumRotation', True)
        f.complete(save_ok=False)
        self.assertTrue(f.errors)
        self.assertIsNone(f.operation)
        self.assertEqual(f.writes, [])
        self.assertNotIn('albumRotation', f.pending)

    def test_newer_explicit_stop_survives_failed_batch(self):
        f = Flow()
        f.edit('albumRotation', False)
        f.drain()
        f.edit('albumRotation', True)
        f.edit('albumRotation', False)
        f.complete(save_ok=False)
        self.assertEqual(f.operation[1]['albumRotation'], False)
        f.settle()
        self.assertFalse(f.source['albumRotation'])

    def test_failed_read_restores_defaults_not_optimistic_enable(self):
        f = Flow()
        f.edit('albumEnabled', True)
        f.drain()
        f.complete(save_ok=False, read_ok=False)
        self.assertTrue(f.errors)
        self.assertFalse(f.snapshot['albumEnabled'])
        f.edit('albumEnabled', False)  # Explicit retry must not be treated as equal.
        self.assertIn('albumEnabled', f.pending)

    def test_first_off_before_read_must_not_be_deduplicated(self):
        source = dict(DEFAULTS, recordingEnabled=True)
        f = Flow(confirmed=False, source=source)
        f.edit('recordingEnabled', False)
        self.assertIn('recordingEnabled', f.pending)
        f.settle()
        self.assertFalse(f.source['recordingEnabled'])

    def test_random_numeric_stream_latest_final_and_bounded(self):
        rng = random.Random(15)
        for _ in range(30):
            f = Flow()
            expected = dict(DEFAULTS)
            for _ in range(250):
                key = rng.choice(list(NUMBERS))
                _, low, high = NUMBERS[key]
                value = round(rng.uniform(low, high), 2)
                expected[key] = value
                f.edit(key, value)
                if rng.random() < .12:
                    f.drain()
                if f.operation is not None and rng.random() < .1:
                    f.complete()
                self.assertLessEqual(len(f.pending), len(DEFAULTS))
                self.assertLessEqual(len(f.stops), len(STOPS))
            f.settle()
            self.assertEqual(f.source, expected)


if __name__ == '__main__':
    unittest.main(verbosity=2)
