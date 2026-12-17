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
#import <dlfcn.h>
#import <errno.h>
#import <math.h>
#import <stdio.h>
#import "../Shared/ICVideoBackground.h"
#import "../Shared/ICDeviceSupport.h"
extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

#import "../Shared/ICVideoBudget.h"
#import "../Shared/ICVideoBackgroundPolicy.h"


static Class ICVBHostClass;
static IMP ICVBLayoutOriginal, ICVBMoveOriginal;
static NSHashTable *ICVBStates;
static NSHashTable *ICVBNotificationStates;
static Class ICVBNotificationControllerClass, ICVBNotificationViewClass;
static IMP ICVBNotificationLayoutOriginal;
static char ICVBNotificationStateKey;
static NSDictionary *ICVBConfig;
static dispatch_queue_t ICVBIO;
static NSUInteger ICVBGeneration;
static BOOL ICVBReading, ICVBAgain, ICVBRefreshing, ICVBRefreshQueued, ICVBLocked = YES, ICVBDisplayOff;
static BOOL ICVBMediaPlayingKnown, ICVBMediaPlaying, ICVBMediaRemoteReady;
static CFTimeInterval ICVBMediaPlayingAt;
static NSUInteger ICVBMediaQuerySerial;
typedef void (*ICVBPlayingFunction)(dispatch_queue_t, void (^)(Boolean));
typedef void (*ICVBRegisterFunction)(dispatch_queue_t);
static ICVBPlayingFunction ICVBGetPlaying;
static void *ICVBMediaRemoteHandle;
static NSMutableArray *ICVBMediaObservers;
static int ICVBLockToken = -1, ICVBDisplayToken = -1;
static char ICVBStateKey;
static int ICVBMode;
static BOOL ICVBWarm;
static NSUInteger ICVBCoolTicket;
static void ICVBRefresh(void);
static void ICVBRequestRefresh(void);
static void ICVBRead(void);
static void ICVBInstall(void);
static void ICVBInstallNotificationHook(void);
static void ICVBQueryMediaPlaying(void);
static BOOL ICVBTriggerAllowed(void);
static void ICVBLog(unsigned code);
static void ICVBRemoveSnapshot(NSString *snapshot) {
    if (!snapshot.length) return;
    dispatch_async(ICVBIO, ^{ [[NSFileManager defaultManager] removeItemAtPath:snapshot.stringByDeletingLastPathComponent error:nil]; });
}
// A single immutable snapshot and a single decoder per physical selection.
// Only rendering layers belong to hosts. A shared secondary never starts a second player.
@interface ICVBMedia : NSObject
@property(nonatomic) CFTimeInterval verified;
@property(nonatomic) BOOL highLoad, parked;
@property(nonatomic) NSUInteger parkToken;
@property(nonatomic,copy) NSString *identifier, *revision, *snapshot;
@property(nonatomic,strong) UIImage *poster, *animation, *finalFrame;
@property(nonatomic,strong) NSArray<UIImage *> *animationFrames;
@property(nonatomic,strong) NSArray<NSNumber *> *animationDurations;
@property(nonatomic) BOOL loopSetting, completed;
@property(nonatomic) ICVideoBackgroundScope scope;
@property(nonatomic,strong) AVAsset *asset;
@property(nonatomic,strong) AVPlayer *player;
@property(nonatomic,strong) AVPlayerLooper *looper;
@property(nonatomic,strong) id stallObserver, endObserver;
- (void)stop;
@end
@implementation ICVBMedia
- (void)stop {
    if (!self.player) return;
    self.parked=NO; ++self.parkToken;
    if (self.stallObserver) [[NSNotificationCenter defaultCenter] removeObserver:self.stallObserver];
    if (self.endObserver) [[NSNotificationCenter defaultCenter] removeObserver:self.endObserver];
    self.stallObserver=nil; self.endObserver=nil;
    [self.player pause]; [self.looper disableLooping];
    if ([self.player isKindOfClass:AVQueuePlayer.class]) [(AVQueuePlayer *)self.player removeAllItems];
    else [self.player replaceCurrentItemWithPlayerItem:nil];
    self.looper = nil; self.player = nil;
}
- (void)dealloc { ICVBRemoveSnapshot(_snapshot); }
@end
static NSMutableDictionary<NSNumber *,ICVBMedia *> *ICVBCache;
static NSSet<NSNumber *> *ICVBWanted;
static NSTimer *ICVBWatchdog;


static BOOL ICVBDarkBackdropColor(CGColorRef color) {
    if (!color || CGColorGetAlpha(color)<.5) return NO;
    CGColorSpaceRef space=CGColorGetColorSpace(color);
    CGColorSpaceModel model=space?CGColorSpaceGetModel(space):kCGColorSpaceModelUnknown;
    const CGFloat *components=CGColorGetComponents(color);
    size_t count=CGColorGetNumberOfComponents(color);
    CGFloat r=0,g=0,b=0,a=CGColorGetAlpha(color);
    if (model==kCGColorSpaceModelMonochrome && count>=2) r=g=b=components[0];
    else if ((model==kCGColorSpaceModelRGB || model==kCGColorSpaceModelXYZ) && count>=4) {
        r=components[0];g=components[1];b=components[2];
    } else {
        UIColor *converted=[UIColor colorWithCGColor:color];
        if (![converted getRed:&r green:&g blue:&b alpha:&a]) return NO;
    }
    return a>=.5 && isfinite(r) && isfinite(g) && isfinite(b) && MAX(r,MAX(g,b))<.10;
}
@interface ICVBState : NSObject
@property(nonatomic,weak) UIView *host;
@property(nonatomic,strong) UIView *surface;
@property(nonatomic,strong) UIImageView *imageView;
@property(nonatomic,strong) UIVisualEffectView *glassView;
@property(nonatomic,strong) CAKeyframeAnimation *gifAnimation;
@property(nonatomic,strong) AVPlayerLayer *playerLayer;
@property(nonatomic,weak) ICVBMedia *media;
@property(nonatomic,strong) UIColor *originalColor;
@property(nonatomic,strong) UIColor *appliedClear;
@property(nonatomic,strong) id originalLayerColor;
@property(nonatomic,strong) id appliedLayerColor;
@property(nonatomic) CFTimeInterval transitionDeadline;
@property(nonatomic) CGRect previousBounds, previousFrame, rect;
@property(nonatomic) BOOL visible, observedVisible, playing, glassEnabled, notificationHost, lockScreenHost;
@property(nonatomic) ICVideoBackgroundScope selectedScope;
@property(nonatomic,copy) NSString *sourceIdentifier;
@property(nonatomic,weak) UIWindow *window;
@property(nonatomic,weak) UIView *parent;
- (void)stop;
- (void)clearPill:(BOOL)clear;
@end
@implementation ICVBState
- (void)clearPill:(BOOL)clear {
    UIView *host=self.host;
    BOOL ownsView=self.appliedClear && (host.backgroundColor==self.appliedClear || [host.backgroundColor isEqual:self.appliedClear]);
    CGColorRef layer=host.layer.backgroundColor;
    BOOL ownsLayer=self.appliedLayerColor && layer && CGColorEqualToColor(layer,(__bridge CGColorRef)self.appliedLayerColor);
    if (!clear) {
        if (ownsView) host.backgroundColor=self.originalColor;
        if (ownsLayer) host.layer.backgroundColor=(__bridge CGColorRef)self.originalLayerColor;
        self.appliedClear=nil;self.originalColor=nil;self.appliedLayerColor=nil;self.originalLayerColor=nil;
        return;
    }
    if (ownsView || ownsLayer) return;
    self.appliedClear=nil;self.originalColor=nil;self.appliedLayerColor=nil;self.originalLayerColor=nil;
    UIColor *viewColor=host.backgroundColor;
    layer=host.layer.backgroundColor;
    if (!ICVBDarkBackdropColor(viewColor.CGColor) && !ICVBDarkBackdropColor(layer)) return;
    self.originalColor=viewColor;
    self.originalLayerColor=layer?(__bridge id)layer:nil;
    host.backgroundColor=UIColor.clearColor;
    if (ICVBDarkBackdropColor(layer)) host.layer.backgroundColor=UIColor.clearColor.CGColor;
    self.appliedClear=host.backgroundColor;
    self.appliedLayerColor=host.layer.backgroundColor?(__bridge id)host.layer.backgroundColor:nil;
}
- (void)stop {
    if (self.appliedClear) [self clearPill:NO];
    if (!self.surface) return;
    self.playerLayer.player=nil; [self.playerLayer removeFromSuperlayer];
    [self.imageView.layer removeAnimationForKey:@"icvb.gif.once"];
    [self.imageView stopAnimating]; self.imageView.image=nil;
    [self.glassView removeFromSuperview]; [self.surface removeFromSuperview];
    self.surface=nil; self.imageView=nil; self.glassView=nil; self.gifAnimation=nil; self.playerLayer=nil; self.media=nil; self.playing=NO;
}
@end
static __weak ICVBState *ICVBChosen;
static void ICVBStopSurfacesAndPlayers(void) {
    for (ICVBState *state in ICVBStates.allObjects) [state stop];
    for (ICVBState *state in ICVBNotificationStates.allObjects) [state stop];
    for (ICVBMedia *media in ICVBCache.allValues) [media stop];
    ICVBChosen=nil; ICVBWanted=[NSSet set];
}
static void ICVBStopAll(void) {
    ICVBStopSurfacesAndPlayers(); [ICVBWatchdog invalidate]; ICVBWatchdog=nil;
}

