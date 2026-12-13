/* SPDX-License-Identifier: MIT
 * Snapshot-only empty intermediate-layer policy. No display/bridge permission.
 * Public scalar inputs; unknown state is represented as false, never default-pass.
 */
#ifndef IC_EMPTY_CONTAINER_POLICY_H
#define IC_EMPTY_CONTAINER_POLICY_H
#include <stdint.h>
#include <math.h>
enum { ICEGeometry=1u, ICEExactClass=2u, ICEDelegate=4u, ICEContents=8u,
    ICEBackground=16u, ICEBorder=32u, ICEShadow=64u, ICEMask=128u,
    ICEFilters=256u, ICETransforms=512u, ICEPlanar=1024u, ICERendering=2048u,
    ICEQuiescent=4096u, ICEPresentation=8192u, ICEModelAll=8191u, ICEAll=16383u };
typedef struct {
    double bounds[4], local[4], position[2], anchor[2], z, anchorZ;
    double transform[16], sublayerTransform[16];
    double backgroundAlpha, borderWidth, shadowOpacity, opacity;
    unsigned children, exactClass, nilDelegate, nilContents, nilShadowPath;
    unsigned nilMask, clips, noFilters, noBackgroundFilters, nilCompositing;
    unsigned opaque, rasterize, flipped, noAnimationKeys, noStyle, noActions;
    unsigned needsDisplay, needsLayout;
} ICEInput;
typedef struct { uint16_t checked, passed; } ICEMasks;
static inline int ICEZeroRect(const double r[4]) {
    return isfinite(r[0]) && isfinite(r[1]) && isfinite(r[2]) && isfinite(r[3]) &&
        r[2]>=0 && r[3]>=0 && (r[2]==0 || r[3]==0);
}
static inline int ICEIdentity(const double m[16]) {
    for (unsigned i=0;i<16;++i) if (!isfinite(m[i]) || m[i] != (i%5==0 ? 1.0 : 0.0)) return 0;
    return 1;
}
static inline uint16_t ICEModelPassed(const ICEInput *p) {
    uint16_t pass=0;
    if (p->children && ICEZeroRect(p->bounds) && ICEZeroRect(p->local)) pass|=ICEGeometry;
    if (p->exactClass) pass|=ICEExactClass;
    if (p->nilDelegate) pass|=ICEDelegate;
    if (p->nilContents) pass|=ICEContents;
    if (isfinite(p->backgroundAlpha) && p->backgroundAlpha==0) pass|=ICEBackground;
    if (p->borderWidth==0) pass|=ICEBorder;
    if (p->shadowOpacity==0 && p->nilShadowPath) pass|=ICEShadow;
    if (p->nilMask && !p->clips) pass|=ICEMask;
    if (p->noFilters && p->noBackgroundFilters && p->nilCompositing) pass|=ICEFilters;
    if (ICEIdentity(p->transform) && ICEIdentity(p->sublayerTransform)) pass|=ICETransforms;
    if (isfinite(p->position[0]) && isfinite(p->position[1]) &&
        isfinite(p->anchor[0]) && isfinite(p->anchor[1]) && p->z==0 && p->anchorZ==0) pass|=ICEPlanar;
    if (p->opacity==1 && !p->opaque && !p->rasterize && !p->flipped) pass|=ICERendering;
    if (p->noAnimationKeys && p->noStyle && p->noActions && !p->needsDisplay && !p->needsLayout) pass|=ICEQuiescent;
    return pass;
}
/* Presentation may be unavailable (model-only branch). No mixed-tree conversion.
 * Only geometry/effects are compared; presentation has no layout/delegate role. */
static inline int ICEPresentationMatches(const ICEInput *m,const ICEInput *p) {
    const uint16_t visual=ICEGeometry|ICEContents|ICEBackground|ICEBorder|ICEShadow|
        ICEMask|ICEFilters|ICETransforms|ICEPlanar|ICERendering;
    if ((ICEModelPassed(p)&visual)!=visual) return 0;
    for (unsigned i=0;i<4;++i) if (m->bounds[i]!=p->bounds[i]) return 0;
    for (unsigned i=0;i<2;++i) if (m->position[i]!=p->position[i] || m->anchor[i]!=p->anchor[i]) return 0;
    return m->z==p->z && m->anchorZ==p->anchorZ;
}
static inline int ICEAccept(const ICEInput *model,const ICEInput *presentation,ICEMasks *out) {
    *out=(ICEMasks){ICEModelAll,ICEModelPassed(model)};
    if (out->passed!=ICEModelAll) return 0;
    out->checked|=ICEPresentation;
    if (!presentation || ICEPresentationMatches(model,presentation)) out->passed|=ICEPresentation;
    return out->passed==ICEAll;
}
static inline int ICEMasksValid(double checked,double passed) {
    return isfinite(checked) && isfinite(passed) && checked>=0 && checked<=ICEAll &&
        passed>=0 && passed<=ICEAll && floor(checked)==checked && floor(passed)==passed &&
        (((unsigned)passed & ~(unsigned)checked)==0);
}
#endif
