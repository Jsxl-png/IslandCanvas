/* SPDX-License-Identifier: MIT
 * System-version eligibility only, not native Dynamic Island availability.
 * No device-model allowlist or platform/framework dependencies.
 */
#ifndef IC_SYSTEM_SUPPORT_H
#define IC_SYSTEM_SUPPORT_H

static inline int ICSystemVersionSupported(long major, long minor, long patch) {
    if (major < 0 || minor < 0 || patch < 0) return 0;
    if (major == 16) return 1;
    return major == 17 && (minor < 3 || (minor == 3 && patch <= 1));
}

#endif
