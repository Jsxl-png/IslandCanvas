/*
 * IslandCanvas -- independently authored runtime integration, MIT license.
 * Copyright (c) 2026 IslandCanvas contributors.
 *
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
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 *
 * Build: Objective-C ARC, arm64/arm64e, deployment iOS 15, UIKit/Foundation/
 * AVFoundation/QuartzCore. This .m deliberately implements the exact
 * SAUIElementView / _SAUIProvidedViewContainerView layout hooks through libobjc, rather than putting
 * Logos directives into a .m compilation unit. It can coexist with Logos;
 * no substrate linkage or private class symbol is required.
 *
 * Scope: only SpringBoard renders. A filter may also inject MediaRemoteUI,
 * but its constructor returns without installing anything (no double render).
 * Native matching is deliberately fail-closed: verified audio playback + a
 * local now-playing identity (or bounded remote-canvas structural evidence) +
 * a compact local ancestor + one <=64pt right attachment.
 * Opaque/unidentifiable/expanded/satellite hosts fall back in automatic mode.
 * We never hide a UIView, the left artwork or an activity container. A direct
 * generic layer is eligible only under the measured provided-container rule
 * with explicit NowPlaying evidence, verified playback and right-side geometry.
 * showWhenPaused permits a freshly verified paused audio item; it never
 * bypasses lock, metadata freshness, media-type or native-host identity checks.
 * MediaRemote is optional, dynamically loaded, and never
 * establishes/activates an AVAudioSession or changes its category.
 * Private class/layout changes can require new evidence rules, not wider hooks.
 */
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <dispatch/dispatch.h>
#import <TargetConditionals.h>
#import <dlfcn.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import "../Shared/ICShared.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICDeviceSupport.h"
#import "../Shared/ICBuildVersion.h"
#import "ICMeasuredSignature.h"
#import "ICWaveformExit.h"
#import "ICBeta19Dismissal.h"

#if defined(__APPLE__) && TARGET_OS_IOS
/* Declaration only; never use [SAUIElementView class], which would link it. */
@interface SAUIElementView : UIView @end

static NSDictionary *ICSettings;
static NSDictionary *ICAsset;
static dispatch_queue_t ICStoreQueue;
static NSUInteger ICStoreGeneration;
static NSHashTable *ICHosts;
static NSMutableArray *ICObservers;
static Class ICHostClass, ICProvidedHostClass;
static IMP ICOriginalLayout, ICOriginalProvidedLayout;
static BOOL ICRefreshing, ICRefreshQueued;
static int ICNotifyToken = -1;
static int ICLockToken = -1;
static BOOL ICLocked = YES; /* Unknown lock state is ineligible, not unlocked. */
static NSTimer *ICHeartbeat;
static void ICRefresh(void);
static void ICQueueRefresh(void);
static void ICPollPlayback(BOOL force);
static void ICInstallHook(void);
@class ICPresentation, ICHostState;
static ICHostState *ICWarmNativeState; /* At most one detached, paused decoder. */
static CFTimeInterval ICWarmNativeDeadline;
static NSUInteger ICWarmNativeToken;
static __weak UIView *ICWarmHost, *ICWarmContainer;
static __weak UIWindow *ICWarmWindow;
static NSUInteger ICNativeLoadCount, ICNativeReuseCount, ICNativeCacheEvictCount;
static BOOL ICCacheNativeDecoder(ICHostState *state);
static void ICActivateNativeCache(ICPresentation *presentation);
static void ICPurgeNativeCache(void);
static void ICExpireNativeCache(void);
static void ICWriteCurrentRuntimeStatus(void);
static void ICCaptureContinuity(void);
static BOOL ICContinuityAllows(ICPresentation *presentation, UIView *parent);
static void ICClearContinuity(void);
static NSUInteger ICStatusCompactCount, ICStatusAttachmentCount, ICStatusMusicCount;
static BOOL ICStatusException;

static CGFloat ICClamp(CGFloat n, CGFloat lo, CGFloat hi) {
    return fmax(lo, fmin(fmax(lo, hi), n));
}
static BOOL ICFiniteRect(CGRect r) {
    return isfinite(r.origin.x) && isfinite(r.origin.y) &&
        isfinite(r.size.width) && isfinite(r.size.height) &&
        r.size.width > 0 && r.size.height > 0;
}

@interface ICLayerSnapshot : NSObject
@property(nonatomic, strong) CALayer *layer;
@property(nonatomic) BOOL hidden;
@property(nonatomic, weak) CALayer *originalParent;
@property(nonatomic, weak) UIView *compactRoot;
@property(nonatomic, weak) UIWindow *compactWindow;
@property(nonatomic) CGSize compactSize;
@end
@implementation ICLayerSnapshot @end

/* Strong layer references survive reparenting until exact restoration. The
 * associated state owns no host/window strongly, so it cannot retain its host. */
static void ICRestoreSnapshots(NSArray<ICLayerSnapshot *> *records) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ ICRestoreSnapshots(records); });
        return;
    }
    if (!records.count) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        for (ICLayerSnapshot *record in records) {
            @try { record.layer.hidden = record.hidden; }
            @catch (__unused NSException *exception) { /* Continue restoring the other layers. */ }
        }
    } @finally { [CATransaction commit]; }
}

@interface ICPresentation : NSObject
@property(nonatomic, strong) ICMediaView *media;
@property(nonatomic, copy) NSDictionary *loadedAsset;
@property(nonatomic) BOOL nativeOutput;
- (void)showIn:(UIView *)parent frame:(CGRect)frame;
- (void)suspend;
- (void)clear;
@end
@implementation ICPresentation
- (void)showIn:(UIView *)parent frame:(CGRect)frame {
    if (self.nativeOutput) ICActivateNativeCache(self);
    /* A non-null replacement is decoded off-main. Keep the last ready frame
     * mounted until ICMediaView atomically publishes the new decoded frame;
     * otherwise restoring the native artwork here produces a visible flash. */
    if (!self.media) {
        self.media = [[ICMediaView alloc] initWithFrame:frame];
        self.media.userInteractionEnabled = NO;
        self.media.accessibilityElementsHidden = YES;
        self.media.isAccessibilityElement = NO;
        self.media.clipsToBounds = YES;
        self.media.backgroundColor = UIColor.clearColor;
        if (self.nativeOutput) {
            self.media.contentVisible = NO;
            __weak ICPresentation *weakOwner = self;
            __weak ICMediaView *weakMedia = self.media;
            self.media.contentReadyChanged = ^{
                ICPresentation *owner = weakOwner;
                if (owner && owner.media == weakMedia && owner.loadedAsset &&
                    weakMedia.isActive && weakMedia.window && !weakMedia.hidden) ICRefresh();
            };
        }
    }
    ICMediaView *view = self.media;
    if (view.superview != parent) {
        [view removeFromSuperview];
        [parent addSubview:view];
    }
    if (!CGRectEqualToRect(view.frame, frame)) view.frame = frame;
    CGFloat radius = fmin(8, fmin(frame.size.width, frame.size.height) * .22);
    if (view.layer.cornerRadius != radius) view.layer.cornerRadius = radius;
    CGFloat opacity = [ICSettings[@"opacity"] doubleValue];
    if (view.alpha != opacity) view.alpha = opacity;
    double speed = [ICSettings[@"speed"] doubleValue];
    if (view.speed != speed) view.speed = speed;
    if (view.synchronizedPlayback != [ICSettings[@"albumSyncPlayback"] boolValue])
        view.synchronizedPlayback = [ICSettings[@"albumSyncPlayback"] boolValue];
    BOOL rotates = [ICSettings[@"rotateArtwork"] boolValue];
    if (view.rotatesImages != rotates) view.rotatesImages = rotates;
    double rotation = [ICSettings[@"rotationDuration"] doubleValue];
    if (view.rotationDuration != rotation) view.rotationDuration = rotation;
    NSInteger fit = [ICSettings[@"fitMode"] integerValue];
    if (view.fitMode != fit) view.fitMode = fit;
    if (![self.loadedAsset isEqualToDictionary:ICAsset]) {
        self.loadedAsset = ICAsset;
        if (self.nativeOutput) ++ICNativeLoadCount;
        [view loadAsset:ICAsset];
    }
    if (view.hidden) view.hidden = NO;
    if (!view.isActive) view.active = YES;
    if (parent.subviews.lastObject != view) [parent bringSubviewToFront:view];
}
- (void)suspend {
    if (self.nativeOutput) self.media.contentVisible = NO;
    if (self.media.isActive) self.media.active = NO;
    if (!self.media.hidden) self.media.hidden = YES;
    [self.media removeFromSuperview];
}
- (void)clear {
    [self suspend];
    BOOL loaded = self.loadedAsset != nil;
    self.loadedAsset = nil; /* A late ready callback cannot revive this owner. */
    if (loaded) [self.media loadAsset:nil];
}
@end

@interface ICHostState : ICPresentation
@property(nonatomic, weak) UIView *host; /* Observed element/provided container, not necessarily the pill. */
@property(nonatomic, weak) UIView *container; /* Validated compact ancestor; never retained. */
@property(nonatomic, strong) NSMutableArray<ICLayerSnapshot *> *records;
@property(nonatomic, strong) NSMutableDictionary *diagnostic;
@property(nonatomic, copy) NSString *applyReason;
- (void)restore;
@end
@implementation ICHostState
- (instancetype)init {
    if ((self = [super init])) {
        self.nativeOutput = YES;
        _records = [NSMutableArray array];
        _diagnostic = [NSMutableDictionary dictionary];
    }
    return self;
}
- (void)restore {
    /* Suppress replacement output before exposing the original system layers. */
    [self suspend];
    ICRestoreSnapshots(self.records.copy);
    [self.records removeAllObjects];
    if (!ICCacheNativeDecoder(self)) [self clear];
}
- (void)dealloc {
    /* The observed leaf may die while its compact ancestor still owns media as
     * a subview. Capture no self: terminate that decoder before restoring its
     * original layers, including when association teardown is off-main. Never
     * enter the warm cache from a dying owner. */
    ICMediaView *media = self.media;
    NSArray<ICLayerSnapshot *> *records = _records.copy;
    dispatch_block_t cleanup = ^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        @try {
            media.contentReadyChanged = nil;
            media.contentVisible = NO;
            media.active = NO;
            media.hidden = YES;
            [media removeFromSuperview];
            [media loadAsset:nil];
        } @finally {
            ICRestoreSnapshots(records);
            [CATransaction commit];
        }
    };
    if (NSThread.isMainThread) cleanup();
    else dispatch_async(dispatch_get_main_queue(), cleanup);
}
@end

static void ICPurgeNativeCache(void) {
    ICHostState *cached = ICWarmNativeState;
    ICWarmNativeState = nil;
    ICWarmNativeDeadline = 0;
    ++ICWarmNativeToken;
    ICWarmHost = ICWarmContainer = nil; ICWarmWindow = nil;
    if (cached) { ++ICNativeCacheEvictCount; [cached clear]; }
}
static BOOL ICCacheNativeDecoder(ICHostState *state) {
    BOOL eligible = !ICLocked && [ICSettings[@"enabled"] boolValue] &&
        [ICSettings[@"opacity"] doubleValue] > 0 && [ICSettings[@"mode"] integerValue] != 2 &&
        state.loadedAsset && [state.loadedAsset isEqualToDictionary:ICAsset] &&
        state.host && state.container && state.container.window &&
        state.host.window == state.container.window;
    if (!eligible) {
        if (ICWarmNativeState == state) {
            ICWarmNativeState = nil; ICWarmNativeDeadline = 0; ++ICWarmNativeToken;
            ICWarmHost = ICWarmContainer = nil; ICWarmWindow = nil;
        }
        return NO;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (ICWarmNativeState == state) {
        if (now < ICWarmNativeDeadline && state.host == ICWarmHost &&
            state.container == ICWarmContainer && state.container.window == ICWarmWindow) return YES;
        ICWarmNativeState = nil; ICWarmNativeDeadline = 0; ++ICWarmNativeToken;
        ICWarmHost = ICWarmContainer = nil; ICWarmWindow = nil;
        ++ICNativeCacheEvictCount;
        return NO; /* Repeated restores must never extend the ten-second TTL. */
    }
    ICPurgeNativeCache();
    ICWarmNativeState = state; /* host/container are weak; media is already detached. */
    ICWarmHost = state.host; ICWarmContainer = state.container; ICWarmWindow = state.container.window;
    ICWarmNativeDeadline = now + 10;
    NSUInteger token = ++ICWarmNativeToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (token == ICWarmNativeToken) ICExpireNativeCache();
        });
    return YES;
}
static void ICActivateNativeCache(ICPresentation *presentation) {
    ICHostState *cached = ICWarmNativeState;
    if (!cached) return;
    BOOL reuse = cached == presentation && CACurrentMediaTime() < ICWarmNativeDeadline &&
        cached.host && cached.host == ICWarmHost && cached.container &&
        cached.container == ICWarmContainer && cached.container.window == ICWarmWindow &&
        [cached.loadedAsset isEqualToDictionary:ICAsset];
    ICWarmNativeState = nil; ICWarmNativeDeadline = 0; ++ICWarmNativeToken;
    ICWarmHost = ICWarmContainer = nil; ICWarmWindow = nil;
    if (reuse) ++ICNativeReuseCount;
    else { ++ICNativeCacheEvictCount; [cached clear]; }
}
static void ICExpireNativeCache(void) {
    if (ICWarmNativeState && (ICLocked || ![ICSettings[@"enabled"] boolValue] ||
        [ICSettings[@"opacity"] doubleValue] <= 0 || [ICSettings[@"mode"] integerValue] == 2 ||
        ![ICWarmNativeState.loadedAsset isEqualToDictionary:ICAsset] ||
        !ICWarmHost || !ICWarmContainer || !ICWarmWindow ||
        ICWarmNativeState.host != ICWarmHost || ICWarmNativeState.container != ICWarmContainer ||
        ICWarmContainer.window != ICWarmWindow ||
        CACurrentMediaTime() >= ICWarmNativeDeadline)) ICPurgeNativeCache();
}

