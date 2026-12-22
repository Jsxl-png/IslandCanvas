/* Independent expanded-only store transport. No UIKit/layout hooks, remote
 * service, recursive container discovery, or compact selection fallback. */
#import "ICExpandedBridge.h"
#import "../Shared/ICShared.h"
#import "../Shared/ICDeviceSupport.h"
#import "../Shared/ICWaveformDiagnostics.h"
#import <CommonCrypto/CommonDigest.h>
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
#import <pthread/pthread.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

NSString * const ICExpandedBridgeChangedNotification = @"com.jsxl.islandcanvas.expanded.bridge.changed";
static NSString * const ICBRequestName = @"com.jsxl.islandcanvas.expanded.bridge.request";
static NSString * const ICBApplicationRoot = @"/private/var/mobile/Containers/Data/Application";
static NSString * const ICBMirrorName = @"com.jsxl.islandcanvas.expanded";
static const size_t ICBMaxMediaBytes = 30u * 1024u * 1024u;
static const size_t ICBMaxPlistBytes = 64u * 1024u;
static const size_t ICBMaxStatusBytes = 16u * 1024u;
static const size_t ICBMaxRequestBytes = 4u * 1024u;
static const NSUInteger ICBMaxContainers = 2048;
static const NSTimeInterval ICBLease = 6.0;
static const NSTimeInterval ICBLockTimeout = 0.25;
static const NSTimeInterval ICBContainerCooldown = 10.0;
/* New acknowledgments must be timely. Heartbeats may retain an already
 * acknowledged request beyond this window ONLY while that exact request is
 * still the current, well-formed, non-future fixed-file request. */
static const NSTimeInterval ICBRequestMaxAge = 60.0;

static BOOL ICBSame(id a, id b) { return a == b || [a isEqual:b]; }
static NSString *ICBUUID(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] != 36) return nil;
    NSString *canonical = [[NSUUID alloc] initWithUUIDString:value].UUIDString;
    return [canonical isEqualToString:value] ? canonical : nil;
}
static double ICBNumber(id value, double fallback, double low, double high) {
    double n = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : fallback;
    return isfinite(n) ? fmin(high, fmax(low, n)) : fallback;
}
static NSNumber *ICBBool(id value) {
    return @([value isKindOfClass:NSNumber.class] && [value boolValue]);
}
/* Explicit independent allowlist; neither profile inherits compact settings. */
static NSDictionary *ICBSettings(NSDictionary *s) {
    return @{ @"expandedEnabled":ICBBool(s[@"expandedEnabled"]),
        @"expandedSelectedID":ICBUUID(s[@"expandedSelectedID"]) ?: @"",
        @"expandedSpeed":@(ICBNumber(s[@"expandedSpeed"], 1, .25, 4)),
        @"expandedSize":@(ICBNumber(s[@"expandedSize"], 28, 16, 64)),
        @"expandedOffsetX":@(ICBNumber(s[@"expandedOffsetX"], 0, -120, 120)),
        @"expandedOffsetY":@(ICBNumber(s[@"expandedOffsetY"], 0, -60, 160)),
        @"expandedOpacity":@(ICBNumber(s[@"expandedOpacity"], 1, 0, 1)),
        @"expandedFitMode":@((NSInteger)ICBNumber(s[@"expandedFitMode"], 0, 0, 1)),
        @"expandedShowWhenPaused":ICBBool(s[@"expandedShowWhenPaused"]),
        @"expandedRotateArtwork":ICBBool(s[@"expandedRotateArtwork"]),
        @"expandedRotationDuration":@(ICBNumber(s[@"expandedRotationDuration"], 8, 2, 30)),
        @"expandedRightEnabled":ICBBool(s[@"expandedRightEnabled"]),
        @"expandedRightSelectedID":ICBUUID(s[@"expandedRightSelectedID"]) ?: @"",
        @"expandedRightSpeed":@(ICBNumber(s[@"expandedRightSpeed"], 1, .25, 4)),
        @"expandedRightSize":@(ICBNumber(s[@"expandedRightSize"], 28, 16, 64)),
        @"expandedRightOffsetX":@(ICBNumber(s[@"expandedRightOffsetX"], 0, -120, 120)),
        @"expandedRightOffsetY":@(ICBNumber(s[@"expandedRightOffsetY"], 0, -60, 160)),
        @"expandedRightOpacity":@(ICBNumber(s[@"expandedRightOpacity"], 1, 0, 1)),
        @"expandedRightFitMode":@((NSInteger)ICBNumber(s[@"expandedRightFitMode"], 0, 0, 1)),
        @"expandedRightShowWhenPaused":ICBBool(s[@"expandedRightShowWhenPaused"]),
        @"expandedRightRotateArtwork":ICBBool(s[@"expandedRightRotateArtwork"]),
        @"expandedRightRotationDuration":@(ICBNumber(s[@"expandedRightRotationDuration"], 8, 2, 30)) };
}
static NSDictionary *ICBEffectiveSettings(NSDictionary *settings) {
    return ICExpandedEffectiveDisplaySettings(settings);
}
static NSDictionary *ICBSelectedAssetForSettings(NSDictionary *settings) {
    return [settings[@"expandedRightEnabled"] boolValue] ? ICSelectedExpandedRightAsset() : ICSelectedExpandedAsset();
}
static BOOL ICBAnyExpandedEnabled(NSDictionary *settings) {
    return [settings[@"expandedEnabled"] boolValue] || [settings[@"expandedRightEnabled"] boolValue];
}
static NSDictionary *ICBKinds(void) {
    return @{ @"media.jpg":@"image", @"media.png":@"image", @"media.heic":@"image",
        @"media.heif":@"image", @"media.tif":@"image", @"media.bmp":@"image",
        @"media.webp":@"image", @"media.gif":@"gif" };
}
static NSDictionary *ICBMetadata(NSDictionary *raw) {
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSString *uuid = ICBUUID(raw[@"id"]), *filename = raw[@"filename"];
    if (![filename isKindOfClass:NSString.class]) return nil;
    NSString *kind = ICBKinds()[filename];
    if (!uuid || !kind || ![kind isEqual:raw[@"kind"]] ||
        (raw[@"type"] && ![kind isEqual:raw[@"type"]]) ||
        ![raw[@"name"] isKindOfClass:NSString.class] || ![raw[@"duration"] isKindOfClass:NSNumber.class]) return nil;
    NSString *name = [[raw[@"name"] componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet]
        componentsJoinedByString:@""];
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (name.length > 128) name = [name substringWithRange:
        [name rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 128)]];
    double duration = [raw[@"duration"] doubleValue];
    BOOL image = [kind isEqualToString:@"image"];
    double maximum = [kind isEqualToString:@"gif"] ? 3600 : 0;
    if (!name.length || name.length > 256 || !isfinite(duration) || duration < 0 || duration > maximum ||
        (image ? duration != 0 : duration <= 0)) return nil;
    return @{ @"id":uuid, @"name":name, @"filename":filename, @"kind":kind, @"duration":@(duration) };
}
/* /var is the one known system alias. Rewrite it lexically; never resolve
 * arbitrary symlinks with realpath/stringByResolvingSymlinksInPath. */
