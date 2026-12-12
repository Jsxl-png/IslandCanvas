/* SPDX-License-Identifier: MIT
 * Own-cache initialization result and bounded retry policy. No paths or IDs.
 * Diagnostic snapshots are not capability grants. Only the gated Shared
 * initializer can establish the process-lifetime descriptor capability.
 */
#ifndef IC_OWN_CACHE_BOOTSTRAP_H
#define IC_OWN_CACHE_BOOTSTRAP_H
#include <stdint.h>
#include <stddef.h>
#include <errno.h>
#include <math.h>
enum {
    ICOCNotAttempted, ICOCThread, ICOCProcess, ICOCBundle, ICOCHomeUnavailable,
    ICOCCacheURL, ICOCHomeShape, ICOCCacheRelationship, ICOCPathEncoding,
    ICOCOpen, ICOCStat, ICOCType, ICOCOwner, ICOCIdentity, ICOCUnsupported,
    ICOCReady, ICOCAlreadyPinned, ICOCException, ICOCStageCount
};
enum {
    ICOCErrorNone, ICOCErrorDenied, ICOCErrorMissing, ICOCErrorSymlink,
    ICOCErrorNotDirectory, ICOCErrorInvalid, ICOCErrorChanged, ICOCErrorIO,
    ICOCErrorResource, ICOCErrorUnsupported, ICOCErrorOther, ICOCErrorCount
};
enum {
    ICOCErrnoKnown=1u, ICOCRetryable=2u, ICOCPinned=4u, ICOCHomeApplication=8u,
    ICOCHomeMobile=16u, ICOCCacheURLPresent=32u, ICOCCacheRelated=64u,
    ICOCWaiting=128u, ICOCExhausted=256u, ICOCDelayedAckRequired=512u
};
typedef struct {
    uint32_t timestamp;
    unsigned stage, error, attempts, flags;
} ICOwnCacheInitStatus;
#define ICOC_MAX_ATTEMPTS 7u
static inline const char *ICOCStageName(unsigned code) {
    static const char *const names[] = {"not-attempted","actor-thread","actor-process",
        "actor-bundle","home-unavailable","cache-url","home-shape","cache-relationship",
        "path-encoding","cache-open","cache-stat","cache-type","cache-owner","cache-identity",
        "unsupported","ready","already-pinned","foundation-exception"};
    return code < sizeof(names)/sizeof(*names) ? names[code] : NULL;
}
static inline const char *ICOCErrorName(unsigned code) {
    static const char *const names[] = {"none","denied","missing","symlink","not-directory",
        "invalid","changed","io","resource","unsupported","other"};
    return code < sizeof(names)/sizeof(*names) ? names[code] : NULL;
}
static inline unsigned ICOCClassifyErrno(int error) {
    switch (error) {
        case 0: return ICOCErrorNone;
        case EACCES: case EPERM: return ICOCErrorDenied;
        case ENOENT: return ICOCErrorMissing;
        case ELOOP: return ICOCErrorSymlink;
        case ENOTDIR: return ICOCErrorNotDirectory;
        case EINVAL: case ENAMETOOLONG: return ICOCErrorInvalid;
        case ESTALE: return ICOCErrorChanged;
        case EIO: return ICOCErrorIO;
        case EMFILE: case ENFILE: case ENOMEM: case EAGAIN: case EINTR: case EBUSY:
            return ICOCErrorResource;
        case ENOTSUP: return ICOCErrorUnsupported;
        default: return ICOCErrorOther;
    }
}
/* Only transient filesystem failures BEFORE a successful pin are retried.
 * Owner/type/identity/path/actor failures never become a weaker alternative. */
static inline int ICOCCanRetry(unsigned stage, int error) {
    if (stage != ICOCOpen && stage != ICOCStat) return 0;
    switch (error) {
        case ENOENT: case EACCES: case EPERM: case EIO: case EMFILE: case ENFILE:
        case ENOMEM: case EAGAIN: case EINTR: case EBUSY: return 1;
        default: return 0;
    }
}
static inline double ICOCRetryDeadline(unsigned attempts, double now, int retryable) {
    static const double delays[] = {1,2,4,8,16,30};
    if (!retryable || !attempts || attempts >= ICOC_MAX_ATTEMPTS || !isfinite(now) || now < 0) return 0;
    return now + delays[attempts-1];
}
static inline int ICOCRetryDue(unsigned attempts, double deadline, double now) {
    return attempts > 0 && attempts < ICOC_MAX_ATTEMPTS && isfinite(deadline) && deadline > 0 &&
        isfinite(now) && now >= deadline;
}
#endif