static char ICHostStateKey;
static __weak ICHostState *ICChosenHost;
/* Main-queue layout batch owns a strong temporary reference across nested
 * element/provided hooks. It is always released by the outermost finally. */
static ICHostState *ICLayoutSuspendedHost;
static BOOL ICLayoutBatchActive, ICLayoutDeferredRefresh, ICLayoutNeedsRevalidate, ICLayoutBatchFailed;
static NSUInteger ICLayoutEpoch;
static CFTimeInterval ICNativeRetryAfter; /* Unstable UIKit updates retry at heartbeat rate, not queue speed. */
static NSUInteger ICLayoutRestoreCount, ICLayoutReapplyCount, ICLayoutRejectCount;
static ICLayerSnapshot *ICExitCandidate, *ICExitHeld;
static __weak ICHostState *ICExitCandidateOwner, *ICExitOwner;
static ICBeta19ExitLease ICExitLease;
static CFTimeInterval ICExitLost, ICExitSignalAt;
static int ICExitSignal;
static BOOL ICExitApplied(ICLayerSnapshot *record) {
    if (!record || !ICExitOwner || !record.layer || !record.originalParent || !record.compactRoot ||
        !record.compactWindow || record.hidden || !record.layer.hidden ||
        record.layer.superlayer != record.originalParent || record.compactRoot.window != record.compactWindow)
        return NO;
    CALayer *ancestor = record.layer.superlayer;
    for (NSUInteger n = 0; ancestor && n < 24; ++n, ancestor = ancestor.superlayer)
        if (ancestor == record.compactRoot.layer) return YES;
    return NO;
}
static BOOL ICBeginNativeUpdate(void) {
    if (ICLayoutBatchActive) return NO;
    [CATransaction begin];
    ICLayoutBatchActive = YES;
    // Keep only the single exact, already-replaced attachment across the
    // original layout. The original still receives its own unmodified layer.
    ICHostState *prior = ICChosenHost;
    ICExitCandidate = prior.media.contentVisible && prior.records.count == 1 &&
        prior.records.firstObject.layer.hidden && !prior.records.firstObject.hidden &&
        prior.records.firstObject.originalParent == prior.records.firstObject.layer.superlayer &&
        prior.records.firstObject.compactRoot == prior.container &&
        prior.records.firstObject.compactWindow == prior.container.window ?
        prior.records.firstObject : nil;
    ICExitCandidateOwner = ICExitCandidate ? prior : nil;
    ICLayoutDeferredRefresh = ICLayoutNeedsRevalidate = ICLayoutBatchFailed = NO;
    return YES;
}
static void ICFinishNativeUpdate(BOOL settle);
static ICLayerSnapshot *ICRecordFor(ICHostState *state, CALayer *layer) {
    for (ICLayerSnapshot *r in state.records) if (r.layer == layer) return r;
    return nil;
}
static BOOL ICIsObservedHost(UIView *host) {
    return (ICHostClass && [host isKindOfClass:ICHostClass]) ||
        (ICProvidedHostClass && [host isKindOfClass:ICProvidedHostClass]);
}
static void ICObserveHost(UIView *host) {
    if (!ICIsObservedHost(host)) return;
    ICHostState *state = objc_getAssociatedObject(host, &ICHostStateKey);
    if (!state) {
        state = [ICHostState new];
        state.host = host;
        objc_setAssociatedObject(host, &ICHostStateKey, state,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [ICHosts addObject:state];
    }
    if (!ICRefreshing) ICQueueRefresh();
}

#pragma mark - Optional MediaRemote, all state committed on the main queue

typedef void (*ICMRInfoFunction)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*ICMRPlayingFunction)(dispatch_queue_t, void (^)(Boolean));
typedef void (*ICMRRegisterFunction)(dispatch_queue_t);
static void *ICMRHandle;
static ICMRInfoFunction ICMRGetInfo;
static ICMRPlayingFunction ICMRGetPlaying;
static NSDictionary *ICNowPlaying;
static BOOL ICPlayingKnown, ICPlaying;
static CFTimeInterval ICSampleTime, ICLastQuery;
static NSUInteger ICProbeFailures;
static NSUInteger ICPlaybackEpoch, ICMetadataRevision, ICMetadataDeadlineToken;
static CFTimeInterval ICMetadataDeadline; /* A soft event never extends this window. */
static __weak ICPresentation *ICContinuityPresentation;
static __weak UIView *ICContinuityParent;
static __weak UIWindow *ICContinuityWindow;
static NSDictionary *ICContinuityAsset;
static NSInteger ICContinuityMode;
static NSString *ICLastPlaybackEvent = @"none", *ICLastPlaybackInvalidation = @"startup";
static NSUInteger ICInfoEventCount, ICPlayingEventCount, ICApplicationEventCount;
static NSUInteger ICInvalidationCount, ICProbeStartedCount, ICProbeCompletedCount;
static NSUInteger ICProbeTimeoutCount, ICProbeSupersededCount, ICMetadataExpiredCount;

@interface ICPlaybackProbe : NSObject
@property(nonatomic, copy) NSDictionary *info;
@property(nonatomic) BOOL infoDone, playingDone, playing, revoked;
@property(nonatomic) NSUInteger epoch, metadataRevision;
@property(nonatomic) CFTimeInterval startedAt;
@end
@implementation ICPlaybackProbe @end
static ICPlaybackProbe *ICProbe;
static BOOL ICProbeNeedsFollowup;

static void ICInvalidatePlayback(NSString *reason) {
    ++ICPlaybackEpoch;
    ++ICInvalidationCount;
    ICLastPlaybackInvalidation = reason ?: @"unknown";
    ICExitSignal = [reason isEqual:@"application"] ? ICExitClose :
        ([reason isEqual:@"playing-negative-or-unknown"] ? ICExitStop : ICExitNone);
    ICExitSignalAt = ICExitSignal == ICExitNone ? 0 : CACurrentMediaTime();
    ICMetadataDeadline = 0;
    ICClearContinuity();
    ++ICMetadataDeadlineToken;
    ICProbe = nil; /* Identity/epoch checks discard every late callback. */
    ICProbeNeedsFollowup = NO;
    ICNowPlaying = nil;
    ICPlayingKnown = NO;
    ICPlaying = NO;
    ICSampleTime = 0;
}
static BOOL ICReadLocked(void) {
    /* Read-only optional getter, no linking to private class symbols. Darwin
     * state is the fallback; failure to obtain either state remains locked. */
    @try {
        Class cls = NSClassFromString(@"SBLockScreenManager");
        SEL shared = NSSelectorFromString(@"sharedInstance");
        SEL locked = NSSelectorFromString(@"isUILocked");
        Method factory = cls ? class_getClassMethod(cls, shared) : NULL;
        Method getter = cls ? class_getInstanceMethod(cls, locked) : NULL;
        const char *f = factory ? method_getTypeEncoding(factory) : NULL;
        const char *g = getter ? method_getTypeEncoding(getter) : NULL;
        if (f && f[0] == '@' && method_getNumberOfArguments(factory) == 2 &&
            g && (g[0] == 'B' || g[0] == 'c') && method_getNumberOfArguments(getter) == 2) {
            id manager = ((id (*)(id, SEL))objc_msgSend)(cls, shared);
            if (manager) return ((BOOL (*)(id, SEL))objc_msgSend)(manager, locked);
        }
    } @catch (__unused NSException *exception) { }
    uint64_t state = 1;
    if (ICLockToken >= 0 && notify_get_state(ICLockToken, &state) == NOTIFY_STATUS_OK)
        return state != 0;
    return YES;
}
static void ICUpdateLockState(void) {
    BOOL locked = ICReadLocked();
    if (locked != ICLocked) {
        ICLocked = locked;
        ICInvalidatePlayback(locked ? @"lock" : @"unlock");
        ICExpireNativeCache();
        if (!locked) { ICLastQuery = 0; ICPollPlayback(YES); }
    }
}

