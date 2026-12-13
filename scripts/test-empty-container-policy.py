#!/usr/bin/env python3
"""Execute production C snapshot policy; source contracts are NOT UIKit execution."""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[1]
C=r'''
#include <stdio.h>
#include <string.h>
#include "Shared/ICEmptyContainerPolicy.h"
#include "Shared/ICWaveformDiagnostics.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"line %d: %s\n",__LINE__,#x); return 1; } } while(0)
static ICEInput plain(void) {
    ICEInput p={0}; p.children=1; p.exactClass=p.nilDelegate=p.nilContents=1;
    p.nilShadowPath=p.nilMask=p.noFilters=p.noBackgroundFilters=p.nilCompositing=1;
    p.opacity=1; p.noAnimationKeys=p.noStyle=p.noActions=1;
    p.anchor[0]=p.anchor[1]=.5;
    for(unsigned i=0;i<16;++i) p.transform[i]=p.sublayerTransform[i]=(i%5==0 ? 1 : 0);
    return p;
}
int main(void) {
    ICEInput good=plain(),p; ICEMasks masks;
    CHECK(ICEAccept(&good,NULL,&masks)); CHECK(masks.checked==ICEAll && masks.passed==ICEAll);
    CHECK(ICEAccept(&good,&good,&masks));
    p=good; p.bounds[3]=p.local[3]=22; CHECK(ICEAccept(&p,NULL,&masks));
    p=good; p.bounds[2]=p.local[2]=22; CHECK(ICEAccept(&p,NULL,&masks));
#define BAD(field,value,bit) do { p=good; p.field=value; CHECK(!ICEAccept(&p,NULL,&masks)); CHECK(!(masks.passed&(bit))); CHECK(!(masks.checked&ICEPresentation)); } while(0)
    BAD(children,0,ICEGeometry); BAD(bounds[2],-1,ICEGeometry); BAD(local[3],-1,ICEGeometry);
    BAD(bounds[0],NAN,ICEGeometry); BAD(local[1],INFINITY,ICEGeometry);
    p=good; p.bounds[2]=p.bounds[3]=1; CHECK(!ICEAccept(&p,NULL,&masks));
    BAD(exactClass,0,ICEExactClass); BAD(nilDelegate,0,ICEDelegate); BAD(nilContents,0,ICEContents);
    BAD(backgroundAlpha,.001,ICEBackground); BAD(backgroundAlpha,NAN,ICEBackground);
    BAD(borderWidth,1,ICEBorder); BAD(borderWidth,NAN,ICEBorder);
    BAD(shadowOpacity,.01,ICEShadow); BAD(nilShadowPath,0,ICEShadow);
    BAD(nilMask,0,ICEMask); BAD(clips,1,ICEMask);
    BAD(noFilters,0,ICEFilters); BAD(noBackgroundFilters,0,ICEFilters); BAD(nilCompositing,0,ICEFilters);
    BAD(position[0],NAN,ICEPlanar); BAD(anchor[1],INFINITY,ICEPlanar);
    BAD(z,1,ICEPlanar); BAD(anchorZ,1,ICEPlanar);
    BAD(opacity,.99,ICERendering); BAD(opaque,1,ICERendering); BAD(rasterize,1,ICERendering); BAD(flipped,1,ICERendering);
    BAD(noAnimationKeys,0,ICEQuiescent); BAD(noStyle,0,ICEQuiescent); BAD(noActions,0,ICEQuiescent);
    BAD(needsDisplay,1,ICEQuiescent); BAD(needsLayout,1,ICEQuiescent);
    for(unsigned i=0;i<16;++i) {
        p=good; p.transform[i]+=.01; CHECK(!ICEAccept(&p,NULL,&masks));
        p=good; p.sublayerTransform[i]=NAN; CHECK(!ICEAccept(&p,NULL,&masks));
    }
    p=good; p.anchor[0]=-2; p.position[1]=1000; CHECK(ICEAccept(&p,NULL,&masks));
    p=good; p.bounds[2]=-0.0; CHECK(ICEAccept(&p,NULL,&masks));
    p=good; p.nilContents=0; CHECK(!ICEAccept(&good,&p,&masks)); CHECK(masks.checked==ICEAll && masks.passed==ICEModelAll);
    p=good; p.position[0]=1; CHECK(!ICEAccept(&good,&p,&masks));
    p=good; p.anchor[0]=.4; CHECK(!ICEAccept(&good,&p,&masks));
    p=good; p.bounds[0]=1; CHECK(!ICEAccept(&good,&p,&masks));
    p=good; p.needsLayout=1; CHECK(ICEAccept(&good,&p,&masks)); /* model owns quiescence */
#define PRESENT_BAD(field,value) do { p=good; p.field=value; CHECK(!ICEAccept(&good,&p,&masks)); CHECK(masks.checked==ICEAll && masks.passed==ICEModelAll); } while(0)
    PRESENT_BAD(children,0); PRESENT_BAD(bounds[2],-1); PRESENT_BAD(local[3],-1);
    PRESENT_BAD(bounds[0],NAN); PRESENT_BAD(local[1],INFINITY);
    PRESENT_BAD(nilContents,0); PRESENT_BAD(backgroundAlpha,.001); PRESENT_BAD(backgroundAlpha,NAN);
    PRESENT_BAD(borderWidth,1); PRESENT_BAD(borderWidth,NAN);
    PRESENT_BAD(shadowOpacity,.01); PRESENT_BAD(nilShadowPath,0);
    PRESENT_BAD(nilMask,0); PRESENT_BAD(clips,1);
    PRESENT_BAD(noFilters,0); PRESENT_BAD(noBackgroundFilters,0); PRESENT_BAD(nilCompositing,0);
    PRESENT_BAD(position[0],NAN); PRESENT_BAD(anchor[1],INFINITY); PRESENT_BAD(z,1); PRESENT_BAD(anchorZ,1);
    PRESENT_BAD(opacity,.99); PRESENT_BAD(opaque,1); PRESENT_BAD(rasterize,1); PRESENT_BAD(flipped,1);
    for(unsigned i=0;i<16;++i) {
        PRESENT_BAD(transform[i], good.transform[i]+.01);
        PRESENT_BAD(sublayerTransform[i], NAN);
    }
    CHECK(ICEMasksValid(0,0) && ICWContainerMasksValid(0,0));
    for(unsigned i=0;i<=ICEAll;++i) {
        CHECK(ICEMasksValid(ICEAll,i)); CHECK(ICWContainerMasksValid(ICEAll,i));
        CHECK(ICEMasksValid(i,i) && ICWContainerMasksValid(i,i));
        if(i) CHECK(!ICEMasksValid(0,i) && !ICWContainerMasksValid(0,i));
    }
    CHECK(!ICWContainerMasksValid(1,2)); CHECK(!ICEMasksValid(ICEAll+1,0));
    CHECK(!ICEMasksValid(NAN,0) && !ICWContainerMasksValid(1,INFINITY));
    CHECK(!ICWContainerMasksValid(1.5,1) && !ICWContainerMasksValid(-1,0));
    CHECK(!ICWScalarValid("subtreeFlags",2048));
    puts("production empty-container policy and paired masks passed"); return 0;
}
'''

