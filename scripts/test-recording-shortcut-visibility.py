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
    legacy = text.split('@implementation ICRState', 1)[1]
    reconcile = legacy.split('- (void)reconcileNow {', 1)[1].split('- (void)dealloc', 1)[0]
    active = body(text, 'ICRStateActive'); transition = body(text, 'ICRTransition')
    visible = body(text, 'ICRHasVisibleShortcut'); validate = body(text, 'ICRValidateMaterial')
    authorization = body(text, 'ICRCheckAuthorization')
    binding = body(text, 'ICRBind'); install = body(text, 'ICRInstall')
    bound_shortcut = body(text, 'ICRHasBoundShortcut')
    return all((
        'return foreground || (visible && (!scene || shortcutSession));' in body(text, 'ICRRoleActive'),
        'ICRRoleActive(scene, ICRForeground, ICRVisible(state.host), ICRHasShortcutForHost(state.host))' in active,
        'identity, ICRStateActive(self), ICRVisible(host)' in reconcile,
        reconcile.count('ICRCurrent == expectedSnapshot, ICRStateActive(self)') == 2,
        '!ICRStateActive(state)' in transition and 'ICRStateActive(now)' in transition,
        'ICRRoleActive(scene, ICRForeground, ICRVisible(old.host), ICRHasShortcutForHost(old.host))' in binding,
        'ICRRoleActive(scene, ICRForeground, ICRVisible(host), ICRHasShortcutForHost(host))' in binding,
        'state.role != ICRShortcut || state.host != host || !ICRVisible(host)' in visible,
        '!ICRMatches(state.element, NO)' in visible,
        'leading.host == host || minimal.host == host' in visible,
        '!ICRVisible(host)' not in bound_shortcut and 'host.window' not in bound_shortcut,
        'state.role != ICRShortcut' in bound_shortcut and '!ICRMatches(state.element, NO)' in bound_shortcut,
        'leading.host == host || minimal.host == host' in bound_shortcut,
        'if (!ICRForeground && !ICRHasVisibleShortcut())' in validate,
        'ICRCurrent && ICRHasBoundShortcut() &&' in validate and
        '[ICRCurrent.settings[@"recordingShortcutSyncMaterial"] boolValue]' in validate,
        'ICRVisitShortcut(NO);' in validate.split('if (!ICRForeground && !ICRHasVisibleShortcut())', 1)[1].split('ICRValidationLoading = YES;', 1)[0],
        'ICRVisitShortcutRelated(NO);' not in validate.split('if (!ICRForeground && !ICRHasVisibleShortcut())', 1)[1].split('ICRValidationLoading = YES;', 1)[0],
        'ICRAttemptPillHooks();' in validate,
        'else if (valid && settingsMatch)' in validate and 'ICRVisitShortcutRelated(NO);' in validate,
        'ICRCurrent != snapshot' in validate and validate.find('ICRVisitShortcutRelated(NO);') >= 0 and
            validate.find('ICRCurrent != snapshot') < validate.find('ICRVisitShortcutRelated(NO);'),
        'ICRForeground = NO; ICRVisit(NO);' in install,
        'ICRForeground = YES; ICRReload();' in install,
        # The feature still neither hooks generic views nor invents other roles.
        'ICRHook(@"SBSystemApertureSceneElement", @selector(leadingView)' in install,
        'objc_addLoadImageFunc(ICRPillImageLoaded);' in install,
        'ICRAttemptPillHooks();' in install,
        text.count('ICRHook(@"') == 5,
        'ICRShortcutMaterialAllowed(scene, shortcutSession,' in reconcile,
        '(void)shortcutSession;' in body(text, 'ICRShortcutMaterialAllowed'),
        'return scene || (shortcutSyncMaterial && !revoked);' in body(text, 'ICRShortcutMaterialAllowed'),
        'ICRVisitShortcut(YES);' in authorization,
        'ICRVisitShortcutRelated(YES);' not in authorization,
        'ICRVisitRecordingScenes(restore);' in body(text, 'ICRVisitShortcutRelated'),
        'ICRRefreshShortcutScenes' in text,
        'UIScreen *screen=sceneHost.window.screen;' in body(text, 'ICRHasShortcutForHost'),
        'if (!screen) return NO;' in body(text, 'ICRHasShortcutForHost'),
        'host.window.screen!=screen' in body(text, 'ICRHasShortcutForHost'),
        'if (scene && shortcutSession) self.shortcutRelated = YES;' in reconcile,
        'if (related || state.shortcutRelated)' in body(text, 'ICRVisitRecordingScenes'),
        'if (!related) state.shortcutRelated=NO;' in body(text, 'ICRVisitRecordingScenes'),
        'if (state.role == ICRShortcut) ICRRefreshShortcutScenes();' in body(text, 'ICRRetire'),
        'ICRCleanupInvisibleShortcutHosts();' in body(text, 'ICRValidateMaterial'),
        body(text, 'ICRValidateMaterial').find('ICRCleanupInvisibleShortcutHosts();') <
            body(text, 'ICRValidateMaterial').find('if (ICRValidationLoading) return;'),
        'state.role==ICRShortcut && !ICRVisible(host)' in body(text, 'ICRCleanupInvisibleShortcutHosts'),
        '[state restoreForVisibility];' in body(text, 'ICRCleanupInvisibleShortcutHosts'),
        body(text, 'ICRCleanupInvisibleShortcutHosts').count('[state restore];') == 0,
        'state.shortcutRelated &&' in body(text, 'ICRCleanupInvisibleShortcutHosts'),
        '[state reconcile];' in body(text, 'ICRCleanupInvisibleShortcutHosts'),
        'state.shortcutRelated=NO;' in body(text, 'ICRCleanupInvisibleShortcutHosts'),
        'if (state.role==ICRShortcut) ICRRefreshShortcutScenes();' in body(text, 'ICRObservedLayout'),
        'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")' in reconcile,
        ('else if ((!valid || !settingsMatch) && ICRRetryMissing(ICRRightLoading, ICRRightReloadQueued))' in body(text, 'ICRRightValidateMaterial') and
         'else if (valid && settingsMatch) ICRRightVisit(NO);' in body(text, 'ICRRightValidateMaterial')),
    ))
