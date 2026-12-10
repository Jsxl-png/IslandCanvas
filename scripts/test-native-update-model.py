#!/usr/bin/env python3
"""Executable ABSTRACT update-state model, not Objective-C/UIKit/CA execution.
Source-order/guard linkage is checked separately in test-layout-contracts.py.
This deliberately models only one owned layer, playback gate and decoder ready.
"""
import unittest

class Model:
    def __init__(self):
        self.hidden = False
        self.saved = None
        self.output = False
        self.chosen = False
        self.ready = True
        self.allowed = True
        self.batch = False
        self.refreshing = False
        self.stack = []
        self.epoch = 0
        self.needs = self.deferred = self.failed = False
        self.now = self.retry_after = 0
        self.queued = False
        self.apply_count = 0
        self.originals = []
        self.on_show = None
        self.frames = []

    def begin(self):
        if self.batch:
            return False
        self.batch = True
        self.needs = self.deferred = self.failed = False
        return True

    def restore(self):
        if self.saved is not None:
            self.hidden = self.saved
        self.saved = None
        self.output = False

    def abandon(self):
        self.chosen = False
        self.retry_after = self.now + 1
        self.restore()
        self.queued = True

    def finish(self, settle=True):
        try:
            for _ in range(2):
                if not settle or self.failed:
                    break
                if self.deferred:
                    self.deferred = False
                    self.refresh()
                if self.needs and not self.failed:
                    self.needs = False
                    self.revalidate()
                if not (self.deferred or self.needs):
                    break
            if not settle or self.failed or self.deferred or self.needs:
                self.abandon()
        finally:
            self.batch = False
            self.needs = self.deferred = self.failed = False
            self.frames.append((self.hidden, self.output))

    def eligible(self):
        return self.allowed and (not self.hidden or self.saved is False)

    def apply(self, scan_epoch):
        if scan_epoch != self.epoch or self.failed:
            self.needs = True
            return
        self.apply_count += 1
        if self.on_show:
            self.on_show()
        if scan_epoch != self.epoch:
            self.needs = True
            return
        if not self.ready:
            self.restore()
            return
        if self.saved is None:
            self.saved = self.hidden
        self.hidden = True
        self.output = True

    def revalidate(self):
        if not self.chosen or self.refreshing:
            return
        self.refreshing = True
        try:
            scan_epoch = self.epoch
            if self.eligible():
                self.apply(scan_epoch)
            else:
                self.restore()
                self.chosen = False
        finally:
            self.refreshing = False

    def refresh(self):
        if self.stack or self.refreshing:
            self.deferred = True
            return
        owns = self.begin()
        self.refreshing = True
        try:
            scan_epoch = self.epoch
            self.chosen = self.now >= self.retry_after and self.eligible()
            if self.chosen:
                self.apply(scan_epoch)
            else:
                self.restore()
        finally:
            self.refreshing = False
            if owns:
                self.finish()

    def layout(self, original=lambda: None, receiver='host', hook='element', related=True):
        key = (receiver, hook)
        if key in self.stack:
            return
        owns = self.begin()
        self.stack.append(key)
        returned = False
        try:
            self.epoch += 1
            if self.chosen and related:
                self.needs = True
                if self.saved is not None:
                    # Temporary system restoration need not detach the media;
                    # no compositor commit occurs before the batch finishes.
                    self.hidden = self.saved
                    self.saved = None
            self.originals.append(key)
            original()
            returned = True
        finally:
            self.stack.pop()
            if not returned:
                self.failed = True
            if owns:
                self.finish(returned)

    def notify_ready(self, value):
        self.ready = value
        self.refresh()

    def drain(self, cap=20):
        turns = 0
        while self.queued and turns < cap:
            self.queued = False
            self.refresh()
            turns += 1
        return turns

