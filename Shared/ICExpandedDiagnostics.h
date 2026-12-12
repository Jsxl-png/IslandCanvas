/* SPDX-License-Identifier: MIT
 * Diagnostic-only notify state codec. No packet is authorization or an ack.
 * Each fixed topic carries its own timestamp/build. No paths/IDs/song data.
 * This pure C codec is shared by runtime, Preferences and native tests.
 */
#ifndef IC_EXPANDED_DIAGNOSTICS_H
#define IC_EXPANDED_DIAGNOSTICS_H
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "ICOwnCacheBootstrap.h"
#include "ICBuildVersion.h"
#define ICD_BUILD IC_BUILD_NUMBER
#define ICD_WIRE 1u
#define ICD_REQUEST_TOPIC "com.jsxl.islandcanvas.expanded.diagnostic.request.v1"
#define ICD_READ_TOPIC "com.jsxl.islandcanvas.expanded.diagnostic.read.v1"
#define ICD_HEALTH_TOPIC "com.jsxl.islandcanvas.expanded.diagnostic.health.v1"
#define ICD_CAPABILITY_TOPIC "com.jsxl.islandcanvas.expanded.diagnostic.capability.v1"
#define ICD_OWN_INIT_TOPIC "com.jsxl.islandcanvas.expanded.diagnostic.own-init.v1"
#define ICD_MAX_AGE 10u
/* Request/read flags; never consumed by the display/ack gate. */
enum { ICDPersisted=1u, ICDNotified=2u, ICDAckRequired=4u, ICDAwaiting=8u, ICDBridgeFresh=16u };
/* Health flags. These describe adopted state, NOT the source configuration. */
enum { ICDEnabled=1u, ICDAsset=2u, ICDPlayback=4u, ICDLocked=8u, ICDReady=16u,
       ICDHidden=32u, ICDVisible=64u, ICDLease=128u, ICDRootHook=256u, ICDWaveHook=512u };
