/*
 * MIT License
 * Copyright (c) 2026 IslandCanvas contributors
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#import "ICShared.h"
#import "ICDecorationMedia.h"
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#import <notify.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <sys/mman.h>
#import <dirent.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>
#import <stdio.h>
#import <string.h>
#import <stdlib.h>
#import <limits.h>
#import <pthread.h>

NSString * const ICSettingsNotification = @"com.jsxl.islandcanvas.changed";
NSString * const ICSettingsPath = @"/var/mobile/Library/IslandCanvas/settings.plist";
/* Only ICUseExpandedRemoteStore's main-thread, process-and-bundle gate may
 * switch this root to the private MediaRemoteUI cache. Other callers keep it. */
static NSString *ICRoot = @"/var/mobile/Library/IslandCanvas";
static BOOL ICRemoteStore = NO;
/* Published only by the MRUI main-thread gate. Retaining the descriptor for
 * process lifetime prevents inode reuse from impersonating the pinned cache. */
static pthread_mutex_t ICOwnCacheMutex = PTHREAD_MUTEX_INITIALIZER;
static NSString *ICOwnCache;
static int ICOwnCacheFD = -1;
static struct stat ICOwnCachePin;
static ICOwnCacheInitStatus ICOwnCacheLastInitialization;
static const NSUInteger ICMaxFileBytes = 30u * 1024u * 1024u;
static const NSUInteger ICMaxPlistBytes = 64u * 1024u;
static const NSUInteger ICMaxThumbnailBytes = 512u * 1024u;
static const NSUInteger ICMaxLibraryItems = 1000;
static const NSUInteger ICMaxGIFFrames = 1000;
static const NSUInteger ICThumbnailPixels = 192;
static const double ICMaxGIFDuration = 3600.0;
static NSString * const ICImageRotationAnimationKey = @"com.jsxl.islandcanvas.image-rotation";

static BOOL ICFail(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"com.jsxl.islandcanvas.media"
        code:code userInfo:@{NSLocalizedDescriptionKey:message ?: @"Media operation failed."}];
    return NO;
}
static BOOL ICPosixFail(NSError **error, NSString *operation) {
    int saved = errno;
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:saved
        userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"%@: %s", operation, strerror(saved)]}];
    return NO;
}
static NSString *ICUUID(id value) {
    if (![value isKindOfClass:NSString.class] || [(NSString *)value length] != 36) return nil;
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:value];
    NSString *canonical = uuid.UUIDString;
    /* One spelling per item, no separators, dot components, or path aliases. */
    return [canonical isEqualToString:value] ? canonical : nil;
}
static NSString *ICName(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *name = [[value componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet]
        componentsJoinedByString:@""];
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length) return nil;
    if (name.length > 128) {
        NSRange r = [name rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 128)];
        name = [name substringWithRange:r];
    }
    /* A single maliciously long combining-character sequence is also bounded. */
    return name.length <= 256 ? name : nil;
}
static double ICNumber(id value, double fallback, double low, double high) {
    double n = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : fallback;
    return isfinite(n) ? fmin(high, fmax(low, n)) : fallback;
}
static BOOL ICBoolean(id value, BOOL fallback) {
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback;
}
static NSDictionary *ICDefaults(void) {
    return @{ @"enabled":@NO, @"mode":@0, @"selectedID":@"", @"speed":@1.0,
        @"size":@28.0, @"offsetX":@0.0, @"offsetY":@0.0, @"opacity":@1.0,
        @"fitMode":@0, @"showWhenPaused":@NO, @"rotateArtwork":@NO, @"rotationDuration":@8.0,
        @"expandedEnabled":@NO, @"expandedSelectedID":@"", @"expandedSpeed":@1.0,
        @"expandedSize":@28.0, @"expandedOffsetX":@0.0, @"expandedOffsetY":@0.0,
        @"expandedOpacity":@1.0, @"expandedFitMode":@0, @"expandedShowWhenPaused":@NO,
        @"expandedRotateArtwork":@NO, @"expandedRotationDuration":@8.0,
        @"expandedRightEnabled":@NO, @"expandedRightSelectedID":@"", @"expandedRightSpeed":@1.0,
        @"expandedRightSize":@28.0, @"expandedRightOffsetX":@0.0, @"expandedRightOffsetY":@0.0,
        @"expandedRightOpacity":@1.0, @"expandedRightFitMode":@0,
        @"expandedRightShowWhenPaused":@NO, @"expandedRightRotateArtwork":@NO,
        @"expandedRightRotationDuration":@8.0 };
}
static NSDictionary *ICNormalizeSettings(NSDictionary *s) {
    return @{ @"enabled":@(ICBoolean(s[@"enabled"], NO)),
        @"mode":@((NSInteger)ICNumber(s[@"mode"], 0, 0, 2)),
        @"selectedID":ICUUID(s[@"selectedID"]) ?: @"",
        @"speed":@(ICNumber(s[@"speed"], 1, .25, 4)),
        @"size":@(ICNumber(s[@"size"], 28, 16, 64)),
        @"offsetX":@(ICNumber(s[@"offsetX"], 0, -120, 120)),
        @"offsetY":@(ICNumber(s[@"offsetY"], 0, -60, 160)),
        @"opacity":@(ICNumber(s[@"opacity"], 1, 0, 1)),
        @"fitMode":@((NSInteger)ICNumber(s[@"fitMode"], 0, 0, 1)),
        @"showWhenPaused":@(ICBoolean(s[@"showWhenPaused"], NO)),
        @"rotateArtwork":@(ICBoolean(s[@"rotateArtwork"], NO)),
        @"rotationDuration":@(ICNumber(s[@"rotationDuration"], 8, 2, 30)),
        @"expandedEnabled":@(ICBoolean(s[@"expandedEnabled"], NO)),
        @"expandedSelectedID":ICUUID(s[@"expandedSelectedID"]) ?: @"",
        @"expandedSpeed":@(ICNumber(s[@"expandedSpeed"], 1, .25, 4)),
        @"expandedSize":@(ICNumber(s[@"expandedSize"], 28, 16, 64)),
        @"expandedOffsetX":@(ICNumber(s[@"expandedOffsetX"], 0, -120, 120)),
        @"expandedOffsetY":@(ICNumber(s[@"expandedOffsetY"], 0, -60, 160)),
        @"expandedOpacity":@(ICNumber(s[@"expandedOpacity"], 1, 0, 1)),
        @"expandedFitMode":@((NSInteger)ICNumber(s[@"expandedFitMode"], 0, 0, 1)),
        @"expandedShowWhenPaused":@(ICBoolean(s[@"expandedShowWhenPaused"], NO)),
        @"expandedRotateArtwork":@(ICBoolean(s[@"expandedRotateArtwork"], NO)),
        @"expandedRotationDuration":@(ICNumber(s[@"expandedRotationDuration"], 8, 2, 30)),
        @"expandedRightEnabled":@(ICBoolean(s[@"expandedRightEnabled"], NO)),
        @"expandedRightSelectedID":ICUUID(s[@"expandedRightSelectedID"]) ?: @"",
        @"expandedRightSpeed":@(ICNumber(s[@"expandedRightSpeed"], 1, .25, 4)),
        @"expandedRightSize":@(ICNumber(s[@"expandedRightSize"], 28, 16, 64)),
        @"expandedRightOffsetX":@(ICNumber(s[@"expandedRightOffsetX"], 0, -120, 120)),
        @"expandedRightOffsetY":@(ICNumber(s[@"expandedRightOffsetY"], 0, -60, 160)),
        @"expandedRightOpacity":@(ICNumber(s[@"expandedRightOpacity"], 1, 0, 1)),
        @"expandedRightFitMode":@((NSInteger)ICNumber(s[@"expandedRightFitMode"], 0, 0, 1)),
        @"expandedRightShowWhenPaused":@(ICBoolean(s[@"expandedRightShowWhenPaused"], NO)),
        @"expandedRightRotateArtwork":@(ICBoolean(s[@"expandedRightRotateArtwork"], NO)),
        @"expandedRightRotationDuration":@(ICNumber(s[@"expandedRightRotationDuration"], 8, 2, 30)) };
}
NSDictionary *ICExpandedDisplaySettings(NSDictionary *settings) {
    NSDictionary *normalized = ICNormalizeSettings([settings isKindOfClass:NSDictionary.class] ? settings : @{});
    return @{ @"enabled":normalized[@"expandedEnabled"],
        @"selectedID":normalized[@"expandedSelectedID"],
        @"speed":normalized[@"expandedSpeed"],
        @"size":normalized[@"expandedSize"],
        @"offsetX":normalized[@"expandedOffsetX"],
        @"offsetY":normalized[@"expandedOffsetY"],
        @"opacity":normalized[@"expandedOpacity"],
        @"fitMode":normalized[@"expandedFitMode"],
        @"showWhenPaused":normalized[@"expandedShowWhenPaused"],
        @"rotateArtwork":normalized[@"expandedRotateArtwork"],
        @"rotationDuration":normalized[@"expandedRotationDuration"] };
}
NSDictionary *ICExpandedRightDisplaySettings(NSDictionary *settings) {
    NSDictionary *normalized = ICNormalizeSettings([settings isKindOfClass:NSDictionary.class] ? settings : @{});
    return @{ @"enabled":normalized[@"expandedRightEnabled"],
        @"selectedID":normalized[@"expandedRightSelectedID"],
        @"speed":normalized[@"expandedRightSpeed"],
        @"size":normalized[@"expandedRightSize"],
        @"offsetX":normalized[@"expandedRightOffsetX"],
        @"offsetY":normalized[@"expandedRightOffsetY"],
        @"opacity":normalized[@"expandedRightOpacity"],
        @"fitMode":normalized[@"expandedRightFitMode"],
        @"showWhenPaused":normalized[@"expandedRightShowWhenPaused"],
        @"rotateArtwork":normalized[@"expandedRightRotateArtwork"],
        @"rotationDuration":normalized[@"expandedRightRotationDuration"] };
}
NSDictionary *ICExpandedEffectiveDisplaySettings(NSDictionary *settings) {
    NSDictionary *normalized = ICNormalizeSettings([settings isKindOfClass:NSDictionary.class] ? settings : @{});
    return [normalized[@"expandedRightEnabled"] boolValue] ?
        ICExpandedRightDisplaySettings(normalized) : ICExpandedDisplaySettings(normalized);
}

