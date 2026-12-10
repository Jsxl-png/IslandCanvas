#!/usr/bin/env python3
"""IslandCanvas beta6: independent, deterministic playback/cache regressions.

StaticSourceContracts inspect the current src/Tweak.m as TEXT. They do not
compile or execute Objective-C, and passing them proves only the named source
contracts. Abstract*ModelTests execute an INDEPENDENT Python specification,
not UIKit, MediaRemote, AVFoundation or CA. No device, build, network,
repository writes or third-party packages are used.

Run both layers:  python3 -B scripts/test-playback-continuity.py
Optimized run:   python3 -O -B scripts/test-playback-continuity.py
Models alone:    python3 -B scripts/test-playback-continuity.py \
                    AbstractPlaybackModelTests AbstractWarmCacheModelTests \
                    AbstractHostCleanupModelTests

Times are monotonic seconds. A model retry wakes at the earliest legal .25s
boundary (runtime dispatch can wake later); cache timers represent logical TTL
expiry, not a claim that the runtime uses a dispatch timer. Negative callbacks
are tested with showWhenPaused OFF; negative/unknown notifications revoke even
with it ON. A negative callback is a terminal abstract rejection; the runtime
may instead retain the revoked probe until its other half arrives (these tests
do not require its exact counter/epoch or rejected-probe follow-up trace).
The force model covers a nonnegative pair or timeout and only minimum query
spacing, not the runtime heartbeat/backoff. Host retirement uses an explicit
Python lease and injected queue, not ARC or real main-thread execution.
Cache eligibility never supplies playback/display authorization. All checks
use unittest assertions, also in -O.
"""
import ast
from dataclasses import dataclass, field, replace
import heapq
import math
from pathlib import Path
import re
import unittest
import weakref

ROOT = Path(__file__).resolve().parents[1]


class Clock:
    def __init__(self):
        self.now = 0.0
        self.pending = []
        self.serial = 0

    def at(self, when, callback):
        self.serial += 1
        heapq.heappush(self.pending, (when, self.serial, callback))

    def advance(self, when):
        if when < self.now:
            raise ValueError('monotonic time cannot run backwards')
        while self.pending and self.pending[0][0] <= when:
            self.now, _, callback = heapq.heappop(self.pending)
            callback()
        self.now = when


@dataclass(frozen=True)
class Identity:
    owner: str = 'owner-A'
    host: str = 'host-A'
    container: str = 'container-A'
    window: str = 'window-A'
    asset: str = 'asset-A'
    mode: int = 0
    kind: str = 'native'


@dataclass(eq=False)
class Presentation:
    key: Identity = field(default_factory=Identity)
    ready: bool = True
    loaded_asset: object = None
    active: bool = False
    hidden: bool = True
    attached: bool = False
    content_visible: bool = False
    ready_handler: object = None
    records: dict = field(default_factory=dict)
    layers: dict = field(default_factory=lambda: {'waveform': False})
    loads: int = 0
    clears: int = 0

    @property
    def visible(self):
        media = (self.loaded_asset == self.key.asset and self.active and
                 not self.hidden and self.attached and self.ready and
                 self.content_visible)
        native = (bool(self.records) and all(self.layers[k] for k in self.records))
        return media and (self.key.kind != 'native' or native)

    def load(self):
        if self.loaded_asset != self.key.asset:
            self.loaded_asset = self.key.asset
            self.loads += 1

    def display(self):
        self.load()
        self.active, self.hidden, self.attached = True, False, True
        if self.ready and self.key.kind == 'native':
            for layer, hidden in self.layers.items():
                self.records.setdefault(layer, hidden)
                self.layers[layer] = True
        if not self.ready:
            for layer, was_hidden in self.records.items():
                self.layers[layer] = was_hidden
            self.records.clear()
        self.content_visible = self.ready

    def suspend(self):
        self.active, self.hidden, self.attached = False, True, False
        self.content_visible = False

    def restore(self):
        self.suspend()
        for layer, was_hidden in self.records.items():
            self.layers[layer] = was_hidden
        self.records.clear()

    def clear(self):
        self.restore()
        if self.loaded_asset is not None:
            self.clears += 1
        self.loaded_asset = None


class HostLease:
    """Abstract owner retirement; the parent can still retain media after this dies."""
    def __init__(self, media):
        self.media = media

    def retire(self, dispatch):
        media, snapshots = self.media, self.media.records.copy()
        self.media = None
        def cleanup():
            media.ready_handler = None
            media.suspend()
            media.clears += int(media.loaded_asset is not None)
            media.loaded_asset = None
            for layer, hidden in snapshots.items():
                media.layers[layer] = hidden
            media.records.clear()
        dispatch(cleanup)


@dataclass(frozen=True)
class Info:
    kind: str = 'audio'
    title: bool = True
    artist_or_album: bool = True
    rate: object = 1.0

    def possible_audio(self, keep_paused=False):
        if self.kind == 'video' or not self.title:
            return False
        if self.kind != 'audio' and not self.artist_or_album:
            return False
        if self.rate is not None:
            if not math.isfinite(self.rate) or self.rate < 0:
                return False
            if self.rate == 0 and not keep_paused:
                return False
        return True


@dataclass(eq=False)
class Probe:
    hard_epoch: int
    metadata_revision: int
    started_at: float
    info: object = None
    playing: bool = False
    info_done: bool = False
    playing_done: bool = False


