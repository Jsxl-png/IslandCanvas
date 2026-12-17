#!/usr/bin/env python3
"""Source contracts, independent scheduling model, executed production C validator.
Not UIKit/Objective-C/MediaRemote/filesystem/device integration tests.
"""
import importlib.util
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
R = (ROOT / 'src/ICExpandedRuntime.m').read_text()
C = (ROOT / 'src/ICExpandedCapabilities.h').read_text()
B = (ROOT / 'src/ICExpandedBridge.m').read_text()
spec = importlib.util.spec_from_file_location('expanded_model', ROOT / 'scripts/test-expanded-runtime.py')
model = importlib.util.module_from_spec(spec)
spec.loader.exec_module(model)


def timer(lease):
    # Abstract scheduling only; endpoint validity remains an independent input.
    return None if lease.busy else lease.read()


class Scheduling(unittest.TestCase):
    def test_source_tick_skips_busy_but_notifications_do_not(self):
        start = model.fn('ActivateStore')
        tick = model.block(start, 'NSTimer *timer =')
        self.assertIn('if (!ICXLoading) ICXReadStore();', tick)
        hint = model.block(start, 'notify_register_dispatch(ICExpandedBridgeChangedNotification')
        self.assertIn('ICXReadStore();', hint)
        self.assertNotIn('ICXLoading', hint)
        self.assertIn('NSUInteger generation = ++ICXReadGeneration;', model.fn('ReadStore'))
        self.assertIn('++ICXReadGeneration;', model.fn('RequestStore'))

    def test_periodic_tick_no_longer_starves_slow_snapshot(self):
        old = model.Lease(); old.request(1, True)
        first = old.read()
        old.read()  # beta21's one-second tick supersedes an in-flight read.
        self.assertIsNotNone(old.finish(first, old.token))
        new = model.Lease(); new.request(1, True)
        first = timer(new)
        for _ in range(8):
            self.assertIsNone(timer(new))
        self.assertIsNone(new.finish(first, new.token))
        self.assertEqual(new.loads, 1)
        self.assertTrue(new.fresh())

    def test_bridge_notification_still_supersedes_pending_result(self):
        lease = model.Lease(); lease.request(1, True)
        first = timer(lease)
        lease.read()  # event, unlike a periodic hint, increments generation.
        second = lease.finish(first, lease.token)
        self.assertIsNotNone(second)
        self.assertEqual(lease.loads, 0)
        self.assertTrue(lease.awaiting)
        lease.finish(second, lease.token)
        self.assertEqual(lease.loads, 1)

    def test_renewal_still_revokes_old_generation_and_ack(self):
        lease = model.Lease(); lease.request(1, True)
        first, old_token = timer(lease), lease.token
        lease.settings(2)
        second = lease.finish(first, old_token)
        self.assertIsNotNone(second)
        lease.finish(second, old_token)
        self.assertFalse(lease.fresh())
        self.assertTrue(lease.awaiting)
        self.assertEqual(lease.read_state, 'ack-mismatch')

    def test_slow_snapshot_does_not_extend_six_second_lease(self):
        lease = model.Lease(); lease.request(1, True)
        first = timer(lease)
        timer(lease)
        lease.finish(first, lease.token, stamp=1000)
        self.assertTrue(lease.fresh(1006))
        self.assertFalse(lease.fresh(1006.01))
        self.assertFalse(lease.fresh(999))


