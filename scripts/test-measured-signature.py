#!/usr/bin/env python3
"""Execute the pure-C measured size predicate; source contracts are static only.
No UIKit/private-framework/device execution or six-player certification."""
import ctypes
import math
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
TWEAK = (ROOT / 'src/Tweak.m').read_text()

class MeasuredSignature(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('C compiler required; tests must not silently skip')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-measured-')
        source = pathlib.Path(cls.temp.name) / 'wrapper.c'
        source.write_text('#include "ICMeasuredSignature.h"\nint check(double w,double h){return ICMeasuredWaveformSize(w,h);}\n')
        library = pathlib.Path(cls.temp.name) / 'check.so'
        subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                        '-I', str(ROOT / 'src'), str(source), '-lm', '-o', str(library)], check=True)
        cls.lib = ctypes.CDLL(str(library))
        cls.lib.check.argtypes = [ctypes.c_double, ctypes.c_double]
        cls.lib.check.restype = ctypes.c_int

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_measured_dance_sizes(self):
        for w in (2.0, 22.0):
            self.assertTrue(self.lib.check(w, 22))
            self.assertTrue(self.lib.check(w + .005, 21.995))

    def test_not_other_sample_features_or_artwork(self):
        for size in ((17,22), (26,22), (45,22), (22,17), (22,26), (56,56), (38,38), (0,22), (2,0)):
            self.assertFalse(self.lib.check(*size), size)

    def test_tolerance_is_narrow_not_scale_or_wide_range(self):
        for size in ((2.02,22), (22.02,22), (2,22.02), (4,44), (44,44), (1,11), (-2,22), (200,22)):
            self.assertFalse(self.lib.check(*size), size)

    def test_nonfinite_rejected(self):
        for invalid in (math.nan, math.inf, -math.inf):
            self.assertFalse(self.lib.check(invalid,22))
            self.assertFalse(self.lib.check(2,invalid))

class NativeSourceContracts(unittest.TestCase):
    def test_exact_host_entries_and_no_system_frame_hook(self):
        for name in ('SAUIElementView','_SAUIProvidedViewContainerView'):
            self.assertIn('ICInstallLayoutHook(@"' + name + '"', TWEAK)
        self.assertNotIn('@selector(setFrame:)', TWEAK)
        self.assertIn('if (!local)', TWEAK)
        self.assertIn('class_addMethod(cls, selector', TWEAK)
        self.assertIn('method_setImplementation(local, replacement)', TWEAK)

    def test_per_hook_per_receiver_recursion_not_global_suppression(self):
        self.assertIn('call->object == identity && call->hook == hook', TWEAK)
        self.assertRegex(TWEAK, r'@finally\s*\{\s*ICLayoutStack = call\.previous;')
        self.assertIn('ICOriginalProvidedLayout, (IMP)ICProvidedLayoutSubviews', TWEAK)

    def test_direct_parent_signature_and_not_view_backing_layer(self):
        measured = TWEAK.split('static BOOL ICIsMeasuredProvidedLayer(',1)[1].split('static NSArray<ICAttachment *> *ICFindAttachments',1)[0]
        for token in ('ICMeasuredWaveformSize', 'layer.superlayer.delegate', 'isKindOfClass:ICProvidedHostClass',
                      '((UIView *)parent).layer != layer.superlayer', '!([layer.delegate',):
            if token == '!([layer.delegate':
                self.assertIn('![layer.delegate isKindOfClass:UIView.class]', measured)
            else:
                self.assertIn(token, measured)

    def test_measured_requires_positive_identity_not_size_plus_global_playback(self):
        gate = TWEAK.split('static BOOL ICHostSaysMusic(',1)[1].split('static CGRect ICNativeFrame(',1)[0]
        measured = gate.split('if (measured) {',1)[1].split('\n    }',1)[0]
        self.assertIn('return positive;', measured)
        self.assertNotIn('ICHostHasLargeRemoteAudioLayer', measured)
        self.assertIn('explicit-deny', gate)
        self.assertIn('depth < 6', gate)
        self.assertIn('SBSystemApertureContainerView', gate)

    def test_readiness_and_exact_restoration(self):
        apply = TWEAK.split('static void ICApplyNative(',1)[1].split('#pragma mark',1)[0]
        self.assertLess(apply.index('if (!ICPresentationReady(state))'), apply.index('a.layer.hidden = YES'))
        self.assertIn('record.hidden = a.layer.hidden', apply)
        self.assertIn('record.layer.hidden = record.hidden', TWEAK)
        self.assertNotIn('layer.hidden = NO', TWEAK)
        self.assertIn('ICSubtreeHasLargeRemoteLayer(layer)', TWEAK)
        self.assertIn('CGRectGetMinX(r) < CGRectGetMidX(host.bounds)', TWEAK)
        self.assertIn('CGRectContainsRect(CGRectInset(host.bounds, -.5, -.5), r)', TWEAK)

    def test_measured_generic_subtree_cannot_hide_outside_the_output_rect(self):
        body = TWEAK.split('static BOOL ICMeasuredSubtreeSafe(',1)[1].split('static NSArray<ICAttachment *> *ICFindAttachments',1)[0]
        for token in ('budget = 96', 'depth >= 8 && children.count', 'return stack.count == 0',
                      'convertRect:layer.bounds toLayer:root',
                      'CGRectContainsRect(CGRectInset(root.bounds, -.5, -.5), rect)',
                      'ICIdentityKind(layer.delegate) < 0'):
            self.assertIn(token, body)
        self.assertIn('if (measured && !ICMeasuredSubtreeSafe(layer))', TWEAK)

    def test_animation_settings_connected(self):
        self.assertIn('view.rotatesImages = rotates', TWEAK)
        self.assertIn('view.rotationDuration = rotation', TWEAK)

if __name__ == '__main__':
    print('C numerical tests + static source contracts; NOT device tests.', flush=True)
    unittest.main(verbosity=2)
