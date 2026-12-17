#!/usr/bin/env python3
"""Beta22 parameter-refresh continuity: production C and source contracts only.
No UIKit/IPC/device simulation and no assertion disabled by python -O.
"""
from pathlib import Path
import subprocess
import tempfile
import unittest

R=Path(__file__).resolve().parents[1]
S=(R/'src/ICAlbumDecorations.m').read_text()
H=(R/'src/ICAlbumReplacementPolicy.h').read_text()

def region(s,a,b): return s.split(a,1)[1].split(b,1)[0]

def wiring(s):
    def need(ok,why):
        if not ok: raise ValueError(why)
    keep=region(s,'static BOOL ICADKeepNativeUpdate(', 'static ICADState *ICADBefore(')
    for t in ('ICADResolvePresentation(root,package,&left,&side,&owner)',
              'state.identityHost==root.superview', 'state.identityPackage==package',
              'state.identityOwner==owner','state.identityWindow==root.window',
              'state.expanded==(mode==1)', 'state.side==side', 'state.left==left',
              'asset && asset==state.presentedAsset','ICADFresh()', 'ICAlbumKeepInstalled(',
              '@"albumModuleEnabled"','@"albumExpandedEnabled"',
              '@"albumReplacementEnabled"','@"albumExpandedReplacementEnabled"'):
        need(t in keep,t)
    for forbidden in ('albumEnabled','ICADHistoryReset','ICADHistoryAdmit','ICADArmLease',
                      'ICADConfiguration =','ICADFrames ='):
        need(forbidden not in keep,forbidden)
    before=region(s,'static ICADState *ICADBefore(', 'static void ICADAfter(')
    need('if (structural && ICADKeepNativeUpdate(state,object)) {' in before,'structural continuity must be authorized')
    keepbranch=region(before,'if (structural && ICADKeepNativeUpdate(state,object)) {','        [state restore];')
    need('ICADPrepareNativeLayout(state)' in keepbranch,'native baseline before original')
    need('return state;' in keepbranch,'no eager restore')
    need('ICADOwnedLayers.allObjects' in before,'unsafe structural fallback registry restore')
    apply=region(s,'static void ICADApply(', 'static void ICADRefresh(void) {')
    need('state.presentedAsset=state.expanded ? ICADExpandedAsset : ICADAsset' in apply,'bound asset')
    after=region(s,'static void ICADAfter(', 'static void ICADLayout(')
    need('ICADApply(state)' in after,'post-native revalidation')
    ack=region(s,'static BOOL ICADAcknowledgedKeepsAssets(', 'static void ICADRead(void) {')
    for t in ('![next[@"enabled"] boolValue]','[previous[modules[i]] boolValue]',
              '![next[modules[i]] boolValue]', '![next[replacements[i]] boolValue]',
              '[compact.identifier isEqual:next[@"albumSelectedID"]]',
              '[compact.material isEqualToData:envelope[@"material"]]',
              '[expanded.identifier isEqual:next[@"albumExpandedSelectedID"]]',
              '[expanded.material isEqualToData:envelope[@"expandedMaterial"]]'):
        need(t in ack,t)
    need('albumEnabled' not in ack,'style-only switch is not replacement/module off')
    read=region(s,'static void ICADRead(void) {','static void ICADChanged(void)')
    for t in ('NSDictionary *installedConfiguration=ICADConfiguration',
              'ICDecorationAsset *installedCompact=ICADAsset, *installedExpanded=ICADExpandedAsset',
              'BOOL compatible=ICADAcknowledgedKeepsAssets(installedConfiguration',
              'if (!enabled || !compatible) dispatch_async(dispatch_get_main_queue()',
              'ICADTicket(generation, ICADGeneration','ICADWaitAllowed(awaiting,',
              'ICADHistoryAdmit(&ICADHistory'):
        need(t in read,t)
    need(read.index('dispatch_async(ICADQueue')<read.index('ICADAcknowledgedKeepsAssets('), 'compare bytes in background')
    need(read.index('if (!enabled || !compatible)')<read.index('asset = ICDecorationPrepareAsset('),'retire before decode')
    change=region(s,'static void ICADChanged(void) {','static void ICADStart(void)')
    for forbidden in ('ICADRevoke()', 'ICADHistoryReset(', 'ICADArmLease(', 'ICADFrames ='):
        need(forbidden not in change,'notification grants/revokes no new authority')

HARNESS=r'''
#include <stdio.h>
#include "policy.h"
#define CHECK(x) do { if(!(x)) { fprintf(stderr,"line=%d mask=%d\n",__LINE__,mask); return 1; } } while(0)
int main(void) {
 for(int mask=0;mask<128;++mask) {
  int b[7];for(int i=0;i<7;++i)b[i]=!!(mask&(1<<i));
  CHECK(!!ICAlbumKeepInstalled(b[0],b[1],b[2],b[3],b[4],b[5],b[6])==(mask==127));
  // Any style enable/shape/scale value is deliberately not an authority input.
  for(int style=0;style<2;++style) {
   (void)style;
   CHECK(ICAlbumKeepInstalled(1,1,1,1,1,1,1));
  }
 }
 return 0;
}
'''

def execute(header,opt):
    with tempfile.TemporaryDirectory() as d:
        p=Path(d);(p/'policy.h').write_text(header);(p/'test.c').write_text(HARNESS)
        c=subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(p/'test.c'),'-o',str(p/'test')],capture_output=True,text=True)
        if c.returncode: raise RuntimeError(c.stderr)
        return subprocess.run([str(p/'test')],capture_output=True,text=True)

class StyleContinuity(unittest.TestCase):
    def test_production_c_all_authority_combinations(self):
        for opt in ('-O0','-O2'):
            with self.subTest(opt=opt):
                p=execute(H,opt);self.assertEqual(p.returncode,0,p.stderr)

    def test_expired_lease_and_identity_mutations_are_rejected(self):
        for token in ('fresh','enabled','module','replace','sameHost','sameAsset','frames'):
            expression='fresh && enabled && module && replace && sameHost && sameAsset && frames'
            # Mutate only the production keep-installed body, not a different
            # helper that also begins with `return fresh`.
            changed=H.replace('return '+expression+';',
                '(void)'+token+'; return '+expression.replace(token,'1')+';')
            with self.subTest(mutation=token):
                self.assertNotEqual(execute(changed,'-O2').returncode,0)

    def test_wiring(self): wiring(S)

    def test_destructive_wiring_negatives(self):
        cases=[('state.identityWindow==root.window','YES'),
               ('asset && asset==state.presentedAsset','YES'),
               ('structural && ICADKeepNativeUpdate(state,object)','structural'),
               ('[compact.material isEqualToData:envelope[@"material"]]','YES'),
               ('[expanded.identifier isEqual:next[@"albumExpandedSelectedID"]]','YES'),
               ('if (!enabled || !compatible)','if (!enabled)'),
               ('![next[modules[i]] boolValue]','NO'),
               ('![next[replacements[i]] boolValue]','NO')]
        for old,new in cases:
            with self.subTest(mutation=old),self.assertRaises(ValueError): wiring(S.replace(old,new))

if __name__=='__main__':unittest.main(verbosity=2)
