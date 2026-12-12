/* SPDX-License-Identifier: MIT
 * Closed native-Dynamic-Island hardware target policy, NOT runtime compatibility
 * certification. No UDID, MobileGestalt authorization, environment override,
 * simulator emulation or no-island fallback is part of this policy.
 */
#ifndef IC_DEVICE_SUPPORT_H
#define IC_DEVICE_SUPPORT_H

#include <string.h>
#include <sys/utsname.h>

/* Pure C: exact machine identity, never a prefix or a numeric-family guess. */
static inline int ICDeviceMachineSupported(const char *machine) {
    if (!machine) return 0;
    return !strcmp(machine, "iPhone15,2") || /* iPhone 14 Pro */
           !strcmp(machine, "iPhone15,3") || /* iPhone 14 Pro Max */
           !strcmp(machine, "iPhone15,4") || /* iPhone 15 */
           !strcmp(machine, "iPhone15,5") || /* iPhone 15 Plus */
           !strcmp(machine, "iPhone16,1") || /* iPhone 15 Pro */
           !strcmp(machine, "iPhone16,2");   /* iPhone 15 Pro Max */
}

/* Read-only public machine lookup; failure/unknown/simulator is closed. */
static inline int ICDeviceHardwareSupported(void) {
    struct utsname identity;
    if (uname(&identity) != 0) return 0;
    return ICDeviceMachineSupported(identity.machine);
}

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#include "ICSystemSupport.h"

/* Call only at constructors/publisher startup, never layout/media callbacks.
 * Cached per translation unit: constructor + explicit publisher start perform
 * the system/hardware lookup at most once. Unsupported entries install nothing;
 * retained legacy floating-window code is unreachable on no-island hardware.
 */
static inline BOOL ICStartupTargetSupported(void) {
    static dispatch_once_t once;
    static BOOL supported;
    dispatch_once(&once, ^{
        NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
        supported = ICSystemVersionSupported(version.majorVersion, version.minorVersion,
                                              version.patchVersion) && ICDeviceHardwareSupported();
    });
    return supported;
}
#endif

#endif