static NSString *ICMRKey(const char *symbol, NSString *fallback) {
    CFStringRef *address = ICMRHandle ? dlsym(ICMRHandle, symbol) : NULL;
    if (address && *address && CFGetTypeID(*address) == CFStringGetTypeID())
        return (__bridge NSString *)*address;
    return fallback;
}
static id ICMRValue(NSDictionary *info, const char *symbol, NSString *fallback) {
    return info[ICMRKey(symbol, fallback)];
}
static BOOL ICText(id value) {
    return [value isKindOfClass:NSString.class] &&
        [(NSString *)value stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
}
static BOOL ICPlaybackAllowed(void) {
    if (!ICMRGetInfo || ICLocked) return NO;
    /* A negative/empty/expired MR result must never fall through to generic
     * audio: that would turn a known video, pause, alarm or failed probe on. */
    CFTimeInterval now = CACurrentMediaTime();
    if (!ICNowPlaying.count || now - ICSampleTime > 7) return NO;
    if (ICMetadataDeadline > 0 && now >= ICMetadataDeadline) return NO;
    id type = ICMRValue(ICNowPlaying, "kMRMediaRemoteNowPlayingInfoMediaType",
        @"kMRMediaRemoteNowPlayingInfoMediaType");
    if ([type isKindOfClass:NSNumber.class] && [type integerValue] == 2) return NO;
    if ([type isKindOfClass:NSString.class] &&
        [[type lowercaseString] containsString:@"video"]) return NO;
    BOOL audioType = [type isKindOfClass:NSNumber.class] && [type integerValue] == 1;
    BOOL title = ICText(ICMRValue(ICNowPlaying, "kMRMediaRemoteNowPlayingInfoTitle",
        @"kMRMediaRemoteNowPlayingInfoTitle"));
    BOOL artist = ICText(ICMRValue(ICNowPlaying, "kMRMediaRemoteNowPlayingInfoArtist",
        @"kMRMediaRemoteNowPlayingInfoArtist"));
    BOOL album = ICText(ICMRValue(ICNowPlaying, "kMRMediaRemoteNowPlayingInfoAlbum",
        @"kMRMediaRemoteNowPlayingInfoAlbum"));
    /* MediaRemote exposes audio vs video, not a reliable music/podcast genre. */
    if (!title || !(audioType || artist || album)) return NO;
    id rate = ICMRValue(ICNowPlaying, "kMRMediaRemoteNowPlayingInfoPlaybackRate",
        @"kMRMediaRemoteNowPlayingInfoPlaybackRate");
    BOOL keepPaused = [ICSettings[@"showWhenPaused"] boolValue];
    if ([rate isKindOfClass:NSNumber.class]) {
        double value = [rate doubleValue];
        if (!isfinite(value) || value < 0) return NO;
        if (value == 0 || (ICPlayingKnown && !ICPlaying)) return keepPaused;
        return YES;
    }
    return ICPlayingKnown && (ICPlaying || keepPaused);
}
static BOOL ICInfoIsNegative(NSDictionary *info) {
    if (!info.count) return YES;
    id type = ICMRValue(info, "kMRMediaRemoteNowPlayingInfoMediaType",
        @"kMRMediaRemoteNowPlayingInfoMediaType");
    if (([type isKindOfClass:NSNumber.class] && [type integerValue] == 2) ||
        ([type isKindOfClass:NSString.class] && [[type lowercaseString] containsString:@"video"])) return YES;
    BOOL title = ICText(ICMRValue(info, "kMRMediaRemoteNowPlayingInfoTitle", @"kMRMediaRemoteNowPlayingInfoTitle"));
    BOOL audio = [type isKindOfClass:NSNumber.class] && [type integerValue] == 1;
    BOOL artist = ICText(ICMRValue(info, "kMRMediaRemoteNowPlayingInfoArtist", @"kMRMediaRemoteNowPlayingInfoArtist"));
    BOOL album = ICText(ICMRValue(info, "kMRMediaRemoteNowPlayingInfoAlbum", @"kMRMediaRemoteNowPlayingInfoAlbum"));
    if (!title || !(audio || artist || album)) return YES;
    id rate = ICMRValue(info, "kMRMediaRemoteNowPlayingInfoPlaybackRate", @"kMRMediaRemoteNowPlayingInfoPlaybackRate");
    if ([rate isKindOfClass:NSNumber.class]) {
        double value = [rate doubleValue];
        return !isfinite(value) || value < 0 || (value == 0 && ![ICSettings[@"showWhenPaused"] boolValue]);
    }
    return NO; /* Missing rate needs the playing half; it is not positive evidence. */
}
static void ICRejectNegativeProbe(ICPlaybackProbe *probe) {
    if (ICProbe != probe || probe.epoch != ICPlaybackEpoch ||
        probe.metadataRevision != ICMetadataRevision || probe.revoked) return;
    BOOL negativeInfo = probe.infoDone && ICInfoIsNegative(probe.info);
    BOOL negativePlaying = probe.playingDone && ICMRGetPlaying && !probe.playing &&
        ![ICSettings[@"showWhenPaused"] boolValue];
    if (!negativeInfo && !negativePlaying) return;
    probe.revoked = YES;
    ++ICInvalidationCount;
    ICLastPlaybackInvalidation = negativeInfo ? @"negative-info" : @"negative-playing";
    ICExitSignal = negativeInfo && !probe.info.count ? ICExitClose : ICExitStop;
    ICExitSignalAt = CACurrentMediaTime();
    ICNowPlaying = nil; ICSampleTime = 0; ICPlayingKnown = NO;
    ICMetadataDeadline = 0; ++ICMetadataDeadlineToken;
    ICClearContinuity();
    ICRefresh(); /* Never wait for the other callback to honor negative evidence. */
}
static void ICCompleteProbe(ICPlaybackProbe *probe, BOOL timeout) {
    if (ICProbe != probe || probe.epoch != ICPlaybackEpoch) return;
    if (!timeout && !(probe.infoDone && probe.playingDone)) return;
    BOOL followup = ICProbeNeedsFollowup;
    ICProbeNeedsFollowup = NO;
    ICProbe = nil;
    if (timeout) {
        ++ICProbeFailures;
        ++ICProbeTimeoutCount;
        ICInvalidatePlayback(@"probe-timeout");
    } else if (probe.metadataRevision != ICMetadataRevision) {
        /* Do not renew freshness with info sampled before a later metadata
         * event. Finish this request, then coalesce one rate-limited retry. */
        ++ICProbeSupersededCount;
        ICPollPlayback(YES);
        return;
    } else {
        ++ICProbeCompletedCount;
        ICProbeFailures = 0;
        ICNowPlaying = probe.info;
        ICPlayingKnown = ICMRGetPlaying != NULL;
        ICPlaying = probe.playing;
        ICSampleTime = probe.startedAt;
        if (ICPlaying && ICNowPlaying.count) ICExitSignal = ICExitNone;
        ICMetadataDeadline = 0;
        ICClearContinuity();
        ++ICMetadataDeadlineToken;
    }
    ICQueueRefresh();
    if (followup) ICPollPlayback(YES);
}
static void ICPollPlayback(BOOL force) {
    if (!ICMRGetInfo || ICLocked || ![ICSettings[@"enabled"] boolValue]) return;
    if (ICProbe) {
        if (force) ICProbeNeedsFollowup = YES;
        return; /* The current request owns its callbacks until completion. */
    }
    CFTimeInterval now = CACurrentMediaTime();
    double interval = ICProbeFailures ? fmin(30, 3.0 * ICProbeFailures) : 1.5;
    if (!force && now - ICLastQuery < interval) return;
    /* Do not lose a pause/resume notification to rate limiting. The deferred
     * poll coalesces storms but still samples after the invalidating event. */
    if (now - ICLastQuery < .25) {
        if (force) {
            static BOOL deferred;
            if (!deferred) {
                deferred = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(.26 * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{ deferred = NO; ICPollPlayback(YES); });
            }
        }
        return;
    }
    ICLastQuery = now;
    ICProbeNeedsFollowup = NO;
    ICPlaybackProbe *probe = [ICPlaybackProbe new];
    probe.playingDone = ICMRGetPlaying == NULL;
    probe.epoch = ICPlaybackEpoch;
    probe.metadataRevision = ICMetadataRevision;
    probe.startedAt = now;
    ++ICProbeStartedCount;
    ICProbe = probe;
    ICMRGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef info) {
        id object = (__bridge id)info;
        NSDictionary *copy = [object isKindOfClass:NSDictionary.class] ? [object copy] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ICProbe != probe) return;
            probe.info = copy;
            probe.infoDone = YES;
            ICRejectNegativeProbe(probe);
            ICCompleteProbe(probe, NO);
        });
    });
    if (ICMRGetPlaying) ICMRGetPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ICProbe != probe) return;
            probe.playing = playing;
            probe.playingDone = YES;
            ICRejectNegativeProbe(probe);
            ICCompleteProbe(probe, NO);
        });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
        dispatch_get_main_queue(), ^{ ICCompleteProbe(probe, YES); });
}
static void ICCheckMetadataDeadline(NSUInteger token) {
    if (token != ICMetadataDeadlineToken || ICMetadataDeadline == 0) return;
    CFTimeInterval remaining = ICMetadataDeadline - CACurrentMediaTime();
    if (remaining > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ ICCheckMetadataDeadline(token); });
        return;
    }
    ++ICMetadataExpiredCount;
    ICLastPlaybackInvalidation = @"metadata-validation-expired";
    ICRefresh();
}
static void ICMetadataChanged(void) {
    ++ICMetadataRevision;
    /* Ordinary progress/artwork/title updates are not a pause. Preserve only
     * the previous complete, still-fresh sample, for at most 750 ms while
     * checking the new one. This does NOT refresh its original seven-second
     * age, and repeated events cannot prolong the validation deadline. */
    if (ICPlaybackAllowed() && ICMetadataDeadline == 0) {
        ICCaptureContinuity();
        ICMetadataDeadline = fmin(CACurrentMediaTime() + .75, ICSampleTime + 7);
        NSUInteger token = ++ICMetadataDeadlineToken;
        ICCheckMetadataDeadline(token);
    }
    /* Do not cancel the in-flight probe: its revision check will discard any
     * mixed snapshot and issue one bounded-rate follow-up query if necessary. */
    ICPollPlayback(YES);
    ICQueueRefresh();
}
static void ICLoadMediaRemote(void) {
    ICMRHandle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
        RTLD_LAZY | RTLD_LOCAL);
    if (!ICMRHandle) return;
    ICMRGetInfo = (ICMRInfoFunction)dlsym(ICMRHandle, "MRMediaRemoteGetNowPlayingInfo");
    ICMRGetPlaying = (ICMRPlayingFunction)dlsym(ICMRHandle,
        "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    ICMRRegisterFunction subscribe = (ICMRRegisterFunction)dlsym(ICMRHandle,
        "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (subscribe) subscribe(dispatch_get_main_queue());
    const char *symbols[] = {
        "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationDidChangeNotification"
    };
    for (NSUInteger i = 0; i < sizeof(symbols) / sizeof(symbols[0]); ++i) {
        NSString *name = ICMRKey(symbols[i], [NSString stringWithUTF8String:symbols[i]]);
        NSUInteger kind = i;
        id token = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                ICProbeFailures = 0;
                if (kind == 0) {
                    ++ICInfoEventCount;
                    ICLastPlaybackEvent = @"info";
                    ICMetadataChanged();
                    return;
                }
                if (kind == 1) {
                    ++ICPlayingEventCount;
                    id value = note.userInfo[ICMRKey(
                        "kMRMediaRemoteNowPlayingApplicationIsPlayingUserInfoKey",
                        @"kMRMediaRemoteNowPlayingApplicationIsPlayingUserInfoKey")];
                    /* Only an explicit positive event with an already valid
                     * audio sample can use continuity. Negative/unknown playing
                     * notifications always revoke output in this same turn. */
                    if ([value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) &&
                        [value doubleValue] > 0 && ICPlaybackAllowed()) {
                        ICLastPlaybackEvent = @"playing-positive";
                        ICMetadataChanged();
                        return;
                    }
                    ICLastPlaybackEvent = @"playing-negative-or-unknown";
                } else {
                    ++ICApplicationEventCount;
                    ICLastPlaybackEvent = @"application";
                }
                ICInvalidatePlayback(ICLastPlaybackEvent);
                ICPollPlayback(YES);
                ICRefresh(); /* Pause/application switch: restore immediately. */
            }];
        [ICObservers addObject:token];
    }
}

#pragma mark - Conservative native host and attachment discovery

static NSInteger ICIdentityKind(id object) {
    if (!object) return 0;
    NSMutableString *identity = [NSMutableString stringWithString:
        NSStringFromClass([object class]) ?: @""];
    if ([object isKindOfClass:UIView.class]) {
        NSString *identifier = [(UIView *)object accessibilityIdentifier];
        if (identifier) [identity appendFormat:@" %@", identifier];
    } else if ([object isKindOfClass:CALayer.class]) {
        NSString *name = [(CALayer *)object name];
        if (name) [identity appendFormat:@" %@", name];
    }
    NSString *text = identity.lowercaseString;
    for (NSString *deny in @[@"incomingcall", @"callindicator", @"callui", @"facetime",
        @"phonecall", @"timer", @"countdown", @"screenrecord", @"captureindicator",
        @"charging", @"faceid", @"navigation", @"voicerecord", @"recording"])
        if ([text containsString:deny]) return -1;
    for (NSString *allow in @[@"nowplaying", @"now-playing", @"now_playing",
        @"musicactivity", @"musicwaveform", @"audioanalyzer", @"com.apple.music"])
        if ([text containsString:allow]) return 1;
    return 0;
}
static BOOL ICIsAttachmentLayer(CALayer *layer) {
    /* Class-family checks, not a substring such as "Host" or "Portal". */
    for (Class c = object_getClass(layer); c; c = class_getSuperclass(c)) {
        const char *name = class_getName(c);
        if (!strcmp(name, "CAPortalLayer") || !strcmp(name, "CALayerHost")) return YES;
    }
    return NO;
}
static BOOL ICHostVisible(UIView *host) {
    UIWindow *window = host.window;
    if (!window || window.screen != UIScreen.mainScreen) return NO;
    CGRect b = host.bounds;
    /* Compact music only. Expanded controls, tiny indicators and full-screen
     * wrappers are not waveform hosts, even when music is playing. */
    if (!ICFiniteRect(b) || b.size.width < 72 || b.size.width > 300 ||
        b.size.height < 20 || b.size.height > 64) return NO;
    CGFloat alpha = 1;
    UIView *view = host;
    for (NSUInteger depth = 0; view && depth < 40; ++depth, view = view.superview) {
        if (view.hidden) return NO;
        alpha *= view.alpha;
        if (alpha <= .02) return NO;
        if (view == window) {
            CGRect r = [host convertRect:b toView:window];
            return ICFiniteRect(r) && CGRectIntersectsRect(window.bounds, r);
        }
    }
    return NO;
}
static UIView *ICCompactContainer(UIView *element) {
    UIView *view = element;
    for (NSUInteger depth = 0; view && depth < 6; ++depth, view = view.superview) {
        if ([view isKindOfClass:UIWindow.class]) break;
        CGRect b = view.bounds;
        if (!ICFiniteRect(b)) return nil;
        if (b.size.width > 300 || b.size.height > 64) break;
        if (!ICHostVisible(view)) continue;
        UIWindow *window = view.window;
        CGRect r = [view convertRect:b toView:window];
        /* Native compact activity must actually be in the top aperture band. */
        CGFloat top = fmax(window.safeAreaInsets.top, 20);
        if (CGRectGetMinY(r) < -1 || CGRectGetMinY(r) > top + 24 ||
            CGRectGetMaxY(r) > fmax(100, top + 64)) continue;
        return view;
    }
    return nil;
}
static BOOL ICLayerVisible(CALayer *layer, ICHostState *state) {
    CALayer *root = state.container.layer;
    CGFloat opacity = 1;
    for (NSUInteger depth = 0; layer && depth < 24; ++depth, layer = layer.superlayer) {
        if (layer.hidden) {
            ICLayerSnapshot *record = ICRecordFor(state, layer);
            if (!record || record.hidden) return NO;
        }
        opacity *= layer.opacity;
        if (opacity <= .02) return NO;
        if (layer == root) return YES;
    }
    return NO;
}
@interface ICAttachment : NSObject
@property(nonatomic, strong) CALayer *layer;
@property(nonatomic) CGRect rect;
@property(nonatomic) BOOL measuredSignature;
@end
@implementation ICAttachment @end

