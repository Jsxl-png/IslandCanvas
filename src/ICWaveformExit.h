#pragma once
#include <math.h>

/* No playback lease here: durations are absolute seconds from the loss of a
 * previously displayed compact owner. Repeated layout/events never restart it. */
enum ICExitEvidence { ICExitNone, ICExitStop, ICExitClose };
static inline double ICExitRemaining(double now, double lost, int evidence, int shrinking,
                                     int eligible, int hasOwner, int playback) {
    if (!eligible || hasOwner || !isfinite(now) || !isfinite(lost) || lost <= 0 || now < lost)
        return 0;
    /* Geometry can lead MediaRemote. An unconfirmed stop alone gets only a
     * short bridge to the next layout, not the full dismissal interval. */
    if (!shrinking && (playback || evidence == ICExitNone)) return 0;
    double duration = shrinking || evidence == ICExitClose ? .52 : .14;
    double elapsed = now - lost;
    return elapsed < duration ? duration - elapsed : 0;
}
static inline int ICExitContracting(double before, double after, double oldHeight, double newHeight) {
    if (!isfinite(before) || !isfinite(after) || !isfinite(oldHeight) || !isfinite(newHeight) ||
        before < 72 || before > 300 || oldHeight < 20 || oldHeight > 64 ||
        after <= 0 || after > before + 1 || newHeight <= 0 || newHeight > oldHeight + 1) return 0;
    return (before - after >= 4 || oldHeight - newHeight >= 3);
}