/* No path standardization or realpath: only Darwin's system /var alias may be
 * rewritten. O_NOFOLLOW_ANY rejects symlinks in EVERY component with one open,
 * without requiring read access to the container's shared ancestor directories. */
static int ICOpenRemoteRootPath(const char *path, size_t length) {
    if (!path || length < 2 || path[0] != '/' || memchr(path, '\0', length) || path[length] != '\0') {
        errno = EINVAL; return -1;
    }
    size_t start = 1;
    for (size_t end = 1; end <= length; end++) {
        if (end != length && path[end] != '/') continue;
        size_t count = end - start;
        if (!count || (count == 1 && path[start] == '.') ||
            (count == 2 && path[start] == '.' && path[start + 1] == '.')) {
            errno = EINVAL; return -1;
        }
        start = end + 1;
    }
    char canonical[PATH_MAX];
    if (length >= 5 && memcmp(path, "/var/", 5) == 0) {
        if (length > sizeof(canonical) - 9) { errno = ENAMETOOLONG; return -1; }
        memcpy(canonical, "/private", 8);
        memcpy(canonical + 8, path, length + 1);
        path = canonical;
    }
#if defined(O_NOFOLLOW_ANY)
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) < 0) { int saved = errno; close(fd); errno = saved; return -1; }
    if (!S_ISDIR(st.st_mode)) { close(fd); errno = ENOTDIR; return -1; }
    return fd;
#else
    /* Never retry with weaker flags, including when an older SDK omits ANY. */
    errno = ENOTSUP; return -1;
#endif
}
/* This shape/relationship check is NOT authorization by UUID. Its only
 * production caller supplies Foundation's own process home and cache URL,
 * behind the main-thread/process/bundle gate, never getenv("HOME") or a path
 * argument. Normalize ONLY the system /var alias; reject every other spelling. */
