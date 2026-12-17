#!/usr/bin/env python3
"""Static contracts + independent abstract models + executed pure-C geometry.
NOT Objective-C/UIKit/MediaRemote/bridge integration or device tests.
No git/network/device access; C compiler outputs use temporary files only.
"""
import hashlib
import math
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
ROOT_STAGES = frozenset('''not-attempted path container-shape container-open container-identity
    library-open caches-open mirror-open mirror-create mirror-stat mirror-mode mirror-owner ready'''.split())
ROOT_ERRORS = frozenset('''none denied missing symlink not-directory invalid changed io resource
    unsupported other'''.split())
READ_STAGES = frozenset('''not-read thread process open-root endpoint-before shared-read endpoint-after
    root-reopen root-identity asset-identity final-lock final-snapshot ack-format success'''.split())
SCHEMA3_CATEGORIES = {
    'requestRootStage': ROOT_STAGES, 'readRootStage': ROOT_STAGES,
    'requestRootError': ROOT_ERRORS, 'readRootError': ROOT_ERRORS, 'readStage': READ_STAGES,
}
BRIDGE = (ROOT / 'src/ICExpandedBridge.m').read_text()
LITERAL = r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\''
R = re.sub(LITERAL+r'|/\*[\s\S]*?\*/|//[^\n]*',
           lambda m: m[0] if m[0][0] in '\"\'' else '',
           (ROOT/'src/ICExpandedRuntime.m').read_text())


def block(text, marker):
    start = text.index(marker)
    brace, depth = text.index('{', start), 0
    for m in re.finditer(LITERAL+r'|[{}]', text[brace:]):
        if m[0] == '{': depth += 1
        elif m[0] == '}':
            depth -= 1
            if not depth: return text[start:brace+m.end()]
    raise ValueError('Unbalanced '+marker)


def fn(name):
    name = 'ICX'+name
    m = re.search(r'\b'+name+r'\([^;{}]*\)\s*\{', R)
    if not m: raise ValueError('Missing '+name)
    return block(R, m[0])


def schema3_projection(raw):
    """Abstract status-schema projection, NOT execution of the runtime consumer.

    Runtime trusts the in-process bridge reporter; source contracts below pin
    that producer's fixed literals and the five exact runtime forwarding paths.
    Arbitrary plist inputs are independently filtered by the relay and prefs.
    """
    if not isinstance(raw, dict):
        return {}
    return {key: value for key, allowed in SCHEMA3_CATEGORIES.items()
            if isinstance(value := raw.get(key), str) and value in allowed}


class Audio:
    """Two abstract callbacks; booleans represent independent MR evidence."""
    def __init__(self, keep=False):
        self.keep = keep
        self.epoch = self.rev = self.starts = 0
        self.last = -math.inf
        self.deferred = False
        self.hard()

    def hard(self):
        self.epoch += 1
        self.info = self.playing = self.follow = False
        self.sample = self.deadline = 0
        self.probe = None

    def allowed(self, now):
        return (self.info and (self.playing or self.keep) and now-self.sample <= 7
                and (not self.deadline or now < self.deadline))

    def poll(self, now, force=False):
        if self.probe is not None:
            self.follow |= force
            return None
        if now-self.last < (.25 if force else 1.5):
            self.deferred |= force
            return None
        self.last, self.follow = now, False
        self.starts += 1
        self.probe = dict(epoch=self.epoch, rev=self.rev, started=now,
                          info=None, playing=None, revoked=False)
        return self.probe

    def dirty(self, now):
        self.rev += 1
        if self.allowed(now) and not self.deadline:
            self.deadline = min(now+.75, self.sample+7)
        self.poll(now, True)

    def deliver(self, p, key, value, now):
        if p is not self.probe or p['epoch'] != self.epoch: return
        p[key] = value
        if (p['rev'] == self.rev and not p['revoked'] and
                (p['info'] is False or (p['playing'] is False and not self.keep))):
            self.info = False
            self.sample = self.deadline = 0
            p['revoked'] = True
        if p['info'] is None or p['playing'] is None: return
        follow, self.follow, self.probe = self.follow, False, None
        if p['rev'] != self.rev:
            self.poll(now, True)
            return
        self.info, self.playing = p['info'], p['playing']
        self.sample, self.deadline = p['started'], 0
        if follow: self.poll(now, True)

    def timeout(self, p):
        if p is self.probe and p['epoch'] == self.epoch: self.hard()

    def grant(self):
        p = self.poll(10, True)
        for key in ('info','playing'): self.deliver(p,key,True,10)


class Lease:
    """Independent reader/generation model, NOT bridge or filesystem execution.

    valid represents the complete reader verdict (including freshness checks).
    A changed notification is only a read hint; request delivery is never an ack.
    """
    def __init__(self):
        self.token = self.data = None
        self.serial = self.gen = self.loads = self.polls = 0
        self.awaiting, self.busy, self.stamp = True, False, 0
        self.ack_required, self.read_state = False, 'not-read'
        self.request_stage = 'not-attempted'
        self.request_root_stage = self.read_root_stage = 'not-attempted'
        self.request_root_error = self.read_root_error = 'none'
        self.read_stage = 'not-read'
        self.persisted = self.notified = False
        self.last, self.sent = -math.inf, []

    def request(self, now, renew=False):
        if renew or self.token is None:
            self.gen += 1
            self.serial += 1
            self.token = 'request-'+str(self.serial)
            self.awaiting, self.stamp = True, 0
            self.request_stage = 'pending'
            self.request_root_stage = self.read_root_stage = 'not-attempted'
            self.request_root_error = self.read_root_error = 'none'
            self.read_stage = self.read_state = 'not-read'
            self.persisted = self.notified = False
        if not renew and now-self.last < 2: return
        self.last = now
        self.sent.append(self.token)

    def settings(self, now):
        # This process-lifetime latch is set BEFORE requesting a new generation.
        self.ack_required = True
        self.request(now, True)

    def read(self):
        self.gen += 1
        if self.busy: return None
        self.busy = True
        return self.gen

    def finish_request(self, token, stage, root_stage, root_error, persisted=False, notified=False):
        if token != self.token:
            return False
        self.request_stage, self.request_root_stage, self.request_root_error = stage, root_stage, root_error
        self.persisted, self.notified = persisted, notified
        return True

    def finish(self, gen, ack, stamp=1000, data=('r','s','a'), valid=True,
               status=('success', 'ready', 'none')):
        self.busy = False
        # Old reads cannot change diagnostics, publish data or release a barrier.
        if gen != self.gen: return self.read()
        self.read_stage, self.read_root_stage, self.read_root_error = status
        if (not valid or self.token is None or
                (ack != self.token if ack is not None else self.ack_required)):
            self.read_state = ('read-invalid' if not valid else
                               'ack-mismatch' if ack is not None else 'ack-missing')
        else:
            self.read_state = 'bootstrap' if ack is None else 'acknowledged'
            waiting, self.awaiting = self.awaiting, False
            changed, self.stamp = data != self.data, stamp
            if changed:
                self.loads += 1
                self.data = data
            if waiting or changed: self.polls += 1
            return None
        self.stamp = 0
        return None

    def fresh(self, now=1000):
        age = now-self.stamp
        return not self.awaiting and self.stamp > 0 and math.isfinite(age) and 0 <= age <= 6

    def ack(self, **kw):
        self.finish(self.read(), self.token, **kw)