class SlotContracts(unittest.TestCase):
    def test_slot_probe_is_readonly_and_has_no_authority(self):
        probe = model.block(C, 'static inline unsigned ICCapSlotProbe(')
        self.assertIn('ICCapObjectGetter(root,@"equalizerView",&equalizer)', probe)
        self.assertIn('NSClassFromString(@"MRUEqualizerView")', probe)
        self.assertIn('ICCapDescendant(equalizer,root)', probe)
        self.assertNotRegex(probe, r'\.(?:hidden|opacity|alpha|frame|bounds)\s*=(?!=)')
        self.assertNotRegex(probe, r'addSubview:|removeFromSuperview|objc_msgSend|valueForKey:')
        for name in ('Waveform', 'Apply', 'PlaybackAllowed', 'BridgeFresh'):
            self.assertNotRegex(model.fn(name), r'ICSlot|ICXSlot|slotProbe|equalizerView')

    def test_sampling_remains_one_bounded_root_and_timestamp_is_actual(self):
        self.assertIn('ICCapSlotProbe(selected,waveClass)', C)
        self.assertIn('i < MIN(count, (NSUInteger)8)', C)
        publish = model.fn('PublishDiagnostics')
        self.assertIn('if (now-last < 2) return;', publish)
        self.assertIn('ICXSlotTimestamp = stamp;', publish)
        status = model.fn('WriteStatus')
        self.assertIn('[dedupeStatus removeObjectForKey:@"slotProbeTimestamp"]', status)
        self.assertIn('@"slotProbeTimestamp":@(ICXSlotTimestamp)', status)
        self.assertIn('now-last < 30', status)

    def test_relay_requires_complete_validated_scalar_tuple(self):
        relay = model.block(B, 'static void ICBRelayStatus(')
        self.assertIn('if (slotNumbers && ICSlotProbeValid(', relay)
        self.assertIn('for (NSString *key in slotKeys) safe[key] = raw[key];', relay)
        self.assertIn('if (![raw[key] isKindOfClass:NSNumber.class]) slotNumbers = NO;', relay)
        keys = re.search(r'NSArray \*slotKeys = @\[([^;]+)\];', relay)[1]
        self.assertEqual(re.findall(r'@"([^"]+)"', keys),
                         ['slotProbeBits', 'slotProbeTimestamp', 'slotProbeSelection', 'slotProbeRoots'])

    def test_strict_takeover_guards_remain_present(self):
        wave, subtree = model.fn('Waveform'), model.fn('OnlyWaveformSubtree')
        for token in ('ICExpandedWaveformRect(', 'protected-view-in-waveform',
                      'ICXOnlyWaveformSubtree(wave,&sample)', 'remote-route-symbol-active',
                      '@"isExpanded"', '@"isOnScreen"', '[controller view] != root'):
            self.assertIn(token, wave)
        self.assertIn('ICEEmptyContainer(layer,local,children,&masks)', subtree)
        self.assertIn('count++ < 64', subtree)
        self.assertIn('count++ < 96', subtree)
        self.assertIn('depth >= 8', subtree)
        self.assertIn('age <= 6', model.fn('BridgeFresh'))

class ProductionValidator(unittest.TestCase):
    def test_compiled_production_limits_O0_O2(self):
        compiler = shutil.which('cc') or shutil.which('clang-16')
        self.assertIsNotNone(compiler)
        source = r'''
#include <stdio.h>
#include "src/ICExpandedSlotDiagnostics.h"
static unsigned checks;
#define CHECK(x) do { ++checks; if (!(x)) { fprintf(stderr,"line %u\n",__LINE__); return 1; } } while (0)
int main(void) {
    for (unsigned b = 0; b <= ICSlotMask; ++b)
    for (unsigned s = 0; s <= 2; ++s)
    for (unsigned r = 0; r <= 8; ++r)
        CHECK(ICSlotProbeValid(b, 1000, s, r));
    CHECK(!ICSlotProbeValid(0, .5, 0, 0));
    CHECK(ICSlotProbeValid(ICSlotMask, 4294967295.0, 2, 8));
    const double bad[] = {-1, NAN, INFINITY, -INFINITY, 1e100};
    for (unsigned i = 0; i < sizeof bad / sizeof bad[0]; ++i) {
        CHECK(!ICSlotProbeValid(bad[i], 1000, 0, 0));
        CHECK(!ICSlotProbeValid(0, bad[i], 0, 0));
        CHECK(!ICSlotProbeValid(0, 1000, bad[i], 0));
        CHECK(!ICSlotProbeValid(0, 1000, 0, bad[i]));
    }
    CHECK(!ICSlotProbeValid(ICSlotMask+1, 1000, 0, 0));
    CHECK(!ICSlotProbeValid(.5, 1000, 0, 0));
    CHECK(!ICSlotProbeValid(0, 0, 0, 0));
    CHECK(!ICSlotProbeValid(0, 4294967296.0, 0, 0));
    CHECK(!ICSlotProbeValid(0, 1000, 3, 0));
    CHECK(!ICSlotProbeValid(0, 1000, .5, 0));
    CHECK(!ICSlotProbeValid(0, 1000, 0, 9));
    CHECK(!ICSlotProbeValid(0, 1000, 0, .5));
    printf("slot-validator checks=%u\n", checks);
    return 0;
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp)
            (path / 'check.c').write_text(source)
            for opt in ('-O0', '-O2'):
                exe = path / ('check' + opt)
                result = subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror', opt,
                                         '-I', str(ROOT), str(path / 'check.c'), '-lm', '-o', str(exe)],
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                result = subprocess.run([str(exe)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(result.stdout.strip(), 'slot-validator checks=221214')
                print(opt, result.stdout.strip())


if __name__ == '__main__':
    unittest.main()
