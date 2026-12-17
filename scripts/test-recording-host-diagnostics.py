#!/usr/bin/env python3
"""Recording-only source/mutation contracts and verbatim C diagnostic helpers.

No UIKit, private getter, SpringBoard host or device execution is claimed.
Python checks use explicit failures and remain enabled under python3 -O.
"""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'src/ICRecordingDecorations.m'
HEADER = ROOT / 'Shared/ICRecordingDiagnostics.h'
text, header = SOURCE.read_text(), HEADER.read_text()


def body(source, name):
    match = re.search(r'\b' + re.escape(name) + r'\([^;{}]*\)\s*\{', source)
    if not match:
        return ''
    start = source.index('{', match.start())
    depth = 0
    for token in re.finditer(r'@?"(?:\\.|[^"\\])*"|/\*[\s\S]*?\*/|//[^\n]*|[{}]', source[start:]):
        if token[0] == '{':
            depth += 1
        elif token[0] == '}':
            depth -= 1
            if not depth:
                return source[match.start():start + token.end()]
    return ''


def guards(source):
    bind = body(source, 'ICRBind')
    hook = body(source, 'ICRHook')
    trace = body(source, 'ICRTrace')
    portal = body(source, 'ICRUniquePortal')
    reconcile = source.split('- (void)reconcileNow {', 1)[1].split('- (void)dealloc', 1)[0]
    return {
        'nil result never authorizes a scene host': 'BOOL match = host && identifierMatch &&' in bind,
        'revalidation also rejects a missing host': 'BOOL identity = host && self.element &&' in reconcile,
        'initial inactive is not actual background':
            'ICRForeground = UIApplication.sharedApplication.applicationState != UIApplicationStateBackground;' in source,
        'background revokes, resign-active does not':
            'UIApplicationDidEnterBackgroundNotification' in source and
            'ICRForeground = NO;' in source and 'ICRVisit(YES);' in source and
            'UIApplicationWillResignActiveNotification' not in source,
        'five measured hooks only, no speculative getter':
            len(re.findall(r'ICRHook\(@"', source)) == 5 and
            'trailingView' not in source and 'detachedMinimalView' not in source,
        'hook signature checked before installation and traced':
            hook.index('ICRSignature(method, result, 0)') < hook.index('MSHookMessageEx(') and
            all(event in hook for event in ('ICRTraceHookMissing', 'ICRTraceHookABI',
                                           'ICRTraceHookReady', 'ICRTraceHookOriginalMissing')),
        'trace budget static and checked on main before class reads':
            'static ICRTraceBudget budget;' in trace and
            '!NSThread.isMainThread || !ICRTraceTake(&budget, event)' in trace and
            trace.index('!NSThread.isMainThread || !ICRTraceTake(&budget, event)') < trace.index('class_getName(') and
            source.count('ICRTraceBudget budget;') == 1,
        'only fixed bounded class tokens and scalars logged':
            'char elementClass[81], resultClass[81], nativeClass[81];' in trace and
            trace.count('ICRTraceClassToken(') == 3 and trace.count('NSLog(') == 1 and
            '%@' not in trace and '%p' not in trace and
            all(forbidden not in trace for forbidden in ('description', 'UTF8String', 'ICRead', 'ICWrite', 'open(', 'uuid', 'material')),
        'real native class remains exact and portal direct unique':
            'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")' in bind and
            'for (UIView *v in host.subviews)' in portal and
            'ICRNativeClass(v) != NSClassFromString(@"SBSystemApertureSceneElementAccessoryPortalView")' in portal and
            bool(re.search(r'if \(found\) \{[^{}]*ICRTracePortalAmbiguous[^{}]*return nil;', portal)),
        'getter trace distinguishes identity versus host rejection':
            all(event in bind for event in ('ICRTraceGetterNil', 'ICRTraceGetterIdentityRejected',
                                            'ICRTraceGetterHostRejected', 'ICRTraceGetterAccepted')) and
            'element, result, role, slot == &ICRMinimalKey' in bind,
        'scene arbitration reports duplicate and explicit handoff':
            all(event in bind for event in ('ICRTraceSceneLeadingAlias', 'ICRTraceSceneMinimalDuplicate',
                                            'ICRTraceSceneMinimalHandoff', 'ICRTraceHandoffHeld', 'ICRTraceHandoffExpired')) and
            'ICRSceneTakesSlot(NO, YES, leading.handingOver)' in bind,
        'gate portal and insertion refusals remain differentiated':
            all(event in reconcile for event in ('ICRTraceGateSettings', 'ICRTraceGateMaterial',
                'ICRTraceGateIdentity', 'ICRTraceGateBackground', 'ICRTraceGateVisibility',
                'ICRTracePortalHidden', 'ICRTraceObserverRejected', 'ICRTraceOverlayRejected')),
        'accepted output logged only after final revocation check':
            bool(re.search(r'if \(ICRNeedsRestore\(self.pendingRestore,[^;]*\)\s*\[self restore\];\s*else ICRTrace\(ICRTraceAttached', reconcile)),
        'reconcile diagnostic slot comes from actual bindings':
            'BOOL minimalSlot = r.host == host && l.host != host;' in reconcile and
            'self.role, minimalSlot,' in reconcile,
        'source outcome trace follows generation-guarded publish':
            all(event in body(source, 'ICRStartReload') for event in ('ICRTraceSourceUnauthorized',
                'ICRTraceSourceMissing', 'ICRTraceSourceReady', 'ICRTraceSourceUnstable',
                'ICRTraceSourceInvalid', 'ICRTraceSourceStale')) and
            body(source, 'ICRStartReload').index('ICRCurrent = snapshot; ICRVisit(NO);') <
            body(source, 'ICRStartReload').index('ICRTrace(!enabled'),
        'recording runtime never writes or clears configuration':
            all(token not in source for token in ('ICWriteDecorations(', 'CFPreferencesSet',
                                                  'removeItemAtPath:', 'unlink(', 'ICClearDecoration')),
    }


