#!/usr/bin/env python3
"""Run the recording scheduler's control flow with deterministic FIFO interleavings.

Only object access, block syntax, the clock and I/O are adapted for a C++ host.
This is not UIKit, Darwin dispatch, a decoder benchmark or a real thread test.
"""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / 'src/ICRecordingDecorations.m').read_text()


def region(start, end):
    i = source.index(start)
    return source[i:source.index(end, i)]


helpers = (region('static int ICRShortcutMaterialAllowed(', 'static double ICRScale(') +
           region('static int ICRAcceptGeneration(', 'static int ICRNeedsRestore('))
state = (region('static dispatch_queue_t ICRQueue,', 'static int ICRNotifyToken') +
         region('static BOOL ICRValidationLoading;', 'static NSMutableArray *ICRObservers;') +
         region('static ICRSnapshot *ICRCurrent;', '@interface ICRRightSnapshot'))
for declaration in (
    'static dispatch_queue_t ICRRightQueue, ICRRightControlQueue, ICRRightValidationQueue;\n',
    'static BOOL ICRRightAuthorizationLoading, ICRRightAuthorizationQueued, ICRRightLoading, ICRRightReloadQueued;\n',
    'static BOOL ICRRightValidationLoading;\n',
    'static NSUInteger ICRGeneration, ICRRightGeneration;\n',
    'static int ICRNotifyToken = -1, ICRLibraryNotifyToken = -1, ICRRightNotifyToken = -1;\n',
):
    state = state.replace(declaration, declaration.replace('ICRGeneration, ICRRightGeneration', 'ICRGeneration').replace('ICRNotifyToken = -1, ICRLibraryNotifyToken = -1, ICRRightNotifyToken = -1', 'ICRNotifyToken = -1, ICRLibraryNotifyToken = -1') if 'ICRGeneration' in declaration or 'ICRNotifyToken' in declaration else '')
# The scheduler shim uses only the control-state subset; the runtime-only pill
# hook counters are covered by the shortcut visibility source contracts.
for declaration in (
    'static BOOL ICRShortcutSceneRefreshQueued;\n',
    'static BOOL ICRPillLeadingHookInstalled, ICRPillMinimalHookInstalled;\n',
    'static BOOL ICRPillLoadObserverInstalled, ICRPillRetryQueued;\n',
    'static BOOL ICRPillUnsupportedSignatureLogged;\n',
    'static NSUInteger ICRPillHookRetryCount;\n',
):
    state = state.replace(declaration, '')
logic = region('static void ICRRevokeCurrent(void) {', 'static void ICRInstall(void) {')
# The production source now has a separate UIKit host cleanup helper. Its actual
# behavior is executed by test-013-lifecycle.py; omit only its body here so this
# deterministic scheduler shim remains focused on queue/order logic.
cleanup_start = logic.index('static void ICRCleanupInvisibleShortcutHosts(void) {')
cleanup_open = logic.index('{', cleanup_start); cleanup_depth = 0
for cleanup_end in range(cleanup_open, len(logic)):
    if logic[cleanup_end] == '{': cleanup_depth += 1
    elif logic[cleanup_end] == '}':
        cleanup_depth -= 1
        if cleanup_depth == 0: break
