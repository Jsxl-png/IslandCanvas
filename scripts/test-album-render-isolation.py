#!/usr/bin/env python3
"""Production mask/opacity method-body host fixture + source contracts.
Property syntax is translated to a tiny C++ layer double; NOT UIKit rendering.
"""
from pathlib import Path
import re, shutil, subprocess, tempfile, unittest
R=Path(__file__).resolve().parents[1]
S=(R/'src/ICAlbumDecorations.m').read_text()

def part(s,a,b):
    if a not in s or b not in s.split(a,1)[1]: raise ValueError(a)
    return s.split(a,1)[1].split(b,1)[0]

def method(s,name):
    m=re.search(r'- \((?:void|BOOL)\)'+name+r'(?:\:\(float\)opacity)? \{',s)
    if not m: raise ValueError(name)
    start=m.end(); depth=1
    for end in range(start,len(s)):
        if s[end]=='{': depth+=1
        if s[end]=='}': depth-=1
        if not depth: return s[start:end]
    raise ValueError('unbalanced '+name)

def translate(body):
    body=body.replace('[self restoreSuppression]','restoreSuppression()')
    body=body.replace('[self restoreHeartbeat]','restoreHeartbeat()')
    body=body.replace('[self applyOpacity:0]','applyOpacity(0)')
    body=body.replace('[CALayer layer]','new CALayer{}')
    body=body.replace('UIColor.clearColor.CGColor','0')
    body=body.replace('objc_getAssociatedObject(layer, &ICADLayerKey)','layer->owner')
    body=body.replace('self.','this->').replace(' != self',' != this').replace(' == self',' == this')
    for field in ('mask','opacity','cornerRadius','masksToBounds','name','backgroundColor'):
        body=body.replace('.'+field,'->'+field)
    return body

def fixture(s):
    methods=[]
    for name in ('restoreShape','restoreSuppression','applySuppression','restoreOpacity','applyOpacity'):
        signature='bool applySuppression()' if name=='applySuppression' else ('void applyOpacity(float opacity)' if name=='applyOpacity' else 'void '+name+'()')
        methods.append(signature+' {'+translate(method(s,name))+'}\n')
    return r'''
#include <cstdio>
#include <cmath>
#define nil nullptr
#define YES true
#define NO false
using BOOL=bool;
struct CALayer { void *owner=nullptr; CALayer *mask=nullptr; float opacity=1; double cornerRadius=0; bool masksToBounds=false; int name=0,backgroundColor=0; };
static const int ICADSuppressionKey=1;
struct Snapshot {
 CALayer *layer=nullptr,*originalSuppressionMask=nullptr,*suppressionMask=nullptr,*originalShapeMask=nullptr,*shapeMask=nullptr;
 bool hasOpacity=false,hasSuppressionMask=false,hasShapeMask=false,hasRadius=false,hasMasks=false;
 float originalOpacity=0,appliedOpacity=0; double originalRadius=0,appliedRadius=0; bool originalMasks=false,appliedMasks=false;
 void restoreHeartbeat() {}
'''+''.join(methods)+r'''
};
#define CHECK(x) do{if(!(x)){std::fprintf(stderr,"line=%d\n",__LINE__);return 1;}}while(0)
int main(){
 for(int i=1;i<=2000;++i){
  CALayer native,oldMask,newMask,shape; Snapshot a; a.layer=&native; native.owner=&a;
  native.mask=&oldMask; native.opacity=i/2001.f;
  float baseline=native.opacity;
  CHECK(a.applySuppression());CHECK(native.mask==a.suppressionMask);CHECK(native.opacity==0);
  CHECK(a.applySuppression());CHECK(a.originalSuppressionMask==&oldMask);CHECK(a.originalOpacity==baseline);
  a.restoreOpacity();CHECK(native.mask==&oldMask);CHECK(native.opacity==baseline);
  CHECK(!a.hasOpacity&&!a.hasSuppressionMask);
  CHECK(a.applySuppression());native.mask=&newMask;native.opacity=.37f;
  a.restoreOpacity();CHECK(native.mask==&newMask);CHECK(native.opacity==.37f);
  CHECK(a.applySuppression());native.opacity=.41f;CHECK(a.applySuppression());
  a.restoreOpacity();CHECK(native.opacity==.41f);CHECK(native.mask==&newMask);
  // Native-circle intersection restoration executes the actual method body.
  shape.mask=&oldMask;native.mask=&shape;a.shapeMask=&shape;a.originalShapeMask=&oldMask;a.hasShapeMask=true;
  a.restoreShape();CHECK(shape.mask==nullptr);CHECK(native.mask==&oldMask);CHECK(!a.hasShapeMask);
  shape.mask=&oldMask;native.mask=&newMask;a.shapeMask=&shape;a.originalShapeMask=&oldMask;a.hasShapeMask=true;
  a.restoreShape();CHECK(shape.mask==nullptr);CHECK(native.mask==&newMask);
  // Existing native shape/radius overwritten while active must not roll back.
  a.hasRadius=a.hasMasks=true;a.originalRadius=2;a.appliedRadius=10;native.cornerRadius=12;
  a.originalMasks=false;a.appliedMasks=true;native.masksToBounds=false;
  a.restoreShape();CHECK(native.cornerRadius==12);CHECK(!native.masksToBounds);
  native.mask=&newMask;native.opacity=.5f;native.owner=nullptr;
  a.hasSuppressionMask=true;a.originalSuppressionMask=&oldMask;
  a.restoreSuppression();CHECK(native.mask==&newMask);CHECK(!a.applySuppression());
 }
 return 0;
}
'''

