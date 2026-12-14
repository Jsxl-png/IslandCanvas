// SPDX-License-Identifier: MIT
// Independent, original implementation. No DynamicFX object code/resources.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <unistd.h>
#import <sys/stat.h>
#import <fcntl.h>
#import "../Shared/ICVideoBackground.h"
#import "../Shared/ICDeviceSupport.h"
extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

static Class ICVBHostClass;
static IMP ICVBLayoutOriginal, ICVBMoveOriginal;
static NSHashTable *ICVBStates;
static NSDictionary *ICVBConfig;
static NSString *ICVBRevision;
static AVAsset *ICVBAsset;
static UIImage *ICVBImage;
static dispatch_queue_t ICVBIO;
static NSUInteger ICVBGeneration;
static BOOL ICVBReading, ICVBAgain, ICVBRefreshing, ICVBLocked = YES;
static int ICVBLockToken = -1;
static char ICVBStateKey;
static void ICVBRefresh(void);
static void ICVBRead(void);

// Nothing owned here can retain the system host/window.
@interface ICVBState : NSObject
@property(nonatomic,weak) UIView *host;
@property(nonatomic,strong) UIView *surface;
@property(nonatomic,strong) UIImageView *imageView;
@property(nonatomic,strong) AVQueuePlayer *player;
@property(nonatomic,strong) AVPlayerLooper *looper;
@property(nonatomic,strong) AVPlayerLayer *playerLayer;
@property(nonatomic,copy) NSString *revision;
- (void)stop;
@end
@implementation ICVBState
- (void)stop {
    [self.player pause]; self.player.rate = 0;
    [self.looper disableLooping];
    [self.player removeAllItems];
    self.playerLayer.player = nil;
    [self.playerLayer removeFromSuperlayer];
    [self.surface removeFromSuperview];
    self.playerLayer = nil; self.player = nil; self.looper = nil;
    self.surface = nil; self.imageView = nil; self.revision = nil;
}
- (void)dealloc {
    // Associated host teardown normally happens on main. Off-main teardown
    // transfers only private objects to main, never captures a dying state.
    AVQueuePlayer *player = _player; AVPlayerLooper *loop = _looper;
    AVPlayerLayer *layer = _playerLayer; UIView *surface = _surface;
    dispatch_block_t cleanup = ^{ [player pause]; [loop disableLooping];
        [player removeAllItems]; layer.player = nil;
        [layer removeFromSuperlayer]; [surface removeFromSuperview]; };
    if (NSThread.isMainThread) cleanup(); else dispatch_async(dispatch_get_main_queue(), cleanup);
}
@end
static ICVBState *ICVBChosen;
static void ICVBStopAll(void) {
    for (ICVBState *state in ICVBStates.allObjects) [state stop];
    ICVBChosen = nil;
}
static BOOL ICVBReadLock(void) {
    @try {
        Class cls = NSClassFromString(@"SBLockScreenManager");
        SEL shared = NSSelectorFromString(@"sharedInstance"), getter = NSSelectorFromString(@"isUILocked");
        Method factory = cls ? class_getClassMethod(cls,shared) : NULL;
        Method method = cls ? class_getInstanceMethod(cls,getter) : NULL;
        const char *f = factory ? method_getTypeEncoding(factory) : NULL;
        const char *m = method ? method_getTypeEncoding(method) : NULL;
        if (f && f[0] == '@' && method_getNumberOfArguments(factory) == 2 &&
            m && (m[0] == 'B' || m[0] == 'c') && method_getNumberOfArguments(method) == 2) {
            id manager = ((id(*)(id,SEL))objc_msgSend)(cls,shared);
            if (manager) return ((BOOL(*)(id,SEL))objc_msgSend)(manager,getter);
        }
    } @catch (__unused NSException *error) { }
    uint64_t state = 1;
    return ICVBLockToken < 0 || notify_get_state(ICVBLockToken,&state) != NOTIFY_STATUS_OK || state != 0;
}
static BOOL ICVBHostEligible(UIView *host) {
    if (!host || object_getClass(host) != ICVBHostClass || !host.window || host.hidden || host.alpha < .01) return NO;
    CGRect b = host.bounds;
    if (!isfinite(b.size.width) || !isfinite(b.size.height) || b.size.width < 60 || b.size.width > 500 ||
        b.size.height < 18 || b.size.height > 450) return NO;
    CGRect r = [host convertRect:b toView:host.window];
    if (!isfinite(r.origin.x) || !isfinite(r.origin.y) || r.origin.y < -2 ||
        r.origin.y > MAX(75,host.window.safeAreaInsets.top+20) ||
        !CGRectIntersectsRect(host.window.bounds,r)) return NO;
    UIView *ancestor = host;
    for (unsigned i=0; ancestor && i<32; i++,ancestor=ancestor.superview)
        if (ancestor.hidden || !isfinite(ancestor.alpha) || ancestor.alpha < .01) return NO;
    BOOL expanded = b.size.height > 64;
    return [ICVBConfig[expanded ? @"expandedEnabled" : @"compactEnabled"] boolValue];
}
static void ICVBApply(ICVBState *state) {
    UIView *host = state.host;
    if (![state.revision isEqualToString:ICVBRevision] || !state.surface) {
        [state stop];
        UIView *surface = [[UIView alloc] initWithFrame:host.bounds];
        surface.userInteractionEnabled = NO; surface.accessibilityElementsHidden = YES;
        surface.backgroundColor = UIColor.clearColor; surface.clipsToBounds = YES;
        surface.layer.cornerCurve = kCACornerCurveContinuous;
        surface.autoresizingMask = UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        state.surface = surface; state.revision = ICVBRevision;
        if (ICVBImage) {
            state.imageView = [[UIImageView alloc] initWithImage:ICVBImage];
            state.imageView.userInteractionEnabled = NO;
            [surface addSubview:state.imageView];
        } else if (ICVBAsset) {
            AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:ICVBAsset];
            state.player = [AVQueuePlayer queuePlayerWithItems:@[]];
            state.player.muted = YES; state.player.volume = 0;
            state.player.allowsExternalPlayback = NO;
            state.player.preventsDisplaySleepDuringVideoPlayback = NO;
            state.looper = [AVPlayerLooper playerLooperWithPlayer:state.player templateItem:item];
            if (!state.looper) { [state stop]; return; }
            state.playerLayer = [AVPlayerLayer playerLayerWithPlayer:state.player];
            [surface.layer addSublayer:state.playerLayer];
        }
    }
    UIView *surface = state.surface;
    if (surface.superview != host) [host insertSubview:surface atIndex:0];
    else if (host.subviews.firstObject != surface) [host sendSubviewToBack:surface];
    surface.frame = host.bounds;
    // Native shape remains authoritative. This mask affects only our content.
    CGFloat native = host.layer.presentationLayer ? host.layer.presentationLayer.cornerRadius : host.layer.cornerRadius;
    surface.layer.cornerRadius = native > 0 && isfinite(native) ? native : MIN(host.bounds.size.height/2,44);
    surface.alpha = [ICVBConfig[@"opacity"] doubleValue];
    BOOL fit = [ICVBConfig[@"fitMode"] integerValue] == 1;
    state.imageView.contentMode = fit ? UIViewContentModeScaleAspectFit : UIViewContentModeScaleAspectFill;
    state.imageView.frame = surface.bounds;
    state.playerLayer.videoGravity = fit ? AVLayerVideoGravityResizeAspect : AVLayerVideoGravityResizeAspectFill;
    state.playerLayer.frame = surface.bounds;
    float rate = [ICVBConfig[@"speed"] floatValue];
    if (state.player && state.player.rate != rate) state.player.rate = rate;
}
static void ICVBRefresh(void) {
    if (ICVBRefreshing || !NSThread.isMainThread) return;
    ICVBRefreshing = YES;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        BOOL lockAllows = !ICVBLocked || ![ICVBConfig[@"hideWhenLocked"] boolValue];
        BOOL active = lockAllows && [ICVBConfig[@"enabled"] boolValue] &&
            [ICVBConfig[@"opacity"] doubleValue] > 0 && (ICVBAsset || ICVBImage);
        ICVBState *chosen = nil;
        if (active) for (ICVBState *state in ICVBStates.allObjects) {
            if (!ICVBHostEligible(state.host)) continue;
            if (!chosen || state == ICVBChosen) chosen = state;
            if (state == ICVBChosen) break;
        }
        for (ICVBState *state in ICVBStates.allObjects) if (state != chosen) [state stop];
        ICVBChosen = chosen;
        if (chosen) ICVBApply(chosen);
    } @catch (__unused NSException *error) { ICVBStopAll(); }
    @finally { [CATransaction commit]; ICVBRefreshing = NO; }
}

