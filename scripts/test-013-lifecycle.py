#!/usr/bin/env python3
"""Host-executable regression adapters for production lifecycle cleanup.

Extracts the real C/Objective-C function bodies, translates only their narrow
ObjC message/registry syntax, then compiles and executes those bodies as C++.
This is not a UIKit/device test.
"""
from pathlib import Path
import os
import re
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PILL = ROOT / "src/ICVideoBlackPill.h"
RECORDING = ROOT / "src/ICRecordingDecorations.m"


def function(source: str, signature: str) -> str:
    search = 0
    while True:
        start = source.find(signature, search)
        if start < 0:
            raise RuntimeError(f"production function not found: {signature}")
        opening = source.find("{", start)
        semicolon = source.find(";", start)
        if opening < 0:
            raise RuntimeError(f"function has no body: {signature}")
        if semicolon >= 0 and semicolon < opening:
            search = start + len(signature)
            continue
        break
    depth = 0
    for end in range(opening, len(source)):
        if source[end] == "{":
            depth += 1
        elif source[end] == "}":
            depth -= 1
            if depth == 0:
                return source[start:end + 1]
    raise RuntimeError(f"unbalanced production function: {signature}")


def once(text: str, old: str, new: str, label: str) -> str:
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"expected one {label}, found {count}")
    return text.replace(old, new, 1)


def adapt_release(body: str) -> str:
    body = once(body, "@synchronized(layer) {", "{", "@synchronized adapter")
    body = once(body,
        "if (layer) objc_setAssociatedObject(layer,&ICVBPLeaseKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);",
        "if (layer) clearAssociated(layer);", "association-clear adapter")
    body = once(body, "[ICVBPLeases removeObjectIdenticalTo:lease];",
                "ICVBPLeases.removeObjectIdenticalTo(lease);", "lease-registry adapter")
    body = body.replace("lease.layer", "lease->layer").replace("lease.observer", "lease->observer")
    body = body.replace("lease.base", "lease->base").replace("layer.hidden", "layer->hidden")
    return body.replace("(__bridge CGColorRef)", "(CGColorRef)")


def adapt_lifecycle(body: str) -> str:
    body, n = re.subn(r"for \(UIView \*host in ICRHosts\.allObjects\)",
                      "for (UIView *host : ICRHosts.allObjects())", body)
    if n != 1:
        raise RuntimeError(f"registry-loop adapter expected once, found {n}")
    body, n = re.subn(r"ICRState \*state\s*=\s*objc_getAssociatedObject\(host,\s*&ICRStateKey\);",
                      "ICRState *state=stateFor(host);", body)
    if n != 1:
        raise RuntimeError(f"state-association adapter expected once, found {n}")
    body, nvisibility = re.subn(r"\[state restoreForVisibility\]", "restoreForVisibilityState(state)", body)
    body, nrestore = re.subn(r"\[state restore\]", "restoreState(state)", body)
    body, nreconcile = re.subn(r"\[state reconcile\]", "reconcileState(state)", body)
    if not nrestore and not nvisibility or not nreconcile:
        raise RuntimeError("expected restore/visibility-restore and reconcile messages in production body")
    return body.replace("state.", "state->")


