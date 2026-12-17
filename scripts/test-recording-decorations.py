#!/usr/bin/env python3
"""Recording source contracts + verbatim portable C (-O0/-O2).

Python checks survive -O. Handwritten repeat-reconcile/protocol compositions
below are explicitly NOT UIKit execution; production helper predicates and
separate call-site contracts provide their evidence.
"""
from pathlib import Path
import re, subprocess, tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'src/ICRecordingDecorations.m'
text = SOURCE.read_text()
media = (ROOT / 'Shared/ICDecorationMedia.m').read_text()
preview = (ROOT / 'prefs/ICDecorationMaterialController.m').read_text()

def block(source, name):
    match = re.search(r'\b' + re.escape(name) + r'\([^;{}]*\)\s*\{', source)
    if not match:
        raise ValueError(name)
    brace = source.index('{', match.start())
    depth = 0
    for token in re.finditer(r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]', source[brace:]):
        if token[0] == '{': depth += 1
        elif token[0] == '}':
            depth -= 1
            if not depth: return source[match.start():brace + token.end()]
    raise ValueError(name)

reload = block(text, 'ICRReload')
start = block(text, 'ICRStartReload')
validate = block(text, 'ICRValidateMaterial')
playback = block(text, 'ICRPlaybackSpeed')
compact_speed_gate = block(text, 'ICRNeedsCompactSpeed')
prepare = block(media, 'ICDecorationPrepareAsset')
reader = block(media, 'ICDecorationReadMaterial')
authorization = block(text, 'ICRCheckAuthorization')
revoke = block(text, 'ICRRevokeCurrent')
bind = block(text, 'ICRBind')
reconcile_now = text.split('- (void)reconcileNow {', 1)[1].split('- (void)dealloc', 1)[0]
reconcile = text.split('- (void)reconcile {', 1)[1].split('- (void)dealloc', 1)[0]
restore = text.split('@implementation ICRState', 1)[1].split('- (void)restore {', 1)[1].split('- (void)reconcile {', 1)[0]
portal_restore = text.split('@implementation ICRPortal', 1)[1].split('@end', 1)[0]

def event_reload_only(source):
    for name in ('ICDecorationsChangedNotification', 'ICSettingsNotification'):
        event = source.split('notify_register_dispatch(' + name + '.UTF8String', 1)[1].split('});', 1)[0]
        if ('ICRReload();' not in event or 'ICRCurrent = nil' in event or
                'ICRVisit(YES)' in event or 'ICRRevokeCurrent();' in event):
            return False
    return True

def preflight_guards(source):
    body = block(source, 'ICRStartReload')
    try:
        stop = body.index('if (!enabled || !uuid.length)')
        revoke_at = body.index('ICRRevokeCurrent();', stop)
        stop_end = body.index('\n            }', revoke_at)
        read = body.index('ICDecorationReadMaterial(uuid)')
        decode = body.index('ICDecorationPrepareAsset(')
        final_read = body.index('NSDictionary *finalSettings')
        commit = body.index('ICRCurrent = snapshot; ICRVisit(NO);')
    except ValueError:
        return False
    return (body.index('ICReadDecorations()') < stop < revoke_at < stop_end < read < decode < final_read < commit and
            body[:decode].count('ICRRevokeCurrent();') == 1 and
            body[stop:stop_end].count('ICRRevokeCurrent();') == 1 and
            'ICRCurrent = nil' not in body and 'ICRVisit(YES)' not in body)