else: raise SystemExit('Could not isolate invisible-shortcut cleanup helper')
logic = logic[:cleanup_start] + 'static void __attribute__((unused)) ICRCleanupInvisibleShortcutHosts(void) {}' + logic[cleanup_end+1:]
# Keep the scheduling decisions, captured variables, guard expressions, callback
# order, flag changes and publication in the source, not a hand-copied model.
for old, new in (
    ('^{', '[=]{'), ('@autoreleasepool', ''),
    ('NSString *uuid = [settings[@"recordingSelectedID"] isKindOfClass:NSString.class] ?\n            settings[@"recordingSelectedID"] : nil;', 'NSString *uuid = selection(settings);'),
    ('[settings[@"enabled"] boolValue]', '(settings && settings->enabled)'),
    ('[settings[@"recordingEnabled"] boolValue]', '(settings && settings->recording)'),
    ('[settings[@"recordingShortcutSyncMaterial"] boolValue]', '(settings && settings->shortcutSyncMaterial)'),
    ('ICRVisitShortcut(YES);', '++shortcutRestores;'),
    ('ICRVisitShortcutRelated(NO);', '++shortcutRetries; if (visibleShortcut) ++sceneInstalls;'),
    ('ICRAttemptPillHooks();', '((void)0);'),
    ('ICRCleanupInvisibleShortcutHosts();', '((void)0);'),
    ('uuid.length', '(uuid ? uuid->length : 0)'),
    ('[settings isEqual:finalSettings]', '(settings && settings == finalSettings)'),
    ('ICRFramesValid(asset.frames)', 'ICRFramesValid(asset ? asset->frames : 0)'),
    ('NSDictionary *compactSettings = ICRNeedsCompactSpeed(settings) ? ICReadSettings() : nil;', ''),
    ('double compactPlaybackSpeed = ICRNeedsCompactSpeed(settings) ?\n                [compactSettings[@"speed"] doubleValue] : NAN;', ''),
    ('NSDictionary *finalCompactSettings = ICRNeedsCompactSpeed(settings) ? ICReadSettings() : nil;', ''),
    ('BOOL compactSpeedStable = !ICRNeedsCompactSpeed(settings) ||\n                [compactSettings[@"speed"] isEqual:finalCompactSettings[@"speed"]];', 'bool compactSpeedStable = true;'),
    ('BOOL playbackSpeedMatch = ICRPlaybackSpeed(settings, compactPlaybackSpeed) == snapshot.playbackSpeed;', 'bool playbackSpeedMatch = true;'),
    ('[[ICRSnapshot alloc] initWithSettings:settings asset:asset playbackSpeed:playbackSpeed]', 'snapshotFor(settings, asset, playbackSpeed)'),
    ('ICRPlaybackSpeed(settings, compactPlaybackSpeed)', '1.0'),
    ('[current isEqualToData:snapshot.material]', '(current == snapshot->material)'),
    ('[settings isEqualToDictionary:snapshot.settings]', '(settings && settings == snapshot->settings)'),
):
    if old not in logic:
        raise SystemExit('Recording test shim needs review: ' + old)
    logic = logic.replace(old, new)
logic = logic.replace('NSString *uuid = settings[@"recordingSelectedID"];', 'NSString *uuid = selection(settings);')
logic = logic.replace('![snapshot.settings[@"recordingShortcutSyncMaterial"] boolValue]', '!snapshot->settings->shortcutSyncMaterial')
logic = logic.replace('[ICRCurrent.settings[@"recordingShortcutSyncMaterial"] boolValue]', '(ICRCurrent && ICRCurrent->settings && ICRCurrent->settings->shortcutSyncMaterial)')
logic = re.sub(r'NSString \*uuid = \[settings\[@"recordingSelectedID"\] isKindOfClass:NSString\.class\] \?\s*settings\[@"recordingSelectedID"\] : nil;',
               'NSString *uuid = selection(settings);', logic)
logic = logic.replace('[uuid isEqualToString:snapshot.settings[@"recordingSelectedID"]]', '(uuid && uuid == selection(snapshot->settings))')