require(contracts(source), 'shortcut production call sites or isolation missing')
mutations = (
 ('screen fence', 'host.window.screen!=screen', 'NO'),
 ('screen presence', 'if (!screen) return NO;', 'if (NO) return NO;'),
 ('background cleanup', 'ICRCleanupInvisibleShortcutHosts();', '/* omitted cleanup */'),
 ('exit cleanup', 'if (related || state.shortcutRelated)', 'if (related)'),
 ('retirement refresh', 'if (state.role == ICRShortcut) ICRRefreshShortcutScenes();\n    }\n    // A reused', '/* no refresh */\n    }\n    // A reused'),
 ('role discrimination', 'return foreground || (visible && (!scene || shortcutSession));', 'return foreground;'),
 ('scene unchanged', 'return foreground || (visible && (!scene || shortcutSession));', 'return foreground || visible;'),
 ('entry gate', 'identity, ICRStateActive(self), ICRVisible(host)', 'identity, ICRForeground, ICRVisible(host)'),
 ('post-insert guard', 'ICRCurrent == expectedSnapshot, ICRStateActive(self)', 'ICRCurrent == expectedSnapshot, ICRForeground'),
 ('transition retry', '!ICRStateActive(state)', '!ICRForeground'),
 ('handover', 'ICRRoleActive(scene, ICRForeground, ICRVisible(old.host), ICRHasShortcutForHost(old.host))', 'ICRForeground'),
 ('timer availability', '[ICRCurrent.settings[@"recordingShortcutSyncMaterial"] boolValue]', 'NO'),
 ('identity fence', 'state.host != host || !ICRVisible(host) ||\n            !ICRMatches(state.element, NO)', 'state.host != host || !ICRVisible(host) ||\n            !state.element'),
 ('slot fence', 'leading.host == host || minimal.host == host', 'host != nil'),
 ('background event', 'ICRForeground = NO; ICRVisit(NO);', 'ICRForeground = NO; ICRVisit(YES);'),
 ('shortcut-scene gate', 'else if (valid && settingsMatch) {\n                    ICRVisitShortcutRelated(NO);', 'else if (valid && settingsMatch) {\n                    ICRVisitShortcut(NO);'),
 ('shortcut retry hook', 'objc_addLoadImageFunc(ICRPillImageLoaded);', 'ICRAttemptPillHooks();'),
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
 for (int shortcutSession=0; shortcutSession<2; ++shortcutSession)
 for (int fg=0; fg<2; ++fg)
 for (int visible=0; visible<2; ++visible)
 for (int enabled=0; enabled<2; ++enabled)
 for (int recording=0; recording<2; ++recording)
 for (int frames=0; frames<2; ++frames)
 for (int identity=0; identity<2; ++identity)
 for (int on=0; on<2; ++on)
 for (int revoked=0; revoked<2; ++revoked) {
  int roleActive=ICRRoleActive(scene,fg,visible,shortcutSession);
  int actual=ICRGate(enabled,recording,frames,identity,roleActive,visible) &&
             ICRShortcutMaterialAllowed(scene,shortcutSession,on,revoked);
  int allowed = scene || (on && !revoked);
  int expected=enabled && recording && frames && identity && visible && roleActive && allowed;
  assert(!!actual == !!expected);
  if (!scene && shortcutSession) assert(roleActive == (fg || visible));
  if (scene) assert(allowed); // Left/right material ignores toggle and revoke latch.
  else assert(allowed == (on && !revoked)); // Only the independent shortcut point is gated.
  if (actual) assert(!ICRNeedsRestore(0,1,1,1,roleActive));
  assert(ICRNeedsRestore(1,1,1,1,roleActive));
  assert(ICRNeedsRestore(0,0,1,1,roleActive));
  assert(ICRNeedsRestore(0,1,0,1,roleActive));
  assert(ICRNeedsRestore(0,1,1,0,roleActive));
  ++cases;
 }
 // A visible background shortcut remains subject to its independent role and
 // identity/visibility gates, while the material switch touches only that point.
 assert(ICRRoleActive(0,0,1,0));
 assert(ICRRoleActive(1,0,1,1));
 assert(!ICRRoleActive(1,0,1,0));
 assert(ICRShortcutMaterialAllowed(1,1,0,1));
 assert(ICRShortcutMaterialAllowed(1,0,0,1));
 assert(ICRShortcutMaterialAllowed(0,1,1,0));
 assert(!ICRShortcutMaterialAllowed(0,1,0,0));
 assert(!ICRShortcutMaterialAllowed(0,0,1,1));
 assert(ICRGate(1,1,1,1,1,1));
 assert(!ICRGate(1,1,1,1,0,1));
 assert(!ICRGate(1,1,1,0,1,1));
 assert(!ICRGate(1,1,1,1,1,0));
 printf("PASS %u exhaustive shortcut/session/scene combinations\n",cases);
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
        print('PASS production shortcut/session helper probe',opt)
print('PASS shortcut visibility contracts and isolation')
