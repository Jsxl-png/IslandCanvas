/* SPDX-License-Identifier: MIT
 * Pure production evidence policy. Observations discover candidates only;
 * callers must collect these facts anew from the current UIKit graph.
 */
#ifndef IC_ALBUM_SIDE_POLICY_H
#define IC_ALBUM_SIDE_POLICY_H
#include <math.h>

enum { ICAlbumSideUnknown = -1, ICAlbumSideOrdinary = 0, ICAlbumSideDetached = 1 };
typedef struct {
    int observed, everDetached, currentOwners;
    int slotsValid, exactHost, visibleWindow, trustedController, onScreen;
    int expanded, leadingIsHost, trailingIsHost, detachedIsHost;
    int stableGeneration, reentered;
    double centerX, windowOrigin, windowWidth;
} ICAlbumSideEvidence;

static inline int ICAlbumSideDecide(ICAlbumSideEvidence e) {
    if (!e.observed) return e.everDetached ? ICAlbumSideUnknown : ICAlbumSideOrdinary; /* no side authority */
    if (e.currentOwners != 1 || !e.slotsValid || !e.exactHost ||
        !e.visibleWindow || !e.trustedController || !e.onScreen ||
        !e.stableGeneration || e.reentered) return ICAlbumSideUnknown;
    if (!e.detachedIsHost) {
        // A former detached host may return to main only with current,
        // positive main-slot ownership, not by losing its weak owner.
        return (e.leadingIsHost != e.trailingIsHost) ?
            ICAlbumSideOrdinary : ICAlbumSideUnknown;
    }
    if (e.leadingIsHost || e.trailingIsHost || e.expanded ||
        !isfinite(e.centerX) || !isfinite(e.windowOrigin) ||
        !isfinite(e.windowWidth) || e.windowWidth <= 0 ||
        !isfinite(e.windowOrigin + e.windowWidth) ||
        e.centerX <= e.windowOrigin + e.windowWidth / 2 ||
        e.centerX > e.windowOrigin + e.windowWidth) return ICAlbumSideUnknown;
    return ICAlbumSideDetached;
}
static inline double ICAlbumSideScale(double requested) {
    return isfinite(requested) && requested >= .5 && requested <= 1.5 ? requested : 1.0;
}
static inline int ICAlbumBackdropAllowed(int side, int left, int replace, int frames, int hide) {
    return (side || left) && replace && frames && hide;
}
#endif