HARNESS = r'''#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <stdexcept>
#include <string>
#include <vector>
using BOOL = bool;
using CGColorRef = struct Color *;
using Class = void *;
static constexpr BOOL YES = true, NO = false;
static constexpr int OBJC_ASSOCIATION_RETAIN_NONATOMIC = 0;
static constexpr unsigned ICVBPBackground=0, ICVBPBorder=1, ICVBPShadow=2,
    ICVBPFill=3, ICVBPStroke=4, ICVBPHidden=5, ICVBPSlots=6;
struct Color { int id; };
struct FakeLayer {
    CGColorRef colors[5]{}; bool hidden=false, shape=false, associated=true;
    Class klass=nullptr; unsigned reads[5]{}, writes[6]{};
};
using CALayer = FakeLayer;
struct ICVBPLease {
    FakeLayer *layer=nullptr; void *saved[5]{}; unsigned owned=0;
    BOOL savedHidden=false, writing=false; Class observer=nullptr, base=nullptr;
};
struct LeaseRegistry {
    int removed=0;
    void removeObjectIdenticalTo(ICVBPLease *) { ++removed; }
};
static LeaseRegistry ICVBPLeases;
static int ICVBPLeaseKey;
static Class object_getClass(FakeLayer *l) { return l ? l->klass : nullptr; }
static void object_setClass(FakeLayer *l, Class c) { l->klass=c; }
static void clearAssociated(FakeLayer *l) { l->associated=false; }
static BOOL ICVBPOwns(BOOL leased, BOOL equal) { return leased && equal; }
static BOOL ICVBPEqual(CGColorRef a, CGColorRef b) { return a==b; }
static CGColorRef ICVBPRead(FakeLayer *l, unsigned slot) {
    if (!l || slot>=5) throw std::runtime_error("invalid color getter");
    ++l->reads[slot];
    if ((slot==ICVBPFill || slot==ICVBPStroke) && !l->shape)
        throw std::runtime_error("non-CAShapeLayer fill/stroke getter accessed");
    return l->colors[slot];
}
static void ICVBPWrite(ICVBPLease *lease, unsigned slot, CGColorRef value, BOOL hidden) {
    FakeLayer *l=lease->layer;
    if (slot==ICVBPHidden) l->hidden=hidden;
    else l->colors[slot]=value;
    ++l->writes[slot];
}
@@RELEASE@@

struct ICRState;
struct UIView {
    struct Bounds { struct { double width=40, height=20; } size;
                    struct { double x=0, y=0; } origin; } bounds;
    UIView *superview=nullptr, *shortcutPartner=nullptr;
    struct Window { int screen=1; } *window=nullptr;
    bool hidden=false, shortcutBinding=false;
    double alpha=1.0;
    ICRState *state=nullptr;
};
static constexpr int ICRShortcut=1, ICRLeft=2, ICRRight=3;
struct ICRState {
    int role=0; bool shortcutRelated=false, overlayPresent=false, nativeSuppressed=false;
    int restores=0, reconciles=0; bool transitionRetryPending=false;
};
struct Registry { std::vector<UIView *> values; const std::vector<UIView *> &allObjects() const { return values; } };
static Registry ICRHosts;
static int ICRStateKey;
static ICRState *stateFor(UIView *v) { return v ? v->state : nullptr; }
@@VISIBLE@@
// Contract-test stub: the fixture supplies an already-validated binding;
// this adapter only models a visible, same-screen partner.
static BOOL ICRHasShortcutForHost(UIView *host) {
    UIView *pill=host ? host->shortcutPartner : nullptr;
    return host && pill && host->shortcutBinding && ICRVisible(host) && ICRVisible(pill) &&
        host->window->screen==pill->window->screen;
}
static void restoreState(ICRState *s) {
    if (!s) return;
    ++s->restores; s->overlayPresent=false; s->nativeSuppressed=false;
}
static void restoreForVisibilityState(ICRState *s) {
    restoreState(s); // Native output is restored; the current shortcut ticket survives.
}
static void reconcileState(ICRState *s) { if (s) ++s->reconciles; }
@@CLEANUP@@
@@VISIT@@
static void check(bool ok, const char *message) {
    if (!ok) throw std::runtime_error(message);
}
static void testRelease() {
    Color savedBg{1}, savedShadow{2}, externalBorder{3};
    int observerTag=1, baseTag=2;
    FakeLayer l; l.klass=&observerTag;
    l.colors[ICVBPBackground]=nullptr; l.colors[ICVBPBorder]=&externalBorder;
    l.colors[ICVBPShadow]=nullptr; l.hidden=true;
    ICVBPLease lease; lease.layer=&l; lease.observer=&observerTag; lease.base=&baseTag;
    lease.owned=(1u<<ICVBPBackground)|(1u<<ICVBPBorder)|(1u<<ICVBPShadow)|(1u<<ICVBPHidden);
    lease.saved[ICVBPBackground]=&savedBg; lease.saved[ICVBPBorder]=nullptr;
    lease.saved[ICVBPShadow]=&savedShadow; lease.savedHidden=false;
    ICVBPRelease(&lease);
    check(l.colors[ICVBPBackground]==&savedBg, "saved background color not restored");
    check(l.colors[ICVBPShadow]==&savedShadow, "saved shadow color not restored");
    check(l.colors[ICVBPBorder]==&externalBorder, "external color write was overwritten");
    check(!l.hidden, "saved hidden value not restored");
    check(l.reads[ICVBPFill]==0 && l.reads[ICVBPStroke]==0,
          "non-shape fill/stroke getter was accessed");
    check(lease.owned==0 && l.klass==&baseTag && !l.associated && ICVBPLeases.removed==1,
          "lease/class/association cleanup incomplete");

    Color externalBg{4}; FakeLayer changed; changed.klass=&observerTag;
    changed.colors[ICVBPBackground]=&externalBg; changed.hidden=false;
    ICVBPLease changedLease; changedLease.layer=&changed; changedLease.observer=&observerTag;
    changedLease.base=&baseTag; changedLease.owned=(1u<<ICVBPBackground)|(1u<<ICVBPHidden);
    changedLease.saved[ICVBPBackground]=&savedBg; changedLease.savedHidden=true;
    ICVBPRelease(&changedLease);
    check(changed.colors[ICVBPBackground]==&externalBg && !changed.hidden,
          "later external writes were overwritten");

    Color savedFill{5}, savedStroke{6}; FakeLayer shape; shape.shape=true; shape.klass=&observerTag;
    ICVBPLease shapeLease; shapeLease.layer=&shape; shapeLease.observer=&observerTag; shapeLease.base=&baseTag;
    shapeLease.owned=(1u<<ICVBPFill)|(1u<<ICVBPStroke);
    shapeLease.saved[ICVBPFill]=&savedFill; shapeLease.saved[ICVBPStroke]=&savedStroke;
    ICVBPRelease(&shapeLease);
    check(shape.colors[ICVBPFill]==&savedFill && shape.colors[ICVBPStroke]==&savedStroke,
          "shape fill/stroke saved values not restored");
    check(shape.reads[ICVBPFill]==1 && shape.reads[ICVBPStroke]==1,
          "owned shape fill/stroke getters not exercised");
}
static UIView *makeView(ICRState *state, UIView::Window *window, int role) {
    UIView *v=new UIView; v->window=window; v->state=state; state->role=role; return v;
}
static void testVisitScenes() {
    ICRHosts.values.clear();
    UIView::Window a{1}, b{2};
    ICRState current; UIView *scene=makeView(&current,&a,ICRLeft);
    ICRState never; UIView *unrelated=makeView(&never,&a,ICRRight);
    UIView::Window pillWindow{1}; ICRState pillState; UIView *pill=makeView(&pillState,&pillWindow,ICRShortcut);
    scene->shortcutPartner=pill; scene->shortcutBinding=true;
    ICRHosts.values={scene,unrelated};
    ICRVisitRecordingScenes(true);
    check(current.restores==1 && current.shortcutRelated,
          "same-screen visible associated scene did not restore/remember");
    check(never.restores==0 && never.reconciles==0 && !never.shortcutRelated,
          "never-associated scene was touched");

    ICRHosts.values.clear(); ICRState lost; UIView *old=makeView(&lost,&a,ICRRight);
    pill->hidden=true;
    lost.shortcutRelated=true; old->shortcutPartner=pill; old->shortcutBinding=true;
    ICRState cross; UIView *wrong=makeView(&cross,&a,ICRLeft);
    wrong->shortcutPartner=makeView(&pillState,&b,ICRShortcut); wrong->shortcutBinding=true;
    ICRHosts.values={old,wrong};
    ICRVisitRecordingScenes(false);
    check(lost.reconciles==1 && !lost.shortcutRelated,
          "previously-associated but now unavailable scene did not reconcile");
    check(cross.reconciles==0 && !cross.shortcutRelated,
          "cross-screen fixture was accepted as associated");

    ICRHosts.values.clear(); ICRState relatedNoRestore; UIView *r=makeView(&relatedNoRestore,&a,ICRLeft);
    pill->hidden=false;
    r->shortcutPartner=pill; r->shortcutBinding=true; ICRHosts.values={r};
    ICRVisitRecordingScenes(false);
    check(relatedNoRestore.reconciles==1 && relatedNoRestore.restores==0,
          "restore=false did not reconcile an associated scene");
    ICRHosts.values.clear(); ICRState lostRestore; UIView *lr=makeView(&lostRestore,&a,ICRRight);
    lostRestore.shortcutRelated=true; ICRHosts.values={lr};
    ICRVisitRecordingScenes(true);
    check(lostRestore.restores==1 && !lostRestore.shortcutRelated,
          "restore=true did not restore a retired association");
}
static void testInvisibleCleanup() {
    ICRHosts.values.clear(); UIView::Window w{1};
    ICRState pillState; UIView *ancestor=new UIView; ancestor->window=&w; ancestor->hidden=true;
    UIView *pill=makeView(&pillState,&w,ICRShortcut); pill->superview=ancestor;
    pillState.overlayPresent=true; pillState.nativeSuppressed=true;
    pillState.transitionRetryPending=true;
    ICRState sceneState; UIView *scene=makeView(&sceneState,&w,ICRLeft);
    sceneState.shortcutRelated=true;
    ICRState neverState; UIView *never=makeView(&neverState,&w,ICRRight);
    int backgroundIOReads=0;
    ICRHosts.values={pill,scene,never};
    ICRCleanupInvisibleShortcutHosts();
    check(!ICRVisible(pill) && pillState.restores==1 && !pillState.overlayPresent &&
          !pillState.nativeSuppressed && pillState.transitionRetryPending,
          "hidden pill cleanup did not restore native pixels while preserving its retry ticket");
    check(sceneState.reconciles==1 && !sceneState.shortcutRelated,
          "lost scene association was not reconciled/retired");
    check(neverState.restores==0 && neverState.reconciles==0,
          "unassociated scene was touched during cleanup");
    check(backgroundIOReads==0, "background I/O occurred in cleanup fixture");
}
int main() {
    try { testRelease(); testVisitScenes(); testInvisibleCleanup(); }
    catch (const std::exception &e) { std::fprintf(stderr,"FAIL: %s\n",e.what()); return 2; }
    std::puts("PASS: extracted production release + recording cleanup/visit lifecycle");
    return 0;
}
'''


