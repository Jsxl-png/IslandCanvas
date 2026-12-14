// SPDX-License-Identifier: MIT
// Independent album transport. Files are separate from expanded waveform state.
// Reuses verbatim IslandCanvas's vetted descriptor/foreign identity primitives,
// not any third-party binary implementation. Only the serialized publisher queue
// calls container discovery. No arbitrary caller paths or notify authorization.
#import "ICDecorationBridge.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICDecorationMedia.h"
#import "../Shared/ICShared.h"
#import "../Shared/ICDeviceSupport.h"
#import <dispatch/dispatch.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <notify.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <dirent.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>
#import <pthread.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>
#import <mach-o/dyld.h>
#import <limits.h>
NSString * const ICDecorationBridgeChangedNotification = @"com.jsxl.islandcanvas.decorations.bridge.changed";
NSString * const ICDecorationBridgeNeedsRequestNotification = @"com.jsxl.islandcanvas.decorations.bridge.needs-request";
static NSString * const ICDBRequestName = @"com.jsxl.islandcanvas.decorations.bridge.request";
static NSString * const ICDBApplicationRoot = @"/private/var/mobile/Containers/Data/Application";
static NSString * const ICDBMirrorName = @"com.jsxl.islandcanvas.decorations";
static const size_t ICDBMaxPlistBytes = 64u * 1024u;
static const size_t ICDBMaxRequestBytes = 4u * 1024u;
/* Raw encoded media shares ICDecorationReadMaterial/ICDecorationDecode's
 * 30 MiB (31457280 byte) cap. Binary-plist framing has a separate allowance;
 * that allowance must never increase the material acceptance limit. */
static const size_t ICDBMaxMediaBytes = 30u * 1024u * 1024u;
static const size_t ICDBMaxEnvelopeBytes = 2u * ICDBMaxMediaBytes + 32768u;
static const NSUInteger ICDBMaxContainers = 2048;
static const NSTimeInterval ICDBLockTimeout = .25;
static const NSTimeInterval ICDBContainerCooldown = 10.0;
typedef struct { const char *stage; int error; } ICDBRootDiagnostic;
static NSString *ICDBUUID(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] != 36) return nil;
    NSString *canonical = [[NSUUID alloc] initWithUUIDString:value].UUIDString;
    return [canonical isEqualToString:value] ? canonical : nil;
}

static NSString *ICDBAbsolute(NSString *path) {
    if (![path isKindOfClass:NSString.class] || ![path hasPrefix:@"/"] ||
        [path rangeOfString:@"\0"].location != NSNotFound) return nil;
    if ([path hasPrefix:@"/var/"]) path = [@"/private" stringByAppendingString:path];
    for (NSString *part in [path componentsSeparatedByString:@"/"])
        if ([part isEqualToString:@"."] || [part isEqualToString:@".."]) return nil;
    return path;
}

static int ICDBRootFailure(ICDBRootDiagnostic *detail, const char *stage, int error) {
    if (detail) { detail->stage = stage; detail->error = error; }
    errno = error; return -1;
}

static int ICDBDirectoryAtWithStatus(int parent, const char *name, BOOL create, BOOL privateMode,
    ICDBRootDiagnostic *detail) {
    BOOL made = NO;
    /* An existing directory needs no create syscall. In particular, a read
     * must not probe write-create or write-mode permissions. */
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        int error = errno;
        if (!create || error != ENOENT) return ICDBRootFailure(detail, "mirror-open", error);
        int result = mkdirat(parent, name, 0700);
        if (result < 0 && errno != EEXIST) return ICDBRootFailure(detail, "mirror-create", errno);
        made = result == 0;
        fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) return ICDBRootFailure(detail, "mirror-open", errno);
    }
    struct stat st;
    int error = 0;
    const char *stage = "mirror-stat";
    if (fstat(fd, &st) < 0) error = errno;
    else if (!S_ISDIR(st.st_mode)) error = ENOTDIR;
    else if ((privateMode || made) && st.st_uid != geteuid()) error = EPERM;
    else if ((privateMode || made) && (st.st_mode & 07777) != 0700) {
        stage = "mirror-mode";
        if (!create) error = EPERM;
        else if (fchmod(fd, 0700) < 0) error = errno;
        else if (fstat(fd, &st) < 0) error = errno;
        else if ((st.st_mode & 07777) != 0700) error = EPERM;
    }
    if (error) { close(fd); return ICDBRootFailure(detail, stage, error); }
    return fd;
}

