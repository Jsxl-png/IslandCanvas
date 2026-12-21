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
        commit = body.index('ICRCurrent = snapshot;')
    except ValueError:
        return False
    return (body.index('ICRReadEffectiveSettings()') < stop < revoke_at < stop_end < read < decode < final_read < commit and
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

def shortcut_background_refresh_guard(source):
    body = block(source, 'ICRValidateMaterial')
    try:
        branch = body[body.index('if (!ICRForeground && !ICRHasVisibleShortcut())'):body.index('ICRValidationLoading = YES;')]
    except ValueError:
        return False
    return ('if (ICRCurrent && ICRHasBoundShortcut() &&' in branch and
            'ICRShortcutSyncEnabled(ICRCurrent.settings)' in branch and
            'ICRVisitShortcut(NO);' in branch and
            'ICRVisitShortcutRelated' not in branch and
            'dispatch_async(ICRControlQueue' not in branch and
            'dispatch_async(ICRValidationQueue' not in branch)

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
    'separate settings domains are both reloaded':
        'ICRecordingDanceChangedNotification' in text and
        'ICDanceRead()' in text and 'ICReadDecorations()' in text,
    'effective compact album clock is shared by both recording island roles and preview':
        'ICRResolvePlaybackSpeed(' in playback and
        'ICRResolvePlaybackSpeed(YES, followsCompactMedia' in preview and
        'ICRecordingPlayback.h' in preview and
        'return !ICRDanceProfileActive(settings) && [settings[@"recordingSyncCompactPlayback"] boolValue] &&' in compact_speed_gate and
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
    'only the shortcut material point follows the toggle; left/right scene material stays available':
        'static int ICRShortcutMaterialAllowed(int scene, int shortcutSession,' in helpers and
        'int shortcutSyncMaterial, int revoked)' in helpers and
        '(void)shortcutSession;' in helpers and
        'return scene || (shortcutSyncMaterial && !revoked);' in helpers and
        'if (!ICRShortcutMaterialAllowed(scene, shortcutSession,' in reconcile and
        'ICRShortcutMaterialRevoked))' in reconcile and
        'if (state.role != ICRShortcut) continue;' in text and
        'ICRShortcutMaterialRevoked = YES;' in authorization and
        'else if (!shortcutSyncMaterial)' in authorization and
        'ICRShortcutMaterialRevoked = snapshot != nil' in start and
        'ICRVisitShortcut(YES);' in authorization and
        'ICRVisitShortcutRelated(YES);' not in authorization and
        'ICRVisitRecordingScenes' in text,
    'shortcut reuses current material without changing independent controls':
        'ICRMasterEnabled(settings)' in text and
        'ICRecordingDanceChangedNotification' in text and 'ICDanceRead()' in text and
        'recordingDanceSelectedID' not in (ROOT / 'Shared/ICDecorations.h').read_text() and
        'ICRShortcutMaterialFrames()' in reconcile and
        'if (overlay.frames != materialFrames || (!scene && self.materialGeneration != ICRGeneration))' in reconcile and
        'self.role == ICRLeft ? @"recordingDanceCCLeftScale" : @"recordingDanceCCRightScale"' in reconcile and
        'ICRProfileNumber(settings, @"recordingDanceShortcutScale", @"shortcutScale")' in reconcile and
        'NSString *uuid = ICRMaterialID(settings);' in start and
        'settings[@"recordingSelectedID"] =' not in text and
        'settings[@"ccLeftScale"] =' not in text and
        'settings[@"ccRightScale"] =' not in text and
        'settings[@"shortcutScale"] =' not in text,
    'recording point diagnostics cover all roles and frame match':
        'recording-points-status.plist' in text and
        'ICRPointStatusSnapshot' in text and
        'ICRPointRoleName' in text and
        'framesMatchCurrent' in text and
        'hookLeading' in text and 'hookMinimal' in text and
        'ICRecordingRuntimeAssessment' in (ROOT / 'prefs/ICDecorationsListController.m').read_text() and
        'runtimeBuildMatchesReporter' in (ROOT / 'prefs/ICDecorationsListController.m').read_text() and
        'sampleAgeSeconds' in (ROOT / 'prefs/ICDecorationsListController.m').read_text() and
        'freshnessReason' in (ROOT / 'prefs/ICDecorationsListController.m').read_text() and
        'visibilityFailureClass' in text and
        'visibilityFailureDepth' in text and
        'lastHierarchyVisibleAt' in text and
        'lastRetryCancelReason' in text and
        'showRecordingPointDiagnostics' in (ROOT / 'prefs/Resources/RecordingStyle.plist').read_text() and
        '当前已生效的同步素材' in (ROOT / 'prefs/Resources/RecordingStyle.plist').read_text(),
    'reuse retires identity and both old slots': all(s in text for s in (
        'ICRRetire(host, stale.element)', '[state restore]; state.element = nil;',
        'if (leading.host == host)', 'if (minimal.host == host)')),
    'material events retain the installed frame until candidate commit':
        event_reload_only(text) and preflight_guards(text) and
        '++ICRGeneration' in reload and '40 * NSEC_PER_MSEC' in reload and
        'ICRCurrent = nil' not in reload and 'ICRVisit(YES)' not in reload and
        'ICRCurrent = snapshot;' in start and 'ICRVisit(NO);' in start and
        'ICRForeground = YES; ICRReload();' in text,
    'expand and music-jump hooks commit image and host changes atomically':
        all('ICRAtomic(^{' in block(text, name) for name in
            ('ICRObservedLayout','ICRObservedMove','ICRObservedClips','ICRObservedHidden','ICRBind','ICRSceneLayout')) and
        'ICRAtomicNoActions(^{' in block(text, 'ICRObservedImage') and
        'static void ICRAtomicNoActions' in text and
        'if (changed && !keepFrameForSameVisibleHost) [state restore];' in block(text, 'ICRBind') and
        'state.overlay.superview == host && ownsOutput && ICRCurrent &&' in block(text, 'ICRBind') and
        'ICRRoleActive(scene, ICRForeground, ICRVisible(host), ICRHasShortcutForHost(host)) && ICRVisible(host)' in block(text, 'ICRBind'),
    'busy revoke is retained': 'if (self.busy) { self.pendingRestore = YES; return; }' in text,
    'final setter is followed by revocation check': bool(re.search(
        r'if \(!overlay\.active\) overlay\.active = YES;[\s\S]*?self\.mutating = NO; self\.busy = NO;[\s\S]*?'
        r'if \(ICRNeedsRestore\(self\.pendingRestore,[\s\S]*?\[self restore\];\s*\}', text)),
    'bounded unchanged material validation checks current settings off decode lanes': all(s in text for s in (
        'ICRValidationQueue = dispatch_queue_create', 'ICRReadEffectiveSettings()',
        '[current isEqualToData:snapshot.material]',
        'BOOL settingsMatch = [settings isEqualToDictionary:snapshot.settings]',
        'ICRCurrent != snapshot', 'timerWithTimeInterval:2 repeats:YES')) and
        'dispatch_async(ICRValidationQueue' in validate and
        'dispatch_async(ICRQueue' not in validate and
        'ICRRetryMissing(ICRLoading, ICRReloadQueued)' in validate,
    'empty snapshots recover only when authorized and no reload is pending': missing_recovery_guards(text),
    'background visibility reconciliation targets only an exactly bound shortcut': shortcut_background_refresh_guard(text),
    'stop authorization check does not wait for decode queue': all(s in text for s in (
        'ICRControlQueue = dispatch_queue_create', 'ICRAuthorizationCheckQueued = YES; ICRCheckAuthorization();',
        'ICRRevokeCurrent();')) and
        'dispatch_async(ICRControlQueue' in authorization and
        'ICRAuthorizationAllows(settings != nil' in authorization and
        'ICRAcceptGeneration(generation, ICRGeneration)' in authorization and
        'if (ICRAcceptGeneration(generation, ICRGeneration) && ICRCurrent == snapshot)' in authorization and
        'if (!authorized) ICRRevokeCurrent();' in authorization and
        'ICDecorationReadMaterial' not in authorization and
        'ICDecorationPrepareAsset' not in authorization and
        reload.index('ICRCheckAuthorization();') < reload.index('dispatch_after('),
    'background serial read prepares candidate before guarded main commit':
        'DISPATCH_QUEUE_SERIAL' in text and
        start.index('dispatch_async(ICRQueue') < start.index('ICRReadEffectiveSettings()') <
        start.index('ICDecorationReadMaterial(uuid)') < start.index('ICDecorationPrepareAsset(') <
        start.index('NSDictionary *finalSettings') < start.index('ICRCurrent = snapshot;') < start.index('ICRVisit(NO);') and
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
        bool(re.search(r'if \(ICRAcceptGeneration\(generation, ICRGeneration\)\)\s*\{\s*ICRCurrent = snapshot;[\s\S]*?ICRVisit\(NO\);', start)) and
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
    ('background shortcut refresh requires exact binding and enabled toggle',
     'ICRShortcutSyncEnabled(ICRCurrent.settings)',
     'YES', shortcut_background_refresh_guard),
    ('empty snapshot retries while decoding',
     'else if (ICRRetryMissing(ICRLoading, ICRReloadQueued)) ICRReload();',
     'else ICRReload();', missing_recovery_guards),
):
    if old not in text: raise SystemExit('FAIL mutation fixture absent: ' + name)
    if guard(text.replace(old, new, 1)): raise SystemExit('FAIL mutation escaped: ' + name)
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
 assert(ICRRoleActive(0,0,1,0));
 assert(!ICRRoleActive(0,0,0,0));
 assert(!ICRRoleActive(1,0,1,0));
 assert(ICRRoleActive(1,0,1,1));
 assert(ICRShortcutMaterialAllowed(1,1,1,0));
 assert(ICRShortcutMaterialAllowed(1,0,1,0));
 assert(ICRShortcutMaterialAllowed(0,1,1,0));
 assert(!ICRShortcutMaterialAllowed(0,1,0,0));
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