def missing_recovery_guards(source):
    body = block(source, 'ICRValidateMaterial')
    try:
        gate = body[:body.index('ICRValidationLoading = YES;')]
        missing = body[body.index('if (!snapshot)'):body.index('dispatch_async(ICRValidationQueue')]
    except ValueError:
        return False
    return ('!ICRCurrent' not in gate and
            'dispatch_async(ICRControlQueue' in missing and
            'ICRAuthorizationAllows(settings != nil' in missing and
            'if (!authorized) ICRRevokeCurrent();' in missing and
            'else if (ICRRetryMissing(ICRLoading, ICRReloadQueued)) ICRReload();' in missing and
            'ICDecorationReadMaterial' not in missing and 'ICDecorationPrepareAsset' not in missing)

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
    'source byte limit delegated to shared asset':
        '#define IC_DM_BYTES (30u * 1024u * 1024u)' in media and
        'material.length > IC_DM_BYTES' in prepare and
        'ICDecorationPrepareAsset(uuid, data, ICRCachedAsset)' in start and
        'ICDMReadFD(fd, &length)' in reader and 'st->st_size <= IC_DM_BYTES' in media,
    'weak host registry': 'weakObjectsHashTable' in text,
    'settings domain notification': 'ICDecorationsChangedNotification' in text,
    'effective compact album clock is shared by both recording island roles and preview':
        'ICRResolvePlaybackSpeed(' in playback and
        'ICRResolvePlaybackSpeed(YES, followsCompactMedia' in preview and
        'ICRecordingPlayback.h' in preview and
        'return [settings[@"recordingSyncCompactPlayback"] boolValue] &&' in compact_speed_gate and
        'ICRSceneLeading' in text and 'ICRSceneMinimal' in text and
        'overlay.playbackSpeed != expectedSnapshot.playbackSpeed' in reconcile,
    'playback speed is read before decode and stable-checked before snapshot commit':
        'NSDictionary *compactSettings = ICRNeedsCompactSpeed(settings) ? ICReadSettings() : nil;' in start and
        'NSDictionary *finalCompactSettings = ICRNeedsCompactSpeed(settings) ? ICReadSettings() : nil;' in start and
        'BOOL compactSpeedStable = !ICRNeedsCompactSpeed(settings)' in start and
        'compactSpeedStable && ICRFramesValid(asset.frames)' in start and
        '|| !compactSpeedStable) ICRReload();' in start,
    'periodic recovery detects missed shared media-speed notifications':
        'BOOL playbackSpeedMatch = ICRPlaybackSpeed(settings, compactPlaybackSpeed) == snapshot.playbackSpeed;' in validate and
        '[settings isEqualToDictionary:snapshot.settings] && playbackSpeedMatch' in validate and
        '(!valid || !settingsMatch)' in validate,
    'owned transparent excluded from recapture': 'ICRCaptureImage(self.ownsImage, latest == self.transparent,' in text,
    'reuse retires identity and both old slots': all(s in text for s in (
        'ICRRetire(host, stale.element)', '[state restore]; state.element = nil;',
        'if (leading.host == host)', 'if (minimal.host == host)')),
    'material events retain the installed frame until candidate commit':
        event_reload_only(text) and preflight_guards(text) and
        '++ICRGeneration' in reload and '40 * NSEC_PER_MSEC' in reload and
        'ICRCurrent = nil' not in reload and 'ICRVisit(YES)' not in reload and
        'ICRCurrent = snapshot; ICRVisit(NO);' in start and
        'ICRForeground = YES; ICRReload();' in text,
    'same-element shared scene host uses one authoritative slot and preserves exact identity':
        'ICRSceneSlotOwner(l.host == host, r.host == host)' in reconcile_now and
        '!(l.host && l.host == r.host)' not in reconcile_now and
        'ICRSceneTakesSlot(NO, YES, leading.handingOver)' in bind and
        'slot == &ICRLeadingKey && minimal.host == host' in bind and
        'objc_setAssociatedObject(element, &ICRMinimalKey, nil' in bind and
        'if (!match)' in bind and
        'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")' in bind and
        'BOOL changed = state.element != element || state.role != role;' in bind,
    'different-element reuse restores old owner before binding new one':
        'if (previous.element && previous.element != element) ICRRetire(host, previous.element);' in bind and
        'if (state && state.element == element)' in block(text, 'ICRRetire'),
    'scene left/right role and common recording snapshot are applied at reconcile':
        'ICRSceneLeading' in text and 'ICRSceneMinimal' in text and
        'overlay.frames != ICRCurrent.frames' in reconcile_now and
        'overlay.frames = ICRCurrent.frames' in reconcile_now and
        'self.role == ICRLeft ? @"ccLeftScale" : @"ccRightScale"' in reconcile_now,
    'unknown host and ambiguous portal fail closed and restore':
        'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")' in reconcile_now and
        bool(re.search(r'if \(found\) \{[^{}]*ICRTracePortalAmbiguous[^{}]*return nil;', block(text, 'ICRUniquePortal'))) and
        'if (scene && (!portal' in reconcile_now and
        '[self restore]; return;' in reconcile_now,
    'scene layout hook reconciles delayed portal attachment':
        'ICRHook(@"SBSystemApertureSceneElementAccessoryView", @selector(layoutSubviews)' in text and
        '[(ICRState *)objc_getAssociatedObject(self, &ICRStateKey) reconcile];' in block(text, 'ICRSceneLayout') and
        'if (overlay.superview != host || !overlay.window' in reconcile_now,
    'expand and music-jump hooks commit image and host changes atomically':
        all('ICRAtomic(^{' in block(text, name) for name in
            ('ICRObservedLayout','ICRObservedMove','ICRObservedClips','ICRObservedHidden','ICRBind','ICRSceneLayout')) and
        'ICRAtomicNoActions(^{' in block(text, 'ICRObservedImage') and
        'static void ICRAtomicNoActions' in text and
        'if (changed && !keepFrameForSameVisibleHost) [state restore];' in block(text, 'ICRBind') and
        'state.overlay.superview == host && ownsOutput && ICRCurrent && ICRForeground && ICRVisible(host)' in block(text, 'ICRBind'),
    'busy revoke is retained': 'if (self.busy) { self.pendingRestore = YES; return; }' in text,
    'final setter is followed by revocation check': bool(re.search(
        r'if \(!overlay\.active\) overlay\.active = YES;[\s\S]*?self\.mutating = NO; self\.busy = NO;[\s\S]*?'
        r'if \(ICRNeedsRestore\(self\.pendingRestore,[\s\S]*?\[self restore\];\s*else ICRTrace\(ICRTraceAttached', text)),
    'bounded unchanged material validation checks current settings off decode lanes': all(s in text for s in (
        'ICRValidationQueue = dispatch_queue_create', 'ICReadDecorations()',
        '[current isEqualToData:snapshot.material]',
        'BOOL settingsMatch = [settings isEqualToDictionary:snapshot.settings]',
        'ICRCurrent != snapshot', 'timerWithTimeInterval:2 repeats:YES')) and
        'dispatch_async(ICRValidationQueue' in validate and
        'dispatch_async(ICRQueue' not in validate and
        'ICRRetryMissing(ICRLoading, ICRReloadQueued)' in validate,
    'empty snapshots recover only when authorized and no reload is pending': missing_recovery_guards(text),
    'stop authorization check does not wait for decode queue': all(s in text for s in (
        'ICRControlQueue = dispatch_queue_create', 'ICRAuthorizationCheckQueued = YES; ICRCheckAuthorization();',
        'ICRRevokeCurrent();')) and
        'dispatch_async(ICRControlQueue' in authorization and
        'ICRAuthorizationAllows(settings != nil' in authorization and
        'ICRAcceptGeneration(generation, ICRGeneration)' in authorization and
        'ICRCurrent == snapshot && !authorized' in authorization and
        'ICDecorationReadMaterial' not in authorization and
        'ICDecorationPrepareAsset' not in authorization and
        reload.index('ICRCheckAuthorization();') < reload.index('dispatch_after('),
    'background serial read prepares candidate before guarded main commit':
        'DISPATCH_QUEUE_SERIAL' in text and
        start.index('dispatch_async(ICRQueue') < start.index('ICReadDecorations()') <
        start.index('ICDecorationReadMaterial(uuid)') < start.index('ICDecorationPrepareAsset(') <
        start.index('NSDictionary *finalSettings') < start.index('ICRCurrent = snapshot; ICRVisit(NO);') and
        'ICDecorationPrepareAsset(uuid, data, ICRCachedAsset)' in start,
    'one asset cache retains only exact identifier and bytes':
        text.count('static ICDecorationAsset *ICRCachedAsset;') == 1 and
        'if (asset) ICRCachedAsset = asset' in start and
        '[canonical isEqualToString:previous.identifier]' in prepare and
        '[snapshot isEqualToData:previous.material]' in prepare and
        'return previous;' in prepare,
    'final settings, shared speed and generation guard install':
        '[settings isEqual:finalSettings] && compactSpeedStable && ICRFramesValid(asset.frames)' in start and
        'BOOL compactSpeedStable = !ICRNeedsCompactSpeed(settings)' in start and
        bool(re.search(r'if \(ICRAcceptGeneration\(generation, ICRGeneration\)\)\s*\{\s*ICRCurrent = snapshot; ICRVisit\(NO\);', start)) and
        'if (![settings isEqual:finalSettings] || !compactSpeedStable) ICRReload();' in start and
        'if (ICRReloadQueued) ICRStartReload();' in start,
    'validation cannot revoke a newer snapshot or generation':
        'if (!ICRAcceptGeneration(generation, ICRGeneration) || ICRCurrent != snapshot) return;' in validate and
        'if (!ICRAcceptGeneration(generation, ICRGeneration) || ICRCurrent) return;' in validate and
        'ICRRevokeCurrent();' in validate and 'ICRReload();' in validate,
    'every explicit revoke fences pending decode before restoring native':
        revoke.index('++ICRGeneration') < revoke.index('ICRCurrent = nil') < revoke.index('ICRVisit(YES)') and
        text.count('ICRCurrent = nil; ICRVisit(YES);') == 1,
    'frames installed before native portal is hidden':
        reconcile.index('overlay.frames =') < reconcile.index('self.portal.ownsHidden = YES') and
        'if (((UIImageView *)host).image != self.transparent)' in reconcile,
    'native restoration never depends on overlay animation activity':
        all(s in restore for s in ('[self.overlay removeFromSuperview]; self.overlay.frames = nil;',
            '[self.portal restore]; self.portal = nil;', '((UIImageView *)host).image == self.transparent',
            '((UIImageView *)host).image = self.savedImage',
            'self.ownsClips && host && !host.clipsToBounds', 'host.clipsToBounds = self.savedClips')) and
        'if (self.overlay.active)' not in restore,
    'portal restore requires ownership and observed writes relinquish it':
        'self.ownsHidden && objc_getAssociatedObject(v, &ICRPortalKey) == self && v.hidden' in portal_restore and
        'v.hidden = self.savedHidden;' in portal_restore and
        'state.savedImage = ((UIImageView *)object).image;' in block(text, 'ICRObservedImage') and
        'state.ownsImage = NO;' in block(text, 'ICRObservedImage') and
        'state.ownsClips = NO;' in block(text, 'ICRObservedClips'),
}
failed = [name for name, ok in checks.items() if not ok]
for name, ok in checks.items(): print(('PASS' if ok else 'FAIL') + ' static: ' + name)
if failed: raise SystemExit('static contract failures: ' + ', '.join(failed))
# Focused, in-memory source guard mutations. Explicit exceptions (not Python
# assert) keep mutation checking live under python3 -O.
before_read = 'if (enabled && uuid.length) data = ICDecorationReadMaterial(uuid);'
before_decode = 'ICDecorationAsset *asset = data ? ICDecorationPrepareAsset(uuid, data, ICRCachedAsset) : nil;'
event = 'dispatch_get_main_queue(), ^(__unused int token) { ICRReload(); });'
for name, old, new, guard in (
    ('native restore before media read', before_read,
     'ICRCurrent = nil; ICRVisit(YES); ' + before_read, preflight_guards),
    ('native restore before candidate decode', before_decode,
     'ICRCurrent = nil; ICRVisit(YES); ' + before_decode, preflight_guards),
    ('notification eager revoke', event,
     'dispatch_get_main_queue(), ^(__unused int token) { ICRCurrent = nil; ICRVisit(YES); ICRReload(); });', event_reload_only),
    ('empty snapshot timer suppression',
     'if (ICRValidationLoading || !ICRForeground) return;',
     'if (ICRValidationLoading || !ICRCurrent || !ICRForeground) return;', missing_recovery_guards),
    ('empty snapshot retries while decoding',
     'else if (ICRRetryMissing(ICRLoading, ICRReloadQueued)) ICRReload();',
     'else ICRReload();', missing_recovery_guards),
):
    if old not in text: raise SystemExit('FAIL mutation fixture absent: ' + name)
    if guard(text.replace(old, new, 1)): raise SystemExit('FAIL mutation escaped: ' + name)
    print('PASS source guard mutation: ' + name)

