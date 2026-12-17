#!/usr/bin/env python3
"""Executable regression tests for the pure production video policy helpers."""
from pathlib import Path
import re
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
    /* Empty overrides preserve common Main material; explicit Compact/Expanded
     * selections must never collide with notification Main=4, even for one UUID. */
    for (int small=0; small<2; ++small) for (int inside=0; inside<2; ++inside) {
        int compact=ICVBMaterialScopeForRole(1,small);
        int expanded=ICVBMaterialScopeForRole(2,inside);
        int compactExpected=small?1:4;
        int expandedExpected=inside?2:4;
        if (compact!=compactExpected || expanded!=expandedExpected) return 14;
        if (small && compact==4) return 15;
        if (inside && expanded==4) return 16;
        if (small && inside && compact==expanded) return 17;
        /* The notification and lock-screen selections ignore override flags. */
        for (int role=3; role<=5; ++role)
            if (ICVBMaterialScopeForRole(role,small)!=role) return 18;
    }
    for (int override=0; override<2; ++override)
        if (ICVBMaterialScopeForRole(0,override)!=-1 ||
            ICVBMaterialScopeForRole(-1,override)!=-1 ||
            ICVBMaterialScopeForRole(6,override)!=-1) return 19;
    return 0;
}
'''

def function(signature):
    start = S.index(signature)
    opening = S.index('{', start)
    depth = 0
    for pos in range(opening, len(S)):
        depth += (S[pos] == '{') - (S[pos] == '}')
        if depth == 0:
            return S[start:pos + 1]
    raise AssertionError(f'unclosed production helper: {signature}')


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

    def test_material_scope_resolves_before_cache_and_load(self):
        resolver = function("static ICVideoBackgroundScope ICVBSelectionScopeForRole(")
        self.assertIn("ICVideoBackgroundSelectedIDForIndependentScope(settings,role)", resolver)
        self.assertIn("ICVBMaterialScopeForRole((int)role,hasOverride)", resolver)
        self.assertNotIn("sharedBackground", resolver)
        reader = function("static void ICVBRead(void) {")
        self.assertIn("NSString *identifier=ICVideoBackgroundSelectedIDForIndependentScope(settings,scope)", reader)
        self.assertIn("ICVBLoad(storageScope,identifier,previous[key]", reader)
        self.assertIn("ICVideoBackgroundScope storageScope=scope", reader)
        self.assertNotIn("storageScope=ICVideoBackgroundScopeShared", reader)
        host = function("static ICVBMedia *ICVBForHost(")
        self.assertIn("ICVBSelectionScopeForRole(ICVBConfig,role)", host)
        self.assertIn("ICVideoBackgroundSelectedIDForIndependentScope(ICVBConfig,scope)", host)
        self.assertIn("NSNumber *key=@(scope)", host)

if __name__ == "__main__":
    unittest.main(verbosity=2)
