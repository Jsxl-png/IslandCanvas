#!/usr/bin/env python3
"""Execute production side evidence policy + wiring/restore contracts.
No UIKit, CFPreferences, live hook or device behavior is simulated here.
"""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT=Path(__file__).resolve().parents[1]
HEADER=(ROOT/'Shared/ICAlbumSidePolicy.h').read_text()
SOURCE=(ROOT/'src/ICAlbumDecorations.m').read_text()

def region(s,start,end):
    return s.split(start,1)[1].split(end,1)[0]

def wiring(s):
    def need(ok,why):
        if not ok: raise ValueError(why)
    observe=region(s,'static void ICADObserveSlot(', 'static id ICADSlotGet(')
    for text in ('NSThread.isMainThread','object_getClass(owner)!=ICADPlayerClass',
                 'binding.everDetached=YES','[binding.owners addObject:owner]', '++ICADSlotGeneration'):
        need(text in observe,text)
    need('ICADApply(' not in observe,'getter must not synchronously apply')
    getter=region(s,'static id ICADSlotGet(', 'static id ICADLeading(')
    need(getter.count('ICADSlotOriginals[slot]')==1,'exactly one original getter')
    need('return returned;' in getter,'unchanged getter result')
    kind=region(s,'static int ICADHostKind(', '// The music accessory can be reparented')
    for text in ('ICADSampleReentered=YES','ICADSlotObjects(owner,&l,&t,&d)',
                 '++evidence.currentOwners','[binding.owners removeObject:owner]',
                 'ICADVisibleInWindow(selectedOwner,window)',
                 'ICADSideController(selectedOwner,&expanded,&onScreen)',
                 'generation==ICADSlotGeneration','root.superview==host',
                 'ICADMatch(root)==package','evidence.reentered=ICADSampleReentered',
                 'decision=ICAlbumSideDecide(evidence)','--ICADSampleDepth'):
        need(text in kind,text)
    controller=region(s,'static BOOL ICADSideController(', '// Recollect current evidence')
    for text in ('viewIfLoaded!=owner','method_getNumberOfArguments(method)!=2',
                 'ICADType(method,0,"B",YES)','ICADType(method,0,"c",YES)',
                 '@"isExpanded"','@"isOnScreen"'):
        need(text in controller,text)
    resolve=region(s,'static int ICADResolvePresentation(', 'static void ICADGeometry(')
    need(resolve.index('hostKind==ICAlbumSideUnknown')<resolve.index('ICADPresentation('),'unknown before fallback')
    need('if (*side) { *left=NO; return 0; }' in resolve,'side orthogonal to expanded')
    geo=region(s,'static void ICADGeometry(', 'static BOOL ICADUsableFrames(')
    side=region(geo,'if (state.side) {','    if (state.expanded)')
    need('ICAlbumSideScale([config[@"albumSideScale"] doubleValue])' in side,'independent side scale')
    for forbidden in ('albumLeftScale','albumRightScale','albumLeftOffset','albumExpandedScale'):
        need(forbidden not in side,'main geometry leakage')
    apply=region(s,'static void ICADApply(', 'static void ICADRefresh(void) {')
    for text in ('ICADResolvePresentation(root,package,&left,&side,&owner)',
                 'state.identityOwner!=owner','state.identityPackage!=package',
                 'state.identityHost!=root.superview','state.identityWindow!=root.window',
                 'state.side!=side','[state restore]; return;',
                 'state.side ? @"albumSideHideBackdrop"',
                 'ICAlbumBackdropAllowed(state.side,left,replace,stateFrames!=nil,hideBackdrop)',
                 'if (!art.contents || art.superlayer != (hideExpandedRoot ? state.clearArtContainer : root.layer))',
                 '[base restoreOpacity]; [state detachArt]',
                 'if (!snapshot.seen || objc_getAssociatedObject(snapshot.layer, &ICADLayerKey) != snapshot)'):
        need(text in apply,text)
    need(apply.index('if (!art.contents')<apply.index('if (![base applySuppression])'),'attach before hiding')
    image=region(s,'static void ICADImage(', 'static void ICADMove(')
    need('ICADResolvePresentation(object,package,&left,&side,&owner)' in image,'image qualification')
    need('mode ? @"albumExpandedEnabled" : @"albumModuleEnabled"' in image,'image module gate')
    install=region(s,'static void ICADInstallSideHooks(', 'static BOOL ICADInstall(void)')
    need(install.index('method_getNumberOfArguments')<install.index('class_addMethod'),'validate before install')
    need('class_addMethod(player,' in install,'local inherited override')
    need('ICADSlotHooksReady=YES' in install,'all hooks ready')