class NativeUpdateModel(unittest.TestCase):
    def active(self):
        m = Model()
        m.refresh()
        self.assertTrue(m.hidden and m.output)
        return m

    def test_first_image_handoff_and_ready_loss_never_commit_dual_output(self):
        m = Model(); m.ready = False; m.refresh()
        self.assertFalse(m.hidden or m.output)
        m.notify_ready(True)
        self.assertTrue(m.hidden and m.output)
        m.notify_ready(False)
        self.assertFalse(m.hidden or m.output)
        self.assertFalse(any(output and not hidden for hidden, output in m.frames))

    def test_original_notification_then_system_hidden_does_not_restore_old_false(self):
        m = self.active()
        def original():
            m.refresh()
            m.hidden = True  # The system's FINAL hidden decision.
        m.layout(original)
        self.assertTrue(m.hidden)
        self.assertIsNone(m.saved)
        self.assertFalse(m.output)
        m.allowed = False; m.refresh()
        self.assertTrue(m.hidden)

    def test_different_hooks_super_chain_and_nested_receivers_all_execute(self):
        m = self.active(); seen = []
        def inner():
            m.layout(lambda: seen.append(m.hidden), receiver='child', hook='provided')
        m.layout(inner)
        self.assertEqual(seen, [False])
        self.assertEqual(len(m.originals), 2)
        self.assertFalse(m.saved)
        self.assertTrue(m.hidden and m.output)

    def test_same_receiver_same_hook_only_blocks_recursive_original(self):
        m = self.active()
        m.layout(lambda: m.layout(receiver='host', hook='element'))
        self.assertEqual(len(m.originals), 1)
        # The TLS guard is no longer active during a later legitimate layout.
        m.layout()
        self.assertEqual(len(m.originals), 2)

    def test_throwing_original_propagates_and_cleans_presentation_before_commit(self):
        m = self.active()
        def original():
            raise ValueError('system-original')
        with self.assertRaisesRegex(ValueError, 'system-original'):
            m.layout(original)
        self.assertFalse(m.hidden or m.output or m.chosen or m.batch)
        self.assertEqual(m.stack, [])
        self.assertTrue(m.queued)
        self.assertEqual(m.drain(), 1)
        self.assertFalse(m.queued)

    def test_true_layout_during_show_executes_and_epoch_revalidates(self):
        m = self.active()
        def once():
            m.on_show = None
            m.layout(lambda: setattr(m, 'hidden', True))
        m.on_show = once
        m.refresh()
        self.assertTrue(m.hidden)
        self.assertIsNone(m.saved)
        self.assertFalse(m.output)

    def test_permanent_show_layout_reentry_retries_at_heartbeat_not_queue_speed(self):
        m = Model(); m.on_show = lambda: m.layout()
        m.refresh()
        self.assertFalse(m.output or m.chosen)
        initial_calls = m.apply_count
        self.assertLessEqual(initial_calls, 3)
        self.assertEqual(m.drain(), 1)
        self.assertEqual(m.apply_count, initial_calls)
        for _ in range(100):
            m.refresh()
        self.assertEqual(m.apply_count, initial_calls)
        m.now = 1; m.refresh()
        self.assertLessEqual(m.apply_count - initial_calls, 3)

    def test_candidate_scan_epoch_invalidated_by_not_yet_chosen_host(self):
        m = Model(); m.begin()
        scan_epoch = m.epoch
        m.layout(related=False, receiver='new-owner')
        m.chosen = True
        m.apply(scan_epoch)
        self.assertEqual(m.apply_count, 0)
        self.assertTrue(m.needs)
        m.finish()
        self.assertTrue(m.output and m.hidden)

    def test_ready_callback_cannot_bypass_locked_or_stale_playback_gate(self):
        m = Model(); m.ready = False; m.refresh()
        m.allowed = False
        m.notify_ready(True)
        self.assertFalse(m.hidden or m.output or m.chosen)

    def test_disable_restores_only_original_value_and_resets_output(self):
        m = self.active(); m.allowed = False; m.refresh()
        self.assertFalse(m.hidden or m.output)
        self.assertIsNone(m.saved)

if __name__ == '__main__':
    print('ABSTRACT STATE MODEL ONLY - not UIKit, Objective-C or CA execution.', flush=True)
    unittest.main(verbosity=2)
