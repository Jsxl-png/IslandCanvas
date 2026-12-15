#pragma once
#include <math.h>

/* Beta19 dismissal ownership model. This is deliberately pointer-only and
 * portable: production code supplies the exact host, parent and attachment
 * identities it currently owns. A lease never discovers or hides a new layer.
 */
enum ICBeta19ExitSignal { ICBeta19ExitNone = 0, ICBeta19ExitStop = 1, ICBeta19ExitClose = 2 };
enum ICBeta19ExitState { ICBeta19ExitIdle = 0, ICBeta19ExitHeld = 1 };
typedef struct {
    const void *owner;
    const void *parent;
    const void *attachment;
    double signalAt;
    double deadline;
    int signal;
    int state;
} ICBeta19ExitLease;

static inline double ICBeta19ExitDuration(int signal, int contracting) {
    return (signal == ICBeta19ExitClose || contracting) ? .52 : .14;
}
static inline int ICBeta19ExitStart(ICBeta19ExitLease *lease, const void *owner,
                                    const void *parent, const void *attachment,
                                    double signalAt, int signal, int contracting) {
    if (!lease || !owner || !parent || !attachment || !isfinite(signalAt) || signalAt <= 0 ||
        (signal != ICBeta19ExitStop && signal != ICBeta19ExitClose)) return 0;
    lease->owner = owner; lease->parent = parent; lease->attachment = attachment;
    lease->signalAt = signalAt; lease->deadline = signalAt + ICBeta19ExitDuration(signal, contracting);
    lease->signal = signal; lease->state = ICBeta19ExitHeld;
    return 1;
}
static inline int ICBeta19ExitOwns(const ICBeta19ExitLease *lease, const void *owner,
                                   const void *parent, const void *attachment,
                                   int applied, double now) {
    return lease && lease->state == ICBeta19ExitHeld && lease->owner == owner &&
        lease->parent == parent && lease->attachment == attachment && applied &&
        isfinite(now) && now >= lease->signalAt && now < lease->deadline;
}
static inline int ICBeta19ExitExpired(const ICBeta19ExitLease *lease, double now) {
    return !lease || lease->state != ICBeta19ExitHeld || !isfinite(now) ||
        now < lease->signalAt || now >= lease->deadline;
}
static inline void ICBeta19ExitRelease(ICBeta19ExitLease *lease) {
    if (!lease) return;
    lease->owner = lease->parent = lease->attachment = 0;
    lease->signalAt = lease->deadline = 0; lease->signal = ICBeta19ExitNone;
    lease->state = ICBeta19ExitIdle;
}