HARNESS=r'''
#include <stdio.h>
#include <stdlib.h>
#include "policy.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"line %d\n",__LINE__); return 1; } } while(0)
static ICAlbumSideEvidence good(void) {
    return (ICAlbumSideEvidence){.observed=1,.everDetached=1,.currentOwners=1,
        .slotsValid=1,.exactHost=1,.visibleWindow=1,.trustedController=1,.onScreen=1,
        .detachedIsHost=1,.stableGeneration=1,.centerX=300,.windowWidth=390};
}
int main(void) {
    ICAlbumSideEvidence a=good(),e;
    CHECK(ICAlbumSideDecide(a)==ICAlbumSideDetached);
#define BAD(field,value) do { e=a; e.field=(value); CHECK(ICAlbumSideDecide(e)==ICAlbumSideUnknown); } while(0)
    BAD(currentOwners,0); BAD(currentOwners,2); BAD(slotsValid,0); BAD(exactHost,0);
    BAD(visibleWindow,0); BAD(trustedController,0); BAD(onScreen,0);
    BAD(expanded,1); BAD(leadingIsHost,1); BAD(trailingIsHost,1);
    BAD(stableGeneration,0); BAD(reentered,1); BAD(detachedIsHost,0);
    BAD(centerX,195); BAD(centerX,194); BAD(centerX,391); BAD(centerX,NAN);
    BAD(windowOrigin,INFINITY); BAD(windowWidth,0); BAD(windowWidth,NAN);
    e=a; e.windowOrigin=-100; e.windowWidth=400; e.centerX=150;
    CHECK(ICAlbumSideDecide(e)==ICAlbumSideDetached);
    e=a; e.observed=0; CHECK(ICAlbumSideDecide(e)==ICAlbumSideUnknown);
    e=(ICAlbumSideEvidence){0}; CHECK(ICAlbumSideDecide(e)==ICAlbumSideOrdinary);
    e=a; e.detachedIsHost=0; e.leadingIsHost=1;
    CHECK(ICAlbumSideDecide(e)==ICAlbumSideOrdinary);
    e.trailingIsHost=1; CHECK(ICAlbumSideDecide(e)==ICAlbumSideUnknown);
    e.leadingIsHost=0; CHECK(ICAlbumSideDecide(e)==ICAlbumSideOrdinary);
    double bad[]={0,-1,1.51,NAN,INFINITY,-INFINITY};
    for(unsigned i=0;i<sizeof(bad)/sizeof(*bad);++i) CHECK(ICAlbumSideScale(bad[i])==1);
    CHECK(ICAlbumSideScale(.5)==.5); CHECK(ICAlbumSideScale(1.5)==1.5);
    CHECK(ICAlbumSideScale(1.23)==1.23);
    for(int side=0;side<2;++side) for(int left=0;left<2;++left)
    for(int r=0;r<2;++r) for(int f=0;f<2;++f) for(int h=0;h<2;++h)
        CHECK(!!ICAlbumBackdropAllowed(side,left,r,f,h)==((side||left)&&r&&f&&h));
    return 0;
}
'''

def execute(header,opt):
    with tempfile.TemporaryDirectory() as d:
        p=Path(d); (p/'policy.h').write_text(header); (p/'test.c').write_text(HARNESS)
        c=subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(p/'test.c'),'-lm','-o',str(p/'test')],capture_output=True,text=True)
        if c.returncode: raise RuntimeError(c.stderr)
        return subprocess.run([str(p/'test')],capture_output=True,text=True)

class SideHostTests(unittest.TestCase):
    def test_production_policy_o0_o2(self):
        for opt in ('-O0','-O2'):
            with self.subTest(opt=opt):
                p=execute(HEADER,opt); self.assertEqual(p.returncode,0,p.stderr)
    def test_c_policy_mutations_rejected(self):
        mutations=[('e.currentOwners != 1','0'),('!e.stableGeneration','0'),('e.reentered','0'),
                   ('e.leadingIsHost || e.trailingIsHost || e.expanded','e.expanded'),
                   ('return e.everDetached ? ICAlbumSideUnknown : ICAlbumSideOrdinary','return ICAlbumSideOrdinary'),
                   ('e.centerX <= e.windowOrigin + e.windowWidth / 2','0'),
                   ('(side || left) && replace && frames && hide','(side || left) && replace && hide')]
        for old,new in mutations:
            self.assertEqual(HEADER.count(old),1,old)
            with self.subTest(mutation=old):
                # Explicit void avoids irrelevant unused-parameter errors.
                changed=HEADER.replace(old,new).replace('return (side || left)', '(void)frames; return (side || left)')
                self.assertNotEqual(execute(changed,'-O2').returncode,0)
    def test_source_wiring_and_ownership(self):
        wiring(SOURCE)
    def test_wiring_destructive_negative_cases(self):
        for old,new in [('generation==ICADSlotGeneration','YES'),
                        ('ICADSlotObjects(owner,&l,&t,&d)','NO'),
                        ('++evidence.currentOwners','evidence.currentOwners=1'),
                        ('state.side ? @"albumSideHideBackdrop"','state.side ? @"albumHideBackdrop"'),
                        ('ICAlbumSideScale([config[@"albumSideScale"] doubleValue])','[config[@"albumRightScale"] doubleValue]'),
                        ('ICADResolvePresentation(object,package,&left,&side,&owner)','ICADPresentation(object,package,&left)'),
                        ('state.identityOwner!=owner','NO'),
                        ('[base restoreOpacity]; [state detachArt]','[state detachArt]')]:
            self.assertIn(old,SOURCE)
            with self.subTest(mutation=old), self.assertRaises(ValueError): wiring(SOURCE.replace(old,new))

if __name__=='__main__': unittest.main(verbosity=2)