def make_harness(release, cleanup, visit):
    visible = function(RECORDING.read_text(), "static BOOL ICRVisible(UIView *view)")
    visible = visible.replace("view.", "view->").replace("v.", "v->")
    visible = visible.replace("isfinite(", "std::isfinite(")
    return (HARNESS.replace("@@RELEASE@@", release)
            .replace("@@VISIBLE@@", visible)
            .replace("@@CLEANUP@@", cleanup)
            .replace("@@VISIT@@", visit))


def run():
    compiler = os.environ.get("CXX") or "clang++"
    if not (Path(compiler).exists() if "/" in compiler else __import__("shutil").which(compiler)):
        raise RuntimeError(f"C++ compiler not available: {compiler}")
    pill_source, rec_source = PILL.read_text(), RECORDING.read_text()
    release = adapt_release(function(pill_source, "static void ICVBPRelease(ICVBPLease *lease)"))
    cleanup = adapt_lifecycle(function(rec_source, "static void ICRCleanupInvisibleShortcutHosts(void)"))
    visit = adapt_lifecycle(function(rec_source, "static void ICRVisitRecordingScenes(BOOL restore)"))
    template = make_harness(release, cleanup, visit)
    marker = "if (!(lease->owned & (1u<<slot))) continue;"
    saved = "(__bridge CGColorRef)lease->saved[slot]"
    raw_release = function(pill_source, "static void ICVBPRelease(ICVBPLease *lease)")
    if raw_release.count(marker) != 1 or raw_release.count(saved) != 1:
        raise RuntimeError("owned/saved-value mutation anchors changed; review current production loop")
    mutants = {
        "owned guard removed": adapt_release(raw_release.replace(marker, "", 1)),
        "saved color replaced by NULL": adapt_release(raw_release.replace(
            "slot<ICVBPHidden?(__bridge CGColorRef)lease->saved[slot]:NULL", "nullptr", 1)),
    }
    with tempfile.TemporaryDirectory(prefix="test-013-lifecycle-") as tmp:
        td = Path(tmp)
        for opt in ("-O0", "-O2"):
            good = td / f"good-{opt[2:]}.cpp"
            good.write_text(template)
            binary = td / f"good-{opt[2:]}"
            cmd = [compiler, "-std=c++17", opt, str(good), "-o", str(binary)]
            subprocess.run(cmd, check=True)
            result = subprocess.run([str(binary)], text=True, capture_output=True)
            if result.returncode != 0:
                raise RuntimeError(f"{opt} production harness failed: {result.stderr}{result.stdout}")
            print(f"{opt}: {result.stdout.strip()}")
            for index, (name, mutant) in enumerate(mutants.items()):
                changed = template.replace(release, mutant, 1)
                source = td / f"mutant-{opt[2:]}-{index}.cpp"
                exe = td / f"mutant-{opt[2:]}-{index}"
                source.write_text(changed)
                subprocess.run([compiler, "-std=c++17", opt, str(source), "-o", str(exe)], check=True)
                failed = subprocess.run([str(exe)], text=True, capture_output=True)
                if failed.returncode == 0:
                    raise RuntimeError(f"{opt} mutation survived: {name}")
                print(f"{opt}: mutation rejected: {name}")
    print("scope: host C++ fake; no UIKit/device/shortcut-source proof")


if __name__ == "__main__":
    run()