static BOOL ICOwnHomeApplicationShape(const char *home) {
    if (!home) return NO;
    if (!strncmp(home, "/private/var/", 13)) home += 8;
    const char *parent = "/var/mobile/Containers/Data/Application/";
    size_t prefix = strlen(parent), homeLength = strlen(home);
    if (homeLength != prefix + 36 || strncmp(home, parent, prefix)) return NO;
    for (size_t i = 0; i < 36; i++) {
        char c = home[prefix + i];
        if (i == 8 || i == 13 || i == 18 || i == 23) { if (c != '-') return NO; }
        else if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f'))) return NO;
    }
    return YES;
}
static BOOL ICCanonicalOwnCache(const char *home, const char *cache, char result[PATH_MAX]) {
    if (!ICOwnHomeApplicationShape(home) || !cache) return NO;
    if (!strncmp(home, "/private/var/", 13)) home += 8;
    if (!strncmp(cache, "/private/var/", 13)) cache += 8;
    size_t homeLength = strlen(home);
    if (strlen(cache) != homeLength + strlen("/Library/Caches") ||
        strncmp(cache, home, homeLength) || strcmp(cache + homeLength, "/Library/Caches")) return NO;
    if (strlen(cache) + 9 > PATH_MAX) return NO;
    memcpy(result, "/private", 8);
    strcpy(result + 8, cache);
    return YES;
}
static int ICOpenPinnedOwnCache(const char *path, size_t length, const struct stat *pin) {
    int fd = ICOpenRemoteRootPath(path, length);
    if (fd < 0) return -1;
    struct stat st;
    int error = 0;
    if (fstat(fd, &st) < 0) error = errno;
    else if (!S_ISDIR(st.st_mode)) error = ENOTDIR;
    else if (st.st_uid != geteuid()) error = EPERM;
    else if (pin && (st.st_dev != pin->st_dev || st.st_ino != pin->st_ino)) error = ESTALE;
    if (error) { close(fd); errno = error; return -1; }
    return fd;
}
BOOL ICUseExpandedRemoteStore(void) {
    unsigned gate = ICOCNotAttempted;
    if (!NSThread.isMainThread) gate = ICOCThread;
    else if (![NSProcessInfo.processInfo.processName isEqualToString:@"MediaRemoteUI"]) gate = ICOCProcess;
    else if (![NSBundle.mainBundle.bundleIdentifier.lowercaseString isEqualToString:@"com.apple.mediaremoteui"]) gate = ICOCBundle;
    NSTimeInterval wall = NSDate.date.timeIntervalSince1970;
    pthread_mutex_lock(&ICOwnCacheMutex);
    ICOwnCacheInitStatus status = {0};
    status.timestamp = isfinite(wall) && wall > 0 && wall <= UINT32_MAX ? (uint32_t)wall : 0;
    status.stage = gate;
    status.attempts = (gate == ICOCNotAttempted && ICOwnCacheFD < 0 &&
        ICOwnCacheLastInitialization.attempts < ICOC_MAX_ATTEMPTS) ?
        ICOwnCacheLastInitialization.attempts + 1 : ICOwnCacheLastInitialization.attempts;
    BOOL valid = NO;
    int fd = -1;
    if (gate != ICOCNotAttempted) goto finished;
    if (ICOwnCacheFD >= 0) {
        status.stage = ICOCAlreadyPinned; status.flags = ICOCPinned;
        valid = YES; goto finished; /* Never close or re-pin this identity. */
    }
    @try {
        do {
            NSString *home = NSHomeDirectory();
            if (!home.length) { status.stage = ICOCHomeUnavailable; break; }
            NSError *foundationError = nil;
            NSURL *url = [NSFileManager.defaultManager URLForDirectory:NSCachesDirectory
                inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:&foundationError];
            if (!url.isFileURL || !url.path.length) {
                status.stage = ICOCCacheURL;
                status.error = ICOCErrorOther;
                /* Foundation descriptions may contain paths. Never publish them.
                 * No errno is fabricated for a non-syscall failure. */
                if ([foundationError.domain isEqualToString:NSPOSIXErrorDomain])
                    status.error = ICOCClassifyErrno((int)foundationError.code);
                break;
            }
            status.flags |= ICOCCacheURLPresent;
            NSString *cache = url.path;
            const char *homePath = home.UTF8String, *cachePath = cache.UTF8String;
            if (!homePath || !cachePath || strlen(homePath) != [home lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ||
                strlen(cachePath) != [cache lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) {
                status.stage = ICOCPathEncoding; status.error = ICOCErrorInvalid; break;
            }
            if (!strcmp(homePath,"/var/mobile") || !strcmp(homePath,"/private/var/mobile"))
                status.flags |= ICOCHomeMobile;
            if (!ICOwnHomeApplicationShape(homePath)) {
                status.stage = ICOCHomeShape; status.error = ICOCErrorInvalid; break;
            }
            status.flags |= ICOCHomeApplication;
            char canonical[PATH_MAX];
            if (!ICCanonicalOwnCache(homePath, cachePath, canonical)) {
                status.stage = ICOCCacheRelationship; status.error = ICOCErrorInvalid; break;
            }
            status.flags |= ICOCCacheRelated;
            if (@available(iOS 15.0, *)) {
                status.stage = ICOCOpen;
                fd = ICOpenRemoteRootPath(canonical, strlen(canonical));
            } else {
                status.stage = ICOCUnsupported; status.error = ICOCErrorUnsupported; break;
            }
            if (fd < 0) {
                int saved = errno; /* Capture the failing call before anything else. */
                status.error = ICOCClassifyErrno(saved); status.flags |= ICOCErrnoKnown;
                if (ICOCCanRetry(status.stage,saved)) status.flags |= ICOCRetryable;
                break;
            }
            struct stat st;
            status.stage = ICOCStat;
            if (fstat(fd, &st) < 0) {
                int saved = errno;
                status.error = ICOCClassifyErrno(saved); status.flags |= ICOCErrnoKnown;
                if (ICOCCanRetry(status.stage,saved)) status.flags |= ICOCRetryable;
                break;
            }
            if (!S_ISDIR(st.st_mode)) { status.stage = ICOCType; status.error = ICOCErrorNotDirectory; break; }
            if (st.st_uid != geteuid()) { status.stage = ICOCOwner; status.error = ICOCErrorDenied; break; }
            status.stage = ICOCIdentity; /* Exact Foundation-derived path before the first pin. */
            NSString *ownPath = [[NSString alloc] initWithUTF8String:canonical];
            NSString *rootPath = [ownPath stringByAppendingPathComponent:@"com.jsxl.islandcanvas.expanded"];
            if (!ownPath || !rootPath) { status.stage = ICOCPathEncoding; status.error = ICOCErrorInvalid; break; }
            ICOwnCache = ownPath; ICOwnCachePin = st;
            ICOwnCacheFD = fd; fd = -1;
            ICRoot = [rootPath copy]; ICRemoteStore = YES;
            status.stage = ICOCReady; status.flags |= ICOCPinned; valid = YES;
        } while (0);
    } @catch (__unused NSException *exception) {
        status.stage = ICOCException; status.error = ICOCErrorOther;
        status.flags &= ~(unsigned)ICOCRetryable;
    }
finished:
    if (fd >= 0) close(fd);
    ICOwnCacheLastInitialization = status;
    pthread_mutex_unlock(&ICOwnCacheMutex);
    return valid;
}
ICOwnCacheInitStatus ICExpandedOwnCacheInitializationStatus(void) {
    pthread_mutex_lock(&ICOwnCacheMutex);
    ICOwnCacheInitStatus status = ICOwnCacheLastInitialization;
    pthread_mutex_unlock(&ICOwnCacheMutex);
    return status;
}
NSString *ICExpandedOwnCachePath(void) {
    pthread_mutex_lock(&ICOwnCacheMutex);
    NSString *path = ICOwnCacheFD >= 0 ? [ICOwnCache copy] : nil;
    pthread_mutex_unlock(&ICOwnCacheMutex);
    return path;
}
int ICOpenExpandedOwnCache(void) {
    pthread_mutex_lock(&ICOwnCacheMutex);
    int fd = -1;
    if (ICOwnCacheFD < 0) errno = EPERM;
    else if (@available(iOS 15.0, *)) {
        fd = ICOpenPinnedOwnCache(ICOwnCache.fileSystemRepresentation,
            [ICOwnCache lengthOfBytesUsingEncoding:NSUTF8StringEncoding], &ICOwnCachePin);
    } else errno = ENOTSUP;
    int error = errno;
    pthread_mutex_unlock(&ICOwnCacheMutex);
    errno = error;
    return fd;
}
static int ICOpenRemoteRoot(NSError **error) {
    int caches = ICOpenExpandedOwnCache();
    int root = caches < 0 ? -1 : openat(caches, "com.jsxl.islandcanvas.expanded",
        O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    int saved = errno;
    if (caches >= 0) close(caches);
    if (root >= 0) {
        struct stat st;
        if (fstat(root, &st) < 0) saved = errno;
        else if (!S_ISDIR(st.st_mode)) saved = ENOTDIR;
        else if (st.st_uid != geteuid() || (st.st_mode & 07777) != 0700) saved = EPERM;
        else return root;
        close(root); root = -1;
    }
    errno = saved;
    ICPosixFail(error, @"Open remote media directory");
    return root;
}

/* All store operations serialize in-process, then flock across Preferences and
 * SpringBoard. Heavy import validation happens in an invisible staging folder
 * outside this lock; commit, rename, delete and settings writes take the lock. */
static BOOL ICWithStore(BOOL (^body)(int rootFD, NSError **error), NSError **error) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.jsxl.islandcanvas.store", DISPATCH_QUEUE_SERIAL); });
    __block BOOL success = NO;
    __block NSError *failure = nil;
    dispatch_sync(queue, ^{
        int root;
        int lock;
        if (ICRemoteStore) {
            /* The bridge owns creation/publication. Reads must not create the
             * root or its lock, even on an absent/invalid first snapshot. */
            root = ICOpenRemoteRoot(&failure);
            if (root < 0) return;
            lock = openat(root, ".lock", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
        } else {
            if (mkdir(ICRoot.fileSystemRepresentation, 0700) < 0 && errno != EEXIST) {
                ICPosixFail(&failure, @"Create media directory"); return;
            }
            root = open(ICRoot.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (root < 0) { ICPosixFail(&failure, @"Open media directory"); return; }
            lock = openat(root, ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
        }
        struct stat st;
        if (lock < 0) { ICPosixFail(&failure, @"Open library lock"); close(root); return; }
        if (fstat(lock, &st) < 0 || !S_ISREG(st.st_mode) || (ICRemoteStore && st.st_nlink != 1)) {
            ICFail(&failure, 1, @"Invalid library lock."); close(lock); close(root); return;
        }
        int result;
        do { result = flock(lock, LOCK_EX); } while (result < 0 && errno == EINTR);
        if (result < 0) ICPosixFail(&failure, @"Lock media library");
        else {
            success = body(root, &failure);
            flock(lock, LOCK_UN);
        }
        close(lock); close(root);
    });
    if (!success && error) *error = failure ?: [NSError errorWithDomain:@"com.jsxl.islandcanvas.media"
        code:1 userInfo:@{NSLocalizedDescriptionKey:@"Media operation failed."}];
    return success;
}
static int ICOpenLibrary(int root, BOOL create, NSError **error) {
    if (create && mkdirat(root, "Library", 0700) < 0 && errno != EEXIST) {
        ICPosixFail(error, @"Create library"); return -1;
    }
    int fd = openat(root, "Library", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0 && error) ICPosixFail(error, @"Open library");
    return fd;
}
static BOOL ICFileStat(int dir, NSString *name, NSUInteger limit, struct stat *out, NSError **error) {
    struct stat st;
    if (fstatat(dir, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) < 0)
        return ICPosixFail(error, @"Inspect library file");
    if (!S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size <= 0 || (uint64_t)st.st_size > limit)
        return ICFail(error, 2, @"Library file is not a bounded, private regular file.");
    if (out) *out = st;
    return YES;
}
static NSData *ICDataAt(int dir, NSString *name, NSUInteger limit, BOOL mapped, NSError **error) {
    int fd = openat(dir, name.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) { ICPosixFail(error, @"Read library file"); return nil; }
    struct stat st;
    if (fstat(fd, &st) < 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size <= 0 || (uint64_t)st.st_size > limit) {
        close(fd); ICFail(error, 2, @"Invalid or oversized library file."); return nil;
    }
    NSUInteger length = (NSUInteger)st.st_size;
    if (mapped) {
        void *bytes = mmap(NULL, length, PROT_READ, MAP_PRIVATE, fd, 0);
        close(fd);
        if (bytes == MAP_FAILED) { ICPosixFail(error, @"Map media file"); return nil; }
        return [[NSData alloc] initWithBytesNoCopy:bytes length:length
            deallocator:^(void *buffer, NSUInteger size) { munmap(buffer, size); }];
    }
    NSMutableData *data = [NSMutableData dataWithLength:length];
    NSUInteger offset = 0;
    while (offset < length) {
        ssize_t n = read(fd, (uint8_t *)data.mutableBytes + offset, length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { close(fd); ICFail(error, 3, @"Incomplete library file."); return nil; }
        offset += (NSUInteger)n;
    }
    close(fd);
    return data;
}

static BOOL ICWriteAll(int fd, const void *buffer, NSUInteger length, NSError **error) {
    const uint8_t *bytes = buffer;
    while (length) {
        ssize_t n = write(fd, bytes, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return ICPosixFail(error, @"Write library file");
        bytes += n; length -= (NSUInteger)n;
    }
    return YES;
}
static BOOL ICAtomicData(int dir, NSString *name, NSData *data, NSError **error) {
    NSString *temp = [@".tmp-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(dir, temp.fileSystemRepresentation,
        O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return ICPosixFail(error, @"Create atomic file");
    BOOL ok = ICWriteAll(fd, data.bytes, data.length, error);
    if (ok && fsync(fd) < 0) ok = ICPosixFail(error, @"Synchronize file");
    close(fd);
    if (ok && renameat(dir, temp.fileSystemRepresentation, dir, name.fileSystemRepresentation) < 0)
        ok = ICPosixFail(error, @"Commit atomic file");
    if (!ok) unlinkat(dir, temp.fileSystemRepresentation, 0);
    else (void)fsync(dir); /* Some iOS filesystems do not support directory fsync. */
    return ok;
}
static NSDictionary *ICPlistAt(int dir, NSString *name) {
    NSData *data = ICDataAt(dir, name, ICMaxPlistBytes, NO, NULL);
    id value = data ? [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
static BOOL ICAtomicPlist(int dir, NSString *name, NSDictionary *dict, NSError **error) {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data) return NO;
    if (data.length > ICMaxPlistBytes) return ICFail(error, 4, @"Property list is too large.");
    return ICAtomicData(dir, name, data, error);
}
static NSDictionary *ICSettingsLocked(int root) {
    return ICNormalizeSettings(ICPlistAt(root, @"settings.plist") ?: ICDefaults());
}
// BEGIN PORTABLE IMAGE-ONLY MEDIA HELPERS
static int ICMediaBytesAllowed(uint64_t length) {
    return length > 0 && length <= ICMaxFileBytes;
}
/* A closed set matching the existing ImageIO UTI map. No extension-based
 * decoder selection and no AVFoundation fallback, including renamed movies. */
static int ICMediaEncodedType(const unsigned char *bytes, size_t length) {
    if (!bytes || !ICMediaBytesAllowed(length)) return 0;
    if (length >= 8 && !memcmp(bytes, "\211PNG\r\n\032\n", 8)) return 2;
    if (length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff) return 1;
    if (length >= 10 && (!memcmp(bytes, "GIF87a", 6) || !memcmp(bytes, "GIF89a", 6))) return 3;
    if (length >= 8 && (!memcmp(bytes, "II\052\000", 4) || !memcmp(bytes, "MM\000\052", 4))) return 6;
    if (length >= 26 && !memcmp(bytes, "BM", 2)) return 7;
    if (length >= 12 && !memcmp(bytes, "RIFF", 4) && !memcmp(bytes + 8, "WEBP", 4)) return 8;
    if (length >= 16 && !memcmp(bytes + 4, "ftyp", 4)) {
        uint32_t box = ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) |
            ((uint32_t)bytes[2] << 8) | bytes[3];
        if (box < 16 || box > length || (box & 3)) return 0;
        int heif = 0;
        for (size_t i = 8; i + 4 <= box; i += 4) {
            if (i == 12) continue; // minor_version is not a compatible brand.
            if (!memcmp(bytes + i, "heic", 4) || !memcmp(bytes + i, "heix", 4) ||
                !memcmp(bytes + i, "hevc", 4) || !memcmp(bytes + i, "hevx", 4)) return 4;
            if (!memcmp(bytes + i, "mif1", 4) || !memcmp(bytes + i, "msf1", 4)) heif = 5;
        }
        return heif;
    }
    return 0;
}
// END PORTABLE IMAGE-ONLY MEDIA HELPERS

static NSString *ICFileKind(id filename) {
    if (![filename isKindOfClass:NSString.class]) return nil;
    static NSDictionary *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{ @"media.jpg":@"image", @"media.png":@"image", @"media.heic":@"image",
            @"media.heif":@"image", @"media.tif":@"image", @"media.bmp":@"image",
            @"media.webp":@"image", @"media.gif":@"gif" };
    });
    return names[filename];
}
static BOOL ICImageAssetManifest(NSDictionary *asset) {
    if (![asset isKindOfClass:NSDictionary.class]) return NO;
    NSString *kind = ICFileKind(asset[@"filename"]);
    return kind && [kind isEqual:asset[@"kind"]] &&
        (!asset[@"type"] || [kind isEqual:asset[@"type"]]);
}
static NSDictionary *ICMetadataAt(int library, NSString *assetID) {
    if (!ICUUID(assetID)) return nil;
    int dir = openat(library, assetID.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dir < 0) return nil;
    NSDictionary *raw = ICPlistAt(dir, @"metadata.plist");
    NSString *name = ICName(raw[@"name"]), *kind = ICFileKind(raw[@"filename"]);
    id number = raw[@"duration"];
    double duration = [number isKindOfClass:NSNumber.class] ? [number doubleValue] : NAN;
    double maximum = [kind isEqualToString:@"gif"] ? ICMaxGIFDuration : 0;
    BOOL valid = [ICUUID(raw[@"id"]) isEqualToString:assetID] && name && ICImageAssetManifest(raw) &&
        isfinite(duration) && duration >= 0 && duration <= maximum &&
        ([kind isEqualToString:@"image"] ? duration == 0 : duration > 0) &&
        ICFileStat(dir, raw[@"filename"], ICMaxFileBytes, NULL, NULL);
    close(dir);
    if (!valid) return nil;
    return @{ @"id":assetID, @"name":name, @"filename":raw[@"filename"],
        @"kind":kind, @"duration":@(duration) };
}
static NSDictionary *ICAssetLocked(int root, NSString *assetID) {
    int library = ICOpenLibrary(root, NO, NULL);
    if (library < 0) return nil;
    NSDictionary *asset = ICMetadataAt(library, assetID);
    close(library); return asset;
}
static NSArray<NSString *> *ICLibraryIDs(int library) {
    DIR *dir = fdopendir(dup(library));
    if (!dir) return @[];
    NSMutableArray *ids = [NSMutableArray array];
    struct dirent *entry;
    NSUInteger visited = 0;
    while ((entry = readdir(dir)) && visited++ < 4096) {
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        NSString *uuid = ICUUID(name);
        if (uuid) [ids addObject:uuid];
        if (ids.count >= ICMaxLibraryItems) break;
    }
    closedir(dir); return ids;
}
/* Never traverse a symlink during cleanup. Depth and entry counts are bounded;
 * unexpectedly complex directories remain invisible rather than traversed. */
static BOOL ICRemoveDirectory(int parent, const char *name, NSUInteger depth) {
    if (depth > 4) return NO;
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return NO;
    DIR *dir = fdopendir(dup(fd));
    BOOL ok = dir != NULL;
    NSUInteger count = 0;
    struct dirent *entry;
    while (dir && (entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        if (++count > 256) { ok = NO; break; }
        struct stat st;
        if (fstatat(fd, entry->d_name, &st, AT_SYMLINK_NOFOLLOW) < 0) { ok = NO; continue; }
        if (S_ISDIR(st.st_mode)) {
            if (!ICRemoveDirectory(fd, entry->d_name, depth + 1)) ok = NO;
        } else if (unlinkat(fd, entry->d_name, 0) < 0) ok = NO;
    }
    if (dir) closedir(dir);
    close(fd);
    return ok && unlinkat(parent, name, AT_REMOVEDIR) == 0;
}
static void ICNotify(void) { (void)notify_post(ICSettingsNotification.UTF8String); }
static NSCache<NSString *, UIImage *> *ICThumbnailCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new]; cache.countLimit = 64; cache.totalCostLimit = 8u * 1024u * 1024u;
    });
    return cache;
}
static NSUInteger ICImageCost(UIImage *image) {
    return image.CGImage ? CGImageGetBytesPerRow(image.CGImage) * CGImageGetHeight(image.CGImage) : 0;
}

NSString *ICRootDirectoryPath(void) {
    return [ICRoot copy];
}
NSString *ICRootDirectory(void) {
    if (!ICRemoteStore)
        ICWithStore(^BOOL(int root, NSError **error) { (void)root; (void)error; return YES; }, NULL);
    return ICRootDirectoryPath();
}
NSDictionary *ICReadSettings(void) {
    __block NSDictionary *settings = ICDefaults();
    ICWithStore(^BOOL(int root, NSError **error) { (void)error; settings = ICSettingsLocked(root); return YES; }, NULL);
    return settings;
}
BOOL ICWriteSettings(NSDictionary *settings, NSError **error) {
    if (![settings isKindOfClass:NSDictionary.class]) return ICFail(error, 5, @"Settings must be a dictionary.");
    NSDictionary *input = [settings copy];
    BOOL ok = ICWithStore(^BOOL(int root, NSError **inner) {
        NSMutableDictionary *merged = [ICSettingsLocked(root) mutableCopy];
        [merged addEntriesFromDictionary:input];
        NSMutableDictionary *normalized = [ICNormalizeSettings(merged) mutableCopy];
        NSString *selected = normalized[@"selectedID"];
        if (selected.length && !ICAssetLocked(root, selected)) normalized[@"selectedID"] = @"";
        NSString *expandedSelected = normalized[@"expandedSelectedID"];
        if (expandedSelected.length && !ICAssetLocked(root, expandedSelected)) normalized[@"expandedSelectedID"] = @"";
        NSString *expandedRightSelected = normalized[@"expandedRightSelectedID"];
        if (expandedRightSelected.length && !ICAssetLocked(root, expandedRightSelected)) normalized[@"expandedRightSelectedID"] = @"";
        return ICAtomicPlist(root, @"settings.plist", normalized, inner);
    }, error);
    if (ok) ICNotify();
    return ok;
}
NSArray<NSDictionary *> *ICReadLibrary(void) {
    __block NSMutableArray *items = [NSMutableArray array];
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error;
        int library = ICOpenLibrary(root, NO, NULL);
        if (library < 0) return YES;
        for (NSString *assetID in ICLibraryIDs(library)) {
            @autoreleasepool {
                NSDictionary *item = ICMetadataAt(library, assetID);
                if (item) [items addObject:item];
            }
        }
        close(library); return YES;
    }, NULL);
    [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult r = [a[@"name"] localizedStandardCompare:b[@"name"]];
        return r == NSOrderedSame ? [a[@"id"] compare:b[@"id"]] : r;
    }];
    return [items copy];
}
NSDictionary *ICSelectedAsset(void) {
    __block NSDictionary *asset = nil;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error; asset = ICAssetLocked(root, ICSettingsLocked(root)[@"selectedID"]); return YES;
    }, NULL);
    return asset;
}
NSDictionary *ICSelectedExpandedAsset(void) {
    __block NSDictionary *asset = nil;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error; asset = ICAssetLocked(root, ICSettingsLocked(root)[@"expandedSelectedID"]); return YES;
    }, NULL);
    return asset;
}
NSDictionary *ICSelectedExpandedRightAsset(void) {
    __block NSDictionary *asset = nil;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error; asset = ICAssetLocked(root, ICSettingsLocked(root)[@"expandedRightSelectedID"]); return YES;
    }, NULL);
    return asset;
}
NSString *ICAssetPath(NSDictionary *asset) {
    NSString *assetID = [asset isKindOfClass:NSDictionary.class] ? ICUUID(asset[@"id"]) : nil;
    if (!assetID) return nil;
    __block NSString *path = nil;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error;
        NSDictionary *stored = ICAssetLocked(root, assetID);
        if (stored) path = [[ICRoot stringByAppendingPathComponent:@"Library"]
            stringByAppendingPathComponent:[assetID stringByAppendingPathComponent:stored[@"filename"]]];
        return YES;
    }, NULL);
    return path;
}