/* Bounded, non-content diagnostics: no title, artwork, raw remote IDs or
 * unrestricted hierarchy dumps. Values are captured only on the main queue. */
static NSString *ICClassLabel(id object) {
    NSString *name = object ? NSStringFromClass(object_getClass(object)) : @"none";
    return name.length > 80 ? [name substringToIndex:80] : name;
}
static NSString *ICRectLabel(CGRect rect) {
    if (!ICFiniteRect(rect)) return @"invalid";
    return [NSString stringWithFormat:@"%.1f,%.1f %.1fx%.1f", rect.origin.x,
        rect.origin.y, rect.size.width, rect.size.height];
}
static void ICNote(ICHostState *state, NSString *gate, NSString *code) {
    if (!state.diagnostic) state.diagnostic = [NSMutableDictionary dictionary];
    NSMutableDictionary *notes = state.diagnostic[gate];
    if (!notes) { notes = [NSMutableDictionary dictionary]; state.diagnostic[gate] = notes; }
    if (notes.count < 16 || notes[code]) notes[code] = @([notes[code] unsignedIntegerValue] + 1);
}

static BOOL ICLargeRemoteLayer(CALayer *layer);
static BOOL ICSubtreeHasLargeRemoteLayer(CALayer *root) {
    if (!root) return YES; /* Unknown subtree safety: fail closed. */
    NSMutableArray<NSArray *> *stack = [NSMutableArray array];
    for (CALayer *child in root.sublayers.copy) [stack addObject:@[child, @1]];
    NSUInteger budget = 160;
    while (stack.count && budget--) {
        NSArray *entry = stack.lastObject;
        [stack removeLastObject];
        CALayer *layer = entry[0];
        NSUInteger depth = [entry[1] unsignedIntegerValue];
        if (ICLargeRemoteLayer(layer)) return YES;
        NSArray *children = layer.sublayers.copy ?: @[];
        if (depth >= 16 && children.count) return YES; /* Uninspected descendants. */
        for (CALayer *child in children) [stack addObject:@[child, @(depth + 1)]];
    }
    return stack.count != 0; /* Budget exhaustion is not proof of safety. */
}
/* The user-supplied sample uses direct layers in this exact container and
 * sizes 2x22 / 22x22 for its dance path. Size alone is never sufficient. */
static BOOL ICIsMeasuredProvidedLayer(CALayer *layer) {
    if (!ICProvidedHostClass || !ICMeasuredWaveformSize(layer.bounds.size.width,
        layer.bounds.size.height)) return NO;
    id parent = layer.superlayer.delegate;
    if (![parent isKindOfClass:ICProvidedHostClass] || ((UIView *)parent).layer != layer.superlayer)
        return NO;
    /* A UIView's backing layer is not an anonymous waveform attachment. */
    return ![layer.delegate isKindOfClass:UIView.class];
}
/* Generic measured layers cannot borrow the old CALayerHost-only subtree
 * assumption. Every descendant must remain within the same small output rect. */
static BOOL ICMeasuredSubtreeSafe(CALayer *root) {
    if (!root || !ICFiniteRect(root.bounds)) return NO;
    NSMutableArray<NSArray *> *stack = [NSMutableArray arrayWithObject:@[root, @0]];
    NSUInteger budget = 96;
    while (stack.count && budget--) {
        NSArray *entry = stack.lastObject;
        [stack removeLastObject];
        CALayer *layer = entry[0];
        NSUInteger depth = [entry[1] unsignedIntegerValue];
        if (ICIdentityKind(layer) < 0 || ICIdentityKind(layer.delegate) < 0) return NO;
        if (layer != root) {
            CGRect rect = [layer convertRect:layer.bounds toLayer:root];
            if (!ICFiniteRect(rect) || !CGRectContainsRect(CGRectInset(root.bounds, -.5, -.5), rect))
                return NO;
        }
        NSArray *children = layer.sublayers.copy ?: @[];
        if (depth >= 8 && children.count) return NO;
        for (CALayer *child in children) [stack addObject:@[child, @(depth + 1)]];
    }
    return stack.count == 0;
}
static NSArray<ICAttachment *> *ICFindAttachments(ICHostState *state) {
    UIView *host = state.container;
    if (!host) { ICNote(state, @"attachment", @"no-container"); return @[]; }
    NSMutableArray<ICAttachment *> *result = [NSMutableArray array];
    NSMutableArray<NSArray *> *stack = [NSMutableArray arrayWithObject:@[host.layer, @0]];
    NSUInteger budget = 160, typedCount = 0;
    BOOL incomplete = NO;
    while (stack.count && budget--) {
        NSArray *entry = stack.lastObject;
        [stack removeLastObject];
        CALayer *layer = entry[0];
        NSUInteger depth = [entry[1] unsignedIntegerValue];
        if (layer == state.media.layer || [layer.delegate isKindOfClass:ICMediaView.class]) continue;
        BOOL measured = layer != host.layer && ICIsMeasuredProvidedLayer(layer);
        BOOL typed = layer != host.layer && (ICIsAttachmentLayer(layer) || measured);
        if (typed) ++typedCount;
        if (!ICLayerVisible(layer, state)) {
            if (typed) ICNote(state, @"attachment", @"hidden");
            continue;
        }
        if (typed) {
            CGRect bounds = layer.bounds;
            CGRect r = [layer convertRect:bounds toLayer:host.layer];
            NSString *reject = nil;
            if (!ICFiniteRect(bounds) || bounds.size.width > 64 || bounds.size.height > 64)
                reject = @"raw-size";
            else if (!ICFiniteRect(r) || r.size.width > 64 || r.size.height > 64 ||
                r.size.width < (measured ? 1 : 4) || r.size.height < 4) reject = @"converted-size";
            else if (CGRectGetMinX(r) < CGRectGetMidX(host.bounds)) reject = @"not-right";
            else if (!CGRectContainsRect(CGRectInset(host.bounds, -.5, -.5), r)) reject = @"outside-container";
            if (reject) ICNote(state, @"attachment", reject);
            else {
                /* Never hide a small parent containing an unbounded remote canvas. */
                if (ICSubtreeHasLargeRemoteLayer(layer)) {
                    ICNote(state, @"attachment", @"large-or-incomplete-descendant");
                    return @[];
                }
                if (measured && !ICMeasuredSubtreeSafe(layer)) {
                    ICNote(state, @"attachment", @"measured-subtree-unverified"); return @[];
                }
                ICAttachment *attachment = [ICAttachment new];
                attachment.layer = layer;
                attachment.rect = r;
                attachment.measuredSignature = measured;
                [result addObject:attachment];
                if (result.count > 1) { ICNote(state, @"attachment", @"multiple-candidates"); return @[]; }
                state.diagnostic[@"candidate"] = @{ @"class":ICClassLabel(layer),
                    @"bounds":ICRectLabel(bounds), @"rect":ICRectLabel(r), @"depth":@(depth),
                    @"measuredProvidedSignature":@(measured) };
                continue;
            }
        }
        NSArray *children = layer.sublayers.copy ?: @[];
        if (depth >= 8 && children.count) {
            ICNote(state, @"attachment", @"depth-limit"); incomplete = YES; break;
        }
        for (CALayer *child in children) [stack addObject:@[child, @(depth + 1)]];
    }
    if (stack.count && !incomplete) ICNote(state, @"attachment", @"budget-limit");
    if (!typedCount) ICNote(state, @"attachment", @"no-typed-layer");
    if (!stack.count && !incomplete && result.count == 1) ICNote(state, @"attachment", @"unique");
    return (stack.count || incomplete) ? @[] : result;
}
static CALayer *ICPortalSource(CALayer *layer) {
    /* No private ivars, KVC or raw remote context IDs. Optional sourceLayer
     * getter is checked for an object return before calling its Objective-C ABI. */
    SEL selector = NSSelectorFromString(@"sourceLayer");
    Method method = class_getInstanceMethod(object_getClass(layer), selector);
    const char *encoding = method ? method_getTypeEncoding(method) : NULL;
    if (!encoding || encoding[0] != '@' || method_getNumberOfArguments(method) != 2) return nil;
    id source = ((id (*)(id, SEL))objc_msgSend)(layer, selector);
    return [source isKindOfClass:CALayer.class] ? source : nil;
}
static BOOL ICLargeRemoteLayer(CALayer *layer) {
    BOOL remoteHost = NO;
    for (Class c = object_getClass(layer); c; c = class_getSuperclass(c))
        if (!strcmp(class_getName(c), "CALayerHost")) { remoteHost = YES; break; }
    CGRect bounds = layer.bounds;
    return remoteHost && ICFiniteRect(bounds) && bounds.size.width >= 150 &&
        bounds.size.width <= 1024 && bounds.size.height >= 200 && bounds.size.height <= 2048;
}
static BOOL ICIsInAttachmentSubtree(CALayer *layer, NSArray<ICAttachment *> *attachments) {
    for (ICAttachment *attachment in attachments) {
        CALayer *cursor = layer;
        for (NSUInteger depth = 0; cursor && depth < 32; ++depth, cursor = cursor.superlayer)
            if (cursor == attachment.layer) return YES;
    }
    return NO;
}
static BOOL ICHostHasLargeRemoteAudioLayer(ICHostState *state, NSArray<ICAttachment *> *attachments) {
    UIView *host = state.container;
    if (!host) { ICNote(state, @"identity", @"no-container"); return NO; }
    NSMutableArray<NSArray *> *stack = [NSMutableArray arrayWithObject:@[host.layer, @0]];
    NSUInteger budget = 256;
    BOOL found = NO;
    while (stack.count && budget--) {
        NSArray *entry = stack.lastObject;
        [stack removeLastObject];
        CALayer *layer = entry[0];
        NSUInteger depth = [entry[1] unsignedIntegerValue];
        if (layer == state.media.layer || ICIsInAttachmentSubtree(layer, attachments) ||
            !ICLayerVisible(layer, state)) continue;
        if (ICIdentityKind(layer) < 0 || ICIdentityKind(layer.delegate) < 0) {
            ICNote(state, @"identity", @"explicit-deny"); return NO;
        }
        if (ICLargeRemoteLayer(layer)) found = YES;
        NSArray *children = layer.sublayers.copy ?: @[];
        if (depth >= 16 && children.count) { ICNote(state, @"identity", @"depth-limit"); return NO; }
        for (CALayer *child in children) [stack addObject:@[child, @(depth + 1)]];
    }
    if (stack.count) { ICNote(state, @"identity", @"budget-limit"); return NO; }
    if (found) { ICNote(state, @"identity", @"large-remote-local"); return YES; }
    /* Some iOS 16 portals expose the remote canvas only through sourceLayer,
     * outside the local sublayer tree. Treat that relationship as evidence,
     * but never as a layer to hide and never accept a source attached back to
     * the candidate portal subtree. */
    for (ICAttachment *attachment in attachments) {
        CALayer *source = ICPortalSource(attachment.layer);
        ICNote(state, @"identity", source ? @"source-available" : @"source-unavailable");
        if (!source || source == attachment.layer ||
            ICIsInAttachmentSubtree(source, attachments)) continue;
        CALayer *cursor = source;
        for (NSUInteger depth = 0; cursor && depth < 8; ++depth, cursor = cursor.superlayer) {
            if (ICIdentityKind(cursor) < 0 || ICIdentityKind(cursor.delegate) < 0) {
                ICNote(state, @"identity", @"explicit-deny"); return NO;
            }
            if (ICLargeRemoteLayer(cursor)) { ICNote(state, @"identity", @"large-remote-source"); return YES; }
            if (cursor.hidden || cursor.opacity <= .02) break;
        }
    }
    ICNote(state, @"identity", @"no-large-remote-evidence");
    return NO;
}
static BOOL ICHostSaysMusic(ICHostState *state, NSArray<ICAttachment *> *attachments) {
    BOOL positive = NO;
    UIView *host = state.container;
    UIView *ancestor = host;
    for (NSUInteger depth = 0; ancestor && depth < 6; ++depth, ancestor = ancestor.superview) {
        if (ancestor == host.window) break;
        if (ancestor != host && (ancestor.bounds.size.width > 320 ||
            ancestor.bounds.size.height > 96 ||
            ancestor.bounds.size.width >= host.window.bounds.size.width * .95)) break;
        NSInteger kind = ICIdentityKind(ancestor);
        if (kind < 0) { ICNote(state, @"identity", @"explicit-deny"); return NO; }
        positive |= kind > 0;
        UIResponder *responder = ancestor.nextResponder;
        if ([responder isKindOfClass:UIViewController.class]) {
            kind = ICIdentityKind(responder);
            if (kind < 0) { ICNote(state, @"identity", @"explicit-deny"); return NO; }
            positive |= kind > 0;
        }
        /* Do not inherit identity from another activity beyond this owner. */
        if ([NSStringFromClass(object_getClass(ancestor)) isEqualToString:@"SBSystemApertureContainerView"])
            break;
    }
    /* Only this element's descendants, never siblings or a whole window. */
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:host];
    NSUInteger budget = 96;
    while (stack.count && budget--) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if ([view isKindOfClass:ICMediaView.class] || view.hidden || view.alpha <= .02) continue;
        /* A nested aperture element has its own identity, not its parent's. */
        /* Small nested SAUIElementViews are often the actual waveform hosts. */
        NSInteger kind = ICIdentityKind(view);
        if (kind < 0) { ICNote(state, @"identity", @"explicit-deny"); return NO; }
        positive |= kind > 0;
        [stack addObjectsFromArray:view.subviews.copy];
    }
    if (stack.count) { ICNote(state, @"identity", @"view-budget-limit"); return NO; }
    for (ICAttachment *attachment in attachments) {
        CALayer *source = ICPortalSource(attachment.layer);
        ICNote(state, @"identity", source ? @"source-available" : @"source-unavailable");
        for (CALayer *layer in @[attachment.layer, source ?: attachment.layer]) {
            CALayer *cursor = layer;
            for (NSUInteger depth = 0; cursor && depth < 6; ++depth, cursor = cursor.superlayer) {
                /* Do not acquire evidence from unrelated window/root layers. */
                if (cursor == host.window.layer) break;
                if (cursor != layer && cursor != host.layer &&
                    cursor.bounds.size.width > 320) break;
                NSInteger kind = ICIdentityKind(cursor);
                NSInteger delegateKind = ICIdentityKind(cursor.delegate);
                if (kind < 0 || delegateKind < 0) { ICNote(state, @"identity", @"explicit-deny"); return NO; }
                positive |= kind > 0 || delegateKind > 0;
                if (cursor == host.layer) break;
            }
        }
    }
    if (positive) ICNote(state, @"identity", @"positive-local-or-source");
    BOOL measured = NO;
    for (ICAttachment *attachment in attachments) measured |= attachment.measuredSignature;
    if (measured) {
        /* Unlike the legacy sample, never infer NowPlaying from playback + size. */
        ICNote(state, @"identity", positive ? @"measured-explicit-owner" : @"measured-owner-unverified");
        return positive;
    }
    return positive || (ICPlaybackAllowed() && ICHostHasLargeRemoteAudioLayer(state, attachments));
}
static CGRect ICNativeFrame(UIView *host, NSArray<ICAttachment *> *attachments) {
    CGRect b = host.bounds;
    CGRect zone = CGRectMake(CGRectGetMidX(b) + 2, CGRectGetMinY(b) + 2,
        b.size.width * .5 - 4, b.size.height - 4);
    CGFloat size = fmin([ICSettings[@"size"] doubleValue], fmin(zone.size.width, zone.size.height));
    if (size < 8) return CGRectZero;
    ICAttachment *anchor = attachments.firstObject;
    for (ICAttachment *a in attachments)
        if (a.rect.size.width * a.rect.size.height > anchor.rect.size.width * anchor.rect.size.height)
            anchor = a;
    CGFloat x = CGRectGetMidX(anchor.rect) - size * .5 + [ICSettings[@"offsetX"] doubleValue];
    CGFloat y = CGRectGetMidY(anchor.rect) - size * .5 + [ICSettings[@"offsetY"] doubleValue];
    return CGRectMake(ICClamp(x, CGRectGetMinX(zone), CGRectGetMaxX(zone) - size),
        ICClamp(y, CGRectGetMinY(zone), CGRectGetMaxY(zone) - size), size, size);
}
static BOOL ICPresentationReady(ICPresentation *presentation) {
    ICMediaView *view = presentation.media;
    if (!view || !view.window || view.hidden || !view.isActive) return NO;
    /* Read the owned decoder's readiness independently from output suppression.
     * Scanning visible sublayers would reject a deliberately suppressed first
     * frame forever (or require revealing it before the original was hidden). */
    return view.readyToPresent;
}
static BOOL ICNativeHidden(ICHostState *state) {
    if (!state.media.contentVisible || !state.records.count || !ICPresentationReady(state)) return NO;
    for (ICLayerSnapshot *record in state.records) if (!record.layer.hidden) return NO;
    return YES;
}
static void ICApplyNative(ICHostState *state, NSArray<ICAttachment *> *attachments, CGRect frame,
                          NSUInteger epoch) {
    if (epoch != ICLayoutEpoch || ICLayoutBatchFailed) {
        state.applyReason = @"scan-stale";
        ICLayoutNeedsRevalidate = YES; return;
    }
    if (!ICContinuityAllows(state, state.container)) {
        state.applyReason = @"metadata-awaiting-verification";
        state.media.contentVisible = NO;
        ICRestoreSnapshots(state.records.copy);
        [state.records removeAllObjects];
        return;
    }
    [state showIn:state.container frame:frame];
    /* showIn may synchronously trigger a real system layout. Its final native
     * hidden decisions invalidate the candidate/visibility snapshot we read. */
    if (epoch != ICLayoutEpoch) {
        state.applyReason = @"layout-mutated";
        ICLayoutNeedsRevalidate = YES; return;
    }
    if (!ICPresentationReady(state)) {
        state.applyReason = @"media-not-ready";
        /* Async loading/failed decoding must never leave a blank native island
         * or let the late first frame draw alongside the restored waveform. */
        state.media.contentVisible = NO;
        ICRestoreSnapshots(state.records.copy);
        [state.records removeAllObjects];
        return;
    }
    /* Restore removals/reparented attachments before touching new ones. */
    NSMutableArray<ICLayerSnapshot *> *removed = [NSMutableArray array];
    for (ICLayerSnapshot *record in state.records.copy) {
        BOOL found = NO;
        for (ICAttachment *a in attachments) if (a.layer == record.layer) { found = YES; break; }
        if (!found) { [removed addObject:record]; [state.records removeObject:record]; }
    }
    ICRestoreSnapshots(removed);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        for (ICAttachment *a in attachments) {
            if (epoch != ICLayoutEpoch) { ICLayoutNeedsRevalidate = YES; break; }
            if (!ICRecordFor(state, a.layer)) {
                ICLayerSnapshot *record = [ICLayerSnapshot new];
                record.layer = a.layer;
                record.hidden = a.layer.hidden;
                record.originalParent = a.layer.superlayer;
                record.compactRoot = state.container;
                record.compactWindow = state.container.window;
                record.compactSize = state.container.bounds.size;
                [state.records addObject:record];
            }
            if (!a.layer.hidden) a.layer.hidden = YES;
            if (epoch != ICLayoutEpoch) { ICLayoutNeedsRevalidate = YES; break; }
        }
    } @finally { [CATransaction commit]; }
    BOOL hidden = epoch == ICLayoutEpoch && state.records.count && !ICLayoutBatchFailed;
    for (ICLayerSnapshot *record in state.records) if (!record.layer.hidden) hidden = NO;
    if (hidden) state.records.firstObject.compactSize = state.container.bounds.size;
    state.media.contentVisible = hidden;
    state.applyReason = hidden ? @"ready" : @"hidden-commit-invalidated";
}


