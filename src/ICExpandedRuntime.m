/* SPDX-License-Identifier: MIT
 * Independently authored expanded music-island integration.
 * This component runs only in MediaRemoteUI. It never widens SAUI compact
 * matching, hides a whole remote canvas, or alters artwork/transport controls.
 */
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <notify.h>
#import <dlfcn.h>
#import <math.h>
#import <sys/stat.h>
#import "../Shared/ICShared.h"
#import "../Shared/ICDeviceSupport.h"
#import "ICExpandedBridge.h"
#import "ICExpandedGeometry.h"
#import "ICExpandedAlbumLink.h"
#import "../Shared/ICExpandedDiagnostics.h"
#import "../Shared/ICWaveformDiagnostics.h"
#import "ICExpandedCapabilities.h"
#import "ICEmptyContainer.h"
#import "ICBeta19Dismissal.h"

static Class ICXRootClass, ICXWaveClass, ICXControllerClass;
static IMP ICXOriginalRootLayout, ICXOriginalRootMove, ICXOriginalWaveLayout;
static NSDictionary *ICXSettings, *ICXAsset;
static NSString *ICXRevision, *ICXRequestedID;
static NSTimeInterval ICXPublishedAt;
static dispatch_queue_t ICXStoreQueue;
static NSHashTable *ICXStates;
static NSMutableArray *ICXObservers;
static int ICXLockToken = -1;
static BOOL ICXLocked = YES, ICXRefreshing, ICXQueued, ICXLoading, ICXAwaitingBridge;
/* A settings event permanently ends bootstrap permission for this process. */
static BOOL ICXBridgeAckRequired, ICXRequestPersisted, ICXRequestNotified, ICXStoreReady;
static NSString *ICXBridgeReadState = @"not-read", *ICXRequestStage = @"not-attempted";
static NSString *ICXRequestRootStage = @"not-attempted", *ICXRequestRootError = @"none";
static NSString *ICXReadStage = @"not-read", *ICXReadRootStage = @"not-attempted", *ICXReadRootError = @"none";
static NSUInteger ICXReadGeneration, ICXLayoutDepth, ICXLayoutEpoch;
static CFTimeInterval ICXRetryAfter, ICXLastBridgeRequest;
static NSString *ICXReason = @"startup", *ICXMatchReason = @"no-expanded-host";
static void ICXRefresh(void);
static void ICXQueueRefresh(void);
static void ICXPoll(BOOL force);
static void ICXReadStore(void);
static void ICXScan(void);
static BOOL ICXBridgeFresh(void) {
    NSTimeInterval age = NSDate.date.timeIntervalSince1970 - ICXPublishedAt;
    return !ICXAwaitingBridge && ICXPublishedAt > 0 && isfinite(age) && age >= 0 && age <= 6;
}
static BOOL ICXFinite(CGRect r) {
    return isfinite(r.origin.x) && isfinite(r.origin.y) &&
        isfinite(r.size.width) && isfinite(r.size.height) && r.size.width > 0 && r.size.height > 0;
}
static BOOL ICXObjectGetter(id object, NSString *name, id *output) {
    SEL selector = NSSelectorFromString(name);
    Method method = object ? class_getInstanceMethod(object_getClass(object), selector) : NULL;
    const char *encoding = method ? method_getTypeEncoding(method) : NULL;
    if (!encoding || encoding[0] != '@' || method_getNumberOfArguments(method) != 2) return NO;
    id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
    if (output) *output = value;
    return YES;
}

static BOOL ICXBooleanGetter(id object, NSString *name, BOOL *output) {
    SEL selector = NSSelectorFromString(name);
    Method method = object ? class_getInstanceMethod(object_getClass(object),selector) : NULL;
    const char *encoding = method ? method_getTypeEncoding(method) : NULL;
    if (!encoding || (encoding[0] != 'B' && encoding[0] != 'c') || method_getNumberOfArguments(method) != 2) return NO;
    if (output) *output = ((BOOL (*)(id,SEL))objc_msgSend)(object,selector);
    return YES;
}

/* A remote system scene need not make the process's UIApplication active.
 * Only this expanded-only subclass bypasses that one application-state check;
 * owner geometry, lock, bridge lease and fresh audio still gate every display.
 * Ordinary Settings previews and compact ICMediaView behavior are unchanged. */
@interface ICExpandedMediaView : ICMediaView @end
@implementation ICExpandedMediaView
- (BOOL)shouldPlay {
    if (!self.isActive || !self.window || CGRectIsEmpty(self.bounds)) return NO;
    for (UIView *v = self; v; v = v.superview) if (v.hidden || v.alpha <= .001) return NO;
    return YES;
}
@end

@interface ICExpandedState : NSObject
@property(nonatomic, weak) UIView *root;
@property(nonatomic, weak) UIView *wave;
@property(nonatomic, strong) ICExpandedMediaView *media;
@property(nonatomic, copy) NSDictionary *loadedAsset;
@property(nonatomic, strong) CALayer *originalLayer;
@property(nonatomic) BOOL originalHidden;
@property(nonatomic, weak) UIView *exitRootParent;
@property(nonatomic, weak) CALayer *exitParent;
@property(nonatomic, weak) UIWindow *exitWindow;
@property(nonatomic) BOOL exitHeld;
- (void)restoreLayer;
- (void)releaseExitLayer;
- (BOOL)exitOwnershipValid;
- (void)clear;
@end
@implementation ICExpandedState
- (BOOL)exitOwnershipValid {
    CALayer *layer = self.originalLayer;
    return self.exitHeld && layer && !self.originalHidden && layer.hidden &&
        self.exitParent && self.exitRootParent && self.exitWindow && self.wave.layer == layer &&
        layer.superlayer == self.exitParent && self.root && self.root.window == self.exitWindow &&
        self.root.superview == self.exitRootParent;
}
- (void)releaseExitLayer {
    CALayer *layer = self.originalLayer;
    BOOL owned = [self exitOwnershipValid];
    if (owned) layer.hidden = self.originalHidden;
    self.exitHeld = NO; self.exitRootParent = nil; self.exitParent = nil; self.exitWindow = nil;
    self.originalLayer = nil;
}
- (void)restoreLayer {
    self.media.contentVisible = NO;
    /* During a verified dismissal lease, clearing plugin content must not
     * expose native waveform artwork. Reparent/host changes revoke first and
     * never write to the reused layer. */
    if (self.exitHeld && [self exitOwnershipValid]) return;
    if (self.exitHeld) { [self releaseExitLayer]; return; }
    CALayer *layer = self.originalLayer;
    if (layer) layer.hidden = self.originalHidden;
    self.originalLayer = nil;
}
- (void)clear {
    [self restoreLayer];
    self.media.active = NO;
    self.media.hidden = YES;
    [self.media removeFromSuperview];
    BOOL loaded = self.loadedAsset != nil;
    self.loadedAsset = nil;
    if (loaded) [self.media loadAsset:nil];
    if (!self.exitHeld) self.wave = nil;
}
- (void)dealloc {
    ICMediaView *media = _media;
    CALayer *layer = _originalLayer;
    BOOL hidden = _originalHidden;
    dispatch_block_t cleanup = ^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        @try {
            media.contentReadyChanged = nil;
            media.contentVisible = NO; media.active = NO; media.hidden = YES;
            [media removeFromSuperview]; [media loadAsset:nil];
        } @finally {
            if (layer) layer.hidden = hidden;
            [CATransaction commit];
        }
    };
    if (NSThread.isMainThread) cleanup(); else dispatch_async(dispatch_get_main_queue(), cleanup);
}
@end
static char ICXStateKey;
static __weak ICExpandedState *ICXChosen, *ICXContinuity;
static __weak UIWindow *ICXContinuityWindow;
static ICExpandedState *ICXExitHeldState;
static ICBeta19ExitLease ICXExitLease;
static void ICXReleaseExit(void) {
    ICExpandedState *state = ICXExitHeldState;
    if (state) [state releaseExitLayer];
    ICXExitHeldState = nil;
    ICBeta19ExitRelease(&ICXExitLease);
}
static void ICXCheckExitOwnership(void) {
    if (ICXExitHeldState && ![ICXExitHeldState exitOwnershipValid]) ICXReleaseExit();
}
static void ICXHoldExit(int signal) {
    ICExpandedState *state = ICXChosen;
    if (ICXExitHeldState) { ICXCheckExitOwnership(); return; }
    CALayer *layer = state.originalLayer;
    if (!state || !state.media.contentVisible || !layer || state.originalHidden ||
        !layer.hidden || layer.superlayer == nil || layer != state.wave.layer ||
        !state.root.window || state.root.superview == nil) return;
    state.exitHeld = YES; state.exitRootParent = state.root.superview;
    state.exitParent = layer.superlayer; state.exitWindow = state.root.window;
    CFTimeInterval now = CACurrentMediaTime();
    if (!ICBeta19ExitStart(&ICXExitLease, (__bridge const void *)state,
            (__bridge const void *)state.exitParent, (__bridge const void *)layer,
            now, signal, NO)) { state.exitHeld = NO; return; }
    ICXExitHeldState = state;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ICBeta19ExitDuration(signal, NO) * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (ICXExitHeldState == state && ICBeta19ExitExpired(&ICXExitLease, CACurrentMediaTime())) {
                ICXReleaseExit(); ICXRefresh();
            }
        });
}

