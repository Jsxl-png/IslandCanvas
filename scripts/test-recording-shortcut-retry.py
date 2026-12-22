#!/usr/bin/env python3
"""Execute extracted 0.1.8 shortcut retry control flow on a C++ host.

No SDK or Objective-C runtime is required. ICRTransition, activity/visibility
helpers, exact bound-shortcut discovery, invisible cleanup, restore/reconcile
wrappers and the COMPLETE reconcileNow admission prefix come from production.
Only ObjC access/messages/blocks are adapted; the rendering tail is a counted fake apply. Dispatch uses a deterministic clock.
Not a UIKit/ARC/thread, rendering, observer-delivery or device test. Objects stay
alive: __weak is a raw, non-owning capture here (zeroing/deallocation is untested).
The transaction stubs cannot throw; @try/@finally become sequential scopes.
Assertions use explicit checks, so python -O and C++ optimizations stay effective.
Run: [CXX='clang++ ...'] python3 [-O] scripts/test-recording-shortcut-retry.py
"""
from pathlib import Path
import hashlib
import os
import re
import shlex
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src/ICRecordingDecorations.m"


def require(ok, why):
    if not ok:
        raise RuntimeError(why)


def extract(text, signature):
    """Balanced extraction; ignore comments and quoted braces, skip prototypes."""
    offset = 0
    while True:
        start = text.find(signature, offset)
        require(start >= 0, "missing production definition: " + signature)
        opening = text.find("{", start)
        semi = text.find(";", start)
        require(opening >= 0, "missing function body: " + signature)
        if semi < 0 or opening < semi:
            break
        offset = start + len(signature)
    depth = 0
    tokens = r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]'
    for match in re.finditer(tokens, text[opening:]):
        if match[0] == "{":
            depth += 1
        elif match[0] == "}":
            depth -= 1
            if depth == 0:
                return text[start:opening + match.end()]
    raise RuntimeError("unclosed production body: " + signature)


def replace_once(text, old, new):
    require(text.count(old) == 1, "adapter/mutant needs review: " + old)
    return text.replace(old, new, 1)


def adapt(text):
    # No condition/loop/timer/check is synthesized or removed by this adapter.
    text = text.replace("for (UIView *host in ICRHosts.allObjects)",
                        "for (UIView *host : ICRHosts)")
    text = re.sub(r"objc_getAssociatedObject\(host,\s*&ICRStateKey\)", "stateFor(host)", text)
    text = re.sub(r"objc_getAssociatedObject\((state|self)\.element,\s*&(ICRLeadingKey|ICRMinimalKey)\)",
                  r"bindingFor(\1.element, &\2)", text)
    for key in ("enabled", "recordingEnabled", "recordingShortcutSyncMaterial"):
        text = text.replace('[settings[@"' + key + '"] boolValue]',
                            '(settings && settings->' + key + ')')
    text = text.replace('NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")', 'SceneClass')
    # Explicit nil-message getters, including the nil-current mutation probe.
    for old, new in (
        ("state.host.window", "windowOf(state->host)"),
        ("now.host.window", "windowOf(now->host)"),
        ("sceneHost.window.screen", "screenOf(windowOf(sceneHost))"),
        ("host.window.screen", "screenOf(windowOf(host))"),
        ("expectedSnapshot.settings", "settingsOf(expectedSnapshot)"),
        ("ICRCurrent.settings", "settingsOf(ICRCurrent)"),
        ("ICRCurrent.frames", "framesOf(ICRCurrent)"),
        ('NSDate.date.timeIntervalSince1970', '(clockNS / 1e9)'),
        ('reason.length', '(reason && *reason)'),
        ('NSString *reason', 'const char *reason'),
        ('@"new-transition"', '"new-transition"'),
        ('@"deadline"', '"deadline"'),
        ('@"explicit-restore"', '"explicit-restore"'),
        ('@"retire"', '"retire"'),
    ):
        text = text.replace(old, new)
    for name in ("leading", "minimal", "l", "r"):
        text = text.replace(name + ".host", "bindingHost(" + name + ")")
    text = text.replace("sceneHost.window", "windowOf(sceneHost)")
    for name in ("state", "now", "self", "view", "host", "v"):
        text = text.replace(name + ".", name + "->")
    for receiver in ("state", "now", "self", "weakSelf"):
        for selector, fn in (("reconcile", "reconcileState"), ("restore", "restoreState"),
                             ("restoreForVisibility", "restoreForVisibility"),
                             ("restoreNow", "restoreNow"), ("reconcileNow", "reconcileGate")):
            text = text.replace("[" + receiver + " " + selector + "]", fn + "(" + receiver + ")")
    for old, new in (("[CATransaction begin]", "transaction()"),
                     ("[CATransaction setDisableActions:YES]", "transaction()"),
                     ("[CATransaction commit]", "transaction()"),
                     ("NSThread.isMainThread", "mainThread"), ("__weak ", ""),
                     ("^{", "[=]{"), ("@try", ""), ("@finally", "")):
        text = text.replace(old, new)
    # The extracted retry harness models the legacy master switch; the
    # independent compact-right profile is checked in its runtime/source contracts.
    text = text.replace('ICRMasterEnabled(settings)', '(settings && settings->enabled)')
    return re.sub(r"\bNULL\b", "nullptr", text)