class EmptyContainer(unittest.TestCase):
    def test_production_policy_o0_o2(self):
        cc=shutil.which('cc') or shutil.which('gcc')
        self.assertIsNotNone(cc)
        with tempfile.TemporaryDirectory(prefix='ic-empty-') as d:
            src=Path(d)/'check.c'; src.write_text(C)
            for opt in ('-O0','-O2'):
                exe=Path(d)/('check'+opt[2:])
                r=subprocess.run([cc,'-std=c11','-Wall','-Wextra','-Werror','-pedantic',opt,'-I',str(ROOT),str(src),'-lm','-o',str(exe)],capture_output=True,text=True)
                self.assertEqual(r.returncode,0,r.stdout+r.stderr)
                r=subprocess.run([str(exe)],capture_output=True,text=True)
                self.assertEqual(r.returncode,0,r.stdout+r.stderr)
                self.assertIn('passed',r.stdout)

    def test_adapter_is_read_only_bounded_and_no_private_layout_manager(self):
        s=(ROOT/'src/ICEmptyContainer.h').read_text()
        self.assertIn('object_getClass(layer)!=CALayer.class',s)
        for prop in ('masksToBounds','zPosition','anchorPointZ','needsLayout','needsDisplay','animationKeys','sublayerTransform','backgroundFilters','delegate','style','actions'):
            self.assertIn('layer.'+prop,s)
        self.assertEqual(s.count('layer.presentationLayer'),1)
        self.assertNotRegex(s,r'layoutManager|KVC|valueForKey:|displayIfNeeded|layoutIfNeeded|renderInContext:|CATransaction|convertRect:.*toLayer:')
        self.assertLess(s.index('if (!ICEAccept(&model,NULL,masks)) return NO;'),s.index('layer.presentationLayer'))

    def test_adapter_property_polarity_and_transform_mapping(self):
        s=(ROOT/'src/ICEmptyContainer.h').read_text()
        for exact in (
            'ICERectInput(p.bounds,layer.bounds); ICERectInput(p.local,local);',
            'p.nilContents=layer.contents==nil;',
            'p.backgroundAlpha=color ? CGColorGetAlpha(color) : 0;',
            'p.borderWidth=layer.borderWidth;',
            'p.shadowOpacity=layer.shadowOpacity; p.nilShadowPath=layer.shadowPath==nil;',
            'p.nilMask=layer.mask==nil; p.clips=layer.masksToBounds;',
            'p.noFilters=layer.filters.count==0; p.noBackgroundFilters=layer.backgroundFilters.count==0;',
            'p.nilCompositing=layer.compositingFilter==nil;',
            'ICETransformInput(p.transform,layer.transform);',
            'ICETransformInput(p.sublayerTransform,layer.sublayerTransform);',
            'p.position[0]=position.x; p.position[1]=position.y;',
            'p.anchor[0]=anchor.x; p.anchor[1]=anchor.y;',
            'p.z=layer.zPosition; p.anchorZ=layer.anchorPointZ;',
            'p.opacity=layer.opacity; p.opaque=layer.opaque;',
            'p.rasterize=layer.shouldRasterize; p.flipped=layer.geometryFlipped;',
            'model.nilDelegate=layer.delegate==nil;',
            'model.noAnimationKeys=layer.animationKeys.count==0;',
            'model.noStyle=layer.style.count==0; model.noActions=layer.actions.count==0;',
            'model.needsDisplay=layer.needsDisplay; model.needsLayout=layer.needsLayout;',
            'if (object_getClass(layer)!=CALayer.class) return NO;'):
            self.assertIn(exact,s)
        self.assertIn('const double components[16]={t.m11,t.m12,t.m13,t.m14,t.m21,t.m22,t.m23,t.m24,',s)
        self.assertIn('t.m31,t.m32,t.m33,t.m34,t.m41,t.m42,t.m43,t.m44};',s)

    def test_admitted_container_never_skips_descendants(self):
        s=(ROOT/'src/ICExpandedRuntime.m').read_text()
        start=s.index('static BOOL ICXOnlyWaveformSubtree('); end=s.index('static UIView *ICXNoWave(',start)
        f=s[start:end]
        self.assertIn('finite && !positive && layer != wave.layer && children.count',f)
        self.assertIn('sample->containerChecked = 0; sample->containerPassed = 0;',f)
        passed=f[f.index('emptyContainer = ICEEmptyContainer('):]
        self.assertNotIn('continue;',passed)
        self.assertLess(passed.index('depth >= 8 && children.count'),passed.index('for (CALayer *child in children)'))
        self.assertIn('if (depth >= 8 && children.count) { sample->result = ICWLayerDepth; return NO; }',passed)
        self.assertIn('for (CALayer *child in children) [layers addObject:@[child,@(depth+1)]];',passed)
        # Lock the ENTIRE suffix, not a for-loop substring: a conditional prefix
        # can otherwise leave that substring present while skipping descendants.
        # This is deliberately a source contract, NOT UIKit tree execution.
        marker='sample->result = ICWLayerOutside; return NO;'
        expected_tail='''
        }
        if (depth >= 8 && children.count) { sample->result = ICWLayerDepth; return NO; }
        for (CALayer *child in children) [layers addObject:@[child,@(depth+1)]];
    }
    sample->result = layers.count ? ICWLayerBudget : ICWPass;
    return layers.count == 0;
}
'''
        def require_unconditional_tail(source):
            self.assertEqual(source.count(marker),1)
            self.assertEqual(re.sub(r'\s+','',source.split(marker,1)[1]),
                             re.sub(r'\s+','',expected_tail))
        require_unconditional_tail(f)
        enqueue='for (CALayer *child in children) [layers addObject:@[child,@(depth+1)]];'
        mutations={
            'skip-empty-descendants':f.replace(enqueue,'if (!emptyContainer) '+enqueue),
            'conditional-block':f.replace(enqueue,'if (!emptyContainer) { '+enqueue+' }'),
            'skip-child':f.replace(enqueue,'for (CALayer *child in children) if (!emptyContainer) [layers addObject:@[child,@(depth+1)]];'),
            'empty-return':f.replace(enqueue,'if (emptyContainer) return YES; '+enqueue),
            'depth-bypass':f.replace('if (depth >= 8 && children.count)',
                                   'if (!emptyContainer && depth >= 8 && children.count)'),
            'budget-refund':f.replace(enqueue,'if (emptyContainer) --count; '+enqueue),
            'early-continue':f.replace(enqueue,'if (emptyContainer) continue; '+enqueue),
        }
        for label,mutated in mutations.items():
            with self.subTest(mutation=label):
                self.assertNotEqual(mutated,f)
                with self.assertRaises(AssertionError):
                    require_unconditional_tail(mutated)
        self.assertNotIn('return YES',passed)
        self.assertNotRegex(passed,r'--\s*count|count\s*--|count\s*=\s*0')
        for token in ('count++ < 64','count++ < 96','UIControl.class','CGRectInset(wave.bounds,-.5,-.5)','ICWLayerOutside'):
            self.assertIn(token,f)
        self.assertNotRegex(f,r'count\s*=\s*0.*ICEEmptyContainer')

    def test_relay_and_preferences_keep_pair_validated_separately(self):
        for rel in ('src/ICExpandedBridge.m','prefs/ICExpandedListController.m'):
            s=(ROOT/rel).read_text()
            self.assertIn('ICWContainerMasksValid([checked doubleValue],[passed doubleValue])',s)
            self.assertIn('safe[@"subtreeContainerChecked"] = checked; safe[@"subtreeContainerPassed"] = passed;',s)
        s=(ROOT/'src/ICExpandedRuntime.m').read_text()
        self.assertIn('@"diagnosticSchema":@6',s)
        self.assertIn('@"subtreeContainerChecked":@(ICXSubtreeSample.containerChecked)',s)
        self.assertIn('@"subtreeContainerPassed":@(ICXSubtreeSample.containerPassed)',s)
        self.assertIn('[dedupeStatus removeObjectForKey:@"subtreeSampleTimestamp"]',s)

if __name__=='__main__': unittest.main(verbosity=2)