class Playback:
    """Specification of bounded continuity and two-callback probe ownership."""
    def __init__(self, clock):
        self.clock = clock
        self.hard_epoch = self.revision = self.timer_token = 0
        self.sample_time = self.info = None
        self.playing = False
        self.keep_paused = False
        self.deadline = self.continuity = self.output = None
        self.probe = self.last_query = self.retry_at = None
        self.followup = False  # One freshness obligation, not a count of force calls.
        self.starts = []
        self.superseded = self.expirations = 0
        self.enabled, self.locked = True, False

    def allowed(self):
        if not self.enabled or self.locked or self.sample_time is None:
            return False
        if self.clock.now - self.sample_time > 7:
            return False
        if self.deadline is not None and self.clock.now >= self.deadline:
            return False
        return (self.info is not None and self.info.possible_audio(self.keep_paused)
                and (self.playing or self.keep_paused))

    def present(self, presentation):
        same = (self.continuity is not None and
                self.continuity[0] is presentation and presentation.visible and
                self.continuity[1] == presentation.key)
        if not self.allowed() or (self.deadline is not None and not same):
            presentation.restore()
            if self.output is presentation:
                self.output = None
            return False
        if self.output is not None and self.output is not presentation:
            self.output.restore()
        presentation.display()
        self.output = presentation
        return presentation.visible

    def ready_changed(self, presentation, ready):
        presentation.ready = ready
        if not (presentation.active and presentation.attached and not presentation.hidden):
            return False  # A cached decoder is not a selected/visible presentation.
        return self.present(presentation)

    def revoke(self):
        self.hard_epoch += 1
        self.timer_token += 1
        self.sample_time = self.info = self.deadline = self.continuity = None
        self.playing = False
        self.probe = None
        self.followup = False
        if self.output is not None:
            self.output.restore()
        self.output = None

    def event(self, kind, payload=None):
        positive = (type(payload) in (bool, int, float) and
                    math.isfinite(payload) and payload > 0)
        if kind == 'info' or (kind == 'playing' and positive and self.allowed()):
            self.revision += 1
            if self.allowed() and self.deadline is None:
                self.continuity = ((self.output, self.output.key)
                                   if self.output is not None and self.output.visible else None)
                self.deadline = min(self.sample_time + 7, self.clock.now + .75)
                self.timer_token += 1
                token = self.timer_token
                self.clock.at(self.deadline, lambda: self.expire(token))
        else:
            if kind == 'lock':
                self.locked = True
            self.revoke()
        self.poll(force=True)

    def expire(self, token):
        if token != self.timer_token or self.deadline is None:
            return
        if self.clock.now < self.deadline:
            return
        self.expirations += 1
        if self.output is not None:
            self.output.restore()
        self.output = None

    def poll(self, *, force=False):
        if not self.enabled or self.locked:
            return None
        if self.probe is not None:
            self.followup = self.followup or force
            return self.probe
        earliest = self.clock.now if self.last_query is None else self.last_query + .25
        if self.clock.now < earliest:
            if self.retry_at is None:
                self.retry_at = earliest
                def retry():
                    self.retry_at = None
                    self.poll(force=True)
                self.clock.at(earliest, retry)
            return None
        self.last_query = self.clock.now
        self.followup = False
        probe = Probe(self.hard_epoch, self.revision, self.clock.now)
        self.probe = probe
        self.starts.append(self.clock.now)
        self.clock.at(self.clock.now + 3, lambda: self.finish(probe, timeout=True))
        return probe

    def current(self, probe):
        return self.probe is probe and probe.hard_epoch == self.hard_epoch

    def info_result(self, probe, info):
        if not self.current(probe):
            return
        probe.info, probe.info_done = info, True
        if (probe.metadata_revision == self.revision and
                (info is None or not info.possible_audio(self.keep_paused))):
            self.revoke()  # Terminal abstract reject; do not await the other callback.
            return
        self.finish(probe)

    def playing_result(self, probe, playing):
        if not self.current(probe):
            return
        probe.playing, probe.playing_done = bool(playing), True
        if probe.metadata_revision == self.revision and not playing and not self.keep_paused:
            self.revoke()
            return
        self.finish(probe)

    def finish(self, probe, timeout=False):
        if not self.current(probe):
            return
        if not timeout and not (probe.info_done and probe.playing_done):
            return
        followup, self.followup = self.followup, False
        self.probe = None
        if timeout:
            self.revoke()
        elif probe.metadata_revision != self.revision:
            self.superseded += 1
            followup = True  # Revision retry and force owe one query, not two.
        else:
            self.info, self.playing, self.sample_time = probe.info, probe.playing, probe.started_at
            self.deadline = self.continuity = None
            self.timer_token += 1
        if followup:
            self.poll(force=True)


class WarmCache:
    """Single detached native decoder; no playback or display authority."""
    def __init__(self, clock):
        self.clock = clock
        self.owner = self.key = self.deadline = None
        self.token = self.reuses = self.evictions = 0
        self.enabled, self.locked, self.opacity = True, False, 1.0
        self.asset = 'asset-A'

    def purge(self):
        old = self.owner
        self.owner = self.key = self.deadline = None
        self.token += 1
        if old is not None:
            old.clear()
            self.evictions += 1

    def restore(self, presentation):
        presentation.restore()  # Restore every owned layer BEFORE putting media in the cache.
        eligible = (self.enabled and not self.locked and self.opacity > 0 and
                    presentation.key.kind == 'native' and presentation.key.mode != 2 and
                    presentation.loaded_asset is not None and presentation.loaded_asset == self.asset)
        if not eligible:
            if self.owner is presentation:
                self.purge()
            else:
                presentation.clear()
            return False
        if self.owner is presentation:
            if self.key == presentation.key and self.clock.now < self.deadline:
                return True  # No deadline/token reassignment on repeated restores.
            self.purge()
            return False
        self.purge()
        self.owner, self.key = presentation, presentation.key
        self.deadline = self.clock.now + 10
        token = self.token
        self.clock.at(self.deadline, lambda: self.expire(token))
        return True

    def expire(self, token):
        if token == self.token and self.owner is not None and self.clock.now >= self.deadline:
            self.purge()

    def select(self, presentation, legal=True):
        old = self.owner
        reuse = (old is presentation and legal and self.key == presentation.key and
                 self.enabled and not self.locked and self.opacity > 0 and
                 self.clock.now < self.deadline and old.loaded_asset == self.asset)
        self.owner = self.key = self.deadline = None
        self.token += 1  # A pending old expiry can no longer touch an active/new media item.
        if old is not None and not reuse:
            old.clear()
            self.evictions += 1
        if reuse:
            self.reuses += 1
        return reuse

    def configure(self, *, enabled=True, locked=False, opacity=1.0, asset='asset-A', memory=False):
        self.enabled, self.locked, self.opacity, self.asset = enabled, locked, opacity, asset
        if (not enabled or locked or opacity <= 0 or memory or
                (self.owner is not None and self.owner.loaded_asset != asset)):
            self.purge()


