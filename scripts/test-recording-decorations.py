#!/usr/bin/env python3
"""Portable executable tests for recording identity, gate, scales and source contract."""
from pathlib import Path
import re, subprocess, tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'src/ICRecordingDecorations.m'
text = SOURCE.read_text()
match = re.search(r'// BEGIN PORTABLE RECORDING HELPERS\n(.*?)// END PORTABLE RECORDING HELPERS', text, re.S)
if not match:
    raise SystemExit('FAIL: portable helper region absent')
helpers = match.group(1)
constructor = text.split('static void ICRConstructor(void)', 1)[1]
# ICRActor keeps its portable major-only signature; it is actor evidence only.
# The real entry point first applies the shared exact version + hardware policy.
checks = {
    'closed target policy before actor and dispatch':
        '#import "../Shared/ICDeviceSupport.h"' in text and
        'if (!ICStartupTargetSupported()) return;' in constructor and
        constructor.index('ICStartupTargetSupported()') < constructor.index('ICRIsActor()') <
        constructor.index('dispatch_async('),
    'exact mobile SpringBoard identity': 'getuid(), geteuid()' in text and 'NSProcessInfo.processInfo.operatingSystemVersion.majorVersion' in text,
    'runtime signature validation before hook': 'ICRSignature(method, result, 0)' in text,
    'all five narrow SB hooks': all(s in text for s in (
        'SBSystemApertureStatusBarPillElement', 'SBSystemApertureSceneElement',
        'SBSystemApertureSceneElementAccessoryView', '@selector(leadingView)',
        '@selector(minimalView)', '@selector(layoutSubviews)')),
    'only screen recording identifiers': 'screenreplayrecording' in helpers and 'systemApertureElementIdentifierScreenRecording' in helpers,
    'both gates and selected material': 'recordingSelectedID' in text and 'ICRCurrent.frames != nil' in text,
    'safe frame boundaries': 'frames.keyTimes.count != frames.images.count + 1' in text and '[end doubleValue] == 1.0' in text,
    'no global view hooks or hierarchy scan': 'MSHookMessageEx(UIView' not in text and 'objc_getClassList' not in text and 'subviews' in text,
    'no broad animation removal': 'removeAllAnimations' not in text,
    'generation checked publication': 'if (ICRAcceptGeneration(generation, ICRGeneration))' in text,
    'source byte limit': 'data.length <= 30u * 1024u * 1024u' in text,
    'weak host registry': 'weakObjectsHashTable' in text,
    'settings domain notification': 'ICDecorationsChangedNotification' in text,
    'owned transparent excluded from recapture': 'ICRCaptureImage(self.ownsImage, latest == self.transparent,' in text,
    'reuse retires identity and both old slots': all(s in text for s in (
        'ICRRetire(host, stale.element)', '[state restore]; state.element = nil;',
        'if (leading.host == host)', 'if (minimal.host == host)')),
    'material events revoke before queued reload': all(s in text for s in (
        'notify_register_dispatch(ICSettingsNotification.UTF8String',
        '++ICRGeneration; ICRCurrent = nil; ICRVisit(YES);', 'ICRForeground = YES; ICRReload();')),
    'busy revoke is retained': 'if (self.busy) { self.pendingRestore = YES; return; }' in text,
    'final setter is followed by revocation check': bool(re.search(
        r'if \(!overlay\.active\) overlay\.active = YES;\s*self\.mutating = NO; self\.busy = NO;[\s\S]*?'
        r'if \(ICRNeedsRestore\(self\.pendingRestore,[\s\S]*?\[self restore\];\s*\}', text)),
    'bounded unchanged material validation does not restart': all(s in text for s in (
        'ICRValidationLoading || !ICRCurrent || !ICRForeground',
        '[current isEqualToData:snapshot.material]', 'ICRCurrent == snapshot && !valid',
        'timerWithTimeInterval:2 repeats:YES')),
}
failed = [name for name, ok in checks.items() if not ok]
for name, ok in checks.items(): print(('PASS' if ok else 'FAIL') + ' static: ' + name)
if failed: raise SystemExit('static contract failures: ' + ', '.join(failed))

