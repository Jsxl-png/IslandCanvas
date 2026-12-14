// SPDX-License-Identifier: MIT
#pragma once
#include <math.h>

// The input is the *untransformed artwork package*, not the whole island.
// Its parent often has exactly the same bounds. Do not fit to half that parent.
typedef struct { double scale, dx, dy; } ICAlbumPlacement;
static inline ICAlbumPlacement ICExpandedAlbumPlacement(double width, double height,
    double islandWidth, double islandHeight, double scale, double xPercent, double yPercent) {
    ICAlbumPlacement identity = {1, 0, 0};
    if (!isfinite(width) || !isfinite(height) || width <= 0 || height <= 0 ||
        !isfinite(islandWidth) || !isfinite(islandHeight) || islandWidth <= 0 || islandHeight <= 0 ||
        !isfinite(scale) || scale < .5 || scale > 5.0 ||
        !isfinite(xPercent) || !isfinite(yPercent) || fabs(xPercent) > 5 || fabs(yPercent) > 5)
        return identity;
    ICAlbumPlacement result = {scale, islandWidth * xPercent / 100., islandHeight * yPercent / 100.};
    return result;
}
