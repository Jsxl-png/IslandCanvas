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
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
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
static const NSUInteger ICMaxFileBytes = 100u * 1024u * 1024u;
static const NSUInteger ICMaxPlistBytes = 64u * 1024u;
static const NSUInteger ICMaxThumbnailBytes = 512u * 1024u;
static const NSUInteger ICMaxLibraryItems = 1000;
static const NSUInteger ICMaxGIFFrames = 1000;
static const NSUInteger ICThumbnailPixels = 192;
static const double ICMaxGIFDuration = 3600.0;
static const double ICMaxVideoDuration = 21600.0;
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
        @"expandedRotateArtwork":@NO, @"expandedRotationDuration":@8.0 };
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
        @"expandedRotationDuration":@(ICNumber(s[@"expandedRotationDuration"], 8, 2, 30)) };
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
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NOFOLLOW_ANY | O_CLOEXEC);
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
static BOOL ICCanonicalOwnCache(const char *home, const char *cache, char result[PATH_MAX]) {
    if (!home || !cache) return NO;
    if (!strncmp(home, "/private/var/", 13)) home += 8;
    if (!strncmp(cache, "/private/var/", 13)) cache += 8;
    const char *parent = "/var/mobile/Containers/Data/Application/";
    size_t prefix = strlen(parent), homeLength = strlen(home);
    if (homeLength != prefix + 36 || strncmp(home, parent, prefix)) return NO;
    for (size_t i = 0; i < 36; i++) {
        char c = home[prefix + i];
        if (i == 8 || i == 13 || i == 18 || i == 23) { if (c != '-') return NO; }
        else if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f'))) return NO;
    }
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
    if (!NSThread.isMainThread ||
        ![NSProcessInfo.processInfo.processName isEqualToString:@"MediaRemoteUI"] ||
        ![NSBundle.mainBundle.bundleIdentifier.lowercaseString isEqualToString:@"com.apple.mediaremoteui"]) return NO;
    pthread_mutex_lock(&ICOwnCacheMutex);
    if (ICOwnCacheFD >= 0) { pthread_mutex_unlock(&ICOwnCacheMutex); return YES; }
    NSString *home = NSHomeDirectory();
    NSURL *url = [NSFileManager.defaultManager URLForDirectory:NSCachesDirectory
        inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:NULL];
    NSString *cache = url.isFileURL ? url.path : nil;
    char canonical[PATH_MAX];
    BOOL valid = home.length && cache.length &&
        [home rangeOfString:@"\0"].location == NSNotFound &&
        [cache rangeOfString:@"\0"].location == NSNotFound &&
        ICCanonicalOwnCache(home.fileSystemRepresentation, cache.fileSystemRepresentation, canonical);
    int fd = -1;
    if (valid) {
        if (@available(iOS 15.0, *)) fd = ICOpenPinnedOwnCache(canonical, strlen(canonical), NULL);
    }
    struct stat st;
    valid = fd >= 0 && fstat(fd, &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == geteuid();
    if (valid) {
        ICOwnCache = [[NSString alloc] initWithUTF8String:canonical];
        ICOwnCachePin = st;
        ICOwnCacheFD = fd; /* Never close or re-pin this process-lifetime identity. */
        ICRoot = [[ICOwnCache stringByAppendingPathComponent:@"com.jsxl.islandcanvas.expanded"] copy];
        ICRemoteStore = YES;
    } else if (fd >= 0) close(fd);
    pthread_mutex_unlock(&ICOwnCacheMutex);
    return valid;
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
static NSString *ICFileKind(id filename) {
    if (![filename isKindOfClass:NSString.class]) return nil;
    static NSDictionary *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{ @"media.jpg":@"image", @"media.png":@"image", @"media.heic":@"image",
            @"media.heif":@"image", @"media.tif":@"image", @"media.bmp":@"image",
            @"media.webp":@"image", @"media.gif":@"gif", @"media.mov":@"video", @"media.mp4":@"video" };
    });
    return names[filename];
}
static NSDictionary *ICMetadataAt(int library, NSString *assetID) {
    if (!ICUUID(assetID)) return nil;
    int dir = openat(library, assetID.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dir < 0) return nil;
    NSDictionary *raw = ICPlistAt(dir, @"metadata.plist");
    NSString *name = ICName(raw[@"name"]), *kind = ICFileKind(raw[@"filename"]);
    id number = raw[@"duration"];
    double duration = [number isKindOfClass:NSNumber.class] ? [number doubleValue] : NAN;
    double maximum = [kind isEqualToString:@"gif"] ? ICMaxGIFDuration : ICMaxVideoDuration;
    BOOL valid = [ICUUID(raw[@"id"]) isEqualToString:assetID] && name && kind &&
        [kind isEqual:raw[@"kind"]] && isfinite(duration) && duration >= 0 && duration <= maximum &&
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
UIImage *ICAssetThumbnail(NSDictionary *asset) {
    NSString *assetID = [asset isKindOfClass:NSDictionary.class] ? ICUUID(asset[@"id"]) : nil;
    if (!assetID) return nil;
    __block NSData *data = nil;
    __block BOOL exists = NO;
    ICWithStore(^BOOL(int root, NSError **error) {
        (void)error;
        if (!ICAssetLocked(root, assetID)) return YES;
        exists = YES;
        if ([ICThumbnailCache() objectForKey:assetID]) return YES;
        int library = ICOpenLibrary(root, NO, NULL);
        int dir = library >= 0 ? openat(library, assetID.fileSystemRepresentation,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
        if (dir >= 0) { data = ICDataAt(dir, @"thumbnail.png", ICMaxThumbnailBytes, NO, NULL); close(dir); }
        if (library >= 0) close(library);
        return YES;
    }, NULL);
    if (!exists) return nil;
    UIImage *image = [ICThumbnailCache() objectForKey:assetID];
    if (image || !data) return image;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
    if (source) { image = ICDecodeThumbnail(source, 0); CFRelease(source); }
    if (image) [ICThumbnailCache() setObject:image forKey:assetID cost:ICImageCost(image)];
    return image;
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
static NSDictionary *ICImageDescription(CGImageSourceRef source, BOOL (^cancelled)(void), NSError **error) {
    NSString *filename = ICImageFilename(source);
    size_t count = CGImageSourceGetCount(source);
    if (!filename || !count || count > ICMaxGIFFrames || CGImageSourceGetStatus(source) != kCGImageStatusComplete) {
        ICFail(error, 11, @"Unsupported, incomplete, or oversized image."); return nil;
    }
    BOOL gif = [filename isEqualToString:@"media.gif"];
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    if (!ICDimensions(props, gif, error)) return nil;
    NSArray *delays = gif ? ICFrameDurations(source, cancelled, error) : @[];
    if (!delays) return nil;
    double duration = 0;
    for (NSNumber *delay in delays) duration += delay.doubleValue;
    return @{ @"filename":filename, @"kind":gif ? @"gif" : @"image",
        @"duration":@(duration), @"delays":delays };
}

/* Restrict AVFoundation to the one copied local file. In particular, QuickTime
 * reference movies must not cause a read from another local path or the web. */
static AVURLAsset *ICVideoAsset(NSURL *url, BOOL (^cancelled)(void), NSError **error) {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{
        AVURLAssetPreferPreciseDurationAndTimingKey:@YES,
        AVURLAssetAllowsCellularAccessKey:@NO,
        AVURLAssetReferenceRestrictionsKey:@(AVAssetReferenceRestrictionForbidAll) }];
    NSArray *keys = @[@"tracks", @"duration", @"playable", @"hasProtectedContent"];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [asset loadValuesAsynchronouslyForKeys:keys completionHandler:^{ dispatch_semaphore_signal(done); }];
    BOOL loaded = NO;
    for (NSUInteger i = 0; i < 150; ++i) {
        if (cancelled && cancelled()) { [asset cancelLoading]; ICFail(error, 8, @"Loading cancelled."); return nil; }
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC)) == 0) {
            loaded = YES; break;
        }
    }
    if (!loaded) { [asset cancelLoading]; ICFail(error, 12, @"Video inspection timed out."); return nil; }
    for (NSString *key in keys) {
        NSError *failure = nil;
        if ([asset statusOfValueForKey:key error:&failure] != AVKeyValueStatusLoaded) {
            if (error) *error = failure ?: [NSError errorWithDomain:@"com.jsxl.islandcanvas.media"
                code:13 userInfo:@{NSLocalizedDescriptionKey:@"Video could not be inspected."}];
            return nil;
        }
    }
    double seconds = CMTimeGetSeconds(asset.duration);
    NSArray<AVAssetTrack *> *tracks = [asset tracksWithMediaType:AVMediaTypeVideo];
    if (!asset.playable || asset.hasProtectedContent || !tracks.count || !isfinite(seconds) ||
        seconds <= 0 || seconds > ICMaxVideoDuration) {
        ICFail(error, 14, @"Video must be playable, unprotected, finite, and at most six hours."); return nil;
    }
    if (tracks.count > 4) { ICFail(error, 15, @"Video contains too many video tracks."); return nil; }
    for (AVAssetTrack *track in tracks) {
        CGSize size = track.naturalSize;
        double width = fabs(size.width), height = fabs(size.height);
        if (!isfinite(width) || !isfinite(height) || width < 1 || height < 1 ||
            width > 8192 || height > 8192 || width * height > 40000000) {
            ICFail(error, 15, @"Video dimensions exceed the decoding limits."); return nil;
        }
    }
    return asset;
}
static UIImage *ICVideoThumbnail(AVAsset *asset, NSError **error) {
    AVAssetImageGenerator *generator = [[AVAssetImageGenerator alloc] initWithAsset:asset];
    generator.maximumSize = CGSizeMake(ICThumbnailPixels, ICThumbnailPixels);
    generator.appliesPreferredTrackTransform = YES;
    generator.requestedTimeToleranceBefore = CMTimeMakeWithSeconds(.25, 600);
    generator.requestedTimeToleranceAfter = CMTimeMakeWithSeconds(.25, 600);
    CMTime time = CMTimeMakeWithSeconds(fmin(.1, CMTimeGetSeconds(asset.duration) / 2), 600);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block UIImage *image = nil;
    __block NSError *failure = nil;
    [generator generateCGImagesAsynchronouslyForTimes:@[[NSValue valueWithCMTime:time]]
        completionHandler:^(CMTime requested, CGImageRef cg, CMTime actual,
            AVAssetImageGeneratorResult result, NSError *issue) {
            (void)requested; (void)actual;
            if (result == AVAssetImageGeneratorSucceeded && cg &&
                CGImageGetWidth(cg) <= ICThumbnailPixels && CGImageGetHeight(cg) <= ICThumbnailPixels)
                image = [UIImage imageWithCGImage:cg scale:1 orientation:UIImageOrientationUp];
            failure = issue;
            dispatch_semaphore_signal(done);
        }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)) != 0) {
        [generator cancelAllCGImageGeneration]; ICFail(error, 16, @"Video thumbnail timed out."); return nil;
    }
    if (!image) {
        if (failure && error) *error = failure;
        else ICFail(error, 17, @"Video thumbnail could not be decoded.");
    }
    return image;
}
static BOOL ICCopyInput(int input, int stage, off_t expectedSize, NSError **error) {
    int output = openat(stage, "source.mov", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (output < 0) return ICPosixFail(error, @"Create imported media");
    uint8_t buffer[65536];
    NSUInteger copied = 0;
    BOOL ok = YES;
    for (;;) {
        ssize_t n = read(input, buffer, sizeof(buffer));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { ok = ICPosixFail(error, @"Read source media"); break; }
        if (!n) break;
        if ((NSUInteger)n > ICMaxFileBytes - copied) { ok = ICFail(error, 18, @"Media exceeds 100 MiB."); break; }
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
        close(input); ICFail(error, 22, @"Media must be a nonempty regular file, at most 100 MiB."); return nil;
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
        NSData *data = ICDataAt(stage, @"source.mov", ICMaxFileBytes, YES, error);
        if (!data) break;
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
            (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
        NSDictionary *description = nil;
        UIImage *thumbnail = nil;
        if (source) {
            description = ICImageDescription(source, nil, error);
            if (description) thumbnail = ICDecodeThumbnail(source, 0);
            CFRelease(source);
            if (!description) break;
        } else {
            NSURL *url = [NSURL fileURLWithPath:[[[ICRoot stringByAppendingPathComponent:@"Library"]
                stringByAppendingPathComponent:stageName] stringByAppendingPathComponent:@"source.mov"]];
            AVURLAsset *video = ICVideoAsset(url, nil, error);
            if (!video) break;
            thumbnail = ICVideoThumbnail(video, error);
            description = @{ @"filename":@"media.mov", @"kind":@"video", @"duration":@(CMTimeGetSeconds(video.duration)) };
        }
        if (!thumbnail) { ICFail(error, 23, @"Media preview could not be decoded."); break; }
        NSData *png = UIImagePNGRepresentation(thumbnail);
        if (!png.length || png.length > ICMaxThumbnailBytes) { ICFail(error, 24, @"Media preview exceeds the storage limit."); break; }
        NSString *filename = description[@"filename"];
        if (renameat(stage, "source.mov", stage, filename.fileSystemRepresentation) < 0) {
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
    NSString *uuid = ICUUID(assetID);
    if (!uuid) return ICFail(error, 26, @"Invalid media identifier.");
    BOOL ok = ICWithStore(^BOOL(int root, NSError **inner) {
        int library = ICOpenLibrary(root, NO, inner);
        if (library < 0) return NO;
        NSString *trash = [@".deleted-" stringByAppendingString:NSUUID.UUID.UUIDString];
        if (!ICMetadataAt(library, uuid)) { close(library); return ICFail(inner, 27, @"The media item no longer exists."); }
        if (!ICRenameExclusive(library, uuid, trash, inner)) { close(library); return NO; }
        NSMutableDictionary *settings = [ICSettingsLocked(root) mutableCopy];
        BOOL selected = [settings[@"selectedID"] isEqualToString:uuid];
        BOOL expandedSelected = [settings[@"expandedSelectedID"] isEqualToString:uuid];
        if (selected || expandedSelected) {
            if (selected) settings[@"selectedID"] = @"";
            if (expandedSelected) settings[@"expandedSelectedID"] = @"";
            if (!ICAtomicPlist(root, @"settings.plist", settings, inner)) {
                (void)renameat(library, trash.fileSystemRepresentation, library, uuid.fileSystemRepresentation);
                close(library); return NO;
            }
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
@property(nonatomic, strong) AVQueuePlayer *player;
@property(nonatomic, strong) AVPlayerLooper *looper;
@property(nonatomic, strong) AVPlayerLayer *videoLayer;
@property(nonatomic, strong) CADisplayLink *displayLink;
@property(nonatomic, strong) NSOperationQueue *decodeQueue;
@property(nonatomic, strong) ICMediaTicket *ticket;
@property(nonatomic, strong) ICGIFDecoder *gif;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) NSUInteger frameIndex;
@property(nonatomic) BOOL framePending;
@property(nonatomic) BOOL applicationActive;
@property(nonatomic) BOOL observingVideoReady;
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

static char ICVideoReadyContext;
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
    if (_observingVideoReady)
        [_videoLayer removeObserver:self forKeyPath:@"readyForDisplay" context:&ICVideoReadyContext];
    [_player pause]; [_looper disableLooping]; [_player removeAllItems];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)applicationBecameActive { self.applicationActive = YES; [self updatePlayback]; }
- (void)applicationBecameInactive { self.applicationActive = NO; [self updatePlayback]; }
- (void)setSpeed:(double)speed {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ self.speed = speed; }); return; }
    _speed = isfinite(speed) ? fmin(4, fmax(.25, speed)) : 1;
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
    self.videoLayer.videoGravity = _fitMode ? AVLayerVideoGravityResizeAspectFill : AVLayerVideoGravityResizeAspect;
}
- (BOOL)readyToPresent {
    return self.videoLayer ? self.videoLayer.readyForDisplay : self.imageView.image != nil;
}
- (void)setContentVisible:(BOOL)contentVisible {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ self.contentVisible = contentVisible; }); return;
    }
    _contentVisible = contentVisible;
    /* Suppress output only, not the UIView/decoder. Video must still buffer a
     * first frame while original system content remains the visible output. */
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.imageView.layer.opacity = contentVisible ? 1 : 0;
    self.videoLayer.opacity = contentVisible ? 1 : 0;
    [CATransaction commit];
}
- (void)notifyContentReadyChanged {
    void (^handler)(void) = self.contentReadyChanged;
    if (handler) handler();
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                      change:(NSDictionary<NSKeyValueChangeKey,id> *)change context:(void *)context {
    if (context != &ICVideoReadyContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context]; return;
    }
    NSUInteger generation = self.generation;
    __weak typeof(self) weakSelf = self;
    void (^commit)(void) = ^{
        ICMediaView *view = weakSelf;
        if (view && generation == view.generation && object == view.videoLayer)
            [view notifyContentReadyChanged];
    };
    if (NSThread.isMainThread) commit(); else dispatch_async(dispatch_get_main_queue(), commit);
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
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.videoLayer.frame = self.bounds;
    [CATransaction commit];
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
        self.imageView.hidden || self.player || self.videoLayer) {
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
    if (self.player) {
        self.player.muted = YES; self.player.volume = 0;
        if (playing) {
            if (fabs(self.player.rate - self.speed) > .001) [self.player playImmediatelyAtRate:(float)self.speed];
        } else [self.player pause];
    }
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
    if (self.observingVideoReady) {
        [self.videoLayer removeObserver:self forKeyPath:@"readyForDisplay" context:&ICVideoReadyContext];
        self.observingVideoReady = NO;
    }
    [self.player pause]; [self.looper disableLooping]; [self.player removeAllItems];
    [self.videoLayer removeFromSuperlayer];
    self.player = nil; self.looper = nil; self.videoLayer = nil;
    self.imageView.image = nil; self.imageView.hidden = NO;
    self.gif = nil; self.gifClock = 0; self.lastTimestamp = 0;
    self.framePending = NO; self.frameIndex = NSNotFound;
    [self updatePlayback];
    NSString *uuid = [asset isKindOfClass:NSDictionary.class] ? ICUUID(asset[@"id"]) : nil;
    if (!uuid) return;
    __weak typeof(self) weakSelf = self;
    [self.decodeQueue addOperationWithBlock:^{
        @autoreleasepool {
            if (ticket.cancelled) return;
            __block NSDictionary *stored = nil;
            __block NSData *data = nil;
            ICWithStore(^BOOL(int root, NSError **error) {
                (void)error;
                stored = ICAssetLocked(root, uuid);
                if (!stored || [stored[@"kind"] isEqualToString:@"video"]) return YES;
                int library = ICOpenLibrary(root, NO, NULL);
                int dir = library >= 0 ? openat(library, uuid.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
                if (dir >= 0) { data = ICDataAt(dir, stored[@"filename"], ICMaxFileBytes, YES, NULL); close(dir); }
                if (library >= 0) close(library);
                return YES;
            }, NULL);
            if (!stored || ticket.cancelled) return;
            UIImage *image = nil;
            ICGIFDecoder *gif = nil;
            AVURLAsset *video = nil;
            if ([stored[@"kind"] isEqualToString:@"video"]) {
                NSString *path = ICAssetPath(stored);
                if (path) video = ICVideoAsset([NSURL fileURLWithPath:path], ^BOOL{ return ticket.cancelled; }, NULL);
            } else if (data) {
                CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
                    (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
                NSDictionary *description = source ? ICImageDescription(source, ^BOOL{ return ticket.cancelled; }, NULL) : nil;
                if (description && [description[@"kind"] isEqual:stored[@"kind"]]) {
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
                if (video) {
                    AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:video];
                    item.preferredForwardBufferDuration = 2;
                    item.preferredMaximumResolution = CGSizeMake(640, 640);
                    AVQueuePlayer *player = [AVQueuePlayer queuePlayerWithItems:@[]];
                    player.muted = YES; player.volume = 0;
                    player.preventsDisplaySleepDuringVideoPlayback = NO;
                    player.automaticallyWaitsToMinimizeStalling = YES;
                    view.player = player;
                    view.looper = [AVPlayerLooper playerLooperWithPlayer:player templateItem:item];
                    view.videoLayer = [AVPlayerLayer playerLayerWithPlayer:player];
                    view.videoLayer.opacity = view.contentVisible ? 1 : 0;
                    view.videoLayer.frame = view.bounds;
                    view.videoLayer.videoGravity = view.fitMode ? AVLayerVideoGravityResizeAspectFill : AVLayerVideoGravityResizeAspect;
                    [view.layer addSublayer:view.videoLayer];
                    view.imageView.hidden = YES;
                    [view.videoLayer addObserver:view forKeyPath:@"readyForDisplay"
                        options:NSKeyValueObservingOptionNew context:&ICVideoReadyContext];
                    view.observingVideoReady = YES;
                }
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
    if (self.lastTimestamp > 0) {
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
