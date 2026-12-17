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

// Expanded replacement owns its cover, independently of the optional backdrop
// preference. Attach private art before suppressing exact native cover leaves;
// only the separate backdrop predicate may suppress the verified package.
static inline int ICAlbumReplacementNeedsIsolation(int expanded, int left,
                                                   int replace, int frames) {
    return expanded && left && replace && frames;
}
// A parameter-only update may keep installed presentation, never its lease.
// Style enable/shape/scale are deliberately not replacement authority.
static inline int ICAlbumKeepInstalled(int fresh, int enabled, int module,
                                      int replace, int sameHost, int sameAsset,
                                      int frames) {
    return fresh && enabled && module && replace && sameHost && sameAsset && frames;
}
#endif