def program(source):
    helpers = "\n".join(extract(source, "static int " + name + "(") for name in
                        ("ICRIdentifier", "ICRGate", "ICRRoleActive", "ICRShortcutMaterialAllowed"))
    fragments = []
    state_methods = source[source.index("@implementation ICRState"):]
    for signature in ("static BOOL ICRVisible(", "static BOOL ICRHasShortcutForHost(",
                      "static BOOL ICRHasBoundShortcut(", "static BOOL ICRStateActive(", "static void ICRRememberVisibility(",
                      "static BOOL ICRCanPreserveTransitionRetry(",
                      "static void ICRCancelTransitionRetry(", "- (void)restore {",
                      "- (void)restoreForVisibility {", "- (void)reconcile {", "- (void)reconcileNow {",
                      "static void ICRTransition(", "static void ICRCleanupInvisibleShortcutHosts("):
        body = extract(state_methods if signature.startswith("- (void)") else source, signature)
        if signature == "- (void)reconcileNow {":
            # All production identity, role/class, toggle/revoke, material,
            # activity and hidden/geometry/ancestor gates precede this boundary.
            boundary = "    UIView *portal = scene ? ICRUniquePortal(host) : nil;"
            require(body.count(boundary) == 1, "reconcile admission boundary changed")
            body = body[:body.index(boundary)] + "    fakeApply(self);\n}"
        for old, new in (("- (void)restore {", "static void restoreState(ICRState *self) {"),
                         ("- (void)restoreForVisibility {", "static void restoreForVisibility(ICRState *self) {"),
                         ("- (void)reconcile {", "static void productionReconcile(ICRState *self) {"),
                         ("- (void)reconcileNow {", "static void reconcileGate(ICRState *self) {")):
            body = body.replace(old, new)
        fragments.append(adapt(body))
    return HOST + helpers + "\n" + "\n".join(fragments) + CASES