static NSString *ICBAbsolute(NSString *path) {
    if (![path isKindOfClass:NSString.class] || ![path hasPrefix:@"/"] ||
        [path rangeOfString:@"\0"].location != NSNotFound) return nil;
    if ([path hasPrefix:@"/var/"]) path = [@"/private" stringByAppendingString:path];
    for (NSString *part in [path componentsSeparatedByString:@"/"])
        if ([part isEqualToString:@"."] || [part isEqualToString:@".."]) return nil;
    return path;
}
/* Only fixed stage names and coarse error classes leave this file. Save
 * errno at the failing operation, before close/fstat can replace it. */
typedef struct { const char *stage; int error; } ICBRootDiagnostic;
static int ICBRootFailure(ICBRootDiagnostic *detail, const char *stage, int error) {
    if (detail) { detail->stage = stage; detail->error = error; }
    errno = error; return -1;
}
static NSString *ICBRootErrorName(int error) {
    switch (error) {
        case 0: return @"none";
        case EACCES: case EPERM: return @"denied";
        case ENOENT: return @"missing";
        case ELOOP: return @"symlink";
        case ENOTDIR: return @"not-directory";
        case EINVAL: return @"invalid";
        case ESTALE: return @"changed";
        case EIO: return @"io";
        case EMFILE: case ENFILE: case ENOMEM: case ENOSPC: return @"resource";
        case ENOTSUP: case ENOSYS: return @"unsupported";
        default: return @"other";
    }
}
static NSString *ICBRootStageName(ICBRootDiagnostic detail) {
    return [NSString stringWithUTF8String:detail.stage ?: "not-attempted"];
}
static int ICBDirectoryAtWithStatus(int parent, const char *name, BOOL create, BOOL privateMode,
    ICBRootDiagnostic *detail) {
    BOOL made = NO;
    /* An existing directory needs no create syscall. In particular, a read
     * must not probe write-create or write-mode permissions. */
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        int error = errno;
        if (!create || error != ENOENT) return ICBRootFailure(detail, "mirror-open", error);
        int result = mkdirat(parent, name, 0700);
        if (result < 0 && errno != EEXIST) return ICBRootFailure(detail, "mirror-create", errno);
        made = result == 0;
        fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) return ICBRootFailure(detail, "mirror-open", errno);
    }
    struct stat st;
    int error = 0;
    const char *stage = "mirror-stat";
    if (fstat(fd, &st) < 0) error = errno;
    else if (!S_ISDIR(st.st_mode)) error = ENOTDIR;
    else if ((privateMode || made) && (st.st_mode & 07777) != 0700) {
        stage = "mirror-mode";
        if (!create) error = EPERM;
        else if (fchmod(fd, 0700) < 0) error = errno;
        else if (fstat(fd, &st) < 0) error = errno;
        else if ((st.st_mode & 07777) != 0700) error = EPERM;
    }
    if (error) { close(fd); return ICBRootFailure(detail, stage, error); }
    return fd;
}
static int ICBDirectoryAt(int parent, const char *name, BOOL create, BOOL privateMode) {
    return ICBDirectoryAtWithStatus(parent, name, create, privateMode, NULL);
}
static int ICBOpenAbsolute(NSString *path) {
    path = ICBAbsolute(path);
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
static BOOL ICBBoundedRegular(int fd, size_t limit, struct stat *out) {
    struct stat st;
    BOOL ok = fd >= 0 && fstat(fd, &st) == 0 && S_ISREG(st.st_mode) &&
        st.st_nlink == 1 && st.st_size > 0 && (uint64_t)st.st_size <= limit;
    if (ok && out) *out = st;
    return ok;
}
static NSData *ICBDataAtWithError(int dir, const char *name, size_t limit, int *failureError) {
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
static NSData *ICBDataAt(int dir, const char *name, size_t limit) {
    return ICBDataAtWithError(dir, name, limit, NULL);
}
static NSDictionary *ICBPlistAt(int dir, const char *name, size_t limit) {
    NSData *data = ICBDataAt(dir, name, limit);
    id value = data ? [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
static double ICBMonotonic(void) {
    struct timespec stamp;
    return clock_gettime(CLOCK_MONOTONIC, &stamp) == 0 ?
        (double)stamp.tv_sec + (double)stamp.tv_nsec / 1e9 : -1;
}
static int ICBLock(int root, BOOL create) {
    const int flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK;
    int fd = openat(root, ".lock", flags);
    if (fd < 0 && create && errno == ENOENT) {
        fd = openat(root, ".lock", flags | O_CREAT | O_EXCL, 0600);
        if (fd < 0 && errno == EEXIST) fd = openat(root, ".lock", flags);
    }
    struct stat st;
    if (fd < 0) return -1;
    if (fstat(fd, &st) < 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1) {
        close(fd); return -1;
    }
    /* Reader lock acquisition must not require mode-write permission. */
    if ((st.st_mode & 07777) != 0600) {
        if (!create || fchmod(fd, 0600) < 0 || fstat(fd, &st) < 0 || (st.st_mode & 07777) != 0600) {
            close(fd); return -1;
        }
    }
    double start = ICBMonotonic();
    if (start < 0) { close(fd); return -1; }
    for (;;) {
        if (flock(fd, LOCK_EX | LOCK_NB) == 0) return fd;
        if (errno != EINTR && errno != EWOULDBLOCK && errno != EAGAIN) break;
        double now = ICBMonotonic();
        if (now < start || now - start >= ICBLockTimeout) break;
        struct timespec interval = { .tv_sec = 0, .tv_nsec = 10000000 };
        (void)nanosleep(&interval, NULL);
    }
    close(fd); return -1;
}
static void ICBUnlock(int fd) { if (fd >= 0) { (void)flock(fd, LOCK_UN); close(fd); } }

static BOOL ICBWriteAll(int fd, const void *bytes, size_t size) {
    const uint8_t *cursor = bytes;
    while (size) {
        ssize_t n = write(fd, cursor, size);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        cursor += n; size -= (size_t)n;
    }
    return YES;
}
static BOOL ICBReplaceable(int dir, const char *name) {
    struct stat st;
    if (fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) < 0) return errno == ENOENT;
    return S_ISREG(st.st_mode) && st.st_nlink == 1;
}
static BOOL ICBInstallTemp(int dir, NSString *temp, const char *name) {
    if (!ICBReplaceable(dir, name) || renameat(dir, temp.fileSystemRepresentation, dir, name) < 0) return NO;
    (void)fsync(dir); /* Directory fsync is not supported on every iOS volume. */
    return YES;
}
static BOOL ICBAtomicPlist(int dir, const char *name, NSDictionary *value, size_t limit) {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:value
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (!data.length || data.length > limit) return NO;
    NSString *temp = [@".bridge-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(dir, temp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    BOOL ok = fchmod(fd, 0600) == 0 && ICBWriteAll(fd, data.bytes, data.length) && fsync(fd) == 0;
    close(fd);
    if (ok) ok = ICBInstallTemp(dir, temp, name);
    if (!ok) (void)unlinkat(dir, temp.fileSystemRepresentation, 0);
    return ok;
}
static BOOL ICBStableMedia(struct stat a, struct stat b) {
    return S_ISREG(b.st_mode) && b.st_nlink == 1 && a.st_dev == b.st_dev && a.st_ino == b.st_ino &&
        a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
        a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
        a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec;
}
static NSString *ICBHexDigest(const unsigned char *bytes) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}
/* Digest a stable descriptor in bounded chunks. Device/inode are deliberately
 * not part of the version: the source and its private mirror are different files. */
static NSString *ICBMediaDigest(int fd, struct stat initial) {
    if (fd < 0 || initial.st_size <= 0 || initial.st_size > (off_t)ICBMaxMediaBytes ||
        lseek(fd, 0, SEEK_SET) != 0) return nil;
    CC_SHA256_CTX context;
    if (!CC_SHA256_Init(&context)) return nil;
    uint8_t buffer[64u * 1024u];
    off_t remaining = initial.st_size;
    BOOL ok = YES;
    while (ok && remaining > 0) {
        size_t amount = (size_t)MIN((off_t)sizeof(buffer), remaining);
        ssize_t n = read(fd, buffer, amount);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = NO; break; }
        ok = CC_SHA256_Update(&context, buffer, (CC_LONG)n) != 0;
        remaining -= n;
    }
    struct stat after;
    ok = ok && fstat(fd, &after) == 0 && ICBStableMedia(initial, after);
    if (!ok) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    if (!CC_SHA256_Final(digest, &context)) return nil;
    return ICBHexDigest(digest);
}
/* Stage only. The caller validates the image/GIF source again, under its
 * .lock, before installing this file. Copy in bounded chunks, never NSData
 * or an mmap of the entire media file. Require staged bytes to match the
 * source digest used for identity/reuse before they can be installed. */
static NSString *ICBCopyMedia(int source, int destination, struct stat initial, NSString *expectedDigest) {
    NSString *temp = [@".bridge-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(destination, temp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return nil;
    uint8_t buffer[64u * 1024u];
    CC_SHA256_CTX context;
    off_t remaining = initial.st_size;
    BOOL ok = expectedDigest.length == CC_SHA256_DIGEST_LENGTH * 2 && CC_SHA256_Init(&context) &&
        fchmod(fd, 0600) == 0 && lseek(source, 0, SEEK_SET) == 0;
    while (ok && remaining > 0) {
        size_t amount = (size_t)MIN((off_t)sizeof(buffer), remaining);
        ssize_t n = read(source, buffer, amount);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0 || !CC_SHA256_Update(&context, buffer, (CC_LONG)n) ||
            !ICBWriteAll(fd, buffer, (size_t)n)) { ok = NO; break; }
        remaining -= n;
    }
    struct stat after;
    if (ok) ok = fstat(source, &after) == 0 && ICBStableMedia(initial, after) && fsync(fd) == 0;
    if (ok) {
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        ok = CC_SHA256_Final(digest, &context) && [ICBHexDigest(digest) isEqualToString:expectedDigest];
    }
    close(fd);
    if (!ok) { (void)unlinkat(destination, temp.fileSystemRepresentation, 0); return nil; }
    return temp;
}
static BOOL ICBContainerID(NSString *name) {
    return [name isKindOfClass:NSString.class] && name.length == 36 &&
        [[NSUUID alloc] initWithUUIDString:name] != nil;
}
static BOOL ICBContainerMatchesWithError(int container, int *failureError) {
    int error = 0;
    NSData *data = ICBDataAtWithError(container, ".com.apple.mobile_container_manager.metadata.plist",
        ICBMaxPlistBytes, &error);
    id metadata = data ? [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    id identifier = [metadata isKindOfClass:NSDictionary.class] ? metadata[@"MCMMetadataIdentifier"] : nil;
    BOOL valid = [identifier isKindOfClass:NSString.class] &&
        [identifier caseInsensitiveCompare:@"com.apple.mediaremoteui"] == NSOrderedSame;
    if (failureError) *failureError = valid ? 0 : (error ?: EINVAL);
    return valid;
}
static BOOL ICBContainerMatches(int container) {
    return ICBContainerMatchesWithError(container, NULL);
}
static NSString *ICBValidateContainer(NSString *path) {
    path = ICBAbsolute(path);
    NSString *uuid = path.lastPathComponent;
    if (!path || !ICBContainerID(uuid) || ![path.stringByDeletingLastPathComponent isEqualToString:ICBApplicationRoot]) return nil;
    int fd = ICBOpenAbsolute(path);
    BOOL valid = fd >= 0 && ICBContainerMatches(fd);
    if (fd >= 0) close(fd);
    return valid ? path : nil;
}
/* ABI-check both class factory and instance getter BEFORE objc_msgSend. Never
 * invoke an unknown scalar/struct ABI as an object-returning method. */
static BOOL ICBObjectABI(Method method, unsigned int count, BOOL objectArgument) {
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
static NSString *ICBProxyContainer(void) {
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    SEL factory = NSSelectorFromString(@"applicationProxyForIdentifier:");
    SEL getter = NSSelectorFromString(@"dataContainerURL");
    if (!ICBObjectABI(class_getClassMethod(proxyClass, factory), 3, YES)) return nil;
    @try {
        id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyClass, factory, @"com.apple.MediaRemoteUI");
        if (!proxy || !ICBObjectABI(class_getInstanceMethod(object_getClass(proxy), getter), 2, NO)) return nil;
        id url = ((id (*)(id, SEL))objc_msgSend)(proxy, getter);
        return [url isKindOfClass:NSURL.class] && [url isFileURL] ? ICBValidateContainer([url path]) : nil;
    } @catch (__unused NSException *exception) { return nil; }
}
static NSString *ICBFindContainer(BOOL activeRetry) {
    static NSString *cached;
    static double nextProbe;
    static BOOL retryUsed;
    NSString *valid = cached ? ICBValidateContainer(cached) : nil;
    if (valid) return valid;
    cached = nil;
    double now = ICBMonotonic();
    if (now < 0) return nil;
    BOOL cooling = now < nextProbe;
    if (cooling && (!activeRetry || retryUsed)) return nil;
    retryUsed = cooling; /* At most ONE request override per failure window. */
    NSString *found = ICBProxyContainer();
    if (!found) {
        int root = ICBOpenAbsolute(ICBApplicationRoot);
        DIR *stream = root >= 0 ? fdopendir(dup(root)) : NULL;
        struct dirent *entry;
        NSUInteger visited = 0;
        /* One approved directory; at most 2048 entries/UUID metadata probes.
         * No enumeration of children or any other directory on the device. */
        while (stream && visited < ICBMaxContainers && (entry = readdir(stream))) {
            ++visited;
            NSString *name = [NSString stringWithUTF8String:entry->d_name];
            if (!ICBContainerID(name)) continue;
            int container = ICBDirectoryAt(root, entry->d_name, NO, NO);
            BOOL match = container >= 0 && ICBContainerMatches(container);
            if (container >= 0) close(container);
            if (match) {
                if (found) { found = nil; break; } /* Ambiguous stale containers: fail closed. */
                found = [ICBApplicationRoot stringByAppendingPathComponent:name];
            }
        }
        if (stream) closedir(stream);
        if (root >= 0) close(root);
    }
    cached = found;
    if (found) { nextProbe = 0; retryUsed = NO; }
    else nextProbe = fmax(now, ICBMonotonic()) + ICBContainerCooldown;
    return found;
}
static int ICBOpenDestination(BOOL activeRetry) {
    NSString *containerPath = ICBFindContainer(activeRetry);
    if (!containerPath) return -1;
    int container = ICBOpenAbsolute(containerPath);
    if (container < 0) return -1;
    if (!ICBContainerMatches(container)) { close(container); return -1; }
    int library = ICBDirectoryAt(container, "Library", YES, NO);
    close(container);
    if (library < 0) return -1;
    int caches = ICBDirectoryAt(library, "Caches", YES, NO);
    close(library);
    if (caches < 0) return -1;
    int root = ICBDirectoryAt(caches, ICBMirrorName.fileSystemRepresentation, YES, YES);
    close(caches); return root;
}

/* MRUI only: the main-thread Shared gate establishes an own-cache capability
 * from Foundation home/cache plus a retained descriptor pin, not MCM sidecar
 * readability. Foreign publication above MUST still verify its MCM sidecar.
 * Only this fixed mirror may be created; no ancestor is created or chmodded. */
static int ICBOpenOwnMirror(BOOL create, NSString **resolvedPath, BOOL *gatePassed,
    ICBRootDiagnostic *detail) {
    if (resolvedPath) *resolvedPath = nil;
    if (gatePassed) *gatePassed = NO;
    if (detail) *detail = (ICBRootDiagnostic){ "path", EINVAL };
    NSString *cachePath = ICExpandedOwnCachePath();
    NSString *path = [cachePath stringByAppendingPathComponent:ICBMirrorName];
    if (!cachePath || ![path isEqualToString:ICRootDirectoryPath()])
        return ICBRootFailure(detail, "path", EINVAL);
    if (gatePassed) *gatePassed = YES; /* Diagnostic only, never an authorization bypass. */
    int caches = ICOpenExpandedOwnCache();
    if (caches < 0) {
        int error = errno;
        if (error == ESTALE || error == EPERM) return ICBRootFailure(detail, "container-identity", error);
        return ICBRootFailure(detail, "caches-open", error);
    }
    int root = ICBDirectoryAtWithStatus(caches, ICBMirrorName.fileSystemRepresentation, create, YES, detail);
    int error = root < 0 ? errno : 0;
    close(caches);
    if (root < 0) { errno = error; return -1; }
    struct stat st;
    if (fstat(root, &st) < 0) {
        error = errno; close(root); return ICBRootFailure(detail, "mirror-stat", error);
    }
    if (st.st_uid != geteuid()) {
        close(root); return ICBRootFailure(detail, "mirror-owner", EPERM);
    }
    if (resolvedPath) *resolvedPath = path;
    if (detail) *detail = (ICBRootDiagnostic){ "ready", 0 };
    return root;
}

/* Returns only Shared-compatible normalized metadata with a verified media
 * descriptor. Caller owns returned descriptors, including on partial failure. */
static NSDictionary *ICBOpenAsset(int root, NSString *uuid, int *assetDir, int *media, struct stat *st) {
    *assetDir = -1; *media = -1;
    if (!ICBUUID(uuid)) return nil;
    int library = ICBDirectoryAt(root, "Library", NO, NO);
    if (library < 0) return nil;
    *assetDir = ICBDirectoryAt(library, uuid.fileSystemRepresentation, NO, NO);
    close(library);
    if (*assetDir < 0) return nil;
    NSDictionary *metadata = ICBMetadata(ICBPlistAt(*assetDir, "metadata.plist", ICBMaxPlistBytes));
    if (![metadata[@"id"] isEqualToString:uuid]) return nil;
    *media = openat(*assetDir, [metadata[@"filename"] fileSystemRepresentation],
        O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    return ICBBoundedRegular(*media, ICBMaxMediaBytes, st) ? metadata : nil;
}
static NSDictionary *ICBIdentity(NSDictionary *asset, struct stat st, NSString *digest) {
    return asset && digest.length == CC_SHA256_DIGEST_LENGTH * 2 ?
        @{ @"id":asset[@"id"], @"filename":asset[@"filename"], @"size":@(st.st_size),
           @"contentSHA256":digest } : @{};
}
/* Remove only this bridge's fixed-format files, never descend into unknown
 * subdirectories or touch unknown filenames. Symlinks are not traversed. */
static void ICBPruneFiles(int dir, NSString *keepFilename, BOOL keepMetadata) {
    NSArray *names = [ICBKinds().allKeys arrayByAddingObject:@"metadata.plist"];
    for (NSString *name in names) {
        if ([name isEqualToString:keepFilename] || (keepMetadata && [name isEqualToString:@"metadata.plist"])) continue;
        struct stat st;
        if (fstatat(dir, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISREG(st.st_mode) && st.st_nlink == 1) (void)unlinkat(dir, name.fileSystemRepresentation, 0);
    }
}
static void ICBPruneLibrary(int library, NSDictionary *keep) {
    DIR *stream = fdopendir(dup(library));
    struct dirent *entry;
    NSUInteger visited = 0;
    while (stream && visited++ < ICBMaxContainers && (entry = readdir(stream))) {
        NSString *uuid = ICBUUID([NSString stringWithUTF8String:entry->d_name]);
        if (!uuid) continue;
        BOOL selected = [uuid isEqualToString:keep[@"id"]];
        int dir = ICBDirectoryAt(library, entry->d_name, NO, YES);
        if (dir < 0) continue;
        ICBPruneFiles(dir, selected ? keep[@"filename"] : nil, selected);
        close(dir);
        if (!selected) (void)unlinkat(library, entry->d_name, AT_REMOVEDIR);
    }
    if (stream) closedir(stream);
}
/* Called ONLY under target .lock, AFTER the final original-store settings
 * and media verification. That same target lock excludes request writers, so
 * a request arriving during copy/commit cannot acknowledge an earlier read. */
static NSString *ICBReadRequest(int mirror, NSDictionary *previous) {
    NSDictionary *request = ICBPlistAt(mirror, "bridge-request.plist", ICBMaxRequestBytes);
    NSString *requestID = ICBUUID(request[@"requestID"]);
    if (![request[@"schema"] isEqual:@1] || !requestID ||
        ![request[@"requestedAt"] isKindOfClass:NSNumber.class]) return nil;
    NSTimeInterval stamp = [request[@"requestedAt"] doubleValue], now = NSDate.date.timeIntervalSince1970;
    if (!isfinite(stamp) || stamp <= 0 || !isfinite(now) || now < stamp) return nil;
    BOOL retained = [previous[@"schema"] isEqual:@1] && ICBUUID(previous[@"revision"]) &&
        [requestID isEqual:ICBUUID(previous[@"requestID"])];
    return now - stamp <= ICBRequestMaxAge || retained ? requestID : nil;
}

static void ICBRelayStatus(int mirror, int original) {
    /* Fixed filename, bounded dictionary, fixed diagnostic fields only. */
    const char *name = "expanded-runtime-status.plist";
    int fd = openat(mirror, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (ICBBoundedRegular(fd, ICBMaxStatusBytes, NULL)) (void)fchmod(fd, 0600);
    if (fd >= 0) close(fd);
    NSDictionary *raw = ICBPlistAt(mirror, name, ICBMaxStatusBytes);
    if (!raw) return;
    NSMutableDictionary *safe = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"version", @"reason", @"targetClass", @"containerBounds", @"bridgeReadState", @"requestStage"]) {
        id value = raw[key];
        if (![value isKindOfClass:NSString.class] || [value length] > 256 ||
            [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) continue;
        if ([key isEqualToString:@"bridgeReadState"] && ![@[@"not-read", @"read-invalid", @"ack-mismatch",
            @"ack-missing", @"acknowledged", @"bootstrap"] containsObject:value]) continue;
        if ([key isEqualToString:@"requestStage"] && ![@[@"not-attempted", @"pending", @"no-status",
            @"gate", @"thread", @"process", @"invalid-id", @"open-root", @"lock", @"clock", @"write",
            @"notify", @"success"] containsObject:value]) continue;
        safe[key] = value;
    }
    id subtreeResult = raw[@"subtreeResult"];
    if ([subtreeResult isKindOfClass:NSString.class]) {
        for (unsigned result = ICWNotSampled; result <= ICWLayerBudget; ++result) {
            const char *name = ICWName(result);
            if (name && [subtreeResult isEqualToString:[NSString stringWithUTF8String:name]]) {
                safe[@"subtreeResult"] = subtreeResult; break;
            }
        }
    }
    /* These two fields form one bounded observation, never permission. */
    id checked = raw[@"subtreeContainerChecked"], passed = raw[@"subtreeContainerPassed"];
    if ([checked isKindOfClass:NSNumber.class] && [passed isKindOfClass:NSNumber.class] &&
        ICWContainerMasksValid([checked doubleValue],[passed doubleValue])) {
        safe[@"subtreeContainerChecked"] = checked; safe[@"subtreeContainerPassed"] = passed;
    }
    /* Schema 3 is a closed vocabulary, not arbitrary caller error text. */
    NSDictionary *categories = @{
        @"requestRootStage":@[@"not-attempted", @"path", @"container-shape", @"container-open", @"container-identity", @"library-open", @"caches-open", @"mirror-open", @"mirror-create", @"mirror-stat", @"mirror-mode", @"mirror-owner", @"ready"],
        @"readRootStage":@[@"not-attempted", @"path", @"container-shape", @"container-open", @"container-identity", @"library-open", @"caches-open", @"mirror-open", @"mirror-create", @"mirror-stat", @"mirror-mode", @"mirror-owner", @"ready"],
        @"requestRootError":@[@"none", @"denied", @"missing", @"symlink", @"not-directory", @"invalid", @"changed", @"io", @"resource", @"unsupported", @"other"],
        @"readRootError":@[@"none", @"denied", @"missing", @"symlink", @"not-directory", @"invalid", @"changed", @"io", @"resource", @"unsupported", @"other"],
        @"readStage":@[@"not-read", @"thread", @"process", @"open-root", @"endpoint-before", @"shared-read", @"endpoint-after", @"root-reopen", @"root-identity", @"asset-identity", @"final-lock", @"final-snapshot", @"ack-format", @"success"]
    };
    [categories enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSArray *allowed, BOOL *stop) {
        (void)stop;
        id value = raw[key];
        if ([value isKindOfClass:NSString.class] && [allowed containsObject:value]) safe[key] = value;
    }];
    for (NSString *key in @[@"diagnosticSchema", @"timestamp", @"enabled", @"assetSelected", @"playbackAllowed",
        @"locked", @"hostCount", @"ready", @"hidden", @"outputVisible", @"bridgeFresh", @"rootHook", @"waveHook",
        @"bridgeAwaitingAck", @"bridgeAckRequired", @"requestPersisted", @"requestNotified",
        @"subtreeSampleTimestamp", @"subtreeViews", @"subtreeLayers", @"subtreeDepth", @"subtreeFlags"]) {
        id value = raw[key];
        if (![value isKindOfClass:NSNumber.class]) continue;
        double number = [value doubleValue];
        if (!isfinite(number) || ([key hasPrefix:@"subtree"] && !ICWScalarValid(key.UTF8String,number))) continue;
        safe[key] = value;
    }
    if (!safe.count || [safe isEqualToDictionary:ICBPlistAt(original, name, ICBMaxStatusBytes)]) return;
    (void)ICBAtomicPlist(original, name, safe, ICBMaxStatusBytes);
}

static pthread_mutex_t ICBMutex = PTHREAD_MUTEX_INITIALIZER;
static dispatch_queue_t ICBQueue;
static BOOL ICBScheduled, ICBPending;
static uint64_t ICBGeneration, ICBRequests, ICBAcknowledged, ICBCompletedGeneration, ICBRetriedRequest;
static BOOL ICBGenerationIs(uint64_t expected) {
    pthread_mutex_lock(&ICBMutex);
    BOOL same = ICBGeneration == expected;
    pthread_mutex_unlock(&ICBMutex);
    return same;
}
typedef NS_ENUM(NSInteger, ICBResult) { ICBFailed, ICBPublished, ICBStale, ICBSkipped };

static ICBResult ICBPublish(uint64_t generation, BOOL forcePublication, BOOL activeRetry, BOOL *changed) {
    *changed = NO;
    /* Shared reads take the original store flock independently. Never call
     * any Shared entry point while holding our final original-store flock. */
    NSDictionary *settings = ICBSettings(ICReadSettings());
    /* An ordinary disabled tick must not locate a container or touch the
     * mirror. Startup/settings/request generations still publish OFF once. */
    if (!ICBAnyExpandedEnabled(settings) && !forcePublication) return ICBSkipped;
    NSDictionary *effective = ICBEffectiveSettings(settings);
    BOOL wantsAsset = [effective[@"enabled"] boolValue] && [effective[@"selectedID"] length];
    NSDictionary *selected = wantsAsset ? ICBMetadata(ICBSelectedAssetForSettings(settings)) : nil;
    if (![selected[@"id"] isEqual:effective[@"selectedID"]]) selected = nil;
    NSString *sourcePath = selected ? ICAssetPath(selected) : nil;
    NSString *originalPath = ICBAbsolute(ICRootDirectory());
    if (![originalPath isEqualToString:@"/private/var/mobile/Library/IslandCanvas"]) return ICBFailed;
    int original = ICBOpenAbsolute(originalPath), sourceDir = -1, source = -1;
    int target = -1, targetLock = -1, library = -1, destination = -1, originalLock = -1;
    NSString *temp = nil;
    struct stat sourceStat = {0};
    ICBResult result = ICBFailed;
    do {
        if (original < 0) break;
        NSDictionary *asset = selected ? ICBOpenAsset(original, effective[@"selectedID"], &sourceDir, &source, &sourceStat) : nil;
        NSString *expected = selected ? [[[originalPath stringByAppendingPathComponent:@"Library"]
            stringByAppendingPathComponent:selected[@"id"]] stringByAppendingPathComponent:selected[@"filename"]] : nil;
        if (!ICBSame(asset, selected) || (selected && ![ICBAbsolute(sourcePath) isEqualToString:expected])) {
            result = ICBStale; break;
        }
        NSString *sourceDigest = asset ? ICBMediaDigest(source, sourceStat) : nil;
        if (asset && !sourceDigest) break;
        NSDictionary *identity = ICBIdentity(asset, sourceStat, sourceDigest);
        target = ICBOpenDestination(activeRetry);
        if (target < 0 || (targetLock = ICBLock(target, YES)) < 0) break;
        library = ICBDirectoryAt(target, "Library", YES, YES);
        if (library < 0) break;
        NSDictionary *previous = ICBPlistAt(target, "bridge.plist", ICBMaxPlistBytes);
        NSDictionary *priorSettings = ICBPlistAt(target, "settings.plist", ICBMaxPlistBytes);
        BOOL same = [previous[@"schema"] isEqual:@1] && ICBUUID(previous[@"revision"]) &&
            [previous[@"configuration"] isEqual:settings] && [priorSettings isEqual:settings] &&
            [previous[@"assetIdentity"] isEqual:identity];
        NSString *revision = same ? previous[@"revision"] : NSUUID.UUID.UUIDString;
        if (asset) {
            destination = ICBDirectoryAt(library, [asset[@"id"] fileSystemRepresentation], YES, YES);
            if (destination < 0) break;
            int existing = openat(destination, [asset[@"filename"] fileSystemRepresentation],
                O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
            struct stat existingStat;
            BOOL existingValid = ICBBoundedRegular(existing, ICBMaxMediaBytes, &existingStat) &&
                existingStat.st_size == sourceStat.st_size;
            NSString *existingDigest = existingValid ? ICBMediaDigest(existing, existingStat) : nil;
            BOOL reuse = [existingDigest isEqualToString:sourceDigest] && existing >= 0 && fchmod(existing, 0600) == 0;
            if (existing >= 0) close(existing);
            if (!reuse && !(temp = ICBCopyMedia(source, destination, sourceStat, sourceDigest))) break;
        }
        /* Serialize final source verification and target commit against every
         * ICWriteSettings/import/delete/rename. Copying was outside this lock.
         * Therefore no old expanded snapshot can commit after a source edit. */
        originalLock = ICBLock(original, NO);
        if (originalLock < 0) break;
        NSDictionary *currentSettings = ICBPlistAt(original, "settings.plist", ICBMaxPlistBytes);
        /* Shared deliberately supplies default OFF before the first save.
         * Only an actual ENOENT under the source lock has that meaning;
         * corruption, symlinks, permissions and other read failures do not. */
        if (!currentSettings) {
            struct stat entry;
            if (fstatat(original, "settings.plist", &entry, AT_SYMLINK_NOFOLLOW) < 0 && errno == ENOENT)
                currentSettings = @{};
        }
        if (!currentSettings || !ICBGenerationIs(generation) || ![ICBSettings(currentSettings) isEqual:settings]) {
            result = ICBStale; break;
        }
        int checkDir = -1, checkMedia = -1;
        struct stat checkStat = {0};
        NSDictionary *current = wantsAsset ? ICBOpenAsset(original, effective[@"selectedID"], &checkDir, &checkMedia, &checkStat) : nil;
        BOOL stable = ICBSame(current, asset) && (!asset || ICBStableMedia(sourceStat, checkStat));
        if (checkMedia >= 0) close(checkMedia);
        if (checkDir >= 0) close(checkDir);
        if (!stable) { result = ICBStale; break; }
        NSString *requestID = ICBReadRequest(target, previous);
        /* Invalidate FIRST; a crash or failed multi-file commit is unreadable,
         * never an old valid manifest pointing into a half-new snapshot. */
        if (unlinkat(target, "bridge.plist", 0) < 0 && errno != ENOENT) break;
        if (temp && !ICBInstallTemp(destination, temp, [asset[@"filename"] fileSystemRepresentation])) break;
        if (asset && !ICBAtomicPlist(destination, "metadata.plist", asset, ICBMaxPlistBytes)) break;
        if (!ICBAtomicPlist(target, "settings.plist", settings, ICBMaxPlistBytes)) break;
        ICBPruneLibrary(library, asset);
        NSMutableDictionary *manifest = [@{ @"schema":@1, @"revision":revision,
            @"publishedAt":@(NSDate.date.timeIntervalSince1970), @"configuration":settings, @"assetIdentity":identity } mutableCopy];
        if (requestID) manifest[@"requestID"] = requestID;
        /* Last writer wins only by completing the manifest under target .lock. */
        if (!ICBAtomicPlist(target, "bridge.plist", manifest, ICBMaxPlistBytes)) break;
        ICBRelayStatus(target, original);
        *changed = !same || !ICBSame(previous[@"requestID"], requestID);
        result = ICBPublished;
    } while (0);
    if (temp && destination >= 0) (void)unlinkat(destination, temp.fileSystemRepresentation, 0);
    ICBUnlock(originalLock);
    if (destination >= 0) close(destination);
    if (library >= 0) close(library);
    ICBUnlock(targetLock);
    if (target >= 0) close(target);
    if (source >= 0) close(source);
    if (sourceDir >= 0) close(sourceDir);
    if (original >= 0) close(original);
    return result;
}

static void ICBRequest(BOOL invalidatesSnapshot, BOOL acknowledge) {
    pthread_mutex_lock(&ICBMutex);
    if (invalidatesSnapshot) ++ICBGeneration;
    if (acknowledge) ++ICBRequests;
    ICBPending = YES;
    if (ICBScheduled) { pthread_mutex_unlock(&ICBMutex); return; }
    ICBScheduled = YES;
    pthread_mutex_unlock(&ICBMutex);
    dispatch_async(ICBQueue, ^{
        @autoreleasepool {
            /* One attempt plus ONE coalesced follow-up. Further churn waits
             * for the next lightweight timer tick, never a busy retry loop. */
            for (NSUInteger attempt = 0; attempt < 2; ++attempt) {
                pthread_mutex_lock(&ICBMutex);
                uint64_t generation = ICBGeneration, request = ICBRequests;
                BOOL acknowledgeNow = request != ICBAcknowledged;
                BOOL forcePublication = generation != ICBCompletedGeneration || acknowledgeNow;
                BOOL activeRetry = acknowledgeNow && request != ICBRetriedRequest;
                if (activeRetry) ICBRetriedRequest = request;
                ICBPending = NO;
                pthread_mutex_unlock(&ICBMutex);
                BOOL changed = NO;
                ICBResult result = ICBPublish(generation, forcePublication, activeRetry, &changed);
                if (result == ICBPublished) {
                    pthread_mutex_lock(&ICBMutex);
                    ICBCompletedGeneration = generation;
                    if (acknowledgeNow) ICBAcknowledged = request;
                    pthread_mutex_unlock(&ICBMutex);
                    if (changed || acknowledgeNow) (void)notify_post(ICExpandedBridgeChangedNotification.UTF8String);
                }
                pthread_mutex_lock(&ICBMutex);
                if (result == ICBStale) ICBPending = YES;
                BOOL again = ICBPending && attempt == 0;
                if (!again) ICBScheduled = NO;
                pthread_mutex_unlock(&ICBMutex);
                if (!again) break;
            }
        }
    });
}
static BOOL ICBIsProcess(NSString *name, NSString *bundle) {
    return [NSProcessInfo.processInfo.processName isEqualToString:name] &&
        [NSBundle.mainBundle.bundleIdentifier.lowercaseString isEqualToString:bundle];
}
void ICExpandedBridgeStart(void) {
    if (!ICStartupTargetSupported()) return;
    if (!ICBIsProcess(@"SpringBoard", @"com.apple.springboard")) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ICBQueue = dispatch_queue_create("com.jsxl.islandcanvas.expanded.publisher", DISPATCH_QUEUE_SERIAL);
        static int settingsToken = -1, requestToken = -1;
        dispatch_queue_t notifications = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        (void)notify_register_dispatch(ICSettingsNotification.UTF8String, &settingsToken, notifications,
            ^(__unused int token) { ICBRequest(YES, NO); });
        (void)notify_register_dispatch(ICBRequestName.UTF8String, &requestToken, notifications,
            ^(__unused int token) { ICBRequest(YES, YES); });
        dispatch_async(dispatch_get_main_queue(), ^{
            static NSTimer *timer;
            timer = [NSTimer timerWithTimeInterval:2.0 repeats:YES block:^(__unused NSTimer *tick) {
                ICBRequest(NO, NO);
            }];
            [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        });
        ICBRequest(YES, YES);
    });
}
__attribute__((constructor)) static void ICBInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        ICExpandedBridgeStart();
    }
}

/* Diagnostics have a closed vocabulary: never interpolate caller data, paths
 * or OS error details into the public status dictionary. */
typedef NS_ENUM(NSUInteger, ICBRequestStage) {
    ICBRequestGate, ICBRequestThread, ICBRequestProcess, ICBRequestInvalidID,
    ICBRequestOpenRoot, ICBRequestLock, ICBRequestClock, ICBRequestWrite,
    ICBRequestNotify, ICBRequestSuccess
};
static BOOL ICBRequestStatus(NSDictionary **status, ICBRequestStage stage, BOOL written, BOOL notified,
    ICBRootDiagnostic root) {
    static NSString * const stages[] = { @"gate", @"thread", @"process", @"invalid-id", @"open-root",
        @"lock", @"clock", @"write", @"notify", @"success" };
    if ((NSUInteger)stage >= sizeof(stages) / sizeof(stages[0])) stage = ICBRequestGate;
    if (status) *status = @{ @"requestStage":stages[stage], @"requestPersisted":@(written),
        @"requestNotified":@(notified), @"requestRootStage":ICBRootStageName(root),
        @"requestRootError":ICBRootErrorName(root.error) };
    return written && notified;
}
BOOL ICExpandedRequestMirror(NSString *requestID) {
    return ICExpandedRequestMirrorWithStatus(requestID, NULL);
}
BOOL ICExpandedRequestMirrorWithStatus(NSString *requestID, NSDictionary **status) {
    ICBRootDiagnostic rootStatus = { "not-attempted", 0 };
    if (NSThread.isMainThread) return ICBRequestStatus(status, ICBRequestThread, NO, NO, rootStatus);
    if (!ICBIsProcess(@"MediaRemoteUI", @"com.apple.mediaremoteui"))
        return ICBRequestStatus(status, ICBRequestProcess, NO, NO, rootStatus);
    requestID = ICBUUID(requestID);
    if (!requestID) return ICBRequestStatus(status, ICBRequestInvalidID, NO, NO, rootStatus);
    BOOL gatePassed = NO;
    int root = ICBOpenOwnMirror(YES, NULL, &gatePassed, &rootStatus);
    if (root < 0) return ICBRequestStatus(status, gatePassed ? ICBRequestOpenRoot : ICBRequestGate, NO, NO, rootStatus);
    int lock = ICBLock(root, YES);
    ICBRequestStage stage = ICBRequestLock;
    BOOL written = NO;
    if (lock >= 0) {
        stage = ICBRequestClock;
        NSTimeInterval now = NSDate.date.timeIntervalSince1970;
        if (isfinite(now) && now > 0) {
            stage = ICBRequestWrite;
            written = ICBAtomicPlist(root, "bridge-request.plist", @{ @"schema":@1,
                @"requestID":requestID, @"requestedAt":@(now) }, ICBMaxRequestBytes);
        }
    }
    ICBUnlock(lock);
    close(root);
    BOOL notified = NO;
    if (written) {
        notified = notify_post(ICBRequestName.UTF8String) == NOTIFY_STATUS_OK;
        stage = notified ? ICBRequestSuccess : ICBRequestNotify;
    }
    return ICBRequestStatus(status, stage, written, notified, rootStatus);
}

static BOOL ICBFreshManifest(NSDictionary *manifest) {
    if (![manifest[@"schema"] isEqual:@1] || !ICBUUID(manifest[@"revision"]) ||
        ![manifest[@"publishedAt"] isKindOfClass:NSNumber.class] ||
        ![manifest[@"configuration"] isKindOfClass:NSDictionary.class] ||
        ![manifest[@"assetIdentity"] isKindOfClass:NSDictionary.class]) return NO;
    NSTimeInterval stamp = [manifest[@"publishedAt"] doubleValue], now = NSDate.date.timeIntervalSince1970;
    return isfinite(stamp) && stamp > 0 && isfinite(now) && now >= stamp && now - stamp <= ICBLease &&
        [manifest[@"configuration"] isEqual:ICBSettings(manifest[@"configuration"])];
}
/* Endpoint reads use the EXACT SAME .lock as Shared's ICWithStore. We release
 * it before entering Shared (otherwise flock would deadlock on our own fd).
 * Revision/config/identity bracketing detects an intervening publication. */
static NSDictionary *ICBReadEndpoint(int root) {
    int lock = ICBLock(root, NO);
    if (lock < 0) return nil;
    NSDictionary *manifest = ICBPlistAt(root, "bridge.plist", ICBMaxPlistBytes);
    NSDictionary *settings = ICBPlistAt(root, "settings.plist", ICBMaxPlistBytes);
    BOOL valid = ICBFreshManifest(manifest) && [settings isEqual:manifest[@"configuration"]];
    ICBUnlock(lock);
    return valid ? manifest : nil;
}
BOOL ICExpandedWriteRuntimeStatus(NSDictionary *status) {
    if (NSThread.isMainThread || !ICBIsProcess(@"MediaRemoteUI", @"com.apple.mediaremoteui") ||
        ![status isKindOfClass:NSDictionary.class]) return NO;
    int root = ICBOpenOwnMirror(YES, NULL, NULL, NULL);
    if (root < 0) return NO;
    int lock = ICBLock(root, YES);
    BOOL written = lock >= 0 && ICBAtomicPlist(root, "expanded-runtime-status.plist", status, ICBMaxStatusBytes);
    ICBUnlock(lock);
    close(root);
    return written;
}

static BOOL ICBReadStatus(NSDictionary **status, NSString *stage, ICBRootDiagnostic root, BOOL valid) {
    if (status) *status = @{ @"readStage":stage, @"readRootStage":ICBRootStageName(root),
        @"readRootError":ICBRootErrorName(root.error) };
    return valid;
}
BOOL ICExpandedReadMirror(NSDictionary **allSettings, NSDictionary **asset, NSString **revision,
    NSTimeInterval *publishedAt, NSString **acknowledgedRequestID) {
    return ICExpandedReadMirrorWithStatus(allSettings, asset, revision, publishedAt, acknowledgedRequestID, NULL);
}
BOOL ICExpandedReadMirrorWithStatus(NSDictionary **allSettings, NSDictionary **asset, NSString **revision,
    NSTimeInterval *publishedAt, NSString **acknowledgedRequestID, NSDictionary **status) {
    ICBRootDiagnostic rootStatus = { "not-attempted", 0 };
    if (allSettings) *allSettings = nil;
    if (asset) *asset = nil;
    if (revision) *revision = nil;
    if (publishedAt) *publishedAt = 0;
    if (acknowledgedRequestID) *acknowledgedRequestID = nil;
    if (NSThread.isMainThread) return ICBReadStatus(status, @"thread", rootStatus, NO);
    if (!ICBIsProcess(@"MediaRemoteUI", @"com.apple.mediaremoteui"))
        return ICBReadStatus(status, @"process", rootStatus, NO);
    NSString *path = nil;
    int root = ICBOpenOwnMirror(NO, &path, NULL, &rootStatus);
    if (root < 0) return ICBReadStatus(status, @"open-root", rootStatus, NO);
    BOOL valid = NO;
    NSString *stage = @"endpoint-before";
    do {
        NSDictionary *before = ICBReadEndpoint(root);
        if (!before) break;
        stage = @"shared-read";
        NSDictionary *all = ICReadSettings();
        NSDictionary *projected = ICBSettings(all);
        NSDictionary *chosen = ICBAnyExpandedEnabled(projected) ? ICBMetadata(ICBSelectedAssetForSettings(projected)) : nil;
        NSDictionary *effective = ICBEffectiveSettings(projected);
        stage = @"endpoint-after";
        NSDictionary *after = ICBReadEndpoint(root);
        if (!after || ![before[@"revision"] isEqual:after[@"revision"]] ||
            ![before[@"configuration"] isEqual:after[@"configuration"]] ||
            ![before[@"assetIdentity"] isEqual:after[@"assetIdentity"]] ||
            !ICBSame(before[@"requestID"], after[@"requestID"]) ||
            ![projected isEqual:after[@"configuration"]]) break;
        /* Shared may have opened the pathname between endpoint reads. Reject
         * replacement of the entire root, even if old/new revisions collide. */
        stage = @"root-reopen";
        int currentRoot = ICBOpenAbsolute(path);
        if (currentRoot < 0) {
            rootStatus = (ICBRootDiagnostic){ "mirror-open", errno }; break;
        }
        stage = @"root-identity";
        struct stat oldRoot, newRoot;
        BOOL sameRoot = fstat(root, &oldRoot) == 0 && fstat(currentRoot, &newRoot) == 0 &&
            oldRoot.st_dev == newRoot.st_dev && oldRoot.st_ino == newRoot.st_ino;
        close(currentRoot);
        if (!sameRoot) break;
        stage = @"asset-identity";
        NSDictionary *identity = after[@"assetIdentity"];
        NSString *expandedID = ICBUUID(effective[@"selectedID"]);
        if (identity.count) {
            if (![effective[@"enabled"] boolValue] || !expandedID ||
                ![chosen[@"id"] isEqualToString:expandedID]) break;
        } else if (chosen) {
            /* Missing/disabled expanded assets must not use a compact item. */
            break;
        }
        /* Final locked snapshot for BOTH selected and missing/disabled assets.
         * A same-revision ack-only commit must not yield a half-request read. */
        stage = @"final-lock";
        int lock = ICBLock(root, NO);
        if (lock < 0) break;
        stage = @"final-snapshot";
        BOOL matches = YES;
        if (identity.count) {
            int dir = -1, media = -1;
            struct stat st = {0};
            NSDictionary *stored = ICBOpenAsset(root, expandedID, &dir, &media, &st);
            NSString *storedDigest = media >= 0 ? ICBMediaDigest(media, st) : nil;
            matches = ICBSame(stored, chosen) && [ICBIdentity(stored, st, storedDigest) isEqual:identity];
            if (media >= 0) close(media);
            if (dir >= 0) close(dir);
        }
        NSDictionary *last = ICBPlistAt(root, "bridge.plist", ICBMaxPlistBytes);
        NSDictionary *lastSettings = ICBPlistAt(root, "settings.plist", ICBMaxPlistBytes);
        matches = matches && ICBFreshManifest(last) && [last[@"revision"] isEqual:after[@"revision"]] &&
            [last[@"configuration"] isEqual:projected] && [last[@"assetIdentity"] isEqual:identity] &&
            ICBSame(last[@"requestID"], after[@"requestID"]) && [lastSettings isEqual:projected];
        ICBUnlock(lock);
        if (!matches) break;
        after = last;
        if (!ICBFreshManifest(after)) break;
        /* Missing is bootstrap-compatible; present-but-malformed is not. */
        stage = @"ack-format";
        id rawAck = after[@"requestID"];
        NSString *ack = rawAck ? ICBUUID(rawAck) : nil;
        if (rawAck && !ack) break;
        if (allSettings) *allSettings = all;
        if (asset) *asset = chosen;
        if (revision) *revision = after[@"revision"];
        if (publishedAt) *publishedAt = [after[@"publishedAt"] doubleValue];
        if (acknowledgedRequestID) *acknowledgedRequestID = ack;
        valid = YES;
        stage = @"success";
    } while (0);
    close(root);
    return ICBReadStatus(status, stage, rootStatus, valid);
}
