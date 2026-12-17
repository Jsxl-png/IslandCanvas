#!/usr/bin/env python3
"""Focused recording handoff checks: exact production C at -O0/-O2.

Source contracts and their mutations check Objective-C wiring. The small C
protocol compositions are models, NOT execution of ICRBind, UIKit, private
SpringBoard hooks, dispatch timing, portal restoration or device animation.
Python -O does not disable any check. No SDK/build/package is required.
"""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'src/ICRecordingDecorations.m'


def block(source, name):
    match = re.search(r'\b' + re.escape(name) + r'\([^;{}]*\)\s*\{', source)
    if not match:
        raise ValueError('missing function: ' + name)
    brace = source.index('{', match.start())
    depth = 0
    tokens = r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]'
    for token in re.finditer(tokens, source[brace:]):
        if token[0] == '{':
            depth += 1
        elif token[0] == '}':
            depth -= 1
            if not depth:
                return source[match.start():brace + token.end()]
    raise ValueError('unbalanced function: ' + name)


def contracts(source):
    bind = block(source, 'ICRBind')
    reconcile = source.split('- (void)reconcileNow {', 1)[1].split('- (void)dealloc', 1)[0]
    nil_lease = bind.split('if (!result && old.host', 1)[1].split('if (!match)', 1)[0]
    callback = nil_lease.split('id current = weakElement;', 1)[1]
    busy = bind.split('if (state.busy) {', 1)[1].split('BOOL ownsOutput', 1)[0]
    keep = bind.split('BOOL keepFrameForSameVisibleHost', 1)[1].split('state.element = element;', 1)[0]
    authority = bind.split('if (otherBinding.host == host)', 1)[1].split('if (!ICRObserve', 1)[0]
    expected_hooks = [
        ('SBSystemApertureStatusBarPillElement', 'leadingView'),
        ('SBSystemApertureStatusBarPillElement', 'minimalView'),
        ('SBSystemApertureSceneElement', 'leadingView'),
        ('SBSystemApertureSceneElement', 'minimalView'),
        ('SBSystemApertureSceneElementAccessoryView', 'layoutSubviews'),
    ]
    return {
        'exact five hooks': re.findall(r'ICRHook\(@"([^"]+)",\s*@selector\(([^)]+)\)', source) == expected_hooks,
        'identifier and exact native host guard':
            'BOOL match = host && ICRMatches(element, scene)' in bind and
            'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")' in bind and
            'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")' in reconcile and
            'strlen(text) == [identifier lengthOfBytesUsingEncoding:NSUTF8StringEncoding]' in source,
        'deterministic identity, not duplicate rejection':
            'ICRSceneSlotOwner(l.host == host, r.host == host)' in reconcile and
            '(self.role == ICRLeft ? 1 : 2)' in reconcile and '!(l.host && l.host == r.host)' not in reconcile,
        'leading precedence and explicit handoff':
            'ICRSceneTakesSlot(slot == &ICRLeadingKey, YES, otherBinding.handingOver)' in authority and
            authority.index('return;') < authority.index('objc_setAssociatedObject(element, other, nil') and
            'objc_setAssociatedObject(element, slot, nil' in authority,
        'stable getters retain binding':
            'old.host == host && !old.handingOver ? old : [ICRBinding new]' in bind and
            'if (binding != old)\n            objc_setAssociatedObject(element, slot, binding,' in bind,
        'duplicate minimal returns before token publication':
            'leading.host == host && !ICRSceneTakesSlot(NO, YES, leading.handingOver)' in bind and
            bind.index('leading.host == host && !ICRSceneTakesSlot') < bind.index('ICRBinding *binding =') and
            'if (old && objc_getAssociatedObject(element, slot) == old)' in bind,
        'new element retires old owner before assignment':
            'if (previous.element && previous.element != element) ICRRetire(host, previous.element);' in bind and
            bind.index('ICRRetire(host, previous.element)') < bind.index('state.element = element;'),
        'bounded nil lease, never renewed':
            'if (old.handingOver) return;' in nil_lease and
            nil_lease.index('if (old.handingOver) return;') < nil_lease.index('old.handingOver = YES;') and
            bool(re.search(r'dispatch_time\(DISPATCH_TIME_NOW, (?:[1-9]\d?|1[0-4]\d|150) \* NSEC_PER_MSEC\)', nil_lease)),
        'nil lease requires owned visible current output': all(s in nil_lease for s in (
            'ICRPresentationAllowed(ICRForeground, ICRVisible(old.host))',
            'prior.element == element && prior.role == role && !prior.pendingRestore && owns',
            'prior.overlay.owner == prior && prior.overlay.active && prior.overlay.frames',
            'prior.overlay.superview == old.host && ICRVisible(prior.overlay)',
            'objc_getAssociatedObject(prior.portal.view, &ICRPortalKey) == prior.portal',
            'ICRUniquePortal(old.host) == prior.portal.view',
            '((UIImageView *)old.host).image == prior.transparent')),
        'nil callback validates exact binding before mutations':
            'if (!current || objc_getAssociatedObject(current, slot) != old) return;' in callback and
            callback.index('objc_getAssociatedObject(current, slot) != old') < callback.index('[CATransaction begin]') and
            'objc_getAssociatedObject(old.host, &ICRStateKey) != prior' in callback and
            'prior.element != current || prior.role != role' in callback,
        'busy retarget deferred and cancellable': all(s in busy for s in (
            'if (!changed && !state.pendingRestore) return;', '[state restore];',
            'dispatch_async(dispatch_get_main_queue()',
            'objc_getAssociatedObject(current, slot) != binding',
            'binding.host != currentHost || binding.handingOver',
            'ICRBind(current, currentHost, role, slot);')) and 'state.element =' not in busy,
        'frame retention same element and owned visible overlay only': all(s in keep for s in (
            'changed && state.element == element && state.host == host',
            '!state.pendingRestore && state.overlay.owner == state && state.overlay.active && state.overlay.frames',
            'state.overlay.superview == host && ICRVisible(state.overlay) && ownsOutput && ICRCurrent',
            'ICRPresentationAllowed(ICRForeground, ICRVisible(host))',
            'if (changed && !keepFrameForSameVisibleHost) [state restore];',
            'if (objc_getAssociatedObject(element, slot) != binding) return;')),
        'retention verifies native portal/image lease': all(s in bind.split('BOOL ownsOutput', 1)[1] for s in (
            'state.portal.owner == state && state.portal.ownsHidden',
            'objc_getAssociatedObject(state.portal.view, &ICRPortalKey) == state.portal',
            'state.portal.view.hidden && state.portal.view.superview == host',
            'ICRUniquePortal(host) == state.portal.view',
            '((UIImageView *)host).image == state.transparent')),
        'binding transaction and main queue':
            bind.startswith('ICRBind(id element, id result, ICRRole role, const void *slot) {\n    if (!NSThread.isMainThread) return;') and
            bind.endswith('@finally { [CATransaction commit]; }\n}') and
            '[CATransaction setDisableActions:YES]' in bind,
    }