#pragma mark - Independent, fresh audio authorization

typedef void (*ICXInfoFunction)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*ICXPlayingFunction)(dispatch_queue_t, void (^)(Boolean));
typedef void (*ICXRegisterFunction)(dispatch_queue_t);
static void *ICXMR;
static ICXInfoFunction ICXGetInfo;
static ICXPlayingFunction ICXGetPlaying;
static NSDictionary *ICXInfo;
static BOOL ICXPlaying, ICXPlayingKnown, ICXFollowup, ICXDeferredPoll;
static CFTimeInterval ICXSampleTime, ICXLastQuery, ICXDeadline;
static NSUInteger ICXHardEpoch, ICXMetadataRevision, ICXDeadlineToken;
@interface ICExpandedProbe : NSObject
@property(nonatomic, copy) NSDictionary *info;
@property(nonatomic) BOOL infoDone, playingDone, playing, revoked;
@property(nonatomic) NSUInteger epoch, revision;
@property(nonatomic) CFTimeInterval startedAt;
@end
@implementation ICExpandedProbe @end
static ICExpandedProbe *ICXProbe;
static NSString *ICXMRKey(const char *symbol) {
    CFStringRef *key = ICXMR ? dlsym(ICXMR, symbol) : NULL;
    return key && *key && CFGetTypeID(*key) == CFStringGetTypeID() ?
        (__bridge NSString *)*key : [NSString stringWithUTF8String:symbol];
}
static id ICXValue(NSDictionary *info, const char *symbol) { return info[ICXMRKey(symbol)]; }
static BOOL ICXText(id value) {
    return [value isKindOfClass:NSString.class] &&
        [[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length] > 0;
}
static BOOL ICXNegativeInfo(NSDictionary *info) {
    if (!info.count) return YES;
    id type = ICXValue(info, "kMRMediaRemoteNowPlayingInfoMediaType");
    if (([type isKindOfClass:NSNumber.class] && [type integerValue] == 2) ||
        ([type isKindOfClass:NSString.class] && [[type lowercaseString] containsString:@"video"])) return YES;
    BOOL audio = [type isKindOfClass:NSNumber.class] && [type integerValue] == 1;
    if (!ICXText(ICXValue(info, "kMRMediaRemoteNowPlayingInfoTitle")) ||
        !(audio || ICXText(ICXValue(info, "kMRMediaRemoteNowPlayingInfoArtist")) ||
          ICXText(ICXValue(info, "kMRMediaRemoteNowPlayingInfoAlbum")))) return YES;
    id rate = ICXValue(info, "kMRMediaRemoteNowPlayingInfoPlaybackRate");
    if ([rate isKindOfClass:NSNumber.class]) {
        double n = [rate doubleValue];
        if (!isfinite(n) || n < 0 || (n == 0 && ![ICXSettings[@"showWhenPaused"] boolValue])) return YES;
    }
    return NO;
}
static BOOL ICXPlaybackAllowed(void) {
    CFTimeInterval now = CACurrentMediaTime();
    if (ICXLocked || !ICXGetInfo || !ICXBridgeFresh() || !ICXInfo.count ||
        now - ICXSampleTime > 7 || (ICXDeadline > 0 && now >= ICXDeadline) || ICXNegativeInfo(ICXInfo)) return NO;
    BOOL keep = [ICXSettings[@"showWhenPaused"] boolValue];
    id rate = ICXValue(ICXInfo, "kMRMediaRemoteNowPlayingInfoPlaybackRate");
    if ([rate isKindOfClass:NSNumber.class])
        return ([rate doubleValue] == 0 || (ICXPlayingKnown && !ICXPlaying)) ? keep : YES;
    return ICXPlayingKnown && (ICXPlaying || keep);
}
static void ICXInvalidateState(void) {
    ++ICXHardEpoch; ++ICXDeadlineToken;
    ICXInfo = nil; ICXSampleTime = ICXDeadline = 0;
    ICXPlayingKnown = ICXPlaying = NO;
    ICXProbe = nil; ICXFollowup = NO;
    ICXContinuity = nil; ICXContinuityWindow = nil;
}
static void ICXInvalidate(void) {
    ICXReleaseExit(); ICXInvalidateState();
}
static void ICXInvalidateForExit(int signal) {
    ICXHoldExit(signal); ICXInvalidateState();
}
static void ICXComplete(ICExpandedProbe *probe, BOOL timeout) {
    if (ICXProbe != probe || probe.epoch != ICXHardEpoch) return;
    if (!timeout && !(probe.infoDone && probe.playingDone)) return;
    BOOL followup = ICXFollowup;
    ICXFollowup = NO; ICXProbe = nil;
    if (timeout) { ICXInvalidate(); ICXReason = @"probe-timeout"; }
    else if (probe.revision != ICXMetadataRevision) { ICXPoll(YES); return; }
    else {
        ICXInfo = probe.info; ICXPlaying = probe.playing; ICXPlayingKnown = ICXGetPlaying != NULL;
        ICXSampleTime = probe.startedAt; ICXDeadline = 0;
        ICXContinuity = nil; ICXContinuityWindow = nil; ++ICXDeadlineToken;
    }
    ICXRefresh();
    if (followup) ICXPoll(YES);
}
static void ICXRejectPartial(ICExpandedProbe *probe) {
    if (ICXProbe != probe || probe.epoch != ICXHardEpoch || probe.revision != ICXMetadataRevision || probe.revoked) return;
    if (!(probe.infoDone && ICXNegativeInfo(probe.info)) &&
        !(probe.playingDone && ICXGetPlaying && !probe.playing && ![ICXSettings[@"showWhenPaused"] boolValue])) return;
    probe.revoked = YES;
    ICXInfo = nil; ICXSampleTime = ICXDeadline = 0; ICXPlayingKnown = NO;
    ++ICXDeadlineToken; ICXContinuity = nil; ICXContinuityWindow = nil;
    ICXReason = @"negative-playback"; ICXRefresh();
}
static void ICXPoll(BOOL force) {
    if (!ICXGetInfo || ICXLocked || !ICXBridgeFresh() || ![ICXSettings[@"enabled"] boolValue] || !ICXAsset) return;
    if (ICXProbe) { if (force) ICXFollowup = YES; return; }
    CFTimeInterval now = CACurrentMediaTime();
    if (now - ICXLastQuery < (force ? .25 : 1.5)) {
        if (force && !ICXDeferredPoll) {
            ICXDeferredPoll = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(.26*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ICXDeferredPoll = NO; ICXPoll(YES);
            });
        }
        return;
    }
    ICXLastQuery = now; ICXFollowup = NO;
    ICExpandedProbe *probe = [ICExpandedProbe new];
    probe.epoch = ICXHardEpoch; probe.revision = ICXMetadataRevision; probe.startedAt = now;
    probe.playingDone = ICXGetPlaying == NULL;
    ICXProbe = probe;
    ICXGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef info) {
        id object = (__bridge id)info;
        NSDictionary *copy = [object isKindOfClass:NSDictionary.class] ? [object copy] : nil;
        dispatch_block_t commit = ^{
            if (ICXProbe != probe) return;
            probe.info = copy; probe.infoDone = YES;
            ICXRejectPartial(probe); ICXComplete(probe, NO);
        };
        if (NSThread.isMainThread) commit(); else dispatch_async(dispatch_get_main_queue(),commit);
    });
    if (ICXGetPlaying) ICXGetPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
        dispatch_block_t commit = ^{
            if (ICXProbe != probe) return;
            probe.playing = playing; probe.playingDone = YES;
            ICXRejectPartial(probe); ICXComplete(probe, NO);
        };
        if (NSThread.isMainThread) commit(); else dispatch_async(dispatch_get_main_queue(),commit);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC), dispatch_get_main_queue(), ^{ ICXComplete(probe, YES); });
}
static void ICXDeadlineCheck(NSUInteger token) {
    if (token != ICXDeadlineToken || ICXDeadline == 0) return;
    CFTimeInterval left = ICXDeadline-CACurrentMediaTime();
    if (left > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ ICXDeadlineCheck(token); });
    } else { ICXReason = @"metadata-validation-expired"; ICXRefresh(); }
}
static void ICXSoftEvent(void) {
    ++ICXMetadataRevision;
    if (ICXPlaybackAllowed() && ICXDeadline == 0) {
        ICExpandedState *state = ICXChosen;
        ICXContinuity = state.media.contentVisible && state.originalLayer && state.media.readyToPresent ? state : nil;
        ICXContinuityWindow = ICXContinuity.root.window;
        ICXDeadline = fmin(CACurrentMediaTime()+.75, ICXSampleTime+7);
        ICXDeadlineCheck(++ICXDeadlineToken);
    }
    ICXPoll(YES); ICXQueueRefresh();
}
static void ICXUpdateLock(void) {
    uint64_t value = 1;
    BOOL locked = ICXLockToken < 0 || notify_get_state(ICXLockToken, &value) != NOTIFY_STATUS_OK || value != 0;
    if (locked != ICXLocked) { ICXLocked = locked; ICXInvalidate(); }
}
static void ICXMediaRemoteStart(void) {
    ICXMR = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY|RTLD_LOCAL);
    if (!ICXMR) return;
    ICXGetInfo = (ICXInfoFunction)dlsym(ICXMR, "MRMediaRemoteGetNowPlayingInfo");
    ICXGetPlaying = (ICXPlayingFunction)dlsym(ICXMR, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    ICXRegisterFunction subscribe = (ICXRegisterFunction)dlsym(ICXMR, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (subscribe) subscribe(dispatch_get_main_queue());
    const char *names[] = {"kMRMediaRemoteNowPlayingInfoDidChangeNotification", "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationDidChangeNotification"};
    for (NSUInteger i = 0; i < 3; ++i) {
        NSUInteger kind = i;
        id token = [NSNotificationCenter.defaultCenter addObserverForName:ICXMRKey(names[i]) object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                if (kind == 0) { ICXSoftEvent(); return; }
                id value = note.userInfo[ICXMRKey("kMRMediaRemoteNowPlayingApplicationIsPlayingUserInfoKey")];
                if (kind == 1 && [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) &&
                    [value doubleValue] > 0 && ICXPlaybackAllowed()) { ICXSoftEvent(); return; }
                ICXInvalidateForExit(kind == 2 ? ICBeta19ExitClose : ICBeta19ExitStop);
                ICXRefresh(); ICXPoll(YES);
            }];
        [ICXObservers addObject:token];
    }
}