class Source(unittest.TestCase):
    def need(self, text, lines):
        for token in lines.splitlines(): self.assertIn(token,text)

    def order(self, text, *tokens):
        pos = [text.find(t) for t in tokens]
        self.assertNotIn(-1,pos)
        self.assertEqual(pos,sorted(set(pos)))

    def test_guard_table(self):
        # These are source contracts, not claims of executing Objective-C.
        for group in '''ObjectGetter
encoding[0] != '@'
method_getNumberOfArguments(method) != 2
id (*)(id, SEL)

BooleanGetter
encoding[0] != 'B'
encoding[0] != 'c'
method_getNumberOfArguments(method) != 2
BOOL (*)(id,SEL)

Waveform
[root isKindOfClass:ICXRootClass]
ICXObjectGetter(root,@"_viewControllerForAncestor",&controller)
[controller isKindOfClass:ICXControllerClass]
[controller isViewLoaded]
[controller view] != root
!ICXBooleanGetter(controller,@"isExpanded",&expanded)
!ICXBooleanGetter(controller,@"isOnScreen",&onScreen)
if (!expanded || !onScreen) return
ICXObjectGetter(root,@"waveformView",&target)
[target isKindOfClass:ICXWaveClass]
remoteRouteSymbol
wave == root
isDescendantOfView:root
wave.window != root.window
state.originalLayer == wave.layer && !state.originalHidden
(wave.hidden && !ownedVisible)
wave.layer.hidden && !ownedVisible
ICExpandedWaveformRect
ICXOnlyWaveformSubtree(wave,&sample)

OnlyWaveformSubtree
count++ < 64
UIControl.class
count++ < 96
depth >= 8
CGRectContainsRect
!ICXFinite(local)

VisibleHierarchy
window.screen != UIScreen.mainScreen
n < 32
view.hidden
!isfinite(alpha)
alpha <= .02

PlaybackAllowed
ICXLocked
!ICXGetInfo
!ICXBridgeFresh()
now - ICXSampleTime > 7
now >= ICXDeadline
ICXNegativeInfo(ICXInfo)

NegativeInfo
!info.count
integerValue] == 2
@"video"
integerValue] == 1
NowPlayingInfoTitle
NowPlayingInfoArtist
NowPlayingInfoAlbum
!isfinite(n) || n < 0
showWhenPaused

Invalidate
ICXReleaseExit(); ICXInvalidateState()

InvalidateForExit
ICXHoldExit(signal); ICXInvalidateState()

InvalidateState
++ICXHardEpoch
ICXProbe = nil
ICXInfo = nil
ICXPlayingKnown = ICXPlaying = NO
ICXContinuity = nil

SoftEvent
++ICXMetadataRevision
ICXDeadline == 0
fmin(CACurrentMediaTime()+.75, ICXSampleTime+7)
ICXDeadlineCheck(++ICXDeadlineToken)

Complete
ICXProbe != probe || probe.epoch != ICXHardEpoch
probe.revision != ICXMetadataRevision
ICXPoll(YES); return;
ICXSampleTime = probe.startedAt
if (timeout) { ICXInvalidate()

RejectPartial
ICXProbe != probe
probe.epoch != ICXHardEpoch
probe.revision != ICXMetadataRevision
probe.revoked
probe.infoDone && ICXNegativeInfo(probe.info)
probe.playingDone && ICXGetPlaying
ICXInfo = nil
ICXRefresh()

Poll
if (ICXProbe) { if (force) ICXFollowup = YES; return; }
(force ? .25 : 1.5)
force && !ICXDeferredPoll
.26*NSEC_PER_SEC
3*NSEC_PER_SEC

BridgeFresh
!ICXAwaitingBridge
ICXPublishedAt > 0
isfinite(age)
age >= 0 && age <= 6

Refresh
ICXRefreshing || ICXLayoutDepth
CACurrentMediaTime() >= ICXRetryAfter
state != ICXContinuity
wave != state.wave
state.root.window != ICXContinuityWindow
[CATransaction commit]; ICXRefreshing = NO'''.split('\n\n'):
            name, lines = group.split('\n',1)
            with self.subTest(function=name): self.need(fn(name),lines)

    def test_exact_hooks_scope_no_enum_no_parent(self):
        init = block(R,'static void ICExpandedInitialize(void)')
        self.need(init,'@"com.apple.mediaremoteui"\n@"MediaRemoteUI"\nif (!ICStartupTargetSupported()) return;')
        self.order(init,'ICStartupTargetSupported()', 'bundleIdentifier.lowercaseString', 'dispatch_async(')
        self.assertNotIn('version < 16 || version > 17', init)
        install = fn('Install')
        self.assertEqual(re.findall(r'NSClassFromString\(@"([^"]+)"\)',install),
                         ['MRUActivityNowPlayingView','MRUWaveformView','MRUActivityNowPlayingViewController'])
        self.assertEqual(re.findall(r'ICXHook\((\w+),@selector\((\w+)\)',install),
                         [('ICXRootClass','layoutSubviews'),('ICXRootClass','didMoveToWindow'),
                          ('ICXWaveClass','layoutSubviews')])
        self.assertEqual(len(re.findall(r'\bICXHook\(',R)),4)  # Definition + three calls.
        self.need(fn('Hook'),"encoding[0] != 'v'\nmethod_getNumberOfArguments(method) != 2\nclass_addMethod")
        self.assertNotRegex(R,r'objc_(get|copy)ClassList|MSHookMessageEx|method_exchangeImplementations')
        self.assertNotRegex(fn('Waveform'),r'(?i)layoutmode|integerValue|valueForKey|respondsToSelector')
        self.assertEqual(set(re.findall(r'([\w.]+)\.hidden\s*=\s*YES',R)),
                         {'self.media','media','wave.layer'})
        self.assertNotRegex(R,r'(root|superview|parent)(?:\.layer)?\.(?:hidden|alpha|opacity)\s*=')

    def test_ready_original_restore_single_owner_epoch(self):
        a = fn('Apply')
        self.order(a,'if (!media.readyToPresent)','state.originalLayer = wave.layer',
                   'state.originalHidden = wave.layer.hidden','wave.layer.hidden = YES','media.contentVisible = YES')
        self.need(a,'''if (!media.readyToPresent) { [state restoreLayer]; return; }
if (![state.loadedAsset isEqualToDictionary:ICXAsset])''')
        asset_change = a.split('if (![state.loadedAsset isEqualToDictionary:ICXAsset])', 1)[1].split('ICMediaView *media = state.media', 1)[0]
        self.assertNotIn('[state restoreLayer]', asset_change)
        self.assertIn('[state.media loadAsset:ICXAsset];', asset_change)
        for token in ('epoch != ICXLayoutEpoch || !ICXPlaybackAllowed()',
                      '[state clear]; ICXRetryAfter = CACurrentMediaTime()+1; return;'):
            self.assertEqual(a.count(token),2)
        self.need(block(R,'- (void)restoreLayer {'),'''self.media.contentVisible = NO
layer.hidden = self.originalHidden
self.originalLayer = nil''')
        self.need(block(R,'- (void)clear {'),'''[self restoreLayer]
self.media.active = NO
self.media.hidden = YES
removeFromSuperview
self.loadedAsset = nil
if (loaded) [self.media loadAsset:nil]
self.wave = nil''')
        self.order(fn('Refresh'),'if (state != selected) [state clear]',
                   'ICXChosen = selected','ICXApply(selected,target,epoch)')

    def test_original_exception_finally_and_dealloc(self):
        b = fn('Layout')
        self.need(b,'''entry->object == identity && entry->hook == hook
ICXLayoutDepth++ == 0
++ICXLayoutEpoch
ICXStack = call.previous; --ICXLayoutDepth
if (!returned) { ICXClearSubtreeSample(); [state clear]; }
if (ownsTransaction) [CATransaction commit]''')
        self.order(b[b.index('@try'):],'[state restoreLayer]','original)(object,selector)',
                   'returned = YES','@finally','ICXStack = call.previous','@catch')
        b = block(R,'- (void)dealloc {')
        self.need(b,'''ICMediaView *media = _media
CALayer *layer = _originalLayer
BOOL hidden = _originalHidden
if (NSThread.isMainThread) cleanup(); else dispatch_async''')
        cleanup = block(b,'dispatch_block_t cleanup = ^')
        self.assertNotRegex(cleanup,r'\bself\b|\bstate\b|\b_\w+')
        self.need(cleanup,'''media.contentReadyChanged = nil
[media loadAsset:nil]
@finally
layer.hidden = hidden
[CATransaction commit]''')

    def test_expanded_subclass_and_direct_main_negative_commit(self):
        self.need(R,'''@interface ICExpandedMediaView : ICMediaView
[[ICExpandedMediaView alloc] initWithFrame:CGRectZero]''')
        sub = block(R,'- (BOOL)shouldPlay')
        self.need(sub,'!self.isActive\n!self.window\nCGRectIsEmpty(self.bounds)\nv.hidden || v.alpha <= .001')
        self.assertNotRegex(sub,r'applicationState|applicationActive')
        self.assertEqual(R.count('- (BOOL)shouldPlay'),1)
        for token in ('if (NSThread.isMainThread) commit(); else dispatch_async',
                      'ICXRejectPartial(probe); ICXComplete(probe, NO);','if (ICXProbe != probe) return;'):
            self.assertEqual(fn('Poll').count(token),2)

    def test_token_ack_order_heartbeat_and_events(self):
        request, read, start = map(fn,('RequestStore','ReadStore','ActivateStore'))
        self.order(request,'++ICXReadGeneration','NSUUID.UUID.UUIDString','ICXAwaitingBridge = YES',
                   'ICXInvalidate()','ICXPublishedAt = 0','ICXRefresh()',
                   'ICExpandedRequestMirrorWithStatus(request, &status)')
        self.need(request,'''renew || !ICXRequestedID
!renew && now-ICXLastBridgeRequest < 2
NSString *request = ICXRequestedID
dispatch_async(ICXStoreQueue''')
        self.order(read,'++ICXReadGeneration','if (ICXLoading) return;',
                   'ICExpandedReadMirrorWithStatus(&all,&asset,&revision,&stamp,&acknowledged,&readStatus)',
                   'generation != ICXReadGeneration','!valid || !ICXRequestedID',
                   '![acknowledged isEqualToString:ICXRequestedID]','ICXAwaitingBridge = NO')
        self.need(read,'''if (generation != ICXReadGeneration) { ICXReadStore(); return; }
if (changed || wasAwaiting) ICXPoll(YES)
ICXRevision == revision || [ICXRevision isEqualToString:revision]
ICXAsset == asset || [ICXAsset isEqualToDictionary:asset]
!sameRevision || ![ICXSettings isEqualToDictionary:settings] || !sameAsset
if (changed) ICXScan()''')
        changed = block(read,'if (changed) {')
        self.need(changed,'ICXInvalidate()\nfor (ICExpandedState *state in ICXStates.allObjects) [state clear]')
        self.assertNotRegex(read.replace(changed,''),r'ICXInvalidate\(|\[state clear\]|loadAsset:')
        hint = block(start,'notify_register_dispatch(ICExpandedBridgeChangedNotification')
        self.assertEqual(hint[hint.index('{')+1:-1].strip(),'ICXReadStore();')
        self.assertIn('ICXRequestStore(YES)',block(start,'notify_register_dispatch(ICSettingsNotification'))
        self.need(start,'''ICXRequestStore(YES); ICXReadStore()
if (ICXAwaitingBridge) ICXRequestStore(NO)
if (!ICXLoading) ICXReadStore();
        ICXPoll(NO)''')

    def test_bootstrap_nil_ack_and_permanent_settings_barrier(self):
        request, read, start = map(fn,('RequestStore','ReadStore','ActivateStore'))
        self.assertRegex(R,r'static BOOL ICXBridgeAckRequired(?:\s*=\s*NO)?\s*[,;]')
        settings = block(start,'notify_register_dispatch(ICSettingsNotification')
        self.order(settings,'ICXBridgeAckRequired = YES','ICXRequestStore(YES)')
        self.assertIn('ICXRequestStore(YES); ICXReadStore()',start.replace(settings,''))
        self.assertNotIn('ICXBridgeAckRequired',request)
        # Static zero initialization (or explicit NO) only; a successful ack must
        # NEVER clear this process-lifetime settings barrier.
        assignments = re.findall(r'\bICXBridgeAckRequired\s*=(?!=)\s*(\w+)',R)
        self.assertIn(assignments,(['YES','YES','YES'],['NO','YES','YES','YES']))
        self.assertIn('if (delayed) ICXBridgeAckRequired = YES;', start)
        self.assertIn('ICXBridgeAckRequired = YES;', fn('Start'))
        guard = '''if (!valid || !ICXRequestedID ||
            (acknowledged ? ![acknowledged isEqualToString:ICXRequestedID] : ICXBridgeAckRequired))'''
        self.assertIn(re.sub(r'\s+','',guard),re.sub(r'\s+','',read))
        self.order(read,'generation != ICXReadGeneration','!valid || !ICXRequestedID',
                   'ICXBridgeReadState =','ICXAwaitingBridge = NO','ICXPublishedAt = valid ? stamp : 0')
        reject = block(read,'if (!valid || !ICXRequestedID')
        self.need(reject,'ICXPublishedAt = 0\nICXRefresh(); return;')
        self.assertNotIn('ICXAwaitingBridge = NO',reject)

    def test_bridge_read_state_diagnostics_follow_validation(self):
        read = fn('ReadStore')
        self.assertIn('ICXBridgeReadState = @"not-read"',R)
        self.need(read,'@"read-invalid"\n@"ack-missing"\n@"ack-mismatch"\n@"bootstrap"\n@"acknowledged"')
        self.assertRegex(read,r'ICXBridgeReadState\s*=\s*!valid\s*\?\s*@"read-invalid"')
        self.assertRegex(read,r'acknowledged\s*\?\s*@"ack-mismatch"\s*:\s*@"ack-missing"')
        self.order(read,'generation != ICXReadGeneration','ICXBridgeReadState =',
                   'ICXBridgeReadState = acknowledged ? @"acknowledged" : @"bootstrap"',
                   'ICXAwaitingBridge = NO')

    def test_request_status_background_main_current_id_only(self):
        request = fn('RequestStore')
        worker = block(request,'dispatch_async(ICXStoreQueue')
        main = block(worker,'dispatch_async(dispatch_get_main_queue()')
        self.need(worker[:worker.index(main)],'''NSDictionary *status = nil
ICExpandedRequestMirrorWithStatus(request, &status)''')
        self.assertNotIn('ICExpandedRequestMirror(request)',request)
        self.order(worker,'ICExpandedRequestMirrorWithStatus(request, &status)',
                   'dispatch_async(dispatch_get_main_queue()')
        self.order(main,'if (![request isEqualToString:ICXRequestedID]) return;',
                   'ICXRequestStage =','ICXRequestPersisted =','ICXRequestNotified =','ICXWriteStatus()')
        self.assertCountEqual(re.findall(r'status\[@"([^"]+)"\]',main),
                              ['requestStage','requestPersisted','requestNotified',
                               'requestRootStage','requestRootError'])
        self.need(main,'''ICXRequestPersisted = [status[@"requestPersisted"] boolValue]
ICXRequestNotified = [status[@"requestNotified"] boolValue]''')
        self.assertNotRegex(worker[:worker.index(main)],
                            r'ICXRequest(?:Stage|Persisted|Notified|RootStage|RootError)\s*=')
        # Sending/persisting a request is not a reader or publisher ack. Do not
        # copy the status dictionary or accept arbitrary paths/errors/IDs.
        self.assertNotRegex(main,r'addEntriesFromDictionary|mutableCopy|'
                                 r'ICX(?:AwaitingBridge|PublishedAt|BridgeAckRequired)\s*=')

    def test_root_diagnostics_reset_per_request_before_work_is_dispatched(self):
        request = fn('RequestStore')
        renewal = block(request, 'if (renew || !ICXRequestedID)')
        for name, value in [('RequestStage', 'pending'), ('RequestRootStage', 'not-attempted'),
                            ('RequestRootError', 'none'), ('ReadStage', 'not-read'),
                            ('ReadRootStage', 'not-attempted'), ('ReadRootError', 'none')]:
            self.assertIn('ICX' + name + ' = @"' + value + '"', renewal)
        self.order(request, '++ICXReadGeneration', 'NSUUID.UUID.UUIDString',
                   'ICXRequestRootStage =', 'ICXReadStage =', 'dispatch_async(ICXStoreQueue')
        for name, value in [('RequestRootStage', 'not-attempted'), ('RequestRootError', 'none'),
                            ('ReadStage', 'not-read'), ('ReadRootStage', 'not-attempted'),
                            ('ReadRootError', 'none')]:
            self.assertRegex(R, r'\*?ICX' + name + r'\s*=\s*@"' + value + '"')

    def test_request_id_guard_precedes_every_request_diagnostic_assignment(self):
        request = fn('RequestStore')
        worker = block(request, 'dispatch_async(ICXStoreQueue')
        main = block(worker, 'dispatch_async(dispatch_get_main_queue()')
        guard = main.index('if (![request isEqualToString:ICXRequestedID]) return;')
        for variable in ('RequestStage', 'RequestRootStage', 'RequestRootError',
                         'RequestPersisted', 'RequestNotified'):
            self.assertLess(guard, main.index('ICX' + variable + ' ='))
        self.assertNotRegex(main[:guard], r'ICX\w+\s*=(?!=)|ICXWriteStatus\(')
        self.assertNotRegex(main, r'ICX(?:ReadStage|ReadRootStage|ReadRootError)\s*=')

    def test_read_generation_guard_precedes_all_read_diagnostics_and_ack_gates(self):
        read = fn('ReadStore')
        worker = block(read, 'dispatch_async(ICXStoreQueue')
        main = block(worker, 'dispatch_async(dispatch_get_main_queue()')
        self.assertIn('NSDictionary *readStatus = nil', worker)
        self.assertIn('ICExpandedReadMirrorWithStatus(&all,&asset,&revision,&stamp,&acknowledged,&readStatus)', worker)
        self.assertNotIn('ICExpandedReadMirror(', read)
        guard = main.index('if (generation != ICXReadGeneration) { ICXReadStore(); return; }')
        assignments = re.findall(r'\b(ICX(?:ReadStage|ReadRootStage|ReadRootError))\s*=', main)
        self.assertCountEqual(assignments, ['ICXReadStage', 'ICXReadRootStage', 'ICXReadRootError'])
        for variable in assignments:
            self.assertLess(guard, main.index(variable + ' ='))
            self.assertLess(main.index(variable + ' ='), main.index('if (!valid || !ICXRequestedID'))
        self.assertNotRegex(main[:guard], r'ICX(?:ReadStage|ReadRootStage|ReadRootError|BridgeReadState)\s*=')
        self.assertNotRegex(worker[:worker.index(main)], r'ICX(?:ReadStage|ReadRootStage|ReadRootError)\s*=')
        self.assertCountEqual(re.findall(r'readStatus\[@"([^"]+)"\]', main),
                              ['readStage', 'readRootStage', 'readRootError'])
        self.assertNotRegex(main, r'ICXRequest(?:Stage|RootStage|RootError)\s*=|'
                                 r'addEntriesFromDictionary|mutableCopy')

    def test_runtime_diagnostics_schema6_sanitized_subtree_fields_only(self):
        write = fn('WriteStatus')
        status = block(write,'NSDictionary *status = @')
        keys = re.findall(r'@"([^"]+)"\s*:',status)
        self.assertCountEqual(keys,'''version diagnosticSchema reason subtreeResult subtreeSampleTimestamp
            slotProbeBits slotProbeTimestamp slotProbeSelection slotProbeRoots
            subtreeViews subtreeLayers subtreeDepth subtreeFlags subtreeContainerChecked subtreeContainerPassed enabled assetSelected
            playbackAllowed locked hostCount ready hidden outputVisible bridgeFresh
            targetClass containerBounds rootHook waveHook bridgeAwaitingAck bridgeAckRequired
            bridgeReadState requestStage requestPersisted requestNotified requestRootStage
            requestRootError readStage readRootStage readRootError'''.split())
        self.assertRegex(status,r'@"diagnosticSchema"\s*:\s*@6\b')
        self.assertRegex(status, r'@"version"\s*:\s*@IC_BUILD_VERSION\b')
        self.assertIn('ICWName(ICXSubtreeSample.result)',write)
        self.assertIn('ICXSubtreeSampleTimestamp',status)
        for key,value in [('bridgeAwaitingAck','@(ICXAwaitingBridge)'),
                          ('bridgeAckRequired','@(ICXBridgeAckRequired)'),
                          ('bridgeReadState','ICXBridgeReadState'),
                          ('requestStage','ICXRequestStage'),
                          ('requestPersisted','@(ICXRequestPersisted)'),
                          ('requestNotified','@(ICXRequestNotified)'),
                          ('requestRootStage','ICXRequestRootStage'),
                          ('requestRootError','ICXRequestRootError'),
                          ('readStage','ICXReadStage'),
                          ('readRootStage','ICXReadRootStage'),
                          ('readRootError','ICXReadRootError')]:
            with self.subTest(field=key):
                self.assertRegex(status,re.escape('@"'+key+'"')+r'\s*:\s*'+re.escape(value))
        self.assertNotRegex(status,r'\bICX(?:RequestedID|Revision|Info)\b|NSUUID|'
                                   r'@"(?:path|requestID|errno|error|configuration|asset)"')
        self.assertEqual(re.findall(r'record\[@"([^"]+)"\]\s*=',write),['timestamp'])
        self.order(write,'[status mutableCopy]','record[@"timestamp"]',
                   'dispatch_async(ICXStoreQueue','ICExpandedWriteRuntimeStatus(record)')
        self.assertNotRegex(write, r'writeToFile:|ICRootDirectory\(|NSFileManager|NSDataWritingAtomic')
        # The explicit writer owns root validation, 16KiB bound and bridge lock;
        # diagnostic scalars cannot get a weaker raw-path fallback than the reader.
        start = BRIDGE.index('BOOL ICExpandedWriteRuntimeStatus(')
        writer = block(BRIDGE, BRIDGE[start:BRIDGE.index('{', start) + 1])
        self.order(writer, 'NSThread.isMainThread', 'ICBIsProcess(',
                   'ICBOpenOwnMirror(YES, NULL, NULL, NULL)', 'if (root < 0) return NO',
                   'ICBLock(root, YES)', 'ICBAtomicPlist(root, "expanded-runtime-status.plist", status, ICBMaxStatusBytes)',
                   'ICBUnlock(lock)', 'close(root)')
        self.assertIn('lock >= 0 && ICBAtomicPlist', writer)
        self.assertRegex(BRIDGE, r'ICBMaxStatusBytes\s*=\s*16u\s*\*\s*1024u')
        self.assertNotRegex(writer, r'writeToFile:|ICRootDirectory\(|stringByAppendingPathComponent')

    def test_subtree_branch_diagnostics_do_not_relax_visibility_guards(self):
        checker = fn('OnlyWaveformSubtree')
        self.need(checker,'''count++ < 64
UIControl.class
count++ < 96
depth >= 8
CGRectContainsRect
!ICXFinite(local)
CGRectIsEmpty(layer.bounds)
!children.count
layer.contents != nil''')
        self.assertRegex(checker, r'while\s*\(\s*views\.count\s*&&\s*count\+\+\s*<\s*64\s*\)')
        self.assertRegex(checker, r'while\s*\(\s*layers\.count\s*&&\s*count\+\+\s*<\s*96\s*\)')
        self.assertRegex(checker, r'if\s*\(\s*empty\s*&&\s*!children\.count\s*\)\s*\{[^}]*if\s*\(!contents\)\s*continue;')
        self.assertRegex(checker, r'CGRectGetMinX\(local\)\s*<\s*CGRectGetMinX\(allowed\)[^;]*ICWOutsideMinX')
        self.assertRegex(checker, r'CGRectGetMaxX\(local\)\s*>\s*CGRectGetMaxX\(allowed\)[^;]*ICWOutsideMaxX')
        self.assertRegex(checker, r'CGRectGetMinY\(local\)\s*<\s*CGRectGetMinY\(allowed\)[^;]*ICWOutsideMinY')
        self.assertRegex(checker, r'CGRectGetMaxY\(local\)\s*>\s*CGRectGetMaxY\(allowed\)[^;]*ICWOutsideMaxY')
        self.assertRegex(checker, r'if\s*\(\s*\[v isKindOfClass:UIControl\.class\]\s*\)\s*\{\s*sample->result\s*=\s*ICWViewControl;\s*return NO;')
        self.assertRegex(checker, r'if\s*\(\s*views\.count\s*\)\s*\{\s*sample->result\s*=\s*ICWViewBudget;\s*return NO;')
        self.assertRegex(checker, r'if\s*\(\s*!ICXFinite\(local\)\s*&&\s*!emptyContainer\s*\)\s*\{[^}]*sample->result\s*=\s*finite\s*\?\s*ICWLayerNonpositive\s*:\s*ICWLayerNonfinite;\s*return NO;')
        self.assertRegex(checker, r'if\s*\(\s*!emptyContainer\s*&&\s*!CGRectContainsRect\(allowed,local\)\s*\)\s*\{[^}]*sample->result\s*=\s*ICWLayerOutside;\s*return NO;')
        self.order(checker,'ICEEmptyContainer(layer,local,children,&masks)',
                   'if (!ICXFinite(local) && !emptyContainer)',
                   'if (!emptyContainer && !CGRectContainsRect(allowed,local))',
                   'if (depth >= 8 && children.count)',
                   'for (CALayer *child in children)')
        self.assertIn('finite && !positive && layer != wave.layer && children.count',checker)
        self.assertIn('sample->containerChecked = 0; sample->containerPassed = 0;',checker)
        self.assertRegex(checker, r'if\s*\(depth\s*>=\s*8\s*&&\s*children\.count\s*\)\s*\{\s*sample->result\s*=\s*ICWLayerDepth;\s*return NO;')
        self.assertRegex(checker, r'sample->result\s*=\s*layers\.count\s*\?\s*ICWLayerBudget\s*:\s*ICWPass;')
        waveform = fn('Waveform')
        self.order(waveform,'ICXVisibleHierarchy(wave.superview)',
                   'ICExpandedWaveformRect(', 'ICXOnlyWaveformSubtree(wave,&sample)',
                   'ICWHealthReason(sample.result)')
        self.assertNotIn('return wave;', waveform.split('if (!ICXOnlyWaveformSubtree',1)[0])
        self.assertIn('ICXSubtreeSample = sample;',waveform)
        self.assertIn('ICXSubtreeSampleTimestamp = NSDate.date.timeIntervalSince1970;',waveform)
        refresh = fn('Refresh')
        self.assertIn('ICXClearSubtreeSample();',refresh)
        self.assertIn('if (selected) ICXClearSubtreeSample();',refresh)
        caught = block(refresh,'} @catch (__unused NSException *exception) {')
        self.assertIn('ICXClearSubtreeSample();',caught)
        layout = fn('Layout')
        self.assertIn('if (!returned) { ICXClearSubtreeSample(); [state clear]; }',layout)
        self.assertIn('} @catch (__unused NSException *exception) { ICXClearSubtreeSample(); [state clear]; }',layout)
        writer = fn('WriteStatus')
        self.order(writer,'[dedupeStatus removeObjectForKey:@"subtreeSampleTimestamp"]',
                   '[previous isEqualToDictionary:stableStatus]')
        self.assertIn('last = now; previous = stableStatus;',writer)
        for protected in ('PlaybackAllowed','BridgeFresh','Apply'):
            self.assertNotRegex(fn(protected),r'ICW(?:Name|HealthReason|ScalarValid)|subtree(Result|Views|Layers|Depth|Flags)')
        self.assertIn('ICWScalarValid(key.UTF8String,number)',BRIDGE)
        self.assertIn('ICWScalarValid(key.UTF8String,number)',(ROOT/'prefs/ICExpandedListController.m').read_text())

    def test_schema3_runtime_forwards_only_closed_producer_categories(self):
        # This is a trusted in-process status API, not an arbitrary-plist input.
        # Pin producer output vocabularies as well as each consumer assignment.
        def bridge_function(name):
            found = re.search(r'\b' + name + r'\([^;{}]*\)\s*\{', BRIDGE)
            self.assertIsNotNone(found, name)
            return block(BRIDGE, found[0])

        request, read = fn('RequestStore'), fn('ReadStore')
        routes = [('requestRootStage', 'RequestRootStage', request, 'status', 'not-attempted'),
                  ('requestRootError', 'RequestRootError', request, 'status', 'none'),
                  ('readStage', 'ReadStage', read, 'readStatus', 'not-read'),
                  ('readRootStage', 'ReadRootStage', read, 'readStatus', 'not-attempted'),
                  ('readRootError', 'ReadRootError', read, 'readStatus', 'none')]
        for key, variable, source, report, fallback in routes:
            with self.subTest(field=key):
                self.assertIn(fallback, SCHEMA3_CATEGORIES[key])
                assignment = 'ICX' + variable + ' = ' + report + '[@"' + key + '"] ?: @"' + fallback + '";'
                self.assertIn(assignment, source)
        request_report = bridge_function('ICBRequestStatus')
        read_report = bridge_function('ICBReadStatus')
        for key, value in [('requestRootStage', 'ICBRootStageName(root)'),
                           ('requestRootError', 'ICBRootErrorName(root.error)')]:
            self.assertRegex(request_report, re.escape('@"' + key + '"') + r'\s*:\s*' + re.escape(value))
        for key, value in [('readStage', 'stage'), ('readRootStage', 'ICBRootStageName(root)'),
                           ('readRootError', 'ICBRootErrorName(root.error)')]:
            self.assertRegex(read_report, re.escape('@"' + key + '"') + r'\s*:\s*' + re.escape(value))
        errors = bridge_function('ICBRootErrorName')
        self.assertEqual(set(re.findall(r'@"([^\"]+)"', errors)), ROOT_ERRORS)
        self.assertNotRegex(errors, r'strerror|stringWithFormat|fileSystemRepresentation')
        reader = bridge_function('ICExpandedReadMirrorWithStatus')
        stages = set(re.findall(r'(?:stage\s*=|ICBReadStatus\(status,)\s*@"([^\"]+)"', reader))
        self.assertEqual(stages | {'not-read'}, READ_STAGES)
        emitters = '\n'.join(bridge_function(name) for name in (
            'ICBOpenOwnMirror', 'ICBDirectoryAtWithStatus', 'ICExpandedReadMirrorWithStatus',
            'ICExpandedRequestMirrorWithStatus'))
        root_stages = set(re.findall(r'ICBRootFailure\(detail, "([^\"]+)"', emitters))
        root_stages.update(re.findall(r'(?:ICBRootDiagnostic\)\{|rootStatus\s*=\s*\{)\s*"([^\"]+)"', emitters))
        root_stages.update(re.findall(r'stage\s*=\s*"(mirror-[^\"]+)"', emitters))
        # Own-cache pinning no longer walks foreign-container ancestors. The
        # public vocabulary stays closed at 13; dormant categories remain valid
        # for old reports without requiring unreachable failure sites today.
        codec = (ROOT / 'Shared/ICExpandedDiagnostics.h').read_text()
        root_table = re.search(r'\broot\[\]\s*=\s*\{([^}]+)\}', codec)
        self.assertIsNotNone(root_table)
        self.assertEqual(set(re.findall(r'"([^\"]+)"', root_table[1])), ROOT_STAGES)
        self.assertEqual(len(ROOT_STAGES), 13)
        self.assertLessEqual(root_stages, ROOT_STAGES)
        self.assertEqual(ROOT_STAGES - root_stages,
                         {'container-shape', 'container-open', 'library-open'})