static inline const char *ICDName(unsigned kind, unsigned code) {
    static const char *const request[] = {"not-attempted","pending","no-status","gate","thread","process","invalid-id","open-root","lock","clock","write","notify","success"};
    static const char *const read[] = {"not-read","thread","process","open-root","endpoint-before","shared-read","endpoint-after","root-reopen","root-identity","asset-identity","final-lock","final-snapshot","ack-format","success"};
    static const char *const root[] = {"not-attempted","path","container-shape","container-open","container-identity","library-open","caches-open","mirror-open","mirror-create","mirror-stat","mirror-mode","mirror-owner","ready"};
    static const char *const error[] = {"none","denied","missing","symlink","not-directory","invalid","changed","io","resource","unsupported","other"};
    static const char *const health[] = {"startup","bridge-unavailable-or-expired","expanded-disabled","no-expanded-asset","locked","transparent","playback-unverified","expanded-hook-unavailable","expanded-layout-cooldown","no-expanded-host","expanded-classes-unavailable","expanded-bounds-rejected","expanded-root-not-window-visible","expanded-controller-unverified","expanded-semantic-getters-unavailable","activity-not-expanded-or-offscreen","expanded-waveform-getter-unavailable","remote-route-symbol-active","expanded-waveform-not-visible","protected-view-set-incomplete","protected-view-in-waveform","expanded-waveform-rect-rejected","expanded-waveform-subtree-unverified","expanded-loading","expanded-ready","exception-restored","probe-timeout","negative-playback","unknown","own-cache-unavailable","expanded-waveform-subtree-view-control","expanded-waveform-subtree-view-budget","expanded-waveform-subtree-layer-nonfinite","expanded-waveform-subtree-layer-nonpositive","expanded-waveform-subtree-layer-outside","expanded-waveform-subtree-layer-depth","expanded-waveform-subtree-layer-budget"};
    const char *const *values = NULL; size_t count = 0;
    switch (kind) {
        case 0: values=request; count=sizeof(request)/sizeof(*request); break;
        case 1: values=read; count=sizeof(read)/sizeof(*read); break;
        case 2: values=root; count=sizeof(root)/sizeof(*root); break;
        case 3: values=error; count=sizeof(error)/sizeof(*error); break;
        case 4: values=health; count=sizeof(health)/sizeof(*health); break;
        case 5: return ICOCStageName(code);
        case 6: return ICOCErrorName(code);
        default: return NULL;
    }
    return code<count ? values[code] : NULL;
}
static inline unsigned ICDCode(unsigned kind, const char *name) {
    if (!name) return 255u;
    for (unsigned i=0; ICDName(kind,i); ++i) if (!strcmp(name,ICDName(kind,i))) return i;
    return 255u;
}
static inline uint64_t ICDStagePacket(uint32_t stamp, unsigned build, unsigned kind,
    unsigned stage, unsigned root, unsigned error, unsigned flags) {
    if (!stamp || !build || build>255u || kind>1u || !ICDName(kind,stage) ||
        !ICDName(2,root) || !ICDName(3,error) || flags>31u) return 0;
    return ((uint64_t)stamp<<32) | ((uint64_t)build<<24) | ((uint64_t)stage<<20) |
        ((uint64_t)root<<16) | ((uint64_t)error<<12) | ((uint64_t)ICD_WIRE<<10) | flags;
}
static inline uint64_t ICDHealthPacket(uint32_t stamp, unsigned build, unsigned reason,
    unsigned hosts, unsigned flags) {
    if (!stamp || !build || build>255u || !ICDName(4,reason) || flags>1023u) return 0;
    if (hosts>63u) hosts=63u;
    return ((uint64_t)stamp<<32) | ((uint64_t)build<<24) | ((uint64_t)reason<<18) |
        ((uint64_t)hosts<<12) | ((uint64_t)ICD_WIRE<<10) | flags;
}
/* Capability bits describe ONE selected diagnostic root, not ORed hosts. */
static inline uint64_t ICDCapabilityPacket(uint32_t stamp, unsigned build,
    unsigned flags, unsigned hosts, unsigned selected) {
    if (!stamp || !build || build>255u || flags>16383u || selected>2u) return 0;
    if (hosts>63u) hosts=63u;
    return ((uint64_t)stamp<<32) | ((uint64_t)build<<24) | ((uint64_t)selected<<22) |
        ((uint64_t)hosts<<16) | ((uint64_t)(flags>>10)<<12) | ((uint64_t)ICD_WIRE<<10) | (flags&1023u);
}
static inline unsigned ICDCapabilityFlags(uint64_t packet) {
    return (unsigned)((packet&1023u) | (((packet>>12)&15u)<<10));
}
/* Initialization attempt sample, NOT a heartbeat, authorization or an ack.
 * kind 4 is selected by its fixed topic, not authenticated by packet contents.
 * Attempts saturate at 7; flags are the ten ICOC* status bits, with no errno,
 * Foundation description, path, identifier or process-identity payload. */
static inline uint64_t ICDOwnInitPacket(uint32_t stamp, unsigned build,
    unsigned stage, unsigned error, unsigned attempts, unsigned flags) {
    if (!stamp || !build || build>255u || !ICOCStageName(stage) ||
        !ICOCErrorName(error) || flags>1023u) return 0;
    if (attempts>7u) attempts=7u;
    return ((uint64_t)stamp<<32) | ((uint64_t)build<<24) | ((uint64_t)stage<<19) |
        ((uint64_t)error<<15) | ((uint64_t)attempts<<12) | ((uint64_t)ICD_WIRE<<10) | flags;
}
static inline int ICDValid(uint64_t packet, unsigned kind) {
    if (!packet || !(uint32_t)(packet>>32) || !((packet>>24)&255u) ||
        ((packet>>10)&3u)!=ICD_WIRE) return 0;
    if (kind==4u) return ICOCStageName((unsigned)((packet>>19)&31u)) &&
        ICOCErrorName((unsigned)((packet>>15)&15u));
    if (kind==3u) return ((packet>>22)&3u)<=2u;
    if (kind==2u) return ICDName(4,(unsigned)((packet>>18)&63u))!=NULL;
    if (kind>1u || (packet&1023u)>31u) return 0;
    return ICDName(kind,(unsigned)((packet>>20)&15u)) &&
        ICDName(2,(unsigned)((packet>>16)&15u)) && ICDName(3,(unsigned)((packet>>12)&15u));
}
static inline int ICDFresh(uint64_t packet, unsigned kind, uint32_t now) {
    uint32_t stamp=(uint32_t)(packet>>32);
    return ICDValid(packet,kind) && now>=stamp && now-stamp<=ICD_MAX_AGE;
}
#endif