#pragma mark - Exact music-activity root and waveform, never a remote canvas

static BOOL ICXVisibleHierarchy(UIView *view) {
    UIWindow *window = view.window;
    if (!window || window.screen != UIScreen.mainScreen) return NO;
    CGFloat alpha = 1;
    for (NSUInteger n = 0; view && n < 32; ++n, view = view.superview) {
        if (view.hidden) return NO;
        alpha *= view.alpha;
        if (!isfinite(alpha) || alpha <= .02) return NO;
        if (view == window) return YES;
    }
    return NO;
}
static UIView *ICXRootFor(UIView *view) {
    for (NSUInteger n = 0; view && n < 16; ++n, view = view.superview) {
        if ([view isKindOfClass:UIWindow.class]) break;
        if (ICXRootClass && [view isKindOfClass:ICXRootClass]) return view;
    }
    return nil;
}
/* Last failure from THIS refresh only; pure scalars, never a UI owner or gate. */
static ICWaveformSample ICXSubtreeSample;
static NSTimeInterval ICXSubtreeSampleTimestamp;
static void ICXClearSubtreeSample(void) {
    ICXSubtreeSample = (ICWaveformSample){0}; ICXSubtreeSampleTimestamp = 0;
}
static BOOL ICXOnlyWaveformSubtree(UIView *wave, ICWaveformSample *sample) {
    *sample = (ICWaveformSample){0};
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:wave];
    NSUInteger count = 0;
    while (views.count && count++ < 64) {
        UIView *v = views.lastObject; [views removeLastObject];
        sample->views = (uint8_t)count;
        if ([v isKindOfClass:UIControl.class]) { sample->result = ICWViewControl; return NO; }
        [views addObjectsFromArray:v.subviews];
    }
    if (views.count) { sample->result = ICWViewBudget; return NO; }
    NSMutableArray<NSArray *> *layers = [NSMutableArray arrayWithObject:@[wave.layer, @0]];
    count = 0;
    while (layers.count && count++ < 96) {
        NSArray *entry = layers.lastObject; [layers removeLastObject];
        CALayer *layer = entry[0]; NSUInteger depth = [entry[1] unsignedIntegerValue];
        sample->layers = (uint8_t)count; sample->depth = (uint8_t)MIN(depth,(NSUInteger)8);
        sample->flags = 0; sample->containerChecked = 0; sample->containerPassed = 0;
        if (layer != wave.layer && (layer.hidden || layer.opacity <= .02)) continue;
        NSArray *children = layer.sublayers.copy ?: @[];
        CGRect local = [layer convertRect:layer.bounds toLayer:wave.layer];
        BOOL finite = isfinite(local.origin.x) && isfinite(local.origin.y) &&
            isfinite(local.size.width) && isfinite(local.size.height);
        BOOL positive = local.size.width > 0 && local.size.height > 0;
        sample->flags = (finite ? ICWLocalFinite : 0) | (positive ? ICWLocalPositive : 0) |
            (children.count ? ICWChildren : 0);
        /* Inherited empty-LEAF exception: unchanged getter short circuit.
         * Empty intermediate containers require the separate strict policy. */
        if (!ICXFinite(local)) {
            BOOL empty = CGRectIsEmpty(layer.bounds);
            sample->flags |= ICWBoundsRead | (empty ? ICWBoundsEmpty : 0);
            if (empty && !children.count) {
                BOOL contents = layer.contents != nil;
                sample->flags |= ICWContentsRead | (contents ? ICWContents : 0);
                if (!contents) continue;
            }
        }
        BOOL emptyContainer = NO;
        if (finite && !positive && layer != wave.layer && children.count) {
            ICEMasks masks = {0};
            emptyContainer = ICEEmptyContainer(layer,local,children,&masks);
            sample->containerChecked = masks.checked; sample->containerPassed = masks.passed;
        }
        if (!ICXFinite(local) && !emptyContainer) {
            sample->result = finite ? ICWLayerNonpositive : ICWLayerNonfinite; return NO;
        }
        CGRect allowed = CGRectInset(wave.bounds,-.5,-.5);
        if (!emptyContainer && !CGRectContainsRect(allowed,local)) {
            if (CGRectGetMinX(local) < CGRectGetMinX(allowed)) sample->flags |= ICWOutsideMinX;
            if (CGRectGetMaxX(local) > CGRectGetMaxX(allowed)) sample->flags |= ICWOutsideMaxX;
            if (CGRectGetMinY(local) < CGRectGetMinY(allowed)) sample->flags |= ICWOutsideMinY;
            if (CGRectGetMaxY(local) > CGRectGetMaxY(allowed)) sample->flags |= ICWOutsideMaxY;
            sample->result = ICWLayerOutside; return NO;
        }
        if (depth >= 8 && children.count) { sample->result = ICWLayerDepth; return NO; }
        for (CALayer *child in children) [layers addObject:@[child,@(depth+1)]];
    }
    sample->result = layers.count ? ICWLayerBudget : ICWPass;
    return layers.count == 0;
}
static UIView *ICXNoWave(NSString *reason) {
    if (![reason hasPrefix:@"expanded-waveform-subtree-"]) {
        ICXSubtreeSample = (ICWaveformSample){0}; ICXSubtreeSampleTimestamp = 0;
    }
    ICXMatchReason = reason; return nil;
}
static UIView *ICXWaveform(UIView *root, ICExpandedState *state) {
    if (!ICXRootClass || !ICXWaveClass || !ICXControllerClass || ![root isKindOfClass:ICXRootClass])
        return ICXNoWave(@"expanded-classes-unavailable");
    if (!ICXFinite(root.bounds) || !ICExpandedBounds(root.bounds.size.width,root.bounds.size.height))
        return ICXNoWave(@"expanded-bounds-rejected");
    if (!ICXVisibleHierarchy(root)) return ICXNoWave(@"expanded-root-not-window-visible");
    id controller = nil;
    if (!ICXObjectGetter(root,@"_viewControllerForAncestor",&controller) || ![controller isKindOfClass:ICXControllerClass] ||
        ![controller isViewLoaded] || [controller view] != root) return ICXNoWave(@"expanded-controller-unverified");
    /* Geometry is only a cap, not expansion evidence. Never guess a private
     * SALayoutMode number; absent semantic getters leave the system untouched. */
    BOOL expanded = NO, onScreen = NO;
    if (!ICXBooleanGetter(controller,@"isExpanded",&expanded) ||
        !ICXBooleanGetter(controller,@"isOnScreen",&onScreen)) return ICXNoWave(@"expanded-semantic-getters-unavailable");
    if (!expanded || !onScreen) return ICXNoWave(@"activity-not-expanded-or-offscreen");
    id target = nil;
    if (!ICXObjectGetter(root,@"waveformView",&target) || ![target isKindOfClass:ICXWaveClass])
        return ICXNoWave(@"expanded-waveform-getter-unavailable");
    id route = nil;
    if (ICXObjectGetter(target,@"remoteRouteSymbol",&route) && ICXText(route)) return ICXNoWave(@"remote-route-symbol-active");
    UIView *wave = target;
    BOOL ownedVisible = state.originalLayer == wave.layer && !state.originalHidden;
    if (wave == root || ![wave isDescendantOfView:root] || wave.window != root.window ||
        (wave.hidden && !ownedVisible) || wave.alpha <= .02 || !ICXFinite(wave.bounds) ||
        !ICXVisibleHierarchy(wave.superview) || (wave.layer.hidden && !ownedVisible))
        return ICXNoWave(@"expanded-waveform-not-visible");
    /* Positive target identity is not permission to hide an unrelated control
     * grafted beneath it on another OS. Do not modify these protected views. */
    for (NSString *name in @[@"headerView",@"timeControlsView",@"transportControlsView",@"artworkViews"]) {
        id item = nil;
        if (!ICXObjectGetter(root,name,&item) || !item) continue;
        NSArray *protected = [item isKindOfClass:NSArray.class] ? item : @[item];
        if (protected.count > 16) return ICXNoWave(@"protected-view-set-incomplete");
        for (id view in protected) if ([view isKindOfClass:UIView.class] &&
            (view == wave || [view isDescendantOfView:wave])) return ICXNoWave(@"protected-view-in-waveform");
    }
    CGRect r = [wave convertRect:wave.bounds toView:root];
    if (!ICExpandedWaveformRect(root.bounds.size.width,root.bounds.size.height,
        r.origin.x-root.bounds.origin.x,r.origin.y-root.bounds.origin.y,r.size.width,r.size.height))
        return ICXNoWave(@"expanded-waveform-rect-rejected");
    ICWaveformSample sample = {0};
    if (!ICXOnlyWaveformSubtree(wave,&sample)) {
        ICXSubtreeSample = sample;
        ICXSubtreeSampleTimestamp = NSDate.date.timeIntervalSince1970;
        const char *reason = ICWHealthReason(sample.result);
        return ICXNoWave(reason ? [NSString stringWithUTF8String:reason] : @"expanded-waveform-subtree-unverified");
    }
    ICXSubtreeSample = (ICWaveformSample){0}; ICXSubtreeSampleTimestamp = 0;
    ICXMatchReason = @"no-expanded-host";
    return wave;
}
static CGRect ICXFrame(UIView *root, UIView *wave) {
    CGRect b = root.bounds, r = [wave convertRect:wave.bounds toView:root];
    CGRect zone = CGRectMake(CGRectGetMidX(b)+2,CGRectGetMinY(b)+2,b.size.width*.5-4,b.size.height-4);
    CGFloat base = fmin([ICXSettings[@"size"] doubleValue],fmin(zone.size.width,zone.size.height));
    CGFloat size = base * ICExpandedAlbumRightScale();
    if (!isfinite(size) || size < 8) return CGRectZero;
    CGFloat x = CGRectGetMidX(r)-size*.5+[ICXSettings[@"offsetX"] doubleValue];
    CGFloat y = CGRectGetMidY(r)-size*.5+[ICXSettings[@"offsetY"] doubleValue];
    x = fmax(CGRectGetMinX(zone),fmin(CGRectGetMaxX(zone)-size,x));
    y = fmax(CGRectGetMinY(zone),fmin(CGRectGetMaxY(zone)-size,y));
    // When enlarged beyond the native slot, keep the artwork centered. Only
    // the noninteractive media view grows; never resize system hit targets.
    if (size > zone.size.width) x = CGRectGetMidX(zone) - size * .5;
    if (size > zone.size.height) y = CGRectGetMidY(zone) - size * .5;
    return CGRectMake(x,y,size,size);
}
static void ICXApply(ICExpandedState *state, UIView *wave, NSUInteger epoch) {
    UIView *root = state.root;
    if (state.originalLayer && state.originalLayer != wave.layer) [state restoreLayer];
    if (!state.media) {
        state.media = [[ICExpandedMediaView alloc] initWithFrame:CGRectZero];
        state.media.contentVisible = NO; state.media.active = NO;
        state.media.userInteractionEnabled = NO; state.media.accessibilityElementsHidden = YES;
        state.media.isAccessibilityElement = NO; state.media.backgroundColor = UIColor.clearColor;
        __weak ICExpandedState *weakState = state;
        __weak ICMediaView *weakMedia = state.media;
        state.media.contentReadyChanged = ^{
            ICExpandedState *owner = weakState;
            if (owner == ICXChosen && owner.media == weakMedia && owner.loadedAsset &&
                weakMedia.isActive && weakMedia.window && !weakMedia.hidden) ICXRefresh();
        };
    }
    if (![state.loadedAsset isEqualToDictionary:ICXAsset]) {
        /* Keep a validated old frame until the current asset has decoded; the
         * current owner's transaction will swap pixels without exposing the
         * native waveform between those two moments. */
        state.loadedAsset = ICXAsset;
        [state.media loadAsset:ICXAsset];
    }
    ICMediaView *media = state.media;
    CGRect frame = ICXFrame(root,wave);
    if (!ICXFinite(frame)) { [state clear]; return; }
    if (!CGRectEqualToRect(media.frame,frame)) media.frame = frame;
    CGFloat radius = fmin(8,frame.size.width*.22), opacity = [ICXSettings[@"opacity"] doubleValue];
    double speed = [ICXSettings[@"speed"] doubleValue], rotation = [ICXSettings[@"rotationDuration"] doubleValue];
    NSInteger fit = [ICXSettings[@"fitMode"] integerValue];
    BOOL rotates = [ICXSettings[@"rotateArtwork"] boolValue];
    if (media.layer.cornerRadius != radius) media.layer.cornerRadius = radius;
    if (media.alpha != opacity) media.alpha = opacity;
    BOOL sync = ICExpandedAlbumSync();
    if (media.synchronizedPlayback != sync) media.synchronizedPlayback = sync;
    if (media.speed != speed) media.speed = speed;
    if (media.fitMode != fit) media.fitMode = fit;
    if (media.rotatesImages != rotates) media.rotatesImages = rotates;
    if (media.rotationDuration != rotation) media.rotationDuration = rotation;
    if (media.superview != root) { [media removeFromSuperview]; [root addSubview:media]; }
    if (media.hidden) media.hidden = NO;
    if (!media.isActive) media.active = YES;
    if (root.subviews.lastObject != media) [root bringSubviewToFront:media];
    state.wave = wave;
    if (epoch != ICXLayoutEpoch || !ICXPlaybackAllowed()) {
        [state clear]; ICXRetryAfter = CACurrentMediaTime()+1; return;
    }
    if (!media.readyToPresent) { [state restoreLayer]; return; }
    if (!state.originalLayer) {
        state.originalLayer = wave.layer;
        state.originalHidden = wave.layer.hidden;
    }
    wave.layer.hidden = YES; /* The getter-proven waveform only, never its parent. */
    if (epoch != ICXLayoutEpoch || !ICXPlaybackAllowed() || !wave.layer.hidden) {
        [state clear]; ICXRetryAfter = CACurrentMediaTime()+1; return;
    }
    media.contentVisible = YES;
}
/* Diagnostic state never participates in display authorization. Each operation
 * retains its own completion timestamp; a heartbeat does not refresh it. */
