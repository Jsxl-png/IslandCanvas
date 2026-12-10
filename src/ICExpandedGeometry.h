/* SPDX-License-Identifier: MIT
 * Expanded-only numeric bounds. These do not identify music by themselves.
 * Compact selection and its existing limits remain in Tweak.m, unchanged.
 */
#ifndef IC_EXPANDED_GEOMETRY_H
#define IC_EXPANDED_GEOMETRY_H
#include <math.h>
static inline int ICExpandedBounds(double w, double h) {
    return isfinite(w) && isfinite(h) && w >= 300 && w <= 600 && h >= 65 && h <= 320;
}
static inline int ICExpandedWaveformRect(double w, double h, double x, double y,
                                        double rw, double rh) {
    return ICExpandedBounds(w, h) && isfinite(x) && isfinite(y) &&
        isfinite(rw) && isfinite(rh) && rw >= 8 && rh >= 8 && rw <= 96 && rh <= 64 &&
        x >= w * .5 && y >= 0 && x + rw <= w && y + rh <= h;
}
#endif
