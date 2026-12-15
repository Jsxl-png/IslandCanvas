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

#import "../Shared/ICVideoBudget.h"


static Class ICVBHostClass;
static IMP ICVBLayoutOriginal, ICVBMoveOriginal;
static NSHashTable *ICVBStates;
static NSDictionary *ICVBConfig;
static dispatch_queue_t ICVBIO;
static NSUInteger ICVBGeneration;
static BOOL ICVBReading, ICVBAgain, ICVBRefreshing, ICVBRefreshQueued, ICVBLocked = YES, ICVBDisplayOff;
static int ICVBLockToken = -1, ICVBDisplayToken = -1;
static char ICVBStateKey;
static int ICVBMode;
static BOOL ICVBWarm;
static NSUInteger ICVBCoolTicket;
static void ICVBRefresh(void);
static void ICVBRequestRefresh(void);
static void ICVBRead(void);
static void ICVBInstall(void);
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
@property(nonatomic,strong) UIImage *poster, *animation;
@property(nonatomic,strong) AVAsset *asset;
@property(nonatomic,strong) AVQueuePlayer *player;
@property(nonatomic,strong) AVPlayerLooper *looper;
@property(nonatomic,strong) id stallObserver;
- (void)stop;
@end
@implementation ICVBMedia
- (void)stop {
    if (!self.player) return;
    self.parked=NO; ++self.parkToken;
    if (self.stallObserver) [[NSNotificationCenter defaultCenter] removeObserver:self.stallObserver];
    self.stallObserver=nil;
    [self.player pause]; [self.looper disableLooping]; [self.player removeAllItems];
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
@property(nonatomic,strong) AVPlayerLayer *playerLayer;
@property(nonatomic,weak) ICVBMedia *media;
@property(nonatomic,strong) UIColor *originalColor;
@property(nonatomic,strong) UIColor *appliedClear;
@property(nonatomic,strong) id originalLayerColor;
@property(nonatomic,strong) id appliedLayerColor;
@property(nonatomic) CFTimeInterval transitionDeadline;
@property(nonatomic) CGRect previousBounds, previousFrame, rect;
@property(nonatomic) BOOL visible, observedVisible, playing;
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
    [self.imageView stopAnimating]; self.imageView.image=nil; [self.surface removeFromSuperview];
    self.surface=nil; self.imageView=nil; self.playerLayer=nil; self.media=nil; self.playing=NO;
}
@end
static __weak ICVBState *ICVBChosen;
static void ICVBStopAll(void) {
    for (ICVBState *state in ICVBStates.allObjects) [state stop];
    for (ICVBMedia *media in ICVBCache.allValues) [media stop];
    ICVBChosen=nil; ICVBWanted=nil; [ICVBWatchdog invalidate]; ICVBWatchdog=nil;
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
    NSMutableArray *frames=[NSMutableArray array]; double duration=0; size_t pixels=0;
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
        duration += isfinite(delay) && delay>0 ? MIN(10.,MAX(1./24.,delay)) : .10;
    }}
    CFRelease(src);
    if (!ok || !frames.count) return NO;
    media.poster=frames.firstObject;
    if (count>1) media.animation=[UIImage animatedImageWithImages:frames duration:duration];
    return YES;
}
static ICVBMedia *ICVBLoad(ICVideoBackgroundScope scope, NSString *identifier, ICVBMedia *old) {
    NSURL *url=ICVideoBackgroundMaterialURL(scope,identifier);
    NSString *metadataRevision=nil, *revision=nil, *snapshot=nil, *oldRevision=old.revision;
    if (!url || !ICVBMetadataRevision(url,&metadataRevision)) return nil;
    ICVBMedia *media=nil;
    if ([oldRevision isEqualToString:metadataRevision]) {
        revision = metadataRevision; media=old;
    } else {
        snapshot=ICVBCopySnapshot(url,&revision);
        if (!snapshot) return nil;
        media=[ICVBMedia new]; media.revision=revision; media.identifier=identifier; media.snapshot=snapshot;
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
        }
    }
    NSString *confirmedRevision=nil;
    if (!ICVBMetadataRevision(url,&confirmedRevision) || ![revision isEqualToString:confirmedRevision]) return nil;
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
static BOOL ICVBStart(ICVBMedia *media) {
    if (media.parked && media.player) {
        media.parked=NO; ++media.parkToken; [media.player play];
    }
    if (media.player) return YES;
    AVPlayerItem *item=[AVPlayerItem playerItemWithAsset:media.asset];
    item.preferredForwardBufferDuration=1;
    media.player=[AVQueuePlayer queuePlayerWithItems:@[]];
    media.player.muted = YES; media.player.volume=0;
    media.player.allowsExternalPlayback=NO;
    media.player.preventsDisplaySleepDuringVideoPlayback=NO;
    media.looper=[AVPlayerLooper playerLooperWithPlayer:media.player templateItem:item];
    if (!media.looper) { [media stop]; return NO; }
    __weak ICVBMedia *weakMedia=media;
    media.stallObserver=[[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemPlaybackStalledNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            ICVBMedia *current=weakMedia;
            if (!current || current.parked || ICVBMode!=2 || !current.player || current.player.currentItem!=note.object) return;
            [current.player play];
        }];
    [media.player play]; return YES;
}
static void ICVBApply(ICVBState *state, ICVBMedia *media) {
    state.transitionDeadline=0;
    UIView *host=state.host;
    BOOL playing=ICVBMode==2 && !(ICVBWarm && media.highLoad) && (media.asset || media.animation);
    if (!media || (!playing && !media.poster)) { [state stop]; return; }
    if (!state.surface || media!=state.media || playing!=state.playing || (playing && media.asset && (!media.player || media.parked))) {
        [state stop];
        ICVBVideoSurface *surface=[[ICVBVideoSurface alloc] initWithFrame:host.bounds];
        surface.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        surface.userInteractionEnabled = NO; surface.accessibilityElementsHidden = YES;
        surface.clipsToBounds=YES; surface.layer.cornerCurve=kCACornerCurveContinuous;
        state.surface=surface; state.media=media; state.playing=playing;
        if (playing && media.asset) {
            if (!ICVBStart(media)) { [state stop]; return; }
            // Keep the validated first frame underneath the decoder while the
            // new geometry's first video frame becomes ready.
            state.imageView=[[UIImageView alloc] initWithImage:media.poster];
            state.imageView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
            [surface addSubview:state.imageView];
            state.playerLayer=[AVPlayerLayer playerLayerWithPlayer:media.player];
            [(ICVBVideoSurface *)surface setVideoLayer:state.playerLayer];
            [surface.layer addSublayer:state.playerLayer];
        } else {
            state.imageView=[[UIImageView alloc] initWithImage:playing?media.animation:media.poster];
            state.imageView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
            [surface addSubview:state.imageView];
        }
    }
    UIView *surface=state.surface;
    if (surface.superview!=host) [host insertSubview:surface atIndex:0];
    if (!CGRectEqualToRect(surface.frame,host.bounds)) surface.frame=host.bounds;
    CGFloat radius=ICVBHostCornerRadius(host,host.bounds.size.height);
    if (surface.layer.cornerRadius!=radius) surface.layer.cornerRadius=radius;
    CGFloat opacity=[ICVBConfig[@"opacity"] doubleValue];
    if (surface.alpha!=opacity) surface.alpha=opacity;
    // Fill is intentionally fixed in beta20 so the background remains edge-to-edge.
    if (state.imageView) {
        if (state.imageView.contentMode!=UIViewContentModeScaleAspectFill)
            state.imageView.contentMode=UIViewContentModeScaleAspectFill;
        if (!CGRectEqualToRect(state.imageView.frame,surface.bounds)) state.imageView.frame=surface.bounds;
    }
    if (state.playerLayer) {
        AVLayerVideoGravity gravity=AVLayerVideoGravityResizeAspectFill;
        if (![state.playerLayer.videoGravity isEqual:gravity]) state.playerLayer.videoGravity=gravity;
        if (!CGRectEqualToRect(state.playerLayer.frame,surface.bounds)) state.playerLayer.frame=surface.bounds;
    }
    [state clearPill:[ICVBConfig[@"hideBlackPill"] boolValue]];
}
static void ICVBApplyPending(ICVBState *state) {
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

static void ICVBPowerChanged(void);
static void ICVBRead(void) {
    if (ICVBReading) { ICVBAgain=YES; return; }
    ICVBReading=YES;
    NSUInteger generation=ICVBGeneration;
    NSSet *wanted=ICVBWanted;
    NSDictionary *previous=[ICVBCache copy];
    dispatch_async(ICVBIO, ^{ @autoreleasepool {
        NSDictionary *settings=ICVideoBackgroundReadSettings();
        NSMutableDictionary *loaded=[NSMutableDictionary dictionary];
        if ([settings[@"enabled"] boolValue] && [settings[@"opacity"] doubleValue]>0) {
            for (NSNumber *key in wanted) {
                ICVideoBackgroundScope scope=key.integerValue;
                if ([settings[@"sharedBackground"] boolValue] != (scope==ICVideoBackgroundScopeShared)) continue;
                NSString *identifier=ICVideoBackgroundSelectedIDForScope(settings,scope);
                if (!identifier.length) continue;
                ICVBMedia *media=ICVBLoad(scope,identifier,previous[key]);
                if (media) loaded[key]=media;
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
            ICVBConfig=settings;
            for (NSNumber *key in ICVBCache.allKeys) {
                ICVBMedia *old=ICVBCache[key];
                if (![settings[@"enabled"] boolValue] || ![old.identifier isEqual:ICVideoBackgroundSelectedIDForScope(settings,key.integerValue)] ||
                    ([wanted containsObject:key] && old!=loaded[key]) ||
                    ([settings[@"sharedBackground"] boolValue] != (key.integerValue==ICVideoBackgroundScopeShared))) {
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
static ICVBMedia *ICVBForHost(ICVBState *state, ICVideoBackgroundScope scope, NSMutableSet *wanted) {
    if (!state) return nil;
    NSString *gate=scope==ICVideoBackgroundScopeSide?@"sideEnabled":scope==ICVideoBackgroundScopeExpanded?@"expandedEnabled":@"compactEnabled";
    if (![ICVBConfig[gate] boolValue]) return nil;
    if ([ICVBConfig[@"sharedBackground"] boolValue]) scope=ICVideoBackgroundScopeShared;
    NSString *identifier=ICVideoBackgroundSelectedIDForScope(ICVBConfig,scope);
    if (!identifier.length) return nil;
    NSNumber *key=@(scope); [wanted addObject:key];
    ICVBMedia *media=ICVBCache[key];
    return [media.identifier isEqual:identifier] && CACurrentMediaTime()-media.verified<=8 ? media : nil;
}
// No timer while inactive, disabled, invisible or display-off. Only revalidate
// live selections and their ownership. No window scan, no layout-driven I/O.
static void ICVBMaintain(NSSet *wanted) {
    BOOL changed=![ICVBWanted isEqualToSet:wanted];
    if (changed) ICVBWanted=[wanted copy];
    CFTimeInterval now=CACurrentMediaTime();
    for (NSNumber *key in ICVBCache) {
        ICVBMedia *media=ICVBCache[key];
        if (ICVBMode!=2 || (ICVBWarm && media.highLoad) || now-media.verified>8) {
            [media stop];
        } else if (media.player && !media.parked && ![wanted containsObject:key]) {
            // Preserve the queue briefly across native compact/expanded handoffs.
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
            ICVBLocked=ICVBReadLock(); ICVBPowerChanged();
            if (ICVBWanted.count && !ICVBReading) ICVBRead();
        }];
        ICVBWatchdog.tolerance=.35;
        [NSRunLoop.mainRunLoop addTimer:ICVBWatchdog forMode:NSRunLoopCommonModes];
    }
    // Read a changed or uncached selection promptly; do not wait for the watchdog.
    if (changed) for (NSNumber *key in wanted) {
        ICVBMedia *media=ICVBCache[key];
        NSString *expected=ICVideoBackgroundSelectedIDForScope(ICVBConfig,key.integerValue);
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
        if (!ICVBMode || ![ICVBConfig[@"enabled"] boolValue] || [ICVBConfig[@"opacity"] doubleValue]<=0) {
            ICVBStopAll(); return;
        }
        NSArray *states=ICVBStates.allObjects;
        ICVBState *main=nil, *side=nil;
        for (ICVBState *s in states) {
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
        if (main) {
            ICVideoBackgroundScope scope=main.host.bounds.size.height>64?ICVideoBackgroundScopeExpanded:ICVideoBackgroundScopeCompact;
            ICVBMedia *media=ICVBForHost(main,scope,wanted);
            NSNumber *key=@([ICVBConfig[@"sharedBackground"] boolValue]?ICVideoBackgroundScopeShared:scope);
            if (!media && [wanted containsObject:key]) ICVBApplyPending(main);
            else ICVBApply(main,media);
        }
        if (side) {
            ICVBMedia *media=ICVBForHost(side,ICVideoBackgroundScopeSide,wanted);
            NSNumber *key=@([ICVBConfig[@"sharedBackground"] boolValue]?ICVideoBackgroundScopeShared:ICVideoBackgroundScopeSide);
            if (!media && [wanted containsObject:key]) ICVBApplyPending(side);
            else ICVBApply(side,media);
        }
        ICVBMaintain(wanted);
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
            ICVBCache=[NSMutableDictionary dictionary]; ICVBConfig=ICVideoBackgroundDefaults();
            ICVBIO=dispatch_queue_create("com.jsxl.islandcanvas.video.runtime",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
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
