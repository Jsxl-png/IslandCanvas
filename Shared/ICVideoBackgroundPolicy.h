/* SPDX-License-Identifier: MIT
 * Pure, conservative video runtime gates shared by production and native tests.
 */
#ifndef IC_VIDEO_BACKGROUND_POLICY_H
#define IC_VIDEO_BACKGROUND_POLICY_H

#include <math.h>

/* Modes: 0 = any verified host, 1 = confirmed playing, 2 = allowlisted app.
 * Triggered modes fail closed on unknown/stale playback or app identity. */
static inline int ICVBMediaPlayingIsFresh(double now, double verified) {
    return isfinite(now) && isfinite(verified) && verified > 0.0 && now >= verified && now - verified <= 7.0;
}
static inline int ICVBShouldParkPlayer(int selected, int activePresentation) {
    return !selected || !activePresentation;
}
static inline int ICVBTriggerAllows(int mode, int mediaFresh, int isPlaying,
                                   int sourceIdentityValidated, int appAllowed) {
    if (mode == 0) return 1;
    if (mode == 1) return mediaFresh && isPlaying;
    if (mode == 2) return mediaFresh && isPlaying && sourceIdentityValidated && appAllowed;
    return 0;
}

/* Compact/expanded are subordinate to mainEnabled; side is independent.
 * Notification backgrounds use the verified short-look controller/request pair.
 * Lock-screen cards keep their own policy and storage scope. */
static inline int ICVBRoleEnabled(int role, int mainEnabled, int compactEnabled,
                                  int expandedEnabled, int sideEnabled,
                                  int notificationEnabled, int lockScreenEnabled) {
    switch (role) {
        case 1: return mainEnabled && compactEnabled;       /* compact */
        case 2: return mainEnabled && expandedEnabled;      /* expanded */
        case 3: return sideEnabled;                         /* side */
        case 4: return mainEnabled && notificationEnabled;  /* notification */
        case 5: return lockScreenEnabled;                   /* lock screen */
        default: return 0;
    }
}
/* A presentation role is not always a material/cache scope. Empty Compact or
 * Expanded overrides use Main's common catalogue/selection, never a Shared UUID
 * transplanted into a child directory. The caller still gates the original role
 * on a verified host. Unknown roles fail closed. Numeric scopes match the public
 * ICVideoBackgroundLibraryScope ABI (1/2/3/4/5). */
static inline int ICVBMaterialScopeForRole(int role, int hasOverride) {
    switch (role) {
        case 1: case 2: return hasOverride ? role : 4;
        case 3: case 4: case 5: return role;
        default: return -1;
    }
}
static inline int ICVBLoopEnabled(int loopEnabled) { return !!loopEnabled; }
#endif