class AbstractPlaybackModelTests(unittest.TestCase):
    """ABSTRACT specification tests; not Objective-C/UIKit/MediaRemote execution."""
    def active(self, kind='native', ready=True):
        clock = Clock()
        model = Playback(clock)
        model.info, model.playing, model.sample_time = Info(), True, 0.0
        view = Presentation(replace(Identity(), kind=kind), ready=ready)
        self.assertEqual(model.present(view), ready)
        return clock, model, view

    def complete(self, model, probe=None):
        probe = model.probe if probe is None else probe
        self.assertIsNotNone(probe)
        model.info_result(probe, Info())
        model.playing_result(probe, True)

    def test_000_060_074_repeat_notifications_never_extend_deadline(self):
        for kind in ('info', 'playing'):
            with self.subTest(kind=kind):
                clock, model, view = self.active()
                tokens, probes = [], []
                for when in (0, .6, .74):
                    clock.advance(when)
                    model.event(kind, True)
                    self.assertAlmostEqual(model.deadline, .75)
                    self.assertEqual(model.sample_time, 0)
                    self.assertTrue(model.present(view))
                    tokens.append(model.timer_token)
                    probes.append(model.probe)
                self.assertEqual(len(set(tokens)), 1)
                self.assertTrue(all(probe is probes[0] for probe in probes))
                clock.advance(.75)
                self.assertFalse(model.allowed() or view.visible)

    def test_alternating_info_and_positive_playing_share_one_deadline(self):
        for output in ('native', 'float'):
            with self.subTest(output=output):
                clock, model, view = self.active(output)
                for when, kind in ((0, 'info'), (.2, 'playing'), (.4, 'info'),
                                   (.6, 'playing'), (.74, 'info')):
                    clock.advance(when)
                    model.event(kind, True)
                    self.assertEqual(model.hard_epoch, 0)
                    self.assertAlmostEqual(model.deadline, .75)
                    self.assertTrue(model.present(view))
                clock.advance(.75)
                self.assertFalse(view.visible)

    def test_sample_with_point_one_second_left_cannot_gain_point_seven_five(self):
        clock, model, view = self.active()
        clock.advance(6.9)
        model.event('info')
        self.assertAlmostEqual(model.deadline, 7)
        clock.advance(6.99)
        model.event('playing', True)
        self.assertAlmostEqual(model.deadline, 7)
        self.assertTrue(view.visible)
        clock.advance(7)
        self.assertFalse(model.allowed() or view.visible)

    def test_video_info_alone_revokes_early_without_playing_callback(self):
        clock, model, view = self.active()
        model.event('info')
        probe = model.probe
        clock.advance(.1)
        model.info_result(probe, Info(kind='video'))
        self.assertLess(clock.now, .75)
        self.assertFalse(model.allowed() or view.visible)
        self.assertIsNone(model.sample_time)
        model.playing_result(probe, True)
        self.assertFalse(model.allowed())

    def test_no_video_result_can_only_keep_old_output_until_point_seven_five(self):
        clock, model, view = self.active()
        model.event('info')  # The external item may now be video; no result has arrived.
        clock.advance(.749)
        self.assertTrue(view.visible)
        clock.advance(.75)
        self.assertFalse(model.allowed() or view.visible)
        self.assertIsNotNone(model.probe)  # Expiry does not authorize/cancel a new sample.

    def test_negative_info_results_cannot_reuse_old_audio_or_fallback(self):
        bad = (None, Info(title=False), Info(kind='unknown', artist_or_album=False),
               Info(rate=0), Info(rate=-1), Info(rate=math.nan), Info(rate=math.inf))
        for info in bad:
            with self.subTest(info=info):
                clock, model, view = self.active()
                model.event('info')
                probe = model.probe
                clock.advance(.05)
                model.info_result(probe, info)
                self.assertFalse(view.visible or model.allowed())
                self.assertFalse(model.present(Presentation(replace(Identity(), kind='float'))))
                model.playing_result(probe, True)
                self.assertIsNone(model.sample_time)

    def test_negative_playing_result_alone_revokes_before_info_callback(self):
        clock, model, view = self.active()
        model.event('info')
        probe = model.probe
        clock.advance(.05)
        model.playing_result(probe, False)
        self.assertFalse(view.visible or model.allowed())
        model.info_result(probe, Info())
        self.assertIsNone(model.sample_time)

    def test_negative_or_unknown_playing_payload_is_always_hard(self):
        for payload in (False, 0, -1, math.nan, math.inf, -math.inf, None, 'true', '1', {}, []):
            for keep_paused in (False, True):
                with self.subTest(payload=payload, keep_paused=keep_paused):
                    _, model, view = self.active()
                    model.keep_paused = keep_paused
                    model.event('playing', payload)
                    self.assertEqual(model.hard_epoch, 1)
                    self.assertIsNone(model.deadline)
                    self.assertIsNone(model.sample_time)
                    self.assertFalse(view.visible or model.allowed())

    def test_application_lock_and_interruption_hard_revoke_in_same_turn(self):
        for kind in ('application', 'lock', 'interruption'):
            with self.subTest(kind=kind):
                _, model, view = self.active()
                model.event('info')
                old, token = model.probe, model.timer_token
                model.event(kind)
                self.assertEqual(model.hard_epoch, 1)
                self.assertGreater(model.timer_token, token)
                self.assertFalse(model.current(old) or view.visible or model.allowed())
                self.assertIsNone(model.continuity)

    def test_positive_event_without_old_valid_sample_cannot_establish_output(self):
        model = Playback(Clock())
        model.event('playing', True)
        self.assertIsNone(model.sample_time)
        self.assertFalse(model.present(Presentation()))
        model.event('info')
        self.assertIsNone(model.deadline)
        self.assertFalse(model.allowed())

    def test_soft_change_does_not_cancel_inflight_or_change_hard_epoch(self):
        clock, model, _ = self.active()
        probe = model.poll()
        clock.advance(.1)
        model.event('info')
        model.event('playing', True)
        self.assertIs(model.probe, probe)
        self.assertEqual(model.hard_epoch, probe.hard_epoch)
        self.assertEqual(model.revision, probe.metadata_revision + 2)
        self.assertEqual(model.starts, [0])

    def test_soft_between_either_callback_discards_pair_and_coalesces_retry(self):
        for first in ('info', 'playing'):
            with self.subTest(first=first):
                clock, model, view = self.active()
                probe = model.poll()
                if first == 'info':
                    model.info_result(probe, Info())
                else:
                    model.playing_result(probe, True)
                clock.advance(.1)
                model.event('info')
                if first == 'info':
                    model.playing_result(probe, True)
                else:
                    model.info_result(probe, Info())
                self.assertEqual(model.superseded, 1)
                self.assertEqual(model.sample_time, 0)
                self.assertAlmostEqual(model.deadline, .85)
                self.assertIsNone(model.probe)
                for when in (.15, .2, .249):
                    clock.advance(when)
                    model.event('info')
                    self.assertEqual(model.starts, [0])
                clock.advance(.25)
                self.assertEqual(model.starts, [0, .25])
                self.assertEqual(model.probe.metadata_revision, model.revision)
                clock.advance(.26)
                self.complete(model)
                self.assertEqual(model.sample_time, .25)
                self.assertIsNone(model.deadline)
                self.assertTrue(model.present(view))
                self.assertTrue(all(b - a >= .25 for a, b in zip(model.starts, model.starts[1:])))

    def test_obsolete_pair_near_expiry_does_not_buy_a_fresh_sample(self):
        clock, model, view = self.active()
        model.event('info')
        probe = model.probe
        model.info_result(probe, Info())
        clock.advance(.6)
        model.event('playing', True)
        clock.advance(.74)
        model.playing_result(probe, True)
        self.assertEqual(model.superseded, 1)
        self.assertEqual(model.sample_time, 0)
        self.assertAlmostEqual(model.deadline, .75)
        self.assertIsNot(model.probe, probe)
        clock.advance(.75)
        self.assertFalse(view.visible)

    def test_probe_freshness_uses_started_at_not_callback_completion(self):
        clock, model, _ = self.active()
        clock.advance(1)
        model.event('info')
        probe = model.probe
        clock.advance(1.5)
        self.complete(model, probe)
        self.assertEqual(model.sample_time, 1)
        self.assertNotEqual(model.sample_time, clock.now)
        self.assertIsNone(model.deadline)

    def test_old_probe_callbacks_and_timeout_cannot_revive_or_erase_fresh_sample(self):
        clock, model, view = self.active()
        model.event('info')
        old = model.probe
        clock.advance(.05)
        model.event('application')
        self.assertFalse(view.visible)
        model.info_result(old, Info())
        model.playing_result(old, True)
        self.assertIsNone(model.sample_time)
        clock.advance(.25)
        fresh = model.probe
        self.assertIsNotNone(fresh)
        self.assertIsNot(fresh, old)
        self.complete(model, fresh)
        self.assertTrue(model.present(view))
        model.info_result(old, Info(kind='video'))
        model.playing_result(old, False)
        clock.advance(3.01)  # Old metadata deadline AND both completed-probe timeouts fire.
        self.assertEqual(model.sample_time, .25)
        self.assertTrue(view.visible and model.allowed())

    def test_old_expiry_token_cannot_clear_new_sample_or_new_dirty_window(self):
        clock, model, view = self.active()
        model.event('info')
        old_token = model.timer_token
        clock.advance(.1)
        self.complete(model)
        self.assertGreater(model.timer_token, old_token)
        clock.advance(.3)
        model.event('info')
        self.assertAlmostEqual(model.deadline, 1.05)
        clock.advance(.75)
        model.expire(old_token)
        self.assertTrue(view.visible and model.allowed())
        self.assertAlmostEqual(model.deadline, 1.05)
        clock.advance(1.05)
        self.assertFalse(view.visible or model.allowed())

    def test_soft_does_not_authorize_a_new_native_owner_or_new_float(self):
        for old_kind in ('native', 'float'):
            with self.subTest(old_kind=old_kind):
                _, model, old = self.active(old_kind)
                model.event('info')
                for key in (replace(Identity(), owner='owner-B'),
                            replace(Identity(), owner='float-B', kind='float'), old.key):
                    new = Presentation(key)
                    self.assertFalse(model.present(new))
                    self.assertIsNone(new.loaded_asset)
                    self.assertTrue(old.visible)

    def test_continuity_checks_host_container_window_asset_and_mode_identity(self):
        for attr, value in (('host', 'host-B'), ('container', 'container-B'),
                            ('window', 'window-B'), ('asset', 'asset-B'), ('mode', 1)):
            with self.subTest(attr=attr):
                _, model, view = self.active()
                model.event('info')
                view.key = replace(view.key, **{attr: value})
                self.assertFalse(model.present(view))
                self.assertFalse(view.visible)

    def test_same_owner_loading_at_soft_event_cannot_restore_from_ready_callback(self):
        clock, model, view = self.active(ready=False)
        self.assertFalse(view.visible)
        self.assertTrue(view.active and view.attached)
        model.event('info')
        self.assertIsNone(model.continuity)
        clock.advance(.1)
        self.assertFalse(model.ready_changed(view, True))
        self.assertFalse(view.visible)
        self.complete(model)
        self.assertTrue(model.present(view))  # A NEW complete sample may authorize it.

    def test_inactive_or_unready_previous_owner_cannot_be_reanimated_during_soft_window(self):
        for mutation in ('inactive', 'unready'):
            with self.subTest(mutation=mutation):
                _, model, view = self.active()
                model.event('info')
                if mutation == 'inactive':
                    view.restore()
                else:
                    self.assertFalse(model.ready_changed(view, False))
                self.assertFalse(model.ready_changed(view, True))
                self.assertFalse(model.present(view))
                self.assertFalse(view.visible or view.content_visible)
                self.assertEqual(view.records, {})

    def test_obsolete_negative_half_cannot_mutate_current_sample_and_retries(self):
        for result in ('video', 'paused'):
            with self.subTest(result=result):
                clock, model, view = self.active()
                probe = model.poll()
                clock.advance(.1)
                model.event('info')
                if result == 'video':
                    model.info_result(probe, Info(kind='video'))
                    model.playing_result(probe, True)
                else:
                    model.playing_result(probe, False)
                    model.info_result(probe, Info())
                self.assertEqual(model.hard_epoch, 0)
                self.assertEqual(model.sample_time, 0)
                self.assertEqual(model.superseded, 1)
                self.assertTrue(view.visible)
                clock.advance(.25)
                self.assertIsNotNone(model.probe)
                self.assertIsNot(model.probe, probe)

    def test_info_after_expiry_does_not_recapture_or_rearm_old_sample(self):
        clock, model, view = self.active()
        model.event('info')
        clock.advance(.8)
        token = model.timer_token
        model.event('info')
        self.assertEqual(model.timer_token, token)
        self.assertAlmostEqual(model.deadline, .75)
        self.assertFalse(model.present(view))

    def test_probe_timeout_is_hard_and_late_complete_pair_is_ignored(self):
        clock, model, view = self.active()
        probe = model.poll()
        clock.advance(3)
        self.assertEqual(model.hard_epoch, 1)
        self.complete(model, probe)
        self.assertIsNone(model.sample_time)
        self.assertFalse(view.visible or model.allowed())

    def test_probe_identity_and_epoch_are_both_required(self):
        _, model, _ = self.active()
        probe = model.poll()
        impostor = Probe(probe.hard_epoch, probe.metadata_revision, probe.started_at)
        model.info_result(impostor, Info(kind='video'))
        self.assertIs(model.probe, probe)
        model.hard_epoch += 1  # Even a retained pointer cannot cross a hard epoch.
        self.complete(model, probe)
        self.assertEqual(model.sample_time, 0)
        self.assertIs(model.probe, probe)

    def test_verified_paused_setting_does_not_soften_negative_notifications(self):
        _, model, view = self.active()
        model.keep_paused = True
        probe = model.poll()
        model.info_result(probe, Info(rate=0))
        model.playing_result(probe, False)
        self.assertTrue(model.allowed())
        model.event('playing', False)
        self.assertFalse(model.allowed() or view.visible)

    def test_inflight_force_merges_once_after_complete_without_revision_change(self):
        for force in (False, True):
            for order in ('info-first', 'playing-first'):
                for completed_at in (.1, .5):
                    with self.subTest(force=force, order=order, completed_at=completed_at):
                        clock, model, view = self.active()
                        old = model.poll()
                        for _ in range(5):
                            self.assertIs(model.poll(force=force), old)
                        results = [(model.info_result, Info()), (model.playing_result, True)]
                        if order == 'playing-first':
                            results.reverse()
                        results[0][0](old, results[0][1])
                        self.assertEqual(model.followup, force)  # A half-pair cannot consume it.
                        self.assertEqual(model.starts, [0])
                        self.assertEqual((model.hard_epoch, model.revision), (0, 0))
                        clock.advance(completed_at)
                        results[1][0](old, results[1][1])
                        self.assertFalse(model.followup)
                        if force:
                            if completed_at < .25:
                                self.assertIsNone(model.probe)
                                self.assertEqual(model.retry_at, .25)
                                clock.advance(.25)
                            self.assertIsNot(model.probe, old)
                            self.complete(model)
                        self.assertIsNone(model.probe)
                        clock.advance(4)  # Completed-probe timers must not start a retry chain.
                        self.assertEqual(model.starts, [0, max(.25, completed_at)] if force else [0])
                        self.assertTrue(model.present(view))

    def test_force_pending_is_consumed_after_timeout_without_reusing_old_sample(self):
        clock, model, view = self.active()
        old = model.poll()
        model.info_result(old, Info())  # The playing half never arrives.
        clock.advance(.1)
        for _ in range(5):
            self.assertIs(model.poll(force=True), old)
        self.assertEqual(model.starts, [0])
        clock.advance(3)
        fresh = model.probe
        self.assertIsNotNone(fresh)
        self.assertIsNot(fresh, old)
        self.assertEqual(model.starts, [0, 3])
        self.assertEqual(model.hard_epoch, 1)
        self.assertFalse(model.followup or model.allowed() or view.visible)
        self.assertIsNone(model.sample_time)
        self.complete(model, old)
        model.finish(old, timeout=True)
        self.assertIs(model.probe, fresh)
        self.assertIsNone(model.sample_time)
        self.complete(model, fresh)
        self.assertEqual(model.sample_time, 3)
        clock.advance(6.1)
        self.assertIsNone(model.probe)
        self.assertEqual(model.starts, [0, 3])
        self.assertTrue(model.present(view))

    def test_hard_invalidation_drops_force_and_stale_finish_cannot_consume_new_pending(self):
        for gate, value in (('locked', True), ('enabled', False)):
            with self.subTest(gate=gate):
                clock, model, view = self.active()
                old = model.poll()
                model.poll(force=True)
                clock.advance(.1)
                model.event('application')
                self.assertFalse(model.followup or view.visible)
                self.assertIsNone(model.probe)
                clock.advance(.25)
                fresh = model.probe
                self.assertIsNotNone(fresh)
                self.assertFalse(model.followup)
                model.poll(force=True)
                self.complete(model, old)
                model.finish(old, timeout=True)
                self.assertIs(model.probe, fresh)
                self.assertTrue(model.followup)
                setattr(model, gate, value)
                self.complete(model, fresh)
                clock.advance(4)
                self.assertIsNone(model.probe)
                self.assertFalse(model.followup or model.present(view))
                self.assertEqual(model.starts, [0, .25])