static int ICDBDirectoryAt(int parent, const char *name, BOOL create, BOOL privateMode) {
    return ICDBDirectoryAtWithStatus(parent, name, create, privateMode, NULL);
}

static int ICDBOpenAbsolute(NSString *path) {
    path = ICDBAbsolute(path);
    if (!path) { errno = EINVAL; return -1; }
    /* O_NOFOLLOW alone protects only the last component. Darwin's ANY flag
     * rejects links at EVERY component without opening shared ancestors for
     * directory reading. Unsupported kernels fail closed; no weaker fallback. */
    int fd = open(path.fileSystemRepresentation,
        O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st;
    int error = 0;
    if (fstat(fd, &st) < 0) error = errno;
    else if (!S_ISDIR(st.st_mode)) error = ENOTDIR;
    if (error) { close(fd); errno = error; return -1; }
    return fd;
}

static NSData *ICDBDataAtWithError(int dir, const char *name, size_t limit, int *failureError) {
    if (failureError) *failureError = 0;
    int fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    struct stat st;
    int error = 0;
    if (fd < 0) error = errno;
    else if (fstat(fd, &st) < 0) error = errno;
    else if (!S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size <= 0 ||
        (uint64_t)st.st_size > limit) error = EINVAL;
    if (error) {
        if (fd >= 0) close(fd);
        if (failureError) *failureError = error;
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
    size_t offset = 0;
    while (offset < data.length) {
        ssize_t n = read(fd, (uint8_t *)data.mutableBytes + offset, data.length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            error = n < 0 ? errno : EIO; close(fd);
            if (failureError) *failureError = error;
            return nil;
        }
        offset += (size_t)n;
    }
    struct stat after;
    if (fstat(fd, &after) < 0) error = errno;
    else if (after.st_size != st.st_size || after.st_nlink != 1 ||
        after.st_mtimespec.tv_sec != st.st_mtimespec.tv_sec ||
        after.st_mtimespec.tv_nsec != st.st_mtimespec.tv_nsec) error = ESTALE;
    close(fd);
    if (failureError) *failureError = error;
    return error ? nil : data;
}

static double ICDBMonotonic(void) {
    struct timespec stamp;
    return clock_gettime(CLOCK_MONOTONIC, &stamp) == 0 ?
        (double)stamp.tv_sec + (double)stamp.tv_nsec / 1e9 : -1;
}

static int ICDBLock(int root, BOOL create) {
    const int flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK;
    int fd = openat(root, ".lock", flags);
    if (fd < 0 && create && errno == ENOENT) {
        fd = openat(root, ".lock", flags | O_CREAT | O_EXCL, 0600);
        if (fd < 0 && errno == EEXIST) fd = openat(root, ".lock", flags);
    }
    struct stat st;
    if (fd < 0) return -1;
    if (fstat(fd, &st) < 0 || st.st_uid != geteuid() || !S_ISREG(st.st_mode) || st.st_nlink != 1) {
        close(fd); return -1;
    }
    /* Reader lock acquisition must not require mode-write permission. */
    if ((st.st_mode & 07777) != 0600) {
        if (!create || fchmod(fd, 0600) < 0 || fstat(fd, &st) < 0 || (st.st_mode & 07777) != 0600) {
            close(fd); return -1;
        }
    }
    double start = ICDBMonotonic();
    if (start < 0) { close(fd); return -1; }
    for (;;) {
        if (flock(fd, LOCK_EX | LOCK_NB) == 0) return fd;
        if (errno != EINTR && errno != EWOULDBLOCK && errno != EAGAIN) break;
        double now = ICDBMonotonic();
        if (now < start || now - start >= ICDBLockTimeout) break;
        struct timespec interval = { .tv_sec = 0, .tv_nsec = 10000000 };
        (void)nanosleep(&interval, NULL);
    }
    close(fd); return -1;
}

static void ICDBUnlock(int fd) { if (fd >= 0) { (void)flock(fd, LOCK_UN); close(fd); } }

static BOOL ICDBWriteAll(int fd, const void *bytes, size_t size) {
    const uint8_t *cursor = bytes;
    while (size) {
        ssize_t n = write(fd, cursor, size);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        cursor += n; size -= (size_t)n;
    }
    return YES;
}

static BOOL ICDBReplaceable(int dir, const char *name) {
    struct stat st;
    if (fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) < 0) return errno == ENOENT;
    return S_ISREG(st.st_mode) && st.st_nlink == 1;
}

static BOOL ICDBInstallTemp(int dir, NSString *temp, const char *name) {
    if (!ICDBReplaceable(dir, name) || renameat(dir, temp.fileSystemRepresentation, dir, name) < 0) return NO;
    (void)fsync(dir); /* Directory fsync is not supported on every iOS volume. */
    return YES;
}

static BOOL ICDBAtomicPlist(int dir, const char *name, NSDictionary *value, size_t limit) {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:value
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (!data.length || data.length > limit) return NO;
    NSString *temp = [@".bridge-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(dir, temp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    BOOL ok = fchmod(fd, 0600) == 0 && ICDBWriteAll(fd, data.bytes, data.length) && fsync(fd) == 0;
    close(fd);
    if (ok) ok = ICDBInstallTemp(dir, temp, name);
    if (!ok) (void)unlinkat(dir, temp.fileSystemRepresentation, 0);
    return ok;
}

static BOOL ICDBContainerID(NSString *name) {
    return [name isKindOfClass:NSString.class] && name.length == 36 &&
        [[NSUUID alloc] initWithUUIDString:name] != nil;
}

static BOOL ICDBContainerMatchesWithError(int container, int *failureError) {
    int error = 0;
    NSData *data = ICDBDataAtWithError(container, ".com.apple.mobile_container_manager.metadata.plist",
        ICDBMaxPlistBytes, &error);
    id metadata = data ? [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    id identifier = [metadata isKindOfClass:NSDictionary.class] ? metadata[@"MCMMetadataIdentifier"] : nil;
    BOOL valid = [identifier isKindOfClass:NSString.class] &&
        [identifier caseInsensitiveCompare:@"com.apple.mediaremoteui"] == NSOrderedSame;
    if (failureError) *failureError = valid ? 0 : (error ?: EINVAL);
    return valid;
}

static BOOL ICDBContainerMatches(int container) {
    return ICDBContainerMatchesWithError(container, NULL);
}

static NSString *ICDBValidateContainer(NSString *path) {
    path = ICDBAbsolute(path);
    NSString *uuid = path.lastPathComponent;
    if (!path || !ICDBContainerID(uuid) || ![path.stringByDeletingLastPathComponent isEqualToString:ICDBApplicationRoot]) return nil;
    int fd = ICDBOpenAbsolute(path);
    BOOL valid = fd >= 0 && ICDBContainerMatches(fd);
    if (fd >= 0) close(fd);
    return valid ? path : nil;
}

static BOOL ICDBObjectABI(Method method, unsigned int count, BOOL objectArgument) {
    if (!method || method_getNumberOfArguments(method) != count) return NO;
    char *type = method_copyReturnType(method);
    BOOL ok = type && type[0] == '@';
    free(type);
    if (objectArgument) {
        type = method_copyArgumentType(method, 2);
        ok = ok && type && type[0] == '@'; free(type);
    }
    return ok;
}

static NSString *ICDBProxyContainer(void) {
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    SEL factory = NSSelectorFromString(@"applicationProxyForIdentifier:");
    SEL getter = NSSelectorFromString(@"dataContainerURL");
    if (!ICDBObjectABI(class_getClassMethod(proxyClass, factory), 3, YES)) return nil;
    @try {
        id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyClass, factory, @"com.apple.MediaRemoteUI");
        if (!proxy || !ICDBObjectABI(class_getInstanceMethod(object_getClass(proxy), getter), 2, NO)) return nil;
        id url = ((id (*)(id, SEL))objc_msgSend)(proxy, getter);
        return [url isKindOfClass:NSURL.class] && [url isFileURL] ? ICDBValidateContainer([url path]) : nil;
    } @catch (__unused NSException *exception) { return nil; }
}

static NSString *ICDBFindContainer(BOOL activeRetry) {
    static NSString *cached;
    static double nextProbe;
    static BOOL retryUsed;
    NSString *valid = cached ? ICDBValidateContainer(cached) : nil;
    if (valid) return valid;
    cached = nil;
    double now = ICDBMonotonic();
    if (now < 0) return nil;
    BOOL cooling = now < nextProbe;
    if (cooling && (!activeRetry || retryUsed)) return nil;
    retryUsed = cooling; /* At most ONE request override per failure window. */
    NSString *found = ICDBProxyContainer();
    if (!found) {
        int root = ICDBOpenAbsolute(ICDBApplicationRoot);
        DIR *stream = root >= 0 ? fdopendir(dup(root)) : NULL;
        struct dirent *entry;
        NSUInteger visited = 0;
        /* One approved directory; at most 2048 entries/UUID metadata probes.
         * No enumeration of children or any other directory on the device. */
        while (stream && visited < ICDBMaxContainers && (entry = readdir(stream))) {
            ++visited;
            NSString *name = [NSString stringWithUTF8String:entry->d_name];
            if (!ICDBContainerID(name)) continue;
            int container = ICDBDirectoryAt(root, entry->d_name, NO, NO);
            BOOL match = container >= 0 && ICDBContainerMatches(container);
            if (container >= 0) close(container);
            if (match) {
                if (found) { found = nil; break; } /* Ambiguous stale containers: fail closed. */
                found = [ICDBApplicationRoot stringByAppendingPathComponent:name];
            }
        }
        if (stream) closedir(stream);
        if (root >= 0) close(root);
    }
    cached = found;
    if (found) { nextProbe = 0; retryUsed = NO; }
    else nextProbe = fmax(now, ICDBMonotonic()) + ICDBContainerCooldown;
    return found;
}

static int ICDBOpenDestination(BOOL activeRetry) {
    NSString *containerPath = ICDBFindContainer(activeRetry);
    if (!containerPath) return -1;
    int container = ICDBOpenAbsolute(containerPath);
    if (container < 0) return -1;
    if (!ICDBContainerMatches(container)) { close(container); return -1; }
    int library = ICDBDirectoryAt(container, "Library", YES, NO);
    close(container);
    if (library < 0) return -1;
    int caches = ICDBDirectoryAt(library, "Caches", YES, NO);
    close(library);
    if (caches < 0) return -1;
    int root = ICDBDirectoryAt(caches, ICDBMirrorName.fileSystemRepresentation, YES, YES);
    close(caches); return root;
}

// BEGIN PORTABLE DECORATION BRIDGE HELPERS
static int ICDBFresh(double stamp, double now, double limit) {
    return isfinite(stamp) && isfinite(now) && stamp > 0 && now >= stamp && now - stamp <= limit;
}
static int ICDBPayloadAck(int hasPrevious, int samePayload, int sameRequest) {
    return !hasPrevious || samePayload || !sameRequest;
}
// END PORTABLE DECORATION BRIDGE HELPERS
static BOOL ICDBIsOwnProcess(void) {
    char executable[PATH_MAX]; uint32_t size = sizeof(executable);
    if (_NSGetExecutablePath(executable, &size) != 0) return NO;
    const char *base = strrchr(executable, '/');
    base = base ? base + 1 : executable;
    return getuid() == 501 && geteuid() == 501 &&
        [NSProcessInfo.processInfo.processName isEqualToString:@"MediaRemoteUI"] &&
        [NSBundle.mainBundle.bundleIdentifier.lowercaseString isEqualToString:@"com.apple.mediaremoteui"] &&
        executable[0] == '/' && base && !strcmp(base, "MediaRemoteUI");
}
static BOOL ICDBPrivateDirectory(int fd) {
    struct stat st;
    return fd >= 0 && fstat(fd, &st) == 0 && S_ISDIR(st.st_mode) &&
        st.st_uid == geteuid() && (st.st_mode & 07777) == 0700;
}
static int ICDBOwnRoot(BOOL create) {
    int cache = ICOpenExpandedOwnCache();
    if (cache < 0) return -1;
    int root = ICDBDirectoryAt(cache, ICDBMirrorName.fileSystemRepresentation, create, YES);
    close(cache);
    if (!ICDBPrivateDirectory(root)) { if (root >= 0) close(root); return -1; }
    return root;
}
static NSDictionary *ICDBPrivatePlist(int root, const char *name, size_t limit) {
    // Validate private mode/owner at the entry AND at the opened descriptor.
    struct stat entry;
    if (fstatat(root, name, &entry, AT_SYMLINK_NOFOLLOW) < 0 ||
        !S_ISREG(entry.st_mode) || entry.st_nlink != 1 || entry.st_uid != geteuid() ||
        (entry.st_mode & 07777) != 0600) return nil;
    int fd = openat(root, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat st, after;
    BOOL valid = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_nlink == 1 &&
        st.st_uid == geteuid() && (st.st_mode & 07777) == 0600 &&
        st.st_dev == entry.st_dev && st.st_ino == entry.st_ino &&
        st.st_size > 0 && (uint64_t)st.st_size <= limit;
    NSMutableData *bytes = valid ? [NSMutableData dataWithLength:(NSUInteger)st.st_size] : nil;
    size_t offset = 0;
    while (valid && offset < bytes.length) {
        ssize_t count = read(fd, (uint8_t *)bytes.mutableBytes + offset, bytes.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { valid = NO; break; }
        offset += (size_t)count;
    }
    uint8_t extra;
    ssize_t tail = -1;
    if (valid) { do { tail = read(fd, &extra, 1); } while (tail < 0 && errno == EINTR); }
    valid = valid && tail == 0 && fstat(fd, &after) == 0 &&
        after.st_dev == st.st_dev && after.st_ino == st.st_ino && after.st_size == st.st_size &&
        after.st_nlink == 1 && after.st_uid == st.st_uid && after.st_mode == st.st_mode &&
        after.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec &&
        after.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec &&
        after.st_ctimespec.tv_sec == st.st_ctimespec.tv_sec &&
        after.st_ctimespec.tv_nsec == st.st_ctimespec.tv_nsec;
    close(fd);
    id parsed = valid ? [NSPropertyListSerialization propertyListWithData:bytes
        options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}
static NSString *ICDBReadRequest(int root, NSDictionary *prior) {
    NSDictionary *request = ICDBPrivatePlist(root, "request.plist", ICDBMaxRequestBytes);
    NSString *uuid = ICDBUUID(request[@"requestID"]);
    id stamp = request[@"requestedAt"];
    if (request.count != 3 || ![request[@"schema"] isEqual:@1] || !uuid ||
        ![stamp isKindOfClass:NSNumber.class]) return nil;
    double now = NSDate.date.timeIntervalSince1970, when = [stamp doubleValue];
    BOOL retained = [prior[@"schema"] isEqual:@1] && [prior[@"requestID"] isEqual:uuid];
    if (!isfinite(when) || !isfinite(now) || when <= 0 || now < when) return nil;
    return retained || ICDBFresh(when, now, 60) ? uuid : nil;
}
BOOL ICDecorationRequest(NSString *requestID) {
    if (NSThread.isMainThread || !ICDBIsOwnProcess() || !ICDBUUID(requestID)) return NO;
    int root = ICDBOwnRoot(YES), lock = root >= 0 ? ICDBLock(root, YES) : -1;
    double stamp = NSDate.date.timeIntervalSince1970;
    NSDictionary *existing = lock >= 0 ? ICDBPrivatePlist(root, "request.plist", ICDBMaxRequestBytes) : nil;
    BOOL retained = existing.count == 3 && [existing[@"schema"] isEqual:@1] &&
        [existing[@"requestID"] isEqual:requestID] &&
        [existing[@"requestedAt"] isKindOfClass:NSNumber.class] &&
        ICDBFresh([existing[@"requestedAt"] doubleValue], stamp, 60);
    if (retained) { ICDBUnlock(lock); close(root); return YES; }
    BOOL ok = lock >= 0 && isfinite(stamp) && stamp > 0 &&
        ICDBAtomicPlist(root, "request.plist", @{@"schema":@1, @"requestID":requestID,
            @"requestedAt":@(stamp)}, ICDBMaxRequestBytes);
    ICDBUnlock(lock);
    if (root >= 0) close(root);
    return ok && notify_post(ICDBRequestName.UTF8String) == NOTIFY_STATUS_OK;
}
NSDictionary *ICDecorationReadEnvelope(NSString *requestID) {
    return ICDecorationReadEnvelopeStatus(requestID, NULL);
}
NSDictionary *ICDecorationReadEnvelopeStatus(NSString *requestID, BOOL *awaitingAcknowledgement) {
    if (awaitingAcknowledgement) *awaitingAcknowledgement = NO;
    if (NSThread.isMainThread || !ICDBIsOwnProcess() || !ICDBUUID(requestID)) return nil;
    int root = ICDBOwnRoot(NO), lock = root >= 0 ? ICDBLock(root, NO) : -1;
    NSDictionary *raw = lock >= 0 ? ICDBPrivatePlist(root, "envelope.plist", ICDBMaxEnvelopeBytes) : nil;
    NSDictionary *config = ICNormalizeDecorations(raw[@"configuration"]);
    NSData *material = raw[@"material"], *expandedMaterial = raw[@"expandedMaterial"];
    BOOL valid = raw.count == 6 && [raw[@"schema"] isEqual:@1] && config &&
        [config isEqual:raw[@"configuration"]] && ICDBUUID(raw[@"requestID"]) &&
        [raw[@"publishedAt"] isKindOfClass:NSNumber.class] &&
        ICDBFresh([raw[@"publishedAt"] doubleValue], NSDate.date.timeIntervalSince1970, 6) &&
        [material isKindOfClass:NSData.class] && [expandedMaterial isKindOfClass:NSData.class] &&
        material.length <= ICDBMaxMediaBytes && expandedMaterial.length <= ICDBMaxMediaBytes &&
        material.length + expandedMaterial.length <= 2u * ICDBMaxMediaBytes;
    NSDictionary *request = lock >= 0 ? ICDBPrivatePlist(root, "request.plist", ICDBMaxRequestBytes) : nil;
    valid = valid && [request[@"requestID"] isEqual:requestID] && [request[@"schema"] isEqual:@1];
    int current = valid ? ICDBOwnRoot(NO) : -1;
    struct stat a, b;
    valid = valid && current >= 0 && fstat(root, &a) == 0 && fstat(current, &b) == 0 &&
        a.st_dev == b.st_dev && a.st_ino == b.st_ino;
    if (current >= 0) close(current);
    ICDBUnlock(lock); if (root >= 0) close(root);
    BOOL acknowledged = valid && [raw[@"requestID"] isEqual:requestID];
    if (awaitingAcknowledgement) *awaitingAcknowledgement = valid && !acknowledged &&
        ICDBFresh([raw[@"publishedAt"] doubleValue], NSDate.date.timeIntervalSince1970, 6);
    return acknowledged ? raw : nil;
}

static dispatch_queue_t ICDBPublisherQueue;
static pthread_mutex_t ICDBGenerationMutex = PTHREAD_MUTEX_INITIALIZER;
static uint64_t ICDBGeneration;
static BOOL ICDBScheduled, ICDBForce;
static uint64_t ICDBGenerationSnapshot(void) {
    pthread_mutex_lock(&ICDBGenerationMutex);
    uint64_t value = ICDBGeneration;
    pthread_mutex_unlock(&ICDBGenerationMutex);
    return value;
}
static void ICDBPublish(BOOL forced) {
    uint64_t generation = ICDBGenerationSnapshot();
    NSDictionary *sourceConfig = ICReadDecorations();
    if (!sourceConfig) return;
    NSDictionary *compactSettings = [sourceConfig[@"albumSyncPlayback"] boolValue] ? ICReadSettings() : nil;
    NSMutableDictionary *effectiveConfig = [sourceConfig mutableCopy];
    effectiveConfig[@"albumSyncPlaybackSpeed"] = [sourceConfig[@"albumSyncPlayback"] boolValue] ?
        (compactSettings[@"speed"] ?: @1.0) : @1.0;
    NSDictionary *config = ICNormalizeDecorations(effectiveConfig);
    if (!config) return;
    BOOL active = [config[@"enabled"] boolValue] &&
        ([config[@"albumModuleEnabled"] boolValue] ||
         [config[@"albumExpandedEnabled"] boolValue]);
    if (!active && !forced) return;
    BOOL replaceCompact = active && [config[@"albumModuleEnabled"] boolValue] && [config[@"albumReplacementEnabled"] boolValue] &&
        [config[@"albumSelectedID"] length];
    BOOL replaceExpanded = active && [config[@"albumExpandedReplacementEnabled"] boolValue] && [config[@"albumExpandedEnabled"] boolValue] &&
        [config[@"albumExpandedSelectedID"] length];
    // Acquire both independent selections before target locks; each is bounded
    // by the shared 30 MiB reader and the envelope has a 60 MiB total cap.
    NSData *material = replaceCompact ? ICDecorationReadMaterial(config[@"albumSelectedID"]) : nil;
    NSData *expandedMaterial = replaceExpanded ? ICDecorationReadMaterial(config[@"albumExpandedSelectedID"]) : nil;
    if (material.length > ICDBMaxMediaBytes || expandedMaterial.length > ICDBMaxMediaBytes ||
        material.length + expandedMaterial.length > 2u * ICDBMaxMediaBytes) return;
    material = material ?: NSData.data; expandedMaterial = expandedMaterial ?: NSData.data;
    NSDictionary *finalConfig = ICReadDecorations();
    NSDictionary *finalCompactSettings = [sourceConfig[@"albumSyncPlayback"] boolValue] ? ICReadSettings() : nil;
    BOOL speedStable = ![sourceConfig[@"albumSyncPlayback"] boolValue] ||
        [finalCompactSettings[@"speed"] isEqual:compactSettings[@"speed"]];
    if (![finalConfig isEqual:sourceConfig] || !speedStable || generation != ICDBGenerationSnapshot()) return;
    int root = ICDBOpenDestination(forced);
    if (!ICDBPrivateDirectory(root)) { if (root >= 0) close(root); return; }
    int lock = ICDBLock(root, YES);
    BOOL changed = NO, needsRequest = NO;
    if (lock >= 0) {
        // CFPreferences writes synchronize before posting their source-domain
        // notification. Refresh while holding the target lock so a new config
        // cannot be paired with an older request in this snapshot.
        NSDictionary *lockedConfig = ICReadDecorations();
        NSDictionary *lockedCompactSettings = [sourceConfig[@"albumSyncPlayback"] boolValue] ? ICReadSettings() : nil;
        BOOL lockedSpeedStable = ![sourceConfig[@"albumSyncPlayback"] boolValue] ||
            [lockedCompactSettings[@"speed"] isEqual:compactSettings[@"speed"]];
        if (![lockedConfig isEqual:sourceConfig] || !lockedSpeedStable || generation != ICDBGenerationSnapshot()) {
            ICDBUnlock(lock); close(root); return;
        }
        NSDictionary *previous = ICDBPrivatePlist(root, "envelope.plist", ICDBMaxEnvelopeBytes);
        NSString *requestID = ICDBReadRequest(root, previous);
        double now = NSDate.date.timeIntervalSince1970;
        // A rapid duplicate wakeup needs no 30 MiB reserialization/fsync.
        // This does not renew the publication: reader retains the old deadline.
        BOOL samePayload = [previous[@"configuration"] isEqual:config] &&
            [previous[@"material"] isEqual:material] && [previous[@"expandedMaterial"] isEqual:expandedMaterial];
        if (samePayload && [previous[@"requestID"] isEqual:requestID] &&
            [previous[@"publishedAt"] isKindOfClass:NSNumber.class] &&
            ICDBFresh([previous[@"publishedAt"] doubleValue], now, .25)) {
            ICDBUnlock(lock); close(root); return;
        }
        // No bootstrap, including startup: only current well-formed requests
        // can be acknowledged. An unrelated expanded request is never used.
        BOOL payloadAck = ICDBPayloadAck(previous != nil, samePayload,
                                        [previous[@"requestID"] isEqual:requestID]);
        needsRequest = requestID && !payloadAck;
        if (requestID && payloadAck && isfinite(now) && now > 0) {
            NSDictionary *envelope = @{ @"schema":@1, @"requestID":requestID,
                @"publishedAt":@(now), @"configuration":config, @"material":material,
                @"expandedMaterial":expandedMaterial };
            pthread_mutex_lock(&ICDBGenerationMutex);
            if (generation == ICDBGeneration) {
                changed = ![previous[@"requestID"] isEqual:requestID] ||
                    ![previous[@"configuration"] isEqual:config] ||
                    ![previous[@"material"] isEqual:material] ||
                    ![previous[@"expandedMaterial"] isEqual:expandedMaterial];
                if (!ICDBAtomicPlist(root, "envelope.plist", envelope, ICDBMaxEnvelopeBytes)) changed = NO;
            }
            pthread_mutex_unlock(&ICDBGenerationMutex);
        }
    }
    ICDBUnlock(lock); close(root);
    if (needsRequest) (void)notify_post(ICDecorationBridgeNeedsRequestNotification.UTF8String);
    if (changed) (void)notify_post(ICDecorationBridgeChangedNotification.UTF8String);
}
static void ICDBSchedule(BOOL event) {
    pthread_mutex_lock(&ICDBGenerationMutex);
    if (event) ++ICDBGeneration;
    ICDBForce = ICDBForce || event;
    if (ICDBScheduled) { pthread_mutex_unlock(&ICDBGenerationMutex); return; }
    ICDBScheduled = YES;
    pthread_mutex_unlock(&ICDBGenerationMutex);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), ICDBPublisherQueue, ^{
        for (;;) {
            pthread_mutex_lock(&ICDBGenerationMutex);
            uint64_t before = ICDBGeneration;
            BOOL forced = ICDBForce; ICDBForce = NO;
            pthread_mutex_unlock(&ICDBGenerationMutex);
            ICDBPublish(forced);
            pthread_mutex_lock(&ICDBGenerationMutex);
            BOOL again = ICDBGeneration != before;
            if (!again) ICDBScheduled = NO;
            pthread_mutex_unlock(&ICDBGenerationMutex);
            if (!again) break;
        }
    });
}
void ICDecorationBridgeStart(void) {
    if (!ICStartupTargetSupported()) return;
    if (!ICDecorationsCanAccessSource() ||
        ![NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ICDBPublisherQueue = dispatch_queue_create("com.jsxl.islandcanvas.decorations.publisher", DISPATCH_QUEUE_SERIAL);
        static int configToken = -1, requestToken = -1;
        dispatch_queue_t events = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        (void)notify_register_dispatch(ICDecorationsChangedNotification.UTF8String, &configToken,
            events, ^(__unused int token) { ICDBSchedule(YES); });
        (void)notify_register_dispatch(ICDBRequestName.UTF8String, &requestToken,
            events, ^(__unused int token) { ICDBSchedule(YES); });
        dispatch_async(dispatch_get_main_queue(), ^{
            static NSTimer *timer;
            timer = [NSTimer timerWithTimeInterval:2 repeats:YES block:^(__unused NSTimer *tick) {
                ICDBSchedule(NO);
            }];
            [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        });
        ICDBSchedule(NO);
    });
}
__attribute__((constructor)) static void ICDBInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        ICDecorationBridgeStart();
    }
}