/* Revalidate only the existing native owner in the layout transaction. Do not
 * rescan every observed host, activate fallback windows, reuse stale targets,
 * or bypass any playback/identity/geometry/readiness gate. Full discovery is
 * still coalesced asynchronously by ICObserveHost. */
static void ICRevalidateNativeAfterLayout(ICHostState *state) {
    if (!state || state != ICChosenHost || ICRefreshing) return;
    ICRefreshing = YES;
    @try {
        NSUInteger scanEpoch = ICLayoutEpoch;
        UIView *element = state.host;
        BOOL allowed = !ICLocked && [ICSettings[@"enabled"] boolValue] && ICAsset &&
            [ICSettings[@"opacity"] doubleValue] > 0 && ICPlaybackAllowed() &&
            ICContinuityAllows(state, state.container) &&
            [ICSettings[@"mode"] integerValue] != 2;
        UIView *container = allowed && element && ICIsObservedHost(element) ?
            ICCompactContainer(element) : nil;
        NSArray<ICAttachment *> *attachments = container && container == state.container ?
            ICFindAttachments(state) : @[];
        if (attachments.count && ICHostSaysMusic(state, attachments)) {
            CGRect frame = ICNativeFrame(container, attachments);
            if (ICFiniteRect(frame)) {
                ICApplyNative(state, attachments, frame, scanEpoch);
                if (ICNativeHidden(state)) ++ICLayoutReapplyCount;
                else ++ICLayoutRejectCount;
                /* A still-loading same asset stays attached. Keep its original
                 * layer visible; do not cancel/restart decoding every layout. */
                return;
            }
        }
        ++ICLayoutRejectCount;
        [state restore];
        if (ICChosenHost == state) ICChosenHost = nil;
    } @catch (__unused NSException *exception) {
        ++ICLayoutRejectCount;
        @try { [state restore]; } @catch (__unused NSException *ignored) { }
        if (ICChosenHost == state) ICChosenHost = nil;
    } @finally { ICRefreshing = NO; }
}

#pragma mark - Non-key, pass-through floating fallback

@interface ICFloatingWindow : UIWindow @end
@implementation ICFloatingWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event;
    return nil;
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point; (void)event;
    return NO;
}
- (BOOL)canBecomeKeyWindow { return NO; }
@end
@interface ICFloatingController : UIViewController @end
@implementation ICFloatingController
- (void)loadView {
    self.view = [[UIView alloc] initWithFrame:CGRectZero];
    self.view.backgroundColor = UIColor.clearColor;
    self.view.userInteractionEnabled = NO;
    self.view.accessibilityElementsHidden = YES;
}
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; ICQueueRefresh(); }
- (void)viewSafeAreaInsetsDidChange { [super viewSafeAreaInsetsDidChange]; ICQueueRefresh(); }
@end
static ICFloatingWindow *ICFloatWindow;
static ICPresentation *ICFloatPresentation;