class Compact(unittest.TestCase):
    # Compact beta.8 baseline (743a276), SHA-256. Only the diagnostic version,
    # closed startup policy and exact native-only settings projection differ;
    # reverse those precise edits before hashing. No other layout/playback or
    # floating-view implementation changes are hidden.
    # Hardcoded hashes enforce depth-1 checkout too; never skip or invoke git.
    def test_tweak_only_diagnostic_version_and_startup_target_gate(self):
        b = (ROOT/'src/Tweak.m').read_bytes()
        old, new = b'@"version":@"0.1.0-beta.8"', b'@"version":@IC_BUILD_VERSION'
        self.assertEqual(b.count(new), 1)
        self.assertEqual(b.count(old), 0)
        build_import = b'#import "../Shared/ICBuildVersion.h"\n'
        self.assertEqual(b.count(build_import), 1)
        added_import = b'#import "../Shared/ICDeviceSupport.h"\n'
        self.assertEqual(b.count(added_import),1)
        current_constructor = b'''__attribute__((constructor)) static void ICInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        NSString *process = NSProcessInfo.processInfo.processName;
        if (![bundle isEqualToString:@"com.apple.springboard"] &&
            ![process isEqualToString:@"SpringBoard"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{ ICStart(); });
    }
}'''
        baseline_constructor = b'''__attribute__((constructor)) static void ICInitialize(void) {
    @autoreleasepool {
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        NSString *process = NSProcessInfo.processInfo.processName;
        if (![bundle isEqualToString:@"com.apple.springboard"] &&
            ![process isEqualToString:@"SpringBoard"]) return;
        NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
        if (version.majorVersion < 15 || version.majorVersion > 17) return;
        dispatch_async(dispatch_get_main_queue(), ^{ ICStart(); });
    }
}'''
        self.assertEqual(b.count(current_constructor),1)
        native_projection = b'''                /* Native-only runtime projection; preserve the stored legacy
                 * mode for rollback, but never activate a compatibility window. */
                NSMutableDictionary *nativeSettings = [settings mutableCopy] ?: [NSMutableDictionary dictionary];
                nativeSettings[@"mode"] = @1;
                nativeSettings[@"albumSyncPlayback"] = @([decorationSettings[@"albumModuleEnabled"] boolValue] && [decorationSettings[@"albumSyncPlayback"] boolValue]);
                ICSettings = [nativeSettings copy];'''
        self.assertEqual(b.count(native_projection), 1)
        reload = block(b.decode(), 'static void ICReloadSettings(void) {')
        self.assertLess(reload.index('generation != ICStoreGeneration'), reload.index('nativeSettings[@"mode"] = @1'))
        self.assertLess(reload.index('ICSettings = [nativeSettings copy]'), reload.index('ICRefresh()'))
        self.assertNotIn('ICWriteSettings', reload)
        handoff = b'''    /* A non-null replacement is decoded off-main. Keep the last ready frame
     * mounted until ICMediaView atomically publishes the new decoded frame;
     * otherwise restoring the native artwork here produces a visible flash. */
    if (!self.media) {'''
        previous_handoff = b'''    if (self.loadedAsset && ![self.loadedAsset isEqualToDictionary:ICAsset]) {
        [self clear];
        self.media = nil; /* No stale ready-for-display frame from the previous item. */
    }
    if (!self.media) {'''
        self.assertEqual(b.count(handoff), 1)
        show_start = b.index(b'- (void)showIn:(UIView *)parent frame:(CGRect)frame {')
        show_end = b.index(b'- (void)suspend {', show_start)
        self.assertNotIn(b'[self clear];', b[show_start:show_end])
        # beta19: strip only the exact reviewed dismissal additions, and
        # preserve every original historical hash below. No Git needed at test time.
        lines = b.decode().splitlines(True)
        for start,end,digest,original in [
            (1942, 1948, 'e8447660628b5e58132a12a55cb9a449578707b70c6fe4581c843a2ab049531e', ''),
            (1552, 1553, 'b38c90ca69f7205fd881095bad819c169be3ae3302bf1afa960d744832c03964', ''),
            (1535, 1536, '967a884427212b0eeb76e914be4ef7c20d979c7167f5d380a77b190ced3b855f', ''),
            (1493, 1498, '24a94dfed55fb754da2c9cd98c7de3e628c68e41e4b354a7474080e9c6a27bc7', ''),
            (1490, 1492, '4c821455786480156c5544c96d1f510d9615cc4a56ec9c001ff2f52d30cac29a', ''),
            (1464, 1466, '7b19d9fe8cfa8543de5af6b4f0ca111f759f5fe6f6960576eb45e0ea6ee3d4ba', ''),
            (1456, 1463, '8d838d8fb51bbdc7aac74f4cda45284673ef0cd7f0c2ce5dba73a2d08c5a3f6d', ''),
            (1450, 1454, 'e29d4f623e167e7dd4023a1a88f1c79a358ad2535745ebec0aac03bbf787eec5', ''),
            (1445, 1447, 'e23ecded2983b3b5e82a3bf103093d8a8c8c6dbc381b84e72cc769a7f07f4e77', '        old.compactRoot && old.compactWindow && old.compactRoot.window == old.compactWindow;\n'),
            (1442, 1443, 'e21dffe644f2b90a9f67e9eec5f44e2263b136d119c4907fd0eeb4e38cbccee0', ''),
            (359, 365, '80fcc87ca25dfa0dba8250bc562578bb6a362b5d3e35fbe79f978172e733174a', '        prior.records.firstObject.layer.hidden ? prior.records.firstObject : nil;\n'),
            (341, 351, '1b8aa6fe16da07300c07205171ba53fbb1b5d3f650fae2cf06f53c236e15e958', ''),
            (337, 339, 'c484fb3397ee5693b7448b7240556c50d2b8cbb4310cf74690167d59a6d7fccb', ''),
            (60, 61, '68e4bb37ca8d16dff00c04f56a95768b992dd429507467ca17725ada97a6be63', ''),
        ]:
            self.assertEqual(hashlib.sha256(''.join(lines[start:end]).encode()).hexdigest(),digest)
            lines[start:end] = original.splitlines(True)
        b = ''.join(lines).encode()
        # beta18 adds a bounded exact-layer dismissal hold. Pin every new byte
        # before removing only those reviewed additions; keep the beta8 hash.
        additions = (
            '#import "ICWaveformExit.h"\n',
            '@property(nonatomic, weak) CALayer *originalParent;\n'
            '@property(nonatomic, weak) UIView *compactRoot;\n'
            '@property(nonatomic, weak) UIWindow *compactWindow;\n'
            '@property(nonatomic) CGSize compactSize;\n',
            'static ICLayerSnapshot *ICExitCandidate, *ICExitHeld;\n'
            'static CFTimeInterval ICExitLost, ICExitSignalAt;\nstatic int ICExitSignal;\n',
            '    // Keep only the single exact, already-replaced attachment across the\n'
            '    // original layout. The original still receives its own unmodified layer.\n'
            '    ICHostState *prior = ICChosenHost;\n'
            '    ICExitCandidate = prior.media.contentVisible && prior.records.count == 1 &&\n'
            '        prior.records.firstObject.layer.hidden ? prior.records.firstObject : nil;\n',
            '    ICExitSignal = [reason isEqual:@"application"] ? ICExitClose :\n'
            '        ([reason isEqual:@"playing-negative-or-unknown"] ? ICExitStop : ICExitNone);\n',
            '    ICExitSignal = negativeInfo && !probe.info.count ? ICExitClose : ICExitStop;\n',
            '        if (ICPlaying && ICNowPlaying.count) ICExitSignal = ICExitNone;\n',
            '    ICExitSignalAt = ICExitSignal == ICExitNone ? 0 : CACurrentMediaTime();\n',
            '    ICExitSignalAt = CACurrentMediaTime();\n',
            '                record.originalParent = a.layer.superlayer;\n'
            '                record.compactRoot = state.container;\n'
            '                record.compactWindow = state.container.window;\n'
            '                record.compactSize = state.container.bounds.size;\n',
            '    if (hidden) state.records.firstObject.compactSize = state.container.bounds.size;\n',
            '// The dismissal guard owns no decoder and never searches for a new layer.\n'
            '// Matching a different host, switching modes or resuming releases it first.\n',
            '        @try { ICSettleExit(settle && !ICLayoutBatchFailed && !ICLayoutDeferredRefresh && !ICLayoutNeedsRevalidate); }\n'
            '        @catch (__unused NSException *error) { ICReleaseExit(); }\n'
            '        ICExitCandidate = nil;\n',
            '        if (enabled || ICLocked || mode == 2 || ![ICSettings[@"enabled"] boolValue]) ICReleaseExit();\n',
        )
        for addition in additions:
            encoded = addition.encode()
            self.assertEqual(b.count(encoded), 1, addition)
            b = b.replace(encoded, b'', 1)
        for marker, expected in (
            ('static void ICReleaseExit(void) {', 'f643e65eb79e991af9b60c4481725dcdd9a13fdb29c32e8269229ed2bacb9912'),
            ('static void ICSettleExit(BOOL valid) {', '48b66de03d4357149c1b7ef9ca2b58fd58b361754b25734cf66482eea7e2995b'),
        ):
            helper = block(b.decode(), marker).encode()
            self.assertEqual(hashlib.sha256(helper).hexdigest(), expected, marker)
            self.assertEqual(b.count(helper + b'\n'), 1)
            b = b.replace(helper + b'\n', b'', 1)
        restored = b.replace(native_projection, b'                ICSettings = settings ?: @{};')
        restored = restored.replace(build_import, b'')
        restored = restored.replace(added_import,b'').replace(current_constructor,baseline_constructor).replace(new,old)
        restored = restored.replace(b'#import "../Shared/ICDecorations.h"\n', b'')
        restored = restored.replace(b'    if (view.synchronizedPlayback != [ICSettings[@"albumSyncPlayback"] boolValue])\n        view.synchronizedPlayback = [ICSettings[@"albumSyncPlayback"] boolValue];\n', b'')
        restored = restored.replace(b'            NSDictionary *decorationSettings = ICReadDecorations();\n', b'')
        restored = restored.replace(b'                nativeSettings[@"albumSyncPlayback"] = @([decorationSettings[@"albumSyncPlayback"] boolValue]);\n', b'                nativeSettings[@"albumSyncPlayback"] = @([decorationSettings[@"albumSyncPlayback"] boolValue]);\n')
        restored = restored.replace(b'                nativeSettings[@"albumSyncPlayback"] = @([decorationSettings[@"albumSyncPlayback"] boolValue]);\n', b'')
        restored = restored.replace(b'    static int decorationToken = -1;\n    uint32_t decorationResult = notify_register_dispatch(ICDecorationsChangedNotification.UTF8String,\n        &decorationToken, dispatch_get_main_queue(), ^(__unused int token) { ICReloadSettings(); });\n    if (decorationResult != NOTIFY_STATUS_OK) decorationToken = -1;\n', b'')
        restored = restored.replace(handoff, previous_handoff, 1)
        self.assertEqual(hashlib.sha256(restored).hexdigest(),
                         '4f3ed87dc49ccc1fd08cc71751affb619c28d566b668237ba4fa5d9dde495d36')

    def test_shared_image_lifecycle_preserved_and_video_removed(self):
        # beta12 intentionally removes the video implementation: never bless a
        # new whole-tail hash. Keep baseline hashes for unchanged GIF/cancel and
        # visibility/setter logic; validate the changed loader's new boundaries.
        s = (ROOT/'Shared/ICShared.m').read_text()
        tag = '/* A cancellation ticket crosses worker/main queues; UIView state never does. */'
        self.assertEqual(s.count(tag), 1)
        decoder = s[s.index(tag):s.index('@class ICDisplayProxy;')]
        self.assertEqual(hashlib.sha256(decoder.encode()).hexdigest(),
                         '2b684ef129acc45b63253f8d145a73783a0d31fa52638439914fe0a9f8b1d3c8')
        unchanged = {
            '- (void)configureMediaView {': '0488ae5a8e3caf7be88b40f93e30c2ffacd08fd056197f8421e154dba7f5846b',
            '- (BOOL)shouldPlay {': '22edd11b9ba4dbffebd986da06cda9d9f8785756553e8cf649abbc68ce525181',
            '- (void)setSpeed:': 'f3158cbc242f4bdf8303d42a3b13e1243521e9d91b2f90e155b543e1b85634fc',
            '- (void)setRotatesImages:': '66e8beda2776d90b00e07235f5194fcdb6d1bca20255e0375e75aae361424e5c',
            '- (void)setRotationDuration:': 'f41b6d09c64089c47a94ccb10e49b831c2653d88b86f702f2c2f3c0930e9e73c',
            '- (void)setActive:': '273b65f869f9b4f5896e22d0e03d03f4556dca9399794d5eaa10800ce2af0d08',
            '- (void)setHidden:': 'dd6b3aae1d2a256696f3f103077009036b0bd28fa6a8f3c174fda657c246e767',
            '- (void)setAlpha:': 'ade2073ba4f7036fb2049361dc3c5c5c3c0bf1bda4bb4626a747e0c45b6ad6ff',
        }
        for marker, expected in unchanged.items():
            self.assertEqual(hashlib.sha256(block(s, marker).encode()).hexdigest(), expected, marker)
        self.assertNotRegex(s, r'AVQueuePlayer|AVPlayerLayer|AVURLAsset|ICVideoAsset')
        load = block(s, '- (void)loadAsset:')
        for token in ('ICImageAssetManifest(asset)', 'ICMediaEncodedType(data.bytes, data.length)',
                      'ICImageSignatureMatches(data, description[@"filename"])',
                      'ticket.cancelled', 'generation != view.generation',
                      '[view notifyContentReadyChanged]'):
            self.assertIn(token, load)
        self.assertLess(load.index('ICImageAssetManifest(asset)'), load.index('[self.decodeQueue addOperationWithBlock:'))
        uuid_pending = load.split('NSString *uuid =', 1)[1].split('if (!uuid)', 1)[0]
        self.assertNotIn('self.imageView.image = nil', uuid_pending)
        empty = load.split('if (!uuid)', 1)[1].split('__weak typeof(self) weakSelf', 1)[0]
        self.assertIn('self.imageView.image = nil', empty)
        self.assertIn('view.imageView.image = image', load)
        self.assertIn('return self.imageView.image != nil;', block(s, '- (BOOL)readyToPresent'))

    def test_complete_selected_asset(self):
        s = (ROOT/'Shared/ICShared.m').read_bytes().decode()
        b = block(s,'NSDictionary *ICSelectedAsset(void) {').encode()
        self.assertEqual(hashlib.sha256(b).hexdigest(),
                         '740e91b032656b9f330d43d501e1b9b13cdfa6bb6f9fb84811c4511909039376')