class AbstractWarmCacheModelTests(unittest.TestCase):
    """ABSTRACT cache lifecycle; not an AVFoundation decoder/resource measurement."""
    def warmed(self):
        clock = Clock()
        cache = WarmCache(clock)
        view = Presentation()
        view.layers['already-hidden'] = True
        view.display()
        self.assertTrue(view.visible)
        self.assertTrue(cache.restore(view))
        return clock, cache, view

    def test_suspension_is_inactive_hidden_detached_and_owns_no_hidden_records(self):
        _, cache, view = self.warmed()
        self.assertIs(cache.owner, view)
        self.assertFalse(view.active or view.attached or view.content_visible or view.visible)
        self.assertTrue(view.hidden)
        self.assertEqual(view.records, {})
        self.assertFalse(view.layers['waveform'])
        self.assertTrue(view.layers['already-hidden'])  # Preserve the original hidden bit.
        self.assertEqual(view.loaded_asset, 'asset-A')

    def test_ten_second_ttl_starts_at_first_suspend_and_never_extends(self):
        clock, cache, view = self.warmed()
        token = cache.token
        for when in (0, .6, .74, 5, 9.9, 9.999):
            clock.advance(when)
            self.assertTrue(cache.restore(view))
            self.assertEqual(cache.deadline, 10)
            self.assertEqual(cache.token, token)
            self.assertEqual(view.loads, 1)
        clock.advance(10)
        self.assertIsNone(cache.owner)
        self.assertIsNone(view.loaded_asset)
        self.assertFalse(cache.restore(view))
        self.assertEqual(view.clears, 1)

    def test_legal_activation_at_nine_point_nine_reuses_without_reloading(self):
        clock, cache, view = self.warmed()
        clock.advance(9.9)
        self.assertTrue(cache.select(view))
        view.display()
        self.assertEqual(cache.reuses, 1)
        self.assertEqual(view.loads, 1)
        self.assertIsNone(cache.owner)
        clock.advance(10)
        self.assertTrue(view.visible)
        self.assertEqual(view.clears, 0)

    def test_old_cache_expiry_cannot_destroy_new_media_after_legal_activation(self):
        clock, cache, view = self.warmed()
        old_token = cache.token
        clock.advance(9.9)
        self.assertTrue(cache.select(view))
        view.key = replace(view.key, asset='asset-B')
        cache.configure(asset='asset-B')
        view.display()
        clock.advance(10)
        cache.expire(old_token)
        self.assertTrue(view.visible)
        self.assertEqual(view.loaded_asset, 'asset-B')
        self.assertEqual(view.loads, 2)
        self.assertEqual(view.clears, 0)

    def test_real_activation_then_new_suspend_gets_new_ttl_not_old_timer(self):
        clock, cache, view = self.warmed()
        clock.advance(9.9)
        self.assertTrue(cache.select(view))
        view.display()
        clock.advance(9.95)
        self.assertTrue(cache.restore(view))
        self.assertAlmostEqual(cache.deadline, 19.95)
        clock.advance(10)
        self.assertIs(cache.owner, view)
        self.assertEqual(view.loaded_asset, 'asset-A')
        clock.advance(19.95)
        self.assertIsNone(cache.owner)
        self.assertIsNone(view.loaded_asset)

    def test_reuse_requires_legal_same_host_container_window_and_asset(self):
        for attr, value in (('host', 'host-B'), ('container', 'container-B'),
                            ('window', 'window-B'), ('asset', 'asset-B')):
            with self.subTest(attr=attr):
                _, cache, view = self.warmed()
                view.key = replace(view.key, **{attr: value})
                self.assertFalse(cache.select(view))
                self.assertIsNone(view.loaded_asset)
                self.assertIsNone(cache.owner)
        _, cache, view = self.warmed()
        self.assertFalse(cache.select(view, legal=False))
        self.assertIsNone(view.loaded_asset)

    def test_first_selection_of_other_owner_evicts_even_if_new_owner_is_loading(self):
        _, cache, old = self.warmed()
        new = Presentation(replace(Identity(), owner='owner-B', host='host-B'), ready=False)
        self.assertFalse(cache.select(new))
        self.assertIsNone(old.loaded_asset)
        self.assertEqual(old.records, {})
        new.display()
        self.assertFalse(new.visible)
        self.assertIsNone(cache.owner)
        self.assertEqual(sum(v.loaded_asset is not None for v in (old, new)), 1)

    def test_many_owners_remain_single_warm_slot_and_no_owned_hidden_records(self):
        clock, cache = Clock(), None
        cache = WarmCache(clock)
        owners = [Presentation(replace(Identity(), owner=str(i), host='host-' + str(i)))
                  for i in range(24)]
        for owner in owners:
            cache.select(owner)  # Evict at selection, not after the new decoder becomes ready.
            owner.display()
            self.assertLessEqual(sum(v.loaded_asset is not None for v in owners), 1)
            self.assertTrue(cache.restore(owner))
            self.assertIs(cache.owner, owner)
            self.assertEqual(sum(v.loaded_asset is not None for v in owners), 1)
            self.assertTrue(all(not v.records for v in owners))
            self.assertTrue(all(not v.active and not v.content_visible for v in owners))

    def test_disable_lock_transparency_asset_change_and_memory_warning_purge(self):
        for changes in ({'enabled': False}, {'locked': True}, {'opacity': 0},
                        {'asset': 'asset-B'}, {'memory': True}):
            with self.subTest(changes=changes):
                _, cache, view = self.warmed()
                cache.configure(**changes)
                self.assertIsNone(cache.owner)
                self.assertIsNone(view.loaded_asset)
                self.assertFalse(view.visible or view.active or view.attached)
                self.assertEqual(view.records, {})

    def test_float_or_forced_float_mode_cannot_be_native_warm_cache(self):
        for changes in ({'kind': 'float'}, {'mode': 2}):
            with self.subTest(changes=changes):
                cache = WarmCache(Clock())
                view = Presentation(replace(Identity(), **changes))
                view.display()
                self.assertFalse(cache.restore(view))
                self.assertIsNone(cache.owner)
                self.assertIsNone(view.loaded_asset)

    def test_cache_reuse_does_not_supply_playback_or_display_authorization(self):
        clock, cache, view = self.warmed()
        model = Playback(clock)  # No verified sample, but the cached asset is reusable.
        self.assertTrue(cache.select(view))
        self.assertFalse(model.present(view))
        self.assertFalse(view.visible or view.active or view.content_visible)
        self.assertEqual(view.records, {})

    def test_late_ready_callback_cannot_revive_an_inactive_cached_owner(self):
        clock, cache, view = self.warmed()
        model = Playback(clock)
        model.info, model.playing, model.sample_time = Info(), True, 0
        model.output = view  # Even a stale selected-owner reference gives no activation right.
        self.assertFalse(model.ready_changed(view, True))
        self.assertIs(cache.owner, view)
        self.assertFalse(view.active or view.attached or view.content_visible or view.visible)
        self.assertEqual(view.records, {})