host = r'''
#include <cassert>
#include <cstdio>
#include <deque>
#include <functional>
using BOOL = bool;
using NSUInteger = unsigned long;
constexpr bool NO = false, YES = true;
constexpr auto nil = nullptr;
using Task = std::function<void()>;
using Queue = std::deque<Task>;
using dispatch_queue_t = Queue *;
Queue mainQueue, timer, control, decode, validation;
constexpr int DISPATCH_TIME_NOW = 0, NSEC_PER_MSEC = 1000000;
int dispatch_time(int start, int delay) { return start + delay; }
Queue *dispatch_get_main_queue() { return &mainQueue; }
void dispatch_async(Queue *q, Task callback) { q->push_back(callback); }
void dispatch_after(int delay, Queue *q, Task callback) {
    assert(delay > 0 && q == &mainQueue);
    timer.push_back([=]{ dispatch_async(q,callback); });
}
void run(Queue &q) {
    assert(!q.empty()); auto f=q.front(); q.pop_front(); f();
}
void fire() { run(timer); run(mainQueue); }
struct NSString { int length; } idA{1}, idB{1};
struct NSDictionary { bool enabled, recording, shortcutSyncMaterial; NSString *selection; };
NSDictionary A{true,true,true,&idA}, B{true,true,true,&idB}, off{true,false,true,&idA},
            shortcutOff{true,true,false,&idA}, empty{true,true,true,nil};
NSDictionary *config = &A;
NSString *selection(NSDictionary *s) { return s ? s->selection : nil; }
bool ICRIsActor() { return true; }
NSDictionary *ICReadDecorations() { return config; }
struct NSData {} bytesA, bytesB;
struct ICDecorationAsset { int frames; NSData *data; } a{1,&bytesA}, b{1,&bytesB};
struct ICRSnapshot { NSDictionary *settings; NSData *material; double playbackSpeed; };
std::deque<ICRSnapshot> pool;
ICRSnapshot *snapshotFor(NSDictionary *s, ICDecorationAsset *asset, double speed) {
    pool.push_back({s,asset->data,speed}); return &pool.back();
}
bool available = true, visibleShortcut = false, boundShortcut = false;
bool ICRHasVisibleShortcut() { return visibleShortcut; }
bool ICRHasBoundShortcut() { return boundShortcut; }
int reads = 0, installs = 0, restores = 0, shortcutRestores = 0, shortcutRetries = 0, sceneInstalls = 0, sceneRestores = 0;
void ICRVisitShortcut(bool restore) {
    assert(!restore); ++shortcutRetries;
}
Task duringDecode;
NSData *ICDecorationReadMaterial(NSString *uuid) {
    ++reads; return available ? (uuid == &idA ? &bytesA : &bytesB) : nil;
}
ICDecorationAsset *ICDecorationPrepareAsset(NSString *, NSData *data, ICDecorationAsset *) {
    if (duringDecode) { Task f=duringDecode; duringDecode=nullptr; f(); }
    return data == &bytesA ? &a : &b;
}
bool ICRFramesValid(int n) { return n > 0; }
'''
visit = r'''
void ICRVisit(bool restore) {
    if (restore) assert(ICRCurrent == nil);
    if (ICRCurrent) ++installs; else ++restores;
}
'''
cases = r'''
void auth() { run(control); run(mainQueue); }
void publish() { run(decode); run(mainQueue); }
void idle() {
    assert(timer.empty() && control.empty() && decode.empty() && validation.empty() && mainQueue.empty());
    assert(!ICRLoading && !ICRReloadQueued && !ICRValidationLoading);
    assert(!ICRAuthorizationCheckQueued && !ICRAuthorizationCheckLoading);
}
int main() {
    ICRQueue=&decode; ICRControlQueue=&control; ICRValidationQueue=&validation; ICRForeground=true;
    // Unreadable preferences and no selection cannot cause repeated material reads.
    config=nil; ICRReload(); auth(); fire(); run(decode); run(mainQueue); run(mainQueue); idle();
    config=&empty; ICRValidateMaterial(); auth(); idle();
    assert(!ICRCurrent && !reads && !installs);
    // Silent recovery, and multiple timer probes during a slow initial load.
    config=&A; ICRValidateMaterial(); auth(); auth(); fire();
    auto generation=ICRGeneration;
    for (int i=0; i<4; ++i) { ICRValidateMaterial(); auth(); }
    assert(generation==ICRGeneration && decode.size()==1 && timer.empty());
    publish(); idle(); assert(ICRCurrent && ICRCurrent->settings==&A && installs==1);
    puts("PASS silent recovery, no-selection and slow startup");

    // Shortcut off restores only the independent shortcut point and fences
    // the old settings snapshot until a generation-checked replacement commits.
    visibleShortcut=true; int priorShortcutRestores=shortcutRestores;
    int priorSceneRestores=sceneRestores;
    config=&shortcutOff; ICRReload(); auth();
    assert(decode.empty() && timer.size()==1); // control authorization ran before decode start
    assert(ICRCurrent && ICRShortcutMaterialRevoked && shortcutRestores==priorShortcutRestores+1);
    assert(sceneRestores==priorSceneRestores); // even a visible shortcut never visits ordinary scenes
    assert(ICRShortcutMaterialAllowed(1,0,0,ICRShortcutMaterialRevoked));
    assert(ICRShortcutMaterialAllowed(1,1,1,ICRShortcutMaterialRevoked));
    assert(!ICRShortcutMaterialAllowed(0,0,1,ICRShortcutMaterialRevoked));
    fire(); publish(); idle();
    assert(ICRCurrent && ICRCurrent->settings==&shortcutOff && ICRShortcutMaterialRevoked);
    config=&A; ICRReload(); auth();
    assert(ICRShortcutMaterialRevoked); // old YES snapshot/latch still blocks shortcut before publication
    assert(!ICRShortcutMaterialAllowed(0,1,1,ICRShortcutMaterialRevoked));
    assert(ICRShortcutMaterialAllowed(1,0,0,ICRShortcutMaterialRevoked));
    fire(); publish(); idle();
    assert(ICRCurrent && ICRCurrent->settings==&A && !ICRShortcutMaterialRevoked);
    assert(ICRShortcutMaterialAllowed(0,0,1,ICRShortcutMaterialRevoked));
    installs=1; // reset this scenario's commit counter for legacy cases below
    puts("PASS shortcut-only restore, stale-snapshot fence and re-enable");

    // While B is being decoded, OFF must restore without draining decode.
    config=&B; ICRReload(); auth(); fire();
    duringDecode=[] {
        assert(ICRCurrent && ICRCurrent->settings==&A && ICRLoading);
        config=&off; ICRReload(); auth();
        assert(!ICRCurrent && ICRLoading && restores>0);
        fire(); // throttled callback finds the decode busy
        config=&B; // simulate lost re-enable notification before final read
    };
    publish(); assert(!ICRCurrent && installs==1 && decode.size()==1);
    publish(); idle(); assert(ICRCurrent && ICRCurrent->settings==&B && installs==2);
    puts("PASS revoke during decode, stale completion and queued reload");

    // An older stop read awaits main when a newer settings event arrives.
    auto previous=ICRCurrent; config=&off; ICRReload(); run(control);
    config=&A; ICRReload(); ICRReload(); run(mainQueue);
    assert(previous==ICRCurrent && control.size()==1 && timer.size()==1);
    auth(); fire(); publish(); idle(); assert(ICRCurrent && ICRCurrent->settings==&A);
    puts("PASS overlapping authorizations coalesce without losing the last one");

    // Disabled validation read is stale after a newer notification.
    previous=ICRCurrent; config=&off; ICRValidateMaterial(); run(validation);
    config=&B; ICRReload(); run(mainQueue); assert(previous==ICRCurrent);
    auth(); fire();
    generation=ICRGeneration;
    ICRValidateMaterial(); run(validation); run(mainQueue);
    assert(generation==ICRGeneration && timer.empty());
    publish(); idle(); assert(ICRCurrent && ICRCurrent->settings==&B);
    puts("PASS superseded validation and live replacement without decode starvation");

    // Pending validation observes a different snapshot at the same generation.
    ICRReload(); auth(); fire(); ICRValidateMaterial(); generation=ICRGeneration;
    publish(); previous=ICRCurrent; config=&off; run(validation); run(mainQueue); idle();
    assert(previous && ICRCurrent==previous && ICRGeneration==generation);
    ICRValidateMaterial(); run(validation); run(mainQueue); idle(); assert(!ICRCurrent);
    config=&A; available=false; ICRValidateMaterial(); auth(); auth(); fire(); publish(); idle();
    assert(!ICRCurrent); available=true; ICRValidateMaterial(); auth(); auth(); fire(); publish(); idle();
    assert(ICRCurrent && ICRCurrent->material==&bytesA);
    puts("PASS same-generation stale validation, silent stop and missing material recovery");

    // Exercise the extracted production timer path while SpringBoard itself is
    // backgrounded. A visible registered shortcut keeps authorization checks
    // running, but no invisible/unbound shortcut may start background polling.
    ICRForeground=false; visibleShortcut=false; int priorReads=reads;
    ICRValidateMaterial(); idle(); assert(reads==priorReads);
    boundShortcut=true; int priorBoundRetries=shortcutRetries;
    ICRValidateMaterial(); idle(); assert(shortcutRetries==priorBoundRetries+1 && reads==priorReads);
    auto *boundSnapshot=ICRCurrent; auto *boundSettings=boundSnapshot->settings;
    boundSnapshot->settings=&shortcutOff; priorBoundRetries=shortcutRetries;
    ICRValidateMaterial(); idle(); assert(shortcutRetries==priorBoundRetries && reads==priorReads);
    boundSnapshot->settings=boundSettings; boundShortcut=false;
    visibleShortcut=true; int priorRetries=shortcutRetries;
    ICRValidateMaterial(); run(validation); run(mainQueue); idle();
    assert(ICRCurrent && shortcutRetries==priorRetries+1);
    // Lost OFF notification must still restore the shortcut in the background,
    // without visiting either ordinary scene even when the pill is visible.
    int bgPillRestores=shortcutRestores, bgSceneRestores=sceneRestores;
    config=&shortcutOff; ICRValidateMaterial(); run(validation); run(mainQueue);
    auth(); assert(ICRShortcutMaterialRevoked);
    assert(shortcutRestores==bgPillRestores+1 && sceneRestores==bgSceneRestores);
    assert(ICRShortcutMaterialAllowed(1,1,0,ICRShortcutMaterialRevoked));
    assert(!ICRShortcutMaterialAllowed(0,1,1,ICRShortcutMaterialRevoked));
    fire(); publish(); idle();
    assert(ICRCurrent && ICRCurrent->settings==&shortcutOff);
    // Lost re-enable notification commits a new snapshot, not an old on-frame.
    config=&A; ICRValidateMaterial(); run(validation); run(mainQueue); auth();
    assert(ICRShortcutMaterialRevoked);
    assert(!ICRShortcutMaterialAllowed(0,0,1,ICRShortcutMaterialRevoked));
    assert(ICRShortcutMaterialAllowed(1,0,0,ICRShortcutMaterialRevoked));
    fire(); publish(); idle();
    assert(ICRCurrent && !ICRShortcutMaterialRevoked);
    assert(ICRShortcutMaterialAllowed(0,0,1,ICRShortcutMaterialRevoked));
    // Material deletion and missing-snapshot recovery use the same bounded
    // queues with no foreground wake-up and do not spin while decode is busy.
    available=false; ICRValidateMaterial(); run(validation); run(mainQueue);
    auth(); fire(); publish(); idle(); assert(!ICRCurrent);
    available=true; ICRValidateMaterial(); auth(); auth(); fire(); publish(); idle();
    assert(ICRCurrent && ICRCurrent->material==&bytesA);
    // A real authorization stop still revokes every pending/native lease.
    config=&off; ICRValidateMaterial(); run(validation); run(mainQueue); idle();
    assert(!ICRCurrent);
    puts("PASS background shortcut retry, lost toggle events, deletion and recovery");
}
'''
compiler = shutil.which('c++') or shutil.which('clang++') or shutil.which('clang++-16')
if not compiler:
    raise SystemExit('C++17 compiler required')
with tempfile.TemporaryDirectory(prefix='ic-recording-order-') as directory:
    file = Path(directory) / 'order.cpp'
    file.write_text(host + helpers + state + visit + logic + cases)
    for opt in ('-O0', '-O2'):
        exe = Path(directory) / ('order' + opt)
        subprocess.run([compiler, '-std=c++17', '-Wall', '-Wextra', '-Werror', '-UNDEBUG',
                        opt, str(file), '-o', str(exe)], check=True, timeout=90)
        subprocess.run([str(exe)], check=True, timeout=15)
        print('PASS recording scheduler host simulation', opt, flush=True)