HOST = r'''
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>
using BOOL=bool; using NSUInteger=unsigned long;
constexpr bool YES=true, NO=false; constexpr auto nil=nullptr;
using std::isfinite;
using Task=std::function<void()>;
using ICRRole=int;
using UIScreen=int;
constexpr int ICRShortcut=1, ICRLeft=2, ICRRight=3, SceneClass=4;
struct ICRState; struct Element; struct UIView;
struct UIWindow { int *screen=nullptr; };
struct UIView {
    struct { struct { double width=40,height=20; } size;
             struct { double x=0,y=0; } origin; } bounds;
    UIWindow *window=nullptr; UIView *superview=nullptr;
    bool hidden=false; double alpha=1; int nativeClass=SceneClass;
    ICRState *state=nullptr;
};
struct ICRBinding { UIView *host=nullptr; };
struct Element { const char *identifier="screenreplayrecording"; ICRBinding leading, minimal; };
using id=Element *;
struct NSDictionary { bool enabled=true, recordingEnabled=true, recordingShortcutSyncMaterial=true; };
static bool ICRRecordingProfileEnabled(NSDictionary *settings) { return settings && settings->recordingEnabled; }
static bool ICRShortcutSyncEnabled(NSDictionary *settings) { return settings && settings->recordingShortcutSyncMaterial; }
struct ICRSnapshot { NSDictionary *settings=nullptr; void *frames=nullptr; };
struct ICRState {
    UIView *host=nullptr; Element *element=nullptr; ICRRole role=ICRShortcut;
    bool busy=false, pendingRestore=false, retryingTransition=false, shortcutRelated=false;
    bool transitionRetryPending=false;
    Element *transitionRetryElement=nullptr;
    UIWindow *transitionRetryWindow=nullptr;
    ICRSnapshot *transitionRetrySnapshot=nullptr;
    double lastHierarchyVisibleAt=0, lastRetryCancelAt=0;
    const char *lastRetryCancelReason=nullptr;
    bool displayed=false; NSUInteger transition=0;
    int reconciles=0, restores=0, applies=0;
};
static bool ICRRightClaimsHost(UIView *) { return false; }
static bool mainThread=true, ICRForeground=false, ICRShortcutMaterialRevoked=false;
static ICRSnapshot *ICRCurrent=nullptr;
static int ICRLeadingKey, ICRMinimalKey;
static std::vector<UIView *> ICRHosts;
static void check(bool ok, const char *why) { if (!ok) throw std::runtime_error(why); }
static UIWindow *windowOf(UIView *v) { return v ? v->window : nullptr; }
static int *screenOf(UIWindow *w) { return w ? w->screen : nullptr; }
static UIView *bindingHost(ICRBinding *b) { return b ? b->host : nullptr; }
static ICRBinding *bindingFor(Element *e, int *key) {
    return !e ? nullptr : (key==&ICRLeadingKey ? &e->leading : &e->minimal);
}
static ICRState *stateFor(UIView *v) { return v ? v->state : nullptr; }
static NSDictionary *settingsOf(ICRSnapshot *s) { return s ? s->settings : nullptr; }
static void *framesOf(ICRSnapshot *s) { return s ? s->frames : nullptr; }
static int ICRNativeClass(UIView *v) { return v ? v->nativeClass : 0; }
static int ICRIdentifier(const char *, int);
static BOOL ICRMatches(Element *e, BOOL scene) {
    // Only the Foundation identifier getter/type check is faked.
    return e && ICRIdentifier(e->identifier, scene);
}
static BOOL ICRVisible(UIView *);
static BOOL ICRHasShortcutForHost(UIView *);
static BOOL ICRStateActive(ICRState *);
static void ICRCancelTransitionRetry(ICRState *, const char *);
static void restoreForVisibility(ICRState *);
static void restoreState(ICRState *);
static void reconcileGate(ICRState *);
static void productionReconcile(ICRState *);
static void reconcileState(ICRState *s) { if (s) { ++s->reconciles; productionReconcile(s); } }
static void restoreNow(ICRState *s) { ++s->restores; s->displayed=false; s->pendingRestore=false; }
static void fakeApply(ICRState *s) { ++s->applies; s->displayed=true; }
static void transaction() {}
static void ICRSchedulePointStatus() {}
constexpr int64_t NSEC_PER_MSEC=1000000, DISPATCH_TIME_NOW=0;
static int mainQueue;
struct Timer { int64_t due; Task task; };
static std::vector<Timer> timers;
static std::vector<int64_t> scheduled;
static int64_t clockNS=0;
static int *dispatch_get_main_queue() { return &mainQueue; }
static int64_t dispatch_time(int64_t, int64_t delta) { return clockNS+delta; }
static void dispatch_after(int64_t due, int *q, Task task) {
    check(q==&mainQueue && due>=clockNS, "dispatch contract");
    timers.push_back({due,task}); scheduled.push_back(due/NSEC_PER_MSEC);
}
static void dispatch_async(int *q, Task task) { dispatch_after(clockNS,q,task); }
static void runTo(int64_t ms) {
    check(ms*NSEC_PER_MSEC>=clockNS,"clock reversal");
    unsigned budget=100;
    for (;;) {
        size_t pick=timers.size();
        for (size_t i=0; i<timers.size(); ++i)
            if (timers[i].due<=ms*NSEC_PER_MSEC &&
                (pick==timers.size() || timers[i].due<timers[pick].due)) pick=i;
        if (pick==timers.size()) break;
        check(budget-- > 0,"unbounded timer/retry loop");
        Timer t=timers[pick]; timers.erase(timers.begin()+pick); clockNS=t.due; t.task();
    }
    clockNS=ms*NSEC_PER_MSEC;
}
'''