class AbstractHostCleanupModelTests(unittest.TestCase):
    """Explicit lease retirement, not ARC, UIKit, threads or decoder execution."""
    def test_retirement_does_not_retain_owner_and_restores_only_after_media_stops(self):
        for on_main in (True, False):
            with self.subTest(on_main=on_main):
                view = Presentation()  # An ancestor may retain this independently of its owner.
                view.layers['already-hidden'] = True
                view.ready_handler = object()
                view.display()
                class RestoredLayers(dict):
                    def __setitem__(layers, key, value):
                        self.assertIsNone(view.ready_handler)
                        self.assertIsNone(view.loaded_asset)
                        self.assertFalse(view.active or view.content_visible or view.attached)
                        self.assertTrue(view.hidden)
                        super().__setitem__(key, value)
                view.layers = RestoredLayers(view.layers)
                owner, queued = HostLease(view), []
                owner_ref = weakref.ref(owner)
                owner.retire((lambda job: job()) if on_main else queued.append)
                del owner
                self.assertIsNone(owner_ref())  # Even the queued job must not retain its owner.
                if not on_main:
                    self.assertEqual(len(queued), 1)
                    self.assertTrue(view.visible)  # Off-main retirement is not synchronous UIKit.
                    view.records.clear()  # Owner storage can die before the queued job runs.
                    queued.pop()()
                self.assertFalse(view.visible or view.active or view.attached or view.content_visible)
                self.assertEqual(view.records, {})
                self.assertEqual(view.layers, {'waveform': False, 'already-hidden': True})
                self.assertEqual(view.clears, 1)


