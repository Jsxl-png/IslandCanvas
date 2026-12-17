#!/usr/bin/env python3
"""Expanded-circle production geometry and source/mutation contracts.
No UIKit/CALayer/device integration is executed by these host tests.
"""
from pathlib import Path
import shutil,subprocess,tempfile,unittest
R=Path(__file__).resolve().parents[1]
S=(R/'src/ICAlbumDecorations.m').read_text();H=(R/'src/ICAlbumReplacementPolicy.h').read_text()
def part(s,a,b):return s.split(a,1)[1].split(b,1)[0]
def wiring(s):
    def need(ok,msg):
        if not ok:raise ValueError(msg)
    shape=part(s,'static void ICADApplyCircle(', 'static void ICADDecorateLayer(')
    for t in ('objc_getAssociatedObject(layer,&ICADLayerKey) != snapshot',
              'ICAlbumCircleRadius(layer.bounds.size.width,layer.bounds.size.height)',
              'if (radius <= 0) { [snapshot restoreShape]; return; }',
              'layer.cornerRadius != snapshot.appliedRadius','snapshot.originalRadius = layer.cornerRadius',
              'layer.masksToBounds != snapshot.appliedMasks','snapshot.originalMasks = layer.masksToBounds',
              'snapshot.hasRadius = snapshot.hasMasks = YES', 'snapshot.appliedRadius = radius',
              'snapshot.appliedMasks = YES'):
        need(t in shape,t)
    decorate=part(s,'static void ICADDecorateLayer(', 'static void ICADApply(')
    start=decorate.index('if (role != 2 && role != -2) return;')
    end=decorate.index('ICDecorationFrames *frames',start)
    leaf=decorate[start:end]
    need('if (state.expanded) ICADApplyCircle(snapshot,' in leaf,'clip actual expanded leaf')
    need('[config[@"albumExpandedEnabled"] boolValue]' in leaf,'module gate')
    need('[config[@"albumExpandedCircle"] boolValue]' in leaf,'circle gate')
    need('else [snapshot restoreShape];' in leaf,'compact behavior')
    need(end<decorate.index('if (!replace || !frames)'), 'native cover must clip without custom material')
    apply=part(s,'static void ICADApply(', 'static void ICADRefresh(void) {')
    custom=part(apply,'if (!ICADPlaceArt(state,root,package,hideExpandedRoot,art))', 'if (hideExpandedRoot) {')
    need('ICADApplyCircle(ICADOwn(state,art),shapeEnabled && [ICADConfiguration[circleKey] boolValue]);' in custom,'clip displayed custom art')
    need(custom.index('ICADDecorateLayer(state,art,2);')<custom.index('ICADApplyCircle('),'clip after geometry/contents')
    need('art.cornerRadius =' not in custom and 'art.masksToBounds =' not in custom,'no unowned shape writes')
    restore=part(s,'- (void)restoreShape {','- (void)restoreRotation {')
    for t in ('objc_getAssociatedObject(layer, &ICADLayerKey) != self',
              'layer.cornerRadius == self.appliedRadius','layer.masksToBounds == self.appliedMasks',
              'self.hasRadius = self.hasMasks = self.hasShapeMask = NO',
              'layer.mask == self.shapeMask', 'if (ownsMask) layer.mask = self.originalShapeMask'):
        need(t in restore,t)
C=r'''
#include <math.h>
#include <stdio.h>
#include "policy.h"
#define CHECK(x) do { if(!(x)) { fprintf(stderr,"line %d\n",__LINE__); return 1; } } while(0)
int main(void) {
 for(int i=1;i<=10000;++i) {
  // Binary-exact sizes keep the strict .5 boundary free of decimal rounding.
  double d=i/8.;CHECK(ICAlbumCircleRadius(d,d)==d/2);
  CHECK(ICAlbumCircleRadius(d,d+.25)==d/2);
  CHECK(ICAlbumCircleRadius(d+.25,d)==d/2);
  CHECK(ICAlbumCircleRadius(d,d+.5)==0);
 }
 const double bad[]={NAN,INFINITY,-INFINITY,-1,0};
 for(unsigned i=0;i<sizeof bad/sizeof bad[0];++i) {
  CHECK(ICAlbumCircleRadius(bad[i],20)==0);CHECK(ICAlbumCircleRadius(20,bad[i])==0);
 }
 CHECK(ICAlbumCircleRadius(64,64)==32);CHECK(ICAlbumCircleRadius(120,120)==60);
 CHECK(ICAlbumCircleRadius(10,20)==0);
 return 0;
}
'''
def execute(header,opt):
    with tempfile.TemporaryDirectory() as d:
        p=Path(d);(p/'policy.h').write_text(header);(p/'check.c').write_text(C)
        compiler=shutil.which('cc') or shutil.which('clang-16')
        if not compiler:raise RuntimeError('C compiler required')
        c=subprocess.run([compiler,'-std=c11','-Wall','-Wextra','-Werror',opt,str(p/'check.c'),'-lm','-o',str(p/'check')],capture_output=True,text=True)
        if c.returncode:raise RuntimeError(c.stderr)
        return subprocess.run([str(p/'check')],capture_output=True,text=True).returncode
class CircleTests(unittest.TestCase):
    def test_production_geometry_O0_O2(self):
        for opt in ('-O0','-O2'):self.assertEqual(execute(H,opt),0)
    def test_geometry_mutations_are_rejected(self):
        for a,b in [('fmin(width,height)/2','fmin(width,height)/4'),('fabs(width-height) < .5','fabs(width-height) <= .5')]:
            self.assertIn(a,H);self.assertNotEqual(execute(H.replace(a,b),'-O0'),0)
    def test_source_wiring_and_compare_restore(self):wiring(S)
    def test_source_mutations_are_rejected(self):
        for a,b in [('if (state.expanded) ICADApplyCircle(snapshot,','if (NO) ICADApplyCircle(snapshot,'),
                    ('ICADApplyCircle(ICADOwn(state,art),shapeEnabled','ICADApplyCircle(ICADOwn(state,art),NO'),
                    ('if (radius <= 0) { [snapshot restoreShape]; return; }','if (radius <= 0) return;'),
                    ('snapshot.originalRadius = layer.cornerRadius','snapshot.originalRadius = 0')]:
            self.assertIn(a,S)
            with self.assertRaises(ValueError):wiring(S.replace(a,b))
if __name__=='__main__':unittest.main()