enum {
    ICVBLogHost = 1, ICVBLogGatePlaying, ICVBLogGateIdentity, ICVBLogReadFailed,
    ICVBLogLoadFailed, ICVBLogVideoStart, ICVBLogVideoEnded, ICVBLogGlass,
    ICVBLogNotificationHostMissing, ICVBLogLockScreenHostMissing
};
static const char *ICVBLogName(unsigned code) {
    switch (code) {
        case ICVBLogHost: return "host-active";
        case ICVBLogGatePlaying: return "trigger-playing-deny";
        case ICVBLogGateIdentity: return "trigger-app-identity-unavailable";
        case ICVBLogReadFailed: return "library-read-deny";
        case ICVBLogLoadFailed: return "media-validate-deny";
        case ICVBLogVideoStart: return "video-start";
        case ICVBLogVideoEnded: return "video-single-run-ended";
        case ICVBLogGlass: return "glass-regular-enabled";
        case ICVBLogNotificationHostMissing: return "notification-host-unverified";
        case ICVBLogLockScreenHostMissing: return "lockscreen-host-unverified";
        default: return NULL;
    }
}
static void ICVBLog(unsigned code) {
    if (![ICVBConfig[@"diagnosticLogging"] boolValue] || !ICVBIO) return;
    const char *event = ICVBLogName(code);
    if (!event) return;
    dispatch_async(ICVBIO, ^{
        @autoreleasepool {
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"islandcanvas-video-runtime.log"];
            int fd = open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_CLOEXEC|O_NOFOLLOW,0600);
            if (fd < 0) return;
            struct stat st;
            if (fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_uid != geteuid() || st.st_nlink != 1 || (st.st_mode & 0077)) { close(fd); return; }
            if (st.st_size > 32768 && ftruncate(fd,0)) { close(fd); return; }
            char line[64]; int length = snprintf(line,sizeof(line),"event=%s\\n",event);
            if (length > 0 && (size_t)length < sizeof(line)) {
                size_t offset = 0;
                while (offset < (size_t)length) {
                    ssize_t n = write(fd,line+offset,(size_t)length-offset);
                    if (n < 0 && errno == EINTR) continue;
                    if (n <= 0) break;
                    offset += (size_t)n;
                }
            }
            close(fd);
        }
    });
}
static void ICVBLogMissingHost(BOOL locked) {
    static BOOL notificationLogged, lockScreenLogged;
    if (![ICVBConfig[@"diagnosticLogging"] boolValue]) return;
    BOOL *once=locked?&lockScreenLogged:&notificationLogged;
    if (*once) return;
    *once=YES; ICVBLog(locked?ICVBLogLockScreenHostMissing:ICVBLogNotificationHostMissing);
}
static NSString *ICVBMRKey(const char *symbol, NSString *fallback) {
    CFStringRef *address = ICVBMediaRemoteHandle ? dlsym(ICVBMediaRemoteHandle,symbol) : NULL;
    if (address && *address && CFGetTypeID(*address) == CFStringGetTypeID()) return (__bridge NSString *)*address;
    return fallback;
}
static BOOL ICVBValidBundleIdentifier(NSString *identifier) {
    if (![identifier isKindOfClass:NSString.class] || identifier.length<3 || identifier.length>255) return NO;
    NSData *data=[identifier dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    if (!data) return NO;
    const unsigned char *s=data.bytes; size_t n=data.length, label=0; unsigned int labels=0; unsigned char previous=0;
    for (size_t i=0;i<n;i++) {
        unsigned char c=s[i];
        if (c=='.') { if (!label || previous=='-') return NO; labels++; label=0; previous=c; continue; }
        BOOL alnum=(c>='A'&&c<='Z')||(c>='a'&&c<='z')||(c>='0'&&c<='9');
        if (!alnum && c!='-') return NO;
        if (!label && c=='-') return NO;
        if (++label>63) return NO;
        previous=c;
    }
    return labels>0 && label>0 && previous!='-';
}
static id ICVBValidatedObjectGetter(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return nil;
    Method method=class_getInstanceMethod(object_getClass(object),selector);
    const char *type=method?method_getTypeEncoding(method):NULL;
    if (!type || type[0]!='@' || method_getNumberOfArguments(method)!=2) return nil;
    return ((id(*)(id,SEL))objc_msgSend)(object,selector);
}
static NSString *ICVBNowPlayingBundleIdentifier(void) {
    @try {
        Class cls=NSClassFromString(@"SBMediaController");
        SEL shared=NSSelectorFromString(@"sharedInstance"), now=NSSelectorFromString(@"nowPlayingApplication");
        Method factory=cls?class_getClassMethod(cls,shared):NULL;
        const char *type=factory?method_getTypeEncoding(factory):NULL;
        if (!type || type[0]!='@' || method_getNumberOfArguments(factory)!=2) return nil;
        id controller=((id(*)(id,SEL))objc_msgSend)((id)cls,shared);
        id application=ICVBValidatedObjectGetter(controller,now);
        id raw=ICVBValidatedObjectGetter(application,NSSelectorFromString(@"bundleIdentifier"));
        return ICVBValidBundleIdentifier(raw)?raw:nil;
    } @catch (__unused NSException *exception) { return nil; }
}
static BOOL ICVBTriggerAllowedForSource(NSString *sourceIdentifier) {
    NSInteger mode=[ICVBConfig[@"triggerMode"] integerValue];
    BOOL fresh=ICVBMediaPlayingKnown && ICVBMediaPlayingIsFresh(CACurrentMediaTime(),ICVBMediaPlayingAt);
    NSString *nowPlaying=ICVBNowPlayingBundleIdentifier();
    NSString *source=ICVBValidBundleIdentifier(sourceIdentifier)?sourceIdentifier:nowPlaying;
    BOOL identity=ICVBValidBundleIdentifier(source) &&
        (!ICVBValidBundleIdentifier(sourceIdentifier) || [sourceIdentifier isEqualToString:nowPlaying]);
    NSArray *allowed=ICVBConfig[@"selectedApps"];
    BOOL matches=identity && [allowed isKindOfClass:NSArray.class] && [allowed containsObject:source];
    return ICVBTriggerAllows((int)mode,fresh,ICVBMediaPlaying,identity,matches);
}
static BOOL ICVBTriggerAllowed(void) { return ICVBTriggerAllowedForSource(nil); }
static void ICVBQueryMediaPlaying(void) {
    if (!ICVBGetPlaying) { ICVBMediaPlayingKnown=NO; ICVBMediaPlaying=NO; ICVBMediaPlayingAt=0; return; }
    NSUInteger serial = ++ICVBMediaQuerySerial;
    ICVBGetPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (serial != ICVBMediaQuerySerial) return;
            ICVBMediaPlayingKnown=YES; ICVBMediaPlaying=(playing != 0); ICVBMediaPlayingAt=CACurrentMediaTime();
            ICVBRequestRefresh();
        });
    });
}
static void ICVBStartMediaRemote(void) {
    ICVBMediaRemoteHandle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",RTLD_LAZY|RTLD_LOCAL);
    if (!ICVBMediaRemoteHandle) return;
    ICVBGetPlaying=(ICVBPlayingFunction)dlsym(ICVBMediaRemoteHandle,"MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    ICVBRegisterFunction registerNotifications=(ICVBRegisterFunction)dlsym(ICVBMediaRemoteHandle,"MRMediaRemoteRegisterForNowPlayingNotifications");
    if (registerNotifications) registerNotifications(dispatch_get_main_queue());
    static const char *symbols[]={
        "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
        "kMRMediaRemoteNowPlayingInfoDidChangeNotification"
    };
    for (NSUInteger i=0;i<sizeof(symbols)/sizeof(symbols[0]);i++) {
        NSString *fallback=[NSString stringWithUTF8String:symbols[i]];
        NSString *name=ICVBMRKey(symbols[i],fallback);
        id token=[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            ICVBMediaPlayingKnown=NO; ICVBMediaPlaying=NO; ICVBMediaPlayingAt=0;
            ICVBQueryMediaPlaying(); ICVBRequestRefresh();
        }];
        [ICVBMediaObservers addObject:token];
    }
    ICVBMediaRemoteReady=(ICVBGetPlaying!=NULL);
    ICVBQueryMediaPlaying();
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
static AVAsset *ICVBPrepareVideo(NSURL *url, BOOL *highLoad) {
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
    // AVCompositionTrack can report zero fps. Measure the original file, not the composition.
    *highLoad=ICVBUseProxy(size.width,size.height,track.nominalFrameRate);
    video.preferredTransform = track.preferredTransform;
    return composition;
}

// Utility queue only. Cap both the per-frame dimensions and aggregate memory.
static BOOL ICVBPrepareImage(NSURL *url, ICVBMedia *media) {
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);
    if (!src) return NO;
    size_t count=CGImageSourceGetCount(src);
    BOOL gif = [url.pathExtension.lowercaseString isEqual:@"gif"];
    CFStringRef type=CGImageSourceGetType(src);
    BOOL ok = type && CFEqual(type,gif?CFSTR("com.compuserve.gif"):CFSTR("public.png")) &&
        count>0 && count<=(gif?40:1) && CGImageSourceGetStatus(src)==kCGImageStatusComplete;
    NSMutableArray *frames=[NSMutableArray array], *durations=[NSMutableArray array]; double duration=0; size_t pixels=0;
    for (size_t i=0; ok && i<count; ++i) { @autoreleasepool {
        NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,i,NULL));
        double w=[props[(id)kCGImagePropertyPixelWidth] doubleValue], h=[props[(id)kCGImagePropertyPixelHeight] doubleValue];
        if (!(w>=1 && h>=1 && w<=3840 && h<=3840 && w*h<=8294400) ||
            (gif && (w>1600 || h>1600 || w*h>10000000-pixels))) { ok=NO; break; }
        pixels+=(size_t)(w*h);
        CGImageRef frame = CGImageSourceCreateThumbnailAtIndex(src,i,(__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(id)kCGImageSourceThumbnailMaxPixelSize:gif?@256:@768,
            (id)kCGImageSourceShouldCacheImmediately:@YES,(id)kCGImageSourceCreateThumbnailWithTransform:@YES});
        if (!frame) { ok=NO; break; }
        UIImage *image=[UIImage imageWithCGImage:frame]; CGImageRelease(frame);
        if (!image) { ok=NO; break; } [frames addObject:image];
        NSDictionary *info=props[(id)kCGImagePropertyGIFDictionary];
        double delay=[info[(id)kCGImagePropertyGIFUnclampedDelayTime] ?: info[(id)kCGImagePropertyGIFDelayTime] doubleValue];
        double frameDuration=isfinite(delay) && delay>0 ? MIN(10.,MAX(1./24.,delay)) : .10;
        [durations addObject:@(frameDuration)]; duration += frameDuration;
    }}
    CFRelease(src);
    if (!ok || !frames.count) return NO;
    media.poster=frames.firstObject;
    if (count>1) {
        media.animationFrames=[frames copy]; media.animationDurations=[durations copy];
        media.animation=[UIImage animatedImageWithImages:frames duration:duration];
    }
    return YES;
}
static ICVBMedia *ICVBLoad(ICVideoBackgroundScope scope, NSString *identifier, ICVBMedia *old, BOOL loopEnabled) {
    NSURL *url=ICVideoBackgroundMaterialURL(scope,identifier);
    NSString *metadataRevision=nil, *revision=nil, *snapshot=nil, *oldRevision=old.revision;
    if (!url || !ICVBMetadataRevision(url,&metadataRevision)) return nil;
    ICVBMedia *media=nil;
    if ([oldRevision isEqualToString:metadataRevision] && old.loopSetting==loopEnabled) {
        revision = metadataRevision; media=old;
    } else {
        snapshot=ICVBCopySnapshot(url,&revision);
        if (!snapshot) return nil;
        media=[ICVBMedia new]; media.revision=revision; media.identifier=identifier; media.snapshot=snapshot; media.loopSetting=loopEnabled;
        NSURL *privateURL=[NSURL fileURLWithPath:snapshot];
        if ([@[@"gif",@"png"] containsObject:url.pathExtension.lowercaseString]) {
            if (!ICVBPrepareImage(privateURL,media)) return nil;
            media.snapshot=nil; ICVBRemoveSnapshot(snapshot);
        } else {
            BOOL highLoad=NO;
            media.asset=ICVBPrepareVideo(privateURL,&highLoad);
            if (!media.asset) return nil;
            media.highLoad=highLoad;
            AVAssetImageGenerator *gen=[[AVAssetImageGenerator alloc] initWithAsset:media.asset];
            gen.maximumSize=CGSizeMake(480,480); gen.appliesPreferredTrackTransform=YES;
            CGImageRef still=[gen copyCGImageAtTime:kCMTimeZero actualTime:NULL error:nil];
            if (still) { media.poster=[UIImage imageWithCGImage:still]; CGImageRelease(still); }
            if (!loopEnabled) {
                CMTime finalTime=CMTimeSubtract(media.asset.duration,CMTimeMake(1,30));
                if (CMTIME_IS_INVALID(finalTime) || CMTimeCompare(finalTime,kCMTimeZero)<0) finalTime=kCMTimeZero;
                CGImageRef last=[gen copyCGImageAtTime:finalTime actualTime:NULL error:nil];
                if (last) { media.finalFrame=[UIImage imageWithCGImage:last]; CGImageRelease(last); }
            }
        }
    }
    NSString *confirmedRevision=nil;
    if (!ICVBMetadataRevision(url,&confirmedRevision) || ![revision isEqualToString:confirmedRevision]) return nil;
    media.scope=scope;
    return media;
}