CASES = r'''
struct Fixture {
    int screen=1, frames=1;
    UIWindow window{&screen}, otherWindow{&screen};
    UIView root, host, otherHost;
    Element element, otherElement;
    NSDictionary settings;
    ICRSnapshot snapshot{&settings,&frames};
    ICRState state;
    Fixture() {
        timers.clear(); scheduled.clear(); ICRHosts.clear(); clockNS=0;
        mainThread=true; ICRForeground=false; ICRShortcutMaterialRevoked=false;
        ICRCurrent=&snapshot; root.window=&window; host.window=&window;
        host.superview=&root; host.state=&state; otherHost.window=&window;
        element.leading.host=&host; otherElement.leading.host=&host;
        state.host=&host; state.element=&element; ICRHosts.push_back(&host);
    }
    void start(bool hidden=true) { host.hidden=hidden; ICRTransition(&state); }
    void countSix() {
        check(scheduled==std::vector<int64_t>({0,32,150,400,1000,2000}),"shortcut six precise retry deadlines");
    }
    void scene(int role=ICRLeft) {
        state.role=role; element.identifier="systemApertureElementIdentifierScreenRecording";
        if (role==ICRRight) { element.leading.host=nullptr; element.minimal.host=&host; }
        ICRForeground=true;
    }
};
static void lateVisibility() {
    Fixture f; f.start(); f.countSix();
    check(f.state.restores==1 && f.state.transition==2,"initial hidden restore must advance ticket before scheduling");
    runTo(500);
    check(f.state.reconciles==1 && f.state.applies==0,"inactive early callbacks must not reconcile");
    f.host.hidden=false; runTo(999); check(!f.state.displayed,"not visible before long retry");
    runTo(1000); check(f.state.applies==1 && f.state.displayed,"1000ms must recover visibility after 500ms");
    runTo(2000); check(f.state.applies==2 && timers.empty(),"last 2000ms retry and bounded completion");
    check(!f.state.retryingTransition,"retry flag must be reset");
    puts("PASS background shortcut invisible through 500ms, applies at 1000/2000ms");
}
static void immediateOrdinaryRefresh() {
    Fixture f; f.start(); f.countSix();
    auto ticket=f.state.transition;
    // This models the getter/move follow-up refresh that used to invalidate
    // the ticket immediately after admission while the host was still hidden.
    reconcileState(&f.state);
    check(f.state.transition==ticket && f.state.transitionRetryPending,
          "ordinary refresh must preserve a valid invisible shortcut ticket");
    runTo(300); f.host.hidden=false; runTo(399);
    check(f.state.applies==0,"refresh-preserved ticket must wait for visible layout");
    runTo(400); check(f.state.applies>=1,"preserved ticket must recover at first visible retry");
    check(f.state.transition==ticket,"visible recovery must not mutate the ticket");
    runTo(2000); check(!f.state.transitionRetryPending && timers.empty(),
                       "retry window must close at its final deadline");
    puts("PASS immediate ordinary refresh preserves shortcut retry ticket");
}
static void hiddenAndCancellation() {
    { Fixture f; f.start(); f.countSix(); runTo(3000);
      check(f.state.applies==0 && !f.state.displayed && timers.empty(),"always invisible must never display"); }
    { Fixture f; ICRForeground=true; f.start(); f.countSix();
      runTo(500);
      check(f.state.reconciles==1 && f.state.restores==1 && f.state.transition==2,
            "invisible callback must wait for visibility without cancelling ticket");
      check(!f.state.displayed && f.state.applies==0,"foreground cannot bypass hidden reconcile gate");
      f.host.hidden=false; runTo(1000); check(f.state.applies==1,"hidden foreground retries survive restore");
      runTo(2000); check(f.state.applies==2 && timers.empty(),"no extra retry timers"); }
    { Fixture f; f.start(); runTo(500); auto ticket=f.state.transition;
      f.element.leading.host=nullptr;
      reconcileState(&f.state);
      check(f.state.transition==ticket+1,"external identity loss must cancel old retries");
      f.host.hidden=false; int calls=f.state.reconciles; runTo(3000);
      check(f.state.reconciles==calls && f.state.applies==0,"external restore cancellation"); }
    puts("PASS permanently invisible, retrying restore exemption and real external cancellation");
}
static void boundShortcutDiscovery() {
    { Fixture f; f.host.window=nullptr;
      check(ICRHasBoundShortcut(),"bound screen-recording getter remains discoverable before window attachment"); }
    { Fixture f; f.element.leading.host=nullptr; f.element.minimal.host=&f.host;
      check(ICRHasBoundShortcut(),"minimalView slot can independently bind shortcut host"); }
    { Fixture f; f.element.leading.host=nullptr; f.element.minimal.host=nullptr;
      check(!ICRHasBoundShortcut(),"unbound host must not create background discovery"); }
    { Fixture f; f.state.role=ICRLeft;
      check(!ICRHasBoundShortcut(),"ordinary scene must not enter shortcut-only refresh path"); }
    { Fixture f; f.element.identifier="not-recording";
      check(!ICRHasBoundShortcut(),"unrelated pill identity must not enter shortcut refresh path"); }
    puts("PASS background discovery requires an exact bound recording shortcut slot");
}
static void invisibleCleanupPreservesOnlyValidTicket() {
    { Fixture f; f.start(); f.countSix(); runTo(32); auto ticket=f.state.transition;
      f.root.alpha=0; ICRCleanupInvisibleShortcutHosts();
      check(f.state.transition==ticket && f.state.transitionRetryPending,
            "temporary ancestor alpha cleanup must preserve valid shortcut ticket");
      check(!f.state.displayed,"visibility cleanup must restore native pixels");
      f.root.alpha=1; f.host.hidden=false; runTo(150);
      check(f.state.applies==1 && f.state.displayed,"preserved ticket must recover when ancestor becomes visible"); }
    { Fixture f; f.start(); f.countSix(); runTo(32); auto ticket=f.state.transition;
      f.host.window=nullptr; ICRCleanupInvisibleShortcutHosts();
      check(f.state.transition>ticket && !f.state.transitionRetryPending,
            "lost window must cancel shortcut ticket instead of preserving it");
      runTo(3000); check(f.state.applies==0,"windowless shortcut must never apply"); }
    { Fixture f; f.start(); f.countSix(); runTo(32); auto ticket=f.state.transition;
      f.settings.recordingShortcutSyncMaterial=false; ICRCleanupInvisibleShortcutHosts();
      check(f.state.transition>ticket && !f.state.transitionRetryPending,
            "disabled sync setting must cancel visibility retry"); }
    puts("PASS visibility cleanup preserves only current authorized shortcut retries");
}
static void admission() {
    for (int which=0; which<8; ++which) {
        Fixture f;
        switch(which) {
            case 0: f.host.window=nullptr; break;
            case 1: f.element.leading.host=nullptr; break;
            case 2: f.element.identifier="unrelated"; break;
            case 3: f.state.element=nullptr; break;
            case 4: ICRCurrent=nullptr; break;
            case 5: f.element.leading.host=&f.otherHost; break;
            case 6: f.state.busy=true; break;
            case 7: mainThread=false; break;
        }
        f.start(); check(timers.empty() && scheduled.empty(),"invalid initial admission must not schedule timers");
        check(f.state.applies==0,"invalid admission must not apply");
    }
    { Fixture f; ICRTransition(nullptr); check(timers.empty(),"nil state"); }
    { Fixture f; f.element.leading.host=nullptr; f.element.minimal.host=&f.host;
      f.start(); f.countSix(); f.host.hidden=false; runTo(1000); check(f.state.applies>=1,"minimal binding is sufficient"); }
    puts("PASS initial window/binding/identity/element/current/busy/thread admission, both shortcut slots");
}
static void fences() {
    for (int which=0; which<9; ++which) {
        Fixture f; f.start(); runTo(500); f.host.hidden=false;
        switch(which) {
            case 0: f.element.leading.host=nullptr; break;
            case 1: f.element.identifier="wrong-id"; break;
            case 2: f.state.element=&f.otherElement; break;
            case 3: f.host.window=&f.otherWindow; break;
            case 4: f.state.role=ICRLeft; ICRForeground=true;
                    f.element.identifier="systemApertureElementIdentifierScreenRecording"; break;
            case 5: ++f.state.transition; break;
            case 6: ICRCurrent=nullptr; break;
            case 7: f.host.hidden=true; break;
            case 8: f.state.host=&f.otherHost; break;
        }
        int calls=f.state.reconciles; runTo(3000);
        check(!f.state.displayed && f.state.applies==0,"lost binding/identity/element/window/role/ticket/current/activity/host must not apply");
        if (which>=2 && which<=7)
            check(f.state.reconciles==calls,"callback fences must reject before reconcile, not merely rely on its gate");
        check(timers.empty(),"lost identity must not re-arm retries");
    }
    puts("PASS binding/identity/element/window/role/ticket/current/activity/host fences");
}
static void completeGate() {
    for (int which=0; which<10; ++which) {
        Fixture f; f.start(); runTo(500); f.host.hidden=false; ICRForeground=true;
        switch(which) {
            case 0: f.settings.enabled=false; break;
            case 1: f.settings.recordingEnabled=false; break;
            case 2: f.settings.recordingShortcutSyncMaterial=false; break;
            case 3: ICRShortcutMaterialRevoked=true; break;
            case 4: f.snapshot.frames=nullptr; break;
            case 5: f.host.hidden=true; break;
            case 6: f.root.hidden=true; break;
            case 7: f.host.alpha=0; break;
            case 8: f.host.bounds.size.width=0; break;
            case 9: f.host.bounds.origin.x=NAN; break;
        }
        runTo(3000);
        check(f.state.applies==0 && !f.state.displayed,"complete current settings/visibility gate must remain authoritative");
        check(f.state.reconciles<=2 && f.state.transition>=2,
              "invalid settings/visibility must stop before applying");
    }
    { Fixture f; f.start(); runTo(500); f.host.hidden=false;
      NSDictionary replacement; replacement.recordingEnabled=false;
      ICRSnapshot next{&replacement,&f.frames}; ICRCurrent=&next;
      runTo(2000); check(f.state.applies==0,"callbacks must use latest settings, not old snapshot"); }
    puts("PASS full production admission gate: switches/revoke/frames/hidden ancestry/geometry/latest settings");
}
static void ordinaryScenes() {
    for (int role : {ICRLeft,ICRRight}) {
        Fixture f; f.scene(role); f.start(false);
        check(scheduled==std::vector<int64_t>({0,32,150}),"ordinary scene must keep exactly 0/32/150ms");
        int applies=f.state.applies; runTo(2000);
        check(f.state.applies==applies+3 && timers.empty(),"ordinary scene exactly three callbacks");
    }
    { Fixture f; f.scene(); ICRForeground=false; f.start(false);
      check(timers.empty(),"ordinary background scene without shortcut must not schedule"); }
    puts("PASS both ordinary scenes retain three deadlines and original activity admission");
}
static void ordinarySceneGateDuringRetry() {
    Fixture f; f.scene(); f.start(false); f.settings.enabled=false;
    runTo(2000);
    check(f.state.transition==1 && f.state.reconciles==4,
          "ordinary scene retrying restore must retain its existing ticket exemption");
    puts("PASS ordinary scene retrying restore retains legacy ticket behavior");
}
static void stopAndReplacement() {
    { Fixture f; f.start(false); runTo(150); int applies=f.state.applies;
      restoreState(&f.state); int calls=f.state.reconciles;
      runTo(3000); check(f.state.reconciles==calls && f.state.applies==applies && !f.state.displayed,
                        "stop must invalidate all pending callbacks"); }
    { Fixture f; f.start(); runTo(500); auto old=f.state.transition;
      ICRTransition(&f.state); check(f.state.transition==old+2,"replacement hidden restore and new ticket");
      runTo(999); f.host.hidden=false; runTo(1000);
      check(f.state.applies==0,"old 1000ms ticket must not apply after replacement");
      runTo(1500); check(f.state.applies==1,"replacement's own 1000ms callback applies");
      runTo(3000); check(f.state.applies==2 && timers.empty(),"replacement bounded independently"); }
    puts("PASS stop and overlapping transitions cancel old tickets without immortal fake timers");
}
int main() {
    try {
        lateVisibility(); immediateOrdinaryRefresh(); hiddenAndCancellation();
        invisibleCleanupPreservesOnlyValidTicket(); boundShortcutDiscovery(); admission(); fences();
        completeGate(); ordinaryScenes(); ordinarySceneGateDuringRetry(); stopAndReplacement();
        puts("PASS extracted production shortcut retry host regression"); return 0;
    } catch (const std::exception &e) {
        std::fprintf(stderr,"FAIL runtime assertion: %s\n",e.what()); return 1;
    }
}
'''