static int ICXDiagnosticTokens[5] = {-1,-1,-1,-1,-1};
static uint64_t ICXDiagnosticStages[2];
static ICOwnCacheInitStatus ICXOwnInitialization;
static CFTimeInterval ICXOwnRetryAt;
static NSTimer *ICXOwnWaitTimer;
static BOOL ICXPrepared;
static unsigned ICXSlotBits, ICXSlotSelection, ICXSlotRoots;
static uint32_t ICXSlotTimestamp;
static void ICXSetDiagnostic(unsigned kind, uint64_t packet) {
    if (kind < 5 && packet && ICXDiagnosticTokens[kind] >= 0)
        (void)notify_set_state(ICXDiagnosticTokens[kind],packet);
}
static uint32_t ICXDiagnosticTime(void) {
    NSTimeInterval stamp = NSDate.date.timeIntervalSince1970;
    return isfinite(stamp) && stamp > 0 && stamp <= UINT32_MAX ? (uint32_t)stamp : 0;
}
static void ICXSampleStage(unsigned kind) {
    if (kind > 1) return;
    NSString *stage = kind ? ICXReadStage : ICXRequestStage;
    NSString *root = kind ? ICXReadRootStage : ICXRequestRootStage;
    NSString *error = kind ? ICXReadRootError : ICXRequestRootError;
    unsigned flags = (ICXRequestPersisted ? ICDPersisted : 0) | (ICXRequestNotified ? ICDNotified : 0) |
        (ICXBridgeAckRequired ? ICDAckRequired : 0) | (ICXAwaitingBridge ? ICDAwaiting : 0) |
        (ICXBridgeFresh() ? ICDBridgeFresh : 0);
    uint64_t packet = ICDStagePacket(ICXDiagnosticTime(),ICD_BUILD,kind,ICDCode(kind,stage.UTF8String),
        ICDCode(2,root.UTF8String),ICDCode(3,error.UTF8String),flags);
    ICXDiagnosticStages[kind] = packet;
    ICXSetDiagnostic(kind,packet);
}
static void ICXPublishDiagnostics(void) {
    static CFTimeInterval last;
    CFTimeInterval now = CACurrentMediaTime();
    if (now-last < 2) return;
    last = now;
    ICExpandedState *state = ICXChosen;
    unsigned flags = ([ICXSettings[@"enabled"] boolValue] ? ICDEnabled : 0) | (ICXAsset ? ICDAsset : 0) |
        (ICXPlaybackAllowed() ? ICDPlayback : 0) | (ICXLocked ? ICDLocked : 0) |
        (state.media.readyToPresent ? ICDReady : 0) | (state.originalLayer && state.originalLayer.hidden ? ICDHidden : 0) |
        (state.media.contentVisible ? ICDVisible : 0) | (ICXBridgeFresh() ? ICDLease : 0) |
        (ICXOriginalRootLayout ? ICDRootHook : 0) | (ICXOriginalWaveLayout ? ICDWaveHook : 0);
    unsigned reason = ICDCode(4,ICXReason.UTF8String);
    if (reason == 255) reason = ICDCode(4,"unknown");
    uint32_t stamp = ICXDiagnosticTime();
    ICXSetDiagnostic(2,ICDHealthPacket(stamp,ICD_BUILD,reason,(unsigned)ICXStates.allObjects.count,flags));
    NSMutableArray<UIView *> *roots = [NSMutableArray array];
    for (ICExpandedState *candidate in ICXStates.allObjects) if (candidate.root) [roots addObject:candidate.root];
    NSDictionary *capabilities = ICExpandedCapabilities(roots,ICXRootClass,ICXWaveClass,ICXControllerClass);
    ICXSlotBits = [capabilities[@"slotProbeBits"] unsignedIntValue];
    ICXSlotSelection = [capabilities[@"sampleSelection"] unsignedIntValue];
    ICXSlotRoots = [capabilities[@"sampledRootCount"] unsignedIntValue];
    ICXSlotTimestamp = stamp; /* Actual diagnostic sample, not a heartbeat lease. */
    ICXSetDiagnostic(3,ICDCapabilityPacket(stamp,ICD_BUILD,[capabilities[@"capabilityBits"] unsignedIntValue],
        [capabilities[@"observedRootCount"] unsignedIntValue],[capabilities[@"sampleSelection"] unsignedIntValue]));
    ICXSetDiagnostic(0,ICXDiagnosticStages[0]); ICXSetDiagnostic(1,ICXDiagnosticStages[1]);
    /* Republish the ACTUAL attempt timestamp, never the heartbeat timestamp. */
    ICOwnCacheInitStatus own = ICXOwnInitialization;
    ICXSetDiagnostic(4,ICDOwnInitPacket(own.timestamp,ICD_BUILD,own.stage,own.error,own.attempts,own.flags));
}
static void ICXWriteStatus(void) {
    ICXPublishDiagnostics();
    if (!ICXStoreReady) return;
    static CFTimeInterval last;
    static NSDictionary *previous;
    CFTimeInterval now = CACurrentMediaTime();
    ICExpandedState *state = ICXChosen;
    UIView *root = state.root;
    const char *subtreeName = ICWName(ICXSubtreeSample.result);
    if (!subtreeName) subtreeName = "not-sampled";
    NSString *subtreeResult = [NSString stringWithUTF8String:subtreeName];
    NSDictionary *status = @{
        @"version":@IC_BUILD_VERSION, @"diagnosticSchema":@6, @"reason":ICXReason ?: @"unknown",
        @"slotProbeBits":@(ICXSlotBits), @"slotProbeTimestamp":@(ICXSlotTimestamp),
        @"slotProbeSelection":@(ICXSlotSelection), @"slotProbeRoots":@(ICXSlotRoots),
        @"subtreeResult":subtreeResult, @"subtreeSampleTimestamp":@(ICXSubtreeSampleTimestamp),
        @"subtreeViews":@(ICXSubtreeSample.views), @"subtreeLayers":@(ICXSubtreeSample.layers),
        @"subtreeDepth":@(ICXSubtreeSample.depth), @"subtreeFlags":@(ICXSubtreeSample.flags),
        @"subtreeContainerChecked":@(ICXSubtreeSample.containerChecked),
        @"subtreeContainerPassed":@(ICXSubtreeSample.containerPassed),
        @"enabled":@([ICXSettings[@"enabled"] boolValue]), @"assetSelected":@(ICXAsset != nil),
        @"playbackAllowed":@(ICXPlaybackAllowed()), @"locked":@(ICXLocked),
        @"hostCount":@(ICXStates.allObjects.count), @"ready":@(state.media.readyToPresent),
        @"hidden":@(state.originalLayer && state.originalLayer.hidden),
        @"outputVisible":@(state.media.contentVisible), @"bridgeFresh":@(ICXBridgeFresh()),
        @"targetClass":state.wave ? NSStringFromClass(object_getClass(state.wave)) : @"none",
        @"containerBounds":root ? NSStringFromCGRect(root.bounds) : @"none",
        @"rootHook":@(ICXOriginalRootLayout != NULL), @"waveHook":@(ICXOriginalWaveLayout != NULL),
        @"bridgeAwaitingAck":@(ICXAwaitingBridge), @"bridgeAckRequired":@(ICXBridgeAckRequired),
        @"bridgeReadState":ICXBridgeReadState, @"requestStage":ICXRequestStage,
        @"requestPersisted":@(ICXRequestPersisted), @"requestNotified":@(ICXRequestNotified),
        @"requestRootStage":ICXRequestRootStage, @"requestRootError":ICXRequestRootError,
        @"readStage":ICXReadStage, @"readRootStage":ICXReadRootStage, @"readRootError":ICXReadRootError
    };
    NSMutableDictionary *dedupeStatus = [status mutableCopy];
    [dedupeStatus removeObjectForKey:@"subtreeSampleTimestamp"];
    [dedupeStatus removeObjectForKey:@"slotProbeTimestamp"];
    NSDictionary *stableStatus = [dedupeStatus copy];
    if (now-last < 2 || (now-last < 30 && [previous isEqualToDictionary:stableStatus])) return;
    last = now; previous = stableStatus;
    NSMutableDictionary *record = [status mutableCopy]; record[@"timestamp"] = @(NSDate.date.timeIntervalSince1970);
    dispatch_async(ICXStoreQueue, ^{
        (void)ICExpandedWriteRuntimeStatus(record);
    });
}
static void ICXRefresh(void) {
    if (!NSThread.isMainThread) { ICXQueueRefresh(); return; }
    if (ICXRefreshing || ICXLayoutDepth) return;
    ICXRefreshing = YES;
    ICXCheckExitOwnership();
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        BOOL enabled = [ICXSettings[@"enabled"] boolValue] && ICXAsset && !ICXLocked &&
            ICXBridgeFresh() && [ICXSettings[@"opacity"] doubleValue] > 0 && ICXPlaybackAllowed();
        if (ICXExitHeldState && (enabled || ICXLocked || ![ICXSettings[@"enabled"] boolValue] ||
            !ICXBridgeFresh() || !ICXAsset || [ICXSettings[@"opacity"] doubleValue] <= 0)) ICXReleaseExit();
        ICExpandedState *selected = nil; UIView *target = nil;
        NSUInteger epoch = ICXLayoutEpoch;
        ICXMatchReason = @"no-expanded-host";
        ICXClearSubtreeSample();
        if (enabled && CACurrentMediaTime() >= ICXRetryAfter) {
            for (ICExpandedState *state in ICXStates.allObjects) {
                UIView *wave = ICXWaveform(state.root,state);
                if (!wave) continue;
                if (ICXDeadline > 0 && (state != ICXContinuity || wave != state.wave ||
                    state.root.window != ICXContinuityWindow || !state.media.isActive ||
                    !state.media.readyToPresent || ![state.loadedAsset isEqualToDictionary:ICXAsset])) continue;
                if (!selected || state == ICXChosen) { selected = state; target = wave; }
                if (state == ICXChosen) break;
            }
        }
        /* A rejected sibling never describes the selected, accepted owner. */
        if (selected) ICXClearSubtreeSample();
        for (ICExpandedState *state in ICXStates.allObjects) if (state != selected) [state clear];
        ICXChosen = selected;
        if (selected) ICXApply(selected,target,epoch);
        if (!ICXStoreReady) ICXReason = @"own-cache-unavailable";
        else if (!ICXBridgeFresh()) ICXReason = @"bridge-unavailable-or-expired";
        else if (![ICXSettings[@"enabled"] boolValue]) ICXReason = @"expanded-disabled";
        else if (!ICXAsset) ICXReason = @"no-expanded-asset";
        else if (ICXLocked) ICXReason = @"locked";
        else if ([ICXSettings[@"opacity"] doubleValue] <= 0) ICXReason = @"transparent";
        else if (!ICXPlaybackAllowed()) ICXReason = @"playback-unverified";
        else if (!ICXOriginalRootLayout) ICXReason = @"expanded-hook-unavailable";
        else if (CACurrentMediaTime() < ICXRetryAfter) ICXReason = @"expanded-layout-cooldown";
        else if (!selected) ICXReason = ICXMatchReason;
        else ICXReason = selected.media.contentVisible ? @"expanded-ready" : @"expanded-loading";
    } @catch (__unused NSException *exception) {
        ICXClearSubtreeSample();
        for (ICExpandedState *state in ICXStates.allObjects) {
            @try { [state clear]; } @catch (__unused NSException *ignored) { }
        }
        ICXChosen = nil; ICXRetryAfter = CACurrentMediaTime()+1; ICXReason = @"exception-restored";
    } @finally {
        [CATransaction commit]; ICXRefreshing = NO; ICXWriteStatus();
    }
}
static void ICXQueueRefresh(void) {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ ICXQueueRefresh(); }); return; }
    if (ICXQueued) return;
    ICXQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ ICXQueued = NO; ICXRefresh(); });
}