def require(ok, message):
    if not ok:
        raise SystemExit('FAIL: ' + message)


def main():
    text = SOURCE.read_text()
    checks = contracts(text)
    for name, ok in checks.items():
        require(ok, 'source contract: ' + name)
        print('PASS source contract:', name)
    # In-memory source-contract mutations; never modify runtime files.
    mutations = [
        ('duplicate identity rejection', 'ICRSceneSlotOwner(l.host == host, r.host == host)', '0', 'deterministic identity, not duplicate rejection'),
        ('minimal steals leading', 'ICRSceneTakesSlot(slot == &ICRLeadingKey, YES, otherBinding.handingOver)', 'YES', 'leading precedence and explicit handoff'),
        ('repeated rebind', 'old.host == host && !old.handingOver ? old : [ICRBinding new]', '[ICRBinding new]', 'stable getters retain binding'),
        ('repeated token publication', 'if (binding != old)', 'if (YES)', 'stable getters retain binding'),
        ('duplicate minimal publishes token', 'leading.host == host && !ICRSceneTakesSlot(NO, YES, leading.handingOver)', 'NO', 'duplicate minimal returns before token publication'),
        ('reuse without retirement', 'if (previous.element && previous.element != element) ICRRetire(host, previous.element);', '(void)previous;', 'new element retires old owner before assignment'),
        ('nil lease renewal', 'if (old.handingOver) return;', '/* renew */', 'bounded nil lease, never renewed'),
        ('unbounded nil deadline', '140 * NSEC_PER_MSEC', '151 * NSEC_PER_MSEC', 'bounded nil lease, never renewed'),
        ('stale nil callback', 'if (!current || objc_getAssociatedObject(current, slot) != old) return;', 'if (!current) return;', 'nil callback validates exact binding before mutations'),
        ('nil frame without visibility', 'prior.overlay.superview == old.host && ICRVisible(prior.overlay)', 'prior.overlay.superview == old.host', 'nil lease requires owned visible current output'),
        ('busy stale callback', 'objc_getAssociatedObject(current, slot) != binding ||', 'NO ||', 'busy retarget deferred and cancellable'),
        ('busy callback revives nil host', 'binding.host != currentHost || binding.handingOver', 'binding.host != currentHost', 'busy retarget deferred and cancellable'),
        ('foreign element keeps frames', 'changed && state.element == element && state.host == host', 'changed && state.host == host', 'frame retention same element and owned visible overlay only'),
        ('inactive overlay keeps frames', 'state.overlay.owner == state && state.overlay.active && state.overlay.frames', 'state.overlay.owner == state && state.overlay.frames', 'frame retention same element and owned visible overlay only'),
        ('foreign portal keeps frames', 'objc_getAssociatedObject(state.portal.view, &ICRPortalKey) == state.portal', 'YES', 'retention verifies native portal/image lease'),
        ('host class broadened', 'BOOL match = host && ICRMatches(element, scene)', 'BOOL match = host', 'identifier and exact native host guard'),
        ('sixth hook', 'ICRHook(@"SBSystemApertureSceneElement", @selector(leadingView),', 'ICRHook(@"UIView", @selector(layoutSubviews), 0, 0, 0);\n    ICRHook(@"SBSystemApertureSceneElement", @selector(leadingView),', 'exact five hooks'),
    ]
    for name, old, new, contract in mutations:
        require(text.count(old) == 1, 'mutation fixture not unique: ' + name)
        require(not contracts(text.replace(old, new, 1))[contract], 'mutation escaped: ' + name)
        print('PASS rejected source mutation:', name)
    portable = text.split('// BEGIN PORTABLE RECORDING HELPERS', 1)[1].split('// END PORTABLE RECORDING HELPERS', 1)[0]
    names = ('ICRSceneTakesSlot', 'ICRSceneSlotOwner', 'ICRNeedsRestore', 'ICRPresentationAllowed', 'ICRActor', 'ICRIdentifier')
    # Extract each complete declaration verbatim, including its return type.
    # Never reconstruct a production signature in the test harness.
    extracted = []
    for name in names:
        function = block(portable, name)
        start = portable.index(function)
        declaration = portable.rfind('\n', 0, start) + 1
        require(portable[declaration:start].strip() == 'static int', 'helper declaration: ' + name)
        extracted.append(portable[declaration:start + len(function)])
    helpers = '\n'.join(extracted)
    harness = '#include <stdio.h>\n#include <string.h>\n' + helpers + HARNESS
    with tempfile.TemporaryDirectory(prefix='ic-recording-handoff-') as td:
        cfile = Path(td) / 'handoff.c'
        cfile.write_text(harness)
        for opt in ('-O0', '-O2'):
            exe = Path(td) / ('handoff' + opt[-1])
            subprocess.run(['cc', '-std=c11', '-Wall', '-Wextra', '-Werror', opt, str(cfile), '-o', str(exe)], check=True)
            subprocess.run([str(exe)], check=True)
            print('PASS exact production helper compile/run', opt)
    print(f'PASS {len(checks)} source contracts, {len(mutations)} rejected mutations; no UIKit execution')