# Mutate production text BEFORE extraction/adaptation. Every required mutant must
# compile successfully and then exit through a host runtime check, at BOTH opts.
MUTANTS = (
    ("restore-old-active-early-return", "(!shortcut && !ICRStateActive(state))", "!ICRStateActive(state)"),
    ("remove-ticket-check", "ticket == now.transition &&", ""),
    ("remove-role-check", "now.role == expectedRole &&", ""),
    ("remove-callback-visibility-check", "(expectedRole != ICRShortcut || ICRVisible(now.host))", "(expectedRole != ICRShortcut || YES)"),
    ("remove-current-check", "now.host.window == window && ICRCurrent) {", "now.host.window == window) {"),
    ("remove-element-check", "element == now.element &&", ""),
    ("remove-window-check", "now.host.window == window &&", ""),
    ("extend-ordinary-scenes", "shortcut ? sizeof(waits) / sizeof(waits[0]) : 3", "sizeof(waits) / sizeof(waits[0])"),
    ("remove-admission-binding", "(leading.host != state.host && minimal.host != state.host)", "NO"),
    ("remove-admission-identity", "if (!ICRMatches(state.element, NO) ||", "if (NO ||"),
    ("restore-never-cancels", "if (self.role == ICRShortcut || !self.retryingTransition) {", "if (NO) {"),
    ("visibility-restore-cancels-ticket", "if (!NSThread.isMainThread || self.busy || ICRVisible(self.host) ||\n        !ICRCanPreserveTransitionRetry(self)) { [self restore]; return; }", "if (YES) { [self restore]; return; }"),
    ("omit-retrying-flag", "now.retryingTransition = YES;", "now.retryingTransition = NO;"),
    ("bypass-reconcile-visibility", "identity, ICRStateActive(self), ICRVisible(host)", "identity, ICRStateActive(self), YES"),
    ("bypass-reconcile-identity", "identity, ICRStateActive(self), ICRVisible(host)", "YES, ICRStateActive(self), ICRVisible(host)"),
    ("bypass-shortcut-toggle", "return scene || (shortcutSyncMaterial && !revoked);", "return scene || !revoked;"),
)


