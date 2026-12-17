#!/usr/bin/env python3
"""Beta22 album-only regressions. Production C + source contracts, NOT UIKit."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT/'src/ICAlbumDecorations.m').read_text()
POLICY = (ROOT/'src/ICAlbumReplacementPolicy.h').read_text()
SIDE = (ROOT/'Shared/ICAlbumSidePolicy.h').read_text()

def region(s, start, end):
    return s.split(start, 1)[1].split(end, 1)[0]

def wiring(s):
    def need(ok, why):
        if not ok: raise ValueError(why)
    sample = region(s, 'static BOOL ICADSlotObjects(', 'static BOOL ICADVisibleInWindow(')
    for text in ('object_getClass(owner)!=ICADPlayerClass', 'if (!ICADSlotInstalled[i]) continue',
                 'object_getClass(value)!=ICADAccessoryClass',
                 'ICAlbumDetachedGetterChoice(available,values[2]==values[3])',
                 'if (choice<0)', '*detached=values[choice]'):
        need(text in sample, text)
    install = region(s, 'static void ICADInstallSideHooks(', 'static BOOL ICADInstall(void)')
    need('if (i<2)' in install, 'main slots mandatory')
    need(install.index('ICAlbumDetachedGetterChoice') < install.index('class_addMethod'), 'preflight')
    need(install.index('method_getNumberOfArguments') < install.index('class_addMethod'), 'ABI preflight')
    need('if (!methods[i]) continue;' in install, 'absent aliases not hooked')
    apply = region(s, 'static void ICADApply(', 'static void ICADRefresh(void) {')
    for text in ('ICADResolvePresentation(root,package,&left,&side,&owner)',
                 'state.identityOwner!=owner', 'state.identityPackage!=package',
                 'state.identityWindow!=root.window', 'ICADFresh()',
                 'ICAlbumReplacementNeedsIsolation(state.expanded,left,replace,stateFrames!=nil)',
                 'ICAlbumBackdropAllowed(state.side,left,replace,stateFrames!=nil,hideBackdrop)',
                 'if (![base applySuppression])', 'else [base restoreOpacity];',
                 'BOOL hideExpandedRoot = transparent && state.expanded && left && !state.side;',
                 'if (![outer applySuppression])',
                 'NSArray<CALayer *> *level = transparent ? @[] : @[package.layer]',
                 'if (isolate && (role==2 || role==-2)',
                 'ICADSquare(layer.bounds.size.width,layer.bounds.size.height)',
                 '[cover restoreContents]', '[cover restoreShape];', 'if (![cover applySuppression])',
                 'if (!transparent && isolate && !coverageComplete)',
                 'if (children.count>remaining) coverageComplete=NO',
                 'if (!transparent && isolate && !artworkRoles)',
                 'ICADDiagnose(ICADDiagLayers,2); [state restore]; return;',
                 '[base restoreOpacity]; [state detachArt]'):
        need(text in apply, text)
    need(apply.index('if (!art.contents') < apply.index('if (![outer applySuppression])'), 'attach before suppress root')
    need(apply.index('if (!art.contents') < apply.index('if (![base applySuppression])'), 'attach before suppress package')
    image = region(s, 'static void ICADImage(', 'static void ICADMove(')
    need(image.count('ICADImageOriginal)(object, command, image, animated)') == 1, 'original image once')
    need('ICADResolvePresentation(object,package,&left,&side,&owner)' in image, 'image authorization')
    restore = region(s, '- (void)restoreOpacity {', '- (void)applyOpacity:')
    need('objc_getAssociatedObject(layer, &ICADLayerKey) == self' in restore, 'restore owner')
    need('layer.opacity == self.appliedOpacity' in restore, 'compare restore')
    prepare = region(s, '- (void)prepareOpacityForNativeLayout {', '- (void)restoreOpacity {')
    need('layer.opacity == self.appliedOpacity' in prepare, 'native layout baseline')

HARNESS = r'''
#include <stdio.h>
#include "policy.h"
#include "side.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"line=%d\n",__LINE__); return 1; } } while(0)
int main(void) {
 for(unsigned mask=0;mask<16;++mask) for(int same=0;same<2;++same) {
  int expected=mask==1?2:mask==2?3:mask==3&&same?2:-1;
  CHECK(ICAlbumDetachedGetterChoice(mask,same)==expected);
 }
 for(int e=0;e<2;++e) for(int l=0;l<2;++l)
 for(int r=0;r<2;++r) for(int f=0;f<2;++f) {
  int cover=ICAlbumReplacementNeedsIsolation(e,l,r,f);
  CHECK(!!cover==((!e||l)&&r&&f));
  // Hide ON -> OFF restores the backdrop policy without restoring cover.
  int on=ICAlbumBackdropAllowed(0,l,r,f,1);
  int off=ICAlbumBackdropAllowed(0,l,r,f,0);
  CHECK(!off); CHECK(!!on==(l&&r&&f));
  if(e&&l&&r&&f) CHECK(cover && on && !off);
  if(!r||!f) CHECK(!cover && !on && !off);
 }
 return 0;
}
'''

def execute(policy, side, opt):
    with tempfile.TemporaryDirectory() as d:
        p=Path(d)
        (p/'policy.h').write_text(policy); (p/'side.h').write_text(side)
        (p/'test.c').write_text(HARNESS)
        c=subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(p/'test.c'),'-lm','-o',str(p/'test')],capture_output=True,text=True)
        if c.returncode: raise RuntimeError(c.stderr)
        return subprocess.run([str(p/'test')],capture_output=True,text=True)

class AlbumReplacementTests(unittest.TestCase):
    def test_production_policy_normal_and_optimized_c(self):
        for opt in ('-O0','-O2'):
            with self.subTest(opt=opt):
                p=execute(POLICY,SIDE,opt); self.assertEqual(p.returncode,0,p.stderr)

    def test_destructive_policy_mutations(self):
        cases=[('available == 3 && !sameResult','0'),
               ('return (available & 1) ? 2 : 3','return 2'),
               ('(!expanded || left) && replace && frames','(!expanded || left) && replace'),
               ('(!expanded || left) && replace && frames','replace && frames'),
               ('(!expanded || left) && replace && frames','expanded && left && replace && frames')]
        for old,new in cases:
            with self.subTest(mutation=old):
                changed=POLICY.replace(old,new)
                # Preserve compiler warnings as meaningful: explicitly mark
                # removed condition inputs used for mutation execution only.
                changed=changed.replace('if (!available', '(void)sameResult; if (!available')
                changed=changed.replace('return (!expanded', '(void)frames; (void)left; (void)expanded; return (!expanded')
                changed=changed.replace('return replace && frames;', '(void)expanded; (void)left; return replace && frames;')
                self.assertNotEqual(execute(changed,SIDE,'-O2').returncode,0)

    def test_source_wiring(self):
        wiring(SOURCE)

    def test_destructive_wiring_mutations(self):
        mutations=[('if (![base applySuppression])','if (NO)'),
                   ('else [base restoreOpacity];','else [base applyOpacity:0];'),
                   ('if (![cover applySuppression])','if (NO)'),
                   ('BOOL hideExpandedRoot = transparent && state.expanded && left && !state.side;',
                    'BOOL hideExpandedRoot = transparent;'),
                   ('if (!transparent && isolate && !artworkRoles)','if (NO)'),
                   ('ICAlbumDetachedGetterChoice(available,values[2]==values[3])','ICAlbumDetachedGetterChoice(available,YES)'),
                   ('state.identityOwner!=owner','NO'),
                   ('layer.opacity == self.appliedOpacity','YES')]
        for old,new in mutations:
            with self.subTest(mutation=old), self.assertRaises(ValueError):
                wiring(SOURCE.replace(old,new))

    def test_no_broadened_host_or_package_matching(self):
        match=region(SOURCE,'static UIView *ICADMatch(', '// Slots are observed')
        for text in ('object_getClass(root) != ICADArtworkClass',
                     'object_getClass(root.window) != ICADWindowClass',
                     'for (UIView *child in root.subviews)', 'if (package) {',
                     'if (!package) { ICADDiagnose(ICADDiagMatch,2); return nil; }'):
            self.assertIn(text,match)
        self.assertNotIn('isKindOfClass',match)
        self.assertNotIn('setHidden:',SOURCE)

    def test_bounded_redacted_diagnostics(self):
        diag=region(SOURCE,'static void ICADDiagnose(', 'static BOOL ICADOwnsHiddenArtwork(')
        for text in ('counts[reason] >= 2','total >= 24','NSThread.isMainThread',
                     'reason=%u facts=%u'):
            self.assertIn(text,diag)
        for forbidden in ('%@','%p','UTF8String','contents','requestID','path'):
            self.assertNotIn(forbidden,diag)

if __name__ == '__main__': unittest.main(verbosity=2)
