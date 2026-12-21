#!/usr/bin/env python3
"""Decoration continuity: verbatim portable production C + ObjC source contracts.

No UIKit/IPC/device emulation. C helpers run at O0/O2; unittest survives Python -O.
Source contracts separately prove call-site wiring, not dynamic iOS behavior.
"""
import ctypes
import itertools
import math
from pathlib import Path
import random
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MEDIA = (ROOT / 'Shared/ICDecorationMedia.m').read_text()
ALBUM = (ROOT / 'src/ICAlbumDecorations.m').read_text()
RECORDING = (ROOT / 'src/ICRecordingDecorations.m').read_text()
BRIDGE = (ROOT / 'src/ICDecorationBridge.m').read_text()


def block(text, name):
    match = re.search(r'\b' + re.escape(name) + r'\([^;{}]*\)\s*\{', text)
    if not match:
        raise ValueError(name)
    brace = text.index('{', match.start())
    depth = 0
    for token in re.finditer(r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]', text[brace:]):
        if token[0] == '{':
            depth += 1
        elif token[0] == '}':
            depth -= 1
            if not depth:
                return text[match.start():brace + token.end()]
    raise ValueError(name)


class History(ctypes.Structure):
    _fields_ = [('publishedAt', ctypes.c_double), ('deadline', ctypes.c_double), ('exhausted', ctypes.c_int)]