HARNESS = r'''
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL C line %d: %s\n", __LINE__, #x); return 1; } } while (0)
int main(void) {
    /* Exhaustive production predicates, including both aliased-slot orders. */
    for (int leading=0; leading<2; ++leading)
        for (int same=0; same<2; ++same)
            for (int handing=0; handing<2; ++handing)
                CHECK(ICRSceneTakesSlot(leading,same,handing) ==
                    (leading ? 1 : (!same ? 1 : handing)));
    CHECK(ICRSceneSlotOwner(0,0)==0);
    CHECK(ICRSceneSlotOwner(1,0)==1);
    CHECK(ICRSceneSlotOwner(0,1)==2);
    CHECK(ICRSceneSlotOwner(1,1)==1);
    /* Protocol MODEL: repeated aliased getters do not restore or retarget.
       This uses real predicates, but is not execution of ICRBind/UIKit. */
    int owner=1, roleChanges=0, restores=0, handing=0;
    for (int i=0; i<100; ++i) {
        if (ICRSceneTakesSlot(0,owner==1,handing)) { owner=2; ++roleChanges; }
        CHECK(owner==1 && roleChanges==0 && restores==0);
    }
    handing=1; /* explicit nil leading; minimal may now accept this host */
    if (ICRSceneTakesSlot(0,1,handing)) { owner=2; ++roleChanges; }
    CHECK(owner==2 && roleChanges==1 && restores==0);
    if (ICRSceneTakesSlot(1,1,0)) { owner=1; ++roleChanges; }
    CHECK(owner==1 && roleChanges==2);
    /* Fresh minimal first, then leading: leading still wins. */
    owner=2;
    CHECK(ICRSceneTakesSlot(1,1,0)); owner=1;
    CHECK(!ICRSceneTakesSlot(0,1,0) && owner==1);
    /* Distinct hosts are independent, regardless of the other slot's lease. */
    CHECK(ICRSceneTakesSlot(0,0,0) && ICRSceneTakesSlot(1,0,1));
    /* Busy exit must restore on pending/owner/role/snapshot revocation. */
    for (int mask=0; mask<32; ++mask) {
        int pending=mask&1, sameElement=(mask>>1)&1, sameRole=(mask>>2)&1;
        int sameSnapshot=(mask>>3)&1, allowed=(mask>>4)&1;
        CHECK(ICRNeedsRestore(pending,sameElement,sameRole,sameSnapshot,allowed)==
            (!!pending || !sameElement || !sameRole || !sameSnapshot || !allowed));
    }
    CHECK(ICRPresentationAllowed(0,1));
    CHECK(ICRPresentationAllowed(1,0));
    CHECK(!ICRPresentationAllowed(0,0));
    const char *path="/System/Library/CoreServices/SpringBoard.app/SpringBoard";
    CHECK(ICRActor("com.apple.springboard","SpringBoard",path,501,501,16));
    CHECK(!ICRActor("com.apple.Preferences","SpringBoard",path,501,501,16));
    CHECK(!ICRActor("com.apple.springboard","Other",path,501,501,16));
    CHECK(!ICRActor("com.apple.springboard","SpringBoard","/tmp/SpringBoard",501,501,16));
    CHECK(!ICRActor("com.apple.springboard","SpringBoard",path,0,501,16));
    CHECK(!ICRActor("com.apple.springboard","SpringBoard",path,501,0,16));
    CHECK(!ICRActor("com.apple.springboard","SpringBoard",path,501,501,15));
    CHECK(ICRIdentifier("systemApertureElementIdentifierScreenRecording",1));
    CHECK(!ICRIdentifier("prefix-systemApertureElementIdentifierScreenRecording",1));
    CHECK(!ICRIdentifier("SystemApertureElementIdentifierScreenRecording",1));
    CHECK(!ICRIdentifier("CameraRecording",1));
    CHECK(ICRIdentifier("prefix-SCREENREPLAYRECORDING-suffix",0));
    CHECK(!ICRIdentifier("Microphone",0));
    CHECK(!ICRIdentifier(NULL,1));
    puts("PASS C handoff truth tables + explicitly non-UIKit protocol models");
    return 0;
}
'''

if __name__ == '__main__':
    main()