class Geometry(unittest.TestCase):
    def test_compiled_album_island_units_and_exit_absolute_deadlines(self):
        cc = next((shutil.which(c) for c in ('cc', 'clang', 'gcc') if shutil.which(c)), None)
        self.assertIsNotNone(cc, 'C compiler required; portable safety tests may not skip')
        c = r'''#include <stdio.h>
#include "ICExpandedAlbumGeometry.h"
#include "ICWaveformExit.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line %d\n", __LINE__); return 1; } } while (0)
int main(void) {
    ICAlbumPlacement p = ICExpandedAlbumPlacement(60, 40, 400, 200, 5, 5, -5);
    CHECK(p.scale == 5 && p.dx == 20 && p.dy == -10);
    p = ICExpandedAlbumPlacement(120, 80, 400, 200, .5, -5, 5);
    CHECK(p.scale == .5 && p.dx == -20 && p.dy == 10);
    double v[7] = {60, 40, 400, 200, 1, 1, -1};
    for (int i = 0; i < 7; i++) {
        double old = v[i];
        double bad[] = {NAN, INFINITY, -INFINITY};
        for (int j = 0; j < 3; j++) {
            v[i] = bad[j];
            p = ICExpandedAlbumPlacement(v[0], v[1], v[2], v[3], v[4], v[5], v[6]);
            CHECK(p.scale == 1 && p.dx == 0 && p.dy == 0);
        }
        v[i] = old;
    }
    for (int i = 0; i < 7; i++) {
        double old = v[i];
        v[i] = i < 4 ? 0 : (i == 4 ? .499 : 5.001);
        p = ICExpandedAlbumPlacement(v[0], v[1], v[2], v[3], v[4], v[5], v[6]);
        CHECK(p.scale == 1 && p.dx == 0 && p.dy == 0);
        v[i] = old;
    }
    CHECK(ICExitContracting(100, 96, 40, 40));
    CHECK(ICExitContracting(100, 100, 40, 37));
    CHECK(!ICExitContracting(100, 97, 40, 38));
    CHECK(!ICExitContracting(100, 102, 40, 37));
    CHECK(!ICExitContracting(NAN, 90, 40, 40));
    for (int evidence = ICExitNone; evidence <= ICExitClose; evidence++) {
        for (int shrink = 0; shrink <= 1; shrink++) {
            for (int eligible = 0; eligible <= 1; eligible++) {
                for (int owner = 0; owner <= 1; owner++) {
                    for (int playing = 0; playing <= 1; playing++) {
                        double got = ICExitRemaining(10.1, 10, evidence, shrink, eligible, owner, playing);
                        double duration = shrink || evidence == ICExitClose ? .52 : .14;
                        double expected = eligible && !owner && (shrink || (!playing && evidence != ICExitNone)) ? duration - .1 : 0;
                        CHECK(fabs(got - expected) < 1e-12);
                        CHECK(ICExitRemaining(11, 10, evidence, shrink, eligible, owner, playing) == 0);
                    }
                }
            }
        }
    }
    /* A first layout delayed by >.52 after the signal cannot start a new hold. */
    CHECK(ICExitRemaining(10.53, 10, ICExitClose, 1, 1, 0, 0) == 0);
    CHECK(ICExitRemaining(10.15, 10, ICExitStop, 0, 1, 0, 0) == 0);
    CHECK(ICExitRemaining(10.51, 10, ICExitClose, 1, 1, 0, 0) > 0);
    CHECK(ICExitRemaining(10.53, 10, ICExitClose, 1, 1, 0, 0) == 0);
    CHECK(ICExitRemaining(NAN, 10, ICExitClose, 1, 1, 0, 0) == 0);
    CHECK(ICExitRemaining(10, INFINITY, ICExitClose, 1, 1, 0, 0) == 0);
    CHECK(ICExitRemaining(9, 10, ICExitClose, 1, 1, 0, 0) == 0);
    CHECK(ICExitRemaining(10, 0, ICExitClose, 1, 1, 0, 0) == 0);
    return 0;
}
'''
        with tempfile.TemporaryDirectory(prefix='ic-exit-geometry-') as tmp:
            src, exe = pathlib.Path(tmp)/'safety.c', pathlib.Path(tmp)/'safety'
            src.write_text(c)
            for optimization in ('-O0', '-O2'):
                build = subprocess.run([cc, '-std=c11', optimization, '-DNDEBUG', '-Wall', '-Wextra',
                                        '-Werror', '-pedantic', '-I', str(ROOT/'src'), str(src), '-lm',
                                        '-o', str(exe)], capture_output=True, text=True)
                self.assertEqual(build.returncode, 0, build.stderr)
                run = subprocess.run([str(exe)], capture_output=True, text=True)
                self.assertEqual(run.returncode, 0, run.stderr)

    def test_exit_release_revalidates_parent_window_and_ancestry_before_restore(self):
        s = (ROOT/'src/Tweak.m').read_text()
        release = block(s, 'static void ICReleaseExit(void) {')
        for token in ('old.originalParent && old.layer.superlayer == old.originalParent',
                      'old.compactRoot && old.compactWindow && old.compactRoot.window == old.compactWindow',
                      'parent == old.compactRoot.layer',
                      'sameOwner && inside && old.layer.hidden && !ICRecordFor(ICChosenHost, old.layer)'):
            self.assertIn(token, release)
        self.assertLess(release.index('ICExitHeld = nil'), release.index('BOOL sameOwner'))
        self.assertLess(release.index('if (sameOwner && inside'), release.index('ICRestoreSnapshots(@[old])'))
        settle = block(s, 'static void ICSettleExit(BOOL valid) {')
        self.assertIn('if (!ICExitHeld) ICExitLost = ICExitSignalAt > 0 ? ICExitSignalAt : now;', settle)
        self.assertIn('.52 - (now - ICExitLost)', settle)
        self.assertEqual(settle.count('ICExitLost ='), 3)  # one assignment, two timer equality guards
        self.assertIn('ICExitSignalAt = ICExitSignal == ICExitNone ? 0 : CACurrentMediaTime();',
                      block(s, 'static void ICInvalidatePlayback('))
        self.assertIn('ICExitSignalAt = CACurrentMediaTime();', block(s, 'static void ICRejectNegativeProbe('))

    def test_compile_and_run_actual_c_header(self):
        cc = next((shutil.which(c) for c in ('cc','clang','gcc') if shutil.which(c)),None)
        self.assertIsNotNone(cc,'C compiler required: never skip geometry')
        cases = [('B',[w,h],g) for w,h,g in [(300,65,1),(600,320,1),(299.999,65,0),
                 (600.001,65,0),(300,64.999,0),(300,320.001,0),(0,0,0)]]
        for kind,base in [('B',[400,100]),('W',[400,100,200,0,8,8])]:
            for i in range(len(base)):
                for bad in (math.nan,math.inf,-math.inf):
                    v = base[:]; v[i] = bad; cases.append((kind,v,0))
        base = [400,100,200,0,8,8]
        cases.append(('W',base,1))
        for i,n,g in [(2,199.999,0),(2,392,1),(2,392.001,0),(3,-.001,0),(3,92,1),
                      (3,92.001,0),(4,7.999,0),(4,96,1),(4,96.001,0),(5,7.999,0),
                      (5,64,1),(5,64.001,0),(4,0,0),(5,-1,0),(2,1e308,0),(3,1e308,0),
                      (0,299,0),(1,321,0)]:
            v = base[:]; v[i] = n; cases.append(('W',v,g))
        cases += [('W',[300,65,150,1,96,64],1),('W',[600,320,504,256,96,64],1),
                  ('W',[600,320,503.9,256.1,96,64],0)]
        self.assertEqual(len(cases),53)
        c = '''#include <stdio.h>
#include "ICExpandedGeometry.h"
int main(void) {
 char k; double v[6]; int e,n=0;
 while(scanf(" %c",&k)==1) {
  for(int i=0;i<(k=='B'?2:6);i++) if(scanf("%lf",&v[i])!=1) return 2;
  if(scanf("%d",&e)!=1) return 3;
  int g=k=='B'?ICExpandedBounds(v[0],v[1]):
   ICExpandedWaveformRect(v[0],v[1],v[2],v[3],v[4],v[5]);
  if(!!g!=e) { fprintf(stderr,"case %d failed\\n",n); return 4; } n++;
 }
 printf("%d\\n",n); return 0;
}
'''
        with tempfile.TemporaryDirectory(prefix='icx-') as d:
            src,exe = pathlib.Path(d)/'a.c',pathlib.Path(d)/'a'
            src.write_text(c)
            build = subprocess.run([cc,'-std=c11','-O2','-DNDEBUG','-Wall','-Wextra','-Werror',
                                    '-pedantic','-I',str(ROOT/'src'),str(src),'-lm','-o',str(exe)],
                                   capture_output=True,text=True)
            self.assertEqual(build.returncode,0,build.stderr)
            data = '\n'.join(k+' '+' '.join(map(str,v))+' '+str(g) for k,v,g in cases)
            run = subprocess.run([str(exe)],input=data,capture_output=True,text=True)
            self.assertEqual(run.returncode,0,run.stderr)
            self.assertEqual(run.stdout.strip(),'53')


