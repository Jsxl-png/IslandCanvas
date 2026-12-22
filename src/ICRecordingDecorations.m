// SPDX-License-Identifier: MIT
// Independent recording-only runtime. All UIKit state belongs to the main queue.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <mach-o/dyld.h>
// Public Substrate ABI; declared directly because the offline vendor archive
// may contain substrate.h as an unexpanded symlink. This is a link dependency,
// not a local implementation or a fallback hook engine.
extern void MSHookMessageEx(Class target, SEL selector, IMP replacement, IMP *original);
#import <notify.h>
#import <unistd.h>
#import <limits.h>
#import <math.h>
#import <string.h>
#import <stdlib.h>
#import "../Shared/ICDecorations.h"
#import "../Shared/ICRecordingRightStore.h"
#import "../Shared/ICShared.h"
#import "../Shared/ICDeviceSupport.h"
#import "../Shared/ICDecorationMedia.h"
#import "../Shared/ICRecordingPlayback.h"
#import "../Shared/ICBuildVersion.h"

// BEGIN PORTABLE RECORDING HELPERS
static int ICRActor(const char *bundle, const char *process, const char *executable,
                    unsigned realUID, unsigned effectiveUID, long majorVersion) {
    return majorVersion >= 16 && realUID == 501 && effectiveUID == 501 &&
        bundle && process && executable && !strcmp(bundle, "com.apple.springboard") &&
        !strcmp(process, "SpringBoard") &&
        !strcmp(executable, "/System/Library/CoreServices/SpringBoard.app/SpringBoard");
}
static int ICRIdentifier(const char *text, int scene) {
    if (!text) return 0;
    if (scene) return !strcmp(text, "systemApertureElementIdentifierScreenRecording");
    const char *needle = "screenreplayrecording";
    for (; *text; ++text) {
        const char *p = text, *q = needle;
        while (*p && *q) {
            unsigned char c = (unsigned char)*p;
            if (c >= 'A' && c <= 'Z') c = (unsigned char)(c + ('a' - 'A'));
            if (c != (unsigned char)*q) break;
            ++p; ++q;
        }
        if (!*q) return 1;
    }
    return 0;
}
static int ICRGate(int enabled, int recordingEnabled, int material, int identity,
                   int foreground, int attached) {
    return enabled && recordingEnabled && material && identity && foreground && attached;
}
static int ICRRoleActive(int scene, int foreground, int visible, int shortcutSession) {
    // An active shortcut recording may keep its own paired scene hosts visible
    // over an app; ordinary recording scenes retain the foreground-only rule.
    return foreground || (visible && (!scene || shortcutSession));
}
static int ICRShortcutMaterialAllowed(int scene, int shortcutSession,
                                     int shortcutSyncMaterial, int revoked) {
    // The shortcut point follows the material already used by other recording
    // points. This switch never grants or revokes either left/right scene.
    (void)shortcutSession;
    return scene || (shortcutSyncMaterial && !revoked);
}
static int ICRAuthorizationAllows(int sourceReadable, int enabled, int recordingEnabled, int hasSelection) {
    return sourceReadable && enabled && recordingEnabled && hasSelection;
}
static int ICRRetryMissing(int loading, int reloadQueued) {
    return !loading && !reloadQueued;
}
static double ICRScale(double value) {
    return isfinite(value) ? fmin(5.0, fmax(0.5, value)) : 1.0;
}
static double ICROffset(double value) {
    return isfinite(value) ? fmin(5.0, fmax(-5.0, value)) : 0.0;
}
static double ICRSideLength(double scale) { return 20.0 * ICRScale(scale); }
// Compact right is the pill's verified minimal binding, but never the same
// UIImageView as leading. Counterclockwise wins if both UI switches are set.
static int ICRCompactRightSlot(int minimalBound, int sameAsLeading) {
    return minimalBound && !sameAsLeading;
}
static int ICRRightDirection(int clockwise, int counterclockwise) {
    return counterclockwise ? -1 : (clockwise ? 1 : 0);
}
// Never recapture our currently-owned transparent image as native content.
static int ICRCaptureImage(int owns, int sameTransparent, int sameSource) {
    return !(owns && sameTransparent) && !sameSource;
}
// Both periodic revalidation and source events revoke pending decode results.
static int ICRAcceptGeneration(unsigned long captured, unsigned long current) {
    return captured == current;
}
static int ICRNeedsRestore(int pending, int sameElement, int sameRole,
                           int sameSnapshot, int foreground) {
    return pending || !sameElement || !sameRole || !sameSnapshot || !foreground;
}
// END PORTABLE RECORDING HELPERS

static BOOL ICRIsActor(void) {
    char executable[PATH_MAX]; uint32_t size = sizeof(executable);
    if (_NSGetExecutablePath(executable, &size)) return NO;
    return ICRActor(NSBundle.mainBundle.bundleIdentifier.UTF8String,
        NSProcessInfo.processInfo.processName.UTF8String, executable, getuid(), geteuid(),
        NSProcessInfo.processInfo.operatingSystemVersion.majorVersion);
}
// A runtime Method must describe exactly self, _cmd and the advertised arguments.
// Do not guess an ABI from respondsToSelector or performSelector.
static BOOL ICRSignature(Method method, char result, char argument) {
    const char *encoding = method ? method_getTypeEncoding(method) : NULL;
    if (!encoding || method_getNumberOfArguments(method) != (argument ? 3u : 2u)) return NO;
    char *r = method_copyReturnType(method);
    BOOL valid = r && ((result == '@' && r[0] == '@' && r[1] != '?') ||
                       (result != '@' && r[0] == result && r[1] == '\0'));
    free(r);
    for (unsigned i = 0; valid && i < (argument ? 3u : 2u); ++i) {
        char *a = method_copyArgumentType(method, i);
        char expected = i == 0 ? '@' : (i == 1 ? ':' : argument);
        valid = a && a[1] == '\0' && (a[0] == expected ||
            (expected == 'B' && a[0] == 'c'));
        free(a);
    }
    return valid;
}
static BOOL ICRMatches(id element, BOOL scene) {
    SEL selector = @selector(elementIdentifier);
    Method m = element ? class_getInstanceMethod(object_getClass(element), selector) : NULL;
    if (!ICRSignature(m, '@', 0)) return NO;
    id identifier = ((id (*)(id, SEL))objc_msgSend)(element, selector);
    if (![identifier isKindOfClass:NSString.class]) return NO;
    const char *text = [identifier UTF8String];
    // NSString may contain embedded NUL; C-prefix equality is not exact identity.
    return text && strlen(text) == [identifier lengthOfBytesUsingEncoding:NSUTF8StringEncoding] &&
        ICRIdentifier(text, scene);
}

typedef NS_ENUM(NSInteger, ICRRole) { ICRShortcut = 1, ICRLeft = 2, ICRRight = 3 };
@class ICRState, ICRRightState, ICRRightSnapshot;
static char ICRStateKey, ICRPortalKey, ICRGeneratedKey, ICRLeadingKey, ICRMinimalKey, ICRRightStateKey;
static NSHashTable<UIView *> *ICRHosts;
static dispatch_queue_t ICRQueue, ICRControlQueue, ICRValidationQueue;
static dispatch_queue_t ICRRightQueue, ICRRightControlQueue, ICRRightValidationQueue;
static BOOL ICRForeground, ICRLoading, ICRReloadQueued;
static BOOL ICRAuthorizationCheckLoading, ICRAuthorizationCheckQueued;
static BOOL ICRShortcutMaterialRevoked;
static NSUInteger ICRGeneration, ICRRightGeneration;
static int ICRNotifyToken = -1, ICRLibraryNotifyToken = -1, ICRRightNotifyToken = -1;
static BOOL ICRValidationLoading;
static BOOL ICRRightAuthorizationLoading, ICRRightAuthorizationQueued, ICRRightLoading, ICRRightReloadQueued;
static BOOL ICRRightValidationLoading;
static BOOL ICRShortcutSceneRefreshQueued;
static BOOL ICRPillLeadingHookInstalled, ICRPillMinimalHookInstalled;
static BOOL ICRPillLoadObserverInstalled, ICRPillRetryQueued;
static BOOL ICRPillUnsupportedSignatureLogged;
static NSUInteger ICRPillHookRetryCount;
static NSMutableArray *ICRObservers;

static BOOL ICRNeedsCompactSpeed(NSDictionary *settings) {
    return [settings[@"recordingSyncCompactPlayback"] boolValue] &&
        [settings[@"albumSyncPlayback"] boolValue];
}
static double ICRPlaybackSpeed(NSDictionary *settings, double compactPlaybackSpeed) {
    return ICRResolvePlaybackSpeed([settings[@"recordingSyncCompactPlayback"] boolValue],
        [settings[@"albumSyncPlayback"] boolValue], [settings[@"recordingPlaybackSpeed"] doubleValue],
        [settings[@"albumPlaybackSpeed"] doubleValue], compactPlaybackSpeed);
}
@interface ICRSnapshot : NSObject
@property(nonatomic, readonly) double playbackSpeed;
@property(nonatomic, readonly, copy) NSDictionary *settings;
@property(nonatomic, readonly, strong) ICDecorationFrames *frames;
@property(nonatomic, readonly, copy) NSData *material;
@property(nonatomic, readonly, strong) ICDecorationAsset *asset;
- (instancetype)initWithSettings:(NSDictionary *)settings asset:(ICDecorationAsset *)asset
                    playbackSpeed:(double)playbackSpeed;
@end
@implementation ICRSnapshot
- (instancetype)initWithSettings:(NSDictionary *)settings asset:(ICDecorationAsset *)asset
                    playbackSpeed:(double)playbackSpeed {
    if ((self = [super init])) {
        // Both island roles consume this one resolved clock. The two independent
        // switches mirror the compact album's actual effective playback source.
        _playbackSpeed = playbackSpeed;
        _settings = [settings copy]; _asset = asset; _frames = asset.frames; _material = asset.material;
    }
    return self;
}
@end
static BOOL ICRVisible(UIView *view);
static BOOL ICRHasVisibleShortcut(void);
static BOOL ICRHasBoundShortcut(void);
static BOOL ICRHasShortcutForHost(UIView *host);
static BOOL ICRStateActive(ICRState *state);
static BOOL ICRCanPreserveTransitionRetry(ICRState *state);
static void ICRCancelTransitionRetry(ICRState *state, NSString *reason);
static void ICRRefreshShortcutScenes(void);
static void ICRVisitShortcutRelated(BOOL restore);
static void ICRAttemptPillHooks(void);
static Class ICRNativeClass(id object);
static void ICRSchedulePointStatus(void);
static ICRSnapshot *ICRCurrent;
@interface ICRRightSnapshot : NSObject
@property(nonatomic, readonly, copy) NSDictionary *rightSettings;
@property(nonatomic, readonly, copy) NSDictionary *recordingSettings;
@property(nonatomic, readonly, copy) NSString *identifier;
@property(nonatomic, readonly, copy) NSData *material;
@property(nonatomic, readonly, strong) ICDecorationAsset *asset;
@property(nonatomic, readonly, strong) ICDecorationFrames *frames;
- (instancetype)initWithRightSettings:(NSDictionary *)rightSettings
                    recordingSettings:(NSDictionary *)recordingSettings
                                 asset:(ICDecorationAsset *)asset;