// Open the fixed, already ID-validated library URL without following links.
// Compare bounded metadata before allocating a private snapshot; this is a hint
// only, so a changed fingerprint still goes through the full copy/fstat check.
static NSString *ICVBRevisionForStat(NSString *name, const struct stat *st) {
    return [NSString stringWithFormat:@"%@:%llu:%llu:%llu:%lld:%ld:%lld:%ld",name,
        (unsigned long long)st->st_dev,(unsigned long long)st->st_ino,
        (unsigned long long)st->st_size,(long long)st->st_mtimespec.tv_sec,
        st->st_mtimespec.tv_nsec,(long long)st->st_ctimespec.tv_sec,
        st->st_ctimespec.tv_nsec];
}
static BOOL ICVBMetadataRevision(NSURL *source, NSString **revision) {
    NSString *path = source.path;
    if ([path hasPrefix:@"/var/"]) path = [@"/private" stringByAppendingString:path];
    int input = open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW_ANY);
    struct stat st;
    BOOL valid = input >= 0 && !fstat(input,&st) && S_ISREG(st.st_mode) &&
        st.st_uid == geteuid() && st.st_nlink == 1 && !(st.st_mode & 0022) &&
        st.st_size > 0 && st.st_size <= 60*1024*1024;
    if (input >= 0) close(input);
    if (!valid) return NO;
    *revision = ICVBRevisionForStat(source.lastPathComponent,&st);
    return YES;
}
// Utility-only: pin a bounded regular source, then play a private immutable
// snapshot, never a picker path or a mutable shared path from AVFoundation.
static NSString *ICVBCopySnapshot(NSURL *source, NSString **revision) {
    NSString *path = source.path;
    if ([path hasPrefix:@"/var/"]) path = [@"/private" stringByAppendingString:path];
    int input = open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW_ANY);
    struct stat before, after;
    if (input < 0) return nil;
    if (fstat(input,&before) || !S_ISREG(before.st_mode) || before.st_uid != geteuid() ||
        before.st_nlink != 1 || (before.st_mode & 0022) || before.st_size <= 0 || before.st_size > 60*1024*1024) {
        close(input); return nil;
    }
    NSString *name = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ic-video-XXXXXX"];
    char *directory = strdup(name.fileSystemRepresentation);
    if (!directory || !mkdtemp(directory)) { free(directory); close(input); return nil; }
    NSString *folder = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:directory length:strlen(directory)];
    free(directory);
    NSString *snapshot = [folder stringByAppendingPathComponent:[@"source." stringByAppendingString:source.pathExtension]];
    int output = open(snapshot.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
    BOOL ok = output >= 0;
    uint8_t buffer[65536]; off_t total = 0;
    while (ok && total < before.st_size) {
        ssize_t n = read(input,buffer,(size_t)MIN((off_t)sizeof(buffer),before.st_size-total));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = NO; break; }
        ssize_t written = 0;
        while (written < n) {
            ssize_t w = write(output,buffer+written,(size_t)(n-written));
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) { ok = NO; break; }
            written += w;
        }
        total += n;
    }
    uint8_t extra;
    if (ok && (read(input,&extra,1) != 0 || fstat(input,&after) ||
        before.st_dev != after.st_dev || before.st_ino != after.st_ino || before.st_size != after.st_size ||
        before.st_mtimespec.tv_sec != after.st_mtimespec.tv_sec || before.st_mtimespec.tv_nsec != after.st_mtimespec.tv_nsec ||
        before.st_ctimespec.tv_sec != after.st_ctimespec.tv_sec || before.st_ctimespec.tv_nsec != after.st_ctimespec.tv_nsec)) ok = NO;
    close(input); if (output >= 0) close(output);
    if (!ok) { [[NSFileManager defaultManager] removeItemAtPath:folder error:nil]; return nil; }
    *revision = ICVBRevisionForStat(source.lastPathComponent,&before);
    return snapshot;
}
static AVAsset *ICVBPrepareVideo(NSURL *url) {
    AVURLAsset *source = [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@NO}];
    NSArray<AVAssetTrack *> *tracks = [source tracksWithMediaType:AVMediaTypeVideo];
    AVAssetTrack *track = tracks.firstObject;
    double duration = CMTimeGetSeconds(source.duration);
    CGSize size = track.naturalSize;
    if (!source.playable || !track || tracks.count != 1 || !isfinite(duration) || duration <= 0 || duration > 600 ||
        !isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0 ||
        size.width*size.height > 3840.*2160.) return nil;
    // There is no audio track in the playable asset. Never touch AVAudioSession.
    AVMutableComposition *composition = [AVMutableComposition composition];
    AVMutableCompositionTrack *video = [composition addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    NSError *error = nil;
    if (![video insertTimeRange:CMTimeRangeMake(kCMTimeZero,source.duration) ofTrack:track atTime:kCMTimeZero error:&error]) return nil;
    video.preferredTransform = track.preferredTransform;
    return composition;
}
static UIImage *ICVBPrepareImage(NSURL *url) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);
    if (!source) return nil;
    // Static poster fallback; never inflate full-resolution source frames.
    CGImageRef frame = CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(id)kCGImageSourceThumbnailMaxPixelSize:@1600,
        (id)kCGImageSourceCreateThumbnailWithTransform:@YES});
    CFRelease(source);
    UIImage *image = frame ? [UIImage imageWithCGImage:frame] : nil;
    if (frame) CGImageRelease(frame);
    return image;
}
static NSString *ICVBSnapshot;
static void ICVBRemoveSnapshot(NSString *snapshot) {
    if (!snapshot.length) return;
    dispatch_async(ICVBIO, ^{ [[NSFileManager defaultManager] removeItemAtPath:snapshot.stringByDeletingLastPathComponent error:nil]; });
}
static CFTimeInterval ICVBVerifiedAt;
static void ICVBRead(void) {
    if (ICVBReading) { ICVBAgain = YES; return; }
    ICVBReading = YES;
    NSUInteger generation = ICVBGeneration;
    NSString *oldRevision = ICVBRevision;
    dispatch_async(ICVBIO, ^{ @autoreleasepool {
        NSDictionary *settings = ICVideoBackgroundReadSettings();
        NSString *identifier = settings[@"selectedID"];
        NSString *revision = nil, *snapshot = nil;
        BOOL retryForChangedMaterial = NO;
        AVAsset *asset = nil; UIImage *image = nil;
        NSURL *url = [settings[@"enabled"] boolValue] && identifier.length ? ICVideoBackgroundMaterialURL(identifier) : nil;
        if (url) {
            NSString *metadataRevision = nil;
            if (ICVBMetadataRevision(url,&metadataRevision)) {
                if ([oldRevision isEqualToString:metadataRevision]) {
                    // A stat-only cache hit: do not copy or decode unchanged media.
                    revision = metadataRevision;
                } else {
                    snapshot = ICVBCopySnapshot(url,&revision);
                    if (snapshot && ![oldRevision isEqualToString:revision]) {
                        NSURL *privateURL = [NSURL fileURLWithPath:snapshot];
                        NSString *ext = url.pathExtension.lowercaseString;
                        if ([ext isEqual:@"png"] || [ext isEqual:@"jpg"] || [ext isEqual:@"jpeg"]) image = ICVBPrepareImage(privateURL);
                        else asset = ICVBPrepareVideo(privateURL);
                    }
                }
            }
        }
        NSDictionary *current = ICVideoBackgroundReadSettings();
        if (![current isEqualToDictionary:settings]) { settings = nil; revision = nil; }
        else if (url && revision && !snapshot) {
            // Confirm stat-only cache hits after the settings re-read. If the
            // file changed during this window, discard this ticket and retry.
            NSString *confirmedRevision = nil;
            if (!ICVBMetadataRevision(url,&confirmedRevision) || ![revision isEqualToString:confirmedRevision]) {
                settings = nil; revision = nil; retryForChangedMaterial = YES;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            ICVBReading = NO;
            if (generation != ICVBGeneration) {
                ICVBRemoveSnapshot(snapshot); ICVBAgain = NO; ICVBRead(); return;
            }
            BOOL reuse = revision && [ICVBRevision isEqualToString:revision] && (ICVBAsset || ICVBImage);
            if (!reuse) {
                ICVBStopAll();
                ICVBRemoveSnapshot(ICVBSnapshot);
                ICVBSnapshot = asset || image ? snapshot : nil;
                ICVBAsset = asset; ICVBImage = image;
                ICVBRevision = asset || image ? revision : nil;
                if (!asset && !image) ICVBRemoveSnapshot(snapshot);
            } else ICVBRemoveSnapshot(snapshot);
            ICVBConfig = settings;
            ICVBVerifiedAt = settings ? CACurrentMediaTime() : 0;
            ICVBLocked = ICVBReadLock(); ICVBRefresh();
            if (retryForChangedMaterial) ICVBAgain = YES;
            if (ICVBAgain) { ICVBAgain = NO; ICVBRead(); }
        });
    }});
}

