/* SPDX-License-Identifier: MIT
 * Independent album decoration runtime. No source preferences or media probes.
 * Hooks are main-thread only; a root/nonce/lease-validated bridge is mandatory.
 */
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>
#import <mach-o/dyld.h>
#import <notify.h>
#import <unistd.h>
#import <limits.h>
#import <math.h>
#import <string.h>
#import <stdlib.h>
#import "../Shared/ICShared.h"
#import "../Shared/ICDeviceSupport.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICDecorationMedia.h"
#import "ICDecorationBridge.h"

// BEGIN PORTABLE ALBUM HELPERS (production code, executed by local C tests)
static int ICADActor(const char *bundle, const char *process, const char *path,
                     unsigned realUID, unsigned effectiveUID, long major) {
    if (!path || path[0] != '/') return 0;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    return major >= 16 && realUID == 501 && effectiveUID == 501 && bundle && process &&
        !strcmp(bundle, "com.apple.MediaRemoteUI") && !strcmp(process, "MediaRemoteUI") &&
        !strcmp(base, "MediaRemoteUI");
}
static int ICADRect(double x, double y, double w, double h) {
    return isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && w > 0 && h > 0;
}
static int ICADSquare(double w, double h) {
    return ICADRect(0, 0, w, h) && fabs(w - h) < .5;
}
static int ICADCompact(double w, double h) {
    return ICADRect(0, 0, w, h) && w <= 50 && h <= 30;
}
static int ICADSide(double center, double origin, double width) {
    if (!isfinite(center) || !isfinite(origin) || !isfinite(width) || width <= 0 ||
        center < origin || center > origin + width) return 0;
    double middle = origin + width / 2;
    return center < middle ? -1 : (center > middle ? 1 : 0);
}
static int ICADRole(const char *name, const char *parent) {
    if (!name || !parent) return 0;
    if (!strcmp(parent, "rotater") && (!strcmp(name, "front") || !strcmp(name, "back"))) return 1;
    if (!strcmp(parent, "front") && !strcmp(name, "albumart-front")) return 2;
    if (!strcmp(parent, "back") && !strcmp(name, "albumart-back")) return -2;
    return 0;
}
static int ICADVisit(unsigned depth, unsigned atDepth, unsigned total) {
    return depth <= 7 && atDepth < 20 && total < 160;
}
static double ICADSpin(int enabled, int album, int rotation, int direction, double speed, int back) {
    if (!enabled || !album || !rotation || (direction != -1 && direction != 1) ||
        !isfinite(speed) || speed < .1 || speed > 3) return 0;
    return (back ? -direction : direction) * speed;
}
static int ICADLease(double wall, double published, double monotonic, double deadline) {
    double age = wall - published;
    return isfinite(wall) && isfinite(published) && published > 0 &&
        isfinite(age) && age >= 0 && age <= 6 && isfinite(monotonic) &&
        isfinite(deadline) && deadline > 0 && monotonic < deadline;
}
static int ICADTicket(unsigned long generation, unsigned long current, int sameID) {
    return generation == current && sameID;
}
typedef struct {
    double publishedAt, deadline;
    int exhausted;
} ICADLeaseHistory;
static void ICADHistoryReset(ICADLeaseHistory *history) {
    *history = (ICADLeaseHistory){0};
}
static void ICADHistoryRevoke(ICADLeaseHistory *history, double wall, double monotonic) {
    // Presentation revocation must not erase this request epoch's tombstone.
    if (history->publishedAt > 0 &&
        !ICADLease(wall, history->publishedAt, monotonic, history->deadline))
        history->exhausted = 1;
}
static int ICADHistoryFresh(const ICADLeaseHistory *history, int hasConfiguration,
                            double wall, double monotonic) {
    return hasConfiguration && !history->exhausted &&
        ICADLease(wall, history->publishedAt, monotonic, history->deadline);
}
static int ICADHistoryAdmit(ICADLeaseHistory *history, double wall, double published,
                            double monotonic, double verifiedDeadline) {
    if (!isfinite(wall) || !isfinite(published) || published <= 0 ||
        !isfinite(monotonic) || !isfinite(verifiedDeadline) ||
        !isfinite(wall - published) || published < history->publishedAt) return 0;
    double deadline = fmin(verifiedDeadline, monotonic + fmin(6, 6 - (wall - published)));
    if (published > history->publishedAt) {
        // A newer verified publication supersedes all older ones, even if its
        // budget expired during decoding. Retain that exhausted tombstone too.
        history->publishedAt = published; history->deadline = deadline;
        history->exhausted = 0;
    } else {
        // Equal publications may shorten, never recreate or extend, a lease.
        history->deadline = fmin(history->deadline, deadline);
    }
    ICADHistoryRevoke(history, wall, monotonic);
    return !history->exhausted;
}
// END PORTABLE ALBUM HELPERS