static CGFloat ICVBHostCornerRadius(UIView *host,CGFloat height) {
    CALayer *presentation=(CALayer *)host.layer.presentationLayer;
    CGFloat radius=(presentation?:host.layer).cornerRadius;
    if (!(radius>0 && isfinite(radius))) radius=MIN(height/2,44);
    return radius;
}
@interface ICVBVideoSurface : UIView
@property(nonatomic,weak) AVPlayerLayer *videoLayer;
@end
@implementation ICVBVideoSurface
- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.videoLayer && !CGRectEqualToRect(self.videoLayer.frame,self.bounds)) self.videoLayer.frame=self.bounds;
    UIView *host=self.superview;
    CGFloat radius=ICVBHostCornerRadius(host,self.bounds.size.height);
    if (self.layer.cornerRadius!=radius) self.layer.cornerRadius=radius;
}
@end
static BOOL ICVBVisibleHost(UIView *host) {
    if (!host || object_getClass(host) != ICVBHostClass || !host.window) return NO;
    CGRect b=host.bounds;
    if (!(b.size.width>=20 && b.size.width<=500 && b.size.height>=18 && b.size.height<=450)) return NO;
    UIView *ancestor=host;
    for (int n=0;ancestor && n<32;n++,ancestor=ancestor.superview) {
        if (ancestor.hidden || !(ancestor.alpha>=.01)) return NO;
        if (ancestor==host.window) return YES;
    }
    return NO;
}
static int ICVBMediaPowerMode(ICVBMedia *media) {
    if (media.scope!=ICVideoBackgroundScopeLockScreen) return ICVBMode;
    NSProcessInfo *info=NSProcessInfo.processInfo;
    return ICVBPowerMode(ICVBDisplayOff,NO,NO,info.lowPowerModeEnabled,(int)info.thermalState);
}
static BOOL ICVBStart(ICVBMedia *media) {
    // A completed one-shot is a terminal presentation, even after its player is parked and torn down.
    if (media.completed) return YES;
    if (media.parked && media.player && !media.completed) {
        media.parked=NO; ++media.parkToken; [media.player play];
    }
    if (media.player) return YES;
    BOOL loop=ICVBLoopEnabled([ICVBConfig[@"loopEnabled"] boolValue]);
    media.loopSetting=loop; media.completed=NO;
    AVPlayerItem *item=[AVPlayerItem playerItemWithAsset:media.asset];
    item.preferredForwardBufferDuration=1;
    if (loop) {
        AVQueuePlayer *queue=[AVQueuePlayer queuePlayerWithItems:@[]];
        media.player=queue;
        media.looper=[AVPlayerLooper playerLooperWithPlayer:queue templateItem:item];
        if (!media.looper) { [media stop]; return NO; }
    } else {
        media.player=[AVPlayer playerWithPlayerItem:item];
        __weak ICVBMedia *weakMedia=media;
        __weak AVPlayer *weakPlayer=media.player;
        media.endObserver=[[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:item queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            ICVBMedia *current=weakMedia; AVPlayer *player=weakPlayer;
            if (!current || !player || current.player!=player || current.player.currentItem!=item || current.loopSetting || ICVBMediaPowerMode(current)!=2 || !ICVBTriggerAllowed()) return;
            [player pause]; current.completed=YES;
            if (current.finalFrame) {
                for (ICVBState *state in ICVBStates.allObjects) if (state.media==current && state.imageView) {
                    state.imageView.image=current.finalFrame;
                    state.playerLayer.player=nil; [state.playerLayer removeFromSuperlayer]; state.playerLayer=nil;
                }
                for (ICVBState *state in ICVBNotificationStates.allObjects) if (state.media==current && state.imageView) {
                    state.imageView.image=current.finalFrame;
                    state.playerLayer.player=nil; [state.playerLayer removeFromSuperlayer]; state.playerLayer=nil;
                }
            }
            ICVBRequestRefresh(); ICVBLog(ICVBLogVideoEnded);
        }];
    }
    media.player.muted=YES; media.player.volume=0;
    media.player.allowsExternalPlayback=NO;
    media.player.preventsDisplaySleepDuringVideoPlayback=NO;
    __weak ICVBMedia *weakMedia=media;
    media.stallObserver=[[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemPlaybackStalledNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            ICVBMedia *current=weakMedia;
            if (!current || current.completed || current.parked || ICVBMediaPowerMode(current)!=2 || !ICVBTriggerAllowed() || !current.player || current.player.currentItem!=note.object) return;
            [current.player play];
        }];
    [media.player play]; ICVBLog(ICVBLogVideoStart); return YES;
}
static CAKeyframeAnimation *ICVBGIFOneShot(ICVBMedia *media) {
    if (media.animationFrames.count<2 || media.animationFrames.count!=media.animationDurations.count) return nil;
    NSMutableArray *values=[NSMutableArray arrayWithCapacity:media.animationFrames.count+1];
    NSMutableArray *keyTimes=[NSMutableArray arrayWithCapacity:media.animationFrames.count+1];
    double total=0; for (NSNumber *d in media.animationDurations) total += MAX(1./24.,d.doubleValue);
    if (!(total>0 && isfinite(total))) return nil;
    double elapsed=0;
    for (NSUInteger i=0;i<media.animationFrames.count;i++) {
        UIImage *frame=media.animationFrames[i]; if (!frame.CGImage) return nil;
        [values addObject:(__bridge id)frame.CGImage]; [keyTimes addObject:@(elapsed/total)];
        elapsed+=MAX(1./24.,media.animationDurations[i].doubleValue);
    }
    [values addObject:(__bridge id)media.animationFrames.lastObject.CGImage]; [keyTimes addObject:@1.0];
    CAKeyframeAnimation *animation=[CAKeyframeAnimation animationWithKeyPath:@"contents"];
    animation.values=values; animation.keyTimes=keyTimes; animation.duration=total;
    animation.calculationMode=kCAAnimationDiscrete; animation.repeatCount=0;
    animation.fillMode=kCAFillModeForwards; animation.removedOnCompletion=NO;
    return animation;
}
static int ICVBStatePowerMode(ICVBState *state) {
    if (!state.lockScreenHost) return ICVBMode;
    NSProcessInfo *info=NSProcessInfo.processInfo;
    return ICVBPowerMode(ICVBDisplayOff,NO,NO,info.lowPowerModeEnabled,(int)info.thermalState);
}
static void ICVBApply(ICVBState *state, ICVBMedia *media) {
    state.transitionDeadline=0;
    UIView *host=state.host;
    int powerMode=ICVBStatePowerMode(state);
    BOOL triggerAllowed=ICVBTriggerAllowedForSource(state.sourceIdentifier);
    BOOL playing=media && triggerAllowed && powerMode==2 && !(ICVBWarm && media.highLoad) && (media.asset || media.animation);
    BOOL glass=[ICVBConfig[@"glassEnabled"] boolValue];
    if (!powerMode || !triggerAllowed) { [state stop]; return; }
    if (!media || (!playing && !media.poster)) { [state stop]; return; }
    if (!state.surface || media!=state.media || playing!=state.playing || glass!=state.glassEnabled ||
        (playing && media.asset && ((!media.player && !media.completed) || (media.parked && !media.completed)))) {
        [state stop];
        ICVBVideoSurface *surface=[[ICVBVideoSurface alloc] initWithFrame:host.bounds];
        surface.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        surface.userInteractionEnabled=NO; surface.accessibilityElementsHidden=YES;
        surface.clipsToBounds=YES; surface.layer.cornerCurve=kCACornerCurveContinuous;
        state.surface=surface; state.media=media; state.playing=playing; state.glassEnabled=glass;
        if (playing && media.asset) {
            if (!ICVBStart(media)) { [state stop]; return; }
            state.imageView=[[UIImageView alloc] initWithImage:media.poster];
            state.imageView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
            [surface addSubview:state.imageView];
            if (!media.completed) {
                state.playerLayer=[AVPlayerLayer playerLayerWithPlayer:media.player];
                [(ICVBVideoSurface *)surface setVideoLayer:state.playerLayer];
                [surface.layer addSublayer:state.playerLayer];
            } else state.imageView.image=media.finalFrame ?: media.poster;
        } else if (playing && media.animationFrames.count>1) {
            BOOL loop=ICVBLoopEnabled([ICVBConfig[@"loopEnabled"] boolValue]);
            state.imageView=[[UIImageView alloc] initWithImage:loop?media.animation:media.poster];
            state.imageView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
            [surface addSubview:state.imageView];
            if (loop) [state.imageView startAnimating];
            else {
                state.gifAnimation=ICVBGIFOneShot(media);
                if (state.gifAnimation) [state.imageView.layer addAnimation:state.gifAnimation forKey:@"icvb.gif.once"];
            }
        } else {
            state.imageView=[[UIImageView alloc] initWithImage:playing?media.animation:media.poster];
            state.imageView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
            [surface addSubview:state.imageView];
            if (playing && media.animation) [state.imageView startAnimating];
        }
        if (glass) {
            UIVisualEffectView *effect=[[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleRegular]];
            effect.frame=surface.bounds; effect.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
            effect.userInteractionEnabled=NO; effect.accessibilityElementsHidden=YES;
            state.glassView=effect; [surface addSubview:effect]; ICVBLog(ICVBLogGlass);
        }
    }
    UIView *surface=state.surface;
    if (surface.superview!=host) [host insertSubview:surface atIndex:0];
    if (!CGRectEqualToRect(surface.frame,host.bounds)) surface.frame=host.bounds;
    CGFloat radius=ICVBHostCornerRadius(host,host.bounds.size.height);
    if (surface.layer.cornerRadius!=radius) surface.layer.cornerRadius=radius;
    CGFloat opacity=[ICVBConfig[@"opacity"] doubleValue];
    if (surface.alpha!=opacity) surface.alpha=opacity;
    if (state.imageView) {
        if (state.imageView.contentMode!=UIViewContentModeScaleAspectFill) state.imageView.contentMode=UIViewContentModeScaleAspectFill;
        if (!CGRectEqualToRect(state.imageView.frame,surface.bounds)) state.imageView.frame=surface.bounds;
    }
    if (state.glassView && !CGRectEqualToRect(state.glassView.frame,surface.bounds)) state.glassView.frame=surface.bounds;
    if (state.playerLayer) {
        AVLayerVideoGravity gravity=AVLayerVideoGravityResizeAspectFill;
        if (![state.playerLayer.videoGravity isEqual:gravity]) state.playerLayer.videoGravity=gravity;
        if (!CGRectEqualToRect(state.playerLayer.frame,surface.bounds)) state.playerLayer.frame=surface.bounds;
    }
    if (!state.notificationHost) [state clearPill:[ICVBConfig[@"hideBlackPill"] boolValue]];
}
static void ICVBApplyPending(ICVBState *state) {
    if (!state || !ICVBStatePowerMode(state) || !ICVBTriggerAllowedForSource(state.sourceIdentifier)) {
        [state stop]; return;
    }
    UIView *host=state.host;
    CFTimeInterval now=CACurrentMediaTime();
    if (!state.transitionDeadline) state.transitionDeadline=now+8.0;
    if (now>=state.transitionDeadline) { [state stop]; return; }
    if (!state.surface || !host) return;
    // Called only on main; keep the last ready frame while a newly selected
    // independent-library item is being validated and decoded in the utility queue.
    if (!CGRectEqualToRect(state.surface.frame,host.bounds)) state.surface.frame=host.bounds;
    if (state.imageView && !CGRectEqualToRect(state.imageView.frame,state.surface.bounds))
        state.imageView.frame=state.surface.bounds;
    if (state.playerLayer && !CGRectEqualToRect(state.playerLayer.frame,state.surface.bounds))
        state.playerLayer.frame=state.surface.bounds;
    CGFloat radius=ICVBHostCornerRadius(host,host.bounds.size.height);
    if (state.surface.layer.cornerRadius!=radius) state.surface.layer.cornerRadius=radius;
}
static void ICVBTrackActivePlayer(NSMutableSet *active, ICVBState *state) {
    ICVBMedia *media=state.media;
    if (state.playing && state.surface && media.player && (!media.completed || !media.finalFrame)) [active addObject:media];
}