static UIImage *ICDecodeThumbnail(CGImageSourceRef source, NSUInteger index) {
    NSDictionary *options = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (id)kCGImageSourceThumbnailMaxPixelSize:@(ICThumbnailPixels),
        (id)kCGImageSourceShouldCacheImmediately:@YES };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(source, index, (__bridge CFDictionaryRef)options);
    if (!cg) return nil;
    UIImage *image = nil;
    if (CGImageGetWidth(cg) <= ICThumbnailPixels && CGImageGetHeight(cg) <= ICThumbnailPixels)
        image = [UIImage imageWithCGImage:cg scale:1 orientation:UIImageOrientationUp];
    CGImageRelease(cg);
    return image; /* No opaque bitmap context or JPEG conversion: alpha survives. */
}
// BEGIN PORTABLE THUMBNAIL RECOVERY READER
static int ICThumbnailStatAllowed(const struct stat *st) {
    return S_ISREG(st->st_mode) && st->st_nlink == 1 && st->st_size > 0 &&
        (uint64_t)st->st_size <= ICMaxFileBytes;
}
static int ICThumbnailSameFile(const struct stat *a, const struct stat *b) {
#ifdef __APPLE__
    int timesEqual = a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec &&
        a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec &&
        a->st_ctimespec.tv_sec == b->st_ctimespec.tv_sec &&
        a->st_ctimespec.tv_nsec == b->st_ctimespec.tv_nsec;
#else
    int timesEqual = a->st_mtim.tv_sec == b->st_mtim.tv_sec &&
        a->st_mtim.tv_nsec == b->st_mtim.tv_nsec &&
        a->st_ctim.tv_sec == b->st_ctim.tv_sec &&
        a->st_ctim.tv_nsec == b->st_ctim.tv_nsec;
#endif
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino &&
        a->st_size == b->st_size && a->st_mode == b->st_mode &&
        a->st_uid == b->st_uid && a->st_gid == b->st_gid &&
        a->st_nlink == b->st_nlink && timesEqual;
}
// The caller pins the manifest/file stat under the store lock and opens with
// O_NOFOLLOW. Copy (never mmap) so a later truncate cannot fault ImageIO.
static void *ICThumbnailReadFD(int fd, const struct stat *expected, size_t *length) {
    *length = 0;
    struct stat before, after;
    if (fstat(fd, &before) != 0 || !ICThumbnailStatAllowed(&before) ||
        !ICThumbnailSameFile(expected, &before)) return NULL;
    size_t size = (size_t)before.st_size;
    unsigned char *bytes = malloc(size);
    if (!bytes) return NULL;
    size_t offset = 0;
    while (offset < size) {
        ssize_t count = read(fd, bytes + offset, size - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { free(bytes); return NULL; }
        offset += (size_t)count;
    }
    unsigned char extra;
    ssize_t end;
    do { end = read(fd, &extra, 1); } while (end < 0 && errno == EINTR);
    if (end != 0 || fstat(fd, &after) != 0 || !ICThumbnailStatAllowed(&after) ||
        !ICThumbnailSameFile(&before, &after)) { free(bytes); return NULL; }
    *length = size;
    return bytes;
}
// END PORTABLE THUMBNAIL RECOVERY READER

static NSString *ICImageFilename(CGImageSourceRef source);
static BOOL ICDimensions(NSDictionary *props, BOOL gif, NSError **error);
static BOOL ICImageSignatureMatches(NSData *data, NSString *filename);
static UIImage *ICThumbnailDecodeData(NSData *data, NSDictionary *original) {
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
    if (!source) return nil;
    size_t count = CGImageSourceGetCount(source);
    BOOL gif = [original[@"kind"] isEqualToString:@"gif"];
    NSString *filename = original ? original[@"filename"] : @"media.png";
    BOOL valid = [ICImageFilename(source) isEqualToString:filename] &&
        ICImageSignatureMatches(data, filename) && count > 0 && count <= ICMaxGIFFrames &&
        (gif || count == 1) && CGImageSourceGetStatus(source) == kCGImageStatusComplete &&
        CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete &&
        ICDimensions(CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL)), gif, NULL);
    UIImage *image = valid ? ICDecodeThumbnail(source, 0) : nil;
    CFRelease(source);
    return image;
}
UIImage *ICAssetThumbnail(NSDictionary *asset) {
    NSString *assetID = [asset isKindOfClass:NSDictionary.class] ? ICUUID(asset[@"id"]) : nil;
    if (!assetID) return nil;
    NSCache<NSString *, UIImage *> *cache = ICThumbnailCache();
    UIImage *image = [cache objectForKey:assetID];
    if (image) return image; // Repeated list renders do no store or ImageIO work.
    __block NSDictionary *stored = nil;
    __block NSData *data = nil;
    __block struct stat originalStat = {0};
    __block BOOL pinned = NO;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error;
        stored = ICAssetLocked(root, assetID);
        if (!stored || [cache objectForKey:assetID]) return YES;
        int library = ICOpenLibrary(root, NO, NULL);
        int dir = library >= 0 ? openat(library, assetID.fileSystemRepresentation,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
        if (dir >= 0) {
            pinned = ICFileStat(dir, stored[@"filename"], ICMaxFileBytes, &originalStat, NULL);
            data = ICDataAt(dir, @"thumbnail.png", ICMaxThumbnailBytes, NO, NULL);
            close(dir);
        }
        if (library >= 0) close(library);
        return YES;
    }, NULL);
    if (!stored || !pinned) return [cache objectForKey:assetID];
    image = [cache objectForKey:assetID];
    if (image) return image;
    // ImageIO always runs outside ICWithStore. A readable but broken PNG is a
    // cache miss too; do not open/read/map the original on a thumbnail hit.
    image = ICThumbnailDecodeData(data, nil);
    if (image) {
        [cache setObject:image forKey:assetID cost:ICImageCost(image)];
        return image;
    }
    __block int input = -1;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error;
        if (![ICAssetLocked(root, assetID) isEqualToDictionary:stored]) return YES;
        int library = ICOpenLibrary(root, NO, NULL);
        int dir = library >= 0 ? openat(library, assetID.fileSystemRepresentation,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
        if (dir >= 0) {
            input = openat(dir, [stored[@"filename"] fileSystemRepresentation],
                O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
            close(dir);
        }
        if (library >= 0) close(library);
        return YES;
    }, NULL);
    if (input < 0) return nil;
    size_t length = 0;
    void *bytes = ICThumbnailReadFD(input, &originalStat, &length);
    close(input);
    NSData *original = bytes ? [[NSData alloc] initWithBytesNoCopy:bytes length:length freeWhenDone:YES] : nil;
    image = ICThumbnailDecodeData(original, stored);
    if (!image) return nil;
    // Reject deletion, replacement or a changed manifest while read/decode was
    // off-lock. Recovered PNGs stay in memory; never rewrite the user's store.
    __block BOOL current = NO;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error;
        if (![ICAssetLocked(root, assetID) isEqualToDictionary:stored]) return YES;
        int library = ICOpenLibrary(root, NO, NULL);
        int dir = library >= 0 ? openat(library, assetID.fileSystemRepresentation,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
        if (dir >= 0) {
            struct stat after;
            current = ICFileStat(dir, stored[@"filename"], ICMaxFileBytes, &after, NULL) &&
                ICThumbnailSameFile(&originalStat, &after);
            close(dir);
        }
        if (library >= 0) close(library);
        if (current) [cache setObject:image forKey:assetID cost:ICImageCost(image)];
        return YES;
    }, NULL);
    return current ? image : nil;
}

