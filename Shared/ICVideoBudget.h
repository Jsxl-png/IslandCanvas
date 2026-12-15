// SPDX-License-Identifier: MIT
#pragma once
#include <math.h>
// Pure layout/power policy. Values are in points and seconds, not screen pixels.
static inline int ICVBPowerMode(int displayOff, int locked, int hideLocked, int lowPower, int thermal) {
    if (displayOff || (locked && hideLocked) || thermal >= 3) return 0;
    return (lowPower || thermal >= 2) ? 1 : 2; // poster / animation
}
static inline int ICVBIsSidePair(double mainX, double mainY, double mainW, double mainH,
                                 double sideX, double sideY, double sideW, double sideH) {
    double gap = fmax(sideX - mainX - mainW, mainX - sideX - sideW);
    return mainW >= 60 && mainH >= 18 && mainH <= 64 && sideW >= 20 && sideW < 60 &&
        sideH >= 20 && sideH <= 58 && fabs(sideW - sideH) <= 10 &&
        gap >= -1 && gap <= 26 && fabs(mainY+.5*mainH-sideY-.5*sideH) <= 8;
}
static inline int ICVBUseProxy(double w, double h, double fps) {
    return fmax(w,h)>640 || w*h>640*480 || !isfinite(fps) || fps<=0 || fps>30;
}