@end
@implementation ICRRightSnapshot
- (instancetype)initWithRightSettings:(NSDictionary *)rightSettings
                    recordingSettings:(NSDictionary *)recordingSettings
                                 asset:(ICDecorationAsset *)asset {
    if ((self = [super init])) {
        _rightSettings = [rightSettings copy]; _recordingSettings = [recordingSettings copy];
        _asset = asset; _identifier = [asset.identifier copy]; _material = [asset.material copy];
        _frames = asset.frames;
    }
    return self;
}
@end
static ICRRightSnapshot *ICRRightCurrent;
static ICDecorationAsset *ICRRightCachedAsset;
static BOOL ICRVisible(UIView *view);
static void ICRRightReload(void);
static void ICRRightVisit(BOOL restore);
static void ICRRightRefreshElement(id element);
static void ICRRightReconcileHost(UIView *host);
static void ICRRightTransition(ICRRightState *state);
static void ICRRightCancelTransition(ICRRightState *state);
static void ICRRightRetire(UIView *host, id element);
static BOOL ICRRightClaimsHost(UIView *host);
@interface ICRBinding : NSObject
@property(nonatomic, weak) UIView *host;
@property(nonatomic) BOOL handingOver;
@end
@implementation ICRBinding @end
@interface ICRPortal : NSObject
@property(nonatomic, weak) UIView *view;
@property(nonatomic, weak) ICRState *owner;
@property(nonatomic) BOOL savedHidden, ownsHidden, writingHidden;
- (void)restore;
@end
@interface ICRLocalView : ICDecorationImageView
@property(nonatomic, weak) ICRState *owner;
@end
@interface ICRRightLocalView : ICDecorationImageView
@property(nonatomic, weak) ICRRightState *rightOwner;
@end
@interface ICRRightState : NSObject
@property(nonatomic, weak) UIView *host;
@property(nonatomic, weak) id element;
@property(nonatomic, strong) ICRRightLocalView *overlay;
@property(nonatomic, strong) UIImage *savedImage, *transparent;
@property(nonatomic, weak) UIImage *transparentSource;
@property(nonatomic) BOOL ownsImage, hasTransparentSource, writingImage, busy, pendingRestore;
@property(nonatomic) BOOL savedClips, ownsClips, writingClips;
@property(nonatomic) NSUInteger materialGeneration;
@property(nonatomic) NSUInteger transition;
@property(nonatomic) BOOL transitionRetryPending;
@property(nonatomic, weak) id transitionRetryElement;
@property(nonatomic, weak) UIWindow *transitionRetryWindow;
@property(nonatomic, weak) ICRRightSnapshot *transitionRetrySnapshot;
@property(nonatomic) NSUInteger transitionRetryGeneration;
- (void)restore;
- (void)restoreNow;
- (void)reconcile;
- (void)reconcileNow;
@end
@interface ICRState : NSObject
@property(nonatomic, weak) UIView *host;
@property(nonatomic, weak) id element;
@property(nonatomic) ICRRole role;
@property(nonatomic, strong) ICRLocalView *overlay;
@property(nonatomic, strong) ICRPortal *portal;
@property(nonatomic, strong) UIImage *savedImage, *transparent;
@property(nonatomic) BOOL savedClips, savedHidden, ownsClips, ownsImage, busy, mutating;
@property(nonatomic) BOOL writingImage, writingClips, pendingRestore;
@property(nonatomic) BOOL hasTransparentSource;
// Last association is cleanup bookkeeping, never standing authorization.
@property(nonatomic) BOOL shortcutRelated;
@property(nonatomic, weak) UIImage *transparentSource;
@property(nonatomic) UIViewContentMode savedContentMode;
- (void)restore;
- (void)restoreForVisibility;
- (void)reconcile;
- (void)reconcileNow;
- (void)restoreNow;
@property(nonatomic) BOOL retryingTransition;
@property(nonatomic) BOOL transitionRetryPending;
@property(nonatomic, weak) id transitionRetryElement;
@property(nonatomic, weak) UIWindow *transitionRetryWindow;
@property(nonatomic, weak) ICRSnapshot *transitionRetrySnapshot;
@property(nonatomic) NSUInteger transition;
@property(nonatomic) NSUInteger materialGeneration;
@property(nonatomic) NSTimeInterval lastHierarchyVisibleAt;
@property(nonatomic, copy) NSString *lastRetryCancelReason;
@property(nonatomic) NSTimeInterval lastRetryCancelAt;
@end

// The shortcut point must consume the frames actually installed on one of the
// ordinary recording points. ICRCurrent is the fallback for a shortcut that
// appears before either scene getter has produced a host.
static ICDecorationFrames *ICRShortcutMaterialFrames(void) {
    ICDecorationFrames *frames = nil;
    for (UIView *candidate in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(candidate, &ICRStateKey);
        if (!state || (state.role != ICRLeft && state.role != ICRRight) ||
            !state.overlay.frames) continue;
        if (frames && frames != state.overlay.frames) return ICRCurrent.frames;
        frames = state.overlay.frames;
    }
    return frames ?: ICRCurrent.frames;
}
static BOOL ICRVisibilityProbe(UIView *view, NSString **reasonOut,
                                UIView **failureOut, NSUInteger *depthOut) {
    if (reasonOut) *reasonOut = @"unknown";
    if (failureOut) *failureOut = nil;
    if (depthOut) *depthOut = NSNotFound;
    if (!view) {
        if (reasonOut) *reasonOut = @"no-view";
        return NO;
    }
    if (!view.window) {
        if (reasonOut) *reasonOut = @"no-window";
        if (failureOut) *failureOut = view;
        if (depthOut) *depthOut = 0;
        return NO;
    }
    if (!isfinite(view.bounds.origin.x) || !isfinite(view.bounds.origin.y)) {
        if (reasonOut) *reasonOut = @"nonfinite-origin";
        if (failureOut) *failureOut = view;
        if (depthOut) *depthOut = 0;
        return NO;
    }
    if (!isfinite(view.bounds.size.width)) {
        if (reasonOut) *reasonOut = @"nonfinite-width";
        if (failureOut) *failureOut = view;
        if (depthOut) *depthOut = 0;
        return NO;
    }
    if (!isfinite(view.bounds.size.height)) {
        if (reasonOut) *reasonOut = @"nonfinite-height";
        if (failureOut) *failureOut = view;
        if (depthOut) *depthOut = 0;
        return NO;
    }
    if (view.bounds.size.width <= 0) {
        if (reasonOut) *reasonOut = @"zero-width";
        if (failureOut) *failureOut = view;
        if (depthOut) *depthOut = 0;
        return NO;
    }
    if (view.bounds.size.height <= 0) {
        if (reasonOut) *reasonOut = @"zero-height";
        if (failureOut) *failureOut = view;
        if (depthOut) *depthOut = 0;
        return NO;
    }
    NSUInteger depth = 0;
    for (UIView *v = view; v; v = v.superview, ++depth) {
        if (v.hidden) {
            if (reasonOut) *reasonOut = v == view ? @"host-hidden" : @"ancestor-hidden";
            if (failureOut) *failureOut = v;
            if (depthOut) *depthOut = depth;
            return NO;
        }
        if (!isfinite(v.alpha) || v.alpha <= .001) {
            if (reasonOut) *reasonOut = v == view ? @"host-alpha" : @"ancestor-alpha";
            if (failureOut) *failureOut = v;
            if (depthOut) *depthOut = depth;
            return NO;
        }
    }
    if (reasonOut) *reasonOut = @"visible";
    return YES;
}
static void ICRRememberVisibility(ICRState *state, UIView *host) {
    if (state && ICRVisible(host)) state.lastHierarchyVisibleAt = NSDate.date.timeIntervalSince1970;
}
static id ICRPointDiagnosticNumber(CGFloat value) {
    return isfinite(value) ? @(value) : @"nonfinite";
}
static NSString *ICRPointRoleName(ICRRole role) {
    return role == ICRShortcut ? @"shortcut" : (role == ICRLeft ? @"cc-left" : @"cc-right");
}
static NSDictionary *ICRPointStatusSnapshot(void) {
    NSMutableArray *points = [NSMutableArray array];
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (!state) continue;
        BOOL scene = state.role != ICRShortcut;
        NSDictionary *settings = ICRCurrent.settings ?: @{};
        BOOL toggle = [settings[@"recordingShortcutSyncMaterial"] boolValue];
        BOOL allowed = ICRShortcutMaterialAllowed(scene, ICRHasShortcutForHost(host), toggle, ICRShortcutMaterialRevoked);
        BOOL frameMatch = state.overlay.frames && ICRCurrent.frames && state.overlay.frames == ICRCurrent.frames;
        NSString *visibilityReason = nil; UIView *visibilityFailure = nil; NSUInteger visibilityFailureDepth = NSNotFound;
        BOOL visible = ICRVisibilityProbe(host, &visibilityReason, &visibilityFailure, &visibilityFailureDepth);
        NSString *failureClass = visibilityFailure ? (NSStringFromClass(ICRNativeClass(visibilityFailure)) ?: @"unknown") : @"";
        id failureAlpha = visibilityFailure ? ICRPointDiagnosticNumber(visibilityFailure.alpha) : @"none";
        BOOL failureHidden = visibilityFailure ? visibilityFailure.hidden : NO;
        ICRRememberVisibility(state, host);
        [points addObject:@{
            @"role":ICRPointRoleName(state.role),
            @"bound":@(state.element != nil),
            @"identifierMatched":@(state.element && ICRMatches(state.element, scene)),
            @"hostClass":NSStringFromClass(ICRNativeClass(host)) ?: @"unknown",
            @"visible":@(visible), @"visibilityReason":visibilityReason ?: @"unknown",
            @"visibilityFailureClass":failureClass,
            @"visibilityFailureDepth":@(visibilityFailure ? (NSInteger)visibilityFailureDepth : -1),
            @"visibilityFailureAlpha":failureAlpha, @"visibilityFailureHidden":@(failureHidden),
            @"lastHierarchyVisibleAt":@(state.lastHierarchyVisibleAt),
            @"boundsWidth":ICRPointDiagnosticNumber(host.bounds.size.width),
            @"boundsHeight":ICRPointDiagnosticNumber(host.bounds.size.height),
            @"alpha":ICRPointDiagnosticNumber(host.alpha), @"hidden":@(host.hidden),
            @"windowAttached":@(host.window != nil),
            @"overlayAttached":@(state.overlay.superview == host),
            @"overlayActive":@(state.overlay.active),
            @"frameCount":@(state.overlay.frames.images.count),
            @"framesMatchCurrent":@(frameMatch), @"allowed":@(allowed),
            @"active":@(ICRStateActive(state)),
            @"retryPending":@(state.transitionRetryPending), @"transitionTicket":@(state.transition),
            @"lastRetryCancelReason":state.lastRetryCancelReason ?: @"",
            @"lastRetryCancelAt":@(state.lastRetryCancelAt),
            @"shortcutSyncMaterial":@(toggle),
            @"scale":@(scene ? [settings[state.role == ICRLeft ? @"ccLeftScale" : @"ccRightScale"] doubleValue] : [settings[@"shortcutScale"] doubleValue])
        }];
    }
    return @{ @"schema":@1, @"timestamp":@([NSDate date].timeIntervalSince1970),
        @"sampleKind":@"coalesced-state-snapshot", @"foreground":@(ICRForeground),
        @"currentFrameCount":@(ICRCurrent.frames.images.count),
        @"build":@IC_BUILD_VERSION, @"hookLeading":@(ICRPillLeadingHookInstalled),
        @"hookMinimal":@(ICRPillMinimalHookInstalled), @"generation":@(ICRGeneration),
        @"shortcutMaterialRevoked":@(ICRShortcutMaterialRevoked),
        @"selected":@(ICRCurrent.settings[@"recordingSelectedID"] != nil &&
                      [ICRCurrent.settings[@"recordingSelectedID"] length] != 0),
        @"points":points };
}
static void ICRSchedulePointStatus(void) {
    if (!NSThread.isMainThread || !ICRControlQueue) return;
    static BOOL queued;
    if (queued) return;
    queued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        queued = NO;
        NSDictionary *record = ICRPointStatusSnapshot();
        dispatch_async(ICRControlQueue, ^{
            NSString *path = [ICRootDirectory() stringByAppendingPathComponent:@"recording-points-status.plist"];
            NSData *data = [NSPropertyListSerialization dataWithPropertyList:record
                format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
            if (data.length && data.length <= 16384) [data writeToFile:path options:NSDataWritingAtomic error:NULL];
        });
    });
}

