#!/usr/bin/env python3
"""Execute native-circle C policy/geometry; NOT UIKit/CALayer/device coverage.

Runtime target discovery, mask ownership and lifecycle wiring are intentionally
not source-string contracts: the parent patch is still landing. A passing run
proves the header behavior and preference label only, not native rendering.
"""
from pathlib import Path
import itertools
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = (ROOT / "src/ICAlbumReplacementPolicy.h").read_text()

HARNESS = r'''
#include <float.h>
#include <math.h>
#include <stdio.h>
#include "policy.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line=%d: %s\n", __LINE__, #x); return 1; } } while (0)
static int near(double a, double b) { return fabs(a-b) < 1e-9; }
int main(void) {
    /* All gates are mandatory. Replacement/no material must NOT gate shape. */
    for (unsigned bits=0; bits<128; ++bits) {
        int fresh=!!(bits&1), enabled=!!(bits&2), module=!!(bits&4);
        int expanded=!!(bits&8), left=!!(bits&16), side=!!(bits&32), circle=!!(bits&64);
        int expected=fresh && enabled && module && expanded && left && !side && circle;
        for (int replacement=0; replacement<2; ++replacement)
        for (int frames=0; frames<2; ++frames) {
            CHECK(!!ICAlbumNativeCircleAllowed(fresh,enabled,module,expanded,left,side,circle)==expected);
        }
    }
    ICAlbumNativeCircleGeometry p=ICAlbumNativeCircleBounds(10,20,120,80);
    CHECK(p.valid && p.x==30 && p.y==20 && p.diameter==80);
    p=ICAlbumNativeCircleBounds(-7,-11,80,120);
    CHECK(p.valid && p.x==-7 && p.y==9 && p.diameter==80);
    /* Exact square package box converted into non-square root-local coords. */
    p=ICAlbumNativeCircleBounds(22,18,96,96);
    CHECK(p.valid && p.x==22 && p.y==18 && p.diameter==96);
    for (int w=1; w<=64; ++w) for (int h=1; h<=64; ++h) {
        double x=-13.5, y=7.25, width=w/2., height=h/2.;
        p=ICAlbumNativeCircleBounds(x,y,width,height);
        CHECK(p.valid && p.diameter==fmin(width,height));
        CHECK(near(p.x+p.diameter/2,x+width/2));
        CHECK(near(p.y+p.diameter/2,y+height/2));
        CHECK(p.x>=x && p.y>=y && p.x+p.diameter<=x+width && p.y+p.diameter<=y+height);
    }
    const double invalid[]={NAN,INFINITY,-INFINITY};
    for (unsigned i=0; i<sizeof invalid/sizeof invalid[0]; ++i) {
        CHECK(!ICAlbumNativeCircleBounds(invalid[i],0,80,80).valid);
        CHECK(!ICAlbumNativeCircleBounds(0,invalid[i],80,80).valid);
        CHECK(!ICAlbumNativeCircleBounds(0,0,invalid[i],80).valid);
        CHECK(!ICAlbumNativeCircleBounds(0,0,80,invalid[i]).valid);
    }
    CHECK(!ICAlbumNativeCircleBounds(0,0,0,80).valid);
    CHECK(!ICAlbumNativeCircleBounds(0,0,80,-1).valid);
    CHECK(!ICAlbumNativeCircleBounds(DBL_MAX,0,DBL_MAX,80).valid);
    CHECK(!ICAlbumNativeCircleBounds(0,DBL_MAX,80,DBL_MAX).valid);
    CHECK(!ICAlbumNativeCircleBounds(DBL_MAX,0,1,80).valid);
    CHECK(ICAlbumCircleRadius(80,80)==40);
    CHECK(ICAlbumCircleRadius(120,80)==0); /* old square-only helper unchanged */
    CHECK(ICAlbumCircleRadius(80,80.5)==0);
    return 0;
}
'''


def execute(header, optimization):
    compiler = os.environ.get("CC") or shutil.which("clang-16") or shutil.which("cc")
    if not compiler:
        raise RuntimeError("C compiler required (clang-16 or CC)")
    with tempfile.TemporaryDirectory(prefix="album-native-circle-") as directory:
        path = Path(directory)
        (path / "policy.h").write_text(header)
        (path / "test.c").write_text(HARNESS)
        build = subprocess.run([compiler, "-std=c11", "-Wall", "-Wextra", "-Werror",
                                optimization, str(path / "test.c"), "-lm", "-o", str(path / "test")],
                               capture_output=True, text=True)
        if build.returncode:
            raise RuntimeError(build.stderr)
        return subprocess.run([str(path / "test")], capture_output=True, text=True)


class NativeCircleTests(unittest.TestCase):
    def test_production_helpers_O0_O2(self):
        for optimization in ("-O0", "-O2"):
            with self.subTest(optimization=optimization):
                result = execute(HEADER, optimization)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_behavioral_mutations_are_rejected(self):
        mutations = [
            ("expanded && left && !side && circle", "expanded && left && side && circle"),
            ("double diameter = fmin(width, height)", "double diameter = fmax(width, height)"),
            ("x + (width - diameter) / 2", "x + (width - diameter) / 4"),
        ]
        for original, replacement in mutations:
            with self.subTest(mutation=original):
                self.assertEqual(HEADER.count(original), 1)
                result = execute(HEADER.replace(original, replacement), "-O2")
                self.assertNotEqual(result.returncode, 0, "mutant escaped behavior tests")

    def test_expanded_preference_label_and_default(self):
        with (ROOT / "prefs/Resources/ExpandedAlbumStyle.plist").open("rb") as stream:
            preferences = plistlib.load(stream)
        switches = [item for item in preferences["items"] if item.get("key") == "albumExpandedCircle"]
        self.assertEqual(len(switches), 1)
        self.assertEqual(switches[0]["label"], "圆形专辑")
        self.assertIs(switches[0]["default"], False)
        self.assertEqual(switches[0]["defaults"], "com.jsxl.islandcanvas.decorations")


if __name__ == "__main__":
    print("Scope: actual C header behavior + plist; runtime mask wiring NOT verified; no UIKit/device execution.", flush=True)
    unittest.main(verbosity=2)
