// SPDX-License-Identifier: MIT
#ifndef IC_RECORDING_PLAYBACK_H
#define IC_RECORDING_PLAYBACK_H
#include <math.h>

// Resolve the recording indicator's effective compact-album clock. The compact
// album independently follows native media speed when albumSyncPlayback is on;
// otherwise it uses its own albumPlaybackSpeed. All three domains are read on
// background queues. Runtime, preview and bounded revalidation share this rule.
static inline double ICRResolvePlaybackSpeed(int syncCompact, int albumSyncPlayback,
                                             double recordingSpeed, double albumPlaybackSpeed,
                                             double compactPlaybackSpeed) {
    double local = isfinite(recordingSpeed) && recordingSpeed >= .25 && recordingSpeed <= 4.0
        ? recordingSpeed : 1.0;
    if (!syncCompact) return local;
    double selected = albumSyncPlayback ? compactPlaybackSpeed : albumPlaybackSpeed;
    return isfinite(selected) && selected >= .25 && selected <= 4.0 ? selected : local;
}
#endif
