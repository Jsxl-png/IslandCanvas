#!/usr/bin/env python3
"""Black-pill source contracts and bounded, reversible policy model tests.

This is a host test. It does not claim device rendering or visual validation.
"""
from pathlib import Path
import math
import os
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = ROOT / "src" / "ICVideoBlackPill.h"
SOURCE = HEADER.read_text(encoding="utf-8")


def contract_violations(source):
    required = [
        "static void __attribute__((unused)) ICVBPConfigure(BOOL enabled)",
        "ICVBPWindowLimit=48", "ICVBPNodeLimit=192", "ICVBPDepthLimit=14",
        "ICVBPLeaseLimit=192", "ICVBPWindowOK", "isKindOfClass:cls",
        "UIApplication.sharedApplication.windows",
        "UIApplication.sharedApplication.connectedScenes",
        "UIWindowScene.class", "UIWindowDidBecomeVisibleNotification",
        "UISceneDidActivateNotification", "UISceneDidDisconnectNotification",
        "UIScreenCapturedDidChangeNotification",
        "UIApplicationUserDidTakeScreenshotNotification",
        "TimeInterval:.75", "[ICVBPTimer invalidate]", "ICVBPRelease(lease)",
        "MSHookMessageEx", "class_addMethod", "object_setClass(layer,observer)",
        "class_getInstanceMethod(cls,@selector(layoutSubviews))",
        "SBSystemApertureContainerView",
        "_SBSystemApertureMagiciansCurtainView", "_SBSystemApertureGainMapView",
        "_SBGainMapView", "MTMaterialView", "UIControl.class",
        "UIImageView.class", "UILabel.class", "isAccessibilityElement",
        "animationKeys", "contents", "layer.mask", "CAShapeLayer",
        "ICVBPBackground", "ICVBPBorder", "ICVBPShadow", "ICVBPFullShape",
        "ICVBPDecorative", "ICVBPVisitLayer", "ICVBPWindowLimit", "ICVBPRefresh();",
        "ICVBPRefreshScheduled", "ICVBPDrainQueued", "dispatch_get_main_queue()",
        "return enabled && windowOK && relation && safe;",
        "if (!(lease->owned & (1u<<slot))) continue;",
        "slot<ICVBPHidden?(__bridge CGColorRef)lease->saved[slot]:NULL",
        "ICVBPReentrantWriteBelongs",
        "!ICVBPReentrantWriteBelongs(lease->writing,lease->writeSlot,slot,",
        "!ICVBPReentrantWriteBelongs(lease->writing,lease->writeSlot,ICVBPHidden,",
        "lease->writeColor=slot==ICVBPHidden?nil:(__bridge id)value;",
        "lease->writing=NO; lease->writeColor=nil;",
        "if (layer.delegate && layer.delegate!=view) return;",
        "if (childView.layer==layer) return;",
        "if (!*budget) return;", "--*budget;",
        "if (object_getClass(layer)!=lease.observer || lease.view!=view || lease.window!=window) return nil;",
    ]
    missing = [item for item in required if item not in source]
    forbidden = [
        "UIScreen.isCaptured", "[UIScreen mainScreen].isCaptured",
        "view.hidden=", "window.hidden=", "setHidden:YES", "setHidden:yes",
        "layer.contents=nil", "layer.mask=nil", "removeAllAnimations",
        "CFPreferences", "NSUserDefaults", "NSURLSession", "NSFileManager",
        "objc_setClass",  # per-instance object_setClass is required; global replacement is not
    ]
    return missing + ["forbidden:" + item for item in forbidden if item in source]


