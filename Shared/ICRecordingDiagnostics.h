// SPDX-License-Identifier: MIT
#ifndef IC_RECORDING_DIAGNOSTICS_H
#define IC_RECORDING_DIAGNOSTICS_H
#include <stddef.h>
#include <string.h>

// Recording-only diagnostics: fixed event names, no preferences or file I/O.
// Budget is process-local, main-queue owned, never reset by a reload/getter.
#define ICR_TRACE_TOTAL 96u
#define ICR_TRACE_PER_EVENT 6u
#define ICR_TRACE_EVENTS(X) \
    X(HookReady) X(HookMissing) X(HookABI) X(HookOriginalMissing) \
    X(GetterAccepted) X(GetterNil) X(GetterIdentityRejected) X(GetterHostRejected) \
    X(SceneLeadingAlias) X(SceneMinimalDuplicate) X(SceneMinimalHandoff) \
    X(HandoffHeld) X(HandoffExpired) \
    X(GateSettings) X(GateMaterial) X(GateIdentity) X(GateBackground) X(GateVisibility) \
    X(PortalMissing) X(PortalAmbiguous) X(PortalHidden) X(ObserverRejected) \
    X(OverlayRejected) X(Attached) X(SourceUnauthorized) X(SourceMissing) \
    X(SourceInvalid) X(SourceUnstable) X(SourceStale) X(SourceReady) \
    X(LifecycleForeground) X(LifecycleBackground)
#define ICR_TRACE_ENUM(name) ICRTrace##name,
typedef enum { ICR_TRACE_EVENTS(ICR_TRACE_ENUM) ICRTraceCount } ICRTraceEvent;
#undef ICR_TRACE_ENUM

typedef struct { unsigned total, events[ICRTraceCount]; } ICRTraceBudget;
static inline int ICRTraceTake(ICRTraceBudget *budget, ICRTraceEvent event) {
    if (!budget || (unsigned)event >= ICRTraceCount || budget->total >= ICR_TRACE_TOTAL ||
        budget->events[event] >= ICR_TRACE_PER_EVENT) return 0;
    ++budget->total; ++budget->events[event]; return 1;
}
static inline const char *ICRTraceName(ICRTraceEvent event) {
#define ICR_TRACE_NAME(name) #name,
    static const char *const names[] = { ICR_TRACE_EVENTS(ICR_TRACE_NAME) };
#undef ICR_TRACE_NAME
    return (unsigned)event < ICRTraceCount ? names[event] : "Unknown";
}
// Runtime CLASS names only, never an object's description, identifier, UUID,
// path, pointer, material bytes or settings dictionary. ASCII, bounded output.
static inline void ICRTraceClassToken(const char *name, char *out, size_t capacity) {
    if (!out || !capacity) return;
    if (!name) name = "nil";
    // Our observer names contain a base-class address; KVO may wrap that name.
    // Do not accidentally disclose it as a supposedly harmless class token.
    if (strstr(name, "ICRecordingObserver_")) name = "ICRecordingObserver";
    size_t i = 0;
    for (; i + 1 < capacity && name[i]; ++i) {
        unsigned char c = (unsigned char)name[i];
        out[i] = ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                  (c >= '0' && c <= '9') || c == '_' || c == '.' || c == '$') ? (char)c : '_';
    }
    out[i] = '\0';
}
#endif