class AudioModel(unittest.TestCase):
    def test_dirty_min_no_extension_and_sample_age(self):
        for when,limit in [(10.1,10.85),(16.8,17)]:
            a = Audio(); a.grant(); a.dirty(when)
            self.assertAlmostEqual(a.deadline,limit)
            a.dirty(when+.01); self.assertAlmostEqual(a.deadline,limit)
            self.assertTrue(a.allowed(limit-.001)); self.assertFalse(a.allowed(limit))
        a = Audio(); a.grant()
        self.assertTrue(a.allowed(17)); self.assertFalse(a.allowed(17.001))

    def test_revision_and_old_probe(self):
        a = Audio(); a.grant(); p = a.poll(10.3,True); a.dirty(10.4)
        for key in ('info','playing'): a.deliver(p,key,True,10.6)
        self.assertEqual(a.sample,10); self.assertAlmostEqual(a.deadline,11.15)
        self.assertIsNot(a.probe,p); self.assertEqual(a.probe['rev'],a.rev)

    def test_hard_identity_and_timeout(self):
        a = Audio(); a.grant(); old = a.poll(10.3,True); a.hard(); p = a.poll(10.6,True)
        for key in ('info','playing'): a.deliver(old,key,True,10.7)
        a.timeout(old); self.assertIs(a.probe,p); self.assertFalse(a.allowed(10.7))
        a.timeout(p); self.assertIsNone(a.probe); self.assertFalse(a.allowed(10.8))

    def test_partial_negative_immediate(self):
        for key in ('info','playing'):
            a = Audio(); a.grant(); p = a.poll(10.3,True); a.deliver(p,key,False,10.3)
            self.assertFalse(a.allowed(10.3)); self.assertIs(a.probe,p)
        a = Audio(True); a.grant(); p = a.poll(10.3,True)
        a.deliver(p,'playing',False,10.3); self.assertTrue(a.allowed(10.3))
        a.deliver(p,'info',False,10.3); self.assertFalse(a.allowed(10.3))

    def test_force_busy_deferred_and_ordinary_throttle(self):
        a = Audio(); a.grant(); self.assertIsNone(a.poll(10.3))
        for _ in range(50): a.poll(10.1,True)
        self.assertTrue(a.deferred); self.assertEqual(a.starts,1)
        a.deferred = False; p = a.poll(10.26,True)
        for _ in range(50): a.poll(10.3,True)
        self.assertTrue(a.follow); self.assertEqual(a.starts,2)
        for key in ('info','playing'): a.deliver(p,key,True,10.6)
        self.assertEqual(a.starts,3); self.assertIsNot(a.probe,p)