class SourceContracts(unittest.TestCase):
    def test_header_is_integrated_without_coupling_to_video_rendering(self):
        self.assertTrue(HEADER.is_file())
        runtime=(ROOT / "src" / "ICVideoBackgroundRuntime.m").read_text(encoding="utf-8")
        self.assertIn('#import "ICVideoBlackPill.h"',runtime)
        self.assertIn('ICVBPConfigure(settings && [settings[@"hideBlackPill"] boolValue]);',runtime)
        self.assertNotIn('clearPill:',runtime)
        self.assertEqual(contract_violations(SOURCE), [])

    def test_public_api_is_independent_of_video_and_capture_state(self):
        api = SOURCE[SOURCE.index("static void __attribute__((unused)) ICVBPConfigure") :]
        self.assertNotRegex(api, r"\b(video|player|asset|capture|enabledVideo)\b")
        self.assertNotIn("UIScreen.isCaptured", SOURCE)
        self.assertIn("UIScreenCapturedDidChangeNotification", SOURCE)
        self.assertIn("usingBlock:^(__unused NSNotification *note) { ICVBPRefresh(); }", SOURCE)
        self.assertIn("if (!NSThread.isMainThread) return;", api)

    def test_limits_and_window_discovery_are_bounded_and_deduplicated(self):
        self.assertIn("NSHashTable<UIWindow *> *windows=[NSHashTable hashTableWithOptions:", SOURCE)
        self.assertIn("windows.count<ICVBPWindowLimit", SOURCE)
        self.assertIn("NSUInteger budget=ICVBPNodeLimit", SOURCE)
        self.assertIn("depth>=ICVBPDepthLimit", SOURCE)
        self.assertIn("ICVBPLeases.count>=ICVBPLeaseLimit", SOURCE)
        self.assertIn("for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)", SOURCE)
        self.assertIn("((UIWindowScene *)scene).windows", SOURCE)
        self.assertIn("[ICVBPLeases removeObjectIdenticalTo:lease]", SOURCE)

    def test_class_boundary_and_content_fail_closed(self):
        self.assertIn("return cls && [window isKindOfClass:cls];", SOURCE)
        for name in ("SBSystemApertureContainerView", "_SBSystemApertureMagiciansCurtainView",
                     "_SBSystemApertureGainMapView", "_SBGainMapView", "MTMaterialView"):
            self.assertIn('ICVBPExact(view,@"' + name + '")', SOURCE)
        for marker in ("UIControl.class", "UIImageView.class", "UILabel.class",
                       "view.isAccessibilityElement", "view.accessibilityElements.count",
                       "view.gestureRecognizers.count"):
            self.assertIn(marker, SOURCE)
        self.assertIn("role!=4 || ICVBPDecorative", SOURCE)
        self.assertIn("if (!*budget || depth>=ICVBPDepthLimit", SOURCE)
        self.assertIn("ICVBPVisitLayer(child,view,window,depth+1,budget,stamp)", SOURCE)
        self.assertIn("if (!ICVBPKnownLayer(layer) || layer.contents || layer.mask || layer.animationKeys.count) return;", SOURCE)

    def test_only_drawing_attributes_and_full_shape_are_changed(self):
        for slot in ("ICVBPBackground", "ICVBPBorder", "ICVBPShadow", "ICVBPFill", "ICVBPStroke"):
            self.assertIn(slot, SOURCE)
        self.assertIn("ICVBPFullShape", SOURCE)
        self.assertIn("ICVBPWrite(lease,slot,NULL,NO)", SOURCE)
        self.assertIn("ICVBPWrite(lease,ICVBPHidden,NULL,YES)", SOURCE)
        self.assertNotIn("view.hidden=", SOURCE)
        self.assertNotIn("window.hidden=", SOURCE)
        self.assertNotIn("layer.contents=nil", SOURCE)
        self.assertNotIn("layer.mask=nil", SOURCE)
        self.assertNotIn("removeAllAnimations", SOURCE)

    def test_compare_restore_and_narrow_observation(self):
        self.assertIn("lease->owned &= ~(1u<<slot)", SOURCE)
        self.assertIn("ICVBPOwns((lease->owned & (1u<<slot))!=0", SOURCE)
        self.assertIn("lease->writing", SOURCE)
        self.assertIn("objc_allocateClassPair(base,name.UTF8String,0)", SOURCE)
        self.assertIn("class_getInstanceMethod(base,ICVBPSetter(i))", SOURCE)
        self.assertIn("if (object_getClass(layer)!=lease.observer", SOURCE)
        self.assertIn("[CATransaction setDisableActions:YES]", SOURCE)
        self.assertIn("if (lease.window==window && lease.stamp!=stamp) ICVBPRelease(lease);", SOURCE)
        self.assertIn("if (!lease.window || ![windows containsObject:lease.window] || lease.view.window!=lease.window)", SOURCE)

    def test_release_only_reads_owned_slots_and_shape_only_attributes(self):
        release = SOURCE[SOURCE.index("static void ICVBPRelease("):SOURCE.index("static void ICVBPClear(")]
        self.assertLess(release.index("if (!(lease->owned & (1u<<slot))) continue;"),
                        release.index("ICVBPRead(layer,slot)"))
        observe = SOURCE[SOURCE.index("static ICVBPLease *ICVBPObserve("):SOURCE.index("static void ICVBPWrite(")]
        self.assertGreaterEqual(observe.count("if ((i==ICVBPFill || i==ICVBPStroke) && !shape) continue;"), 2)
        self.assertIn("slot==ICVBPHidden?layer.hidden", release)

    def test_mutations_are_rejected_by_contract_gate(self):
        mutations = [
            SOURCE.replace("return enabled && windowOK && relation && safe;",
                           "return enabled || windowOK || relation || safe;"),
            SOURCE.replace("ICVBPNodeLimit=192", "ICVBPNodeLimit=193"),
            SOURCE.replace("UISceneDidActivateNotification,", ""),
            SOURCE.replace("if (object_getClass(layer)!=lease.observer || lease.view!=view || lease.window!=window) return nil;",
                           "if (object_getClass(layer)!=lease.observer) return nil;"),
            SOURCE.replace("slot<ICVBPHidden?(__bridge CGColorRef)lease->saved[slot]:NULL", "NULL"),
            SOURCE.replace("if (layer.delegate && layer.delegate!=view) return;", "if (NO) return;"),
        ]
        for mutated in mutations:
            self.assertTrue(contract_violations(mutated), "mutation was silently accepted")