# Ordered ownership guards: these inspect the real Objective-C call sites,
# not a handwritten UIKit simulation. Each guard must also reject a mutation.
def braced_after(source, marker):
    start = source.index(marker) + len(marker)
    brace = source.index('{', start)
    return block('static void region(void) ' + source[brace:], 'region')

def rebind_ownership_guards(source):
    try:
        body = block(source, 'ICRBind')
        leading = braced_after(body, 'if (slot == &ICRLeadingKey && minimal.host == host)')
        minimal = braced_after(body, 'else if (slot == &ICRMinimalKey && leading.host == host)')
        handoff = braced_after(minimal, 'if (ICRSceneTakesSlot(NO, YES, leading.handingOver))')
        duplicate = minimal.split('} else {', 1)[1]
        callback = braced_after(body, 'dispatch_after(')
        clear_leading = 'objc_setAssociatedObject(element, &ICRLeadingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);'
        clear_minimal = 'objc_setAssociatedObject(element, &ICRMinimalKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);'
        retire = 'if (previous.element && previous.element != element) ICRRetire(host, previous.element);'
        new_binding = 'ICRBinding *binding = [ICRBinding new];'
        commit = 'state.element = element; state.role = role;'
        current_guard = 'if (!current || objc_getAssociatedObject(current,slot)!=old) return;'
        same_owner = 'BOOL keepFrameForSameVisibleHost = changed && state.element == element && state.host == host'
        return (body.index('if (!match)') < body.index(retire) < body.index(new_binding) < body.index(commit) and
                clear_minimal in leading and clear_leading in handoff and 'return;' not in handoff and
                clear_minimal in duplicate and 'return;' in duplicate and clear_leading not in duplicate and
                same_owner in body and
                callback.index(current_guard) < callback.index('ICRRetire(old.host,current)'))
    except (ValueError, IndexError):
        return False