#pragma mark - Bounded lifecycle hooks, isolated from compact integration

static void ICXObserve(UIView *root) {
    if (!root || ![root isKindOfClass:ICXRootClass]) return;
    ICExpandedState *state = objc_getAssociatedObject(root,&ICXStateKey);
    if (!state) {
        state = [ICExpandedState new]; state.root = root;
        objc_setAssociatedObject(root,&ICXStateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [ICXStates addObject:state];
    }
}
typedef struct ICXCall { const void *object; IMP hook; struct ICXCall *previous; } ICXCall;
static __thread ICXCall *ICXStack;
static void ICXLayout(id object, SEL selector, IMP original, IMP hook) {
    const void *identity = (__bridge const void *)object;
    for (ICXCall *entry = ICXStack; entry; entry = entry->previous)
        if (entry->object == identity && entry->hook == hook) return;
    if (!NSThread.isMainThread) {
        if (original && original != hook) ((void (*)(id,SEL))original)(object,selector);
        return;
    }
    ICXCheckExitOwnership();
    ICXCall call = {identity,hook,ICXStack}; ICXStack = &call;
    BOOL outer = ICXLayoutDepth++ == 0;
    BOOL ownsTransaction = outer && !ICXRefreshing, returned = NO;
    if (ownsTransaction) [CATransaction begin];
    ++ICXLayoutEpoch;
    UIView *root = ICXRootFor(object);
    ICExpandedState *state = root ? objc_getAssociatedObject(root,&ICXStateKey) : nil;
    @try {
        /* Clear only this owner's record before system layout. Nested originals
         * cannot refill it while layoutDepth is nonzero. */
        [state restoreLayer];
        if (original && original != hook) ((void (*)(id,SEL))original)(object,selector);
        returned = YES;
    } @finally {
        ICXStack = call.previous; --ICXLayoutDepth;
        @try {
            if (!returned) { ICXClearSubtreeSample(); [state clear]; }
            else {
                UIView *updated = ICXRootFor(object);
                if (updated) ICXObserve(updated);
                if (outer && !ICXRefreshing) ICXRefresh();
            }
        } @catch (__unused NSException *exception) { ICXClearSubtreeSample(); [state clear]; }
        @finally { if (ownsTransaction) [CATransaction commit]; }
    }
}
static void ICXRootLayout(id object, SEL selector) { ICXLayout(object,selector,ICXOriginalRootLayout,(IMP)ICXRootLayout); }
static void ICXRootMove(id object, SEL selector) { ICXLayout(object,selector,ICXOriginalRootMove,(IMP)ICXRootMove); }
static void ICXWaveLayout(id object, SEL selector) { ICXLayout(object,selector,ICXOriginalWaveLayout,(IMP)ICXWaveLayout); }
static BOOL ICXHook(Class cls, SEL selector, IMP replacement, IMP *saved) {
    if (*saved) return YES;
    Method method = cls ? class_getInstanceMethod(cls,selector) : NULL;
    const char *encoding = method ? method_getTypeEncoding(method) : NULL;
    if (!encoding || encoding[0] != 'v' || method_getNumberOfArguments(method) != 2) return NO;
    IMP original = method_getImplementation(method);
    if (original == replacement) return NO;
    if (!class_addMethod(cls,selector,replacement,encoding)) {
        Method own = class_getInstanceMethod(cls,selector);
        if (!own) return NO;
        original = method_setImplementation(own,replacement);
    }
    *saved = original;
    return original != NULL;
}
static void ICXInstall(void) {
    ICXRootClass = NSClassFromString(@"MRUActivityNowPlayingView");
    ICXWaveClass = NSClassFromString(@"MRUWaveformView");
    ICXControllerClass = NSClassFromString(@"MRUActivityNowPlayingViewController");
    if (![ICXRootClass isSubclassOfClass:UIView.class] || ![ICXWaveClass isSubclassOfClass:UIView.class] ||
        ![ICXControllerClass isSubclassOfClass:UIViewController.class]) return;
    BOOL firstRootHook = ICXOriginalRootLayout == NULL;
    ICXHook(ICXRootClass,@selector(layoutSubviews),(IMP)ICXRootLayout,&ICXOriginalRootLayout);
    ICXHook(ICXRootClass,@selector(didMoveToWindow),(IMP)ICXRootMove,&ICXOriginalRootMove);
    ICXHook(ICXWaveClass,@selector(layoutSubviews),(IMP)ICXWaveLayout,&ICXOriginalWaveLayout);
    if (firstRootHook && ICXOriginalRootLayout) ICXScan();
}
static void ICXScan(void) {
    if (!ICXRootClass) return;
    NSUInteger budget = 1200;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
            while (stack.count && budget) {
                --budget; UIView *view = stack.lastObject; [stack removeLastObject];
                if ([view isKindOfClass:ICMediaView.class]) continue;
                if ([view isKindOfClass:ICXRootClass]) ICXObserve(view);
                [stack addObjectsFromArray:view.subviews.copy];
            }
            if (!budget) return;
        }
    }
}
static void ICXRequestStore(BOOL renew) {
    if (!ICXStoreReady) return;
    if (renew || !ICXRequestedID) {
        ++ICXReadGeneration;
        ICXRequestedID = NSUUID.UUID.UUIDString; ICXAwaitingBridge = YES;
        ICXRequestStage = @"pending"; ICXRequestPersisted = NO; ICXRequestNotified = NO;
        ICXRequestRootStage = @"not-attempted"; ICXRequestRootError = @"none";
        ICXReadStage = @"not-read"; ICXReadRootStage = @"not-attempted"; ICXReadRootError = @"none";
        ICXBridgeReadState = @"not-read";
        ICXInvalidate(); ICXPublishedAt = 0;
        ICXSampleStage(0); ICXSampleStage(1); ICXRefresh();
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (!renew && now-ICXLastBridgeRequest < 2) return;
    ICXLastBridgeRequest = now;
    NSString *request = ICXRequestedID;
    dispatch_async(ICXStoreQueue, ^{
        NSDictionary *status = nil;
        (void)ICExpandedRequestMirrorWithStatus(request, &status);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![request isEqualToString:ICXRequestedID]) return;
            ICXRequestStage = status[@"requestStage"] ?: @"no-status";
            ICXRequestRootStage = status[@"requestRootStage"] ?: @"not-attempted";
            ICXRequestRootError = status[@"requestRootError"] ?: @"none";
            ICXRequestPersisted = [status[@"requestPersisted"] boolValue];
            ICXRequestNotified = [status[@"requestNotified"] boolValue];
            ICXSampleStage(0); ICXWriteStatus();
        });
    });
}
static void ICXReadStore(void) {
    if (!ICXStoreReady) return;
    NSUInteger generation = ++ICXReadGeneration;
    if (ICXLoading) return;
    ICXLoading = YES;
    dispatch_async(ICXStoreQueue, ^{
        @autoreleasepool {
            NSDictionary *all = nil, *asset = nil; NSString *revision = nil, *acknowledged = nil; NSTimeInterval stamp = 0;
            NSDictionary *readStatus = nil;
            BOOL valid = ICExpandedReadMirrorWithStatus(&all,&asset,&revision,&stamp,&acknowledged,&readStatus);
            NSDictionary *settings = ICExpandedDisplaySettings(valid ? all : @{});
            dispatch_async(dispatch_get_main_queue(), ^{
                ICXLoading = NO;
                if (generation != ICXReadGeneration) { ICXReadStore(); return; }
                ICXReadStage = readStatus[@"readStage"] ?: @"not-read";
                ICXReadRootStage = readStatus[@"readRootStage"] ?: @"not-attempted";
                ICXReadRootError = readStatus[@"readRootError"] ?: @"none";
                /* Nil acknowledgement is startup bootstrap only. A settings
                 * event permanently requires this process's current request ack.
                 * A present but mismatched ack never qualifies, even at startup.
                 * Reader validation and generation rejection remain mandatory. */
                if (!valid || !ICXRequestedID ||
                    (acknowledged ? ![acknowledged isEqualToString:ICXRequestedID] : ICXBridgeAckRequired)) {
                    ICXBridgeReadState = !valid ? @"read-invalid" :
                        (acknowledged ? @"ack-mismatch" : @"ack-missing");
                    ICXPublishedAt = 0; ICXSampleStage(1); ICXRefresh(); return;
                }
                ICXBridgeReadState = acknowledged ? @"acknowledged" : @"bootstrap";
                BOOL wasAwaiting = ICXAwaitingBridge; ICXAwaitingBridge = NO;
                BOOL sameRevision = ICXRevision == revision || [ICXRevision isEqualToString:revision];
                BOOL sameAsset = ICXAsset == asset || [ICXAsset isEqualToDictionary:asset];
                BOOL changed = !sameRevision || ![ICXSettings isEqualToDictionary:settings] || !sameAsset;
                ICXPublishedAt = valid ? stamp : 0;
                if (changed) {
                    ICXInvalidate();
                    for (ICExpandedState *state in ICXStates.allObjects) [state clear];
                    ICXChosen = nil;
                    ICXRevision = revision; ICXSettings = settings; ICXAsset = valid ? asset : nil;
                    ICExpandedAlbumSpeedChanged();
                }
                ICXSampleStage(1); ICXUpdateLock(); ICXInstall();
                if (changed) ICXScan();
                if (changed || wasAwaiting) ICXPoll(YES);
                ICXRefresh();
            });
        }
    });
}
static void ICXActivateStore(BOOL delayed) {
    /* Exactly once, including recovery after another module established the
     * capability. Waiting may miss settings events: NEVER bootstrap without a
     * fresh request ack on delayed activation. No diagnostic authorizes this. */
    if (ICXStoreReady) return;
    if (delayed) ICXBridgeAckRequired = YES;
    ICXStoreReady = YES;
    [ICXOwnWaitTimer invalidate]; ICXOwnWaitTimer = nil;
    ICXOwnRetryAt = 0;
    if (notify_register_dispatch("com.apple.springboard.lockstate",&ICXLockToken,dispatch_get_main_queue(),^(__unused int token) {
        ICXUpdateLock(); ICXRefresh(); if (!ICXLocked) ICXPoll(YES);
    }) != NOTIFY_STATUS_OK) ICXLockToken = -1;
    ICXUpdateLock(); ICXMediaRemoteStart();
    int bridgeToken = -1, settingsToken = -1;
    notify_register_dispatch(ICExpandedBridgeChangedNotification.UTF8String,&bridgeToken,dispatch_get_main_queue(),^(__unused int token) {
        ICXReadStore();
    });
    notify_register_dispatch(ICSettingsNotification.UTF8String,&settingsToken,dispatch_get_main_queue(),^(__unused int token) {
        /* Revoke before requesting. Only this request's manifest ack may
         * restore eligibility; same-revision compact-only edits also work. */
        ICXBridgeAckRequired = YES;
        ICXRequestStore(YES);
    });
    for (NSNotificationName name in @[AVAudioSessionInterruptionNotification,AVAudioSessionRouteChangeNotification,
        UIApplicationDidReceiveMemoryWarningNotification,UISceneDidDisconnectNotification]) {
        id observer = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            ICXInvalidate(); ICXRefresh(); ICXPoll(YES);
        }];
        [ICXObservers addObject:observer];
    }
    ICXInstall(); ICXScan(); ICXRequestStore(YES); ICXReadStore();
    NSTimer *timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *tick) {
        static NSUInteger count;
        ICXUpdateLock(); ICXInstall();
        if ((++count % 4) == 0 && [ICXSettings[@"enabled"] boolValue]) ICXScan();
        if (ICXAwaitingBridge) ICXRequestStore(NO);
        /* A periodic hint must not supersede an in-flight snapshot. Otherwise
         * any read lasting >= one tick can be discarded forever. Bridge-change
         * callbacks and request renewals still invalidate generations above. */
        if (!ICXLoading) ICXReadStore();
        ICXPoll(NO); ICXQueueRefresh();
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}
static BOOL ICXTryOwnCache(BOOL delayed) {
    BOOL ready = ICUseExpandedRemoteStore(); /* The gated operation, NOT a hint. */
    ICXOwnInitialization = ICExpandedOwnCacheInitializationStatus();
    if (delayed) ICXOwnInitialization.flags |= ICOCDelayedAckRequired;
    ICXOwnRetryAt = ready ? 0 : ICOCRetryDeadline(ICXOwnInitialization.attempts,
        CACurrentMediaTime(),(ICXOwnInitialization.flags & ICOCRetryable) != 0);
    if (ICXOwnRetryAt > 0) ICXOwnInitialization.flags |= ICOCWaiting;
    else if (!ready && (ICXOwnInitialization.flags & ICOCRetryable))
        ICXOwnInitialization.flags |= ICOCExhausted;
    if (ready) ICXActivateStore(delayed);
    return ready;
}
static void ICXStart(void) {
    if (ICXPrepared) return;
    ICXPrepared = YES;
    ICXStates = [NSHashTable weakObjectsHashTable]; ICXObservers = [NSMutableArray array];
    ICXSettings = ICExpandedDisplaySettings(@{});
    ICXStoreQueue = dispatch_queue_create("com.jsxl.islandcanvas.expanded.reader",DISPATCH_QUEUE_SERIAL);
    const char *topics[] = {ICD_REQUEST_TOPIC,ICD_READ_TOPIC,ICD_HEALTH_TOPIC,ICD_CAPABILITY_TOPIC,ICD_OWN_INIT_TOPIC};
    for (unsigned i = 0; i < 5; ++i) {
        if (notify_register_check(topics[i],&ICXDiagnosticTokens[i]) != NOTIFY_STATUS_OK)
            ICXDiagnosticTokens[i] = -1;
    }
    if (ICXTryOwnCache(NO)) return;
    /* Stay entirely diagnostic-only until the SAME checks first succeed.
     * Seven attempts total, monotonic backoff, no creation or weaker fallback. */
    ICXBridgeAckRequired = YES;
    ICXOwnInitialization.flags |= ICOCDelayedAckRequired;
    ICXRequestStage = @"gate"; ICXReason = @"own-cache-unavailable";
    ICXSampleStage(0); ICXSampleStage(1);
    ICXInstall(); ICXScan(); ICXPublishDiagnostics();
    ICXOwnWaitTimer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *tick) {
        if (ICXStoreReady) return;
        if (ICOCRetryDue(ICXOwnInitialization.attempts,ICXOwnRetryAt,CACurrentMediaTime()) &&
            ICXTryOwnCache(YES)) return;
        ICXInstall(); ICXScan(); ICXReason = @"own-cache-unavailable"; ICXPublishDiagnostics();
    }];
    [NSRunLoop.mainRunLoop addTimer:ICXOwnWaitTimer forMode:NSRunLoopCommonModes];
}
__attribute__((constructor)) static void ICExpandedInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier.lowercaseString;
        NSString *process = NSProcessInfo.processInfo.processName;
        if (![bundle isEqualToString:@"com.apple.mediaremoteui"] || ![process isEqualToString:@"MediaRemoteUI"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{ ICXStart(); });
    }
}

void ICExpandedRightStyleChanged(void) {
    if (ICXStoreReady) ICXQueueRefresh();
}
double ICExpandedRightPlaybackSpeed(double fallback) {
    if (!ICXStoreReady || !ICXBridgeFresh() || ![ICXSettings[@"enabled"] boolValue] || !ICXAsset) return fallback;
    double speed = [ICXSettings[@"speed"] doubleValue];
    return isfinite(speed) && speed >= .25 && speed <= 4 ? speed : fallback;
}
