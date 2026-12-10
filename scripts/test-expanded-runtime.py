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
    """Independent token/generation scheduler; changed is only a read hint."""
    def __init__(self):
        self.token = self.data = None
        self.serial = self.gen = self.loads = self.polls = 0
        self.awaiting, self.busy, self.stamp = True, False, 0
        self.last, self.sent = -math.inf, []

    def request(self, now, renew=False):
        if renew or self.token is None:
            self.gen += 1
            self.serial += 1
            self.token = 'request-'+str(self.serial)
            self.awaiting, self.stamp = True, 0
        if not renew and now-self.last < 2: return
        self.last = now
        self.sent.append(self.token)

    def read(self):
        self.gen += 1
        if self.busy: return None
        self.busy = True
        return self.gen

    def finish(self, gen, ack, stamp=1000, data=('r','s','a'), valid=True):
        self.busy = False
        if gen != self.gen: return self.read()
        if not valid or self.token is None or ack != self.token:
            self.stamp = 0
            return None
        waiting, self.awaiting = self.awaiting, False
        changed, self.stamp = data != self.data, stamp
        if changed:
            self.loads += 1
            self.data = data
        if waiting or changed: self.polls += 1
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
ICXOnlyWaveformSubtree(wave)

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
        self.need(init,'@"com.apple.mediaremoteui"\n@"MediaRemoteUI"\nversion < 16 || version > 17')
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
if (!returned) [state clear]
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
        request, read, start = map(fn,('RequestStore','ReadStore','Start'))
        self.order(request,'++ICXReadGeneration','NSUUID.UUID.UUIDString','ICXAwaitingBridge = YES',
                   'ICXInvalidate()','ICXPublishedAt = 0','ICXRefresh()','ICExpandedRequestMirror(request)')
        self.need(request,'''renew || !ICXRequestedID
!renew && now-ICXLastBridgeRequest < 2
NSString *request = ICXRequestedID
dispatch_async(ICXStoreQueue''')
        self.order(read,'++ICXReadGeneration','if (ICXLoading) return;',
                   'ICExpandedReadMirror(&all,&asset,&revision,&stamp,&acknowledged)',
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
ICXReadStore(); ICXPoll(NO)''')


class Compact(unittest.TestCase):
    # Local git-show 98750fbf3b10a9e06fa0129f91e6c9a6ce837030, SHA-256.
    # Hardcoded hashes enforce depth-1 checkout too; never skip or invoke git.
    def test_tweak_only_diagnostic_version(self):
        b = (ROOT/'src/Tweak.m').read_bytes()
        old,new = b'@"version":@"0.1.0-beta.6"',b'@"version":@"0.1.0-beta.7"'
        self.assertEqual(b.count(old)+b.count(new),1)
        self.assertEqual(hashlib.sha256(b.replace(new,old)).hexdigest(),
                         '07f59b146b7bf493d0cecf249913345211dbe2a26dc73c5e554c0ba4c6077ea5')

    def test_shared_media_tail(self):
        b = (ROOT/'Shared/ICShared.m').read_bytes()
        tag = b'/* A cancellation ticket crosses worker/main queues; UIView state never does. */'
        self.assertEqual(b.count(tag),1)
        self.assertEqual(hashlib.sha256(b[b.index(tag):]).hexdigest(),
                         '2dd49d50d334d4bf4f44be5412298b025045c68741e20c64a0646de360f12bb7')

    def test_complete_selected_asset(self):
        s = (ROOT/'Shared/ICShared.m').read_bytes().decode()
        b = block(s,'NSDictionary *ICSelectedAsset(void) {').encode()
        self.assertEqual(hashlib.sha256(b).hexdigest(),
                         '740e91b032656b9f330d43d501e1b9b13cdfa6bb6f9fb84811c4511909039376')


class Geometry(unittest.TestCase):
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


if __name__ == '__main__':
    unittest.main(verbosity=2)
