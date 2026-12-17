/* SPDX-License-Identifier: MIT
 * Read-only right-slot observations. No bit grants display/hide permission.
 * Keep this vocabulary independent of UIKit and the notify health protocol.
 */
#ifndef IC_EXPANDED_SLOT_DIAGNOSTICS_H
#define IC_EXPANDED_SLOT_DIAGNOSTICS_H
#include <math.h>
enum {
    ICSlotRoot = 1u << 0, ICSlotWaveGetter = 1u << 1,
    ICSlotWaveClass = 1u << 2, ICSlotWaveDescendant = 1u << 3,
    ICSlotWaveVisible = 1u << 4, ICSlotWaveLayerVisible = 1u << 5,
    ICSlotEqualizerGetter = 1u << 6, ICSlotEqualizerClass = 1u << 7,
    ICSlotEqualizerDescendant = 1u << 8, ICSlotEqualizerVisible = 1u << 9,
    ICSlotEqualizerLayerVisible = 1u << 10, ICSlotAlias = 1u << 11,
    ICSlotException = 1u << 12, ICSlotMask = (1u << 13) - 1
};
static inline int ICSlotProbeValid(double bits, double timestamp, double selection, double roots) {
    return isfinite(bits) && bits >= 0 && bits <= ICSlotMask && floor(bits) == bits &&
        isfinite(timestamp) && timestamp > 0 && timestamp <= 4294967295.0 && floor(timestamp) == timestamp &&
        isfinite(selection) && selection >= 0 && selection <= 2 && floor(selection) == selection &&
        isfinite(roots) && roots >= 0 && roots <= 8 && floor(roots) == roots;
}
#endif