class LeaseModel(unittest.TestCase):
    def test_bootstrap_valid_fresh_missing_ack(self):
        b = Lease()
        self.assertFalse(b.ack_required); self.assertEqual(b.read_state,'not-read')
        b.request(0,True); self.assertTrue(b.awaiting)
        b.finish(b.read(),None)
        self.assertEqual(b.read_state,'bootstrap'); self.assertTrue(b.fresh())
        self.assertFalse(b.awaiting); self.assertFalse(b.ack_required)
        self.assertEqual((b.loads,b.polls),(1,1))
        # Ordinary startup requests/retries do not set the settings-event latch.
        b.request(1,True); b.finish(b.read(),None,stamp=1001)
        self.assertTrue(b.fresh(1001)); self.assertFalse(b.ack_required)
        self.assertEqual((b.loads,b.polls),(1,2))
        b.ack(stamp=1002)
        self.assertEqual(b.read_state,'acknowledged'); self.assertTrue(b.fresh(1002))

    def test_startup_present_wrong_ack_never_bootstraps(self):
        for ack in ('','other-request'):
            with self.subTest(ack=ack):
                b = Lease(); b.request(0,True); b.finish(b.read(),ack)
                self.assertEqual(b.read_state,'ack-mismatch')
                self.assertTrue(b.awaiting); self.assertFalse(b.fresh())
                self.assertEqual((b.stamp,b.loads,b.polls),(0,0,0))
                self.assertIsNone(b.data); self.assertFalse(b.ack_required)
                b.finish(b.read(),None)
                self.assertEqual(b.read_state,'bootstrap'); self.assertTrue(b.fresh())

    def test_settings_missing_wrong_ack_cannot_release_barrier(self):
        b = Lease(); b.request(0,True); b.finish(b.read(),None); old = b.token
        b.settings(1); token = b.token
        self.assertNotEqual(token,old); self.assertTrue(b.ack_required)
        # Even successful delivery/retries and fresh, same-revision data do not
        # acknowledge a settings event. The read result must name this request.
        b.request(3); self.assertEqual(b.sent[-2:],[token,token])
        for ack,state in ((None,'ack-missing'),(old,'ack-mismatch'),
                          ('other-request','ack-mismatch')):
            with self.subTest(ack=ack):
                b.finish(b.read(),ack,stamp=1001)
                self.assertEqual(b.read_state,state); self.assertTrue(b.ack_required)
                self.assertTrue(b.awaiting); self.assertFalse(b.fresh(1001))
                self.assertEqual((b.stamp,b.loads,b.polls),(0,1,1))
        b.ack(stamp=1001)
        self.assertEqual(b.read_state,'acknowledged'); self.assertTrue(b.fresh(1001))
        self.assertFalse(b.awaiting); self.assertTrue(b.ack_required)
        self.assertEqual((b.loads,b.polls),(1,2))

    def test_ack_success_does_not_reopen_later_missing_ack(self):
        b = Lease(); b.request(0,True); b.settings(1); b.ack()
        for renew in (False,True):
            with self.subTest(renew=renew):
                if renew: b.request(3,True)
                b.finish(b.read(),None,stamp=1001)
                self.assertEqual(b.read_state,'ack-missing'); self.assertTrue(b.ack_required)
                self.assertEqual(b.stamp,0); self.assertFalse(b.fresh(1001))
                self.assertEqual(b.awaiting,renew); self.assertEqual(b.loads,1)
                b.ack(stamp=1002)
                self.assertEqual(b.read_state,'acknowledged'); self.assertTrue(b.fresh(1002))
                self.assertTrue(b.ack_required)

    def test_old_generation_cannot_accept_or_rewrite_diagnostics(self):
        for settings in (False,True):
            for valid in (False,True):
                for kind in ('missing','current','wrong'):
                    with self.subTest(settings=settings,valid=valid,ack=kind):
                        b = Lease(); b.request(0,True); old = b.read()
                        if settings: b.settings(1)
                        else: b.request(1,True)
                        ack = {'missing':None,'current':b.token,'wrong':'old-request'}[kind]
                        newer = b.finish(old,ack,valid=valid,data=('stale','s','a'))
                        self.assertIsNotNone(newer); self.assertTrue(b.busy)
                        self.assertTrue(b.awaiting); self.assertFalse(b.fresh())
                        self.assertEqual(b.read_state,'not-read')
                        self.assertEqual((b.stamp,b.loads,b.polls),(0,0,0))
                        self.assertIsNone(b.data); self.assertEqual(b.ack_required,settings)
                        b.finish(newer,b.token)
                        self.assertTrue(b.fresh()); self.assertFalse(b.busy)
                        self.assertEqual(b.read_state,'acknowledged')

    def test_invalid_reader_never_accepts_bootstrap_or_matching_ack(self):
        for settings in (False,True):
            for kind in ('missing','current'):
                with self.subTest(settings=settings,ack=kind):
                    b = Lease(); b.request(0,True)
                    if settings: b.settings(1)
                    ack = b.token if kind == 'current' else None
                    # Includes any rejected reader freshness/config/asset checks.
                    b.finish(b.read(),ack,valid=False)
                    self.assertEqual(b.read_state,'read-invalid')
                    self.assertTrue(b.awaiting); self.assertFalse(b.fresh())
                    self.assertEqual((b.stamp,b.loads,b.polls),(0,0,0))
                    self.assertIsNone(b.data); self.assertEqual(b.ack_required,settings)
        b = Lease(); b.finish(b.read(),None)
        self.assertEqual(b.read_state,'ack-missing')
        self.assertTrue(b.awaiting); self.assertFalse(b.fresh()); self.assertIsNone(b.data)

    def test_delayed_changed_not_ack(self):
        b = Lease(); b.request(0,True); old = b.token; b.ack(); b.request(.1,True)
        self.assertFalse(b.fresh()); read = b.read(); self.assertTrue(b.awaiting)
        b.finish(read,old); self.assertTrue(b.awaiting); self.assertFalse(b.fresh())
        b.finish(b.read(),b.token,valid=False); self.assertTrue(b.awaiting)

    def test_busy_old_generation_reread(self):
        b = Lease(); b.request(0,True); old = b.read(); self.assertIsNone(b.read())
        newer = b.finish(old,b.token)
        self.assertIsNotNone(newer); self.assertTrue(b.busy); self.assertTrue(b.awaiting)
        b.finish(newer,b.token); self.assertTrue(b.fresh()); self.assertFalse(b.busy)

    def test_same_revision_new_ack_and_heartbeat_no_reload(self):
        b = Lease(); b.request(0,True); b.ack()
        self.assertEqual((b.loads,b.polls),(1,1)); b.ack(stamp=1002)
        self.assertEqual((b.loads,b.polls),(1,1)); b.request(1,True); b.ack(stamp=1003)
        self.assertEqual((b.loads,b.polls),(1,2)); self.assertTrue(b.fresh(1003))
        b.ack(data=('r','new-settings','a')); self.assertEqual(b.loads,2)

    def test_concurrent_settings_changes(self):
        b = Lease(); b.request(0,True); b.ack()
        for t in (1,2,3):
            b.request(t,True); token = b.token; read = b.read(); b.request(t+.1,True)
            newer = b.finish(read,token)
            self.assertTrue(b.awaiting); self.assertFalse(b.fresh())
            b.finish(newer,token); self.assertTrue(b.awaiting); self.assertFalse(b.fresh())
        b.ack(); self.assertTrue(b.fresh())

    def test_busy_retry_same_token_and_age(self):
        b = Lease(); b.request(0,True); read = b.read(); token,gen = b.token,b.gen
        b.request(1.999); self.assertEqual(b.sent,[token])
        b.request(2); b.request(3.999); b.request(4)
        self.assertEqual(b.sent,[token]*3); self.assertEqual(b.gen,gen)
        b.finish(read,token)
        for age,good in [(0,True),(6,True),(6.001,False),(-.001,False),
                         (math.nan,False),(math.inf,False),(-math.inf,False)]:
            self.assertEqual(b.fresh(1000+age),good)
        b.request(4.1,True)
        self.assertNotEqual(b.token,token); self.assertEqual(len(b.sent),4)
        self.assertFalse(b.fresh())