static NSArray<UIWindow *> *ICApplicationWindows(void) {
    NSMutableOrderedSet<UIWindow *> *windows = [NSMutableOrderedSet orderedSet];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:UIWindowScene.class])
                [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    }
    /* SpringBoard does not always publish a foreground UIWindowScene. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [windows addObjectsFromArray:UIApplication.sharedApplication.windows];
#pragma clang diagnostic pop
    return windows.array;
}
static UIWindowScene *ICPreferredScene(void) {
    if (@available(iOS 13.0, *)) {
        UIWindowScene *inactive = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (windowScene.screen != UIScreen.mainScreen) continue;
            if (scene.activationState == UISceneActivationStateForegroundActive) return windowScene;
            if (scene.activationState == UISceneActivationStateForegroundInactive) inactive = windowScene;
        }
        return inactive;
    }
    return nil;
}
static void ICHideFloating(void) {
    [ICFloatPresentation clear];
    ICFloatWindow.hidden = YES;
    /* Release its scene when inactive; never keep a disconnected scene alive. */
    ICFloatWindow.rootViewController = nil;
    ICFloatWindow = nil;
    ICFloatPresentation = nil;
}
static void ICShowFloating(void) {
    NSArray<UIWindow *> *windows = ICApplicationWindows();
    for (UIWindow *window in windows) {
        if (window != ICFloatWindow && window.screen == UIScreen.mainScreen &&
            !window.hidden && window.alpha > .02 && window.windowLevel >= UIWindowLevelAlert) {
            ICHideFloating();
            return;
        }
    }
    UIWindowScene *scene = ICPreferredScene();
    if (ICFloatWindow && ICFloatWindow.windowScene != scene) ICHideFloating();
    CGRect bounds = scene ? scene.coordinateSpace.bounds : UIScreen.mainScreen.bounds;
    if (!ICFiniteRect(bounds)) { ICHideFloating(); return; }
    if (!ICContinuityAllows(ICFloatPresentation, ICFloatWindow.rootViewController.view)) {
        ICHideFloating(); return; /* Pending info cannot create/switch a floating owner. */
    }
    if (!ICFloatWindow) {
        if (@available(iOS 13.0, *)) {
            if (scene) ICFloatWindow = [[ICFloatingWindow alloc] initWithWindowScene:scene];
        }
        if (!ICFloatWindow) ICFloatWindow = [[ICFloatingWindow alloc] initWithFrame:bounds];
        ICFloatWindow.windowLevel = UIWindowLevelStatusBar + 1; /* Below alerts. */
        ICFloatWindow.backgroundColor = UIColor.clearColor;
        ICFloatWindow.opaque = NO;
        ICFloatWindow.userInteractionEnabled = NO;
        ICFloatWindow.accessibilityElementsHidden = YES;
        ICFloatWindow.rootViewController = [ICFloatingController new];
        ICFloatPresentation = [ICPresentation new];
    }
    if (!CGRectEqualToRect(ICFloatWindow.frame, bounds)) ICFloatWindow.frame = bounds;
    /* Setting hidden directly is essential: never makeKeyAndVisible, never
     * steal key focus from SpringBoard, an alert, or an application. */
    ICFloatWindow.hidden = NO;
    UIView *root = ICFloatWindow.rootViewController.view;
    [ICFloatWindow layoutIfNeeded];
    [root layoutIfNeeded];
    CGRect area = root.bounds;
    if (!ICFiniteRect(area)) { ICHideFloating(); return; }
    UIEdgeInsets safe = ICFloatWindow.safeAreaInsets;
    UIEdgeInsets controllerSafe = root.safeAreaInsets;
    /* A non-key overlay can initially report zero safe insets. Borrow only
     * from visible full-size windows in the same scene/orientation, never
     * from an external display or a differently sized popover window. */
    for (UIWindow *window in windows) {
        if (window == ICFloatWindow || window.hidden || window.alpha <= .02 ||
            window.screen != UIScreen.mainScreen || window.windowScene != scene) continue;
        CGRect r = [window convertRect:window.bounds toWindow:ICFloatWindow];
        if (!ICFiniteRect(r) || fabs(r.size.width - bounds.size.width) > 2 ||
            fabs(r.size.height - bounds.size.height) > 2) continue;
        UIEdgeInsets insets = window.safeAreaInsets;
        safe.top = fmax(safe.top, insets.top);
        safe.left = fmax(safe.left, insets.left);
        safe.right = fmax(safe.right, insets.right);
        safe.bottom = fmax(safe.bottom, insets.bottom);
    }
    safe.top = fmax(safe.top, controllerSafe.top);
    safe.left = fmax(safe.left, controllerSafe.left);
    safe.right = fmax(safe.right, controllerSafe.right);
    safe.bottom = fmax(safe.bottom, controllerSafe.bottom);
    CGFloat statusHeight = 0;
    if (@available(iOS 13.0, *)) statusHeight = scene.statusBarManager.statusBarFrame.size.height;
    if (!scene) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        CGRect status = UIApplication.sharedApplication.statusBarFrame;
#pragma clang diagnostic pop
        statusHeight = fmin(status.size.width, status.size.height);
    }
    /* iOS 15/notch/non-island/iPad: place below the real top inset, within a
     * default 100pt top band, rather than assuming a Dynamic Island cutout.
     * Scene bounds, safe areas, status bar changes and rotation are re-read. */
    CGFloat top = fmax(safe.top, statusHeight);
    CGFloat minX = CGRectGetMinX(area) + safe.left + 6;
    CGFloat maxX = CGRectGetMaxX(area) - safe.right - 6;
    CGFloat minY = CGRectGetMinY(area) + top + 6;
    CGFloat maxY = CGRectGetMaxY(area) - safe.bottom - 6;
    CGFloat size = fmin([ICSettings[@"size"] doubleValue], fmin(maxX - minX, maxY - minY));
    if (!isfinite(size) || size < 8) { ICHideFloating(); return; }
    CGFloat bandBottom = CGRectGetMinY(area) + fmax(100, top + size + 12);
    CGFloat y = fmin(minY + 2, bandBottom - size - 6);
    CGFloat x = CGRectGetMidX(area) + 48 - size * .5;
    x += [ICSettings[@"offsetX"] doubleValue];
    y += [ICSettings[@"offsetY"] doubleValue];
    CGRect frame = CGRectMake(ICClamp(x, minX, maxX - size),
        ICClamp(y, minY, maxY - size), size, size);
    [ICFloatPresentation showIn:root frame:frame];
}

static void ICClearContinuity(void) {
    ICContinuityPresentation = nil;
    ICContinuityParent = nil;
    ICContinuityWindow = nil;
    ICContinuityAsset = nil;
}
static void ICCaptureContinuity(void) {
    ICClearContinuity();
    ICPresentation *presentation = ICNativeHidden(ICChosenHost) ? ICChosenHost : ICFloatPresentation;
    ICMediaView *media = presentation.media;
    if (!media || !media.window || media.hidden || !media.isActive ||
        !media.contentVisible || !media.readyToPresent ||
        ![presentation.loadedAsset isEqualToDictionary:ICAsset]) return;
    ICContinuityPresentation = presentation;
    ICContinuityParent = media.superview;
    ICContinuityWindow = media.window;
    ICContinuityAsset = ICAsset;
    ICContinuityMode = [ICSettings[@"mode"] integerValue];
}
static BOOL ICContinuityAllows(ICPresentation *presentation, UIView *parent) {
    if (ICMetadataDeadline == 0) return YES;
    ICMediaView *media = presentation.media;
    return CACurrentMediaTime() < ICMetadataDeadline && presentation &&
        presentation == ICContinuityPresentation && parent && parent == ICContinuityParent &&
        parent.window && parent.window == ICContinuityWindow && media.window == ICContinuityWindow &&
        media.isActive && !media.hidden && media.contentVisible && media.readyToPresent &&
        [ICContinuityAsset isEqualToDictionary:ICAsset] &&
        [presentation.loadedAsset isEqualToDictionary:ICAsset] &&
        ICContinuityMode == [ICSettings[@"mode"] integerValue];
}

#pragma mark - Exact-class runtime hook, discovery and coordinated updates

static void ICScanExistingHosts(void) {
    if (!ICHostClass && !ICProvidedHostClass) return;
    NSUInteger budget = 1200;
    for (UIWindow *window in ICApplicationWindows()) {
        if (window == ICFloatWindow || window.hidden || window.screen != UIScreen.mainScreen) continue;
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
        while (stack.count && budget) {
            --budget;
            UIView *view = stack.lastObject;
            [stack removeLastObject];
            if ([view isKindOfClass:ICMediaView.class]) continue;
            if (ICIsObservedHost(view)) ICObserveHost(view);
            [stack addObjectsFromArray:view.subviews.copy];
        }
        if (!budget) break;
    }
}
typedef struct ICLayoutCall {
    const void *object;
    IMP hook;
    struct ICLayoutCall *previous;
} ICLayoutCall;
static __thread ICLayoutCall *ICLayoutStack;
/* Both full refresh and layout share this outer transaction. A real layout
 * during showIn invalidates the scan epoch; at most two bounded settling passes
 * run before commit. Persistent reentry fails open, never loops on UIKit. */