if not rebind_ownership_guards(text):
    raise SystemExit('FAIL: ordered recording binding ownership guards')
print('PASS static: ordered recording binding ownership guards')
checks['ordered recording binding ownership guards'] = True

def mutate_bind(source, old, new):
    body = block(source, 'ICRBind')
    if old not in body:
        raise SystemExit('FAIL: binding mutation fixture absent: ' + old)
    return source.replace(body, body.replace(old, new, 1), 1)

retire = 'if (previous.element && previous.element != element) ICRRetire(host, previous.element);'
new_binding = 'ICRBinding *binding = [ICRBinding new];'
mutations = [
    ('handoff fails to clear old leading slot', mutate_bind(text,
     'objc_setAssociatedObject(element, &ICRLeadingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);', '/* missing leading clear */')),
    ('leading fails to clear aliased minimal slot', mutate_bind(text,
     'objc_setAssociatedObject(element, &ICRMinimalKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);', '/* missing minimal clear */')),
    ('foreign owner is not retired', mutate_bind(text, retire, '/* missing retire */')),
    ('foreign owner retired only after new binding', mutate_bind(
     mutate_bind(text, retire, '/* retire moved below */'), new_binding, new_binding + '\n        ' + retire)),
    ('stale callback lacks binding-object fence', mutate_bind(text,
     'if (!current || objc_getAssociatedObject(current,slot)!=old) return;', 'if (!current) return;')),
    ('same-visible-host borrows foreign identity', mutate_bind(text,
     'changed && state.element == element && state.host == host', 'changed && state.element && state.host == host')),
]
for name, mutated in mutations:
    if rebind_ownership_guards(mutated):
        raise SystemExit('FAIL binding mutation escaped: ' + name)
    print('PASS source guard mutation: ' + name)