@implementation ICRPortal
- (void)restore {
    UIView *v = self.view;
    // Setter observation relinquishes ownership even for identical system writes.
    if (self.ownsHidden && objc_getAssociatedObject(v, &ICRPortalKey) == self && v.hidden) {
        self.ownsHidden = NO; self.writingHidden = YES;
        v.hidden = self.savedHidden;
        self.writingHidden = NO;
    }
    self.ownsHidden = NO;
    if (objc_getAssociatedObject(v, &ICRPortalKey) == self)
        objc_setAssociatedObject(v, &ICRPortalKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    self.owner = nil;
}
@end
@implementation ICRLocalView
// A visible, identified SpringBoard accessory can outlive an application
// resign-active notification. The state, not UIApplication, owns its lifetime.
- (BOOL)canAnimate {
    if (!self.active || !self.frames.images.count || !self.window || self.superview != self.owner.host) return NO;
    UIView *v = self;
    for (unsigned n = 0; v && n < 32; ++n, v = v.superview) {
        if (v.hidden || !isfinite(v.alpha) || v.alpha <= .001) return NO;
        if (v == self.window) return YES;
    }
    return NO;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    // Local media stopping is NOT native restoration. Revoke the host lease too.
    if (!self.window) [self.owner restore]; else [self.owner reconcile];
}
- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    if (self.superview != self.owner.host) [self.owner restore];
}
@end

