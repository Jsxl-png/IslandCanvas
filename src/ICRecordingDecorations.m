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
#import "../Shared/ICShared.h"
#import "../Shared/ICDeviceSupport.h"
#import "../Shared/ICDecorationMedia.h"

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
// SpringBoard may be inactive/background while its identified island remains
// visible over another app. Process activity alone must not revoke that host.
static int ICRPresentationAllowed(int appActive, int visibleHost) {
    return appActive || visibleHost;
}
static double ICRRetryDelay(unsigned failures) {
    if (!failures) return 2.0;
    return failures >= 5 ? 30.0 : (double)(1u << failures);
}
static int ICRSettingsChanged(int beforeReadable, int afterReadable, int equal) {
    // Unreadable is not a change event. Retry it with backoff, not at 40ms.
    return beforeReadable && afterReadable && !equal;
}
static double ICRScale(double value) {
    return isfinite(value) ? fmin(5.0, fmax(0.5, value)) : 1.0;
}
static double ICROffset(double value) {
    return isfinite(value) ? fmin(5.0, fmax(-5.0, value)) : 0.0;
}
static double ICRSideLength(double scale) { return 20.0 * ICRScale(scale); }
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
// A scene host has one authoritative getter slot. Leading wins duplicate
// results unless its getter explicitly began a bounded nil handoff.
static int ICRSceneTakesSlot(int incomingLeading, int sameOtherHost, int otherHandingOver) {
    return incomingLeading || !sameOtherHost || otherHandingOver;
}
static int ICRSceneSlotOwner(int leadingHere, int minimalHere) {
    return leadingHere ? 1 : (minimalHere ? 2 : 0);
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
@class ICRState;
static char ICRStateKey, ICRPortalKey, ICRGeneratedKey, ICRLeadingKey, ICRMinimalKey;
static NSHashTable<UIView *> *ICRHosts;
static dispatch_queue_t ICRQueue;
static BOOL ICRForeground, ICRLoading, ICRReloadQueued;
static NSUInteger ICRGeneration;
static int ICRNotifyToken = -1, ICRLibraryNotifyToken = -1;
static BOOL ICRValidationLoading;
static NSDictionary *ICRLastSettings; // main queue, last completed readable source
static NSUInteger ICRReadFailures;
static CFTimeInterval ICRNextValidation;
static NSMutableArray *ICRObservers;
static BOOL ICRVisible(UIView *view);
// Bounded, fixed-reason diagnostics: no UUIDs, paths, image data or user settings.
static void ICRReport(NSString *reason) {
    static NSMutableDictionary<NSString *, NSNumber *> *counts;
    if (!NSThread.isMainThread) return;
    if (!counts) counts = [NSMutableDictionary dictionary];
    NSUInteger count = [counts[reason] unsignedIntegerValue];
    if (count >= 3) return;
    counts[reason] = @(count + 1);
    NSLog(@"[IslandCanvas recording] %@", reason);
}

@interface ICRSnapshot : NSObject
@property(nonatomic, readonly, copy) NSDictionary *settings;
@property(nonatomic, readonly, strong) ICDecorationFrames *frames;
@property(nonatomic, readonly, copy) NSData *material;
@property(nonatomic, readonly, strong) ICDecorationAsset *asset;
- (instancetype)initWithSettings:(NSDictionary *)settings asset:(ICDecorationAsset *)asset;
@end
@implementation ICRSnapshot
- (instancetype)initWithSettings:(NSDictionary *)settings asset:(ICDecorationAsset *)asset {
    if ((self = [super init])) {
        _settings = [settings copy]; _asset = asset; _frames = asset.frames; _material = asset.material;
    }
    return self;
}
@end
static ICRSnapshot *ICRCurrent;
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
@property(nonatomic, weak) UIImage *transparentSource;
@property(nonatomic) UIViewContentMode savedContentMode;
- (void)restore;
- (void)reconcile;
- (void)reconcileNow;
- (void)restoreNow;
@property(nonatomic) BOOL retryingTransition;
@property(nonatomic) NSUInteger transition;
@end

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
static void ICRObservedLayout(id object, SEL selector) {
    struct objc_super s = ICRSuper(object);
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&s, selector);
    [(ICRState *)objc_getAssociatedObject(object, &ICRStateKey) reconcile];
}
// Bounded follow-up for the window/portal handover. Never capture the old
// presentation; every retry resolves identity, host and current settings again.
static void ICRTransition(ICRState *state) {
    if (!state || state.busy || !NSThread.isMainThread) return;
    [state reconcile];
    if (!state.host.window || !state.element || !ICRCurrent ||
        !ICRPresentationAllowed(ICRForeground, ICRVisible(state.host))) return;
    NSUInteger ticket = ++state.transition;
    __weak ICRState *weak = state;
    __weak id element = state.element;
    __weak UIWindow *window = state.host.window;
    for (int i = 0; i < 3; ++i) {
        int64_t wait = (i == 0 ? 0 : i == 1 ? 32 : 150) * NSEC_PER_MSEC;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,wait),dispatch_get_main_queue(), ^{
            ICRState *now = weak;
            if (now && ticket == now.transition && element && element == now.element && window &&
                now.host.window == window && ICRCurrent &&
                ICRPresentationAllowed(ICRForeground, ICRVisible(now.host))) {
                now.retryingTransition = YES;
                [now reconcile];
                now.retryingTransition = NO;
            }
        });
    }
}
static void ICRObservedMove(id object, SEL selector) {
    struct objc_super s = ICRSuper(object);
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&s, selector);
    ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
    ICRTransition(state);
    ICRPortal *portal = objc_getAssociatedObject(object, &ICRPortalKey);
    ICRTransition(portal.owner);
}
static void ICRObservedImage(id object, SEL selector, UIImage *image) {
    struct objc_super s = ICRSuper(object);
    ((void (*)(struct objc_super *, SEL, id))objc_msgSendSuper)(&s, selector, image);
    if (!NSThread.isMainThread) return;
    ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
    if (state && !state.writingImage) {
        state.savedImage = ((UIImageView *)object).image;
        state.ownsImage = NO;
        // Capture native writes even when overlay insertion re-enters layout.
        if (!state.busy) [state reconcile];
    }
}
static void ICRObservedClips(id object, SEL selector, BOOL clips) {
    struct objc_super s = ICRSuper(object);
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&s, selector, clips);
    if (!NSThread.isMainThread) return;
    ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
    if (state && !state.writingClips) {
        state.savedClips = ((UIView *)object).clipsToBounds; state.ownsClips = NO;
        if (!state.busy) [state reconcile];
    }
}
static void ICRObservedHidden(id object, SEL selector, BOOL hidden) {
    struct objc_super s = ICRSuper(object);
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&s, selector, hidden);
    if (!NSThread.isMainThread) return;
    ICRState *state = objc_getAssociatedObject(object, &ICRStateKey);
    if (!state.busy && !state.mutating) [state reconcile];
    ICRPortal *portal = objc_getAssociatedObject(object, &ICRPortalKey);
    if (portal && !portal.writingHidden) {
        portal.savedHidden = ((UIView *)object).hidden; portal.ownsHidden = NO;
        if (!portal.owner.busy) [portal.owner reconcile];
    }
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
    if (!self.retryingTransition) ++self.transition;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try { [self restoreNow]; }
    @finally { [CATransaction commit]; }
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
    @finally { [CATransaction commit]; }
}
- (void)reconcileNow {
    UIView *host = self.host; BOOL scene = self.role != ICRShortcut;
    id expectedElement = self.element; ICRRole expectedRole = self.role;
    ICRSnapshot *expectedSnapshot = ICRCurrent;
    NSDictionary *settings = expectedSnapshot.settings;
    ICRBinding *l = objc_getAssociatedObject(self.element, &ICRLeadingKey);
    ICRBinding *r = objc_getAssociatedObject(self.element, &ICRMinimalKey);
    BOOL identity = self.element && ICRMatches(self.element, scene) &&
        (scene ? (ICRSceneSlotOwner(l.host == host, r.host == host) ==
                    (self.role == ICRLeft ? 1 : 2)) :
                 (l.host == host || r.host == host));
    if (scene) {
        identity = identity &&
            ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView");
    }
    if (!ICRGate([settings[@"enabled"] boolValue], [settings[@"recordingEnabled"] boolValue],
        ICRCurrent.frames != nil, identity,
        ICRPresentationAllowed(ICRForeground, ICRVisible(host)), ICRVisible(host))) {
        [self restore]; return;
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
    overlay.playbackSpeed = [settings[@"recordingPlaybackSpeed"] doubleValue];
    overlay.alpha = MAX(.25, [settings[@"recordingOpacity"] doubleValue]);
    if (overlay.frames != ICRCurrent.frames) overlay.frames = ICRCurrent.frames;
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
        self.role == expectedRole, ICRCurrent == expectedSnapshot,
        ICRPresentationAllowed(ICRForeground, ICRVisible(host)))) {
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
        self.role == expectedRole, ICRCurrent == expectedSnapshot,
        ICRPresentationAllowed(ICRForeground, ICRVisible(host))))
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
    ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
    if (state && state.element == element) {
        [state restore]; state.element = nil;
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
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        ICRBinding *old = objc_getAssociatedObject(element, slot);
        UIView *host = [result isKindOfClass:UIView.class] ? result : nil;
        BOOL scene = role != ICRShortcut;
        BOOL match = host && ICRMatches(element, scene) &&
            (scene ? ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView") :
                     [host isKindOfClass:UIImageView.class]);
        // A nil result gets one short lease, only for output we still own.
        // Repeated nil getters never renew it; a real result replaces its token.
        if (!result && old.host && ICRCurrent &&
            ICRPresentationAllowed(ICRForeground, ICRVisible(old.host)) && ICRMatches(element, scene)) {
            ICRState *prior = objc_getAssociatedObject(old.host, &ICRStateKey);
            BOOL owns = scene ? (prior.portal.owner == prior && prior.portal.ownsHidden &&
                objc_getAssociatedObject(prior.portal.view, &ICRPortalKey) == prior.portal &&
                prior.portal.view.hidden && prior.portal.view.superview == old.host &&
                ICRUniquePortal(old.host) == prior.portal.view) :
                (prior.ownsImage && [old.host isKindOfClass:UIImageView.class] &&
                 ((UIImageView *)old.host).image == prior.transparent);
            if (prior.element == element && prior.role == role && !prior.pendingRestore && owns &&
                prior.overlay.owner == prior && prior.overlay.active && prior.overlay.frames &&
                prior.overlay.superview == old.host && ICRVisible(prior.overlay)) {
                if (old.handingOver) return;
                old.handingOver = YES;
                __weak id weakElement = element;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 140 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    id current = weakElement;
                    if (!current || objc_getAssociatedObject(current, slot) != old) return;
                    [CATransaction begin]; [CATransaction setDisableActions:YES];
                    @try {
                        // The object token is checked BEFORE any mutation or restore.
                        if (objc_getAssociatedObject(old.host, &ICRStateKey) != prior ||
                            prior.element != current || prior.role != role) {
                            objc_setAssociatedObject(current, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            return;
                        }
                        const void *other = slot == &ICRLeadingKey ? &ICRMinimalKey : &ICRLeadingKey;
                        ICRBinding *successor = objc_getAssociatedObject(current, other);
                        if (successor.host == old.host && !successor.handingOver) {
                            objc_setAssociatedObject(current, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            [prior reconcile];
                        } else ICRRetire(old.host, current);
                    } @finally { [CATransaction commit]; }
                });
                return;
            }
        }
        if (!match) {
            if (old.host) ICRRetire(old.host, element);
            // A reused return value must lose its OLD identity, not just pixels.
            ICRState *stale = objc_getAssociatedObject(host, &ICRStateKey);
            ICRRetire(host, stale.element);
            if (objc_getAssociatedObject(element, slot) == old)
                objc_setAssociatedObject(element, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        // Reject a duplicate minimal getter before allocating/publishing a token.
        // A previously distinct minimal host still has to retire its own lease.
        if (scene && slot == &ICRMinimalKey) {
            ICRBinding *leading = objc_getAssociatedObject(element, &ICRLeadingKey);
            if (leading.host == host && !ICRSceneTakesSlot(NO, YES, leading.handingOver)) {
                if (old.host && old.host != host) ICRRetire(old.host, element);
                if (old && objc_getAssociatedObject(element, slot) == old)
                    objc_setAssociatedObject(element, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                return;
            }
        }
        // Stable getters retain their binding object, not a fresh rebind each layout.
        ICRBinding *binding = old.host == host && !old.handingOver ? old : [ICRBinding new];
        binding.host = host;
        if (binding != old)
            objc_setAssociatedObject(element, slot, binding, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (old.host && old.host != host) ICRRetire(old.host, element);
        if (objc_getAssociatedObject(element, slot) != binding) return;
        ICRState *previous = objc_getAssociatedObject(host, &ICRStateKey);
        if (previous.element && previous.element != element) ICRRetire(host, previous.element);
        if (objc_getAssociatedObject(element, slot) != binding) return;
        if (scene) {
            const void *other = slot == &ICRLeadingKey ? &ICRMinimalKey : &ICRLeadingKey;
            ICRBinding *otherBinding = objc_getAssociatedObject(element, other);
            if (otherBinding.host == host) {
                if (!ICRSceneTakesSlot(slot == &ICRLeadingKey, YES, otherBinding.handingOver)) {
                    // Minimal cannot steal a live leading host or change its role.
                    objc_setAssociatedObject(element, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    return;
                }
                // Invalidate the old nil callback in the same transaction.
                objc_setAssociatedObject(element, other, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        if (!ICRObserve(host, scene ? 2 : 1)) {
            ICRState *stale = objc_getAssociatedObject(host, &ICRStateKey);
            ICRRetire(host, stale.element);
            if (objc_getAssociatedObject(element, slot) == binding)
                objc_setAssociatedObject(element, slot, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        if (objc_getAssociatedObject(element, slot) != binding) return;
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (!state) {
            state = [ICRState new]; state.host = host;
            objc_setAssociatedObject(host, &ICRStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [ICRHosts addObject:host];
        }
        BOOL changed = state.element != element || state.role != role;
        if (state.busy) {
            if (!changed && !state.pendingRestore) return;
            // Do not retarget a state whose native setter is still on the stack.
            // Let that transaction restore first, then retry only this exact token.
            [state restore];
            __weak id weakElement = element; __weak UIView *weakHost = host;
            dispatch_async(dispatch_get_main_queue(), ^{
                id current = weakElement; UIView *currentHost = weakHost;
                if (!current || !currentHost || objc_getAssociatedObject(current, slot) != binding ||
                    binding.host != currentHost || binding.handingOver) return;
                ICRBind(current, currentHost, role, slot);
            });
            return;
        }
        BOOL ownsOutput = scene ? (state.portal.owner == state && state.portal.ownsHidden &&
            objc_getAssociatedObject(state.portal.view, &ICRPortalKey) == state.portal &&
            state.portal.view.hidden && state.portal.view.superview == host &&
            ICRUniquePortal(host) == state.portal.view) :
            (state.ownsImage && [host isKindOfClass:UIImageView.class] &&
             ((UIImageView *)host).image == state.transparent);
        BOOL keepFrameForSameVisibleHost = changed && state.element == element && state.host == host &&
            !state.pendingRestore && state.overlay.owner == state && state.overlay.active && state.overlay.frames &&
            state.overlay.superview == host && ICRVisible(state.overlay) && ownsOutput && ICRCurrent &&
            ICRPresentationAllowed(ICRForeground, ICRVisible(host));
        if (changed && !keepFrameForSameVisibleHost) [state restore];
        if (objc_getAssociatedObject(element, slot) != binding) return;
        state.element = element; state.role = role;
        if (changed) ICRTransition(state); else [state reconcile];
    } @finally { [CATransaction commit]; }
}
static IMP ICRPillLeadingOriginal, ICRPillMinimalOriginal;
static IMP ICRSceneLeadingOriginal, ICRSceneMinimalOriginal, ICRSceneLayoutOriginal;
static id ICRPillLeading(id self, SEL cmd) {
    id result = ((id (*)(id, SEL))ICRPillLeadingOriginal)(self, cmd);
    ICRBind(self, result, ICRShortcut, &ICRLeadingKey); return result;
}
static id ICRPillMinimal(id self, SEL cmd) {
    id result = ((id (*)(id, SEL))ICRPillMinimalOriginal)(self, cmd);
    ICRBind(self, result, ICRShortcut, &ICRMinimalKey); return result;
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
    ((void (*)(id, SEL))ICRSceneLayoutOriginal)(self, cmd);
    [(ICRState *)objc_getAssociatedObject(self, &ICRStateKey) reconcile];
}
static unsigned ICRInstalledHooks;
static BOOL ICRHook(NSString *name, SEL selector, IMP replacement, IMP *original, char result) {
    Class cls = NSClassFromString(name);
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    if (!ICRSignature(method, result, 0)) {
        ICRReport(@"hook-signature-unavailable"); return NO;
    }
    // Copy an inherited method onto the target class before MSHookMessageEx;
    // never replace UIView's Method or assume an inherited method is local.
    class_addMethod(cls, selector, method_getImplementation(method), method_getTypeEncoding(method));
    MSHookMessageEx(cls, selector, replacement, original);
    if (*original) ++ICRInstalledHooks;
    else ICRReport(@"hook-original-unavailable");
    return *original != NULL;
}
static void ICRVisit(BOOL restore) {
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (restore) [state restore]; else [state reconcile];
    }
}
static ICDecorationAsset *ICRCachedAsset; // serial ICRQueue, exactly one asset
static void ICRStartReload(void);
static void ICRReload(void) {
    // Invalidate pending results, not a still-valid presentation. The BG
    // preflight below revokes actual disable/selection/byte changes BEFORE
    // decoding. Numeric-only events retain the same frames and native lease.
    ++ICRGeneration;
    if (ICRReloadQueued) return;
    ICRReloadQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC),
        dispatch_get_main_queue(), ^{ ICRStartReload(); });
}
static void ICRStartReload(void) {
    if (ICRLoading || !ICRReloadQueued) return;
    ICRReloadQueued = NO; ICRLoading = YES;
    NSUInteger generation = ICRGeneration;
    ICRSnapshot *previous = ICRCurrent;
    dispatch_async(ICRQueue, ^{
        @autoreleasepool {
            NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;
            NSData *data = nil;
            NSString *uuid = settings[@"recordingSelectedID"];
            BOOL enabled = [settings[@"enabled"] boolValue] && [settings[@"recordingEnabled"] boolValue];
            BOOL sameSelection = enabled && [uuid isEqualToString:previous.asset.identifier];
            if (!sameSelection) dispatch_async(dispatch_get_main_queue(), ^{
                if (ICRAcceptGeneration(generation, ICRGeneration)) { ICRCurrent = nil; ICRVisit(YES); }
            });
            if (enabled && uuid.length) data = ICDecorationReadMaterial(uuid);
            BOOL same = sameSelection && [data isEqualToData:previous.material];
            if (!same) dispatch_async(dispatch_get_main_queue(), ^{
                if (ICRAcceptGeneration(generation, ICRGeneration)) {
                    ICRCurrent = nil; ICRVisit(YES);
                }
            });
            ICDecorationAsset *asset = data ? ICDecorationPrepareAsset(uuid, data, ICRCachedAsset) : nil;
            BOOL assetValid = ICRFramesValid(asset.frames);
            // Failed decodes must not poison the one-entry cache forever.
            if (assetValid) ICRCachedAsset = asset;
            // Source may change while decoding. Do not install a now-disabled
            // or superseded snapshot even before its notification is delivered.
            NSDictionary *finalSettings = ICRIsActor() ? ICReadDecorations() : nil;
            BOOL stableSettings = settings && finalSettings && [settings isEqual:finalSettings];
            BOOL changedSettings = ICRSettingsChanged(settings != nil, finalSettings != nil,
                [settings isEqual:finalSettings]);
            ICRSnapshot *snapshot = stableSettings && enabled && assetValid ?
                [[ICRSnapshot alloc] initWithSettings:settings asset:asset] : nil;
            BOOL complete = stableSettings && (!enabled || !uuid.length || assetValid);
            dispatch_async(dispatch_get_main_queue(), ^{
                ICRLoading = NO;
                if (ICRAcceptGeneration(generation, ICRGeneration)) {
                    ICRLastSettings = finalSettings;
                    ICRCurrent = snapshot; ICRVisit(NO);
                    ICRReadFailures = complete ? 0 : MIN(ICRReadFailures + 1, (NSUInteger)5);
                    ICRNextValidation = CACurrentMediaTime() + ICRRetryDelay((unsigned)ICRReadFailures);
                    if (!settings || !finalSettings) ICRReport(@"source-read-unavailable; recovery scheduled");
                    else if (enabled && uuid.length && !data) ICRReport(@"material-read-unavailable; recovery scheduled");
                    else if (enabled && uuid.length && !assetValid) ICRReport(@"material-decode-unavailable; recovery scheduled");
                    // Only two readable, different snapshots justify fast catch-up.
                    if (changedSettings) ICRReload();
                }
                if (ICRReloadQueued) ICRStartReload();
            });
        }
    });
}
static BOOL ICRHasVisibleHost(void) {
    for (UIView *host in ICRHosts.allObjects) {
        ICRState *state = objc_getAssociatedObject(host, &ICRStateKey);
        if (state.element && ICRMatches(state.element, state.role != ICRShortcut) && ICRVisible(host)) return YES;
    }
    return NO;
}
static void ICRValidateMaterial(void) {
    // Recover even when there is no snapshot, and read the settings as well as
    // bytes so a lost enable/selection notification cannot strand either role.
    // No ImageIO/decoding here. Failures retry at 2/4/8/16/30s, never at 40ms.
    if (ICRValidationLoading || ICRLoading || ICRReloadQueued ||
        !ICRPresentationAllowed(ICRForeground, ICRHasVisibleHost()) ||
        CACurrentMediaTime() < ICRNextValidation) return;
    ICRValidationLoading = YES;
    ICRNextValidation = CACurrentMediaTime() + 2;
    ICRSnapshot *snapshot = ICRCurrent;
    NSDictionary *lastSettings = ICRLastSettings;
    NSUInteger generation = ICRGeneration;
    dispatch_async(ICRQueue, ^{
        @autoreleasepool {
            NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;
            BOOL sameSettings = settings && [settings isEqual:lastSettings];
            NSData *current = snapshot && sameSettings ?
                ICDecorationReadMaterial(snapshot.settings[@"recordingSelectedID"]) : nil;
            BOOL valid = sameSettings && (!snapshot || (current && [current isEqualToData:snapshot.material]));
            BOOL needsMaterial = !snapshot && [settings[@"enabled"] boolValue] &&
                [settings[@"recordingEnabled"] boolValue] && [settings[@"recordingSelectedID"] length];
            dispatch_async(dispatch_get_main_queue(), ^{
                ICRValidationLoading = NO;
                if (ICRAcceptGeneration(generation, ICRGeneration) && ICRCurrent == snapshot &&
                    (!valid || needsMaterial)) ICRReload();
            });
        }
    });
}
static void ICRInstall(void) {
    if (!ICRIsActor()) return;
    ICRHosts = [NSHashTable weakObjectsHashTable];
    ICRQueue = dispatch_queue_create("com.jsxl.islandcanvas.recording.decorations", DISPATCH_QUEUE_SERIAL);
    ICRObservers = [NSMutableArray array];
    ICRForeground = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    // Five measured recording entry points. No mic/camera, generic container,
    // album, process enumeration, hierarchy scan or global view hooks.
    ICRHook(@"SBSystemApertureStatusBarPillElement", @selector(leadingView),
        (IMP)ICRPillLeading, &ICRPillLeadingOriginal, '@');
    ICRHook(@"SBSystemApertureStatusBarPillElement", @selector(minimalView),
        (IMP)ICRPillMinimal, &ICRPillMinimalOriginal, '@');
    ICRHook(@"SBSystemApertureSceneElement", @selector(leadingView),
        (IMP)ICRSceneLeading, &ICRSceneLeadingOriginal, '@');
    ICRHook(@"SBSystemApertureSceneElement", @selector(minimalView),
        (IMP)ICRSceneMinimal, &ICRSceneMinimalOriginal, '@');
    ICRHook(@"SBSystemApertureSceneElementAccessoryView", @selector(layoutSubviews),
        (IMP)ICRSceneLayout, &ICRSceneLayoutOriginal, 'v');
    NSLog(@"[IslandCanvas recording] hook-count=%u/5", ICRInstalledHooks);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[UIApplicationDidEnterBackgroundNotification]) {
        [ICRObservers addObject:[center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *note) {
                ICRForeground = NO;
                // Do not confuse SpringBoard backgrounding with removal of an
                // already visible recording island. Hidden/detached hosts still
                // restore through their own visibility/window/identity checks.
                ICRVisit(NO);
            }]];
    }
    [ICRObservers addObject:[center addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            ICRForeground = YES; ICRReload();
        }]];
    uint32_t sourceStatus = notify_register_dispatch(ICDecorationsChangedNotification.UTF8String, &ICRNotifyToken,
        dispatch_get_main_queue(), ^(__unused int token) { ICRReload(); });
    if (sourceStatus != NOTIFY_STATUS_OK) {
        ICRNotifyToken = -1; ICRReport(@"source-notify-unavailable; polling enabled");
    }
    // Shared library events invalidate material, never supply decoration config.
    uint32_t libraryStatus = notify_register_dispatch(ICSettingsNotification.UTF8String, &ICRLibraryNotifyToken,
        dispatch_get_main_queue(), ^(__unused int token) { ICRReload(); });
    if (libraryStatus != NOTIFY_STATUS_OK) {
        ICRLibraryNotifyToken = -1; ICRReport(@"library-notify-unavailable; polling enabled");
    }
    NSTimer *validation = [NSTimer timerWithTimeInterval:2 repeats:YES block:^(__unused NSTimer *tick) {
        ICRValidateMaterial();
    }];
    [NSRunLoop.mainRunLoop addTimer:validation forMode:NSRunLoopCommonModes];
    ICRReload();
}
__attribute__((constructor)) static void ICRConstructor(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        if (!ICRIsActor()) return;
        dispatch_async(dispatch_get_main_queue(), ^{ ICRInstall(); });
    }
}