def main():
    source = SOURCE.read_text()
    compiler = shlex.split(os.environ.get("CXX", ""))
    if not compiler:
        compiler = [next((c for c in ("clang++", "c++", "g++") if shutil.which(c)), "")]
    require(compiler[0] and shutil.which(compiler[0]), "C++ compiler required (set CXX or install clang++)")
    print("Production SHA256:", hashlib.sha256(source.encode()).hexdigest(), flush=True)
    print("Compiler:", " ".join(compiler), flush=True)
    print("Scope: production transition/activity/visibility/binding scan/restore wrappers and complete reconcile admission; fake rendering tail, deterministic dispatch, no ARC/UIKit", flush=True)
    variants = [("baseline", source)] + [(name, replace_once(source, old, new)) for name, old, new in MUTANTS]
    with tempfile.TemporaryDirectory(prefix="ic-shortcut-retry-") as directory:
        directory = Path(directory)
        for opt in ("-O0", "-O2"):
            for name, text in variants:
                cpp, exe = directory / "retry.cpp", directory / "retry"
                cpp.write_text(program(text))
                build = subprocess.run(compiler + ["-std=c++17", "-Wall", "-Wextra", "-UNDEBUG", opt,
                                                   str(cpp), "-o", str(exe)], capture_output=True, text=True)
                require(build.returncode == 0,
                        f"{name} {opt} COMPILE FAILURE (not a rejected mutant):\n" + build.stdout + build.stderr)
                run = subprocess.run([str(exe)], capture_output=True, text=True)
                if name == "baseline":
                    require(run.returncode == 0, f"baseline {opt} runtime failure:\n" + run.stdout + run.stderr)
                    print(run.stdout, end="", flush=True)
                    print("PASS production baseline", opt, flush=True)
                else:
                    require(run.returncode == 1 and run.stderr.startswith("FAIL runtime assertion: "),
                            f"mutant escaped or failed non-assertively: {name} {opt}\n" + run.stdout + run.stderr)
                    print(f"PASS runtime-rejected mutant {name} {opt}: {run.stderr.strip()}", flush=True)
    print(f"PASS {len(MUTANTS)} runtime-killed mutants x 2 optimizations; all compilations succeeded", flush=True)


if __name__ == "__main__":
    main()
