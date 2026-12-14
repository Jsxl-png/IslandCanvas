// SPDX-License-Identifier: MIT
// Small pure-C decision helpers shared by the prefs controllers and Linux regressions.
#ifndef IC_LIBRARY_LOADING_LOGIC_H
#define IC_LIBRARY_LOADING_LOGIC_H
#include <stddef.h>
#include <stdint.h>

typedef enum {
    ICLLPreviewKeep = 0,
    ICLLPreviewReplace = 1,
    ICLLPreviewClear = 2
} ICLLPreviewDecision;

static inline int ICLLCanScheduleThumbnail(int visible, size_t outstanding, size_t limit) {
    return visible && outstanding < limit;
}
static inline int ICLLThumbnailTicketIsCurrent(uint64_t requestGeneration, uint64_t currentGeneration,
                                                const void *requestTicket, const void *currentTicket,
                                                int visible) {
    return visible && requestTicket && requestTicket == currentTicket && requestGeneration == currentGeneration;
}
static inline int ICLLVisibleCellIdentityMatches(int rowMatchesRequest, int cellMatchesRequest, int cellIsVisible) {
    return rowMatchesRequest && cellMatchesRequest && cellIsVisible;
}
static inline int ICLLThumbnailRetryDue(double now, double retryAfter) {
    return retryAfter <= 0.0 || now >= retryAfter;
}
static inline int ICLLAssetsNeedReload(size_t oldCount, size_t newCount, int arraysEqual) {
    return oldCount != newCount || !arraysEqual;
}
static inline ICLLPreviewDecision ICLLPreviewUpdateDecision(int explicitClear, int resultReady, int resultValid) {
    if (explicitClear) return ICLLPreviewClear;
    if (!resultReady) return ICLLPreviewKeep;
    return resultValid ? ICLLPreviewReplace : ICLLPreviewClear;
}
#endif
