#!/usr/bin/env python3
"""Executable regression tests for the pure production video policy helpers."""
from pathlib import Path
import subprocess
import tempfile
import unittest

R = Path(__file__).resolve().parents[1]
S = (R / "src/ICVideoBackgroundRuntime.m").read_text()
POLICY = R / "Shared/ICVideoBackgroundPolicy.h"

C = r'''#include <math.h>
#include "ICVideoBackgroundPolicy.h"
int main(void) {
    /* Freshness boundaries and destructive negative cases. */
    if (!ICVBMediaPlayingIsFresh(10.0, 3.0)) return 1;
    if (ICVBMediaPlayingIsFresh(10.0001, 3.0)) return 2;
    if (ICVBMediaPlayingIsFresh(3.0, 4.0)) return 3;
    if (ICVBMediaPlayingIsFresh(NAN, 4.0) || ICVBMediaPlayingIsFresh(4.0, INFINITY)) return 4;
    if (ICVBMediaPlayingIsFresh(4.0, 0.0)) return 5;
    /* Trigger modes must fail closed on stale, stopped, or unidentified sources. */
    if (!ICVBTriggerAllows(0, 0, 0, 0, 0)) return 6;
    if (!ICVBTriggerAllows(1, 1, 1, 0, 0)) return 7;
    if (ICVBTriggerAllows(1, 0, 1, 1, 1) || ICVBTriggerAllows(1, 1, 0, 1, 1)) return 8;
    if (!ICVBTriggerAllows(2, 1, 1, 1, 1)) return 9;
    if (ICVBTriggerAllows(2, 1, 1, 0, 1) || ICVBTriggerAllows(2, 1, 1, 1, 0)) return 10;
    if (ICVBTriggerAllows(99, 1, 1, 1, 1)) return 11;
    /* Retain a decoder only for a selected item actively presented somewhere. */
    if (ICVBShouldParkPlayer(1, 1)) return 12;
    if (!ICVBShouldParkPlayer(1, 0) || !ICVBShouldParkPlayer(0, 1) || !ICVBShouldParkPlayer(0, 0)) return 13;
    return 0;
}
'''

class RuntimePolicy(unittest.TestCase):
    def test_production_c_helpers_at_o0_and_o2(self):
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / "probe.c"
            src.write_text(C)
            for opt in ("-O0", "-O2"):
                exe = Path(td) / ("probe" + opt[2:])
                subprocess.run(["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", opt,
                                "-I", str(POLICY.parent), str(src), "-lm", "-o", str(exe)], check=True)
                subprocess.run([str(exe)], check=True, timeout=5)

    def test_runtime_wires_policy_and_lifecycle_guards(self):
        self.assertIn("ICVBMediaPlayingIsFresh(CACurrentMediaTime(),ICVBMediaPlayingAt)", S)
        watchdog = S[S.index("ICVBWatchdog=[NSTimer"):S.index("ICVBWatchdog.tolerance", S.index("ICVBWatchdog=[NSTimer"))]
        self.assertIn("ICVBQueryMediaPlaying();", watchdog)
        self.assertIn("ICVBMaintain(wanted,activePlayers);", S)
        self.assertIn("ICVBShouldParkPlayer([wanted containsObject:key],[activePlayers containsObject:media])", S)
        pending = S[S.index("static void ICVBApplyPending("):S.index("static void ICVBTrackActivePlayer(")]
        self.assertIn("ICVBStatePowerMode(state)", pending)
        self.assertIn("ICVBTriggerAllowedForSource(state.sourceIdentifier)", pending)
        self.assertIn("current.completed=YES", S)
        self.assertIn("state.imageView.image=current.finalFrame", S)
        self.assertIn("if (media.completed) return YES", S)

if __name__ == "__main__":
    unittest.main(verbosity=2)