class RuntimeSchema3Behavior(unittest.TestCase):
    """Closed status-schema model; not an Objective-C input-fuzzing claim."""

    def test_every_category_survives_the_runtime_status_schema(self):
        self.assertEqual(sum(map(len, SCHEMA3_CATEGORIES.values())), 62)
        for key, allowed in SCHEMA3_CATEGORIES.items():
            for value in allowed:
                with self.subTest(field=key, value=value):
                    self.assertEqual(schema3_projection({key: value}), {key: value})
        snapshot = {'requestRootStage': 'ready', 'requestRootError': 'none',
                    'readStage': 'success', 'readRootStage': 'ready', 'readRootError': 'none'}
        self.assertEqual(schema3_projection(snapshot), snapshot)

    def test_paths_uuids_errno_error_text_and_nonstrings_are_not_categories(self):
        invalid = ['/private/var/mobile/secret', '/var/mobile/Containers/Data/Application/'
                   'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA', '../mirror', 'Library/Caches',
                   'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA', '13', 'errno=13', 'EACCES',
                   'Permission denied', 'Operation not permitted', 'container-permission',
                   '', 'ready\n', '\x00ready', 'READY', None, True, False, 0, 13, -1,
                   math.nan, math.inf, b'ready', [], ['ready'], {}, {'stage': 'ready'}]
        for key in SCHEMA3_CATEGORIES:
            for value in invalid:
                with self.subTest(field=key, value=value):
                    self.assertEqual(schema3_projection({key: value}), {})
        for raw in (None, [], 'ready', 3):
            self.assertEqual(schema3_projection(raw), {})
        self.assertEqual(schema3_projection({'path': '/private', 'requestID': 'private',
                                            'errno': 13, 'errorText': 'Permission denied'}), {})

    def test_category_sets_cannot_be_interchanged_or_lexically_expanded(self):
        vocabulary = ROOT_STAGES | ROOT_ERRORS | READ_STAGES
        for key, allowed in SCHEMA3_CATEGORIES.items():
            for value in vocabulary - allowed:
                with self.subTest(field=key, value=value):
                    self.assertEqual(schema3_projection({key: value}), {})
        self.assertEqual(schema3_projection({'requestRootStage': 'path'}), {'requestRootStage': 'path'})

    def test_diagnostic_projection_never_grants_a_lease_or_settings_ack(self):
        lease = Lease(); lease.request(0, True); lease.settings(1)
        self.assertTrue(lease.finish_request(lease.token, 'success', 'ready', 'none', True, True))
        lease.finish(lease.read(), None, status=('success', 'ready', 'none'))
        projected = schema3_projection({'requestRootStage': lease.request_root_stage,
            'requestRootError': lease.request_root_error, 'readStage': lease.read_stage,
            'readRootStage': lease.read_root_stage, 'readRootError': lease.read_root_error})
        self.assertEqual(len(projected), 5)
        self.assertTrue(lease.awaiting); self.assertTrue(lease.ack_required)
        self.assertEqual(lease.read_state, 'ack-missing')
        self.assertEqual((lease.stamp, lease.loads, lease.polls), (0, 0, 0))
        self.assertFalse(lease.fresh())


