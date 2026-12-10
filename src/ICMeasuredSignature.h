/* Independently implemented, MIT. Measured static compatibility signature.
 * This is not identity proof; caller must also verify NowPlaying ownership,
 * direct provided-container parentage, right-side geometry and subtree safety. */
#ifndef IC_MEASURED_SIGNATURE_H
#define IC_MEASURED_SIGNATURE_H
#include <math.h>
static inline int ICMeasuredWaveformSize(double width, double height) {
    return isfinite(width) && isfinite(height) && fabs(height - 22.0) <= .01 &&
        (fabs(width - 2.0) <= .01 || fabs(width - 22.0) <= .01);
}
#endif