static void ICVBObserve(UIView *host) {
    if (!NSThread.isMainThread || object_getClass(host) != ICVBHostClass) return;
    ICVBState *state = objc_getAssociatedObject(host,&ICVBStateKey);
    if (!state) {
        state = [ICVBState new]; state.host = host;
        objc_setAssociatedObject(host,&ICVBStateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [ICVBStates addObject:state];
    }
    ICVBRefresh();
}
static void ICVBLayout(id object, SEL command) {
    // Native method always sees the unmodified hierarchy (apart from our own
    // passive background). No original hidden/alpha/frame property is changed.
    ((void(*)(id,SEL))ICVBLayoutOriginal)(object,command);
    @try { ICVBObserve(object); } @catch (__unused NSException *error) { ICVBStopAll(); }
}
static void ICVBMove(id object, SEL command) {
    ((void(*)(id,SEL))ICVBMoveOriginal)(object,command);
    @try { ICVBObserve(object); } @catch (__unused NSException *error) { ICVBStopAll(); }
}
static void ICVBScan(UIView *root) {
    if (!root) return;
    NSMutableArray *level = [NSMutableArray arrayWithObject:root];
    unsigned visited = 0;
    for (unsigned depth=0; depth<24 && level.count && visited<1500; depth++) {
        NSMutableArray *next = [NSMutableArray array];
        for (UIView *view in level) {
            if (++visited > 1500) break;
            if (object_getClass(view) == ICVBHostClass) ICVBObserve(view);
            if (next.count + view.subviews.count <= 500) [next addObjectsFromArray:view.subviews];
        }
        level = next;
    }
}
static void ICVBInstall(void) {
    if (ICVBHostClass) return;
    Class cls = NSClassFromString(@"SBSystemApertureContainerView");
    if (!cls) return;
    Method layout = class_getInstanceMethod(cls,@selector(layoutSubviews));
    Method move = class_getInstanceMethod(cls,@selector(didMoveToWindow));
    const char *lt = layout ? method_getTypeEncoding(layout) : NULL;
    const char *mt = move ? method_getTypeEncoding(move) : NULL;
    if (!lt || !mt || lt[0] != 'v' || mt[0] != 'v' || method_getNumberOfArguments(layout) != 2 ||
        method_getNumberOfArguments(move) != 2) return;
    // Materialize inherited methods on the exact target before hooking.
    class_addMethod(cls,@selector(layoutSubviews),method_getImplementation(layout),lt);
    class_addMethod(cls,@selector(didMoveToWindow),method_getImplementation(move),mt);
    MSHookMessageEx(cls,@selector(layoutSubviews),(IMP)ICVBLayout,&ICVBLayoutOriginal);
    MSHookMessageEx(cls,@selector(didMoveToWindow),(IMP)ICVBMove,&ICVBMoveOriginal);
    ICVBHostClass = cls;
    for (UIWindow *window in UIApplication.sharedApplication.windows) ICVBScan(window);
}
__attribute__((constructor)) static void ICVideoBackgroundInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported() || getuid() != 501 || geteuid() != 501 ||
            ![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.springboard"] ||
            ![NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            ICVBStates = [NSHashTable weakObjectsHashTable];
            ICVBIO = dispatch_queue_create("com.jsxl.islandcanvas.video.runtime",DISPATCH_QUEUE_SERIAL);
            ICVBConfig = ICVideoBackgroundDefaults();
            uint32_t result = notify_register_dispatch("com.apple.springboard.lockstate",&ICVBLockToken,
                dispatch_get_main_queue(), ^(__unused int token) {
                    ICVBLocked = ICVBReadLock();
                    if (ICVBLocked && [ICVBConfig[@"hideWhenLocked"] boolValue]) ICVBStopAll();
                    else { ICVBRead(); ICVBRefresh(); }
                });
            if (result != NOTIFY_STATUS_OK) ICVBLockToken = -1;
            ICVBLocked = ICVBReadLock();
            static int settingsToken = -1;
            notify_register_dispatch(ICVideoBackgroundChangedNotification.UTF8String,&settingsToken,
                dispatch_get_main_queue(), ^(__unused int token) {
                    // Never let an in-flight old choice apply after a stop.
                    ++ICVBGeneration; ICVBConfig = nil; ICVBStopAll(); ICVBRead();
                });
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                    ++ICVBGeneration; ICVBConfig = nil; ICVBStopAll();
                    ICVBAsset = nil; ICVBImage = nil; ICVBRevision = nil;
                    ICVBRemoveSnapshot(ICVBSnapshot); ICVBSnapshot = nil;
                }];
            ICVBInstall(); ICVBRead();
            __block unsigned round = 0;
            NSTimer *timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t) {
                ICVBLocked = ICVBReadLock();
                if (++round % 3 == 0) { ICVBInstall(); ICVBRead(); }
                if (ICVBVerifiedAt <= 0 || CACurrentMediaTime()-ICVBVerifiedAt > 8) { ICVBConfig = nil; ICVBStopAll(); }
                ICVBRefresh();
            }];
            [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        });
    }
}
