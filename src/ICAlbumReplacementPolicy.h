/* SPDX-License-Identifier: MIT
 * Album-only decisions. UIKit identity/owner/lease checks remain mandatory
 * at callers; neither helper discovers or authorizes a host.
 */
#ifndef IC_ALBUM_REPLACEMENT_POLICY_H
#define IC_ALBUM_REPLACEMENT_POLICY_H
#include <math.h>

// Geometry only, never host authority. Match the existing exact-cover square
// tolerance; callers still own identity, mode, lease and setting checks.
static inline double ICAlbumCircleRadius(double width, double height) {
    return isfinite(width) && isfinite(height) && width > 0 && height > 0 &&
        fabs(width-height) < .5 ? fmin(width,height)/2 : 0;
}

// Bits: 1=detachedMinimalView, 2=minimalView. If both exist, their current
// results must agree (including nil). Never pick a winner on conflict.
static inline int ICAlbumDetachedGetterChoice(unsigned available, int sameResult) {
    if (!available || (available & ~3u) || (available == 3 && !sameResult)) return -1;
    return (available & 1) ? 2 : 3;
}

// Every authorized replacement owns its pixels, independently of optional
// backdrop hiding. Compact and detached use the SAME installed album frames.
// Expanded replacement is still restricted to the verified left cover.
static inline int ICAlbumReplacementNeedsIsolation(int expanded, int left,
                                                   int replace, int frames) {
    return (!expanded || left) && replace && frames;
}
// A parameter-only update may keep installed presentation, never its lease.
// Style enable/shape/scale are deliberately not replacement authority.
static inline int ICAlbumKeepInstalled(int fresh, int enabled, int module,
                                      int replace, int sameHost, int sameAsset,
                                      int frames) {
    return fresh && enabled && module && replace && sameHost && sameAsset && frames;
}
/* Native shape policy only: never discovers/authorizes a UIKit host. Call only
 * AFTER the existing exact root/package, slot-owner and presentation checks.
 * Replacement/material availability is intentionally not an input.
 */
static inline int ICAlbumNativeCircleAllowed(int fresh, int enabled, int module,
                                             int expanded, int left, int side,
                                             int circle) {
    return fresh && enabled && module && expanded && left && !side && circle;
}

/* A true circle inscribed in an exact cover rectangle, in the target layer's
 * LOCAL coordinates (including bounds.origin). This does not select a target:
 * never feed an accessory/control/unknown wrapper rectangle as cover evidence.
 * Unlike cornerRadius=min(w,h)/2 on a rectangle, the resulting square ellipse
 * is a circle, not a capsule. UIKit must own/compare-restore its mask separately.
 */
typedef struct {
    double x, y, diameter;
    int valid;
} ICAlbumNativeCircleGeometry;
static inline ICAlbumNativeCircleGeometry ICAlbumNativeCircleBounds(
        double x, double y, double width, double height) {
    ICAlbumNativeCircleGeometry none = {0, 0, 0, 0};
    if (!isfinite(x) || !isfinite(y) || !isfinite(width) || !isfinite(height) ||
        width <= 0 || height <= 0) return none;
    double right = x + width, bottom = y + height;
    if (!isfinite(right) || !isfinite(bottom) || right <= x || bottom <= y) return none;
    double diameter = fmin(width, height);
    ICAlbumNativeCircleGeometry geometry = {
        x + (width - diameter) / 2, y + (height - diameter) / 2, diameter, 1
    };
    return geometry;
}
#endif