# Preserve literals while stripping comments, so comments cannot satisfy contracts.
_LITERAL = r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\''


def without_comments(text):
    return re.sub('(' + _LITERAL + r')|/\*[\s\S]*?\*/|//[^\n]*',
                  lambda match: match.group(1) or ' ', text)


class StaticSourceContracts(unittest.TestCase):
    """STATIC TEXT contracts only: no Objective-C execution or compiler validation."""
    @classmethod
    def setUpClass(cls):
        cls.source = without_comments((ROOT / 'src/Tweak.m').read_text(encoding='utf-8'))

    def block(self, signature, text=None):
        text = self.source if text is None else text
        match = re.search(signature + r'\s*\{', text)
        self.assertIsNotNone(match, 'Missing source definition/guard: ' + signature)
        start = match.end() - 1
        depth = 0
        for token in re.finditer(_LITERAL + r'|[{}]', text[start:]):
            if token.group() == '{':
                depth += 1
            elif token.group() == '}':
                depth -= 1
                if depth == 0:
                    return text[start + 1:start + token.start()]
        self.fail('Unterminated source block: ' + signature)

    def body(self, name):
        # Require a static function DEFINITION, never an if (Function(...)) call.
        return self.block(r'\bstatic\s+\w+\s+\*?\s*' + re.escape(name) + r'\s*\([^;{}]*\)')

    def ordered(self, text, *needles):
        previous = -1
        for needle in needles:
            self.assertIn(needle, text)
            current = text.index(needle)
            self.assertGreater(current, previous, 'Source order: ' + repr(needles))
            previous = current

    def test_checks_survive_optimization_no_bare_assert_statements(self):
        tree = ast.parse(Path(__file__).read_text(encoding='utf-8'))
        self.assertEqual([node.lineno for node in ast.walk(tree) if isinstance(node, ast.Assert)], [])

    def test_playback_gate_retains_seven_second_age_and_dirty_deadline(self):
        gate = self.body('ICPlaybackAllowed')
        self.assertRegex(gate, r'now\s*-\s*ICSampleTime\s*>\s*7')
        self.assertRegex(gate, r'ICMetadataDeadline\s*>\s*0\s*&&\s*now\s*>=\s*ICMetadataDeadline')
        self.assertIn('!ICNowPlaying.count', gate)
        self.assertIn('containsString:@"video"', gate)
        self.assertIn('!isfinite(value) || value < 0', gate)
        self.assertNotIn('ICWarm', gate)  # A decoder cache cannot qualify audio playback.

    def test_probe_identity_epoch_revision_and_started_at_are_linked(self):
        interface = re.search(r'@interface ICPlaybackProbe\b[\s\S]*?@end', self.source)
        self.assertIsNotNone(interface)
        for field_name in ('epoch', 'metadataRevision', 'startedAt', 'infoDone', 'playingDone'):
            self.assertIn(field_name, interface.group())
        poll, complete = self.body('ICPollPlayback'), self.body('ICCompleteProbe')
        for assignment in ('probe.epoch = ICPlaybackEpoch',
                           'probe.metadataRevision = ICMetadataRevision', 'probe.startedAt = now'):
            self.assertIn(assignment, poll)
        self.ordered(complete, 'ICProbe != probe || probe.epoch != ICPlaybackEpoch', 'ICProbe = nil')
        self.assertGreaterEqual(poll.count('if (ICProbe != probe) return;'), 2)
        self.assertIn('ICSampleTime = probe.startedAt', complete)
        self.assertIn('ICCompleteProbe(probe, YES)', poll)

    def test_partial_negative_info_and_playing_revoke_without_waiting_for_other_half(self):
        negative, reject, poll = (self.body(name) for name in
                                  ('ICInfoIsNegative', 'ICRejectNegativeProbe', 'ICPollPlayback'))
        for token in ('!info.count', 'containsString:@"video"', '!title || !(audio || artist || album)',
                      '!isfinite(value)', 'value < 0', 'showWhenPaused'):
            self.assertIn(token, negative)
        for token in ('ICProbe != probe', 'probe.epoch != ICPlaybackEpoch',
                      'probe.metadataRevision != ICMetadataRevision', 'probe.revoked',
                      'probe.infoDone && ICInfoIsNegative(probe.info)',
                      'probe.playingDone && ICMRGetPlaying && !probe.playing',
                      'ICNowPlaying = nil', 'ICSampleTime = 0', '++ICMetadataDeadlineToken',
                      'ICClearContinuity()', 'ICRefresh()'):
            self.assertIn(token, reject)
        self.assertNotIn('!(probe.infoDone && probe.playingDone)', reject)
        self.assertEqual(poll.count('ICRejectNegativeProbe(probe)'), 2)
        for marker in ('probe.infoDone = YES;', 'probe.playingDone = YES;'):
            self.assertIn(marker, poll)
            self.ordered(poll.split(marker, 1)[1], 'ICRejectNegativeProbe(probe)',
                         'ICCompleteProbe(probe, NO)')

    def test_first_soft_event_owns_capped_deadline_and_does_not_cancel_probe(self):
        dirty = self.body('ICMetadataChanged')
        guard = self.block(r'if\s*\(ICPlaybackAllowed\(\)\s*&&\s*ICMetadataDeadline\s*==\s*0\)')
        self.assertIn('++ICMetadataRevision', dirty)
        self.assertIn('ICCaptureContinuity()', guard)
        self.assertRegex(guard, r'ICMetadataDeadline\s*=\s*fmin\(CACurrentMediaTime\(\)\s*\+\s*\.75,\s*ICSampleTime\s*\+\s*7\)')
        self.assertEqual(dirty.count('ICMetadataDeadline ='), 2)  # Guard comparison + one assignment.
        self.assertNotIn('ICInvalidatePlayback(', dirty)
        self.assertNotIn('ICProbe = nil', dirty)
        self.assertNotIn('ICSampleTime =', dirty)
        self.assertIn('ICPollPlayback(YES)', dirty)
        timer = self.body('ICCheckMetadataDeadline')
        self.ordered(timer, 'token != ICMetadataDeadlineToken', 'ICRefresh()')
        for name in ('ICInvalidatePlayback', 'ICCompleteProbe'):
            self.assertIn('++ICMetadataDeadlineToken', self.body(name))
            self.assertIn('ICClearContinuity()', self.body(name))

    def test_obsolete_pair_returns_without_sample_renewal_and_retries_at_bounded_rate(self):
        obsolete = self.block(r'else\s+if\s*\(probe.metadataRevision\s*!=\s*ICMetadataRevision\)')
        self.ordered(obsolete, '++ICProbeSupersededCount', 'ICPollPlayback(YES)', 'return;')
        self.assertNotIn('ICSampleTime =', obsolete)
        poll = self.body('ICPollPlayback')
        self.assertIn('return;', self.block(r'if\s*\(ICProbe\)', poll))
        self.ordered(poll, 'if (ICProbe)', 'CFTimeInterval now')
        self.assertRegex(poll, r'now\s*-\s*ICLastQuery\s*<\s*\.25')
        self.assertIn('if (!deferred)', poll)
        self.assertIn('deferred = YES', poll)

    def test_force_followup_is_single_consumed_after_terminal_guards_and_reset_on_start(self):
        self.assertRegex(self.source, r'static\s+BOOL\s+ICProbeNeedsFollowup\s*;')
        poll, complete = self.body('ICPollPlayback'), self.body('ICCompleteProbe')
        self.ordered(poll, '!ICMRGetInfo || ICLocked || ![ICSettings[@"enabled"] boolValue]',
                     'if (ICProbe)', 'CFTimeInterval now')
        inflight = self.block(r'if\s*\(ICProbe\)', poll)
        self.assertRegex(inflight, r'^\s*if\s*\(force\)\s*ICProbeNeedsFollowup\s*=\s*YES;\s*return;\s*$')
        self.ordered(poll, 'ICLastQuery = now', 'ICProbeNeedsFollowup = NO',
                     'ICPlaybackProbe *probe =', 'ICProbe = probe')
        self.assertIn('ICProbeNeedsFollowup = NO', self.body('ICInvalidatePlayback'))
        self.ordered(complete,
                     'if (ICProbe != probe || probe.epoch != ICPlaybackEpoch) return;',
                     'if (!timeout && !(probe.infoDone && probe.playingDone)) return;',
                     'BOOL followup = ICProbeNeedsFollowup;', 'ICProbeNeedsFollowup = NO;',
                     'ICProbe = nil;', 'if (timeout)', 'ICInvalidatePlayback(@"probe-timeout")',
                     'ICQueueRefresh();', 'if (followup) ICPollPlayback(YES);')
        self.assertEqual(complete.count('ICProbeNeedsFollowup = NO'), 1)

    def test_host_dealloc_main_cleanup_captures_no_self_and_stops_media_before_records(self):
        host = re.search(r'@implementation\s+ICHostState\b[\s\S]*?@end', self.source)
        self.assertIsNotNone(host)
        dealloc = self.block(r'-\s*\(void\)\s*dealloc', host.group())
        cleanup = self.block(r'dispatch_block_t\s+cleanup\s*=\s*\^', dealloc)
        self.ordered(dealloc, 'ICMediaView *media = self.media;',
                     'NSArray<ICLayerSnapshot *> *records = _records.copy;', 'dispatch_block_t cleanup')
        self.assertNotRegex(cleanup, r'\b(?:self|super)\b|\b_[A-Za-z]\w*')
        self.assertNotRegex(dealloc, r'\bIC(?:CacheNativeDecoder|Warm\w*)\b')
        self.ordered(cleanup, '[CATransaction begin]', '[CATransaction setDisableActions:YES]',
                     '@try', 'media.contentReadyChanged = nil;', 'media.contentVisible = NO;',
                     'media.active = NO;', 'media.hidden = YES;', '[media removeFromSuperview];',
                     '[media loadAsset:nil];', '@finally')
        finalizer = self.block(r'@finally', cleanup)
        self.ordered(finalizer, 'ICRestoreSnapshots(records);', '[CATransaction commit];')
        self.assertRegex(dealloc, r'if\s*\(NSThread.isMainThread\)\s*cleanup\(\);\s*else\s*'
                                  r'dispatch_async\(dispatch_get_main_queue\(\),\s*cleanup\);')
        snapshot = re.search(r'@interface\s+ICLayerSnapshot\b[\s\S]*?@end', self.source)
        self.assertIsNotNone(snapshot)
        self.assertRegex(snapshot.group(), r'@property\(nonatomic,\s*strong\)\s*CALayer\s*\*layer;')

    def test_only_numeric_positive_playing_with_existing_sample_takes_soft_path(self):
        notifications = self.body('ICLoadMediaRemote')
        positive = self.block(r'if\s*\(\[value isKindOfClass:NSNumber.class\]\s*&&\s*isfinite\(\[value doubleValue\]\)\s*&&\s*\[value doubleValue\]\s*>\s*0\s*&&\s*ICPlaybackAllowed\(\)\)')
        self.ordered(positive, '@"playing-positive"', 'ICMetadataChanged()', 'return;')
        self.assertIn('if (kind == 0)', notifications)
        self.assertIn('@"playing-negative-or-unknown"', notifications)
        self.assertIn('@"application"', notifications)
        self.ordered(notifications, 'ICInvalidatePlayback(ICLastPlaybackEvent)', 'ICPollPlayback(YES)', 'ICRefresh()')
        invalid = self.body('ICInvalidatePlayback')
        for statement in ('++ICPlaybackEpoch', 'ICProbe = nil', 'ICNowPlaying = nil',
                          'ICPlayingKnown = NO', 'ICSampleTime = 0', 'ICMetadataDeadline = 0'):
            self.assertIn(statement, invalid)
        self.assertIn('ICInvalidatePlayback(locked ?', self.body('ICUpdateLockState'))
        start = self.body('ICStart')
        self.assertRegex(start, r'AVAudioSessionInterruptionNotification[\s\S]*ICInvalidatePlayback\(ICLastPlaybackEvent\)')

    def test_continuity_snapshot_requires_visible_ready_output_and_exact_identity(self):
        capture, allows = self.body('ICCaptureContinuity'), self.body('ICContinuityAllows')
        self.assertIn('ICNativeHidden(ICChosenHost)', capture)
        for token in ('!media.window', 'media.hidden', '!media.isActive',
                      '!media.contentVisible', '!media.readyToPresent'):
            self.assertIn(token, capture)
        for token in ('ICContinuityPresentation = presentation', 'ICContinuityParent = media.superview',
                      'ICContinuityWindow = media.window', 'ICContinuityAsset = ICAsset',
                      'ICContinuityMode = [ICSettings[@"mode"] integerValue]'):
            self.assertIn(token, capture)
        for token in ('ICMetadataDeadline == 0', 'presentation == ICContinuityPresentation',
                      'parent == ICContinuityParent', 'parent.window == ICContinuityWindow',
                      'media.window == ICContinuityWindow', 'media.isActive', '!media.hidden',
                      'media.contentVisible', 'media.readyToPresent',
                      '[ICContinuityAsset isEqualToDictionary:ICAsset]',
                      '[presentation.loadedAsset isEqualToDictionary:ICAsset]',
                      'ICContinuityMode == [ICSettings[@"mode"] integerValue]'):
            self.assertIn(token, allows)

    def test_all_output_paths_check_continuity_before_activation_or_new_float(self):
        apply = self.body('ICApplyNative')
        self.ordered(apply, 'ICContinuityAllows(state, state.container)', '[state showIn:')
        self.assertIn('ICContinuityAllows(state, state.container)', self.body('ICRevalidateNativeAfterLayout'))
        floating = self.body('ICShowFloating')
        self.ordered(floating, 'ICContinuityAllows(ICFloatPresentation, ICFloatWindow.rootViewController.view)',
                     '[[ICFloatingWindow alloc]', '[ICFloatPresentation showIn:')
        refresh = self.body('ICRefresh')
        self.ordered(refresh, 'ICContinuityAllows(state, host)', 'selected = state', 'ICApplyNative(selected,')
        self.assertIn('ICPlaybackAllowed()', refresh)
        self.assertIn('ICPlaybackAllowed()', self.body('ICRevalidateNativeAfterLayout'))

    def test_suspend_restore_and_ready_callback_cannot_reanimate_inactive_cache(self):
        suspend = self.block(r'-\s*\(void\)\s*suspend')
        self.ordered(suspend, 'contentVisible = NO', 'active = NO', 'hidden = YES', 'removeFromSuperview')
        restore = self.block(r'-\s*\(void\)\s*restore')
        self.ordered(restore, '[self suspend]', 'ICRestoreSnapshots(self.records.copy)',
                     '[self.records removeAllObjects]', 'ICCacheNativeDecoder(self)')
        ready = self.block(r'contentReadyChanged\s*=\s*\^')
        for token in ('owner.media == weakMedia', 'owner.loadedAsset', 'weakMedia.isActive',
                      'weakMedia.window', '!weakMedia.hidden', 'ICRefresh()'):
            self.assertIn(token, ready)
        self.assertNotIn('active = YES', ready)
        self.assertNotIn('showIn:', ready)
        self.assertIn('self.loadedAsset = nil', self.block(r'-\s*\(void\)\s*clear'))

    def test_single_warm_slot_ttl_is_first_suspend_only_and_timer_is_token_guarded(self):
        self.assertRegex(self.source, r'static\s+ICHostState\s*\*ICWarmNativeState\s*;')
        cache = self.body('ICCacheNativeDecoder')
        self.ordered(cache, 'CFTimeInterval now', 'ICPurgeNativeCache();')
        same_slot = cache[cache.index('CFTimeInterval now'):cache.index('ICPurgeNativeCache();')]
        self.assertIn('now < ICWarmNativeDeadline', same_slot)
        self.assertNotRegex(same_slot, r'ICWarmNativeDeadline\s*=\s*now\s*\+')
        self.assertEqual(len(re.findall(r'ICWarmNativeDeadline\s*=\s*now\s*\+\s*10', cache)), 1)
        self.ordered(cache, 'ICPurgeNativeCache();', 'ICWarmNativeState = state', 'ICWarmNativeDeadline = now + 10')
        self.assertIn('NSUInteger token = ++ICWarmNativeToken', cache)
        self.assertIn('if (token == ICWarmNativeToken) ICExpireNativeCache()', cache)
        self.assertNotIn('records', cache)

    def test_activation_consumes_cache_and_evicts_other_owner_before_new_load(self):
        activate = self.body('ICActivateNativeCache')
        for token in ('cached == presentation', 'CACurrentMediaTime() < ICWarmNativeDeadline',
                      'cached.host == ICWarmHost', 'cached.container == ICWarmContainer',
                      'cached.container.window == ICWarmWindow',
                      '[cached.loadedAsset isEqualToDictionary:ICAsset]'):
            self.assertIn(token, activate)
        self.ordered(activate, 'ICWarmNativeState = nil', '++ICWarmNativeToken', 'if (reuse)', '[cached clear]')
        show = self.block(r'-\s*\(void\)\s*showIn:\(UIView\s*\*\)parent\s+frame:\(CGRect\)frame')
        self.ordered(show, 'ICActivateNativeCache(self)', 'if (!self.media)', '[view loadAsset:ICAsset]')
        self.assertIn('ICWarmNativeState = nil', self.body('ICPurgeNativeCache'))

    def test_cache_purges_on_disable_lock_memory_warning_and_expiry_not_playback_credit(self):
        expire = self.body('ICExpireNativeCache')
        for token in ('ICWarmNativeState &&', 'ICLocked', '!ICWarmHost', '!ICWarmContainer',
                      '!ICWarmWindow', 'CACurrentMediaTime() >= ICWarmNativeDeadline',
                      '![ICWarmNativeState.loadedAsset isEqualToDictionary:ICAsset]',
                      'ICSettings[@"enabled"]', 'ICSettings[@"opacity"]', 'ICSettings[@"mode"]',
                      'ICPurgeNativeCache()'):
            self.assertIn(token, expire)
        self.assertIn('ICExpireNativeCache()', self.body('ICUpdateLockState'))
        self.assertIn('ICExpireNativeCache()', self.body('ICReloadSettings'))
        start = self.body('ICStart')
        memory = self.block(r'if\s*\(\[note.name isEqualToString:UIApplicationDidReceiveMemoryWarningNotification\]\)')
        self.assertIn('ICPurgeNativeCache()', memory)
        self.assertIn('ICExpireNativeCache()', start)
        self.assertNotIn('ICWarmNativeState', self.body('ICPlaybackAllowed'))

    def test_schema_four_status_is_post_settle_and_selected_owner_sample_is_first(self):
        writer = self.body('ICWriteRuntimeStatus')
        self.assertIn('@"diagnosticSchema":@4', writer)
        self.assertIn('@"phase":@"post-settle-model"', writer)
        self.ordered(writer, 'if (ICChosenHost) [sampleHosts addObject:ICChosenHost]',
                     'for (ICHostState *host in ICHosts.allObjects)', 'for (ICHostState *host in sampleHosts)')
        self.assertIn('sample[@"selectedOwner"] = @(host == ICChosenHost)', writer)
        self.assertIn('samples.count >= 6', writer)
        finish = self.body('ICFinishNativeUpdate')
        self.ordered(finish, 'ICLayoutBatchActive = NO', '[CATransaction commit]', 'ICWriteCurrentRuntimeStatus()')
        refresh = self.body('ICRefresh')
        self.assertNotIn('ICWriteRuntimeStatus(', refresh)
        self.assertNotIn('ICWriteCurrentRuntimeStatus()', refresh)
        current = self.body('ICWriteCurrentRuntimeStatus')
        self.assertIn('ICNativeHidden(ICChosenHost) ? @"native-ready" : @"native-loading"', current)

    def test_cumulative_counts_and_age_do_not_defeat_thirty_second_unchanged_throttle(self):
        writer = self.body('ICWriteRuntimeStatus')
        throttle = 'if (now - lastWrite < 30 && [lastState isEqualToDictionary:state]) return;'
        self.assertIn(throttle, writer)
        before, after = writer.split(throttle, 1)
        for name in ('layoutRestoreCount', 'layoutReapplyCount', 'layoutRejectCount',
                     'nativeExitCount', 'infoEvents', 'playingEvents', 'applicationEvents',
                     'invalidations', 'probeStarts', 'probeCompletions', 'probeTimeouts',
                     'supersededProbes', 'metadataExpirations', 'sampleAgeSeconds',
                     'loadCount', 'reuseCount', 'cacheEvictCount'):
            with self.subTest(counter=name):
                self.assertNotIn('@"' + name + '"', before)
                self.assertIn('@"' + name + '"', after)
        self.ordered(after, 'lastState = state', 'record = [state mutableCopy]', 'record[@"timestamp"]')
        self.assertIn('data.length <= 16384', writer)
        self.assertIn('dispatch_async(ICStoreQueue', writer)
        self.assertIn('options:NSDataWritingAtomic', writer)


if __name__ == '__main__':
    print('STATIC SOURCE CONTRACTS: text only, NOT Objective-C execution.\n'
          'ABSTRACT PLAYBACK/CACHE/HOST MODEL: NOT UIKit/MediaRemote/ARC/device measurements.', flush=True)
    unittest.main(verbosity=2)