class ProductionC(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix='ic-continuity-')
        cls.addClassCleanup(cls.tmp.cleanup)
        p = Path(cls.tmp.name)
        snippets = ['#include <math.h>',
                    'typedef struct { double publishedAt, deadline; int exhausted; } ICADLeaseHistory;']
        for text, names in ((MEDIA, ['ICDMAssetReuse', 'ICDMAnimationChange', 'ICDMPhase']),
                            (BRIDGE, ['ICDBFresh', 'ICDBPayloadAck']),
                            (RECORDING, ['ICRAcceptGeneration']),
                            (ALBUM, ['ICADLease', 'ICADWaitAllowed', 'ICADTicket', 'ICADHistoryReset',
                                     'ICADHistoryRevoke', 'ICADHistoryFresh', 'ICADHistoryAdmit'])):
            for name in names:
                prefix = 'static double ' if name == 'ICDMPhase' else ('static void ' if name in ('ICADHistoryReset', 'ICADHistoryRevoke') else 'static int ')
                snippets.append(prefix + block(text, name))
        snippets.append('''
int reuse(int a,int b){return ICDMAssetReuse(a,b);}
int change(double a,double b,int c){return ICDMAnimationChange(a,b,c);}
double phase(double a,double b,double c){return ICDMPhase(a,b,c);}
int ack(int a,int b,int c){return ICDBPayloadAck(a,b,c);}
int waitok(int a,int b,int c){return ICADWaitAllowed(a,b,c);}
int fresh(double a,double b,double c){return ICDBFresh(a,b,c);}
int ticket(unsigned long a,unsigned long b,int c){return ICADTicket(a,b,c) && ICRAcceptGeneration(a,b);}
void reset(ICADLeaseHistory*h){ICADHistoryReset(h);}
void revoke(ICADLeaseHistory*h,double w,double m){ICADHistoryRevoke(h,w,m);}
int live(ICADLeaseHistory*h,int c,double w,double m){return ICADHistoryFresh(h,c,w,m);}
int admit(ICADLeaseHistory*h,double w,double p,double m,double d){return ICADHistoryAdmit(h,w,p,m,d);}
''')
        src = p / 'production.c'
        src.write_text('\n'.join(snippets))
        cc = shutil.which('clang') or shutil.which('cc')
        if not cc:
            raise RuntimeError('C compiler required')
        cls.libs = []
        for opt in ('-O0', '-O2'):
            so = p / (opt + '.so')
            subprocess.run([cc, opt, '-std=c11', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC', str(src), '-lm', '-o', str(so)], check=True)
            lib = ctypes.CDLL(str(so))
            for name in ('ack', 'waitok'):
                getattr(lib, name).argtypes = [ctypes.c_int] * 3
            lib.reuse.argtypes = [ctypes.c_int] * 2
            lib.change.argtypes = [ctypes.c_double, ctypes.c_double, ctypes.c_int]
            for name in ('phase', 'fresh'):
                getattr(lib, name).argtypes = [ctypes.c_double] * 3
            lib.phase.restype = ctypes.c_double
            lib.ticket.argtypes = [ctypes.c_ulong, ctypes.c_ulong, ctypes.c_int]
            hp = ctypes.POINTER(History)
            lib.reset.argtypes = [hp]
            lib.revoke.argtypes = [hp, ctypes.c_double, ctypes.c_double]
            lib.live.argtypes = [hp, ctypes.c_int, ctypes.c_double, ctypes.c_double]
            lib.admit.argtypes = [hp] + [ctypes.c_double] * 4
            cls.libs.append(lib)

    def test_exact_identity_decision_all_cases(self):
        for lib in self.libs:
            for same_id, same_bytes in itertools.product((0, 1), repeat=2):
                self.assertEqual(lib.reuse(same_id, same_bytes), same_id and same_bytes)
            self.assertEqual(lib.reuse(1, 0), 0)  # same UUID/size, changed bytes

    def test_new_payload_cannot_reuse_old_request(self):
        for lib in self.libs:
            for previous, payload, request in itertools.product((0, 1), repeat=3):
                self.assertEqual(lib.ack(previous, payload, request), not previous or payload or not request)
            self.assertEqual(lib.ack(1, 0, 1), 0)

    def test_waiting_does_not_grant_or_renew(self):
        for lib in self.libs:
            for ack_pending, new_request, lease in itertools.product((0, 1), repeat=3):
                self.assertEqual(lib.waitok(ack_pending, new_request, lease), ack_pending and new_request and lease)

    def test_generation_both_runtimes(self):
        for lib in self.libs:
            for a, b, same_id in itertools.product((0, 1, 200, 999999), (0, 1, 200, 999999), (0, 1)):
                self.assertEqual(lib.ticket(a, b, same_id), a == b and same_id)

    def test_rotation_decision_unchanged_and_repair(self):
        for lib in self.libs:
            for old, new, exists in itertools.product((-3., 0., .1, 1., 3.), (-3., 0., .1, 1., 3.), (0, 1)):
                self.assertEqual(lib.change(old, new, exists), old != new or bool(exists) != (new != 0))

    def test_phase_speed_direction_and_toggle(self):
        rng = random.Random(15)
        for lib in self.libs:
            self.assertAlmostEqual(lib.phase(.75, -1, .25), .5)
            self.assertAlmostEqual(lib.phase(.75, 0, 100), .75)
            self.assertAlmostEqual(lib.phase(.75, 1, .5), .25)
            for _ in range(500):
                p, r1, r2, dt1, dt2 = rng.random(), rng.uniform(-3, 3), rng.uniform(-3, 3), rng.random() * 10, rng.random() * 10
                at_change = lib.phase(p, r1, dt1)
                self.assertAlmostEqual(lib.phase(at_change, r2, 0), at_change)
                self.assertAlmostEqual(lib.phase(at_change, r2, dt2), (p + r1 * dt1 + r2 * dt2) % 1, places=11)
            for bad in (math.nan, math.inf, -math.inf):
                self.assertEqual(lib.phase(bad, 1, 1), 0)
                self.assertEqual(lib.phase(0, bad, 1), 0)
                self.assertEqual(lib.phase(0, 1, bad), 0)

    def test_lease_history_duplicate_tombstone_and_budget(self):
        for lib in self.libs:
            h = History()
            lib.reset(ctypes.byref(h))
            self.assertEqual(lib.admit(ctypes.byref(h), 100, 100, 50, 56), 1)
            self.assertEqual(lib.live(ctypes.byref(h), 1, 105.9, 55.9), 1)
            self.assertEqual(lib.live(ctypes.byref(h), 1, 106, 56), 0)
            lib.revoke(ctypes.byref(h), 106, 56)
            self.assertEqual(h.exhausted, 1)
            self.assertEqual(lib.admit(ctypes.byref(h), 101, 100, 57, 99), 0)
            self.assertLessEqual(h.deadline, 56)
            self.assertEqual(lib.admit(ctypes.byref(h), 107, 107, 57, 63), 1)
            self.assertEqual(lib.live(ctypes.byref(h), 0, 107, 57), 0)
            self.assertEqual(lib.admit(ctypes.byref(h), 108, 108, 64, 63), 0)  # decode exhausted verified budget
            self.assertEqual(lib.fresh(100, 106, 6), 1)
            self.assertEqual(lib.fresh(100, 106.001, 6), 0)
            self.assertEqual(lib.fresh(100, 99, 6), 0)


class ObjectiveCSourceContracts(unittest.TestCase):
    def test_real_identity_uses_bytes_not_metadata(self):
        prepare = block(MEDIA, 'ICDecorationPrepareAsset')
        self.assertIn('NSThread.isMainThread', prepare)
        self.assertIn('[snapshot isEqualToData:previous.material]', prepare)
        self.assertIn('[canonical isEqualToString:previous.identifier]', prepare)
        self.assertIn('ICDMAssetReuse(', prepare)
        for weak in ('st_size', 'mtime', 'filename', 'hash]'):
            self.assertNotIn(weak, prepare)
        for text in (ALBUM, RECORDING):
            self.assertIn('ICDecorationPrepareAsset(', text)
        self.assertNotIn('NSMutableDictionary', prepare)  # no unbounded asset cache

    def test_recording_reload_no_eager_clear(self):
        reload = block(RECORDING, 'ICRReload')
        self.assertIn('++ICRGeneration', reload)
        self.assertIn('40 * NSEC_PER_MSEC', reload)
        self.assertNotIn('ICRCurrent = nil', reload)
        self.assertNotIn('ICRVisit(YES)', reload)
        start = block(RECORDING, 'ICRStartReload')
        self.assertLess(start.index('dispatch_async(ICRQueue'), start.index('ICRReadEffectiveSettings()'))
        prepare = block(MEDIA, 'ICDecorationPrepareAsset')
        self.assertLess(start.index('if (enabled && uuid.length)'), start.index('ICDecorationPrepareAsset('))
        self.assertLess(start.index('ICDecorationPrepareAsset('), start.index('ICRCurrent = snapshot;'))
        self.assertLess(start.index('ICRCurrent = snapshot;'), start.index('ICRShortcutMaterialRevoked = snapshot != nil'))
        self.assertLess(start.index('ICRShortcutMaterialRevoked = snapshot != nil'), start.index('ICRVisit(NO);'))
        self.assertIn('[snapshot isEqualToData:previous.material]', prepare)
        self.assertIn('ICDMAssetReuse(', prepare)
        self.assertIn('if (asset) ICRCachedAsset = asset', start)
        self.assertIn('ICRAcceptGeneration(generation, ICRGeneration)', start)
        self.assertIn('[settings isEqual:finalSettings]', start)
        reconcile = RECORDING.split('- (void)reconcile {', 1)[1].split('- (void)dealloc', 1)[0]
        self.assertLess(reconcile.index('overlay.frames ='), reconcile.index('self.portal.ownsHidden = YES'))
        self.assertIn('ICRNeedsRestore(', reconcile)
        self.assertIn('if (((UIImageView *)host).image != self.transparent)', reconcile)

    def test_strict_ack_status_is_not_authority(self):
        wrapper = block(BRIDGE, 'ICDecorationReadEnvelope')
        self.assertIn('ICDecorationReadEnvelopeStatus(requestID, NULL)', wrapper)
        status = block(BRIDGE, 'ICDecorationReadEnvelopeStatus')
        for token in ('ICDBPrivatePlist', 'ICDBLock(root, NO)', 'ICDBUUID(raw[@"requestID"])',
                      'timeIntervalSince1970, 6)', 'a.st_dev == b.st_dev', 'a.st_ino == b.st_ino',
                      '[request[@"requestID"] isEqual:requestID]', 'return acknowledged ? raw : nil',
                      'valid && !acknowledged'):
            self.assertIn(token, status)
        read = block(ALBUM, 'ICADRead')
        self.assertIn('ICDecorationReadEnvelopeStatus(requestID, &awaiting)', read)
        waiting = read.split('if (!envelope) {', 1)[1].split('} else {', 1)[0]
        self.assertIn('ICADWaitAllowed(', waiting)
        for forbidden in ('ICADHistoryReset', 'ICADHistoryAdmit', 'ICADConfiguration =', 'ICADFrames =', 'ICADArmLease'):
            self.assertNotIn(forbidden, waiting)
        self.assertIn('ICADPendingRetries++ < 12', waiting)
        self.assertLess(read.index('ICADTicket(generation, ICADGeneration'), read.index('ICADHistoryAdmit'))
        changed = block(ALBUM, 'ICADChanged')
        self.assertIn('++ICADGeneration', changed)
        self.assertIn('NSUUID.UUID.UUIDString', changed)
        self.assertNotIn('ICADHistoryReset', changed)
        self.assertNotIn('ICADRevoke()', changed)

    def test_publisher_new_payload_new_ack_and_io_coalescing(self):
        publish = block(BRIDGE, 'ICDBPublish')
        for token in ('ICDBPayloadAck(previous != nil, samePayload', '[previous[@"material"] isEqual:material]',
                      'requestID && payloadAck', 'generation == ICDBGeneration', 'ICDecorationBridgeNeedsRequestNotification'):
            self.assertIn(token, publish)
        self.assertLess(publish.index('ICDecorationReadMaterial('), publish.index('ICDBLock('))
        request = block(BRIDGE, 'ICDecorationRequest')
        self.assertLess(request.index('if (retained)'), request.index('ICDBAtomicPlist'))
        self.assertIn('ICDBPrivatePlist(root, "request.plist"', request)
        self.assertIn('40 * NSEC_PER_MSEC', block(BRIDGE, 'ICDBSchedule'))

    def test_album_numeric_update_never_restore_all(self):
        refresh = block(ALBUM, 'ICADRefresh')
        self.assertNotIn('[state restore]', refresh)
        self.assertNotIn('ICADRestoreAll()', refresh)
        read = block(ALBUM, 'ICADRead')
        self.assertNotIn('if (changed) { ICADRestoreAll()', read)
        decorate = block(ALBUM, 'ICADDecorateLayer')
        self.assertIn('snapshot.spin != spin || !existing', decorate)
        self.assertIn('ICDecorationAdvancePhase(', decorate)
        self.assertIn('BOOL sameFrames = snapshot.frames == frames && snapshot.playback == playback && snapshot.synchronizedPlayback == syncPlayback', decorate)
        self.assertIn('if (sameFrames && (frames.images.count < 2 || owned)) return', decorate)
        self.assertIn('layer.contents != snapshot.appliedContents', decorate)
        self.assertIn('if (existing && !owned) return', decorate)

    def test_layout_continuity_and_structural_safety(self):
        layout = block(ALBUM, 'ICADLayout')
        self.assertIn('ICADBefore(object, NO)', layout)
        before = block(ALBUM, 'ICADBefore')
        fast = before.split('if (!structural', 1)[1].split('[state restore];', 1)[0]
        self.assertIn('ICADFresh() && ICADMatch(object)', fast)
        self.assertIn('ICADPrepareNativeLayout(state)', fast)
        prepare = block(ALBUM, 'ICADPrepareNativeLayout')
        self.assertIn('[snapshot prepareOpacityForNativeLayout]', prepare)
        self.assertNotIn('restoreOpacity', prepare)
        self.assertNotIn('restoreHeartbeat', prepare)
        opacity_prepare = ALBUM.split('- (void)prepareOpacityForNativeLayout {', 1)[1].split('\n- (void)restoreOpacity', 1)[0]
        self.assertIn('layer.opacity = self.originalOpacity', opacity_prepare)
        restore_opacity = ALBUM.split('- (void)restoreOpacity {', 1)[1].split('\n- (void)applyOpacity', 1)[0]
        self.assertIn('[self restoreHeartbeat]', restore_opacity)
        self.assertIn('[CATransaction setDisableActions:YES]', layout)
        self.assertNotIn('restoreContents', fast)
        self.assertNotIn('restoreRotation', fast)
        for hook in ('ICADImage', 'ICADMove', 'ICADPackage'):
            self.assertIn('ICADBefore(object, YES)', block(ALBUM, hook))
        apply = block(ALBUM, 'ICADApply')
        for token in ('if (!package) { [state restore]; return; }', '!snapshot.seen',
                      'objc_getAssociatedObject(snapshot.layer, &ICADLayerKey) != snapshot',
                      'depth <= 7', '20 - next.count', 'ICADVisit(depth, atDepth, total)'):
            self.assertIn(token, apply)
        self.assertIn('snapshot.state != state', block(ALBUM, 'ICADOwn'))

    def test_view_setters_change_only_affected_animation(self):
        rotation = MEDIA.split('- (void)updateRotation {', 1)[1].split('- (void)updateOpacity', 1)[0]
        opacity = MEDIA.split('- (void)updateOpacity {', 1)[1].split('- (void)updateAnimations', 1)[0]
        for method in (rotation, opacity):
            self.assertIn('ICDMAnimationChange(', method)
            self.assertIn('ICDMPhase(', method)
            self.assertNotIn('ICDMContentsKey', method)
        contents = MEDIA.split('- (void)updateContents {', 1)[1].split('- (void)updateRotation', 1)[0]
        self.assertLess(contents.index('self.animatedFrames == self.frames'), contents.index('removeAnimationForKey'))
        self.assertNotIn('removeAllAnimations', MEDIA + ALBUM + RECORDING)


if __name__ == '__main__':
    unittest.main(verbosity=2)