checks = guards(text)
for name, passed in checks.items():
    if not passed:
        raise SystemExit('FAIL source: ' + name)
    print('PASS source:', name)

mutations = [
    ('nil bind host', 'BOOL match = host && identifierMatch &&', 'BOOL match = identifierMatch &&'),
    ('nil revalidation host', 'BOOL identity = host && self.element &&', 'BOOL identity = self.element &&'),
    ('inactive startup', 'applicationState != UIApplicationStateBackground', 'applicationState == UIApplicationStateActive'),
    ('unbounded reloadable budget', 'static ICRTraceBudget budget;', 'ICRTraceBudget budget;'),
    ('off-main class read', '!NSThread.isMainThread || !ICRTraceTake(&budget, event)', '!ICRTraceTake(&budget, event)'),
    ('raw object logging', 'event=%s role=%ld', 'event=%@ role=%ld'),
    ('unbounded class buffer', 'char elementClass[81]', 'char elementClass[1024]'),
    ('lost getter rejection cause', 'ICRTraceGetterHostRejected', 'ICRTraceGetterIdentityRejected'),
    ('lost scene duplicate cause', 'ICRTraceSceneMinimalDuplicate', 'ICRTraceSceneMinimalHandoff'),
    ('portal ambiguity accepted', 'if (found) {', 'if (NO) {'),
    ('speculative getter hook', '@selector(minimalView),\n        (IMP)ICRSceneMinimal', '@selector(trailingView),\n        (IMP)ICRSceneMinimal'),
    ('lost source stale trace', 'ICRTraceSourceStale', 'ICRTraceSourceReady'),
    ('role inferred diagnostic slot', 'BOOL minimalSlot = r.host == host && l.host != host;', 'BOOL minimalSlot = self.role == ICRRight;'),
]
for name, old, new in mutations:
    if old not in text:
        raise SystemExit('FAIL mutation fixture absent: ' + name)
    if all(guards(text.replace(old, new, 1)).values()):
        raise SystemExit('FAIL escaped mutation: ' + name)
    print('PASS rejected mutation:', name)

