#!/usr/bin/env python3
"""Closed scalar waveform-diagnostic vocabulary; no UIKit execution/device claim."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = ROOT / 'Shared/ICWaveformDiagnostics.h'

C_SOURCE = r'''
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "Shared/ICWaveformDiagnostics.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "failed: %s\n", #x); return 1; } } while (0)
int main(void) {
    const char *names[] = {"not-sampled","pass","view-control","view-budget",
        "layer-nonfinite","layer-nonpositive","layer-outside","layer-depth","layer-budget"};
    const char *reasons[] = {NULL,NULL,
        "expanded-waveform-subtree-view-control","expanded-waveform-subtree-view-budget",
        "expanded-waveform-subtree-layer-nonfinite","expanded-waveform-subtree-layer-nonpositive",
        "expanded-waveform-subtree-layer-outside","expanded-waveform-subtree-layer-depth",
        "expanded-waveform-subtree-layer-budget"};
    for (unsigned i=0; i<9; ++i) {
        CHECK(ICWName(i) && !strcmp(ICWName(i), names[i]));
        const char *reason = ICWHealthReason(i);
        CHECK((!reason && !reasons[i]) || (reason && reasons[i] && !strcmp(reason,reasons[i])));
    }
    CHECK(!ICWName(9) && !ICWHealthReason(9));
    const uint16_t bits[] = {ICWLocalFinite, ICWLocalPositive, ICWBoundsRead, ICWBoundsEmpty,
        ICWChildren, ICWContentsRead, ICWContents, ICWOutsideMinX, ICWOutsideMaxX,
        ICWOutsideMinY, ICWOutsideMaxY};
    uint16_t combined = 0;
    for (unsigned i=0; i<sizeof(bits)/sizeof(*bits); ++i) {
        CHECK(bits[i] == ((uint16_t)1u << i));
        CHECK((combined & bits[i]) == 0);
        combined |= bits[i];
    }
    CHECK(combined == 2047u);
    CHECK(ICWScalarValid("subtreeSampleTimestamp",1797083882.5));
    CHECK(!ICWScalarValid("subtreeSampleTimestamp",0));
    CHECK(!ICWScalarValid("subtreeSampleTimestamp",4294967296.0));
    CHECK(!ICWScalarValid("subtreeSampleTimestamp",NAN));
    CHECK(ICWScalarValid("subtreeViews",64) && !ICWScalarValid("subtreeViews",65));
    CHECK(ICWScalarValid("subtreeLayers",96) && !ICWScalarValid("subtreeLayers",97));
    CHECK(ICWScalarValid("subtreeDepth",8) && !ICWScalarValid("subtreeDepth",9));
    CHECK(ICWScalarValid("subtreeFlags",2047) && !ICWScalarValid("subtreeFlags",2048));
    CHECK(!ICWScalarValid("subtreeViews",1.5));
    CHECK(!ICWScalarValid("unknown",1));
    CHECK(!ICWScalarValid(NULL,1));
    puts("waveform diagnostic vocabulary and bounds passed");
    return 0;
}
'''

class WaveformDiagnostics(unittest.TestCase):
    def test_production_c_header_at_o0_and_o2(self):
        compiler = shutil.which('cc') or shutil.which('gcc')
        if not compiler:
            self.fail('cc/gcc is required; do not replace execution with a model')
        with tempfile.TemporaryDirectory(prefix='ic-waveform-diag-') as directory:
            src = Path(directory) / 'check.c'
            src.write_text(C_SOURCE)
            for optimization in ('-O0', '-O2'):
                exe = Path(directory) / ('check-' + optimization[2:])
                built = subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror',
                    '-pedantic', optimization, '-I', str(ROOT), str(src), '-lm', '-o', str(exe)],
                    text=True, capture_output=True)
                self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                result = subprocess.run([str(exe)], text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn('passed', result.stdout)

    def test_only_closed_scalar_contracts_are_declared(self):
        text = HEADER.read_text()
        for token in ('ICWViewControl', 'ICWViewBudget', 'ICWLayerNonfinite',
                      'ICWLayerNonpositive', 'ICWLayerOutside', 'ICWLayerDepth',
                      'ICWLayerBudget', 'ICWOutsideMinX', 'ICWOutsideMaxX',
                      'ICWOutsideMinY', 'ICWOutsideMaxY', 'ICWScalarValid'):
            self.assertIn(token, text)
        self.assertNotRegex(text, r'UIView|CALayer|NSStringFromClass|description|NSLog|path|bundle|song')

if __name__ == '__main__':
    unittest.main(verbosity=2)