static void ICVBPowerChanged(void);
// NSNumber cache keys always identify the resolved selection AND directory.
// Empty Compact/Expanded overrides use Main's common material; explicit
// overrides own keys 1/2. Notifications keep Main=4 (or LockScreen=5).
static ICVideoBackgroundScope ICVBSelectionScopeForRole(NSDictionary *settings, ICVideoBackgroundScope role) {
    BOOL hasOverride=ICVideoBackgroundSelectedIDForIndependentScope(settings,role).length>0;
    return (ICVideoBackgroundScope)ICVBMaterialScopeForRole((int)role,hasOverride);
}
static BOOL ICVBRoleAvailable(NSDictionary *settings, ICVideoBackgroundScope scope) {
    BOOL main=[settings[@"mainEnabled"] boolValue], compact=[settings[@"compactEnabled"] boolValue];
    BOOL expanded=[settings[@"expandedEnabled"] boolValue], side=[settings[@"sideEnabled"] boolValue];
    BOOL notification=[settings[@"notificationEnabled"] boolValue], lockScreen=[settings[@"lockScreenEnabled"] boolValue];
    if (scope==ICVideoBackgroundScopeMain) return ICVBRoleEnabled(1,main,compact,expanded,side,notification,lockScreen) ||
        ICVBRoleEnabled(2,main,compact,expanded,side,notification,lockScreen) || ICVBRoleEnabled(4,main,compact,expanded,side,notification,lockScreen);
    if (scope==ICVideoBackgroundScopeCompact) return ICVBRoleEnabled(1,main,compact,expanded,side,notification,lockScreen);
    if (scope==ICVideoBackgroundScopeExpanded) return ICVBRoleEnabled(2,main,compact,expanded,side,notification,lockScreen);
    if (scope==ICVideoBackgroundScopeSide) return ICVBRoleEnabled(3,main,compact,expanded,side,notification,lockScreen);
    if (scope==ICVideoBackgroundScopeLockScreen) return ICVBRoleEnabled(5,main,compact,expanded,side,notification,lockScreen);
    return NO;
}
static void ICVBRead(void) {
    if (ICVBReading) { ICVBAgain=YES; return; }
    ICVBReading=YES;
    NSUInteger generation=ICVBGeneration;
    NSSet *wanted=ICVBWanted;
    NSDictionary *previous=[ICVBCache copy];
    dispatch_async(ICVBIO, ^{ @autoreleasepool {
        NSDictionary *settings=ICVideoBackgroundReadSettings();
        NSMutableDictionary *loaded=[NSMutableDictionary dictionary];
        if (settings && [settings[@"enabled"] boolValue] && [settings[@"opacity"] doubleValue]>0) {
            for (NSNumber *key in wanted) {
                ICVideoBackgroundScope scope=key.integerValue;
                if (!ICVBRoleAvailable(settings,scope)) continue;
                NSString *identifier=ICVideoBackgroundSelectedIDForIndependentScope(settings,scope);
                if (!identifier.length) continue;
                ICVideoBackgroundScope storageScope=scope;
                ICVBMedia *media=ICVBLoad(storageScope,identifier,previous[key],[settings[@"loopEnabled"] boolValue]);
                if (media) loaded[key]=media;
                else ICVBLog(ICVBLogLoadFailed);
            }
        }
        if (wanted.count) {
            NSDictionary *current=ICVideoBackgroundReadSettings();
            if (![current isEqualToDictionary:settings]) settings=nil;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            ICVBReading=NO;
            if (generation != ICVBGeneration) {
                if (ICVBAgain) { ICVBAgain=NO; ICVBRead(); } return;
            }
            BOOL same=[ICVBConfig isEqualToDictionary:settings] && [wanted isEqualToSet:ICVBWanted];
            for (NSNumber *key in wanted) {
                ICVBMedia *live=ICVBCache[key];
                if (!live || live!=loaded[key] || CACurrentMediaTime()-live.verified>8) { same=NO; break; }
            }
            if (same && wanted.count && !ICVBAgain) {
                for (NSNumber *key in wanted) ICVBCache[key].verified=CACurrentMediaTime();
                return;
            }
            BOOL loopChanged=ICVBConfig && ![ICVBConfig[@"loopEnabled"] isEqual:settings[@"loopEnabled"]];
            if (loopChanged) {
                for (ICVBMedia *media in ICVBCache.allValues) [media stop];
                ICVBLog(ICVBLogVideoStart);
            }
            ICVBConfig=settings;
            for (NSNumber *key in ICVBCache.allKeys) {
                ICVBMedia *old=ICVBCache[key];
                ICVideoBackgroundScope scope=key.integerValue;
                NSString *selected=ICVideoBackgroundSelectedIDForIndependentScope(settings,scope);
                if (![settings[@"enabled"] boolValue] || !ICVBRoleAvailable(settings,scope) || ![old.identifier isEqual:selected] ||
                    ([wanted containsObject:key] && old!=loaded[key])) {
                    [old stop]; [ICVBCache removeObjectForKey:key];
                }
            }
            if (settings && [settings[@"enabled"] boolValue]) {
                for (NSNumber *key in loaded) {
                    ICVBMedia *media=loaded[key]; media.verified=CACurrentMediaTime(); ICVBCache[key]=media;
                }
                ICVBInstall();
            }
            ICVBPowerChanged();
            if (ICVBAgain) { ICVBAgain=NO; ICVBRead(); }
        });
    }});
}
static ICVBMedia *ICVBForHost(ICVBState *state, ICVideoBackgroundScope role, NSMutableSet *wanted) {
    // Only verified island states dispatch these three presentation roles.
    // Main/LockScreen are handled by the separately verified notification path.
    if (!state || (role!=ICVideoBackgroundScopeCompact && role!=ICVideoBackgroundScopeExpanded &&
                   role!=ICVideoBackgroundScopeSide) || !ICVBRoleAvailable(ICVBConfig,role)) return nil;
    ICVideoBackgroundScope scope=ICVBSelectionScopeForRole(ICVBConfig,role);
    NSString *identifier=ICVideoBackgroundSelectedIDForIndependentScope(ICVBConfig,scope);
    if (!identifier.length) return nil;
    NSNumber *key=@(scope); [wanted addObject:key];
    ICVBMedia *media=ICVBCache[key];
    return [media.identifier isEqual:identifier] && CACurrentMediaTime()-media.verified<=8 ? media : nil;
}
// No timer while inactive, disabled, invisible or display-off. Only revalidate
// live selections and their ownership. No window scan, no layout-driven I/O.
static void ICVBMaintain(NSSet *wanted, NSSet *activePlayers) {
    BOOL changed=![ICVBWanted isEqualToSet:wanted];
    if (changed) ICVBWanted=[wanted copy];
    CFTimeInterval now=CACurrentMediaTime();
    for (NSNumber *key in ICVBCache) {
        ICVBMedia *media=ICVBCache[key];
        if (ICVBMediaPowerMode(media)!=2 || (ICVBWarm && media.highLoad) || now-media.verified>8) {
            [media stop];
        } else if (media.player && !media.parked &&
                   ICVBShouldParkPlayer([wanted containsObject:key],[activePlayers containsObject:media])) {
            // Keep the queue only while some verified host actually presents it;
            // the short park also covers compact/expanded handoffs.
            [media.player pause]; media.parked=YES;
            NSUInteger ticket=++media.parkToken;
            __weak ICVBMedia *weak=media;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1400LL*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
                ICVBMedia *candidate=weak;
                if (candidate.parked && candidate.parkToken==ticket) [candidate stop];
            });
        }
    }
    if (!wanted.count) { [ICVBWatchdog invalidate]; ICVBWatchdog=nil; return; }
    if (!ICVBWatchdog) {
        ICVBWatchdog=[NSTimer timerWithTimeInterval:3.5 repeats:YES block:^(__unused NSTimer *t) {
            if ([ICVBConfig[@"triggerMode"] integerValue]==1 || [ICVBConfig[@"triggerMode"] integerValue]==2)
                ICVBQueryMediaPlaying();
            ICVBLocked=ICVBReadLock(); ICVBPowerChanged();
            if (ICVBWanted.count && !ICVBReading) ICVBRead();
        }];
        ICVBWatchdog.tolerance=.35;
        [NSRunLoop.mainRunLoop addTimer:ICVBWatchdog forMode:NSRunLoopCommonModes];
    }
    // Read a changed or uncached selection promptly; do not wait for the watchdog.
    if (changed) for (NSNumber *key in wanted) {
        ICVBMedia *media=ICVBCache[key];
        NSString *expected=ICVideoBackgroundSelectedIDForIndependentScope(ICVBConfig,key.integerValue);
        if (!media || ![media.identifier isEqualToString:expected] || now-media.verified>8) {
            ICVBRead(); break;
        }
    }
}
static void ICVBRefresh(void) {
    if (ICVBRefreshing || !NSThread.isMainThread) return;
    ICVBRefreshing=YES;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        if (![ICVBConfig[@"enabled"] boolValue] || [ICVBConfig[@"opacity"] doubleValue]<=0) {
            ICVBStopAll(); return;
        }
        NSArray *states=ICVBStates.allObjects;
        ICVBState *main=nil, *side=nil;
        if (ICVBMode) for (ICVBState *s in states) {
            UIView *host=s.host; s.visible=ICVBVisibleHost(host);
            if (!s.visible) continue;
            CGRect r=[host convertRect:host.bounds toView:host.window]; s.rect=r;
            if (!isfinite(r.origin.x) || !(r.origin.y>=-2 && r.origin.y<=MAX(75,host.window.safeAreaInsets.top+20)) ||
                !CGRectIntersectsRect(host.window.bounds,r)) { s.visible=NO; continue; }
            if (host.bounds.size.width<60) continue;
            if (!main || (s==ICVBChosen && main.host.bounds.size.height<=64) ||
                (host.bounds.size.height>64 && main.host.bounds.size.height<=64)) main=s;
        }
        if (main && [ICVBConfig[@"sideEnabled"] boolValue]) for (ICVBState *s in states) {
            if (s==main || !s.visible || s.host.window!=main.host.window || s.host.superview!=main.host.superview) continue;
            CGRect a=main.rect,b=s.rect;
            if (ICVBIsSidePair(a.origin.x,a.origin.y,a.size.width,a.size.height,b.origin.x,b.origin.y,b.size.width,b.size.height)) {
                if (side) { side=nil; break; } side=s;
            }
        }
        ICVBChosen=main;
        for (ICVBState *s in states) if (s!=main && s!=side && s.surface) [s stop];
        NSMutableSet *wanted=[NSMutableSet setWithCapacity:2];
        NSMutableSet *activePlayers=[NSMutableSet setWithCapacity:2];
        if (main) {
            ICVideoBackgroundScope scope=main.host.bounds.size.height>64?ICVideoBackgroundScopeExpanded:ICVideoBackgroundScopeCompact;
            ICVBMedia *media=ICVBForHost(main,scope,wanted);
            NSNumber *key=@(ICVBSelectionScopeForRole(ICVBConfig,scope));
            if (!media && [wanted containsObject:key]) ICVBApplyPending(main);
            else ICVBApply(main,media);
        }
        if (side) {
            ICVBMedia *media=ICVBForHost(side,ICVideoBackgroundScopeSide,wanted);
            NSNumber *key=@(ICVideoBackgroundScopeSide);
            if (!media && [wanted containsObject:key]) ICVBApplyPending(side);
            else ICVBApply(side,media);
        }
        for (ICVBState *notification in ICVBNotificationStates.allObjects) {
            UIView *host=notification.host;
            BOOL visible=host && host.window && !host.hidden && host.alpha>=.01 && host.bounds.size.width>=80 && host.bounds.size.height>=30;
            for (UIView *ancestor=host;visible && ancestor && ancestor!=host.window;ancestor=ancestor.superview)
                if (ancestor.hidden || ancestor.alpha<.01) visible=NO;
            if (!visible) { [notification stop]; continue; }
            BOOL locked=ICVBLocked;
            ICVideoBackgroundScope scope=locked?ICVideoBackgroundScopeLockScreen:ICVideoBackgroundScopeMain;
            notification.notificationHost=YES; notification.lockScreenHost=locked;
            notification.selectedScope=scope;
            BOOL roleEnabled=ICVBRoleEnabled(locked?5:4,[ICVBConfig[@"mainEnabled"] boolValue],
                [ICVBConfig[@"compactEnabled"] boolValue],[ICVBConfig[@"expandedEnabled"] boolValue],
                [ICVBConfig[@"sideEnabled"] boolValue],[ICVBConfig[@"notificationEnabled"] boolValue],
                [ICVBConfig[@"lockScreenEnabled"] boolValue]);
            if (!roleEnabled || !ICVBValidBundleIdentifier(notification.sourceIdentifier)) { [notification stop]; continue; }
            NSNumber *key=@(scope); [wanted addObject:key];
            if (!ICVBTriggerAllowedForSource(notification.sourceIdentifier)) { [notification stop]; continue; }
            ICVBMedia *media=ICVBCache[key];
            NSString *selected=ICVideoBackgroundSelectedIDForIndependentScope(ICVBConfig,scope);
            if (!media || ![media.identifier isEqualToString:selected] || CACurrentMediaTime()-media.verified>8)
                ICVBApplyPending(notification);
            else ICVBApply(notification,media);
        }
        for (ICVBState *state in ICVBStates.allObjects) ICVBTrackActivePlayer(activePlayers,state);
        for (ICVBState *state in ICVBNotificationStates.allObjects) ICVBTrackActivePlayer(activePlayers,state);
        ICVBMaintain(wanted,activePlayers);
    } @catch (__unused NSException *error) { ICVBStopAll(); }
    @finally { [CATransaction commit]; ICVBRefreshing=NO; }
}