harness = r'''
#include <assert.h>
#include <string.h>
#include <stdio.h>
#include "''' + str(HEADER) + r'''"
int main(void) {
    ICRTraceBudget budget = {0};
    assert(!ICRTraceTake(NULL, ICRTraceAttached));
    assert(!ICRTraceTake(&budget, (ICRTraceEvent)-1));
    assert(!ICRTraceTake(&budget, ICRTraceCount));
    assert(budget.total == 0);
    for (unsigned event = 0; event < ICRTraceCount; ++event) {
        ICRTraceBudget per = {0};
        for (unsigned attempt = 0; attempt < 1000; ++attempt)
            assert(ICRTraceTake(&per, (ICRTraceEvent)event) == (attempt < 6));
        assert(per.total == 6 && per.events[event] == 6);
        assert(strcmp(ICRTraceName((ICRTraceEvent)event), "Unknown"));
    }
    unsigned accepted = 0;
    for (unsigned i = 0; i < 100000; ++i)
        accepted += ICRTraceTake(&budget, (ICRTraceEvent)(i % ICRTraceCount));
    assert(accepted == 96 && budget.total == 96);
    unsigned sum = 0;
    for (unsigned event = 0; event < ICRTraceCount; ++event) {
        assert(budget.events[event] <= 6); sum += budget.events[event];
    }
    assert(sum == 96);
    assert(!strcmp(ICRTraceName((ICRTraceEvent)-1), "Unknown"));
    assert(!strcmp(ICRTraceName(ICRTraceCount), "Unknown"));
    char token[81];
    ICRTraceClassToken(NULL, token, sizeof(token)); assert(!strcmp(token, "nil"));
    ICRTraceClassToken("SBSystemApertureSceneElementAccessoryView", token, sizeof(token));
    assert(!strcmp(token, "SBSystemApertureSceneElementAccessoryView"));
    ICRTraceClassToken("ICRecordingObserver_0x123abc_2", token, sizeof(token));
    assert(!strcmp(token, "ICRecordingObserver") && !strstr(token, "123abc"));
    ICRTraceClassToken("NSKVONotifying_ICRecordingObserver_0x123abc_3", token, sizeof(token));
    assert(!strcmp(token, "ICRecordingObserver"));
    ICRTraceClassToken("Bad/Class\n%@", token, sizeof(token)); assert(!strcmp(token, "Bad_Class___"));
    char huge[300]; memset(huge, 'X', sizeof(huge)); huge[299] = 0;
    ICRTraceClassToken(huge, token, sizeof(token)); assert(strlen(token) == 80);
    char tiny[2] = {'Q', 'Z'};
    ICRTraceClassToken("A", tiny, 0); assert(tiny[0] == 'Q' && tiny[1] == 'Z');
    ICRTraceClassToken("A", tiny, 1); assert(tiny[0] == 0 && tiny[1] == 'Z');
    ICRTraceClassToken("A", NULL, 20);
    puts("PASS production diagnostic caps, invalid events, names and class-token redaction");
    return 0;
}
'''
with tempfile.TemporaryDirectory(prefix='ic-recording-diagnostics-') as directory:
    file = Path(directory) / 'trace.c'
    file.write_text(harness)
    for opt in ('-O0', '-O2'):
        executable = Path(directory) / ('trace' + opt)
        subprocess.run(['cc', '-std=c11', '-Wall', '-Wextra', '-Werror', '-UNDEBUG',
                        opt, str(file), '-o', str(executable)], check=True, timeout=90)
        subprocess.run([str(executable)], check=True, timeout=15)
        print('PASS production recording diagnostics C', opt)
print(f'PASS {len(checks)} source contracts; {len(mutations)} mutation negatives; C -O0/-O2')