static NSString *ICImageFilename(CGImageSourceRef source) {
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    if (!type) return nil;
    static NSDictionary *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        types = @{ @"public.jpeg":@"media.jpg", @"public.png":@"media.png",
            @"public.heic":@"media.heic", @"public.heif":@"media.heif",
            @"public.tiff":@"media.tif", @"com.microsoft.bmp":@"media.bmp",
            @"org.webmproject.webp":@"media.webp", @"com.compuserve.gif":@"media.gif" };
    });
    return types[type];
}
static BOOL ICDimensions(NSDictionary *props, BOOL gif, NSError **error) {
    id w = props[(id)kCGImagePropertyPixelWidth], h = props[(id)kCGImagePropertyPixelHeight];
    double width = [w isKindOfClass:NSNumber.class] ? [w doubleValue] : 0;
    double height = [h isKindOfClass:NSNumber.class] ? [h doubleValue] : 0;
    double side = gif ? 4096 : 16384, pixels = gif ? 16777216 : 40000000;
    if (!isfinite(width) || !isfinite(height) || width < 1 || height < 1 ||
        width > side || height > side || width * height > pixels)
        return ICFail(error, 6, @"Image dimensions exceed the decoding limits.");
    return YES;
}
static NSArray<NSNumber *> *ICFrameDurations(CGImageSourceRef source, BOOL (^cancelled)(void), NSError **error) {
    size_t count = CGImageSourceGetCount(source);
    if (!count || count > ICMaxGIFFrames) {
        ICFail(error, 7, @"GIF must contain between 1 and 1000 frames."); return nil;
    }
    NSMutableArray *durations = [NSMutableArray arrayWithCapacity:count];
    double total = 0, decodedPixels = 0;
    for (size_t i = 0; i < count; ++i) {
        @autoreleasepool {
            if (cancelled && cancelled()) { ICFail(error, 8, @"Loading cancelled."); return nil; }
            if (CGImageSourceGetStatusAtIndex(source, i) != kCGImageStatusComplete) {
                ICFail(error, 9, @"GIF contains incomplete frame data."); return nil;
            }
            NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, i, NULL));
            if (!ICDimensions(props, YES, error)) return nil;
            decodedPixels += [props[(id)kCGImagePropertyPixelWidth] doubleValue] * [props[(id)kCGImagePropertyPixelHeight] doubleValue];
            if (!isfinite(decodedPixels) || decodedPixels > 256000000.0) {
                ICFail(error, 28, @"GIF exceeds the cumulative source-pixel budget (256 million)."); return nil;
            }
            id gifValue = props[(id)kCGImagePropertyGIFDictionary];
            NSDictionary *gif = [gifValue isKindOfClass:NSDictionary.class] ? gifValue : @{};
            id raw = gif[(id)kCGImagePropertyGIFUnclampedDelayTime];
            double delay = [raw isKindOfClass:NSNumber.class] ? [raw doubleValue] : 0;
            if (!isfinite(delay) || delay <= 0) {
                raw = gif[(id)kCGImagePropertyGIFDelayTime];
                delay = [raw isKindOfClass:NSNumber.class] ? [raw doubleValue] : 0;
            }
            if (!isfinite(delay) || delay <= 0) delay = .1;
            /* Preserve valid unclamped delays, including sub-20ms frames. */
            total += delay;
            if (!isfinite(total) || total > ICMaxGIFDuration) {
                ICFail(error, 10, @"GIF duration exceeds one hour."); return nil;
            }
            [durations addObject:@(delay)];
        }
    }
    return durations;
}
static BOOL ICImageSignatureMatches(NSData *data, NSString *filename) {
    int encoded = ICMediaEncodedType(data.bytes, data.length);
    if ([filename isEqualToString:@"media.heic"] || [filename isEqualToString:@"media.heif"])
        return encoded == 4 || encoded == 5; // ImageIO still must identify HEIC/HEIF.
    NSDictionary *codes = @{@"media.jpg":@1, @"media.png":@2, @"media.gif":@3,
        @"media.tif":@6, @"media.bmp":@7, @"media.webp":@8};
    return encoded && [codes[filename] intValue] == encoded;
}
static NSDictionary *ICImageDescription(CGImageSourceRef source, BOOL (^cancelled)(void), NSError **error) {
    NSString *filename = ICImageFilename(source);
    size_t count = CGImageSourceGetCount(source);
    if (!filename || !count || count > ICMaxGIFFrames || CGImageSourceGetStatus(source) != kCGImageStatusComplete) {
        ICFail(error, 11, @"Unsupported, incomplete, or oversized image."); return nil;
    }
    BOOL gif = [filename isEqualToString:@"media.gif"];
    if (!gif && count != 1) {
        ICFail(error, 11, @"Only static images or GIF animation are supported."); return nil;
    }
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    if (!ICDimensions(props, gif, error)) return nil;
    NSArray *delays = gif ? ICFrameDurations(source, cancelled, error) : @[];
    if (!delays) return nil;
    double duration = 0;
    for (NSNumber *delay in delays) duration += delay.doubleValue;
    return @{ @"filename":filename, @"kind":gif ? @"gif" : @"image",
        @"duration":@(duration), @"delays":delays };
}