static NSString * const ICADRotationKey = @"com.jsxl.islandcanvas.album.rotation";
static NSString * const ICADContentsKey = @"com.jsxl.islandcanvas.album.contents";
static NSString * const ICADAnimationOwnerKey = @"icAlbumDecorationOwner";
static char ICADStateKey, ICADLayerKey;
static NSHashTable *ICADStates, *ICADOwnedLayers;
static Class ICADArtworkClass, ICADPackageClass, ICADWindowClass;
static IMP ICADLayoutOriginal, ICADPackageOriginal, ICADImageOriginal, ICADMoveOriginal;
static NSDictionary *ICADConfiguration;
static ICDecorationFrames *ICADFrames;
static NSString *ICADRequestID;
static NSUInteger ICADGeneration, ICADLeaseToken;
static ICADLeaseHistory ICADHistory;
static CFTimeInterval ICADAnimationEpoch;
static dispatch_queue_t ICADQueue;
static BOOL ICADReady, ICADReading, ICADReadAgain;
static void ICADRead(void);
static void ICADRestoreAll(void);
static void ICADRefresh(void);

@interface ICADLayerSnapshot : NSObject
@property(nonatomic, weak) CALayer *layer;
@property(nonatomic, weak) UIView *clipView;
@property(nonatomic, copy) NSString *token;
@property(nonatomic) BOOL hasTransform, hasRadius, hasMasks, hasClips, hasContents;
@property(nonatomic) CATransform3D originalTransform, appliedTransform;
@property(nonatomic) CGFloat originalRadius, appliedRadius;
@property(nonatomic) BOOL originalMasks, appliedMasks, originalClips, appliedClips;
@property(nonatomic, strong) id originalContents, appliedContents;
- (void)restore;
@end
@implementation ICADLayerSnapshot
- (instancetype)init {
    if ((self = [super init])) _token = NSUUID.UUID.UUIDString;
    return self;
}
- (void)restore {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    // Compare-and-restore: never overwrite a system value changed since apply.
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (NSString *key in @[ICADRotationKey, ICADContentsKey]) {
        CAAnimation *animation = [layer animationForKey:key];
        if ([[animation valueForKey:ICADAnimationOwnerKey] isEqual:self.token])
            [layer removeAnimationForKey:key];
    }
    if (self.hasTransform && CATransform3DEqualToTransform(layer.transform, self.appliedTransform))
        layer.transform = self.originalTransform;
    if (self.hasRadius && layer.cornerRadius == self.appliedRadius) layer.cornerRadius = self.originalRadius;
    if (self.hasMasks && layer.masksToBounds == self.appliedMasks) layer.masksToBounds = self.originalMasks;
    UIView *view = self.clipView;
    if (self.hasClips && view && view.layer == layer && view.clipsToBounds == self.appliedClips)
        view.clipsToBounds = self.originalClips;
    if (self.hasContents && layer.contents == self.appliedContents) layer.contents = self.originalContents;
    objc_setAssociatedObject(layer, &ICADLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [ICADOwnedLayers removeObject:layer];
    [CATransaction commit];
}
@end

@interface ICADState : NSObject
@property(nonatomic, weak) UIView *root;
@property(nonatomic, strong) NSMutableArray<ICADLayerSnapshot *> *snapshots;
@property(nonatomic) NSUInteger hookDepth;
- (void)restore;
@end
@implementation ICADState
- (instancetype)init {
    if ((self = [super init])) _snapshots = [NSMutableArray array];
    return self;
}
- (void)restore {
    // Registry, not tree matching: detached, renamed and non-square layers too.
    for (ICADLayerSnapshot *snapshot in self.snapshots) [snapshot restore];
    [self.snapshots removeAllObjects];
}
- (void)dealloc {
    NSArray *snapshots = [_snapshots copy];
    dispatch_block_t cleanup = ^{ for (ICADLayerSnapshot *snapshot in snapshots) [snapshot restore]; };
    if (NSThread.isMainThread) cleanup(); else dispatch_async(dispatch_get_main_queue(), cleanup);
}
@end

static ICADState *ICADStateFor(UIView *root, BOOL create) {
    ICADState *state = objc_getAssociatedObject(root, &ICADStateKey);
    if (!state && create) {
        state = [ICADState new]; state.root = root;
        objc_setAssociatedObject(root, &ICADStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [ICADStates addObject:state];
    }
    return state;
}
static ICADLayerSnapshot *ICADOwn(ICADState *state, CALayer *layer) {
    ICADLayerSnapshot *snapshot = objc_getAssociatedObject(layer, &ICADLayerKey);
    if (!snapshot) {
        snapshot = [ICADLayerSnapshot new]; snapshot.layer = layer;
        objc_setAssociatedObject(layer, &ICADLayerKey, snapshot, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [state.snapshots addObject:snapshot]; [ICADOwnedLayers addObject:layer];
    }
    return snapshot;
}
static void ICADRestoreAll(void) {
    // Independent weak layer registry is not bounded by the discovery budget.
    for (CALayer *layer in ICADOwnedLayers.allObjects)
        [(ICADLayerSnapshot *)objc_getAssociatedObject(layer, &ICADLayerKey) restore];
    for (ICADState *state in ICADStates.allObjects) [state restore];
}
static void ICADRevoke(void) {
    ICADRestoreAll(); ICADConfiguration = nil; ICADFrames = nil;
    ICADHistoryRevoke(&ICADHistory, NSDate.date.timeIntervalSince1970, CACurrentMediaTime());
    ++ICADLeaseToken;
}
static BOOL ICADFresh(void) {
    return ICADHistoryFresh(&ICADHistory, ICADConfiguration != nil,
                            NSDate.date.timeIntervalSince1970, CACurrentMediaTime());
}

static BOOL ICADFiniteRect(CGRect r) {
    return ICADRect(r.origin.x, r.origin.y, r.size.width, r.size.height);
}
static UIView *ICADMatch(UIView *root) {
    if (object_getClass(root) != ICADArtworkClass || !ICADWindowClass ||
        object_getClass(root.window) != ICADWindowClass ||
        object_getClass(root.superview) != NSClassFromString(@"MRUActivityAccessoryView") ||
        !ICADFiniteRect(root.bounds) || !ICADFiniteRect(root.window.bounds)) return nil;
    BOOL reached = NO;
    for (UIView *view = root; view; view = view.superview) {
        if (view.hidden || !isfinite(view.alpha) || view.alpha <= .001) return nil;
        if (view == root.window) { reached = YES; break; }
    }
    if (!reached) return nil;
    UIView *package = nil;
    for (UIView *child in root.subviews) {
        if (object_getClass(child) != ICADPackageClass) continue;
        if (package) return nil; // Ambiguous package: never pick a prefix winner.
        package = child;
    }
    return package && !package.hidden && isfinite(package.alpha) && package.alpha > .001 &&
        ICADFiniteRect(package.bounds) ? package : nil;
}
static void ICADGeometry(ICADState *state, UIView *root, UIView *package) {
    NSDictionary *config = ICADConfiguration;
    if (![config[@"albumEnabled"] boolValue] ||
        !ICADCompact(root.bounds.size.width, root.bounds.size.height)) return;
    UIWindow *window = root.window;
    CGPoint center = [package convertPoint:CGPointMake(CGRectGetMidX(package.bounds),
                                                     CGRectGetMidY(package.bounds)) toView:window];
    if (!isfinite(center.y)) return;
    int side = ICADSide(center.x, window.bounds.origin.x, window.bounds.size.width);
    if (!side) return;
    double scale = [config[side < 0 ? @"albumLeftScale" : @"albumRightScale"] doubleValue];
    double offset = side < 0 ? [config[@"albumLeftOffset"] doubleValue] : 0;
    if (!isfinite(scale) || scale < .5 || scale > 1.5 || !isfinite(offset) || offset < -5 || offset > 5) return;
    if (scale == 1 && offset == 0) return;
    CALayer *layer = package.layer;
    ICADLayerSnapshot *snapshot = ICADOwn(state, layer);
    snapshot.hasTransform = YES; snapshot.originalTransform = layer.transform;
    snapshot.appliedTransform = CATransform3DConcat(layer.transform,
        CATransform3DTranslate(CATransform3DMakeScale(scale, scale, 1), offset / scale, 0, 0));
    layer.transform = snapshot.appliedTransform;
    snapshot.clipView = package; snapshot.hasClips = YES;
    snapshot.originalClips = package.clipsToBounds; snapshot.appliedClips = NO;
    // clipsToBounds aliases masksToBounds; geometry only writes the view API.
    package.clipsToBounds = NO;
}
static BOOL ICADUsableFrames(ICDecorationFrames *frames) {
    if (!frames.images.count || frames.images.count > 160 ||
        frames.keyTimes.count != frames.images.count + 1 || !isfinite(frames.duration) || frames.duration <= 0) return NO;
    double previous = -1;
    for (NSUInteger i = 0; i < frames.keyTimes.count; ++i) {
        NSNumber *key = frames.keyTimes[i];
        if (![key isKindOfClass:NSNumber.class]) return NO;
        double time = [key doubleValue];
        if (!isfinite(time) || time < 0 || time > 1 || time <= previous ||
            (i == 0 && time != 0) || (i == frames.images.count && time != 1)) return NO;
        if (i < frames.images.count) {
            UIImage *image = frames.images[i];
            if (![image isKindOfClass:UIImage.class] || !image.CGImage) return NO;
        }
        previous = time;
    }
    return YES;
}
static void ICADDecorateLayer(ICADState *state, CALayer *layer, int role) {
    if (!ICADSquare(layer.bounds.size.width, layer.bounds.size.height) || !ICADFiniteRect(layer.bounds)) return;
    NSDictionary *config = ICADConfiguration;
    if (role == 1 && [config[@"albumEnabled"] boolValue] && [config[@"albumCircle"] boolValue]) {
        ICADLayerSnapshot *snapshot = ICADOwn(state, layer);
        snapshot.hasRadius = YES; snapshot.originalRadius = layer.cornerRadius;
        snapshot.appliedRadius = MIN(layer.bounds.size.width, layer.bounds.size.height) / 2;
        snapshot.hasMasks = YES; snapshot.originalMasks = layer.masksToBounds; snapshot.appliedMasks = YES;
        layer.cornerRadius = snapshot.appliedRadius; layer.masksToBounds = YES;
    }
    if (role != 2 && role != -2) return;
    double spin = ICADSpin([config[@"enabled"] boolValue], [config[@"albumEnabled"] boolValue],
        [config[@"albumRotation"] boolValue], [config[@"albumRotationDirection"] intValue],
        [config[@"albumSpeed"] doubleValue], role < 0);
    if (spin && ![layer animationForKey:ICADRotationKey]) {
        ICADLayerSnapshot *snapshot = ICADOwn(state, layer);
        CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        animation.fromValue = @0; animation.toValue = @(spin > 0 ? 2 * M_PI : -2 * M_PI);
        animation.duration = 1 / fabs(spin); animation.repeatCount = HUGE_VALF;
        animation.beginTime = [layer convertTime:ICADAnimationEpoch fromLayer:nil];
        animation.additive = YES; animation.cumulative = NO;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        [animation setValue:snapshot.token forKey:ICADAnimationOwnerKey];
        [layer addAnimation:animation forKey:ICADRotationKey];
    }
    // Replacement has its own switch; a failed/empty material never blanks art.
    if (![config[@"albumReplacementEnabled"] boolValue] || !ICADFrames ||
        [layer animationForKey:ICADContentsKey]) return;
    ICADLayerSnapshot *snapshot = ICADOwn(state, layer);
    snapshot.hasContents = YES; snapshot.originalContents = layer.contents;
    snapshot.appliedContents = (__bridge id)ICADFrames.images.firstObject.CGImage;
    layer.contents = snapshot.appliedContents;
    if (ICADFrames.images.count > 1) {
        NSMutableArray *values = [NSMutableArray arrayWithCapacity:ICADFrames.images.count];
        for (UIImage *image in ICADFrames.images) [values addObject:(__bridge id)image.CGImage];
        [values addObject:values.lastObject]; // N+1 boundary: hold the final GIF frame.
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
        animation.values = values; animation.keyTimes = ICADFrames.keyTimes;
        animation.duration = ICADFrames.duration; animation.repeatCount = HUGE_VALF;
        animation.beginTime = [layer convertTime:ICADAnimationEpoch fromLayer:nil];
        animation.calculationMode = kCAAnimationDiscrete;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        [animation setValue:snapshot.token forKey:ICADAnimationOwnerKey];
        [layer addAnimation:animation forKey:ICADContentsKey];
    }
}
static void ICADApply(ICADState *state) {
    UIView *root = state.root;
    if (!root || state.hookDepth || !ICADFresh() || ![ICADConfiguration[@"enabled"] boolValue]) return;
    UIView *package = ICADMatch(root);
    if (!package) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        ICADGeometry(state, root, package);
        // Breadth-first: <=20 nodes at EACH depth, depth 0..7, <=160 total.
        // Restore never reuses this bounded discovery tree.
        NSArray<CALayer *> *level = @[package.layer];
        unsigned total = 0;
        for (unsigned depth = 0; depth <= 7 && level.count; ++depth) {
            NSMutableArray *next = [NSMutableArray arrayWithCapacity:20];
            unsigned atDepth = 0;
            for (CALayer *layer in level) {
                if (!ICADVisit(depth, atDepth, total)) break;
                ++atDepth; ++total;
                int role = ICADRole(layer.name.UTF8String, layer.superlayer.name.UTF8String);
                if (role) ICADDecorateLayer(state, layer, role);
                if (depth < 7) {
                    NSArray *children = layer.sublayers;
                    NSUInteger remaining = 20 - next.count;
                    for (NSUInteger i = 0; i < MIN(remaining, children.count); ++i) [next addObject:children[i]];
                }
            }
            level = next;
        }
    } @catch (__unused NSException *exception) { [state restore]; }
    @finally { [CATransaction commit]; }
}
static void ICADRefresh(void) {
    if (!ICADFresh()) { ICADRevoke(); return; }
    for (ICADState *state in ICADStates.allObjects) { [state restore]; ICADApply(state); }
}

#pragma mark - Restore before every original, resnapshot after it
static ICADState *ICADBefore(id object) {
    if (!NSThread.isMainThread) return nil;
    // A previously decorated object may have been reused/reclassed. Matching
    // gates only NEW state creation, never restoration of existing ownership.
    ICADState *state = ICADStateFor(object, object_getClass(object) == ICADArtworkClass);
    if (!state) return nil;
    if (state.hookDepth++ == 0) {
        [state restore];
        // Reuse may move an owned layer here from another artwork state. Use
        // the full weak registry, not a depth-limited discovery of the new tree.
        for (CALayer *layer in ICADOwnedLayers.allObjects) {
            for (CALayer *parent = layer; parent; parent = parent.superlayer) {
                if (parent == ((UIView *)object).layer) {
                    [(ICADLayerSnapshot *)objc_getAssociatedObject(layer, &ICADLayerKey) restore];
                    break;
                }
            }
        }
    }
    return state;
}
static void ICADAfter(ICADState *state) {
    if (state && --state.hookDepth == 0) ICADApply(state);
}
static void ICADLayout(id object, SEL command) {
    ICADState *state = ICADBefore(object);
    @try { ((void (*)(id, SEL))ICADLayoutOriginal)(object, command); }
    @finally { ICADAfter(state); }
}
static void ICADPackage(id object, SEL command) {
    ICADState *state = ICADBefore(object);
    @try { ((void (*)(id, SEL))ICADPackageOriginal)(object, command); }
    @finally { ICADAfter(state); }
}
static void ICADImage(id object, SEL command, id image, BOOL animated) {
    ICADState *state = ICADBefore(object);
    @try { ((void (*)(id, SEL, id, BOOL))ICADImageOriginal)(object, command, image, animated); }
    @finally { ICADAfter(state); }
}
static void ICADMove(id object, SEL command) {
    ICADState *state = ICADBefore(object);
    @try { ((void (*)(id, SEL))ICADMoveOriginal)(object, command); }
    @finally { ICADAfter(state); }
}
static BOOL ICADType(Method method, unsigned index, const char *expected, BOOL result) {
    char *type = result ? method_copyReturnType(method) : method_copyArgumentType(method, index);
    BOOL valid = type && strcmp(type, expected) == 0;
    free(type); return valid;
}
static BOOL ICADSignature(Method method, BOOL image) {
    if (!method || method_getNumberOfArguments(method) != (image ? 4u : 2u) ||
        !ICADType(method, 0, "v", YES) || !ICADType(method, 0, "@", NO) || !ICADType(method, 1, ":", NO)) return NO;
    // arm64 BOOL is B; tolerate the exact signed-char BOOL encoding, not int.
    return !image || (ICADType(method, 2, "@", NO) &&
        (ICADType(method, 3, "B", NO) || ICADType(method, 3, "c", NO)));
}
static BOOL ICADSubclass(Class candidate, Class base) {
    if (!candidate || class_isMetaClass(candidate)) return NO;
    for (unsigned n = 0; candidate && n < 64; ++n, candidate = class_getSuperclass(candidate))
        if (candidate == base) return YES;
    return NO;
}
static BOOL ICADInstall(void) {
    if (ICADLayoutOriginal) return YES;
    Class artwork = NSClassFromString(@"MRUActivityArtworkView");
    Class accessory = NSClassFromString(@"MRUActivityAccessoryView");
    Class package = NSClassFromString(@"CCUICAPackageView");
    Class window = NSClassFromString(@"SBUISystemApertureSecureWindow");
    if (!ICADSubclass(artwork, UIView.class) ||
        !ICADSubclass(accessory, UIView.class) || !ICADSubclass(package, UIView.class) ||
        !ICADSubclass(window, UIWindow.class)) return NO;
    SEL selectors[] = {@selector(layoutSubviews), NSSelectorFromString(@"updatePackageState"),
        NSSelectorFromString(@"setCurrentImage:animated:"), @selector(didMoveToWindow)};
    Method methods[4];
    for (unsigned i = 0; i < 4; ++i) {
        methods[i] = class_getInstanceMethod(artwork, selectors[i]);
        if (!ICADSignature(methods[i], i == 2)) return NO;
    }
    ICADArtworkClass = artwork; ICADPackageClass = package; ICADWindowClass = window;
    IMP replacements[] = {(IMP)ICADLayout, (IMP)ICADPackage, (IMP)ICADImage, (IMP)ICADMove};
    IMP *originals[] = {&ICADLayoutOriginal, &ICADPackageOriginal, &ICADImageOriginal, &ICADMoveOriginal};
    for (unsigned i = 0; i < 4; ++i) {
        *originals[i] = method_getImplementation(methods[i]);
        // Add a class-local override for inherited methods; never swizzle UIView.
        if (!class_addMethod(artwork, selectors[i], replacements[i], method_getTypeEncoding(methods[i])))
            method_setImplementation(class_getInstanceMethod(artwork, selectors[i]), replacements[i]);
    }
    return YES;
}

#pragma mark - Independent root / request / lease lifecycle
// Queue-confined decode cache. Equal bytes (including bad/empty input) are not
// decoded every lease refresh. Never used without a newly verified envelope.
static NSData *ICADCachedMaterial;
static ICDecorationFrames *ICADCachedFrames;
static void ICADArmLease(void) {
    NSUInteger token = ++ICADLeaseToken;
    CFTimeInterval remaining = ICADHistory.deadline - CACurrentMediaTime();
    if (!isfinite(remaining) || remaining <= 0) { ICADRevoke(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (token != ICADLeaseToken) return;
            if (!ICADFresh()) ICADRevoke(); else ICADArmLease();
        });
}
static NSDictionary *ICADCheckedEnvelope(NSDictionary *envelope, NSString *requestID) {
    // Defense in depth only. Fixed-root/owner/file/ack validation belongs to
    // the bridge; this is not cryptographic proof against a same-UID writer.
    // No default or direct-source fallback is permitted here.
    if (![envelope isKindOfClass:NSDictionary.class] || envelope.count != 5 ||
        ![envelope[@"schema"] isEqual:@1] ||
        ![envelope[@"requestID"] isKindOfClass:NSString.class] ||
        ![envelope[@"requestID"] isEqualToString:requestID] ||
        ![envelope[@"material"] isKindOfClass:NSData.class] ||
        [envelope[@"material"] length] > 30u * 1024u * 1024u ||
        ![envelope[@"publishedAt"] isKindOfClass:NSNumber.class]) return nil;
    NSDictionary *normalized = ICNormalizeDecorations(envelope[@"configuration"]);
    if (!normalized || ![normalized isEqual:envelope[@"configuration"]]) return nil;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSTimeInterval published = [envelope[@"publishedAt"] doubleValue];
    if (!ICADLease(now, published, 0, 1)) return nil;
    return @{@"configuration":normalized, @"material":[envelope[@"material"] copy],
             @"publishedAt":@(published), @"requestID":[requestID copy]};
}
static void ICADRead(void) {
    if (!ICADReady || !ICADRequestID) return;
    if (ICADReading) { ICADReadAgain = YES; return; }
    ICADReading = YES; ICADReadAgain = NO;
    NSUInteger generation = ICADGeneration;
    NSString *requestID = [ICADRequestID copy];
    dispatch_async(ICADQueue, ^{
        @autoreleasepool {
            // Every read first writes our fixed, own-cache request on this BG
            // serial queue, even if the previous request used the same UUID.
            NSDictionary *envelope = nil;
            if (ICDecorationRequest(requestID))
                envelope = ICADCheckedEnvelope(ICDecorationReadEnvelope(requestID), requestID);
            // Preserve the verified read's monotonic budget across expensive
            // decoding and a wall-clock rollback before main-thread adoption.
            CFTimeInterval verifiedAt = CACurrentMediaTime();
            NSTimeInterval readWall = NSDate.date.timeIntervalSince1970;
            CFTimeInterval verifiedDeadline = envelope ? verifiedAt +
                fmin(6, 6 - (readWall - [envelope[@"publishedAt"] doubleValue])) : 0;
            ICDecorationFrames *frames = nil;
            if (envelope) {
                NSData *material = envelope[@"material"];
                if (![material isEqualToData:ICADCachedMaterial]) {
                    ICADCachedMaterial = [material copy];
                    ICADCachedFrames = material.length ? ICDecorationDecode(material) : nil;
                    if (!ICADUsableFrames(ICADCachedFrames)) ICADCachedFrames = nil;
                }
                frames = ICADCachedFrames;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                ICADReading = NO;
                if (ICADTicket(generation, ICADGeneration, [requestID isEqualToString:ICADRequestID])) {
                    NSTimeInterval published = [envelope[@"publishedAt"] doubleValue];
                    NSTimeInterval wall = NSDate.date.timeIntervalSince1970;
                    CFTimeInterval monotonic = CACurrentMediaTime();
                    if (!envelope || !ICADHistoryAdmit(&ICADHistory, wall, published,
                                                       monotonic, verifiedDeadline)) ICADRevoke();
                    else {
                        BOOL changed = ![ICADConfiguration isEqual:envelope[@"configuration"]] || ICADFrames != frames;
                        // Stop owned effects before adopting a different snapshot.
                        if (changed) { ICADRestoreAll(); ICADAnimationEpoch = monotonic; }
                        ICADConfiguration = envelope[@"configuration"]; ICADFrames = frames;
                        ICADArmLease();
                        if (changed) ICADRefresh();
                    }
                }
                if (ICADReadAgain) { ICADReadAgain = NO; ICADRead(); }
            });
        }
    });
}
static void ICADChanged(void) {
    // Only independent source-domain events create a new authorization epoch.
    // Revocation precedes request issuance; stale in-flight decode/read cannot
    // resurrect the old frame, even when its configuration is identical.
    ICADRevoke(); ++ICADGeneration;
    ICADHistoryReset(&ICADHistory); ICADRequestID = NSUUID.UUID.UUIDString;
    ICADRead();
}
static void ICADStart(void) {
    ICADStates = [NSHashTable weakObjectsHashTable];
    ICADOwnedLayers = [NSHashTable weakObjectsHashTable];
    ICADQueue = dispatch_queue_create("com.jsxl.islandcanvas.album.reader", DISPATCH_QUEUE_SERIAL);
    // This capability is idempotent with expanded runtime; no change of domain
    // and no bridge request/read is possible before success on the main queue.
    if (!ICUseExpandedRemoteStore()) return;
    ICADReady = YES;
    int sourceToken = -1, bridgeToken = -1;
    (void)notify_register_dispatch(ICDecorationsChangedNotification.UTF8String, &sourceToken,
        dispatch_get_main_queue(), ^(__unused int token) { ICADChanged(); });
    (void)notify_register_dispatch(ICDecorationBridgeChangedNotification.UTF8String, &bridgeToken,
        dispatch_get_main_queue(), ^(__unused int token) {
            // A notify is only a read wakeup, NEVER display authority. Rotating
            // the UUID here would make every publisher ack invalidate itself.
            ICADRead();
        });
    (void)ICADInstall(); ICADChanged();
    NSTimer *timer = [NSTimer timerWithTimeInterval:2 repeats:YES block:^(__unused NSTimer *tick) {
        if (!ICADFresh()) ICADRevoke();
        (void)ICADInstall();
        // Lifecycle reconciliation also restores views whose class/window/tree
        // no longer matches, regardless of their earlier active state.
        ICADRefresh(); ICADRead();
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}
__attribute__((constructor)) static void ICADInitialize(void) {
    @autoreleasepool {
        if (!ICStartupTargetSupported()) return;
        char executable[PATH_MAX]; uint32_t capacity = sizeof(executable);
        if (_NSGetExecutablePath(executable, &capacity) != 0 ||
            !ICADActor(NSBundle.mainBundle.bundleIdentifier.UTF8String,
                NSProcessInfo.processInfo.processName.UTF8String, executable,
                getuid(), geteuid(), NSProcessInfo.processInfo.operatingSystemVersion.majorVersion)) return;
        dispatch_async(dispatch_get_main_queue(), ^{ ICADStart(); });
    }
}