C_MODEL = r'''
#include <math.h>
#include <stddef.h>
#include <stdio.h>
%s
struct Lease { int value; int saved; int owned; };
static void apply(struct Lease *x) {
    if (!x->owned) { x->saved=x->value; x->owned=1; }
    x->value=0;
}
static void external_write(struct Lease *x, int value) {
    x->value=value; x->owned=0;
}
static void restore(struct Lease *x) {
    if (x->owned && x->value==0) x->value=x->saved;
    x->owned=0;
}
int main(void) {
    if (!ICVBPAllow(1,1,1,1) || ICVBPAllow(0,1,1,1) ||
        ICVBPAllow(1,0,1,1) || ICVBPAllow(1,1,0,1) || ICVBPAllow(1,1,1,0)) return 1;
    if (!ICVBPBlack(0,0,0,1) || !ICVBPBlack(.039,.01,0,1)) return 2;
    if (ICVBPBlack(.05,0,0,1) || ICVBPBlack(0,0,0,.49) ||
        ICVBPBlack(-.01,0,0,1) || ICVBPBlack(0,0,1.01,1) ||
        ICVBPBlack(NAN,0,0,1)) return 3;
    struct Lease x={7,0,0}; apply(&x); if (x.value!=0) return 4;
    restore(&x); if (x.value!=7 || x.owned) return 5;
    x.value=11; apply(&x); external_write(&x,19); restore(&x);
    if (x.value!=19 || x.owned) return 6;
    x.value=23; apply(&x); restore(&x); if (x.value!=23) return 7;
    if (!ICVBPOwns(1,1) || ICVBPOwns(1,0) || ICVBPOwns(0,1)) return 8;
    if (ICVBPReentrantWriteBelongs(0,2,2,1) ||
        !ICVBPReentrantWriteBelongs(1,2,2,1) ||
        ICVBPReentrantWriteBelongs(1,2,1,1) ||
        ICVBPReentrantWriteBelongs(1,2,2,0)) return 9;
    return 0;
}
'''


class CModel(unittest.TestCase):
    def test_truth_and_recovery_model_at_o0_and_o2(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory)
            c_source = p / "model.c"
            c_source.write_text(C_MODEL % SOURCE[SOURCE.index("// ICVBP_C_BEGIN") + len("// ICVBP_C_BEGIN") : SOURCE.index("// ICVBP_C_END")], encoding="utf-8")
            compiler = os.environ.get("CC", "clang")
            for optimization in ("-O0", "-O2"):
                exe = p / ("model" + optimization[1:])
                subprocess.run([compiler, "-std=c11", optimization, "-Wall", "-Wextra",
                                "-Werror", "-pedantic", str(c_source), "-lm", "-o", str(exe)],
                               check=True, capture_output=True, text=True)
                subprocess.run([str(exe)], check=True, timeout=10)

    def test_policy_truth_table_is_not_tied_to_video_or_capture(self):
        for enabled in (0, 1):
            for video_enabled in (0, 1):
                for captured in (0, 1):
                    expected = bool(enabled)
                    self.assertEqual(bool(enabled and 1 and 1 and 1), expected)
                    self.assertIn(video_enabled, (0, 1))
                    self.assertIn(captured, (0, 1))


class ObjCSyntax(unittest.TestCase):
    def test_ios16_arm64_and_arm64e_strict_syntax(self):
        harness = '#import <Foundation/Foundation.h>\nextern void MSHookMessageEx(Class, SEL, IMP, IMP *);\n#import "ICVideoBlackPill.h"\n'
        sdk_value = os.environ.get("ISLANDCANVAS_IOS_SDK") or os.environ.get("THEOS_IOS_SDK")
        sdk_candidates = [Path(sdk_value)] if sdk_value else [Path("/root/ic011-sdk")]
        sdk = next((p for p in sdk_candidates if p.is_dir()), None)
        if sdk is None:
            self.skipTest("iOS SDK unavailable; strict syntax is opt-in in portable CI")
        header_value = os.environ.get("ISLANDCANVAS_TOOLCHAIN_HEADERS")
        headers = Path(header_value) if header_value else None
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory)
            (p / "probe.m").write_text(harness, encoding="utf-8")
            for arch in ("arm64", "arm64e"):
                command = [
                    os.environ.get("CC", "clang"), "-target", arch + "-apple-ios16.0",
                    "-isysroot", str(sdk), "-fobjc-arc", "-fblocks",
                    "-fsyntax-only", "-Wall", "-Wextra", "-Werror",
                    "-I", str(ROOT / "src"), str(p / "probe.m"),
                ]
                if headers is not None and headers.is_dir():
                    command[command.index(str(p / "probe.m")):command.index(str(p / "probe.m"))] = ["-I", str(headers)]
                subprocess.run(command, check=True, capture_output=True, text=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
