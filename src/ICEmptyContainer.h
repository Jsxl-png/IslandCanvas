/* SPDX-License-Identifier: MIT
 * Public, read-only snapshot adapter for ICE policy. Called only on main thread
 * for a visible non-root empty non-leaf candidate, not for ordinary layers.
 */
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "../Shared/ICEmptyContainerPolicy.h"
static inline void ICERectInput(double values[4],CGRect rect) {
    values[0]=rect.origin.x; values[1]=rect.origin.y;
    values[2]=rect.size.width; values[3]=rect.size.height;
}
static inline void ICETransformInput(double values[16],CATransform3D t) {
    const double components[16]={t.m11,t.m12,t.m13,t.m14,t.m21,t.m22,t.m23,t.m24,
        t.m31,t.m32,t.m33,t.m34,t.m41,t.m42,t.m43,t.m44};
    for (unsigned i=0;i<16;++i) values[i]=components[i];
}
static inline ICEInput ICEVisualSnapshot(CALayer *layer,CGRect local,NSUInteger children) {
    ICEInput p={0};
    ICERectInput(p.bounds,layer.bounds); ICERectInput(p.local,local);
    p.children=children>0;
    p.nilContents=layer.contents==nil;
    CGColorRef color=layer.backgroundColor;
    p.backgroundAlpha=color ? CGColorGetAlpha(color) : 0;
    p.borderWidth=layer.borderWidth;
    p.shadowOpacity=layer.shadowOpacity; p.nilShadowPath=layer.shadowPath==nil;
    p.nilMask=layer.mask==nil; p.clips=layer.masksToBounds;
    p.noFilters=layer.filters.count==0; p.noBackgroundFilters=layer.backgroundFilters.count==0;
    p.nilCompositing=layer.compositingFilter==nil;
    ICETransformInput(p.transform,layer.transform);
    ICETransformInput(p.sublayerTransform,layer.sublayerTransform);
    CGPoint position=layer.position,anchor=layer.anchorPoint;
    p.position[0]=position.x; p.position[1]=position.y;
    p.anchor[0]=anchor.x; p.anchor[1]=anchor.y;
    p.z=layer.zPosition; p.anchorZ=layer.anchorPointZ;
    p.opacity=layer.opacity; p.opaque=layer.opaque;
    p.rasterize=layer.shouldRasterize; p.flipped=layer.geometryFlipped;
    return p;
}
static inline BOOL ICEEmptyContainer(CALayer *layer,CGRect local,NSArray *children,ICEMasks *masks) {
    *masks=(ICEMasks){ICEExactClass,0};
    if (object_getClass(layer)!=CALayer.class) return NO;
    ICEInput model=ICEVisualSnapshot(layer,local,children.count);
    model.exactClass=1; model.nilDelegate=layer.delegate==nil;
    model.noAnimationKeys=layer.animationKeys.count==0;
    model.noStyle=layer.style.count==0; model.noActions=layer.actions.count==0;
    model.needsDisplay=layer.needsDisplay; model.needsLayout=layer.needsLayout;
    /* All model categories are observed before presentation is requested. */
    if (!ICEAccept(&model,NULL,masks)) return NO;
    masks->checked&=ICEModelAll; masks->passed&=ICEModelAll;
    CALayer *presentation=layer.presentationLayer;
    if (!presentation) return ICEAccept(&model,NULL,masks);
    /* No convertRect: between model and presentation trees; no recursion. */
    ICEInput visible=ICEVisualSnapshot(presentation,local,children.count);
    return ICEAccept(&model,&visible,masks);
}
