#!/usr/bin/env python3
"""Shortcut visibility regression: verbatim C helpers + production call-site contracts.
No UIKit/device execution is claimed. Checks remain live with python -O.
"""
from pathlib import Path
import re, shutil, subprocess, tempfile
ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'src/ICRecordingDecorations.m').read_text()
def require(ok, why):
    if not ok: raise SystemExit('FAIL: ' + why)
def body(text, name):
    m = re.search(r'(?m)^static [^\n;{}]*\b' + re.escape(name) + r'\([^;{}]*\)\s*\{', text)
    require(m is not None, 'missing ' + name)
    start = text.index('{', m.start()); depth = 0
    for token in re.finditer(r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]', text[start:]):
        if token[0] == '{': depth += 1
        elif token[0] == '}':
            depth -= 1
            if not depth: return text[m.start():start+token.end()]
    raise SystemExit('unclosed ' + name)
def contracts(text):
    reconcile = text.split('- (void)reconcileNow {', 1)[1].split('- (void)dealloc', 1)[0]
    active = body(text, 'ICRStateActive'); transition = body(text, 'ICRTransition')
    visible = body(text, 'ICRHasVisibleShortcut'); validate = body(text, 'ICRValidateMaterial')
    binding = body(text, 'ICRBind'); install = body(text, 'ICRInstall')
    return all((
        'return foreground || (!scene && visible);' in body(text, 'ICRRoleActive'),
        'state.role != ICRShortcut, ICRForeground, ICRVisible(state.host)' in active,
        'identity, ICRStateActive(self), ICRVisible(host)' in reconcile,
        reconcile.count('ICRCurrent == expectedSnapshot, ICRStateActive(self)') == 2,
        '!ICRStateActive(state)' in transition and 'ICRStateActive(now)' in transition,
        'ICRRoleActive(scene, ICRForeground, ICRVisible(old.host))' in binding,
        'ICRRoleActive(scene, ICRForeground, ICRVisible(host))' in binding,
        'state.role != ICRShortcut || state.host != host || !ICRVisible(host)' in visible,
        '!ICRMatches(state.element, NO)' in visible,
        'leading.host == host || minimal.host == host' in visible,
        'ICRValidationLoading || (!ICRForeground && !ICRHasVisibleShortcut())' in validate,
        'else if (valid && settingsMatch)' in validate and 'ICRVisitShortcut(NO);' in validate,
        validate.index('ICRCurrent != snapshot') < validate.index('ICRVisitShortcut(NO);'),
        'ICRForeground = NO; ICRVisit(NO);' in install,
        'ICRForeground = YES; ICRReload();' in install,
        # The feature still neither hooks generic views nor invents other roles.
        text.count('ICRHook(@"') == 5,
        'ICRShortcutMaterialRevoked))' in reconcile,
        'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")' in reconcile,
    ))
require(contracts(source), 'shortcut production call sites or isolation missing')
mutations = (
 ('role discrimination', 'return foreground || (!scene && visible);', 'return foreground;'),
 ('scene unchanged', 'return foreground || (!scene && visible);', 'return foreground || visible;'),
 ('entry gate', 'identity, ICRStateActive(self), ICRVisible(host)', 'identity, ICRForeground, ICRVisible(host)'),
 ('post-insert guard', 'ICRCurrent == expectedSnapshot, ICRStateActive(self)', 'ICRCurrent == expectedSnapshot, ICRForeground'),
 ('transition retry', '!ICRStateActive(state)', '!ICRForeground'),
 ('handover', 'ICRRoleActive(scene, ICRForeground, ICRVisible(old.host))', 'ICRForeground'),
 ('timer availability', 'ICRValidationLoading || (!ICRForeground && !ICRHasVisibleShortcut())', 'ICRValidationLoading || !ICRForeground'),
 ('identity fence', '!ICRMatches(state.element, NO)', '!state.element'),
 ('slot fence', 'leading.host == host || minimal.host == host', 'host != nil'),
 ('no blind retry', 'else if (valid && settingsMatch)', 'else if (valid)'),
 ('background event', 'ICRForeground = NO; ICRVisit(NO);', 'ICRForeground = NO; ICRVisit(YES);'),
)
for name, old, new in mutations:
    require(old in source, 'mutation fixture ' + name)
    require(not contracts(source.replace(old, new, 1)), 'mutation escaped: ' + name)
    print('PASS source mutation:', name)
helpers = '\n'.join(body(source, n) for n in ('ICRGate', 'ICRRoleActive', 'ICRShortcutMaterialAllowed', 'ICRNeedsRestore'))
program = r'''
#include <assert.h>
#include <stdio.h>
''' + helpers + r'''
int main(void) {
 unsigned cases=0;
 for (int scene=0; scene<2; ++scene)
 for (int fg=0; fg<2; ++fg)
 for (int visible=0; visible<2; ++visible)
 for (int enabled=0; enabled<2; ++enabled)
 for (int recording=0; recording<2; ++recording)
 for (int frames=0; frames<2; ++frames)
 for (int identity=0; identity<2; ++identity)
 for (int on=0; on<2; ++on)
 for (int revoked=0; revoked<2; ++revoked) {
  int roleActive=ICRRoleActive(scene,fg,visible);
  int actual=ICRGate(enabled,recording,frames,identity,roleActive,visible) &&
             ICRShortcutMaterialAllowed(scene,on,revoked);
  int expected=enabled && recording && frames && identity && visible &&
               (scene ? fg : (on && !revoked));
  assert(!!actual == !!expected);
  if (scene) assert(roleActive == fg); // normal scene contract byte-for-byte equivalent
  if (actual) assert(!ICRNeedsRestore(0,1,1,1,roleActive));
  assert(ICRNeedsRestore(1,1,1,1,roleActive));
  assert(ICRNeedsRestore(0,0,1,1,roleActive));
  assert(ICRNeedsRestore(0,1,0,1,roleActive));
  assert(ICRNeedsRestore(0,1,1,0,roleActive));
  ++cases;
 }
 // The old implementation fails this concrete visible-background shortcut case.
 assert(!ICRGate(1,1,1,1,0,1));
 assert(ICRGate(1,1,1,1,ICRRoleActive(0,0,1),1));
 assert(!ICRGate(1,1,1,1,ICRRoleActive(1,0,1),1));
 assert(!ICRGate(1,1,1,1,ICRRoleActive(0,0,0),0));
 printf("PASS %u exhaustive role/setting/visibility combinations\n",cases);
}
'''
compiler=shutil.which('cc')
require(compiler is not None, 'C compiler required')
with tempfile.TemporaryDirectory(prefix='ic-shortcut-visible-') as td:
    p=Path(td)/'case.c'; p.write_text(program)
    for opt in ('-O0','-O2'):
        exe=Path(td)/('case'+opt)
        subprocess.run([compiler,'-std=c11','-Wall','-Wextra','-Werror','-UNDEBUG',opt,str(p),'-o',str(exe)],check=True)
        subprocess.run([str(exe)],check=True)
        print('PASS production shortcut helper probe',opt)
print('PASS shortcut visibility contracts and isolation')