harness = r'''
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
''' + '#include "' + str(ROOT / 'Shared/ICRecordingPlayback.h') + '"\n' + helpers + r'''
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
 assert(ICRAuthorizationAllows(1,1,1,1));
 assert(!ICRAuthorizationAllows(0,1,1,1));
 assert(!ICRAuthorizationAllows(1,0,1,1));
 assert(!ICRAuthorizationAllows(1,1,0,1));
 assert(!ICRAuthorizationAllows(1,1,1,0));
 assert(ICRRetryMissing(0,0));
 assert(!ICRRetryMissing(1,0)); assert(!ICRRetryMissing(0,1)); assert(!ICRRetryMissing(1,1));
 // Production shared resolver: the two island hosts receive one snapshot clock.
 assert(ICRResolvePlaybackSpeed(0,0,1.5,2.0,3.0)==1.5);
 assert(ICRResolvePlaybackSpeed(1,1,1.5,2.0,3.0)==3.0);
 assert(ICRResolvePlaybackSpeed(1,0,1.5,2.0,3.0)==2.0);
 assert(ICRResolvePlaybackSpeed(1,1,1.5,2.0,NAN)==1.5);
 assert(ICRResolvePlaybackSpeed(1,0,1.5,NAN,3.0)==1.5);
 assert(ICRResolvePlaybackSpeed(0,1,NAN,2.0,3.0)==1.0);
 assert(ICRResolvePlaybackSpeed(1,1,1.5,2.0,99.0)==1.5);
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
 ++generation; // source notification retires stale work, not native presentation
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
 // Production slot predicates: stable leading priority for both getter orders,
 // an explicit nil-leading handoff yields to minimal, no identity borrowing.
 assert(ICRSceneSlotOwner(0,0)==0);
 assert(ICRSceneSlotOwner(1,0)==1 && ICRSceneSlotOwner(0,1)==2);
 assert(ICRSceneSlotOwner(1,1)==1);
 for (int handoff=0; handoff<2; ++handoff) {
   assert(ICRSceneTakesSlot(1,1,handoff));
   assert(ICRSceneTakesSlot(0,0,handoff));
 }
 assert(!ICRSceneTakesSlot(0,1,0));
 assert(ICRSceneTakesSlot(0,1,1));
 // Handwritten binding sequence composition, NOT Objective-C/UIKit execution.
 // minimal->leading A, then 100 duplicate minimal getters must retain left A.
 int leadingHere=0, minimalHere=1;
 if (ICRSceneTakesSlot(1,minimalHere,0)) { leadingHere=1; minimalHere=0; }
 for (int i=0; i<100; ++i) {
   assert(!ICRSceneTakesSlot(0,leadingHere,0));
   assert(ICRSceneSlotOwner(leadingHere,minimalHere)==1);
 }
 if (ICRSceneTakesSlot(0,leadingHere,1)) { minimalHere=1; leadingHere=0; }
 assert(ICRSceneSlotOwner(leadingHere,minimalHere)==2);
 // Two distinct hosts exchange slots; each resolves only its own binding.
 assert(ICRSceneSlotOwner(1,0)==1 && ICRSceneSlotOwner(0,1)==2);
 assert(ICRNeedsRestore(0,1,0,1,1)); // role swap invalidates an in-progress owner
 assert(ICRNeedsRestore(0,0,1,1,1)); // foreign element cannot keep native lease
 assert(ICRNeedsRestore(0,1,1,0,1)); // material replacement invalidates old commit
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