static void ICAbandonNativeUpdate(void) {
    ICHostState *chosen = ICChosenHost, *suspended = ICLayoutSuspendedHost;
    /* Drop ownership before clear/removeFromSuperview can itself invoke layout.
     * An already queued discovery may run once during cooldown, but it cannot
     * attach media and start another unbounded reentry/retry chain. */
    ICChosenHost = nil;
    ICNativeRetryAfter = CACurrentMediaTime() + 1;
    @try { [chosen restore]; } @catch (__unused NSException *ignored) { }
    if (suspended != chosen)
        @try { [suspended restore]; } @catch (__unused NSException *ignored) { }
    ICQueueRefresh();
}
// The dismissal guard owns no decoder and never searches for a new layer.
// Matching a different host, switching modes or resuming releases it first.
static void ICReleaseExit(void) {
    ICLayerSnapshot *old = ICExitHeld;
    ICHostState *owner = ICExitOwner;
    ICExitHeld = nil;
    BOOL sameOwner = old && old.originalParent && old.layer.superlayer == old.originalParent &&
        old.compactRoot && old.compactWindow && old.compactRoot.window == old.compactWindow &&
        owner.container == old.compactRoot && ICExitApplied(old) && !ICRecordFor(owner, old.layer);
    BOOL inside = NO;
    for (CALayer *parent = old.layer.superlayer; parent; parent = parent.superlayer)
        if (parent == old.compactRoot.layer) { inside = YES; break; }
    ICExitOwner = nil;
    ICBeta19ExitRelease(&ICExitLease);
    /* A reparented/reused layer is never written back. If the exact owner still
     * records it, its newer lease wins and this old dismissal owns nothing. */
    if (sameOwner && inside && old.layer.hidden && !ICRecordFor(ICChosenHost, old.layer)) ICRestoreSnapshots(@[old]);
}
static BOOL ICExitStillOwns(void) {
    return ICExitHeld && ICBeta19ExitOwns(&ICExitLease,
        (__bridge const void *)ICExitOwner,
        (__bridge const void *)ICExitHeld.originalParent,
        (__bridge const void *)ICExitHeld.layer,
        ICExitApplied(ICExitHeld), CACurrentMediaTime());
}
static void ICSettleExit(BOOL valid) {
    /* Host/parent/attachment changes revoke the lease before any new hide. */
    if (ICExitHeld && !ICExitStillOwns()) { ICReleaseExit(); return; }
    ICLayerSnapshot *target = ICExitHeld ?: ICExitCandidate;
    if (!target) return;
    UIView *root = target.compactRoot;
    CALayer *layer = target.layer;
    CGSize before = target.compactSize, after = root.bounds.size;
    BOOL inside = NO;
    CALayer *ancestor = layer.superlayer;
    for (unsigned i = 0; ancestor && i < 24; i++, ancestor = ancestor.superlayer) {
        if (ancestor == root.layer) { inside = YES; break; }
    }
    BOOL eligible = valid && !ICLocked && !target.hidden && [ICSettings[@"enabled"] boolValue] &&
        ICAsset && [ICSettings[@"mode"] integerValue] != 2 && [ICSettings[@"opacity"] doubleValue] > 0 &&
        root && target.compactWindow && root.window == target.compactWindow && inside &&
        layer.superlayer == target.originalParent && ICFiniteRect(layer.bounds) &&
        layer.bounds.size.width <= 64 && layer.bounds.size.height <= 64 && ICFiniteRect(root.bounds) &&
        after.width <= 300 && after.height <= 64 && after.width <= before.width + 1 && after.height <= before.height + 1;
    BOOL shrinking = ICExitContracting(before.width, after.width, before.height, after.height);
    CFTimeInterval now = CACurrentMediaTime();
    if (!ICExitHeld) ICExitLost = ICExitSignalAt > 0 ? ICExitSignalAt : now;
    double remaining = ICExitRemaining(now, ICExitLost, ICExitSignal, shrinking, eligible,
                                        ICChosenHost != nil, ICPlaybackAllowed());
    if (remaining <= 0) { ICReleaseExit(); return; }
    if (!ICExitHeld) {
        if (layer.hidden) return; // The original implementation now owns this hide.
        ICHostState *prior = ICExitCandidateOwner;
        if (!prior || prior.container != root || ICRecordFor(prior, layer)) return;
        ICExitHeld = target;
        ICExitOwner = prior;
        int leaseSignal = ICExitSignal == ICExitNone ? ICExitStop : ICExitSignal;
        if (!ICBeta19ExitStart(&ICExitLease, (__bridge const void *)ICExitOwner,
            (__bridge const void *)target.originalParent, (__bridge const void *)target.layer,
            ICExitLost, leaseSignal, shrinking)) { ICReleaseExit(); return; }
        CFTimeInterval start = ICExitLost;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(fmax(0, .52 - (now - ICExitLost)) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (ICExitHeld && ICExitLost == start) ICReleaseExit();
        });
        if (remaining <= .14) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (ICExitHeld && ICExitLost == start) {
                @try { ICSettleExit(YES); } @catch (__unused NSException *error) { ICReleaseExit(); }
            }
        });
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { if (!layer.hidden) layer.hidden = YES; }
    @finally { [CATransaction commit]; }
}
static void ICFinishNativeUpdate(BOOL settle) {
    @try {
        for (NSUInteger pass = 0; settle && !ICLayoutBatchFailed && pass < 2; ++pass) {
            if (ICLayoutDeferredRefresh) {
                ICLayoutDeferredRefresh = NO;
                ICRefresh();
            }
            if (ICLayoutNeedsRevalidate && !ICLayoutBatchFailed) {
                ICLayoutNeedsRevalidate = NO;
                ICRevalidateNativeAfterLayout(ICChosenHost);
            }
            if (!ICLayoutDeferredRefresh && !ICLayoutNeedsRevalidate) break;
        }
        if (!settle || ICLayoutBatchFailed || ICLayoutDeferredRefresh || ICLayoutNeedsRevalidate) {
            ++ICLayoutRejectCount;
            ICAbandonNativeUpdate();
        }
    } @catch (__unused NSException *exception) {
        ICAbandonNativeUpdate();
    } @finally {
        @try { ICSettleExit(settle && !ICLayoutBatchFailed && !ICLayoutDeferredRefresh && !ICLayoutNeedsRevalidate); }
        @catch (__unused NSException *error) { ICReleaseExit(); }
        ICExitCandidate = nil;
        ICExitCandidateOwner = nil;
        ICLayoutSuspendedHost = nil;
        ICLayoutDeferredRefresh = ICLayoutNeedsRevalidate = ICLayoutBatchFailed = NO;
        ICLayoutBatchActive = NO;
        [CATransaction commit];
        /* Observe settled model state, never the half-applied pre-finish scan. */
        @try { ICWriteCurrentRuntimeStatus(); }
        @catch (__unused NSException *ignored) { }
    }
}
static void ICPerformLayout(id object, SEL selector, IMP original, IMP hook) {
    /* This TLS stack spans only original implementations, not plugin reapply.
     * A fresh legitimate layout caused by showIn must execute and dirty epoch. */
    const void *identity = (__bridge const void *)object;
    for (ICLayoutCall *call = ICLayoutStack; call; call = call->previous)
        if (call->object == identity && call->hook == hook) return;
    BOOL main = NSThread.isMainThread;
    if (main && ICExitHeld && !ICExitStillOwns()) ICReleaseExit();
    BOOL ownsBatch = main && ICBeginNativeUpdate();
    BOOL originalReturned = NO;
    ICLayoutCall call = { identity, hook, ICLayoutStack };
    ICLayoutStack = &call;
    @try {
        if (main) {
            /* Any observed original can rebuild a previously scanned target,
             * including a new owner not chosen yet. Never hide a stale scan. */
            ++ICLayoutEpoch;
            ICHostState *state = ICChosenHost;
            UIView *container = state.container;
            if (container && ([(UIView *)object isDescendantOfView:container] ||
                [container isDescendantOfView:(UIView *)object])) {
                ICLayoutNeedsRevalidate = YES;
                ICLayoutSuspendedHost = state;
                /* Nested originals see zero records after the first restore;
                 * no refresh may repopulate them until the original chain ends. */
                if (state.records.count) {
                    ++ICLayoutRestoreCount;
                    ICRestoreSnapshots(state.records.copy);
                    [state.records removeAllObjects];
                }
            }
        }
        if (original && original != hook)
            ((void (*)(id, SEL))original)(object, selector);
        originalReturned = YES;
    } @finally {
        ICLayoutStack = call.previous;
        if (main && !originalReturned) ICLayoutBatchFailed = YES;
        /* Never swallow/replace an exception from the original implementation. */
        if (ownsBatch) {
            @try { if (originalReturned) ICObserveHost(object); }
            @catch (__unused NSException *exception) { }
            ICFinishNativeUpdate(originalReturned);
        }
    }
    if (main) {
        if (!ownsBatch) {
            @try { ICObserveHost(object); }
            @catch (__unused NSException *exception) { }
        }
    } else {
        __weak UIView *host = [object isKindOfClass:UIView.class] ? object : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            @try { if (host) ICObserveHost(host); }
            @catch (__unused NSException *exception) { }
        });
    }
}
static void ICLayoutSubviews(id object, SEL selector) {
    ICPerformLayout(object, selector, ICOriginalLayout, (IMP)ICLayoutSubviews);
}
static void ICProvidedLayoutSubviews(id object, SEL selector) {
    ICPerformLayout(object, selector, ICOriginalProvidedLayout, (IMP)ICProvidedLayoutSubviews);
}
static Method ICOwnMethod(Class cls, SEL selector) {
    unsigned int count = 0;
    Method found = NULL;
    Method *methods = class_copyMethodList(cls, &count);
    for (unsigned int i = 0; i < count; ++i)
        if (sel_isEqual(method_getName(methods[i]), selector)) { found = methods[i]; break; }
    free(methods);
    return found;
}
static BOOL ICInstallLayoutHook(NSString *name, Class *storedClass, IMP *storedOriginal, IMP replacement) {
    if (*storedOriginal) return NO;
    Class cls = NSClassFromString(name);
    if (!cls || ![cls isSubclassOfClass:UIView.class]) return NO;
    SEL selector = @selector(layoutSubviews);
    Method method = class_getInstanceMethod(cls, selector);
    const char *encoding = method ? method_getTypeEncoding(method) : NULL;
    if (!encoding || encoding[0] != 'v' || method_getNumberOfArguments(method) != 2) return NO;
    /* Never modify UIView's inherited Method in place. */
    Method local = ICOwnMethod(cls, selector);
    if (!local) {
        class_addMethod(cls, selector, method_getImplementation(method), encoding);
        local = ICOwnMethod(cls, selector);
    }
    if (!local || method_getImplementation(local) == replacement) return NO;
    *storedClass = cls;
    *storedOriginal = method_getImplementation(local);
    IMP previous = method_setImplementation(local, replacement);
    if (previous && previous != replacement) *storedOriginal = previous;
    return YES;
}
static void ICInstallHook(void) {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 16) return;
    BOOL added = ICInstallLayoutHook(@"SAUIElementView", &ICHostClass,
        &ICOriginalLayout, (IMP)ICLayoutSubviews);
    added |= ICInstallLayoutHook(@"_SAUIProvidedViewContainerView", &ICProvidedHostClass,
        &ICOriginalProvidedLayout, (IMP)ICProvidedLayoutSubviews);
    if (added) ICScanExistingHosts();
}