static BOOL ICCopyInput(int input, int stage, off_t expectedSize, NSError **error) {
    int output = openat(stage, "source.image", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (output < 0) return ICPosixFail(error, @"Create imported media");
    uint8_t buffer[65536];
    NSUInteger copied = 0;
    BOOL ok = YES;
    for (;;) {
        ssize_t n = read(input, buffer, sizeof(buffer));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { ok = ICPosixFail(error, @"Read source media"); break; }
        if (!n) break;
        if ((NSUInteger)n > ICMaxFileBytes - copied) { ok = ICFail(error, 18, @"Image/GIF exceeds 30MB (31457280 bytes)."); break; }
        if (!ICWriteAll(output, buffer, (NSUInteger)n, error)) { ok = NO; break; }
        copied += (NSUInteger)n;
    }
    struct stat after;
    if (ok && (fstat(input, &after) < 0 || after.st_size != expectedSize || copied != (NSUInteger)expectedSize))
        ok = ICFail(error, 19, @"Source media changed while being imported.");
    if (ok && fsync(output) < 0) ok = ICPosixFail(error, @"Synchronize imported media");
    close(output); return ok;
}
static BOOL ICRenameExclusive(int parent, NSString *from, NSString *to, NSError **error) {
#ifdef RENAME_EXCL
    if (renameatx_np(parent, from.fileSystemRepresentation, parent, to.fileSystemRepresentation, RENAME_EXCL) < 0)
        return ICPosixFail(error, @"Commit library directory");
#else
    /* Non-Darwin fallback; every cooperating writer holds the same flock. */
    struct stat st;
    if (fstatat(parent, to.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT)
        return ICFail(error, 20, @"A library item with this identifier already exists.");
    if (renameat(parent, from.fileSystemRepresentation, parent, to.fileSystemRepresentation) < 0)
        return ICPosixFail(error, @"Commit library directory");
#endif
    (void)fsync(parent); return YES;
}

NSDictionary *ICImportAsset(NSURL *fileURL, NSString *displayName, NSError **error) {
    if (![fileURL isKindOfClass:NSURL.class] || !fileURL.isFileURL) {
        ICFail(error, 21, @"Choose a local media file."); return nil;
    }
    int input = open(fileURL.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (input < 0) { ICPosixFail(error, @"Open imported media"); return nil; }
    struct stat st;
    if (fstat(input, &st) < 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || (uint64_t)st.st_size > ICMaxFileBytes) {
        close(input); ICFail(error, 22, @"Image/GIF must be a nonempty regular file, at most 30MB (31457280 bytes)."); return nil;
    }
    NSString *assetID = NSUUID.UUID.UUIDString;
    NSString *stageName = [@".import-" stringByAppendingString:assetID];
    __block int library = -1, stage = -1;
    BOOL created = ICWithStore(^BOOL(int root, NSError **inner) {
        library = ICOpenLibrary(root, YES, inner);
        if (library < 0) return NO;
        if (mkdirat(library, stageName.fileSystemRepresentation, 0700) < 0) return ICPosixFail(inner, @"Create import stage");
        stage = openat(library, stageName.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        return stage >= 0 ? YES : ICPosixFail(inner, @"Open import stage");
    }, error);
    if (!created) {
        close(input);
        if (library >= 0) { ICRemoveDirectory(library, stageName.fileSystemRepresentation, 0); close(library); }
        return nil;
    }
    NSDictionary *result = nil;
    do {
        if (!ICCopyInput(input, stage, st.st_size, error)) break;
        NSData *data = ICDataAt(stage, @"source.image", ICMaxFileBytes, YES, error);
        if (!data || !ICMediaEncodedType(data.bytes, data.length)) {
            ICFail(error, 11, @"Unsupported image/GIF signature; video is not supported."); break;
        }
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
            (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
        NSDictionary *description = nil;
        UIImage *thumbnail = nil;
        if (source) {
            description = ICImageDescription(source, nil, error);
            if (description && !ICImageSignatureMatches(data, description[@"filename"])) {
                ICFail(error, 11, @"Image signature does not match its decoded type."); description = nil;
            }
            if (description) thumbnail = ICDecodeThumbnail(source, 0);
            CFRelease(source);
            if (!description) break;
        } else {
            ICFail(error, 11, @"Only supported static images/GIF are accepted; video is not supported.");
            break;
        }
        if (!thumbnail) { ICFail(error, 23, @"Media preview could not be decoded."); break; }
        NSData *png = UIImagePNGRepresentation(thumbnail);
        if (!png.length || png.length > ICMaxThumbnailBytes) { ICFail(error, 24, @"Media preview exceeds the storage limit."); break; }
        NSString *filename = description[@"filename"];
        if (renameat(stage, "source.image", stage, filename.fileSystemRepresentation) < 0) {
            ICPosixFail(error, @"Name imported media"); break;
        }
        NSString *name = ICName(displayName) ?: ICName(fileURL.lastPathComponent.stringByDeletingPathExtension) ?: @"Untitled";
        NSDictionary *metadata = @{ @"id":assetID, @"name":name, @"filename":filename,
            @"kind":description[@"kind"], @"duration":description[@"duration"] };
        if (!ICAtomicData(stage, @"thumbnail.png", png, error) || !ICAtomicPlist(stage, @"metadata.plist", metadata, error)) break;
        BOOL committed = ICWithStore(^BOOL(int root, NSError **inner) {
            (void)root;
            if (ICLibraryIDs(library).count >= ICMaxLibraryItems) return ICFail(inner, 25, @"The media library is full (1000 items).");
            return ICRenameExclusive(library, stageName, assetID, inner);
        }, error);
        if (!committed) break;
        result = metadata;
        [ICThumbnailCache() setObject:thumbnail forKey:assetID cost:ICImageCost(thumbnail)];
    } while (NO);
    close(input); close(stage);
    if (!result) ICRemoveDirectory(library, stageName.fileSystemRepresentation, 0);
    close(library);
    if (result) ICNotify();
    return result;
}
BOOL ICRenameAsset(NSString *assetID, NSString *name, NSError **error) {
    NSString *uuid = ICUUID(assetID), *clean = ICName(name);
    if (!uuid || !clean) return ICFail(error, 26, @"Invalid media identifier or name.");
    BOOL ok = ICWithStore(^BOOL(int root, NSError **inner) {
        int library = ICOpenLibrary(root, NO, inner);
        if (library < 0) return NO;
        NSDictionary *metadata = ICMetadataAt(library, uuid);
        int dir = metadata ? openat(library, uuid.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
        close(library);
        if (dir < 0) return ICFail(inner, 27, @"The media item no longer exists.");
        NSMutableDictionary *updated = [metadata mutableCopy]; updated[@"name"] = clean;
        BOOL saved = ICAtomicPlist(dir, @"metadata.plist", updated, inner);
        close(dir); return saved;
    }, error);
    if (ok) ICNotify();
    return ok;
}
BOOL ICDeleteAsset(NSString *assetID, NSError **error) {
    return ICDeleteAssetWithCleanup(assetID, nil, error);
}
BOOL ICDeleteAssetWithCleanup(NSString *assetID, BOOL (^cleanup)(NSError **error), NSError **error) {
    NSString *uuid = ICUUID(assetID);
    if (!uuid) return ICFail(error, 26, @"Invalid media identifier.");
    BOOL ok = ICWithStore(^BOOL(int root, NSError **inner) {
        int library = ICOpenLibrary(root, NO, inner);
        if (library < 0) return NO;
        NSString *trash = [@".deleted-" stringByAppendingString:NSUUID.UUID.UUIDString];
        if (!ICMetadataAt(library, uuid)) { close(library); return ICFail(inner, 27, @"The media item no longer exists."); }
        if (!ICRenameExclusive(library, uuid, trash, inner)) { close(library); return NO; }
        NSMutableDictionary *settings = [ICSettingsLocked(root) mutableCopy];
        NSDictionary *originalSettings = [settings copy];
        BOOL selected = [settings[@"selectedID"] isEqualToString:uuid];
        BOOL expandedSelected = [settings[@"expandedSelectedID"] isEqualToString:uuid];
        BOOL expandedRightSelected = [settings[@"expandedRightSelectedID"] isEqualToString:uuid];
        if (selected || expandedSelected || expandedRightSelected) {
            if (selected) settings[@"selectedID"] = @"";
            if (expandedSelected) settings[@"expandedSelectedID"] = @"";
            if (expandedRightSelected) settings[@"expandedRightSelectedID"] = @"";
            if (!ICAtomicPlist(root, @"settings.plist", settings, inner)) {
                (void)renameat(library, trash.fileSystemRepresentation, library, uuid.fileSystemRepresentation);
                close(library); return NO;
            }
        }
        if (cleanup && !cleanup(inner)) {
            // No library API may be called by cleanup: the store lock is held.
            BOOL settingsRestored = !(selected || expandedSelected || expandedRightSelected) ||
                ICAtomicPlist(root, @"settings.plist", originalSettings, NULL);
            BOOL assetRestored = renameat(library, trash.fileSystemRepresentation,
                library, uuid.fileSystemRepresentation) == 0;
            if (!settingsRestored || !assetRestored)
                ICFail(inner, 29, @"删除未完成且回滚失败，请重新读取素材库与所有选择后重试。");
            else if (inner && !*inner) ICFail(inner, 29, @"关联独立选择无法保存，已取消删除。");
            close(library); return NO;
        }
        /* Logical deletion is already committed. A cleanup failure must not
         * resurrect the item or make the caller repeat a successful delete. */
        ICRemoveDirectory(library, trash.fileSystemRepresentation, 0);
        close(library); return YES;
    }, error);
    if (ok) { [ICThumbnailCache() removeObjectForKey:uuid]; ICNotify(); }
    return ok;
}

/* A cancellation ticket crosses worker/main queues; UIView state never does. */
@interface ICMediaTicket : NSObject
@property(atomic) BOOL cancelled;
@end
@implementation ICMediaTicket
@end
@interface ICGIFDecoder : NSObject
@property(nonatomic) CGImageSourceRef source;
@property(nonatomic, copy) NSArray<NSNumber *> *delays;
@property(nonatomic, strong) NSCache<NSNumber *, UIImage *> *frames;
@property(nonatomic) double duration;
- (UIImage *)frameAtIndex:(NSUInteger)index;
@end
@implementation ICGIFDecoder
- (instancetype)init {
    if ((self = [super init])) {
        _frames = [NSCache new]; _frames.countLimit = 8; _frames.totalCostLimit = 2u * 1024u * 1024u;
    }
    return self;
}
- (void)dealloc { if (_source) CFRelease(_source); }
- (UIImage *)frameAtIndex:(NSUInteger)index {
    if (!_source || index >= _delays.count) return nil;
    UIImage *image = [_frames objectForKey:@(index)];
    if (!image) {
        image = ICDecodeThumbnail(_source, index);
        if (image) [_frames setObject:image forKey:@(index) cost:ICImageCost(image)];
    }
    return image;
}
@end
@class ICDisplayProxy;
@interface ICMediaView ()
@property(nonatomic, strong) UIImageView *imageView;
@property(nonatomic, strong) CADisplayLink *displayLink;
@property(nonatomic, strong) NSOperationQueue *decodeQueue;
@property(nonatomic, strong) ICMediaTicket *ticket;
@property(nonatomic, strong) ICGIFDecoder *gif;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) NSUInteger frameIndex;
@property(nonatomic) BOOL framePending;
@property(nonatomic) BOOL applicationActive;
@property(nonatomic) double gifClock;
@property(nonatomic) double lastTimestamp;
- (void)tick:(CADisplayLink *)link;
- (void)updatePlayback;
- (void)updateImageRotation:(BOOL)playing;
@end
@interface ICDisplayProxy : NSObject
@property(nonatomic, weak) ICMediaView *view;
- (void)tick:(CADisplayLink *)link;
@end
@implementation ICDisplayProxy
- (void)tick:(CADisplayLink *)link { [self.view tick:link]; }
@end

@implementation ICMediaView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) [self configureMediaView];
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) [self configureMediaView];
    return self;
}
- (void)configureMediaView {
    _speed = 1; _active = YES; _contentVisible = YES;
    _rotatesImages = NO; _rotationDuration = 8;
    _applicationActive = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    self.clipsToBounds = YES;
    _imageView = [[UIImageView alloc] initWithFrame:self.bounds];
    _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self addSubview:_imageView];
    _decodeQueue = [NSOperationQueue new]; _decodeQueue.maxConcurrentOperationCount = 1;
    _decodeQueue.qualityOfService = NSQualityOfServiceUtility;
    ICDisplayProxy *proxy = [ICDisplayProxy new]; proxy.view = self;
    _displayLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(tick:)];
    _displayLink.preferredFramesPerSecond = 30;
    _displayLink.paused = YES;
    [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(applicationBecameActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(applicationBecameInactive) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(applicationBecameInactive) name:UIApplicationDidEnterBackgroundNotification object:nil];
}
- (void)dealloc {
    _ticket.cancelled = YES;
    [_decodeQueue cancelAllOperations];
    [_displayLink invalidate];
    [_imageView.layer removeAnimationForKey:ICImageRotationAnimationKey];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)applicationBecameActive { self.applicationActive = YES; [self updatePlayback]; }
- (void)applicationBecameInactive { self.applicationActive = NO; [self updatePlayback]; }
- (void)setSpeed:(double)speed {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.speed = speed; }); return; }
    _speed = isfinite(speed) ? fmin(4, fmax(.25, speed)) : 1;
    [self updatePlayback];
}
- (void)setSynchronizedPlayback:(BOOL)synchronizedPlayback {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.synchronizedPlayback = synchronizedPlayback; }); return; }
    if (_synchronizedPlayback == synchronizedPlayback) return;
    if (synchronizedPlayback) (void)ICDecorationSynchronizedPlaybackEpoch();
    else if (_synchronizedPlayback && self.gif.duration > 0) {
        double elapsed = fmax(0, CACurrentMediaTime() - ICDecorationSynchronizedPlaybackEpoch());
        self.gifClock = fmod(elapsed * self.speed, self.gif.duration);
    }
    _synchronizedPlayback = synchronizedPlayback;
    self.lastTimestamp = 0;
    [self updatePlayback];
}
- (void)setRotatesImages:(BOOL)rotatesImages {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.rotatesImages = rotatesImages; }); return; }
    _rotatesImages = rotatesImages; [self updatePlayback];
}
- (void)setRotationDuration:(double)rotationDuration {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.rotationDuration = rotationDuration; }); return; }
    _rotationDuration = isfinite(rotationDuration) ? fmin(30, fmax(2, rotationDuration)) : 8;
    [self updatePlayback];
}
- (void)setActive:(BOOL)active {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.active = active; }); return; }
    _active = active; [self updatePlayback];
}
- (void)setFitMode:(NSInteger)fitMode {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.fitMode = fitMode; }); return; }
    _fitMode = fitMode == 1 ? 1 : 0;
    self.imageView.contentMode = _fitMode ? UIViewContentModeScaleAspectFill : UIViewContentModeScaleAspectFit;
}
- (BOOL)readyToPresent {
    return self.imageView.image != nil;
}
- (void)setContentVisible:(BOOL)contentVisible {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ self.contentVisible = contentVisible; }); return;
    }
    _contentVisible = contentVisible;
    /* Suppress output only; keep the validated image/GIF decoder available. */
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.imageView.layer.opacity = contentVisible ? 1 : 0;
    [CATransaction commit];
}
- (void)notifyContentReadyChanged {
    void (^handler)(void) = self.contentReadyChanged;
    if (handler) handler();
}
- (void)setHidden:(BOOL)hidden {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.hidden = hidden; }); return; }
    [super setHidden:hidden]; [self updatePlayback];
}
- (void)setAlpha:(CGFloat)alpha {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.alpha = alpha; }); return; }
    [super setAlpha:alpha]; [self updatePlayback];
}
- (void)didMoveToWindow { [super didMoveToWindow]; [self updatePlayback]; }
- (void)didMoveToSuperview { [super didMoveToSuperview]; [self updatePlayback]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    [self updatePlayback];
}
- (BOOL)shouldPlay {
    /* SpringBoard owns system overlays while ordinary apps are foreground.
     * Its UIApplication state is not a reliable visibility signal. The runtime
     * explicitly controls active and clears views on lock; ordinary Settings
     * previews still stop as soon as their application becomes inactive. */
    static BOOL systemRenderer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        systemRenderer = [NSBundle.mainBundle.bundleIdentifier isEqual:@"com.apple.springboard"] &&
            [NSProcessInfo.processInfo.processName isEqual:@"SpringBoard"];
    });
    if (!self.active || (!self.applicationActive && !systemRenderer) ||
        !self.window || CGRectIsEmpty(self.bounds)) return NO;
    for (UIView *v = self; v; v = v.superview) if (v.hidden || v.alpha <= .001) return NO;
    return YES;
}
- (void)updateImageRotation:(BOOL)playing {
    CALayer *layer = self.imageView.layer;
    if (!self.rotatesImages || !playing || !self.imageView.image ||
        self.imageView.hidden) {
        [layer removeAnimationForKey:ICImageRotationAnimationKey];
        return;
    }
    /* Never change the model transform: removing our key restores the artwork.
     * Only the content layer rotates; the container and its safety clip do not. */
    double duration = self.rotationDuration / self.speed;
    CAAnimation *current = [layer animationForKey:ICImageRotationAnimationKey];
    if (current && fabs(current.duration - duration) < .0001) return;
    CABasicAnimation *rotation = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    rotation.fromValue = @0;
    rotation.toValue = @(2.0 * M_PI);
    rotation.duration = duration;
    rotation.repeatCount = HUGE_VALF;
    rotation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [layer addAnimation:rotation forKey:ICImageRotationAnimationKey];
}
- (void)updatePlayback {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self updatePlayback]; }); return; }
    BOOL playing = [self shouldPlay];
    [self updateImageRotation:playing];
    BOOL paused = !playing || !self.gif;
    if (self.displayLink.paused != paused) self.lastTimestamp = 0;
    self.displayLink.paused = paused;
}
- (void)loadAsset:(NSDictionary *)asset {
    if (!NSThread.isMainThread) {
        NSDictionary *snapshot = [asset copy];
        dispatch_async(dispatch_get_main_queue(), ^{ [self loadAsset:snapshot]; }); return;
    }
    self.ticket.cancelled = YES;
    [self.imageView.layer removeAnimationForKey:ICImageRotationAnimationKey];
    [self.decodeQueue cancelAllOperations];
    self.ticket = [ICMediaTicket new];
    ICMediaTicket *ticket = self.ticket;
    NSUInteger generation = ++self.generation;
    /* Keep the last committed pixels visible while a non-nil replacement is
     * fetched/decoded. A valid request swaps image+decoder together below;
     * nil/invalid requests still clear promptly. */
    self.imageView.hidden = NO;
    self.gif = nil; self.gifClock = 0; self.lastTimestamp = 0;
    self.framePending = NO; self.frameIndex = NSNotFound;
    [self updatePlayback];
    NSString *uuid = ICImageAssetManifest(asset) ? ICUUID(asset[@"id"]) : nil;
    if (!uuid) {
        self.imageView.image = nil;
        [self updatePlayback];
        [self notifyContentReadyChanged];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self.decodeQueue addOperationWithBlock:^{
        @autoreleasepool {
            if (ticket.cancelled) return;
            __block NSDictionary *stored = nil;
            __block NSData *data = nil;
            ICWithStore(^BOOL(int root, NSError **error) {
                (void)error;
                stored = ICAssetLocked(root, uuid);
                if (!stored) return YES;
                int library = ICOpenLibrary(root, NO, NULL);
                int dir = library >= 0 ? openat(library, uuid.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
                if (dir >= 0) { data = ICDataAt(dir, stored[@"filename"], ICMaxFileBytes, YES, NULL); close(dir); }
                if (library >= 0) close(library);
                return YES;
            }, NULL);
            if (ticket.cancelled) return;
            UIImage *image = nil;
            ICGIFDecoder *gif = nil;
            if (data && ICMediaEncodedType(data.bytes, data.length)) {
                CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
                    (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
                NSDictionary *description = source ? ICImageDescription(source, ^BOOL{ return ticket.cancelled; }, NULL) : nil;
                if (description && [description[@"kind"] isEqual:stored[@"kind"]] &&
                    [description[@"filename"] isEqual:stored[@"filename"]] &&
                    ICImageSignatureMatches(data, description[@"filename"])) {
                    if ([stored[@"kind"] isEqualToString:@"gif"]) {
                        gif = [ICGIFDecoder new]; gif.source = source; source = NULL;
                        gif.delays = description[@"delays"]; gif.duration = [description[@"duration"] doubleValue];
                        image = [gif frameAtIndex:0];
                    } else image = ICDecodeThumbnail(source, 0);
                }
                if (source) CFRelease(source);
            }
            if (ticket.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                ICMediaView *view = weakSelf;
                if (!view || ticket.cancelled || generation != view.generation) return;
                view.imageView.image = image;
                view.gif = image ? gif : nil; view.frameIndex = image ? 0 : NSNotFound;
                [view updatePlayback];
                /* Content is still suppressed for native presentations. The
                 * synchronous coordinator validates/hides/reveals in one CA
                 * transaction; an async QueueRefresh here would allow dual output. */
                [view notifyContentReadyChanged];
            });
        }
    }];
}
- (void)tick:(CADisplayLink *)link {
    if (![self shouldPlay]) { [self updatePlayback]; return; }
    ICGIFDecoder *gif = self.gif;
    if (!gif || gif.duration <= 0) return;
    if (self.synchronizedPlayback) {
        double elapsed = fmax(0, CACurrentMediaTime() - ICDecorationSynchronizedPlaybackEpoch());
        self.gifClock = fmod(elapsed * self.speed, gif.duration);
    } else if (self.lastTimestamp > 0) {
        double elapsed = link.timestamp - self.lastTimestamp;
        if (isfinite(elapsed) && elapsed > 0) self.gifClock = fmod(self.gifClock + fmin(elapsed, .25) * self.speed, gif.duration);
    }
    self.lastTimestamp = link.timestamp;
    double position = self.gifClock;
    NSUInteger index = 0;
    for (; index + 1 < gif.delays.count; ++index) {
        double delay = gif.delays[index].doubleValue;
        if (position < delay) break;
        position -= delay;
    }
    if (index == self.frameIndex || self.framePending) return;
    self.framePending = YES;
    ICMediaTicket *ticket = self.ticket;
    NSUInteger generation = self.generation;
    __weak typeof(self) weakSelf = self;
    [self.decodeQueue addOperationWithBlock:^{
        @autoreleasepool {
            if (ticket.cancelled) return;
            UIImage *frame = [gif frameAtIndex:index];
            dispatch_async(dispatch_get_main_queue(), ^{
                ICMediaView *view = weakSelf;
                if (!view || ticket.cancelled || generation != view.generation) return;
                view.framePending = NO;
                if (frame) { view.imageView.image = frame; view.frameIndex = index; }
            });
        }
    }];
}
@end