static void ICVBRequestRefresh(void) {
    if (ICVBRefreshQueued) return;
    ICVBRefreshQueued=YES;
    dispatch_async(dispatch_get_main_queue(), ^{ ICVBRefreshQueued=NO; ICVBRefresh(); });
}
static void ICVBObserve(UIView *host) {
    if (!NSThread.isMainThread || object_getClass(host) != ICVBHostClass) return;
    ICVBState *state=objc_getAssociatedObject(host,&ICVBStateKey);
    if (!state) {
        state=[ICVBState new]; state.host=host;
        objc_setAssociatedObject(host,&ICVBStateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [ICVBStates addObject:state];
    }
    if (ICVBRefreshing || !ICVBMode || ![ICVBConfig[@"enabled"] boolValue]) return;
    BOOL visible=ICVBVisibleHost(host);
    if (state.observedVisible==visible && state.window==host.window && state.parent==host.superview &&
        CGRectEqualToRect(state.previousBounds,host.bounds) && CGRectEqualToRect(state.previousFrame,host.frame) &&
        (!state.surface || state.surface.superview==host)) return;
    state.window=host.window; state.parent=host.superview; state.observedVisible=visible;
    state.previousBounds=host.bounds; state.previousFrame=host.frame;
    if (state.surface) {
        if (!CGRectEqualToRect(state.surface.frame,host.bounds)) state.surface.frame=host.bounds;
        if (state.imageView && !CGRectEqualToRect(state.imageView.frame,state.surface.bounds))
            state.imageView.frame=state.surface.bounds;
        if (state.playerLayer && !CGRectEqualToRect(state.playerLayer.frame,state.surface.bounds))
            state.playerLayer.frame=state.surface.bounds;
        [state.surface setNeedsLayout]; [state.surface layoutIfNeeded];
    }
    ICVBRequestRefresh();
}
static void ICVBLayout(id object, SEL command) {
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

static UIView *ICVBFindNotificationView(UIView *root) {
    if (!root || !ICVBNotificationViewClass) return nil;
    NSMutableArray<UIView *> *level=[NSMutableArray arrayWithObject:root];
    NSUInteger visited=0;
    for (NSUInteger depth=0;depth<16 && level.count && visited<500;depth++) {
        NSMutableArray<UIView *> *next=[NSMutableArray array];
        for (UIView *view in level) {
            if (++visited>500) break;
            if (object_getClass(view)==ICVBNotificationViewClass) return view;
            if (next.count+view.subviews.count<=256) [next addObjectsFromArray:view.subviews];
        }
        level=next;
    }
    return nil;
}
static BOOL ICVBVerifiedBannerHost(UIView *host) {
    SEL selector=NSSelectorFromString(@"isBanner");
    Method method=host?class_getInstanceMethod(object_getClass(host),selector):NULL;
    const char *type=method?method_getTypeEncoding(method):NULL;
    if (!type || (type[0]!='B' && type[0]!='c') || method_getNumberOfArguments(method)!=2) return NO;
    return ((BOOL(*)(id,SEL))objc_msgSend)(host,selector);
}
static void ICVBNotificationLayout(id object, SEL command) {
    if (ICVBNotificationLayoutOriginal) ((void(*)(id,SEL))ICVBNotificationLayoutOriginal)(object,command);
    @try {
        if (object_getClass(object)!=ICVBNotificationControllerClass) return;
        SEL requestSelector=NSSelectorFromString(@"notificationRequest");
        id request=ICVBValidatedObjectGetter(object,requestSelector);
        Class requestClass=NSClassFromString(@"NCNotificationRequest");
        if (!requestClass || ![request isKindOfClass:requestClass]) return;
        id rawSource=ICVBValidatedObjectGetter(request,NSSelectorFromString(@"sectionIdentifier"));
        if (!ICVBValidBundleIdentifier(rawSource)) return;
        UIView *root=[(UIViewController *)object viewIfLoaded];
        UIView *host=ICVBFindNotificationView(root);
        if (!host || !host.window || host.hidden || host.alpha<.01) {
            ICVBLogMissingHost(ICVBLocked);
            return;
        }
        if (!ICVBLocked && !ICVBVerifiedBannerHost(host)) return;
        ICVBState *state=objc_getAssociatedObject(host,&ICVBNotificationStateKey);
        if (!state) {
            state=[ICVBState new]; state.host=host; state.notificationHost=YES;
            objc_setAssociatedObject(host,&ICVBNotificationStateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [ICVBNotificationStates addObject:state];
        }
        state.sourceIdentifier=rawSource;
        state.lockScreenHost=ICVBLocked;
        state.selectedScope=ICVBLocked?ICVideoBackgroundScopeLockScreen:ICVideoBackgroundScopeMain;
        if (![ICVBConfig[@"enabled"] boolValue] || !(ICVBLocked?[ICVBConfig[@"lockScreenEnabled"] boolValue]:
              ([ICVBConfig[@"mainEnabled"] boolValue] && [ICVBConfig[@"notificationEnabled"] boolValue]))) {
            [state stop]; return;
        }
        ICVBRequestRefresh();
    } @catch (__unused NSException *exception) { ICVBLogMissingHost(ICVBLocked); }
}
static void ICVBInstallNotificationHook(void) {
    if (ICVBNotificationControllerClass && ICVBNotificationViewClass) return;
    Class controller=NSClassFromString(@"NCNotificationShortLookViewController");
    Class view=NSClassFromString(@"NCNotificationShortLookView");
    if (!controller || !view) { ICVBLog(ICVBLogNotificationHostMissing); return; }
    Method layout=class_getInstanceMethod(controller,@selector(viewDidLayoutSubviews));
    const char *type=layout?method_getTypeEncoding(layout):NULL;
    if (!type || type[0]!='v' || method_getNumberOfArguments(layout)!=2) { ICVBLog(ICVBLogNotificationHostMissing); return; }
    class_addMethod(controller,@selector(viewDidLayoutSubviews),method_getImplementation(layout),type);
    ICVBNotificationControllerClass=controller; ICVBNotificationViewClass=view;
    MSHookMessageEx(controller,@selector(viewDidLayoutSubviews),(IMP)ICVBNotificationLayout,&ICVBNotificationLayoutOriginal);
}
static void ICVBPowerChanged(void) {
    NSProcessInfo *info=NSProcessInfo.processInfo;
    // Avoid repeatedly starting the legacy full-sized decoder at the fair/nominal boundary.
    if (info.thermalState>=NSProcessInfoThermalStateFair) {
        ICVBWarm=YES; ICVBCoolTicket=0;
    } else if (ICVBWarm && !ICVBCoolTicket) {
        static NSUInteger nextTicket;
        NSUInteger token=ICVBCoolTicket=++nextTicket;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15LL*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
            if (ICVBCoolTicket!=token) return;
            ICVBCoolTicket=0; ICVBWarm=NO; ICVBPowerChanged();
        });
    }
    ICVBMode=ICVBPowerMode(ICVBDisplayOff,ICVBLocked,[ICVBConfig[@"hideWhenLocked"] boolValue],
                           info.lowPowerModeEnabled,(int)info.thermalState);
    ICVBRefresh();
}
static void ICVBDisplayChanged(BOOL initializing) {
    uint64_t status=1;
    ICVBLocked=ICVBReadLock();
    if (ICVBDisplayToken>=0 && notify_get_state(ICVBDisplayToken,&status)==NOTIFY_STATUS_OK)
        ICVBDisplayOff=(status==0 && (!initializing || ICVBLocked));
    ICVBPowerChanged();
}
__attribute__((constructor)) static void ICVideoBackgroundInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported() || getuid()!=501 || geteuid()!=501 ||
            ![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.springboard"] ||
            ![NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            ICVBStates=[NSHashTable weakObjectsHashTable];
            ICVBNotificationStates=[NSHashTable weakObjectsHashTable];
            ICVBCache=[NSMutableDictionary dictionary]; ICVBConfig=ICVideoBackgroundDefaults();
            ICVBIO=dispatch_queue_create("com.jsxl.islandcanvas.video.runtime",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
            ICVBMediaObservers=[NSMutableArray array];
            ICVBStartMediaRemote();
            ICVBInstallNotificationHook();
            if (notify_register_dispatch("com.apple.springboard.lockstate",&ICVBLockToken,dispatch_get_main_queue(), ^(__unused int token) {
                ICVBLocked=ICVBReadLock();
                if (!ICVBLocked) ICVBDisplayOff=NO;
                ICVBPowerChanged();
            })!=NOTIFY_STATUS_OK) ICVBLockToken=-1;
            if (notify_register_dispatch("com.apple.iokit.hid.displayStatus",&ICVBDisplayToken,dispatch_get_main_queue(), ^(__unused int token) {
                ICVBDisplayChanged(NO);
            })!=NOTIFY_STATUS_OK) ICVBDisplayToken=-1;
            ICVBDisplayChanged(YES);
            static int settingsToken=-1;
            notify_register_dispatch(ICVideoBackgroundChangedNotification.UTF8String,&settingsToken,dispatch_get_main_queue(), ^(__unused int token) {
                ++ICVBGeneration; ICVBRead();
            });
            NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
            for (NSString *name in @[NSProcessInfoThermalStateDidChangeNotification,NSProcessInfoPowerStateDidChangeNotification,
                                      UIWindowDidBecomeVisibleNotification,UIWindowDidBecomeHiddenNotification]) {
                [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                    if (![ICVBConfig[@"enabled"] boolValue]) return;
                    if (!ICVBHostClass) ICVBInstall();
                    ICVBPowerChanged();
                }];
            }
            [center addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *note) {
                    ++ICVBGeneration; ICVBAgain=NO; ICVBStopAll(); [ICVBCache removeAllObjects];
                }];
            ICVBRead();
        });
    }
}