class RootDiagnosticsModel(unittest.TestCase):
    """Independent generation/diagnostic model, never Objective-C execution."""

    def test_stale_request_completion_cannot_touch_any_diagnostics_or_lease(self):
        lease = Lease()
        lease.request(0, True)
        old = lease.token
        lease.settings(1)
        before = dict(lease.__dict__)
        self.assertFalse(lease.finish_request(old, 'success', 'ready', 'none', True, True))
        self.assertEqual(lease.__dict__, before)
        self.assertTrue(lease.awaiting)
        self.assertTrue(lease.ack_required)

    def test_stale_read_completion_cannot_touch_new_generation_diagnostics(self):
        lease = Lease()
        lease.request(0, True)
        old, token = lease.read(), lease.token
        lease.settings(1)
        diagnostics = (lease.read_state, lease.read_stage, lease.read_root_stage, lease.read_root_error)
        follow = lease.finish(old, token, status=('open-root', 'mirror-open', 'denied'), valid=False)
        self.assertIsNotNone(follow)
        self.assertEqual((lease.read_state, lease.read_stage, lease.read_root_stage, lease.read_root_error),
                         diagnostics)
        self.assertEqual((lease.loads, lease.polls, lease.stamp), (0, 0, 0))
        self.assertTrue(lease.awaiting)

    def test_new_request_resets_all_root_diagnostics_and_bools(self):
        lease = Lease()
        lease.request(0, True)
        lease.finish_request(lease.token, 'open-root', 'mirror-mode', 'denied')
        lease.finish(lease.read(), None, valid=False, status=('open-root', 'mirror-open', 'missing'))
        lease.settings(1)
        self.assertEqual((lease.request_stage, lease.request_root_stage, lease.request_root_error,
                          lease.read_stage, lease.read_root_stage, lease.read_root_error, lease.read_state),
                         ('pending', 'not-attempted', 'none', 'not-read', 'not-attempted', 'none', 'not-read'))
        self.assertEqual((lease.persisted, lease.notified, lease.stamp), (False, False, 0))
        self.assertTrue(lease.ack_required)

    def test_root_diagnostics_never_substitute_for_verified_ack(self):
        lease = Lease()
        lease.request(0, True)
        lease.settings(1)
        self.assertTrue(lease.finish_request(lease.token, 'success', 'ready', 'none', True, True))
        self.assertTrue(lease.awaiting)
        lease.finish(lease.read(), None, status=('success', 'ready', 'none'))
        self.assertEqual(lease.read_state, 'ack-missing')
        self.assertFalse(lease.fresh())
        lease.finish(lease.read(), lease.token, valid=False,
                     status=('root-identity', 'ready', 'none'))
        self.assertEqual(lease.read_state, 'read-invalid')
        self.assertFalse(lease.fresh())
        lease.ack()
        self.assertTrue(lease.fresh())
        self.assertTrue(lease.ack_required)


if __name__ == '__main__':
    unittest.main(verbosity=2)