// Per-instance observer subclasses, never a UIView/UIImageView global hook.
// We never swap an isa back over a KVO/other observer installed later.
static Class ICRGeneratedClass(id object) {
    for (Class c = object_getClass(object); c; c = class_getSuperclass(c))
        if (objc_getAssociatedObject((id)c, &ICRGeneratedKey)) return c;
    return Nil;
}
static Class ICRNativeClass(id object) {
    Class c = object_getClass(object);
    while (c && objc_getAssociatedObject((id)c, &ICRGeneratedKey)) c = class_getSuperclass(c);
    return c;
}
static struct objc_super ICRSuper(id object) {
    return (struct objc_super){object, class_getSuperclass(ICRGeneratedClass(object))};
}
static void ICRAtomic(dispatch_block_t work) {
    if (!NSThread.isMainThread) { if (work) work(); return; }
    [CATransaction begin];
    @try { if (work) work(); }
    @finally { [CATransaction commit]; }
}
static void ICRAtomicNoActions(dispatch_block_t work) {
    if (!NSThread.isMainThread) { if (work) work(); return; }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { if (work) work(); }
    @finally { [CATransaction commit]; }
}
static void ICRObservedLayout(id object, SEL selector) {
    ICRAtomic(^{
        struct objc_super s = ICRSuper(object);
        ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&s, selector);
        ICRState *state=objc_getAssociatedObject(object, &ICRStateKey);
        [state reconcile];
        ICRRightState *right=objc_getAssociatedObject(object, &ICRRightStateKey);
        ICRRightTransition(right);
        if (state.role==ICRShortcut) ICRRefreshShortcutScenes();
    });
}
// Bounded follow-up for the window/portal handover. Never capture the old
// presentation; every retry resolves identity, host and current settings again.
static void ICRTransition(ICRState *state) {
    if (!state || state.busy || !NSThread.isMainThread) return;
    // A new transition replaces any older retry window. Ordinary refreshes do
    // not call this function and are allowed to preserve a still-valid window.
    ICRCancelTransitionRetry(state, @"new-transition");
    [state reconcile];
    BOOL shortcut = state.role == ICRShortcut;
    // A bound shortcut may arrive before its first visible layout. Admission
    // to bounded retries is not display permission; every callback still checks
    // current activity, and reconcile performs the full identity/visibility gate.
    if (!state.host.window || !state.element || !ICRCurrent ||
        (!shortcut && !ICRStateActive(state))) return;
    if (shortcut) {
        ICRBinding *leading = objc_getAssociatedObject(state.element, &ICRLeadingKey);
        ICRBinding *minimal = objc_getAssociatedObject(state.element, &ICRMinimalKey);
        if (!ICRMatches(state.element, NO) ||
            (leading.host != state.host && minimal.host != state.host)) return;
    }
    NSUInteger ticket = ++state.transition;
    ICRRole expectedRole = state.role;
    state.transitionRetryPending = shortcut;
    state.transitionRetryElement = state.element;
    state.transitionRetryWindow = state.host.window;
    state.transitionRetrySnapshot = ICRCurrent;
    __weak ICRState *weak = state;
    __weak id element = state.element;
    __weak UIWindow *window = state.host.window;
    static const int waits[] = {0, 32, 150, 400, 1000, 2000};
    NSUInteger count = shortcut ? sizeof(waits) / sizeof(waits[0]) : 3;
    // Ordinary recording scenes retain the legacy effective bound: i < 3.
    for (NSUInteger i = 0; i < count; ++i) {
        int64_t wait = waits[i] * NSEC_PER_MSEC;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,wait),dispatch_get_main_queue(), ^{
            ICRState *now = weak;
            if (now && ticket == now.transition && now.role == expectedRole &&
                element && element == now.element && window &&
                now.host.window == window && ICRCurrent) {
                BOOL canAttempt = ICRStateActive(now) &&
                    (expectedRole != ICRShortcut || ICRVisible(now.host));
                if (canAttempt) {
                    now.retryingTransition = YES;
                    [now reconcile];
                    now.retryingTransition = NO;
                }
                if (i + 1 == count && ticket == now.transition)
                    ICRCancelTransitionRetry(now, @"deadline");
            }
        });
    }
}
static void ICRObservedMove(id object, SEL selector) {
    ICRAtomic(^{
        struct objc_super s = ICRSuper(object);
        ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&s, selector);
        ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
        ICRTransition(state);
        ICRRightState *right = objc_getAssociatedObject(object, &ICRRightStateKey);
        ICRRightTransition(right);
        ICRPortal *portal = objc_getAssociatedObject(object, &ICRPortalKey);
        ICRTransition(portal.owner);
        if (state.role == ICRShortcut) ICRRefreshShortcutScenes();
    });
}
static void ICRObservedImage(id object, SEL selector, UIImage *image) {
    ICRAtomicNoActions(^{
        struct objc_super s = ICRSuper(object);
        ((void (*)(struct objc_super *, SEL, id))objc_msgSendSuper)(&s, selector, image);
        if (!NSThread.isMainThread) return;
        ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
        if (state && !state.writingImage) {
            state.savedImage = ((UIImageView *)object).image;
            state.ownsImage = NO;
            // Capture native writes and replace them before this transaction commits.
            if (!state.busy) [state reconcile];
        }
        ICRRightState *right = objc_getAssociatedObject(object, &ICRRightStateKey);
        if (right && !right.writingImage) {
            right.savedImage = ((UIImageView *)object).image; right.ownsImage = NO;
            if (!right.busy) [right reconcile];
        }
    });
}
static void ICRObservedClips(id object, SEL selector, BOOL clips) {
    ICRAtomic(^{
        struct objc_super s = ICRSuper(object);
        ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&s, selector, clips);
        if (!NSThread.isMainThread) return;
        ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
        if (state && !state.writingClips) {
            state.savedClips = ((UIView *)object).clipsToBounds; state.ownsClips = NO;
            if (!state.busy) [state reconcile];
        }
        ICRRightState *right = objc_getAssociatedObject(object, &ICRRightStateKey);
        if (right && !right.writingClips) {
            right.savedClips = ((UIView *)object).clipsToBounds; right.ownsClips = NO;
            if (!right.busy) [right reconcile];
        }
    });
}
static void ICRObservedHidden(id object, SEL selector, BOOL hidden) {
    ICRAtomic(^{
        struct objc_super s = ICRSuper(object);
        ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&s, selector, hidden);
        if (!NSThread.isMainThread) return;
        ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
        if (!state.busy && !state.mutating) [state reconcile];
        ICRRightReconcileHost((UIView *)object);
        ICRPortal *portal = objc_getAssociatedObject(object, &ICRPortalKey);
        if (portal && !portal.writingHidden) {
            portal.savedHidden = ((UIView *)object).hidden; portal.ownsHidden = NO;
            if (!portal.owner.busy) [portal.owner reconcile];
        }
        if (state.role == ICRShortcut) ICRRefreshShortcutScenes();
    });
}
static BOOL ICRAddObserver(Class generated, Class base, SEL sel, IMP imp, char arg) {
    Method m = class_getInstanceMethod(base, sel);
    return ICRSignature(m, 'v', arg) &&
        class_addMethod(generated, sel, imp, method_getTypeEncoding(m));
}
static BOOL ICRObserve(UIView *view, int kind) {
    if (ICRGeneratedClass(view)) return YES;
    Class base = object_getClass(view);
    if (!base || class_isMetaClass(base)) return NO;
    static NSMutableDictionary<NSString *, id> *classes;
    if (!classes) classes = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%p:%d", (void *)base, kind];
    Class generated = classes[key];
    if (!generated) {
        NSString *name = [NSString stringWithFormat:@"ICRecordingObserver_%p_%d", (void *)base, kind];
        generated = objc_allocateClassPair(base, name.UTF8String, 0);
        if (!generated) return NO;
        BOOL ok = ICRAddObserver(generated, base, @selector(didMoveToWindow), (IMP)ICRObservedMove, 0) &&
            ICRAddObserver(generated, base, @selector(didMoveToSuperview), (IMP)ICRObservedMove, 0) &&
            ICRAddObserver(generated, base, @selector(setHidden:), (IMP)ICRObservedHidden, 'B');
        if (kind != 3) ok = ok &&
            ICRAddObserver(generated, base, @selector(setClipsToBounds:), (IMP)ICRObservedClips, 'B');
        if (kind == 1) ok = ok &&
            ICRAddObserver(generated, base, @selector(layoutSubviews), (IMP)ICRObservedLayout, 0) &&
            ICRAddObserver(generated, base, @selector(setImage:), (IMP)ICRObservedImage, '@');
        if (!ok) { objc_disposeClassPair(generated); return NO; }
        objc_registerClassPair(generated);
        objc_setAssociatedObject((id)generated, &ICRGeneratedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        classes[key] = generated;
    }
    if (class_getInstanceSize(base) != class_getInstanceSize(generated)) return NO;
    object_setClass(view, generated);
    return YES;
}

static BOOL ICRFramesValid(ICDecorationFrames *frames) {
    if (![frames isKindOfClass:ICDecorationFrames.class] || !frames.images.count ||
        frames.images.count > 160 || frames.keyTimes.count != frames.images.count + 1 ||
        !isfinite(frames.duration) || frames.duration <= 0 || frames.duration > 3600) return NO;
    double previous = -1;
    for (NSUInteger i = 0; i < frames.images.count; ++i) {
        id image = frames.images[i], time = frames.keyTimes[i];
        if (![image isKindOfClass:UIImage.class] || ![time isKindOfClass:NSNumber.class]) return NO;
        CGSize size = [image size]; double t = [time doubleValue];
        if (!isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0 ||
            !isfinite(t) || t < 0 || t >= 1 || (i == 0 ? t != 0 : t <= previous)) return NO;
        previous = t;
    }
    id end = frames.keyTimes.lastObject;
    return [end isKindOfClass:NSNumber.class] && [end doubleValue] == 1.0;
}
static UIImage *ICRTransparent(UIImage *source) {
    CGSize size = source ? source.size : CGSizeMake(20, 20);
    CGFloat scale = source ? source.scale : 1;
    if (!isfinite(size.width) || !isfinite(size.height) || !isfinite(scale) ||
        size.width <= 0 || size.height <= 0 || scale <= 0 || scale > 4 ||
        size.width * scale > 512 || size.height * scale > 512) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale; format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextClearRect(context.CGContext, (CGRect){CGPointZero, size});
    }];
}
static BOOL ICRVisible(UIView *view) {
    if (!view.window || !isfinite(view.bounds.size.width) || !isfinite(view.bounds.size.height) ||
        !isfinite(view.bounds.origin.x) || !isfinite(view.bounds.origin.y) ||
        view.bounds.size.width <= 0 || view.bounds.size.height <= 0) return NO;
    for (UIView *v = view; v; v = v.superview)
        if (v.hidden || !isfinite(v.alpha) || v.alpha <= .001) return NO;
    return YES;
}
static BOOL ICRRightCompactBinding(id element, UIView **hostOut) {
    if (hostOut) *hostOut = nil;
    if (!element || !ICRMatches(element, NO)) return NO;
    ICRBinding *leading = objc_getAssociatedObject(element, &ICRLeadingKey);
    ICRBinding *minimal = objc_getAssociatedObject(element, &ICRMinimalKey);
    UIView *host = minimal.host;
    // Slot map: pill leadingView is the legacy left/leading point; minimalView
    // is the compact right point only when it is a distinct bound UIImageView.
    // Scene element minimalView remains Control Center right and is never routed here.
    if (!host || !ICRCompactRightSlot(host != nil, leading.host == host) ||
        ![host isKindOfClass:UIImageView.class]) return NO;
    if (hostOut) *hostOut = host;
    return YES;
}
static BOOL ICRRightSnapshotAllowed(ICRRightSnapshot *snapshot) {
    return snapshot && [snapshot.rightSettings[@"recordingRightEnabled"] boolValue] &&
        [snapshot.recordingSettings[@"enabled"] boolValue] &&
        [snapshot.recordingSettings[@"recordingEnabled"] boolValue] &&
        ICRFramesValid(snapshot.frames);
}
static BOOL ICRRightClaimsHost(UIView *host) {
    if (!host || !ICRRightSnapshotAllowed(ICRRightCurrent) || !ICRVisible(host)) return NO;
    id element = objc_getAssociatedObject(host, &ICRRightStateKey);
    ICRRightState *state = element;
    UIView *bound = nil;
    return state && state.host == host && ICRRightCompactBinding(state.element, &bound) && bound == host;
}
@implementation ICRRightLocalView
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) [self.rightOwner restore]; else [self.rightOwner reconcile];
}
- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    if (self.superview != self.rightOwner.host) [self.rightOwner restore];
}
@end
@implementation ICRRightState
- (void)restore {
    if (!NSThread.isMainThread) {
        __weak ICRRightState *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf restore]; });
        return;
    }
    if (self.busy) { self.pendingRestore = YES; return; }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { [self restoreNow]; }
    @finally { [CATransaction commit]; }
}
- (void)restoreNow {
    self.busy = YES;
    ICRRightLocalView *overlay = self.overlay;
    overlay.active = NO; overlay.hidden = YES; overlay.frames = nil;
    [overlay removeFromSuperview];
    UIView *host = self.host;
    // Restore clipping before image: a legacy minimal-point reconcile may
    // legitimately reclaim the host in the image setter callback below.
    if (self.ownsClips && host && !host.clipsToBounds) {
        self.writingClips = YES; host.clipsToBounds = self.savedClips; self.writingClips = NO;
    }
    if (self.ownsImage && [host isKindOfClass:UIImageView.class] &&
        ((UIImageView *)host).image == self.transparent) {
        self.writingImage = YES; ((UIImageView *)host).image = self.savedImage; self.writingImage = NO;
    }
    self.ownsImage = self.ownsClips = NO;
    self.savedImage = self.transparent = nil; self.transparentSource = nil;
    self.hasTransparentSource = NO; self.pendingRestore = NO; self.busy = NO;
}
- (void)reconcile {
    if (!NSThread.isMainThread) {
        __weak ICRRightState *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf reconcile]; });
        return;
    }
    if (self.busy) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { [self reconcileNow]; }
    @finally { [CATransaction commit]; }
}
- (void)reconcileNow {
    UIView *host = self.host, *bound = nil;
    ICRRightSnapshot *expected = ICRRightCurrent;
    id expectedElement = self.element;
    BOOL authorized = ICRRightSnapshotAllowed(expected) && ICRRightCompactBinding(expectedElement, &bound) &&
        bound == host && ICRVisible(host) &&
        ICRRoleActive(NO, ICRForeground, ICRVisible(host), ICRHasShortcutForHost(host));
    if (!authorized || !ICRObserve(host, 1)) { [self restoreNow]; return; }
    if (!self.overlay) {
        self.overlay = [[ICRRightLocalView alloc] initWithFrame:CGRectZero];
        self.overlay.rightOwner = self; self.overlay.userInteractionEnabled = NO;
        self.overlay.isAccessibilityElement = NO; self.overlay.accessibilityElementsHidden = YES;
        self.overlay.backgroundColor = UIColor.clearColor; self.overlay.opaque = NO;
        self.overlay.contentMode = UIViewContentModeScaleAspectFit;
        self.overlay.heartbeatUsesVisibilityFloor = YES;
        self.overlay.heartbeatUsesRecordEyeXTiming = YES;
    }
    self.busy = YES;
    // The legacy minimal-point lease is removed before sampling native pixels;
    // callbacks during this restore see busy and cannot recursively retarget.
    ICRState *legacy = objc_getAssociatedObject(host, &ICRStateKey);
    if (legacy && legacy.role == ICRShortcut) [legacy restore];
    if (!self.ownsImage || ((UIImageView *)host).image != self.transparent) {
        UIImage *source = ((UIImageView *)host).image;
        UIImage *clear = self.hasTransparentSource && self.transparentSource == source ?
            self.transparent : ICRTransparent(source);
        if (!clear) { self.busy = NO; [self restoreNow]; return; }
        self.savedImage = source; self.transparent = clear;
        self.transparentSource = source; self.hasTransparentSource = YES;
    }
    if (!self.ownsClips) self.savedClips = host.clipsToBounds;
    if (host.clipsToBounds) {
        self.ownsClips = YES; self.writingClips = YES; host.clipsToBounds = NO; self.writingClips = NO;
    }
    NSDictionary *settings = expected.rightSettings;
    double scale = ICRScale([settings[@"recordingRightScale"] doubleValue]);
    double offset = ICROffset([settings[@"recordingRightOffset"] doubleValue]);
    self.overlay.bounds = CGRectMake(0, 0, ICRSideLength(scale), ICRSideLength(scale));
    self.overlay.center = CGPointMake(CGRectGetMidX(host.bounds) + offset, CGRectGetMidY(host.bounds));
    self.overlay.alpha = [settings[@"recordingRightOpacity"] doubleValue];
    self.overlay.playbackSpeed = [settings[@"recordingRightPlaybackSpeed"] doubleValue];
    self.overlay.direction = ICRRightDirection([settings[@"recordingRightClockwiseEnabled"] boolValue],
        [settings[@"recordingRightCounterclockwiseEnabled"] boolValue]);
    self.overlay.rotationsPerSecond = [settings[@"recordingRightRotationSpeed"] doubleValue];
    self.overlay.heartbeat = [settings[@"recordingRightHeartbeatEnabled"] boolValue];
    self.overlay.heartbeatSpeed = [settings[@"recordingRightHeartbeatSpeed"] doubleValue];
    if (self.overlay.frames != expected.frames || self.materialGeneration != ICRRightGeneration) {
        self.overlay.frames = nil; self.overlay.frames = expected.frames;
    }
    self.materialGeneration = ICRRightGeneration;
    if (self.overlay.superview != host) [host addSubview:self.overlay];
    if (host.subviews.lastObject != self.overlay) [host bringSubviewToFront:self.overlay];
    if (self.overlay.hidden) self.overlay.hidden = NO;
    if (!self.overlay.active) self.overlay.active = YES;
    // View insertion, animation activation and host image setters can all
    // re-enter; confirm the exact compact binding/snapshot before suppression.
    BOOL stillCurrent = ICRRightCurrent == expected && self.element == expectedElement &&
        ICRRightCompactBinding(expectedElement, &bound) && bound == host && ICRVisible(host);
    if (!stillCurrent || self.overlay.superview != host || !self.overlay.window || !ICRVisible(self.overlay)) {
        self.busy = NO; [self restoreNow]; return;
    }
    UIImage *latest = ((UIImageView *)host).image;
    if (!(self.ownsImage && latest == self.transparent) && latest != self.transparentSource) {
        self.savedImage = latest; self.transparent = ICRTransparent(latest);
        self.transparentSource = latest; self.hasTransparentSource = self.transparent != nil;
    }
    if (!self.transparent) { self.busy = NO; [self restoreNow]; return; }
    self.ownsImage = YES;
    if (((UIImageView *)host).image != self.transparent) {
        // The narrow setImage observer may re-enter during this lease; its
        // writing flag prevents recapturing our own placeholder as source.
        self.writingImage = YES; ((UIImageView *)host).image = self.transparent; self.writingImage = NO;
    }
    self.busy = NO;
    if (self.pendingRestore || ICRRightCurrent != expected || self.element != expectedElement)
        [self restore];
}
@end
static BOOL ICRStateActive(ICRState *state) {
    if (!state) return NO;
    BOOL scene = state.role != ICRShortcut;
    return ICRRoleActive(scene, ICRForeground, ICRVisible(state.host), ICRHasShortcutForHost(state.host));
}
// Only registered, still-bound recording shortcut hosts may keep the two-second
// authorization/material validation alive while SpringBoard is backgrounded.
// This is not a window scan and grants no rendering authority by itself.
static BOOL ICRHasShortcutForHost(UIView *sceneHost) {
    if (!ICRVisible(sceneHost) || !sceneHost.window) return NO;
    UIScreen *screen=sceneHost.window.screen;
    if (!screen) return NO;
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state=objc_getAssociatedObject(host,&ICRStateKey);
        if (!state || state.role!=ICRShortcut || state.host!=host ||
            host.window.screen!=screen || !ICRVisible(host) || !ICRMatches(state.element,NO)) continue;
        ICRBinding *leading=objc_getAssociatedObject(state.element,&ICRLeadingKey);
        ICRBinding *minimal=objc_getAssociatedObject(state.element,&ICRMinimalKey);
        if (leading.host==host || minimal.host==host) return YES;
    }
    return NO;
}
static BOOL ICRCanPreserveTransitionRetry(ICRState *state) {
    if (!state || !state.transitionRetryPending || state.role != ICRShortcut ||
        !state.host || !state.element || !state.host.window || !ICRCurrent ||
        state.transitionRetryElement != state.element ||
        state.transitionRetryWindow != state.host.window ||
        state.transitionRetrySnapshot != ICRCurrent) return NO;
    ICRBinding *leading = objc_getAssociatedObject(state.element, &ICRLeadingKey);
    ICRBinding *minimal = objc_getAssociatedObject(state.element, &ICRMinimalKey);
    BOOL identity = ICRMatches(state.element, NO) &&
        (leading.host == state.host || minimal.host == state.host);
    NSDictionary *settings = ICRCurrent.settings;
    if (!identity || !settings || !ICRCurrent.frames ||
        ![settings[@"enabled"] boolValue] || ![settings[@"recordingEnabled"] boolValue]) return NO;
    return ICRShortcutMaterialAllowed(NO, ICRHasShortcutForHost(state.host),
        [settings[@"recordingShortcutSyncMaterial"] boolValue], ICRShortcutMaterialRevoked);
}
static void ICRCancelTransitionRetry(ICRState *state, NSString *reason) {
    if (!state) return;
    if (state.transitionRetryPending && reason.length) {
        state.lastRetryCancelReason = reason;
        state.lastRetryCancelAt = NSDate.date.timeIntervalSince1970;
    }
    state.transitionRetryPending = NO;
    state.transitionRetryElement = nil;
    state.transitionRetryWindow = nil;
    state.transitionRetrySnapshot = nil;
}
static BOOL ICRHasBoundShortcut(void) {
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (!state || state.role != ICRShortcut || state.host != host ||
            !ICRMatches(state.element, NO)) continue;
        ICRBinding *leading = objc_getAssociatedObject(state.element, &ICRLeadingKey);
        ICRBinding *minimal = objc_getAssociatedObject(state.element, &ICRMinimalKey);
        if (leading.host == host || minimal.host == host) return YES;
    }
    return NO;
}
static BOOL ICRHasVisibleShortcut(void) {
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (!state || state.role != ICRShortcut || state.host != host || !ICRVisible(host) ||
            !ICRMatches(state.element, NO)) continue;
        ICRBinding *leading = objc_getAssociatedObject(state.element, &ICRLeadingKey);
        ICRBinding *minimal = objc_getAssociatedObject(state.element, &ICRMinimalKey);
        if (leading.host == host || minimal.host == host) return YES;
    }
    return NO;
}
// Exactly one exact-class DIRECT portal is accepted. A mixed/ambiguous tree is
// never made safe by guessing that every descendant belongs to recording.
static UIView *ICRUniquePortal(UIView *host) {
    UIView *found = nil;
    for (UIView *v in host.subviews) {
        if (ICRNativeClass(v) != NSClassFromString(@"SBSystemApertureSceneElementAccessoryPortalView")) continue;
        if (found) return nil;
        found = v;
    }
    return found;
}
@implementation ICRState
- (void)restore {
    if (!NSThread.isMainThread) {
        __weak ICRState *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf restore]; });
        return;
    }
    if (self.busy) { self.pendingRestore = YES; return; }
    // Explicit restoration cancels shortcut discovery, even inside a callback.
    // Ordinary scenes retain their existing retry-in-progress exemption.
    if (self.role == ICRShortcut || !self.retryingTransition) {
        ++self.transition;
        ICRCancelTransitionRetry(self, @"explicit-restore");
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { [self restoreNow]; }
    @finally { [CATransaction commit]; ICRSchedulePointStatus(); }
}
- (void)restoreForVisibility {
    // Only temporary invisibility may preserve an already scheduled shortcut
    // ticket. Identity/window/snapshot/authorization loss always uses restore.
    if (!NSThread.isMainThread || self.busy || ICRVisible(self.host) ||
        !ICRCanPreserveTransitionRetry(self)) { [self restore]; return; }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { [self restoreNow]; }
    @finally { [CATransaction commit]; ICRSchedulePointStatus(); }
}
- (void)restoreNow {
    self.pendingRestore = NO;
    self.busy = YES; self.mutating = YES;
    // Native restoration is independent of the overlay's own active/window logic.
    self.overlay.active = NO; self.overlay.hidden = YES;
    [self.overlay removeFromSuperview]; self.overlay.frames = nil;
    [self.portal restore]; self.portal = nil;
    UIView *host = self.host;
    if (self.ownsImage && [host isKindOfClass:UIImageView.class] &&
        ((UIImageView *)host).image == self.transparent) {
        self.writingImage = YES; ((UIImageView *)host).image = self.savedImage; self.writingImage = NO;
    }
    if (self.ownsClips && host && !host.clipsToBounds) {
        self.writingClips = YES; host.clipsToBounds = self.savedClips; self.writingClips = NO;
    }
    // hidden/contentMode of the host were only observed, NEVER assigned: leave
    // newer system values untouched. Only the portal's hidden lease is restored.
    self.ownsImage = self.ownsClips = NO;
    self.savedImage = self.transparent = nil; self.transparentSource = nil; self.hasTransparentSource = NO;
    // Reentrant revoke during restoration is already satisfied: all owned
    // native changes and the overlay have now been relinquished.
    self.pendingRestore = NO;
    self.mutating = NO; self.busy = NO;
}
- (void)reconcile {
    if (!NSThread.isMainThread || self.busy) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { [self reconcileNow]; }
    @finally { [CATransaction commit]; ICRSchedulePointStatus(); }
}
- (void)reconcileNow {
    UIView *host = self.host; BOOL scene = self.role != ICRShortcut;
    ICRRememberVisibility(self, host);
    id expectedElement = self.element; ICRRole expectedRole = self.role;
    ICRSnapshot *expectedSnapshot = ICRCurrent;
    NSDictionary *settings = expectedSnapshot.settings;
    ICRBinding *l = objc_getAssociatedObject(self.element, &ICRLeadingKey);
    ICRBinding *r = objc_getAssociatedObject(self.element, &ICRMinimalKey);
    BOOL identity = self.element && ICRMatches(self.element, scene) &&
        (scene ? (self.role == ICRLeft ? l.host : r.host) == host :
                 (l.host == host || r.host == host));
    if (scene) {
        identity = identity && !(l.host && l.host == r.host) &&
            ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView");
    }
    BOOL shortcutSession = ICRHasShortcutForHost(self.host);
    if (scene && shortcutSession) self.shortcutRelated = YES;
    // The dedicated compact-right profile owns only the distinct pill minimal
    // slot; Control Center scene roles and the leading/left pill remain legacy.
    if (!scene && ICRRightClaimsHost(host)) { [self restore]; return; }
    if (!ICRShortcutMaterialAllowed(scene, shortcutSession,
        [settings[@"recordingShortcutSyncMaterial"] boolValue], ICRShortcutMaterialRevoked)) {
        [self restore]; return;
    }
    if (!ICRGate([settings[@"enabled"] boolValue], [settings[@"recordingEnabled"] boolValue],
        ICRCurrent.frames != nil, identity, ICRStateActive(self), ICRVisible(host))) {
        if (!scene && !ICRVisible(host) && ICRCanPreserveTransitionRetry(self))
            [self restoreForVisibility];
        else [self restore];
        return;
    }
    UIView *portal = scene ? ICRUniquePortal(host) : nil;
    if (scene && (!portal || (portal.hidden && !(self.portal.view == portal && self.portal.ownsHidden)) ||
        !ICRObserve(portal, 3))) { [self restore]; return; }
    if (self.portal && self.portal.view != portal) { [self restore]; }
    if (!scene && self.ownsImage && ((UIImageView *)host).image != self.transparent) {
        self.savedImage = ((UIImageView *)host).image; self.ownsImage = NO;
    }
    if (!self.overlay) {
        self.overlay = [[ICRLocalView alloc] initWithFrame:CGRectZero];
        self.overlay.owner = self; self.overlay.userInteractionEnabled = NO;
        self.overlay.isAccessibilityElement = NO; self.overlay.accessibilityElementsHidden = YES;
        self.overlay.backgroundColor = UIColor.clearColor; self.overlay.opaque = NO;
        self.overlay.contentMode = UIViewContentModeScaleAspectFit;
    }
    if (!scene) {
        UIImageView *imageView = (UIImageView *)host;
        if (!self.ownsImage || imageView.image != self.transparent) {
            UIImage *source = imageView.image;
            UIImage *clear = self.hasTransparentSource && self.transparentSource == source ?
                self.transparent : ICRTransparent(source);
            if (!clear) { [self restore]; return; }
            self.savedImage = source; self.transparent = clear;
            self.transparentSource = source; self.hasTransparentSource = YES;
        }
    }
    self.busy = YES; self.mutating = YES;
    self.savedHidden = host.hidden; self.savedContentMode = host.contentMode;
    if (!self.ownsClips) self.savedClips = host.clipsToBounds;
    if (host.clipsToBounds) {
        self.ownsClips = YES; self.writingClips = YES; host.clipsToBounds = NO; self.writingClips = NO;
    }
    ICRLocalView *overlay = self.overlay;
    NSString *scaleKey = scene ? (self.role == ICRLeft ? @"ccLeftScale" : @"ccRightScale") : @"shortcutScale";
    double side = ICRSideLength([settings[scaleKey] doubleValue]);
    double offset = !scene ? ICROffset([settings[@"shortcutOffset"] doubleValue]) :
        (self.role == ICRLeft ? ICROffset([settings[@"ccOffset"] doubleValue]) : 0);
    overlay.bounds = CGRectMake(0, 0, side, side);
    overlay.center = CGPointMake(CGRectGetMidX(host.bounds) + offset, CGRectGetMidY(host.bounds));
    if (overlay.playbackSpeed != expectedSnapshot.playbackSpeed) overlay.playbackSpeed = expectedSnapshot.playbackSpeed;
    overlay.alpha = MAX(.25, [settings[@"recordingOpacity"] doubleValue]);
    ICDecorationFrames *materialFrames = scene ? ICRCurrent.frames : ICRShortcutMaterialFrames();
    if (!materialFrames) { [self restore]; return; }
    if (overlay.frames != materialFrames || (!scene && self.materialGeneration != ICRGeneration)) {
        overlay.frames = nil;
        overlay.frames = materialFrames;
    }
    self.materialGeneration = ICRGeneration;
    NSInteger direction = [settings[@"rotationDirection"] integerValue];
    double spin = [settings[@"rotationSpeed"] doubleValue], beat = [settings[@"heartbeatSpeed"] doubleValue];
    BOOL heartbeat = [settings[@"heartbeatEnabled"] boolValue];
    if (overlay.direction != direction) overlay.direction = direction;
    if (overlay.rotationsPerSecond != spin) overlay.rotationsPerSecond = spin;
    if (overlay.heartbeat != heartbeat) overlay.heartbeat = heartbeat;
    if (overlay.heartbeatSpeed != beat) overlay.heartbeatSpeed = beat;
    if (overlay.superview != host) [host addSubview:overlay];
    if (host.subviews.lastObject != overlay) [host bringSubviewToFront:overlay];
    if (overlay.hidden) overlay.hidden = NO;
    // UIKit insertion may re-enter getters and retire/rebind this host.
    if (ICRNeedsRestore(self.pendingRestore, self.element == expectedElement,
        self.role == expectedRole, ICRCurrent == expectedSnapshot, ICRStateActive(self))) {
        self.mutating = NO; self.busy = NO; [self restore]; return;
    }
    if (overlay.superview != host || !overlay.window || !ICRVisible(overlay) ||
        (scene && (ICRUniquePortal(host) != portal || portal.superview != host))) {
        self.mutating = NO; self.busy = NO; [self restore]; return;
    }
    if (!overlay.active) overlay.active = YES;
    // Prepared frames and attached overlay precede any native suppression.
    if (scene) {
        if (!self.portal) {
            self.portal = [ICRPortal new]; self.portal.view = portal; self.portal.owner = self;
            self.portal.savedHidden = portal.hidden;
            objc_setAssociatedObject(portal, &ICRPortalKey, self.portal, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!self.portal.ownsHidden) self.portal.savedHidden = portal.hidden;
        self.portal.ownsHidden = YES;
        if (!portal.hidden) { self.portal.writingHidden = YES; portal.hidden = YES; self.portal.writingHidden = NO; }
    } else {
        // Native addSubview/layout may have supplied a NEW image meanwhile.
        UIImage *latest = ((UIImageView *)host).image;
        if (ICRCaptureImage(self.ownsImage, latest == self.transparent,
                            latest == self.transparentSource)) {
            self.savedImage = latest; self.transparent = ICRTransparent(latest);
            self.transparentSource = latest; self.hasTransparentSource = self.transparent != nil;
        }
        if (!self.transparent) {
            self.mutating = NO; self.busy = NO; [self restore]; return;
        }
        self.ownsImage = YES;
        if (((UIImageView *)host).image != self.transparent) {
            self.writingImage = YES;
            ((UIImageView *)host).image = self.transparent; self.writingImage = NO;
        }
    }
    self.mutating = NO; self.busy = NO;
    // The LAST native setter (and animation activation) can re-enter too.
    // Retire/reload requests made while busy must be fulfilled before return.
    if (ICRNeedsRestore(self.pendingRestore, self.element == expectedElement,
        self.role == expectedRole, ICRCurrent == expectedSnapshot, ICRStateActive(self)))
        [self restore];
}
- (void)dealloc {
    // Host owns state; state owns no native view. Once host dies, restore the
    // separately retained portal lease and stop local animation without UIKit
    // work on a background deallocation thread.
    ICRLocalView *overlay = _overlay; ICRPortal *portal = _portal;
    dispatch_block_t cleanup = ^{
        overlay.active = NO; overlay.hidden = YES; overlay.frames = nil;
        [overlay removeFromSuperview]; [portal restore];
    };
    if (NSThread.isMainThread) cleanup(); else dispatch_async(dispatch_get_main_queue(), cleanup);
}
@end

static void ICRRetire(UIView *host, id element) {
    if (!host) return;
    ICRRightRetire(host, element);
    ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
    if (state && state.element == element) {
        ICRCancelTransitionRetry(state, @"retire");
        [state restore]; state.element = nil;
        if (state.role == ICRShortcut) ICRRefreshShortcutScenes();
    }
    // A reused view cannot retain authority through either old getter slot.
    if (!element) return;
    ICRBinding *leading = objc_getAssociatedObject(element, &ICRLeadingKey);
    ICRBinding *minimal = objc_getAssociatedObject(element, &ICRMinimalKey);
    if (leading.host == host)
        objc_setAssociatedObject(element, &ICRLeadingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (minimal.host == host)
        objc_setAssociatedObject(element, &ICRMinimalKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void ICRBind(id element, id result, ICRRole role, const void *slot) {
    if (!NSThread.isMainThread) return;
    ICRAtomic(^{
        ICRBinding *old = objc_getAssociatedObject(element, slot);
        UIView *host = [result isKindOfClass:UIView.class] ? result : nil;
        BOOL scene = role != ICRShortcut;
        BOOL match = ICRMatches(element, scene) &&
            (scene ? ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView") :
                     [host isKindOfClass:UIImageView.class]);
        // During a leading/minimal handoff the getter may briefly return nil.
        // Keep only an already visible, verified replacement, never a bare hide.
        // Any real rebind creates a new binding, invalidating this callback.
        if (!result && old.host && ICRCurrent &&
            ICRRoleActive(scene, ICRForeground, ICRVisible(old.host), ICRHasShortcutForHost(old.host)) && ICRMatches(element,scene)) {
            ICRState *prior=objc_getAssociatedObject(old.host,&ICRStateKey);
            BOOL owns=scene ? (prior.portal.ownsHidden && prior.portal.view.hidden &&
                prior.portal.view.superview==old.host) : (prior.ownsImage && [old.host isKindOfClass:UIImageView.class] &&
                ((UIImageView *)old.host).image==prior.transparent);
            if (prior.element==element && prior.role==role && owns && prior.overlay.active &&
                prior.overlay.superview==old.host && ICRVisible(prior.overlay)) {
                if (old.handingOver) return;
                old.handingOver=YES;
                __weak id weakElement=element;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,140*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
                    id current=weakElement;
                    if (!current || objc_getAssociatedObject(current,slot)!=old) return;
                    ICRAtomicNoActions(^{
                        const void *other=slot==&ICRLeadingKey ? &ICRMinimalKey : &ICRLeadingKey;
                        ICRBinding *successor=objc_getAssociatedObject(current,other);
                        if (successor.host==old.host && !successor.handingOver) {
                            objc_setAssociatedObject(current,slot,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            [prior reconcile];
                        } else ICRRetire(old.host,current);
                    });
                });
                return;
            }
        }
        if (old.host && (old.host != host || !match)) ICRRetire(old.host, element);
        if (!match) {
            // A reused return value must lose its OLD identity, not just pixels.
            ICRState *stale = objc_getAssociatedObject(host, &ICRStateKey);
            ICRRetire(host, stale.element);
            objc_setAssociatedObject(element, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        ICRBinding *binding = [ICRBinding new]; binding.host = host;
        objc_setAssociatedObject(element, slot, binding, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!ICRObserve(host, scene ? 2 : 1)) {
            ICRState *stale = objc_getAssociatedObject(host, &ICRStateKey);
            ICRRetire(host, stale.element);
            objc_setAssociatedObject(element, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (!state) {
            state = [ICRState new]; state.host = host;
            objc_setAssociatedObject(host, &ICRStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [ICRHosts addObject:host];
        }
        BOOL changed = state.element != element || state.role != role;
        BOOL ownsOutput = scene ? (state.portal.view != nil && state.portal.ownsHidden) : state.ownsImage;
        BOOL keepFrameForSameVisibleHost = changed && state.element && state.host == host &&
            state.overlay.superview == host && ownsOutput && ICRCurrent &&
            ICRRoleActive(scene, ICRForeground, ICRVisible(host), ICRHasShortcutForHost(host)) && ICRVisible(host);
        /* Reused scene elements can change identity/side while the same native
         * host remains on-screen. Retarget its verified overlay in this one
         * transaction instead of restoring the recording dot for one frame. */
        if (changed && !keepFrameForSameVisibleHost) [state restore];
        state.element = element; state.role = role;
        if (changed) ICRTransition(state); else [state reconcile];
    });
}
static void ICRRightRetire(UIView *host, id element) {
    if (!host) return;
    ICRRightState *state = objc_getAssociatedObject(host, &ICRRightStateKey);
    if (!state || (element && state.element != element)) return;
    ICRRightCancelTransition(state);
    [state restore]; state.element = nil;
    if (objc_getAssociatedObject(host, &ICRRightStateKey) == state)
        objc_setAssociatedObject(host, &ICRRightStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void ICRRightCancelTransition(ICRRightState *state) {
    if (!state) return;
    ++state.transition;
    state.transitionRetryPending = NO;
    state.transitionRetryElement = nil; state.transitionRetryWindow = nil;
    state.transitionRetrySnapshot = nil; state.transitionRetryGeneration = 0;
}
static void ICRRightTransition(ICRRightState *state) {
    if (!state || state.busy || !NSThread.isMainThread) return;
    UIView *host = state.host, *bound = nil;
    id element = state.element;
    ICRRightSnapshot *snapshot = ICRRightCurrent;
    NSUInteger generation = ICRRightGeneration;
    if (state.transitionRetryPending && (state.transitionRetryGeneration != generation ||
        state.transitionRetrySnapshot != snapshot || state.transitionRetryElement != element ||
        state.transitionRetryWindow != host.window)) ICRRightCancelTransition(state);
    if (!host || !element || !ICRRightSnapshotAllowed(snapshot) ||
        !ICRRightCompactBinding(element, &bound) || bound != host) {
        ICRRightCancelTransition(state); [state reconcile]; return;
    }
    if (state.transitionRetryPending) { [state reconcile]; return; }
    [state reconcile];
    if (state.ownsImage && state.overlay.active && state.overlay.superview == host &&
        state.overlay.window == host.window && ICRVisible(state.overlay)) return;
    UIWindow *window = host.window;
    if (!window) return;
    NSUInteger ticket = ++state.transition;
    state.transitionRetryPending = YES;
    state.transitionRetryElement = element;
    state.transitionRetryWindow = window;
    state.transitionRetrySnapshot = snapshot;
    state.transitionRetryGeneration = generation;
    __weak ICRRightState *weakState = state;
    __weak id weakElement = element;
    __weak UIWindow *weakWindow = window;
    static const int waits[] = {0, 32, 150, 400, 1000, 2000};
    for (NSUInteger i = 0; i < sizeof(waits) / sizeof(waits[0]); ++i) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, waits[i] * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            ICRRightState *current = weakState;
            if (!current || ticket != current.transition || !current.transitionRetryPending) return;
            UIView *currentHost = current.host, *currentBound = nil;
            id currentElement = weakElement;
            BOOL valid = currentElement && currentElement == current.element &&
                currentHost && currentHost.window == weakWindow && current.transitionRetryWindow == weakWindow &&
                current.transitionRetrySnapshot == snapshot && ICRRightCurrent == snapshot &&
                current.transitionRetryGeneration == generation && ICRRightGeneration == generation &&
                ICRRightSnapshotAllowed(snapshot) && ICRRightCompactBinding(currentElement, &currentBound) &&
                currentBound == currentHost;
            if (!valid) { ICRRightCancelTransition(current); return; }
            [current reconcile];
            if (current.ownsImage && current.overlay.active && current.overlay.superview == currentHost &&
                current.overlay.window == weakWindow && ICRVisible(current.overlay)) {
                ICRRightCancelTransition(current); return;
            }
            if (i + 1 == sizeof(waits) / sizeof(waits[0])) ICRRightCancelTransition(current);
        });
    }
}
static void ICRRightReconcileHost(UIView *host) {
    if (!host) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ ICRRightReconcileHost(host); }); return;
    }
    [(ICRRightState *)objc_getAssociatedObject(host, &ICRRightStateKey) reconcile];
}
static void ICRRightRefreshElement(id element) {
    if (!NSThread.isMainThread) {
        __weak id weakElement = element;
        dispatch_async(dispatch_get_main_queue(), ^{ ICRRightRefreshElement(weakElement); }); return;
    }
    ICRBinding *minimal = objc_getAssociatedObject(element, &ICRMinimalKey);
    UIView *host = minimal.host, *verified = nil;
    if (!ICRRightCompactBinding(element, &verified) || host != verified) {
        if (host) ICRRightRetire(host, element);
        return;
    }
    ICRRightState *state = objc_getAssociatedObject(host, &ICRRightStateKey);
    if (!state) {
        state = [ICRRightState new]; state.host = host;
        objc_setAssociatedObject(host, &ICRRightStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL changed = state.element != element;
    if (changed) { ICRRightCancelTransition(state); [state restore]; state.element = element; }
    if (changed) ICRRightTransition(state); else [state reconcile];
}
static void ICRRightVisit(BOOL restore) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ ICRRightVisit(restore); }); return;
    }
    for (UIView *host in ICRHosts.allObjects) {
        ICRRightState *state = objc_getAssociatedObject(host, &ICRRightStateKey);
        if (restore) { ICRRightCancelTransition(state); [state restore]; }
        else [state reconcile];
    }
}
static IMP ICRPillLeadingOriginal, ICRPillMinimalOriginal;
static IMP ICRSceneLeadingOriginal, ICRSceneMinimalOriginal, ICRSceneLayoutOriginal;
static id ICRPillLeading(id self, SEL cmd) {
    id result = ((id (*)(id, SEL))ICRPillLeadingOriginal)(self, cmd);
    ICRBind(self, result, ICRShortcut, &ICRLeadingKey);
    ICRRightRefreshElement(self);
    ICRRefreshShortcutScenes(); return result;
}
static id ICRPillMinimal(id self, SEL cmd) {
    id result = ((id (*)(id, SEL))ICRPillMinimalOriginal)(self, cmd);
    ICRBind(self, result, ICRShortcut, &ICRMinimalKey);
    ICRRightRefreshElement(self);
    ICRRefreshShortcutScenes(); return result;
}
static id ICRSceneLeading(id self, SEL cmd) {
    id result = ((id (*)(id, SEL))ICRSceneLeadingOriginal)(self, cmd);
    ICRBind(self, result, ICRLeft, &ICRLeadingKey); return result;
}
static id ICRSceneMinimal(id self, SEL cmd) {
    id result = ((id (*)(id, SEL))ICRSceneMinimalOriginal)(self, cmd);
    ICRBind(self, result, ICRRight, &ICRMinimalKey); return result;
}
static void ICRSceneLayout(id self, SEL cmd) {
    ICRAtomic(^{
        ((void (*)(id, SEL))ICRSceneLayoutOriginal)(self, cmd);
        [(ICRState *)objc_getAssociatedObject(self, &ICRStateKey) reconcile];
    });
}
static BOOL ICRHook(NSString *name, SEL selector, IMP replacement, IMP *original, char result) {
    Class cls = NSClassFromString(name);
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    if (!ICRSignature(method, result, 0)) return NO;
    // Copy an inherited method onto the target class before MSHookMessageEx;
    // never replace UIView's Method or assume an inherited method is local.
    class_addMethod(cls, selector, method_getImplementation(method), method_getTypeEncoding(method));
    MSHookMessageEx(cls, selector, replacement, original);
    return *original != NULL;
}
static volatile int ICRPillImageCheckQueued;
static void ICRSchedulePillHookRetry(void) {
    if (ICRPillRetryQueued || ICRPillHookRetryCount >= 30 ||
        (ICRPillLeadingHookInstalled && ICRPillMinimalHookInstalled)) return;
    ICRPillRetryQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        ICRPillRetryQueued = NO; ++ICRPillHookRetryCount;
        ICRAttemptPillHooks();
    });
}
static void ICRAttemptPillHooks(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ ICRAttemptPillHooks(); });
        return;
    }
    if (ICRPillLeadingHookInstalled && ICRPillMinimalHookInstalled) return;
    Class cls = NSClassFromString(@"SBSystemApertureStatusBarPillElement");
    if (!cls) { ICRSchedulePillHookRetry(); return; }
    SEL leading = @selector(leadingView), minimal = @selector(minimalView);
    Method lm = class_getInstanceMethod(cls, leading), mm = class_getInstanceMethod(cls, minimal);
    if ((lm && !ICRSignature(lm, '@', 0)) || (mm && !ICRSignature(mm, '@', 0))) {
        if (!ICRPillUnsupportedSignatureLogged) {
            ICRPillUnsupportedSignatureLogged = YES;
            NSLog(@"[IslandCanvas] shortcut pill getter signature unsupported; hooks not installed");
        }
        return;
    }
    BOOL missingMethod = !lm || !mm;
    if (lm && !ICRPillLeadingHookInstalled)
        ICRPillLeadingHookInstalled = ICRHook(@"SBSystemApertureStatusBarPillElement", leading,
            (IMP)ICRPillLeading, &ICRPillLeadingOriginal, '@');
    if (mm && !ICRPillMinimalHookInstalled)
        ICRPillMinimalHookInstalled = ICRHook(@"SBSystemApertureStatusBarPillElement", minimal,
            (IMP)ICRPillMinimal, &ICRPillMinimalOriginal, '@');
    if (!ICRPillLeadingHookInstalled || !ICRPillMinimalHookInstalled) {
        if (missingMethod || (lm && mm)) ICRSchedulePillHookRetry();
    }
}
static void ICRPillImageLoaded(const struct mach_header *header) {
    (void)header;
    if (__sync_lock_test_and_set(&ICRPillImageCheckQueued, 1)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        __sync_lock_release(&ICRPillImageCheckQueued);
        ICRAttemptPillHooks();
    });
}
static void ICRVisit(BOOL restore) {
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (restore) [state restore]; else [state reconcile];
    }
}
static void ICRVisitShortcut(BOOL restore) {
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (state.role != ICRShortcut) continue;
        if (restore) [state restore]; else [state reconcile];
    }
}
static void ICRVisitRecordingScenes(BOOL restore) {
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state=objc_getAssociatedObject(host,&ICRStateKey);
        if (!state || (state.role!=ICRLeft && state.role!=ICRRight)) continue;
        BOOL related=ICRHasShortcutForHost(host);
        if (related) state.shortcutRelated=YES;
        if (related || state.shortcutRelated) {
            if (restore) [state restore]; else [state reconcile];
            if (!related) state.shortcutRelated=NO;
        }
    }
}
static void ICRVisitShortcutRelated(BOOL restore) {
    ICRVisitShortcut(restore);
    // Always revisit previously associated scenes, including after pill retirement.
    ICRVisitRecordingScenes(restore);
}
static void ICRRefreshShortcutScenes(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ ICRRefreshShortcutScenes(); });
        return;
    }
    if (ICRShortcutSceneRefreshQueued) return;
    ICRShortcutSceneRefreshQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        ICRShortcutSceneRefreshQueued = NO;
        if (ICRCurrent) ICRVisitShortcutRelated(NO);
    });
}
static NSString *ICRRightMaterialID(NSDictionary *settings) {
    id value = settings[@"recordingRightSelectedID"];
    return [value isKindOfClass:NSString.class] ? value : @"";
}
static BOOL ICRRightAuthorizationAllows(NSDictionary *right, NSDictionary *recording, NSString *uuid) {
    return right && recording && [right[@"recordingRightEnabled"] boolValue] &&
        [recording[@"enabled"] boolValue] && [recording[@"recordingEnabled"] boolValue] && uuid.length != 0;
}
static void ICRRightRevokeCurrent(void) {
    // Separate generation and state: a slow right GIF can never authorize stale
    // frames or delay native restore for the compact slot or legacy left side.
    ++ICRRightGeneration; ICRRightCurrent = nil; ICRRightVisit(YES);
}
static void ICRRightStartReload(void);
static void ICRRightCheckAuthorization(void) {
    if (!ICRRightControlQueue || ICRRightAuthorizationLoading || !ICRRightAuthorizationQueued) return;
    ICRRightAuthorizationQueued = NO; ICRRightAuthorizationLoading = YES;
    NSUInteger generation = ICRRightGeneration; ICRRightSnapshot *snapshot = ICRRightCurrent;
    dispatch_async(ICRRightControlQueue, ^{
        BOOL actor = ICRIsActor();
        NSDictionary *right = actor ? ICRightRead() : nil;
        NSDictionary *recording = actor ? ICReadDecorations() : nil;
        NSString *uuid = ICRRightMaterialID(right);
        BOOL authorized = ICRRightAuthorizationAllows(right, recording, uuid);
        dispatch_async(dispatch_get_main_queue(), ^{
            ICRRightAuthorizationLoading = NO;
            if (ICRAcceptGeneration(generation, ICRRightGeneration) && ICRRightCurrent == snapshot) {
                if (!authorized) ICRRightRevokeCurrent();
                else if (!snapshot || ![uuid isEqualToString:snapshot.identifier] ||
                    ![right isEqualToDictionary:snapshot.rightSettings] ||
                    ![recording isEqualToDictionary:snapshot.recordingSettings]) {
                    if (ICRRetryMissing(ICRRightLoading, ICRRightReloadQueued)) ICRRightReload();
                }
            }
            if (ICRRightAuthorizationQueued) ICRRightCheckAuthorization();
        });
    });
}
static void ICRRightReload(void) {
    ++ICRRightGeneration;
    ICRRightAuthorizationQueued = YES; ICRRightCheckAuthorization();
    if (ICRRightReloadQueued) return;
    ICRRightReloadQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC),
        dispatch_get_main_queue(), ^{ ICRRightStartReload(); });
}
static void ICRRightStartReload(void) {
    if (ICRRightLoading || !ICRRightReloadQueued) return;
    ICRRightReloadQueued = NO; ICRRightLoading = YES;
    NSUInteger generation = ICRRightGeneration;
    dispatch_async(ICRRightQueue, ^{
        @autoreleasepool {
            BOOL actor = ICRIsActor();
            NSDictionary *right = actor ? ICRightRead() : nil;
            NSDictionary *recording = actor ? ICReadDecorations() : nil;
            NSString *uuid = ICRRightMaterialID(right);
            BOOL authorized = ICRRightAuthorizationAllows(right, recording, uuid);
            NSData *data = authorized ? ICDecorationReadMaterial(uuid) : nil;
            ICDecorationAsset *asset = data ? ICDecorationPrepareAsset(uuid, data, ICRRightCachedAsset) : nil;
            if (asset) ICRRightCachedAsset = asset;
            BOOL finalActor = ICRIsActor();
            NSDictionary *finalRight = finalActor ? ICRightRead() : nil;
            NSDictionary *finalRecording = finalActor ? ICReadDecorations() : nil;
            NSString *finalUUID = ICRRightMaterialID(finalRight);
            BOOL finalAuthorized = ICRRightAuthorizationAllows(finalRight, finalRecording, finalUUID);
            NSData *finalData = finalAuthorized ? ICDecorationReadMaterial(finalUUID) : nil;
            BOOL settingsStable = [right isEqualToDictionary:finalRight] &&
                [recording isEqualToDictionary:finalRecording] && [uuid isEqualToString:finalUUID];
            BOOL bytesStable = data && finalData && [data isEqualToData:finalData];
            ICRRightSnapshot *snapshot = authorized && finalAuthorized && settingsStable && bytesStable &&
                ICRFramesValid(asset.frames) ? [[ICRRightSnapshot alloc] initWithRightSettings:right
                    recordingSettings:recording asset:asset] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                ICRRightLoading = NO;
                if (ICRAcceptGeneration(generation, ICRRightGeneration)) {
                    ICRRightCurrent = snapshot; ICRRightVisit(NO);
                    if (!settingsStable || (authorized && !bytesStable)) ICRRightReload();
                }
                if (ICRRightReloadQueued) ICRRightStartReload();
            });
        }
    });
}
static void ICRRightValidateMaterial(void) {
    if (ICRRightValidationLoading) return;
    ICRRightSnapshot *snapshot = ICRRightCurrent;
    NSUInteger generation = ICRRightGeneration;
    if (!snapshot) {
        if (ICRRetryMissing(ICRRightLoading, ICRRightReloadQueued)) ICRRightReload();
        return;
    }
    ICRRightValidationLoading = YES;
    dispatch_async(ICRRightValidationQueue, ^{
        BOOL actor = ICRIsActor();
        NSDictionary *right = actor ? ICRightRead() : nil;
        NSDictionary *recording = actor ? ICReadDecorations() : nil;
        NSString *uuid = ICRRightMaterialID(right);
        BOOL authorized = ICRRightAuthorizationAllows(right, recording, uuid);
        NSData *bytes = authorized && [uuid isEqualToString:snapshot.identifier] ?
            ICDecorationReadMaterial(uuid) : nil;
        BOOL valid = bytes && [bytes isEqualToData:snapshot.material];
        BOOL settingsMatch = [right isEqualToDictionary:snapshot.rightSettings] &&
            [recording isEqualToDictionary:snapshot.recordingSettings];
        dispatch_async(dispatch_get_main_queue(), ^{
            ICRRightValidationLoading = NO;
            if (!ICRAcceptGeneration(generation, ICRRightGeneration) || ICRRightCurrent != snapshot) return;
            if (!authorized) ICRRightRevokeCurrent();
            else if ((!valid || !settingsMatch) && ICRRetryMissing(ICRRightLoading, ICRRightReloadQueued))
                ICRRightReload();
            else if (valid && settingsMatch) ICRRightVisit(NO);
        });
    });
}
static void ICRRevokeCurrent(void) {
    // Main queue only: fence every pending decode, including a completion that
    // read enabled settings just before a notification-free stop was observed.
    ++ICRGeneration;
    ICRCurrent = nil; ICRVisit(YES);
}
static ICDecorationAsset *ICRCachedAsset; // serial ICRQueue, exactly one asset
static void ICRStartReload(void);
static void ICRCheckAuthorization(void) {
    if (!ICRControlQueue || ICRAuthorizationCheckLoading || !ICRAuthorizationCheckQueued) return;
    ICRAuthorizationCheckQueued = NO; ICRAuthorizationCheckLoading = YES;
    NSUInteger generation = ICRGeneration;
    ICRSnapshot *snapshot = ICRCurrent;
    dispatch_async(ICRControlQueue, ^{
        NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;
        NSString *uuid = [settings[@"recordingSelectedID"] isKindOfClass:NSString.class] ?
            settings[@"recordingSelectedID"] : nil;
        BOOL authorized = ICRAuthorizationAllows(settings != nil,
            [settings[@"enabled"] boolValue], [settings[@"recordingEnabled"] boolValue], uuid.length != 0);
        BOOL shortcutSyncMaterial = [settings[@"recordingShortcutSyncMaterial"] boolValue];
        dispatch_async(dispatch_get_main_queue(), ^{
            ICRAuthorizationCheckLoading = NO;
            if (ICRAcceptGeneration(generation, ICRGeneration) && ICRCurrent == snapshot) {
                if (!authorized) ICRRevokeCurrent();
                else if (!shortcutSyncMaterial) {
                    ICRShortcutMaterialRevoked = YES;
                    ICRVisitShortcut(YES);
                }
            }
            if (ICRAuthorizationCheckQueued) ICRCheckAuthorization();
        });
    });
}
static void ICRReload(void) {
    // Invalidate pending results immediately. A separate bounded control queue
    // checks stop authorization so it can restore the native indicator even
    // while a previous large GIF decode occupies ICRQueue.
    ++ICRGeneration;
    ICRAuthorizationCheckQueued = YES; ICRCheckAuthorization();
    if (ICRReloadQueued) return;
    ICRReloadQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC),
        dispatch_get_main_queue(), ^{ ICRStartReload(); });
}
static void ICRStartReload(void) {
    if (ICRLoading || !ICRReloadQueued) return;
    ICRReloadQueued = NO; ICRLoading = YES;
    NSUInteger generation = ICRGeneration;
    dispatch_async(ICRQueue, ^{
        @autoreleasepool {
            NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;
            NSDictionary *compactSettings = ICRNeedsCompactSpeed(settings) ? ICReadSettings() : nil;
            double compactPlaybackSpeed = ICRNeedsCompactSpeed(settings) ?
                [compactSettings[@"speed"] doubleValue] : NAN;
            NSData *data = nil;
            NSString *uuid = settings[@"recordingSelectedID"];
            BOOL enabled = [settings[@"enabled"] boolValue] && [settings[@"recordingEnabled"] boolValue];
            if (!enabled || !uuid.length) {
                // A confirmed stop must not wait behind another GIF's
                // potentially expensive decode. Generation fences this fast
                // revoke against newer explicit settings.
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (ICRAcceptGeneration(generation, ICRGeneration)) {
                        ICRRevokeCurrent();
                    }
                });
            }
            if (enabled && uuid.length) data = ICDecorationReadMaterial(uuid);
            /* Keep the still-authorized current snapshot installed while the
             * candidate is read and fully decoded. ICRVisit(NO) then commits
             * the replacement frames on the main thread; nil/invalid snapshots
             * restore the native host only after that decision is final. */
            ICDecorationAsset *asset = data ? ICDecorationPrepareAsset(uuid, data, ICRCachedAsset) : nil;
            if (asset) ICRCachedAsset = asset; // disable/missing input does not flush the one-entry decode cache
            // Source may change while decoding. Do not install a now-disabled
            // or superseded snapshot even before its notification is delivered.
            NSDictionary *finalSettings = ICRIsActor() ? ICReadDecorations() : nil;
            NSDictionary *finalCompactSettings = ICRNeedsCompactSpeed(settings) ? ICReadSettings() : nil;
            BOOL compactSpeedStable = !ICRNeedsCompactSpeed(settings) ||
                [compactSettings[@"speed"] isEqual:finalCompactSettings[@"speed"]];
            double playbackSpeed = ICRPlaybackSpeed(settings, compactPlaybackSpeed);
            ICRSnapshot *snapshot = [settings isEqual:finalSettings] && compactSpeedStable && ICRFramesValid(asset.frames) ?
                [[ICRSnapshot alloc] initWithSettings:settings asset:asset playbackSpeed:playbackSpeed] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                ICRLoading = NO;
                if (ICRAcceptGeneration(generation, ICRGeneration)) {
                    ICRCurrent = snapshot;
                    ICRShortcutMaterialRevoked = snapshot != nil &&
                        ![snapshot.settings[@"recordingShortcutSyncMaterial"] boolValue];
                    ICRVisit(NO);
                    if (![settings isEqual:finalSettings] || !compactSpeedStable) ICRReload();
                }
                if (ICRReloadQueued) ICRStartReload();
            });
        }
    });
}
static void ICRCleanupInvisibleShortcutHosts(void) {
    // Visibility may change through an unobserved ancestor (hidden/alpha).
    // Retire old effects before the timer's no-I/O/background early return.
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state=objc_getAssociatedObject(host,&ICRStateKey);
        if (!state) continue;
        if (state.role==ICRShortcut && !ICRVisible(host)) [state restoreForVisibility];
        if ((state.role==ICRLeft || state.role==ICRRight) && state.shortcutRelated &&
            !ICRHasShortcutForHost(host)) {
            [state reconcile];
            state.shortcutRelated=NO;
        }
    }
}
static void ICRValidateMaterial(void) {
    ICRCleanupInvisibleShortcutHosts();
    // Keep discovery alive until SpringBoard has realized the private pill
    // class/methods; this is bounded by the hook retry counter and never scans
    // arbitrary views or installs a generic hook.
    ICRAttemptPillHooks();
    // Bounded two-second fallback for lost notifications or silent deletion.
    // Re-read authorization as well as bytes; unchanged old bytes do not bless
    // a now-disabled indicator or stale settings snapshot. Separate serial
    // lanes prevent timer I/O from queueing behind GIF preparation or stop checks.
    // A bound ScreenRecording getter remains eligible for visibility-only
    // reconciliation while SpringBoard is backgrounded. This performs no
    // preference/material I/O and still grants no display permission: reconcile
    // retains the full identity, authorization and hierarchy-visibility gates.
    if (ICRValidationLoading) return;
    if (!ICRForeground && !ICRHasVisibleShortcut()) {
        if (ICRCurrent && ICRHasBoundShortcut() &&
            [ICRCurrent.settings[@"recordingShortcutSyncMaterial"] boolValue])
            ICRVisitShortcut(NO);
        return;
    }
    ICRValidationLoading = YES;
    ICRSnapshot *snapshot = ICRCurrent; NSUInteger generation = ICRGeneration;
    if (!snapshot) {
        // A transient unreadable preference or missing material can leave the
        // current snapshot empty. Poll only the small authorization tuple, and
        // retry a full load only when settings again authorize an attachment.
        dispatch_async(ICRControlQueue, ^{
            NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;
            NSString *uuid = [settings[@"recordingSelectedID"] isKindOfClass:NSString.class] ?
                settings[@"recordingSelectedID"] : nil;
            BOOL authorized = ICRAuthorizationAllows(settings != nil,
                [settings[@"enabled"] boolValue], [settings[@"recordingEnabled"] boolValue], uuid.length != 0);
            dispatch_async(dispatch_get_main_queue(), ^{
                ICRValidationLoading = NO;
                if (!ICRAcceptGeneration(generation, ICRGeneration) || ICRCurrent) return;
                if (!authorized) ICRRevokeCurrent();
                else if (ICRRetryMissing(ICRLoading, ICRReloadQueued)) ICRReload();
            });
        });
        return;
    }
    dispatch_async(ICRValidationQueue, ^{
        @autoreleasepool {
            NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;
            NSString *uuid = [settings[@"recordingSelectedID"] isKindOfClass:NSString.class] ?
                settings[@"recordingSelectedID"] : nil;
            BOOL authorized = ICRAuthorizationAllows(settings != nil,
                [settings[@"enabled"] boolValue], [settings[@"recordingEnabled"] boolValue], uuid.length != 0);
            BOOL sameSelection = [uuid isEqualToString:snapshot.settings[@"recordingSelectedID"]];
            NSData *current = authorized && sameSelection ? ICDecorationReadMaterial(uuid) : nil;
            BOOL valid = current && [current isEqualToData:snapshot.material];
            NSDictionary *compactSettings = ICRNeedsCompactSpeed(settings) ? ICReadSettings() : nil;
            double compactPlaybackSpeed = ICRNeedsCompactSpeed(settings) ?
                [compactSettings[@"speed"] doubleValue] : NAN;
            BOOL playbackSpeedMatch = ICRPlaybackSpeed(settings, compactPlaybackSpeed) == snapshot.playbackSpeed;
            BOOL settingsMatch = [settings isEqualToDictionary:snapshot.settings] && playbackSpeedMatch;
            dispatch_async(dispatch_get_main_queue(), ^{
                ICRValidationLoading = NO;
                if (!ICRAcceptGeneration(generation, ICRGeneration) || ICRCurrent != snapshot) return;
                if (!authorized) {
                    // Stops, unreadable settings and deselection restore native
                    // output immediately; no decode or stale-byte retry needed.
                    ICRRevokeCurrent();
                } else if ((!valid || !settingsMatch) && ICRRetryMissing(ICRLoading, ICRReloadQueued)) {
                    // A live replacement stays visible until its checked,
                    // bounded candidate commits. Timer probes must not restart
                    // a slow in-flight decode on every two-second tick.
                    ICRReload();
                } else if (valid && settingsMatch) {
                    ICRVisitShortcutRelated(NO);
                }
            });
        }
    });
}
static void ICRInstall(void) {
    if (!ICRIsActor()) return;
    ICRHosts = [NSHashTable weakObjectsHashTable];
    ICRQueue = dispatch_queue_create("com.jsxl.islandcanvas.recording.decorations", DISPATCH_QUEUE_SERIAL);
    ICRControlQueue = dispatch_queue_create("com.jsxl.islandcanvas.recording.authorization", DISPATCH_QUEUE_SERIAL);
    ICRValidationQueue = dispatch_queue_create("com.jsxl.islandcanvas.recording.material-validation", DISPATCH_QUEUE_SERIAL);
    ICRRightQueue = dispatch_queue_create("com.jsxl.islandcanvas.recordingright.material", DISPATCH_QUEUE_SERIAL);
    ICRRightControlQueue = dispatch_queue_create("com.jsxl.islandcanvas.recordingright.authorization", DISPATCH_QUEUE_SERIAL);
    ICRRightValidationQueue = dispatch_queue_create("com.jsxl.islandcanvas.recordingright.validation", DISPATCH_QUEUE_SERIAL);
    ICRObservers = [NSMutableArray array];
    ICRForeground = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    // The private pill class may arrive in a later SpringBoard image. Observe
    // Objective-C image loads and retry only its two measured getter hooks;
    // the scene hooks remain installed once here and never broaden to UIView.
    if (!ICRPillLoadObserverInstalled) {
        objc_addLoadImageFunc(ICRPillImageLoaded);
        ICRPillLoadObserverInstalled = YES;
    }
    ICRAttemptPillHooks();
    ICRHook(@"SBSystemApertureSceneElement", @selector(leadingView),
        (IMP)ICRSceneLeading, &ICRSceneLeadingOriginal, '@');
    ICRHook(@"SBSystemApertureSceneElement", @selector(minimalView),
        (IMP)ICRSceneMinimal, &ICRSceneMinimalOriginal, '@');
    ICRHook(@"SBSystemApertureSceneElementAccessoryView", @selector(layoutSubviews),
        (IMP)ICRSceneLayout, &ICRSceneLayoutOriginal, 'v');
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[UIApplicationDidEnterBackgroundNotification]) {
        [ICRObservers addObject:[center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *note) { ICRForeground = NO; ICRVisit(NO); ICRRightVisit(NO); }]];
    }
    [ICRObservers addObject:[center addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            ICRForeground = YES; ICRReload(); ICRRightReload();
        }]];
    notify_register_dispatch(ICDecorationsChangedNotification.UTF8String, &ICRNotifyToken,
        dispatch_get_main_queue(), ^(__unused int token) { ICRReload(); ICRRightReload(); });
    notify_register_dispatch(ICRecordingRightChangedNotification.UTF8String, &ICRRightNotifyToken,
        dispatch_get_main_queue(), ^(__unused int token) { ICRRightReload(); });
    // Shared library events invalidate each independent material snapshot.
    notify_register_dispatch(ICSettingsNotification.UTF8String, &ICRLibraryNotifyToken,
        dispatch_get_main_queue(), ^(__unused int token) { ICRReload(); ICRRightReload(); });
    NSTimer *validation = [NSTimer timerWithTimeInterval:2 repeats:YES block:^(__unused NSTimer *tick) {
        ICRValidateMaterial(); ICRRightValidateMaterial();
    }];
    [NSRunLoop.mainRunLoop addTimer:validation forMode:NSRunLoopCommonModes];
    ICRReload(); ICRRightReload();
}
__attribute__((constructor)) static void ICRConstructor(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        if (!ICRIsActor()) return;
        dispatch_async(dispatch_get_main_queue(), ^{ ICRInstall(); });
    }
}
