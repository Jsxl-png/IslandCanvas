/* SPDX-License-Identifier: MIT
 * Closed diagnostic vocabulary only. No sample grants UI/bridge permission.
 * Coordinates, classes, object identities and content never enter this record.
 */
#ifndef IC_WAVEFORM_DIAGNOSTICS_H
#define IC_WAVEFORM_DIAGNOSTICS_H
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <math.h>
enum { ICWNotSampled, ICWPass, ICWViewControl, ICWViewBudget,
       ICWLayerNonfinite, ICWLayerNonpositive, ICWLayerOutside,
       ICWLayerDepth, ICWLayerBudget };
enum { ICWLocalFinite=1u, ICWLocalPositive=2u, ICWBoundsRead=4u,
       ICWBoundsEmpty=8u, ICWChildren=16u, ICWContentsRead=32u, ICWContents=64u,
       ICWOutsideMinX=128u, ICWOutsideMaxX=256u, ICWOutsideMinY=512u, ICWOutsideMaxY=1024u };
typedef struct {
    uint8_t result, views, layers, depth;
    uint16_t flags, containerChecked, containerPassed;
} ICWaveformSample;
static inline const char *ICWName(unsigned result) {
    static const char *const values[] = {"not-sampled","pass","view-control","view-budget",
        "layer-nonfinite","layer-nonpositive","layer-outside","layer-depth","layer-budget"};
    return result < sizeof(values)/sizeof(*values) ? values[result] : NULL;
}
static inline const char *ICWHealthReason(unsigned result) {
    static const char *const values[] = {
        "expanded-waveform-subtree-view-control", "expanded-waveform-subtree-view-budget",
        "expanded-waveform-subtree-layer-nonfinite", "expanded-waveform-subtree-layer-nonpositive",
        "expanded-waveform-subtree-layer-outside", "expanded-waveform-subtree-layer-depth",
        "expanded-waveform-subtree-layer-budget"};
    return result >= ICWViewControl && result <= ICWLayerBudget ? values[result-ICWViewControl] : NULL;
}
/* Source/relay/preferences use the same exact additional scalar fields.
 * The timestamp is the actual validation attempt, not the later file write.
 * Invalid or unknown data is omitted, never repaired into authorization. */
static inline int ICWScalarValid(const char *key, double value) {
    if (!key || !isfinite(value)) return 0;
    if (!strcmp(key,"subtreeSampleTimestamp")) return value > 0 && value <= UINT32_MAX;
    if (value < 0 || floor(value) != value) return 0;
    if (!strcmp(key,"subtreeViews")) return value <= 64;
    if (!strcmp(key,"subtreeLayers")) return value <= 96;
    if (!strcmp(key,"subtreeDepth")) return value <= 8;
    if (!strcmp(key,"subtreeFlags")) return value <= 2047;
    if (!strcmp(key,"subtreeContainerChecked") || !strcmp(key,"subtreeContainerPassed")) return value <= 16383;
    return 0;
}
static inline int ICWContainerMasksValid(double checked, double passed) {
    return ICWScalarValid("subtreeContainerChecked",checked) &&
        ICWScalarValid("subtreeContainerPassed",passed) &&
        (((unsigned)passed & ~(unsigned)checked) == 0);
}
#endif