def execute(source,opt):
    with tempfile.TemporaryDirectory() as d:
        p=Path(d);(p/'fixture.cpp').write_text(fixture(source))
        compiler=shutil.which('clang++-16') or shutil.which('c++')
        if not compiler: raise RuntimeError('C++ compiler required')
        c=subprocess.run([compiler,'-std=c++17','-Wall','-Wextra','-Werror',opt,str(p/'fixture.cpp'),'-o',str(p/'fixture')],capture_output=True,text=True)
        if c.returncode: raise RuntimeError(c.stderr)
        return subprocess.run([str(p/'fixture')],capture_output=True,text=True)

def wiring(s):
    def need(ok,msg):
        if not ok: raise ValueError(msg)
    apply=part(s,'static void ICADApply(', 'static void ICADRefresh(void) {')
    native=part(s,'static BOOL ICADApplyNativeCircle(', 'static void ICADDecorateLayer(')
    prep=part(s,'static void ICADPrepareNativeLayout(', 'static BOOL ICADKeepNativeUpdate(')
    after=part(s,'static void ICADAfter(', 'static void ICADLayout(')
    geo=part(s,'static void ICADGeometry(', 'static BOOL ICADUsableFrames(')
    for token in ('ICAlbumNativeCircleBounds(cover.origin.x,','mask.bounds=layer.bounds;',
                  'mask.mask=snapshot.originalShapeMask;', 'if (layer.mask!=mask) layer.mask=nil;',
                  'layer.mask=mask;', 'if (!enabled) { [snapshot restoreShape]; return YES; }'):
        need(token in native,token)
    need('ICADFrames' not in native and 'Replacement' not in native,'native shape independent of material')
    for token in ('ICAlbumNativeCircleAllowed(ICADFresh()',
                  'state.expanded,left,state.side,[ICADConfiguration[@"albumExpandedCircle"] boolValue]',
                  'BOOL compactCircle=!state.expanded && [ICADConfiguration[@"albumEnabled"] boolValue]',
                  '[ICADConfiguration[@"albumCircle"] boolValue]',
                  'BOOL hideExpandedRoot = transparent && state.expanded && left && !state.side;',
                  'if (isolate) [outer restoreShape];',
                  'ICADApplyNativeCircle(state,root,package,expandedCircle || compactCircle)'):
        need(token in apply,token)
    need(prep.index('if (snapshot.layer == state.clearArt) continue;')<prep.index('layer.contents = snapshot.originalContents;'),'never clear our art for native model reads')
    need('!ICADAnyFrames()' not in after,'native no-frames handoff reconciles')
    expanded=part(geo,'if (state.expanded) {','    if (![config[@"albumEnabled"]')
    need(expanded.index('[outerGeometry restoreGeometry]')<expanded.index('if (scale == 1'),'restore root clipping before default-geometry early return')
    own=part(s,'static BOOL ICADOwnsHiddenArtwork(', 'static UIView *ICADMatch(')
    for t in ('ICADFresh()', 'state.presentedAsset==ICADExpandedAsset',
              'state.identityHost==root.superview', 'state.identityWindow==root.window',
              'snapshot.hasSuppressionMask && root.layer.mask==snapshot.suppressionMask',
              'state.expanded && state.left && !state.side'):
        need(t in own,t)

class RenderIsolationTests(unittest.TestCase):
    def test_production_method_bodies_host_fixture_O0_O2(self):
        for opt in ('-O0','-O2'):
            with self.subTest(opt=opt):
                p=execute(S,opt);self.assertEqual(p.returncode,0,p.stderr)
    def test_restore_mutations_fail_behavior(self):
        for a,b in [('layer.opacity == self.appliedOpacity','YES'),
                    ('self.hasSuppressionMask && layer.mask == self.suppressionMask','self.hasSuppressionMask'),
                    ('self.hasShapeMask && layer.mask == self.shapeMask','self.hasShapeMask')]:
            with self.subTest(mutation=a):
                self.assertIn(a,S)
                p=execute(S.replace(a,b),'-O2');self.assertNotEqual(p.returncode,0)
    def test_runtime_wiring(self):wiring(S)
    def test_runtime_guard_mutations_rejected(self):
        for a,b in [('if (snapshot.layer == state.clearArt) continue;',''),
                    ('[outerGeometry restoreGeometry]','[outerGeometry restoreOpacity]'),
                    ('expandedCircle || compactCircle','expandedCircle'),
                    ('mask.mask=snapshot.originalShapeMask;','mask.mask=nil;'),
                    ('snapshot.hasSuppressionMask && root.layer.mask==snapshot.suppressionMask','YES'),
                    ('state.expanded,left,state.side,[ICADConfiguration[@"albumExpandedCircle"] boolValue]',
                     'YES,YES,NO,YES')]:
            with self.subTest(mutation=a),self.assertRaises(ValueError):wiring(S.replace(a,b))

if __name__=='__main__':unittest.main(verbosity=2)