static BOOL ICDiagnosticQueued;
static void ICWriteRuntimeStatus(NSString *reason, NSUInteger compactCount,
                                 NSUInteger attachmentCount, NSUInteger musicCount) {
    static CFTimeInterval lastWrite;
    static NSDictionary *lastState;
    static NSString *previousReason, *lastNativeExitReason;
    static NSUInteger nativeExitCount;
    if ([previousReason isEqualToString:@"native-ready"] && ![reason isEqualToString:@"native-ready"]) {
        ++nativeExitCount;
        lastNativeExitReason = reason;
    }
    previousReason = [reason copy];
    CFTimeInterval now = CACurrentMediaTime();
    if (ICDiagnosticQueued || now - lastWrite < 2) return;
    NSUInteger ownedCount = ICChosenHost.records.count, hiddenCount = 0;
    for (ICLayerSnapshot *record in ICChosenHost.records)
        if (record.layer.hidden) ++hiddenCount;
    NSDictionary *visibility = @{ @"ownedCount":@(ownedCount), @"hiddenCount":@(hiddenCount),
        @"lastNativeExitReason":lastNativeExitReason ?: @"none" };
    NSMutableArray *samples = [NSMutableArray array];
    NSMutableArray *sampleHosts = [NSMutableArray array];
    if (ICChosenHost) [sampleHosts addObject:ICChosenHost];
    for (ICHostState *host in ICHosts.allObjects)
        if (host != ICChosenHost) [sampleHosts addObject:host];
    for (ICHostState *host in sampleHosts) {
        if (!host.diagnostic.count) continue;
        NSMutableDictionary *sample = [host.diagnostic mutableCopy];
        sample[@"selectedOwner"] = @(host == ICChosenHost);
        for (NSString *key in @[@"attachment", @"identity", @"container"])
            if ([sample[key] isKindOfClass:NSDictionary.class]) sample[key] = [sample[key] copy];
        [samples addObject:[sample copy]];
        if (samples.count >= 6) break;
    }
    ICMediaView *media = ICChosenHost.media;
    NSDictionary *nativeMedia = @{
        @"applyReason":ICChosenHost.applyReason ?: @"no-owner",
        @"ready":@(media.readyToPresent), @"active":@(media.isActive),
        @"attached":@(media.window != nil), @"outputVisible":@(media.contentVisible),
        @"warmCache":@(ICWarmNativeState != nil)
    };
    NSDictionary *playback = @{
        @"lastEvent":ICLastPlaybackEvent, @"lastInvalidation":ICLastPlaybackInvalidation,
        @"probePending":@(ICProbe != nil), @"metadataValidationPending":@(ICMetadataDeadline > 0),
        @"metadataValidationExpired":@(ICMetadataDeadline > 0 && now >= ICMetadataDeadline)
    };
    NSDictionary *state = @{
        @"version":@IC_BUILD_VERSION, @"reason":reason, @"phase":@"post-settle-model",
        @"playback":playback, @"nativeMedia":nativeMedia,
        @"gateSamples":samples, @"diagnosticSchema":@4, @"nativeVisibility":visibility,
        @"enabled":@([ICSettings[@"enabled"] boolValue]),
        @"assetSelected":@(ICAsset != nil), @"locked":@(ICLocked),
        @"mode":ICSettings[@"mode"] ?: @0,
        @"hookInstalled":@(ICOriginalLayout != NULL || ICOriginalProvidedLayout != NULL),
        @"elementHook":@(ICOriginalLayout != NULL), @"providedHook":@(ICOriginalProvidedLayout != NULL), @"hostCount":@(ICHosts.allObjects.count),
        @"compactCount":@(compactCount), @"attachmentCount":@(attachmentCount),
        @"musicCount":@(musicCount), @"mediaRemoteAvailable":@(ICMRGetInfo != NULL),
        @"playbackAllowed":@(ICPlaybackAllowed())
    };
    if (now - lastWrite < 30 && [lastState isEqualToDictionary:state]) return;
    lastWrite = now;
    lastState = state;
    ICDiagnosticQueued = YES;
    NSMutableDictionary *record = [state mutableCopy];
    record[@"timestamp"] = @([NSDate date].timeIntervalSince1970);
    NSMutableDictionary *sampledVisibility = [visibility mutableCopy];
    sampledVisibility[@"layoutRestoreCount"] = @(ICLayoutRestoreCount);
    sampledVisibility[@"layoutReapplyCount"] = @(ICLayoutReapplyCount);
    sampledVisibility[@"layoutRejectCount"] = @(ICLayoutRejectCount);
    sampledVisibility[@"nativeExitCount"] = @(nativeExitCount);
    record[@"nativeVisibility"] = [sampledVisibility copy];
    NSMutableDictionary *sampledPlayback = [playback mutableCopy];
    sampledPlayback[@"infoEvents"] = @(ICInfoEventCount);
    sampledPlayback[@"playingEvents"] = @(ICPlayingEventCount);
    sampledPlayback[@"applicationEvents"] = @(ICApplicationEventCount);
    sampledPlayback[@"invalidations"] = @(ICInvalidationCount);
    sampledPlayback[@"probeStarts"] = @(ICProbeStartedCount);
    sampledPlayback[@"probeCompletions"] = @(ICProbeCompletedCount);
    sampledPlayback[@"probeTimeouts"] = @(ICProbeTimeoutCount);
    sampledPlayback[@"supersededProbes"] = @(ICProbeSupersededCount);
    sampledPlayback[@"metadataExpirations"] = @(ICMetadataExpiredCount);
    sampledPlayback[@"sampleAgeSeconds"] = ICSampleTime > 0 ? @(fmax(0, now - ICSampleTime)) : @(-1);
    record[@"playback"] = [sampledPlayback copy];
    NSMutableDictionary *sampledMedia = [nativeMedia mutableCopy];
    sampledMedia[@"loadCount"] = @(ICNativeLoadCount);
    sampledMedia[@"reuseCount"] = @(ICNativeReuseCount);
    sampledMedia[@"cacheEvictCount"] = @(ICNativeCacheEvictCount);
    record[@"nativeMedia"] = [sampledMedia copy];
    /* No track names, artwork, app identities or user media paths are logged.
     * Keep one bounded atomic status file; disk work never runs in layout. */
    dispatch_async(ICStoreQueue, ^{
        @autoreleasepool {
            NSString *path = [ICRootDirectory() stringByAppendingPathComponent:@"runtime-status.plist"];
            NSData *data = [NSPropertyListSerialization dataWithPropertyList:record
                format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
            if (data.length && data.length <= 16384)
                [data writeToFile:path options:NSDataWritingAtomic error:NULL];
            dispatch_async(dispatch_get_main_queue(), ^{ ICDiagnosticQueued = NO; });
        }
    });
}

static void ICWriteCurrentRuntimeStatus(void) {
    NSString *reason;
    if (ICStatusException) reason = @"exception";
    else if (![ICSettings[@"enabled"] boolValue]) reason = @"disabled";
    else if (!ICAsset) reason = @"no-selected-asset";
    else if (ICLocked) reason = @"locked";
    else if ([ICSettings[@"opacity"] doubleValue] <= 0) reason = @"transparent";
    else if (!ICMRGetInfo) reason = @"media-remote-unavailable";
    else if (!ICPlaybackAllowed()) reason = @"playback-unverified";
    else if (ICChosenHost) reason = ICNativeHidden(ICChosenHost) ? @"native-ready" : @"native-loading";
    else if ([ICSettings[@"mode"] integerValue] == 2) reason = @"compatibility-mode";
    else if (CACurrentMediaTime() < ICNativeRetryAfter) reason = @"native-layout-unstable";
    else if (!ICOriginalLayout && !ICOriginalProvidedLayout) reason = @"hook-unavailable";
    else if (!ICStatusCompactCount) reason = @"no-compact-host";
    else if (!ICStatusAttachmentCount) reason = @"no-unique-right-attachment";
    else if (!ICStatusMusicCount) reason = @"music-identity-unverified";
    else reason = @"no-native-match";
    ICWriteRuntimeStatus(reason, ICStatusCompactCount, ICStatusAttachmentCount, ICStatusMusicCount);
}

static void ICRefresh(void) {
    if (!NSThread.isMainThread) { ICQueueRefresh(); return; }
    /* Notifications can synchronously reenter from original system layout or
     * plugin showIn. Never refill snapshots halfway through either operation. */
    if (ICLayoutStack || ICRefreshing) { ICLayoutDeferredRefresh = YES; return; }
    BOOL ownsBatch = ICBeginNativeUpdate();
    ICRefreshing = YES;
    @try {
        NSUInteger scanEpoch = ICLayoutEpoch;
        BOOL nativeCoolingDown = CACurrentMediaTime() < ICNativeRetryAfter;
        NSArray<ICHostState *> *states = ICHosts.allObjects;
        BOOL enabled = !ICLocked && [ICSettings[@"enabled"] boolValue] && ICAsset &&
            [ICSettings[@"opacity"] doubleValue] > 0 && ICPlaybackAllowed();
        NSInteger mode = [ICSettings[@"mode"] integerValue];
        ICHostState *selected = nil;
        NSArray<ICAttachment *> *selectedAttachments = nil;
        CGRect selectedFrame = CGRectZero;
        NSUInteger compactCount = 0, attachmentCount = 0, musicCount = 0;
        CGFloat bestScore = -1;
        for (ICHostState *state in states) [state.diagnostic removeAllObjects];
        if (enabled || ICLocked || mode == 2 || ![ICSettings[@"enabled"] boolValue]) ICReleaseExit();
        if (enabled && mode != 2 && !nativeCoolingDown) {
            for (ICHostState *state in states) {
                UIView *element = state.host;
                if (!element || !ICIsObservedHost(element)) continue;
                state.diagnostic[@"element"] = ICClassLabel(element);
                state.diagnostic[@"elementBounds"] = ICRectLabel(element.bounds);
                UIView *host = ICCompactContainer(element);
                if (host) {
                    NSUInteger depth = 0;
                    for (UIView *cursor = element; cursor && cursor != host && depth < 6;
                         cursor = cursor.superview) ++depth;
                    state.diagnostic[@"containerClass"] = ICClassLabel(host);
                    state.diagnostic[@"containerBounds"] = ICRectLabel(host.bounds);
                    state.diagnostic[@"containerDepth"] = @(depth);
                } else ICNote(state, @"container", @"no-compact-ancestor");
                if (host && !ICContinuityAllows(state, host)) {
                    ICNote(state, @"container", @"metadata-awaiting-verification");
                    continue;
                }
                if (state.container != host) { [state restore]; state.container = host; }
                if (!host) continue;
                ++compactCount;
                /* Two observed leaves may resolve to one parent. Only its current
                 * owner can assess snapshots hidden by us, avoiding duplicate hides. */
                if (ICChosenHost && ICChosenHost != state && ICChosenHost.container == host) {
                    ICNote(state, @"container", @"duplicate-owner"); continue;
                }
                NSArray<ICAttachment *> *attachments = ICFindAttachments(state);
                if (attachments.count) ++attachmentCount;
                if (!attachments.count || !ICHostSaysMusic(state, attachments)) continue;
                ++musicCount;
                CGRect frame = ICNativeFrame(host, attachments);
                if (!ICFiniteRect(frame)) continue;
                CGFloat score = host.bounds.size.width * host.bounds.size.height;
                if (state == ICChosenHost) score += 100000; /* Stable, but only while still eligible. */
                else if (state == ICWarmNativeState) score += 50000; /* Reuse only after every gate passed. */
                if (score > bestScore) {
                    bestScore = score;
                    selected = state;
                    selectedAttachments = attachments;
                    selectedFrame = frame;
                }
            }
        }
        for (ICHostState *state in states) if (state != selected) [state restore];
        ICChosenHost = selected;
        if (selected) {
            ICHideFloating();
            ICApplyNative(selected, selectedAttachments, selectedFrame, scanEpoch);
        } else if (enabled && mode != 1 && (!nativeCoolingDown || mode == 2)) {
            ICShowFloating(); /* mode 0 unavailable native, or mode 2 forced. */
        } else ICHideFloating();
        ICStatusCompactCount = compactCount;
        ICStatusAttachmentCount = attachmentCount;
        ICStatusMusicCount = musicCount;
        ICStatusException = NO;
    } @catch (__unused NSException *exception) {
        /* A new private implementation must not take down SpringBoard. */
        for (ICHostState *state in ICHosts.allObjects) {
            @try { [state restore]; } @catch (__unused NSException *ignored) { }
        }
        @try { ICHideFloating(); } @catch (__unused NSException *ignored) { }
        ICChosenHost = nil;
        ICStatusException = YES;
        ICStatusCompactCount = ICStatusAttachmentCount = ICStatusMusicCount = 0;
    } @finally {
        ICRefreshing = NO;
        if (ownsBatch) ICFinishNativeUpdate(YES);
    }
}
static void ICQueueRefresh(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ ICQueueRefresh(); });
        return;
    }
    if (ICRefreshQueued) return;
    ICRefreshQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        ICRefreshQueued = NO;
        ICRefresh();
    });
}
static void ICReloadSettings(void) {
    NSUInteger generation = ++ICStoreGeneration;
    dispatch_async(ICStoreQueue, ^{
        @autoreleasepool {
            NSDictionary *settings = ICReadSettings();
            NSDictionary *decorationSettings = ICReadDecorations();
            NSDictionary *asset = ICSelectedAsset();
            /* The two shared reads are separately locked. Never display an
             * item from a different selection if Preferences changed between. */
            if (![settings[@"selectedID"] isEqual:asset[@"id"]] || !ICAssetPath(asset)) asset = nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation != ICStoreGeneration) return;
                /* Native-only runtime projection; preserve the stored legacy
                 * mode for rollback, but never activate a compatibility window. */
                NSMutableDictionary *nativeSettings = [settings mutableCopy] ?: [NSMutableDictionary dictionary];
                nativeSettings[@"mode"] = @1;
                nativeSettings[@"albumSyncPlayback"] = @([decorationSettings[@"albumModuleEnabled"] boolValue] && [decorationSettings[@"albumSyncPlayback"] boolValue]);
                ICSettings = [nativeSettings copy];
                ICAsset = asset;
                if (![ICSettings[@"enabled"] boolValue]) ICInvalidatePlayback(@"disabled");
                ICExpireNativeCache();
                ICInstallHook();
                ICScanExistingHosts();
                ICPollPlayback(YES);
                ICRefresh();
            });
        }
    });
}
static void ICStart(void) {
    ICHosts = [NSHashTable weakObjectsHashTable];
    ICObservers = [NSMutableArray array];
    ICSettings = @{};
    ICStoreQueue = dispatch_queue_create("com.jsxl.islandcanvas.runtime.store", DISPATCH_QUEUE_SERIAL);
    uint32_t lockResult = notify_register_dispatch("com.apple.springboard.lockstate",
        &ICLockToken, dispatch_get_main_queue(), ^(__unused int token) {
            ICUpdateLockState();
            ICRefresh(); /* Restore and stop decoders in this notification turn. */
        });
    if (lockResult != NOTIFY_STATUS_OK) ICLockToken = -1;
    ICUpdateLockState();
    ICLoadMediaRemote();
    uint32_t result = notify_register_dispatch(ICSettingsNotification.UTF8String,
        &ICNotifyToken, dispatch_get_main_queue(), ^(__unused int token) { ICReloadSettings(); });
    if (result != NOTIFY_STATUS_OK) ICNotifyToken = -1;
    static int decorationToken = -1;
    uint32_t decorationResult = notify_register_dispatch(ICDecorationsChangedNotification.UTF8String,
        &decorationToken, dispatch_get_main_queue(), ^(__unused int token) { ICReloadSettings(); });
    if (decorationResult != NOTIFY_STATUS_OK) decorationToken = -1;
    /* SpringBoard can be inactive/background while displaying system UI over
     * another app. Do not gate its overlays on applicationState == Active.
     * ICMediaView owns decoder/application lifecycle pausing; we re-evaluate
     * geometry, playback and scene ownership at every lifecycle transition. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray<NSNotificationName> *events = @[
        UIApplicationDidFinishLaunchingNotification, UIApplicationDidBecomeActiveNotification,
        UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification,
        UIApplicationWillEnterForegroundNotification, UIApplicationDidChangeStatusBarFrameNotification,
        UIWindowDidBecomeVisibleNotification, UIWindowDidBecomeHiddenNotification,
        UISceneDidActivateNotification, UISceneWillDeactivateNotification,
        UISceneDidEnterBackgroundNotification, UISceneWillEnterForegroundNotification,
        UISceneDidDisconnectNotification, UIScreenModeDidChangeNotification,
        UIApplicationDidReceiveMemoryWarningNotification,
        AVAudioSessionInterruptionNotification, AVAudioSessionRouteChangeNotification
    ];
#pragma clang diagnostic pop
    for (NSNotificationName name in events) {
        id token = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                if (ICExitHeld &&
                    ([note.name isEqualToString:UIApplicationWillResignActiveNotification] ||
                     [note.name isEqualToString:UIApplicationDidEnterBackgroundNotification] ||
                     [note.name isEqualToString:UISceneWillDeactivateNotification] ||
                     [note.name isEqualToString:UISceneDidEnterBackgroundNotification]))
                    ICReleaseExit();
                ICUpdateLockState();
                if ([note.name isEqualToString:UIApplicationDidReceiveMemoryWarningNotification]) {
                    ICPurgeNativeCache();
                    return;
                }
                if ([note.name isEqualToString:AVAudioSessionInterruptionNotification] ||
                    [note.name isEqualToString:AVAudioSessionRouteChangeNotification]) {
                    ICLastPlaybackEvent = [note.name isEqualToString:AVAudioSessionInterruptionNotification] ?
                        @"audio-interruption" : @"audio-route";
                    ICInvalidatePlayback(ICLastPlaybackEvent);
                }
                ICInstallHook();
                ICPollPlayback(YES);
                ICRefresh();
            }];
        [ICObservers addObject:token];
    }
    ICInstallHook();
    ICReloadSettings();
    for (NSNumber *seconds in @[@1, @3, @10]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds.doubleValue * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ ICInstallHook(); ICScanExistingHosts(); ICQueueRefresh(); });
    }
    ICHeartbeat = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *timer) {
        static NSUInteger tick;
        ICUpdateLockState(); /* Also repairs a missed Darwin lock notification. */
        ICExpireNativeCache(); /* TTL/weak-host cleanup also runs when disabled. */
        ICInstallHook(); /* Retries when a private framework is loaded late. */
        if ([ICSettings[@"enabled"] boolValue]) {
            if ((++tick % 4) == 0) ICScanExistingHosts();
            ICPollPlayback(NO);
            ICQueueRefresh(); /* Detect detachment, alert, rotation, stale MR. */
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:ICHeartbeat forMode:NSRunLoopCommonModes];
}
__attribute__((constructor)) static void ICInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        NSString *process = NSProcessInfo.processInfo.processName;
        if (![bundle isEqualToString:@"com.apple.springboard"] &&
            ![process isEqualToString:@"SpringBoard"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{ ICStart(); });
    }
}
#endif
