// Authorized source port of NotificationIconFlight by saoqiang.
// Not MIT; permission was granted for this integration only.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <sys/types.h>
#import <unistd.h>
#import <limits.h>
#import <string.h>
#import <mach-o/dyld.h>
#import "../Shared/ICDeviceSupport.h"

// Public Substrate ABI, already linked by IslandCanvas.
extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

BOOL ICNIFTargetAllowed(void) {
    if (!ICStartupTargetSupported()) return NO;
    if (getuid() != 501 || geteuid() != 501) return NO;
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    NSString *process = NSProcessInfo.processInfo.processName;
    // Explicitly reject the other filtered host; only the exact SpringBoard
    // bundle/process/executable tuple is accepted.
    if ([process isEqualToString:@"MediaRemoteUI"] ||
        [bundleID isEqualToString:@"com.apple.mediaremoteui"]) return NO;
    if (![bundleID isEqualToString:@"com.apple.springboard"] ||
        ![process isEqualToString:@"SpringBoard"]) return NO;
    char executable[PATH_MAX]; uint32_t size = (uint32_t)sizeof(executable);
    if (_NSGetExecutablePath(executable, &size) != 0) return NO;
    return strcmp(executable,
        "/System/Library/CoreServices/SpringBoard.app/SpringBoard") == 0;
}

static BOOL ICNIFIsCompatibleMethod(Method method) {
    if (!method || method_getNumberOfArguments(method) != 3) return NO;
    char *result = method_copyReturnType(method);
    BOOL ok = result && (result[0] == 'v' || result[0] == 'B' ||
                         result[0] == 'c' || (result[0] == '@' && result[1] != '?'));
    free(result);
    if (!ok) return NO;
    char *receiver = method_copyArgumentType(method, 0);
    char *selector = method_copyArgumentType(method, 1);
    char *request = method_copyArgumentType(method, 2);
    ok = receiver && receiver[0] == '@' && selector && selector[0] == ':' &&
         request && request[0] == '@';
    free(receiver); free(selector); free(request);
    return ok;
}

// The runtime may resolve an inherited Method. Materialize its current IMP as
// a method on the target class before asking Substrate to chain it, so neither
// method_setImplementation nor any superclass/global inherited method is
// changed. MSHookMessageEx owns the original-IMP/trampoline chaining details.
BOOL ICNIFInstallHook(Class cls, SEL selector, IMP replacement, IMP *original) {
    if (!cls || !selector || !replacement || !original || *original ||
        !ICNIFTargetAllowed()) return NO;
    Method method = class_getInstanceMethod(cls, selector);
    if (!ICNIFIsCompatibleMethod(method)) return NO;
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL local = NO;
    for (unsigned int i = 0; i < count; ++i) {
        if (method_getName(methods[i]) == selector) { local = YES; break; }
    }
    free(methods);
    if (!local) {
        IMP inherited = method_getImplementation(method);
        const char *types = method_getTypeEncoding(method);
        if (!inherited || !types || !class_addMethod(cls, selector, inherited, types)) {
            unsigned int nowCount = 0;
            Method *now = class_copyMethodList(cls, &nowCount);
            for (unsigned int i = 0; i < nowCount; ++i)
                if (method_getName(now[i]) == selector) { local = YES; break; }
            free(now);
            if (!local) return NO;
        }
    }
    MSHookMessageEx(cls, selector, replacement, original);
    return *original != NULL;
}