harness = r'''
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
''' + helpers + r'''
int main(void) {
 const char *path="/System/Library/CoreServices/SpringBoard.app/SpringBoard";
 assert(ICRActor("com.apple.springboard","SpringBoard",path,501,501,16));
 assert(ICRActor("com.apple.springboard","SpringBoard",path,501,501,26));
 assert(!ICRActor("com.apple.Preferences","SpringBoard",path,501,501,17));
 assert(!ICRActor("com.apple.springboard","preferences",path,501,501,17));
 assert(!ICRActor("com.apple.springboard","SpringBoard","/tmp/SpringBoard",501,501,17));
 assert(!ICRActor("com.apple.springboard","SpringBoard",path,0,501,17));
 assert(!ICRActor("com.apple.springboard","SpringBoard",path,501,0,17));
 assert(!ICRActor("com.apple.springboard","SpringBoard",path,501,501,15));
 assert(ICRIdentifier("prefix-ScreenReplayRecording-suffix",0));
 assert(ICRIdentifier("SCREENREPLAYRECORDING",0));
 assert(!ICRIdentifier("screenreplayrecordin",0));
 assert(!ICRIdentifier("CameraRecording",0));
 assert(ICRIdentifier("systemApertureElementIdentifierScreenRecording",1));
 assert(!ICRIdentifier("SystemApertureElementIdentifierScreenRecording",1));
 assert(!ICRIdentifier("prefix-systemApertureElementIdentifierScreenRecording",1));
 assert(!ICRIdentifier("screenreplayrecording",1));
 assert(ICRGate(1,1,1,1,1,1));
 assert(!ICRGate(0,1,1,1,1,1)); assert(!ICRGate(1,0,1,1,1,1));
 assert(!ICRGate(1,1,0,1,1,1)); assert(!ICRGate(1,1,1,0,1,1));
 assert(!ICRGate(1,1,1,1,0,1)); assert(!ICRGate(1,1,1,1,1,0));
 assert(fabs(ICRScale(1.25)-1.25)<1e-9);
 assert(ICRScale(-9)==0.5 && ICRScale(7)==5 && ICRScale(NAN)==1);
 assert(ICROffset(-9)==-5 && ICROffset(9)==5 && ICROffset(INFINITY)==0);
 assert(ICRSideLength(1)==20 && ICRSideLength(1.5)==30);
 // Production predicate with a repeat-reconcile model (NOT UIKit execution).
 int native=17, transparent=23, saved=native, latest=native, owns=0, source=native;
 for (int layout=0;layout<4;++layout) {
   if (ICRCaptureImage(owns,latest==transparent,latest==source)) { saved=latest; source=latest; }
   owns=1; latest=transparent;
 }
 assert(saved==native); latest=saved; owns=0; assert(latest==native);
 // A real system image change is sampled, our owned placeholder never is.
 assert(!ICRCaptureImage(1,1,0)); assert(ICRCaptureImage(1,0,0));
 assert(!ICRCaptureImage(0,0,1)); assert(ICRCaptureImage(0,1,0));
 unsigned long generation=7, captured=7;
 assert(ICRAcceptGeneration(captured,generation));
 ++generation; // deletion / source notification revokes before async completion
 assert(!ICRAcceptGeneration(captured,generation));
 assert(ICRAcceptGeneration(generation,generation));
 // Retired identity must fail the real gate on repeated layouts, even if its
 // former element object still exists; binding clearing is source-checked.
 for (int layout=0;layout<4;++layout) assert(!ICRGate(1,1,1,0,1,1));
 // Final native setter re-enters retire: busy defers restore, but the real
 // exit predicate must require restoration even when another identity matches.
 assert(ICRNeedsRestore(1,1,1,1,1)); assert(ICRNeedsRestore(0,0,1,1,1));
 assert(ICRNeedsRestore(0,1,0,1,1)); assert(ICRNeedsRestore(0,1,1,0,1));
 assert(ICRNeedsRestore(0,1,1,1,0)); assert(!ICRNeedsRestore(0,1,1,1,1));
 int pending=1, nativeHidden=1, overlayAttached=1;
 if (ICRNeedsRestore(pending,0,1,1,1)) { nativeHidden=0; overlayAttached=0; pending=0; }
 assert(!nativeHidden && !overlayAttached && !pending);
 puts("PASS executable recording helper cases"); return 0;
}
'''
with tempfile.TemporaryDirectory(prefix='ic-recording-') as td:
    cfile = Path(td) / 'test.c'
    cfile.write_text(harness)
    for opt in ('-O0', '-O2'):
        exe = Path(td) / ('test' + opt[-1])
        subprocess.run(['cc', '-std=c11', '-Wall', '-Wextra', '-Werror', opt,
                        str(cfile), '-lm', '-o', str(exe)], check=True)
        subprocess.run([str(exe)], check=True)
        print('PASS C helper build/run', opt)
print(f'PASS {len(checks)} source contracts')
