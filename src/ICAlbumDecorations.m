/* SPDX-License-Identifier: MIT
 * Independent album decoration runtime. No source preferences or media probes.
 * Hooks are main-thread only; a root/nonce/lease-validated bridge is mandatory.
 */
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <mach-o/dyld.h>
#import <notify.h>
#import <unistd.h>
#import <limits.h>
#import <math.h>
#import <string.h>
#import <stdint.h>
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
static int ICADWaitAllowed(int awaiting, int pendingRequest, int oldLeaseFresh) {
    // Waiting never adopts a setting; only the already-installed lease may live.
    return awaiting && pendingRequest && oldLeaseFresh;
}
static int ICADTicket(unsigned long generation, unsigned long current, int sameID) {
    return generation == current && sameID;
}
typedef struct {
    double publishedAt, deadline;
    int exhausted;
} ICADLeaseHistory;

// BEGIN PORTABLE ALBUM TRANSITION HELPERS
// Identity arguments are opaque object identities; no UIKit is used here.
typedef struct {
    unsigned long root, package, window, roleLayer, roleParent;
    const char *roleName;
    unsigned long requestID, installedRequestID;
    double publishedAt, deadline;
    int role, compact, expanded, left, pending;
} ICADTransitionLease;
static double ICADTransitionDeadline(double now, double leaseDeadline) {
    if (!isfinite(now) || !isfinite(leaseDeadline) || leaseDeadline <= now) return 0;
    double deadline = now + .4;
    return deadline < leaseDeadline ? deadline : leaseDeadline;
}
static int ICADTransitionBegin(ICADTransitionLease *lease,
                               unsigned long root, unsigned long package, unsigned long window,
                               unsigned long roleLayer, unsigned long roleParent,
                               const char *roleName, unsigned long requestID,
                               unsigned long installedRequestID, double publishedAt,
                               int role, int compact, int expanded, int left,
                               int ownership, int authority, double now, double leaseDeadline) {
    if (!lease || lease->pending || !root || !package || !window || !roleLayer || !roleParent ||
        !roleName || !requestID || !installedRequestID || !isfinite(publishedAt) ||
        publishedAt <= 0 || !ownership || !authority) return 0;
    double deadline = ICADTransitionDeadline(now, leaseDeadline);
    if (!deadline) return 0;
    *lease = (ICADTransitionLease){root, package, window, roleLayer, roleParent, roleName,
        requestID, installedRequestID, publishedAt, deadline, role, compact, expanded, left, 1};
    return 1;
}
static int ICADTransitionMatch(const ICADTransitionLease *lease,
                               unsigned long root, unsigned long package, unsigned long window,
                               unsigned long roleLayer, unsigned long roleParent,
                               const char *roleName, unsigned long requestID,
                               unsigned long installedRequestID, double publishedAt,
                               int role, int compact, int expanded, int left,
                               int ownership, int authority) {
    return lease && lease->pending && lease->root == root && lease->package == package &&
        lease->window == window && lease->roleLayer == roleLayer && lease->roleParent == roleParent &&
        lease->roleName && roleName && !strcmp(lease->roleName, roleName) &&
        lease->requestID == requestID && lease->installedRequestID == installedRequestID &&
        lease->publishedAt == publishedAt && lease->role == role && lease->compact == compact &&
        lease->expanded == expanded && lease->left == left && ownership && authority;
}
static int ICADTransitionExpired(const ICADTransitionLease *lease, double now) {
    return lease && lease->pending && isfinite(now) && now >= lease->deadline;
}
static void ICADTransitionClear(ICADTransitionLease *lease) {
    if (lease) lease->pending = 0;
}
// END PORTABLE ALBUM TRANSITION HELPERS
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
static IMP ICADLayoutOriginal, ICADPackageOriginal, ICADImageOriginal, ICADMoveOriginal, ICADSuperviewOriginal;
static NSDictionary *ICADConfiguration;
static ICDecorationFrames *ICADFrames;
static ICDecorationAsset *ICADAsset;
static NSString *ICADRequestID;
// Installed presentation retains only its original, unextended lease while a
// different generation awaits strict acknowledgement. It cannot adopt bytes.
static NSString *ICADInstalledRequestID;
static BOOL ICADChangeQueued;
static NSUInteger ICADGeneration, ICADLeaseToken, ICADPendingRetries;
static ICADLeaseHistory ICADHistory;
static CFTimeInterval ICADAnimationEpoch;
static dispatch_queue_t ICADQueue;
static BOOL ICADReady, ICADReading, ICADReadAgain;
static void ICADRead(void);
static void ICADRestoreAll(void);
static void ICADRefresh(void);

@class ICADState;
@interface ICADTransitionRole : NSObject
@property(nonatomic, weak) CALayer *layer;
@property(nonatomic, weak) CALayer *parent;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *parentName;
@property(nonatomic) int role;
@end
@implementation ICADTransitionRole @end
@interface ICADLayerSnapshot : NSObject
@property(nonatomic, weak) CALayer *layer;
@property(nonatomic, weak) UIView *clipView;
@property(nonatomic, copy) NSString *token;
@property(nonatomic) BOOL hasTransform, hasRadius, hasMasks, hasClips, hasContents, seen;
@property(nonatomic, weak) ICADState *state;
@property(nonatomic, strong) ICDecorationFrames *frames;
@property(nonatomic) double spin, phase, phaseTime, playback;
@property(nonatomic) BOOL hasOpacity;
@property(nonatomic) float originalOpacity, appliedOpacity;
- (void)applyOpacity:(float)opacity;
- (void)restoreOpacity;
- (void)restoreGeometry;
- (void)restoreShape;
- (void)restoreRotation;
- (void)restoreContents;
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
- (void)restoreGeometry {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    if (self.hasTransform && CATransform3DEqualToTransform(layer.transform, self.appliedTransform))
        layer.transform = self.originalTransform;
    UIView *view = self.clipView;
    if (self.hasClips && view.layer == layer && view.clipsToBounds == self.appliedClips)
        view.clipsToBounds = self.originalClips;
    self.hasTransform = self.hasClips = NO;
}
- (void)restoreShape {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    if (self.hasRadius && layer.cornerRadius == self.appliedRadius) layer.cornerRadius = self.originalRadius;
    if (self.hasMasks && layer.masksToBounds == self.appliedMasks) layer.masksToBounds = self.originalMasks;
    self.hasRadius = self.hasMasks = NO;
}
- (void)restoreRotation {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    CAAnimation *animation = [layer animationForKey:ICADRotationKey];
    if ([[animation valueForKey:ICADAnimationOwnerKey] isEqual:self.token]) {
        double now = [layer convertTime:CACurrentMediaTime() fromLayer:nil];
        self.phase = ICDecorationAdvancePhase(self.phase, self.spin, now - self.phaseTime);
        self.phaseTime = now;
        [layer removeAnimationForKey:ICADRotationKey];
    }
    self.spin = 0;
}
- (void)restoreOpacity {
    CALayer *layer = self.layer;
    if (self.hasOpacity && layer && objc_getAssociatedObject(layer, &ICADLayerKey) == self &&
        layer.opacity == self.appliedOpacity) layer.opacity = self.originalOpacity;
    self.hasOpacity = NO;
}
- (void)applyOpacity:(float)opacity {
    CALayer *layer = self.layer;
    if (!self.hasOpacity || layer.opacity != self.appliedOpacity) self.originalOpacity = layer.opacity;
    self.appliedOpacity = self.originalOpacity * opacity;
    self.hasOpacity = YES;
    if (layer.opacity != self.appliedOpacity) layer.opacity = self.appliedOpacity;
}
- (void)restoreContents {
    [self restoreOpacity];
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    CAAnimation *animation = [layer animationForKey:ICADContentsKey];
    if ([[animation valueForKey:ICADAnimationOwnerKey] isEqual:self.token])
        [layer removeAnimationForKey:ICADContentsKey];
    if (self.hasContents && layer.contents == self.appliedContents) layer.contents = self.originalContents;
    self.hasContents = NO; self.frames = nil;
}
- (void)restore {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [self restoreGeometry]; [self restoreShape]; [self restoreRotation]; [self restoreContents];
    objc_setAssociatedObject(layer, &ICADLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [ICADOwnedLayers removeObject:layer];
    [CATransaction commit];
}
@end

@interface ICADState : NSObject
@property(nonatomic, weak) UIView *root;
@property(nonatomic, strong) NSMutableArray<ICADLayerSnapshot *> *snapshots;
@property(nonatomic) NSUInteger hookDepth;
@property(nonatomic) BOOL expanded, left, transitionQueued, transitionRejected;
@property(nonatomic) BOOL savedCompact;
@property(nonatomic, weak) UIView *savedPackage;
@property(nonatomic, weak) UIWindow *savedWindow;
@property(nonatomic, weak) CALayer *savedRoleLayer, *savedRoleParent;
@property(nonatomic, copy) NSString *savedRoleName;
@property(nonatomic) int savedRole;
@property(nonatomic, copy) NSString *savedRequestID, *savedInstalledRequestID;
@property(nonatomic) double savedPublishedAt;
@property(nonatomic, copy) NSArray<ICADTransitionRole *> *savedRoles;
@property(nonatomic) ICADTransitionLease transition;
@property(nonatomic, copy) NSString *transitionRoleName;
@property(nonatomic) NSUInteger transitionSerial;
@property(nonatomic, strong) ICDecorationAsset *transitionAsset;
@property(nonatomic, strong) CALayer *clearArt;
- (void)detachArt;
- (void)restore;
@end
@implementation ICADState
- (instancetype)init {
    if ((self = [super init])) _snapshots = [NSMutableArray array];
    return self;
}
- (void)restore {
    [self detachArt];
    // Registry, not tree matching: detached, renamed and non-square layers too.
    for (ICADLayerSnapshot *snapshot in self.snapshots) [snapshot restore];
    [self.snapshots removeAllObjects];
    ICADTransitionClear(&_transition);
    ++_transitionSerial;
    _savedPackage = nil; _savedWindow = nil; _savedRoleLayer = nil; _savedRoleParent = nil;
    _savedRoleName = nil; _transitionRoleName = nil; _transitionAsset = nil;
    _savedRequestID = nil; _savedInstalledRequestID = nil; _savedPublishedAt = 0; _savedRoles = nil;
}
- (void)detachArt {
    [self.clearArt removeFromSuperlayer]; self.clearArt = nil;
}
- (void)dealloc {
    CALayer *art = _clearArt;
    NSArray *snapshots = [_snapshots copy];
    dispatch_block_t cleanup = ^{ [art removeFromSuperlayer]; for (ICADLayerSnapshot *snapshot in snapshots) [snapshot restore]; };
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
    if (snapshot && snapshot.state != state) { [snapshot restore]; snapshot = nil; }
    if (!snapshot) {
        snapshot = [ICADLayerSnapshot new]; snapshot.layer = layer; snapshot.state = state;
        objc_setAssociatedObject(layer, &ICADLayerKey, snapshot, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [state.snapshots addObject:snapshot]; [ICADOwnedLayers addObject:layer];
    }
    snapshot.seen = YES;
    return snapshot;
}
static void ICADRestoreAll(void) {
    // Independent weak layer registry is not bounded by the discovery budget.
    for (CALayer *layer in ICADOwnedLayers.allObjects)
        [(ICADLayerSnapshot *)objc_getAssociatedObject(layer, &ICADLayerKey) restore];
    for (ICADState *state in ICADStates.allObjects) [state restore];
}
static void ICADRevoke(void) {
    ICADRestoreAll(); ICADConfiguration = nil; ICADFrames = nil; ICADAsset = nil;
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
    ICADLayerSnapshot *base = objc_getAssociatedObject(package.layer,&ICADLayerKey);
    BOOL owned = base && base.state == ICADStateFor(root, NO) && base.hasOpacity &&
        base.state.clearArt && base.state.clearArt.superlayer == root.layer && base.originalOpacity > .001 &&
        base.appliedOpacity == 0 && package.layer.opacity == 0;
    return package && !package.hidden && isfinite(package.alpha) && (package.alpha > .001 || owned) &&
        ICADFiniteRect(package.bounds) ? package : nil;
}
// The music accessory can be reparented for the detached minimal island.
// Prefer the native expansion bit; never classify a compact right bubble as
// expanded merely because it was re-laid out or appears on another side.
static int ICADPresentation(UIView *root, UIView *package, BOOL *left) {
    UIWindow *window = root.window;
    CGPoint center = [package convertPoint:CGPointMake(CGRectGetMidX(package.bounds),CGRectGetMidY(package.bounds)) toView:window];
    int side = ICADSide(center.x,window.bounds.origin.x,window.bounds.size.width);
    if (!isfinite(center.y)) return -1;
    *left = side < 0;
    BOOL compact = ICADCompact(root.bounds.size.width,root.bounds.size.height);
    Class player = NSClassFromString(@"MRUActivityNowPlayingView");
    Class owner = NSClassFromString(@"MRUActivityNowPlayingViewController");
    UIView *v = root.superview;
    for (unsigned i = 0; v && i < 16; ++i, v = v.superview) {
        if (!player || ![v isKindOfClass:player]) continue;
        CGPoint local = [package convertPoint:CGPointMake(CGRectGetMidX(package.bounds),CGRectGetMidY(package.bounds)) toView:v];
        if (ICADFiniteRect(v.bounds) && v.bounds.size.width >= 300 && CGRectContainsPoint(v.bounds,local))
            *left = local.x < CGRectGetMidX(v.bounds);
        SEL getter = NSSelectorFromString(@"_viewControllerForAncestor");
        Method get = class_getInstanceMethod(object_getClass(v),getter);
        if (!get || method_getNumberOfArguments(get)!=2 || method_getTypeEncoding(get)[0]!='@') break;
        UIViewController *vc = ((id (*)(id,SEL))objc_msgSend)(v,getter);
        if (!owner || ![vc isKindOfClass:owner] || vc.viewIfLoaded != v) break;
        SEL sel = NSSelectorFromString(@"isExpanded");
        Method method = class_getInstanceMethod(object_getClass(vc),sel);
        SEL visibleSelector = NSSelectorFromString(@"isOnScreen");
        Method visibleMethod = class_getInstanceMethod(object_getClass(vc),visibleSelector);
        if (!method || !visibleMethod || method_getNumberOfArguments(method)!=2 ||
            method_getNumberOfArguments(visibleMethod)!=2 ||
            !strchr("Bc",method_getTypeEncoding(method)[0]) ||
            !strchr("Bc",method_getTypeEncoding(visibleMethod)[0])) break;
        BOOL expanded = ((BOOL (*)(id,SEL))objc_msgSend)(vc,sel);
        BOOL onScreen = ((BOOL (*)(id,SEL))objc_msgSend)(vc,visibleSelector);
        if (expanded) {
            if (!onScreen) return -1;
            if (*left) return 1;
            return compact ? 0 : -1;
        }
        if (compact) return 0;
        break;
    }
    if (compact) return 0;
    // A detached leading accessory can live outside the player hierarchy.
    // Only the original exact artwork + package match is eligible here.
    CGFloat w = root.bounds.size.width, h = root.bounds.size.height;
    return *left && h > 30 && h <= 120 && w >= 24 && w <= 140 ? 1 : -1;
}
static void ICADGeometry(ICADState *state, UIView *root, UIView *package) {
    ICADLayerSnapshot *snapshot = ICADOwn(state, package.layer);
    NSDictionary *config = ICADConfiguration;
    if (state.expanded || ![config[@"albumEnabled"] boolValue] ||
        !ICADCompact(root.bounds.size.width, root.bounds.size.height)) { [snapshot restoreGeometry]; return; }
    UIWindow *window = root.window;
    CGPoint center = [package convertPoint:CGPointMake(CGRectGetMidX(package.bounds),
                                                     CGRectGetMidY(package.bounds)) toView:window];
    if (!isfinite(center.y)) { [snapshot restoreGeometry]; return; }
    int side = ICADSide(center.x, window.bounds.origin.x, window.bounds.size.width);
    if (!side) { [snapshot restoreGeometry]; return; }
    double scale = [config[side < 0 ? @"albumLeftScale" : @"albumRightScale"] doubleValue];
    double offset = side < 0 ? [config[@"albumLeftOffset"] doubleValue] : 0;
    if (!isfinite(scale) || scale < .5 || scale > 1.5 || !isfinite(offset) || offset < -5 || offset > 5 ||
        (scale == 1 && offset == 0)) { [snapshot restoreGeometry]; return; }
    CALayer *layer = package.layer;
    if (!snapshot.hasTransform || !CATransform3DEqualToTransform(layer.transform, snapshot.appliedTransform))
        snapshot.originalTransform = layer.transform;
    snapshot.hasTransform = YES;
    snapshot.appliedTransform = CATransform3DConcat(snapshot.originalTransform,
        CATransform3DTranslate(CATransform3DMakeScale(scale, scale, 1), offset / scale, 0, 0));
    if (!CATransform3DEqualToTransform(layer.transform, snapshot.appliedTransform))
        layer.transform = snapshot.appliedTransform;
    if (!snapshot.hasClips || package.clipsToBounds != snapshot.appliedClips)
        snapshot.originalClips = package.clipsToBounds;
    snapshot.clipView = package; snapshot.hasClips = YES; snapshot.appliedClips = NO;
    // clipsToBounds aliases masksToBounds; geometry only writes the view API.
    if (package.clipsToBounds) package.clipsToBounds = NO;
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
    ICADLayerSnapshot *snapshot = ICADOwn(state, layer);
    if (role == 1) {
        [snapshot restoreRotation]; [snapshot restoreContents]; [snapshot restoreOpacity];
        if ([config[@"albumEnabled"] boolValue] && [config[@"albumCircle"] boolValue]) {
            if (!snapshot.hasRadius || layer.cornerRadius != snapshot.appliedRadius)
                snapshot.originalRadius = layer.cornerRadius;
            if (!snapshot.hasMasks || layer.masksToBounds != snapshot.appliedMasks)
                snapshot.originalMasks = layer.masksToBounds;
            snapshot.hasRadius = snapshot.hasMasks = YES;
            snapshot.appliedRadius = MIN(layer.bounds.size.width, layer.bounds.size.height) / 2;
            snapshot.appliedMasks = YES;
            if (layer.cornerRadius != snapshot.appliedRadius) layer.cornerRadius = snapshot.appliedRadius;
            if (!layer.masksToBounds) layer.masksToBounds = YES;
        } else [snapshot restoreShape];
    }
    if (role != 2 && role != -2) return;
    [snapshot restoreShape];
    double spin = ICADSpin([config[@"enabled"] boolValue], [config[@"albumEnabled"] boolValue],
        [config[@"albumRotation"] boolValue], [config[@"albumRotationDirection"] intValue],
        [config[@"albumSpeed"] doubleValue], role < 0);
    CAAnimation *existing = [layer animationForKey:ICADRotationKey];
    BOOL owned = [[existing valueForKey:ICADAnimationOwnerKey] isEqual:snapshot.token];
    if (!spin) [snapshot restoreRotation];
    else if ((!existing || owned) && (snapshot.spin != spin || !existing)) {
        double now = [layer convertTime:CACurrentMediaTime() fromLayer:nil];
        snapshot.phase = ICDecorationAdvancePhase(snapshot.phase, snapshot.spin, now - snapshot.phaseTime);
        snapshot.phaseTime = now; snapshot.spin = spin;
        CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        animation.fromValue = @(snapshot.phase * 2 * M_PI);
        animation.toValue = @((snapshot.phase + (spin > 0 ? 1 : -1)) * 2 * M_PI);
        animation.duration = 1 / fabs(spin); animation.repeatCount = HUGE_VALF;
        animation.beginTime = now;
        animation.additive = YES; animation.cumulative = NO;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        [animation setValue:snapshot.token forKey:ICADAnimationOwnerKey];
        [layer addAnimation:animation forKey:ICADRotationKey];
    }
    // Replacement has its own switch; a failed/empty material never blanks art.
    BOOL replace = state.expanded ? [config[@"albumExpandedEnabled"] boolValue] : [config[@"albumReplacementEnabled"] boolValue];
    if (!replace || !ICADFrames) {
        [snapshot restoreContents]; [snapshot restoreOpacity]; return;
    }
    existing = [layer animationForKey:ICADContentsKey];
    owned = [[existing valueForKey:ICADAnimationOwnerKey] isEqual:snapshot.token];
    if (existing && !owned) return;
    double playback = [config[@"albumPlaybackSpeed"] doubleValue];
    [snapshot applyOpacity:[config[@"albumOpacity"] floatValue]];
    BOOL sameFrames = snapshot.frames == ICADFrames && snapshot.playback == playback;
    snapshot.playback = playback;
    if (!snapshot.hasContents || layer.contents != snapshot.appliedContents)
        snapshot.originalContents = layer.contents;
    snapshot.hasContents = YES; snapshot.frames = ICADFrames;
    snapshot.appliedContents = (__bridge id)ICADFrames.images.firstObject.CGImage;
    if (layer.contents != snapshot.appliedContents) layer.contents = snapshot.appliedContents;
    if (sameFrames && (ICADFrames.images.count < 2 || owned)) return;
    if (owned) [layer removeAnimationForKey:ICADContentsKey];
    if (ICADFrames.images.count > 1) {
        NSMutableArray *values = [NSMutableArray arrayWithCapacity:ICADFrames.images.count + 1];
        for (UIImage *image in ICADFrames.images) [values addObject:(__bridge id)image.CGImage];
        [values addObject:values.lastObject];
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
        animation.values = values; animation.keyTimes = ICADFrames.keyTimes;
        animation.duration = ICADFrames.duration / playback; animation.repeatCount = HUGE_VALF;
        animation.beginTime = [layer convertTime:ICADAnimationEpoch fromLayer:nil];
        animation.calculationMode = kCAAnimationDiscrete;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        [animation setValue:snapshot.token forKey:ICADAnimationOwnerKey];
        [layer addAnimation:animation forKey:ICADContentsKey];
    }
}
static unsigned long ICADIdentity(id object) { return (unsigned long)(uintptr_t)(__bridge void *)object; }
static BOOL ICADStateTransitionExpired(ICADState *state, CFTimeInterval now) {
    ICADTransitionLease lease = state.transition; return ICADTransitionExpired(&lease, now);
}
static BOOL ICADStateTransitionMatch(ICADState *state, unsigned long root, unsigned long package,
    unsigned long window, unsigned long roleLayer, unsigned long roleParent, const char *roleName,
    unsigned long requestID, unsigned long installedRequestID, double publishedAt, int role,
    int compact, int expanded, int left, int ownership, int authority) {
    ICADTransitionLease lease = state.transition;
    return ICADTransitionMatch(&lease, root, package, window, roleLayer, roleParent, roleName,
        requestID, installedRequestID, publishedAt, role, compact, expanded, left, ownership, authority);
}
static BOOL ICADStateTransitionBegin(ICADState *state, unsigned long root, unsigned long package,
    unsigned long window, unsigned long roleLayer, unsigned long roleParent, const char *roleName,
    unsigned long requestID, unsigned long installedRequestID, double publishedAt, int role,
    int compact, int expanded, int left, int ownership, int authority, double now, double leaseDeadline) {
    ICADTransitionLease lease = state.transition;
    if (!ICADTransitionBegin(&lease, root, package, window, roleLayer, roleParent, roleName,
        requestID, installedRequestID, publishedAt, role, compact, expanded, left,
        ownership, authority, now, leaseDeadline)) return NO;
    state.transition = lease; return YES;
}
static void ICADStateTransitionClear(ICADState *state) {
    ICADTransitionLease lease = state.transition; ICADTransitionClear(&lease); state.transition = lease;
}
static BOOL ICADTransitionLayerUnderPackage(CALayer *layer, CALayer *package) {
    for (NSUInteger depth = 0; layer && depth < 32; ++depth, layer = layer.superlayer)
        if (layer == package) return YES;
    return NO;
}
static BOOL ICADTransitionRolesOwned(ICADState *state) {
    if (!state.savedRoles.count) return NO;
    for (ICADTransitionRole *evidence in state.savedRoles) {
        CALayer *layer = evidence.layer, *parent = evidence.parent;
        ICADLayerSnapshot *snapshot = layer ? objc_getAssociatedObject(layer, &ICADLayerKey) : nil;
        BOOL ownedClearArt = snapshot && evidence.role == 2 && layer == state.clearArt &&
            layer.superlayer == state.root.layer && snapshot.state == state && snapshot.hasContents &&
            snapshot.frames == state.transitionAsset.frames && layer.contents == snapshot.appliedContents;
        BOOL ownedRole = snapshot && snapshot.state == state && snapshot.hasContents &&
            snapshot.frames == state.transitionAsset.frames && layer.contents == snapshot.appliedContents &&
            layer.superlayer == parent && ICADTransitionLayerUnderPackage(layer, state.savedPackage.layer) &&
            [layer.name isEqualToString:evidence.name] &&
            [parent.name isEqualToString:evidence.parentName] &&
            ICADRole(layer.name.UTF8String, parent.name.UTF8String) == evidence.role;
        if (!(ownedClearArt || ownedRole)) return NO;
    }
    return YES;
}
static BOOL ICADTransitionPackageOwned(ICADState *state) {
    UIView *root = state.root, *package = state.savedPackage;
    if (!root || !package || package.superview != root ||
        object_getClass(package) != ICADPackageClass || package.hidden ||
        !isfinite(package.alpha) || package.alpha <= .001 || !ICADFiniteRect(package.bounds)) return NO;
    UIView *unique = nil;
    for (UIView *child in root.subviews) {
        if (object_getClass(child) != ICADPackageClass) continue;
        if (unique) return NO;
        unique = child;
    }
    return unique == package;
}
static BOOL ICADTransitionOpacityOwned(ICADState *state) {
    if (!ICADTransitionPackageOwned(state)) return NO;
    UIView *package = state.savedPackage;
    ICADLayerSnapshot *base = package ? objc_getAssociatedObject(package.layer, &ICADLayerKey) : nil;
    if (base && base.hasOpacity && base.appliedOpacity == 0)
        return base.state == state && package.layer.opacity == 0 && state.clearArt &&
            state.clearArt.superlayer == state.root.layer;
    return !state.clearArt || state.clearArt.superlayer == state.root.layer;
}
static BOOL ICADTransitionAuthorized(ICADState *state) {
    return state && ICADFresh() && state.transitionAsset && state.transitionAsset == ICADAsset &&
        state.savedRequestID && [state.savedRequestID isEqualToString:ICADRequestID] &&
        state.savedInstalledRequestID && [state.savedInstalledRequestID isEqualToString:ICADInstalledRequestID] &&
        state.savedPublishedAt == ICADHistory.publishedAt && ICADTransitionRolesOwned(state) &&
        ICADTransitionOpacityOwned(state) && state.root.window == state.savedWindow &&
        !ICADStateTransitionExpired(state, CACurrentMediaTime()) &&
        ICADStateTransitionMatch(state, ICADIdentity(state.root), ICADIdentity(state.savedPackage),
            ICADIdentity(state.savedWindow), ICADIdentity(state.savedRoleLayer), ICADIdentity(state.savedRoleParent),
            state.transitionRoleName.UTF8String, ICADIdentity(state.savedRequestID), ICADIdentity(state.savedInstalledRequestID),
            ICADHistory.publishedAt, state.savedRole, state.savedCompact,
            state.expanded, state.left, 1, 1);
}
static BOOL ICADTransitionDetachedAuthorized(ICADState *state) {
    return state && state.root && !state.root.window &&
        objc_getAssociatedObject(state.root, &ICADStateKey) == state && ICADFresh() &&
        state.transitionAsset && state.transitionAsset == ICADAsset &&
        state.savedRequestID && [state.savedRequestID isEqualToString:ICADRequestID] &&
        state.savedInstalledRequestID && [state.savedInstalledRequestID isEqualToString:ICADInstalledRequestID] &&
        state.savedPublishedAt == ICADHistory.publishedAt && ICADTransitionRolesOwned(state) &&
        ICADTransitionOpacityOwned(state) && !ICADStateTransitionExpired(state, CACurrentMediaTime()) &&
        ICADStateTransitionMatch(state, ICADIdentity(state.root), ICADIdentity(state.savedPackage),
            ICADIdentity(state.savedWindow), ICADIdentity(state.savedRoleLayer), ICADIdentity(state.savedRoleParent),
            state.transitionRoleName.UTF8String, ICADIdentity(state.savedRequestID), ICADIdentity(state.savedInstalledRequestID),
            ICADHistory.publishedAt, state.savedRole, state.savedCompact, state.expanded, state.left, 1, 1);
}
static void ICADForgetTransitionEvidence(ICADState *state) {
    state.savedPackage = nil; state.savedWindow = nil; state.savedRoleLayer = nil;
    state.savedRoleParent = nil; state.savedRoleName = nil; state.savedRoles = nil;
    state.savedRequestID = nil; state.savedInstalledRequestID = nil; state.savedPublishedAt = 0;
    state.transitionRoleName = nil; state.transitionAsset = nil;
}
static void ICADCaptureTransitionEvidence(ICADState *state, UIView *root, UIView *package,
                                          int presentation, BOOL left) {
    if (!ICADFresh() || !ICADRequestID || ![ICADRequestID isEqualToString:ICADInstalledRequestID] ||
        !ICADFrames || !root.window || !package || state.hookDepth) return;
    NSMutableArray *roles = [NSMutableArray array];
    ICADTransitionRole *primary = nil;
    for (ICADLayerSnapshot *snapshot in state.snapshots) {
        CALayer *layer = snapshot.layer, *parent = layer.superlayer;
        if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != snapshot ||
            !snapshot.hasContents || snapshot.frames != ICADFrames || layer.contents != snapshot.appliedContents) continue;
        int role = ICADRole(layer.name.UTF8String, parent.name.UTF8String);
        BOOL clearArt = layer == state.clearArt && parent == root.layer;
        if (!clearArt && role != 2 && role != -2) continue;
        ICADTransitionRole *e = [ICADTransitionRole new]; e.layer = layer; e.parent = parent;
        e.name = layer.name ?: @"__owned_clear_art__"; e.parentName = parent.name ?: @"";
        e.role = clearArt ? 2 : role; [roles addObject:e]; if (!primary) primary = e;
    }
    if (!primary) return;
    state.savedPackage = package; state.savedWindow = root.window;
    state.savedRoleLayer = primary.layer; state.savedRoleParent = primary.parent;
    state.savedRoleName = primary.name; state.savedRole = primary.role;
    state.savedCompact = ICADCompact(root.bounds.size.width, root.bounds.size.height);
    state.savedRoles = [roles copy]; state.savedRequestID = [ICADRequestID copy];
    state.savedInstalledRequestID = [ICADInstalledRequestID copy];
    state.savedPublishedAt = ICADHistory.publishedAt; state.transitionAsset = ICADAsset;
    (void)presentation; (void)left;
}
static BOOL ICADBeginDetachedTransition(ICADState *state, UIView *root) {
    if (!state || root != state.root || objc_getAssociatedObject(root, &ICADStateKey) != state ||
        root.window || !state.savedPackage || !state.savedWindow ||
        !ICADFresh() || state.transition.pending || !ICADRequestID ||
        ![state.savedRequestID isEqualToString:ICADRequestID] || !ICADInstalledRequestID ||
        ![state.savedInstalledRequestID isEqualToString:ICADInstalledRequestID] ||
        state.savedPublishedAt != ICADHistory.publishedAt || state.transitionAsset != ICADAsset ||
        !ICADTransitionRolesOwned(state) || !ICADTransitionOpacityOwned(state)) return NO;
    state.transitionRoleName = [state.savedRoleName copy];
    if (!ICADStateTransitionBegin(state, ICADIdentity(root), ICADIdentity(state.savedPackage),
        ICADIdentity(state.savedWindow), ICADIdentity(state.savedRoleLayer), ICADIdentity(state.savedRoleParent),
        state.transitionRoleName.UTF8String, ICADIdentity(state.savedRequestID),
        ICADIdentity(state.savedInstalledRequestID), state.savedPublishedAt, state.savedRole,
        state.savedCompact, state.expanded, state.left, 1, 1, CACurrentMediaTime(), ICADHistory.deadline)) return NO;
    NSUInteger serial = ++state.transitionSerial;
    CFTimeInterval wait = MAX(0, state.transition.deadline - CACurrentMediaTime());
    __weak ICADState *weakState = state;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ICADState *current = weakState;
        if (!current || current.transitionSerial != serial || !current.transition.pending) return;
        [current restore];
    });
    return YES;
}
static BOOL ICADResumeAttachedTransition(ICADState *state, UIView *root) {
    if (!state.transition.pending) return YES;
    UIView *package = ICADMatch(root); BOOL left = NO;
    int presentation = package ? ICADPresentation(root, package, &left) : -1;
    BOOL valid = package == state.savedPackage && root.window == state.savedWindow &&
        presentation == (state.expanded ? 1 : 0) && left == state.left &&
        ICADCompact(root.bounds.size.width, root.bounds.size.height) == state.savedCompact &&
        ICADTransitionAuthorized(state);
    if (valid) {
        ICADStateTransitionClear(state); ++state.transitionSerial;
        state.transitionRoleName = nil; return YES;
    }
    [state restore];
    return NO;
}
static void ICADApply(ICADState *state) {
    UIView *root = state.root;
    if (state.hookDepth) return;
    if (state.transition.pending) {
        if (!root.window && ICADTransitionDetachedAuthorized(state)) return;
        if (root.window) { if (!ICADResumeAttachedTransition(state, root)) return; }
        else { [state restore]; return; }
    }
    ICADForgetTransitionEvidence(state);
    if (!root || !ICADFresh() || ![ICADConfiguration[@"enabled"] boolValue]) { [state restore]; return; }
    UIView *package = ICADMatch(root);
    if (!package) { [state restore]; return; }
    BOOL left = NO;
    int presentation = -1;
    @try { presentation = ICADPresentation(root,package,&left); }
    @catch (__unused NSException *exception) { [state restore]; return; }
    state.expanded = presentation == 1; state.left = left;
    if (presentation < 0 || (state.expanded &&
        (![ICADConfiguration[@"albumExpandedEnabled"] boolValue] || !ICADFrames))) {
        [state restore]; return;
    }
    for (ICADLayerSnapshot *snapshot in state.snapshots) snapshot.seen = NO;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        ICADGeometry(state, root, package);
        BOOL replace = [ICADConfiguration[state.expanded ? @"albumExpandedEnabled" : @"albumReplacementEnabled"] boolValue];
        BOOL transparent = left && replace && ICADFrames && [ICADConfiguration[@"albumHideBackdrop"] boolValue];
        ICADLayerSnapshot *base = ICADOwn(state,package.layer);
        if (transparent) {
            // Keep the original package intact. A private sibling replaces only
            // this album package, not its accessory, the island, or any control.
            CGRect box = [package convertRect:package.bounds toView:root];
            if (!ICADFiniteRect(box)) { [state restore]; return; }
            CGFloat d = MIN(box.size.width,box.size.height);
            CALayer *art = state.clearArt;
            if (!art) {
                state.clearArt = art = [CALayer layer];
                art.contentsGravity = kCAGravityResizeAspect;
            }
            if (art.superlayer != root.layer) [root.layer insertSublayer:art above:package.layer];
            art.bounds = CGRectMake(0,0,d,d);
            art.position = CGPointMake(CGRectGetMidX(box),CGRectGetMidY(box));
            art.cornerRadius = [ICADConfiguration[@"albumEnabled"] boolValue] &&
                [ICADConfiguration[@"albumCircle"] boolValue] ? d/2 : 0;
            art.masksToBounds = art.cornerRadius > 0;
            ICADDecorateLayer(state,art,2);
            if (!art.contents || art.superlayer != root.layer) { [state restore]; return; }
            [base applyOpacity:0];
        } else {
            [base restoreOpacity]; [state detachArt];
        }
        // Breadth-first: <=20 nodes at EACH depth, depth 0..7, <=160 total.
        // Restore never reuses this bounded discovery tree.
        NSArray<CALayer *> *level = transparent ? @[] : @[package.layer];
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
        // Full ownership registry revokes detached/renamed/non-square/budget-
        // excluded layers; never trust discovery to find everything we own.
        for (ICADLayerSnapshot *snapshot in [state.snapshots copy]) {
            if (!snapshot.seen || objc_getAssociatedObject(snapshot.layer, &ICADLayerKey) != snapshot) {
                [snapshot restore]; [state.snapshots removeObject:snapshot];
            }
        }
        ICADCaptureTransitionEvidence(state, root, package, presentation, left);
    } @catch (__unused NSException *exception) { [state restore]; }
    @finally { [CATransaction commit]; }
}
static void ICADRefresh(void) {
    if (!ICADFresh()) { ICADRevoke(); return; }
    for (ICADState *state in ICADStates.allObjects) ICADApply(state);
}

#pragma mark - Layout continuity; structural hooks retain safety restore
static void ICADPrepareNativeLayout(ICADState *state) {
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (ICADLayerSnapshot *snapshot in state.snapshots) {
        [snapshot restoreGeometry]; [snapshot restoreOpacity];
        // Expose native MODEL contents/shape for layout's reads, without
        // removing owned presentation animations or their phase. Reapply in
        // the same transaction, so layout cannot turn old replacement pixels
        // into a new native baseline or feed our radius back into its model.
        CALayer *layer = snapshot.layer;
        if (objc_getAssociatedObject(layer, &ICADLayerKey) != snapshot) continue;
        if (snapshot.hasContents && layer.contents == snapshot.appliedContents)
            layer.contents = snapshot.originalContents;
        [snapshot restoreShape];
    }
    [CATransaction commit];
}
static ICADState *ICADBefore(id object, BOOL structural) {
    if (!NSThread.isMainThread) return nil;
    // A previously decorated object may have been reused/reclassed. Matching
    // gates only NEW state creation, never restoration of existing ownership.
    ICADState *state = ICADStateFor(object, object_getClass(object) == ICADArtworkClass);
    if (!state) return nil;
    BOOL outermost = state.hookDepth++ == 0;
    if (outermost || structural) {
        UIView *root = (UIView *)object;
        if (state.transition.pending) {
            if (!root.window && ICADTransitionDetachedAuthorized(state)) return state;
            if (root.window) {
                if (!ICADResumeAttachedTransition(state, root)) { state.transitionRejected = YES; return state; }
            } else { [state restore]; state.transitionRejected = YES; return state; }
        }
        // Keep a verified, same-host presentation alive across native package,
        // image and movement updates; post-detach callbacks get only the local
        // identity-pinned transition lease above.
        if (ICADFresh() && ICADMatch(root)) {
            ICADPrepareNativeLayout(state);
            return state;
        }
        if (ICADBeginDetachedTransition(state, root)) return state;
        [state restore];
        // Reuse may move an owned layer here from another artwork state. Use
        // the full weak registry, not a depth-limited discovery of the new tree.
        for (CALayer *layer in ICADOwnedLayers.allObjects) {
            for (CALayer *parent = layer; parent; parent = parent.superlayer) {
                if (parent == root.layer) {
                    [(ICADLayerSnapshot *)objc_getAssociatedObject(layer, &ICADLayerKey) restore];
                    break;
                }
            }
        }
    }
    return state;
}
static void ICADAfter(ICADState *state) {
    if (!state || --state.hookDepth != 0) return;
    if (state.transitionRejected) {
        state.transitionRejected = NO; [state restore]; return;
    }
    ICADApply(state);
    // A minimal/leading hand-off can finish after this layout. Re-evaluate
    // the current host, never a retained old material or lease.
    if (state.transitionQueued || !state.root.window || !ICADFrames || !ICADFresh()) return;
    state.transitionQueued = YES;
    __weak ICADState *weakState = state;
    dispatch_async(dispatch_get_main_queue(), ^{
        ICADState *current = weakState;
        current.transitionQueued = NO;
        if (current && !current.hookDepth) ICADApply(current);
    });
}
static void ICADLayout(id object, SEL command) {
    BOOL main = NSThread.isMainThread;
    if (main) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, NO);
    @try { ((void (*)(id, SEL))ICADLayoutOriginal)(object, command); }
    @finally { ICADAfter(state); if (main) [CATransaction commit]; }
}
static void ICADPackage(id object, SEL command) {
    BOOL transaction = NSThread.isMainThread && ICADFrames && ICADFresh();
    if (transaction) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, YES);
    @try { ((void (*)(id, SEL))ICADPackageOriginal)(object, command); }
    @finally { ICADAfter(state); if (transaction) [CATransaction commit]; }
}
static void ICADImage(id object, SEL command, id image, BOOL animated) {
    BOOL transaction = NSThread.isMainThread && ICADFrames && ICADFresh();
    if (transaction) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, YES);
    @try {
        if (transaction && state) {
            UIView *package = ICADMatch(object); BOOL left = NO;
            @try {
                int mode = package ? ICADPresentation(object,package,&left) : -1;
                if (mode >= 0 && [ICADConfiguration[@"enabled"] boolValue] &&
                    [ICADConfiguration[mode ? @"albumExpandedEnabled" : @"albumReplacementEnabled"] boolValue]) animated = NO;
            } @catch (__unused NSException *ignored) { }
        }
        ((void (*)(id, SEL, id, BOOL))ICADImageOriginal)(object, command, image, animated); }
    @finally { ICADAfter(state); if (transaction) [CATransaction commit]; }
}
static void ICADMove(id object, SEL command) {
    BOOL transaction = NSThread.isMainThread && ICADFrames && ICADFresh();
    if (transaction) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, YES);
    @try { ((void (*)(id, SEL))ICADMoveOriginal)(object, command); }
    @finally { ICADAfter(state); if (transaction) [CATransaction commit]; }
}
static void ICADSuperview(id object, SEL command) {
    BOOL transaction = NSThread.isMainThread && ICADFrames && ICADFresh();
    if (transaction) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, YES);
    @try { ((void (*)(id, SEL))ICADSuperviewOriginal)(object, command); }
    @finally { ICADAfter(state); if (transaction) [CATransaction commit]; }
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
        NSSelectorFromString(@"setCurrentImage:animated:"), @selector(didMoveToWindow),
        @selector(didMoveToSuperview)};
    Method methods[5];
    for (unsigned i = 0; i < 5; ++i) {
        methods[i] = class_getInstanceMethod(artwork, selectors[i]);
        if (!ICADSignature(methods[i], i == 2)) return NO;
    }
    ICADArtworkClass = artwork; ICADPackageClass = package; ICADWindowClass = window;
    IMP replacements[] = {(IMP)ICADLayout, (IMP)ICADPackage, (IMP)ICADImage, (IMP)ICADMove,
        (IMP)ICADSuperview};
    IMP *originals[] = {&ICADLayoutOriginal, &ICADPackageOriginal, &ICADImageOriginal,
        &ICADMoveOriginal, &ICADSuperviewOriginal};
    for (unsigned i = 0; i < 5; ++i) {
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
static ICDecorationAsset *ICADCachedAsset; // ICADQueue, exactly one entry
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
    if (!ICADReady || !ICADRequestID || ICADChangeQueued) return;
    if (ICADReading) { ICADReadAgain = YES; return; }
    ICADReading = YES; ICADReadAgain = NO;
    NSUInteger generation = ICADGeneration;
    NSString *requestID = [ICADRequestID copy];
    ICDecorationAsset *installedAsset = ICADAsset;
    dispatch_async(ICADQueue, ^{
        @autoreleasepool {
            NSDictionary *envelope = nil;
            BOOL awaiting = NO;
            if (ICDecorationRequest(requestID))
                envelope = ICADCheckedEnvelope(ICDecorationReadEnvelopeStatus(requestID, &awaiting), requestID);
            CFTimeInterval verifiedAt = CACurrentMediaTime();
            NSTimeInterval readWall = NSDate.date.timeIntervalSince1970;
            CFTimeInterval verifiedDeadline = envelope ? verifiedAt +
                fmin(6, 6 - (readWall - [envelope[@"publishedAt"] doubleValue])) : 0;
            ICDecorationAsset *asset = nil;
            if (envelope) {
                NSDictionary *config = envelope[@"configuration"];
                NSData *material = envelope[@"material"];
                BOOL sameAsset = [config[@"albumSelectedID"] isEqual:installedAsset.identifier] &&
                    [material isEqualToData:installedAsset.material];
                BOOL enabled = [config[@"enabled"] boolValue];
                // Strict ACK is required even for this preflight. Stop only
                // old replacement contents before new bytes decode; style and
                // rotation remain independent. Global disable revokes all.
                if (!enabled || !sameAsset) dispatch_async(dispatch_get_main_queue(), ^{
                    if (ICADTicket(generation, ICADGeneration, [requestID isEqualToString:ICADRequestID])) {
                        if (!enabled || !ICADFresh()) ICADRevoke();
                        else {
                            [CATransaction begin]; [CATransaction setDisableActions:YES];
                            for (CALayer *layer in ICADOwnedLayers.allObjects)
                                [(ICADLayerSnapshot *)objc_getAssociatedObject(layer, &ICADLayerKey) restoreContents];
                            for (ICADState *state in ICADStates.allObjects) [state detachArt];
                            [CATransaction commit];
                            ICADFrames = nil; ICADAsset = nil;
                        }
                    }
                });
                asset = ICDecorationPrepareAsset(config[@"albumSelectedID"], material, ICADCachedAsset);
                ICADCachedAsset = asset;
            }
            ICDecorationFrames *frames = ICADUsableFrames(asset.frames) ? asset.frames : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                ICADReading = NO;
                if (ICADTicket(generation, ICADGeneration, [requestID isEqualToString:ICADRequestID])) {
                    if (!envelope) {
                        // Only a validated different-request ACK is a pending
                        // response. Never mask owner/root/lock/freshness errors.
                        // Existing presentation cannot renew or gain settings.
                        if (!ICADWaitAllowed(awaiting, ![requestID isEqual:ICADInstalledRequestID], ICADFresh())) ICADRevoke();
                        if (awaiting && ![requestID isEqual:ICADInstalledRequestID] && ICADPendingRetries++ < 12) {
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC),
                                dispatch_get_main_queue(), ^{
                                    if (ICADTicket(generation, ICADGeneration, [requestID isEqual:ICADRequestID])) ICADRead();
                                });
                        }
                    } else {
                        NSTimeInterval wall = NSDate.date.timeIntervalSince1970;
                        CFTimeInterval monotonic = CACurrentMediaTime();
                        // A NEW strict ACK creates the new history, never the
                        // source notification or a different-request envelope.
                        if (![requestID isEqual:ICADInstalledRequestID]) {
                            ICADHistoryReset(&ICADHistory); ICADInstalledRequestID = requestID;
                        }
                        if (!ICADHistoryAdmit(&ICADHistory, wall, [envelope[@"publishedAt"] doubleValue],
                                               monotonic, verifiedDeadline)) ICADRevoke();
                        else {
                            BOOL changed = ![ICADConfiguration isEqual:envelope[@"configuration"]] || ICADAsset != asset;
                            if (ICADFrames != frames) ICADAnimationEpoch = monotonic;
                            else if (frames) {
                                double old = [ICADConfiguration[@"albumPlaybackSpeed"] doubleValue];
                                double rate = [envelope[@"configuration"][@"albumPlaybackSpeed"] doubleValue];
                                if (rate > 0 && old != rate)
                                    ICADAnimationEpoch = monotonic - fmod((monotonic - ICADAnimationEpoch) * old, frames.duration) / rate;
                            }
                            ICADConfiguration = envelope[@"configuration"]; ICADAsset = asset; ICADFrames = frames;
                            ICADArmLease();
                            if (changed) ICADRefresh();
                        }
                    }
                }
                if (ICADReadAgain) { ICADReadAgain = NO; ICADRead(); }
            });
        }
    });
}
static void ICADChanged(void) {
    // Retire in-flight results immediately; coalesce source slider/toggle bursts.
    // Do not restore a still-leased old presentation merely because notify fired.
    // No new settings/material are used until this request is strictly acked.
    ++ICADGeneration; ICADPendingRetries = 0;
    ICADRequestID = NSUUID.UUID.UUIDString;
    if (ICADChangeQueued) return;
    ICADChangeQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC),
        dispatch_get_main_queue(), ^{ ICADChangeQueued = NO; ICADRead(); });
}
static void ICADStart(void) {
    ICADStates = [NSHashTable weakObjectsHashTable];
    ICADOwnedLayers = [NSHashTable weakObjectsHashTable];
    ICADQueue = dispatch_queue_create("com.jsxl.islandcanvas.album.reader", DISPATCH_QUEUE_SERIAL);
    // This capability is idempotent with expanded runtime; no change of domain
    // and no bridge request/read is possible before success on the main queue.
    if (!ICUseExpandedRemoteStore()) return;
    ICADReady = YES;
    int sourceToken = -1, bridgeToken = -1, requestToken = -1;
    (void)notify_register_dispatch(ICDecorationBridgeNeedsRequestNotification.UTF8String, &requestToken,
        dispatch_get_main_queue(), ^(__unused int token) {
            // If a new request already awaits ACK, don't invalidate it again.
            if (!ICADRequestID || [ICADRequestID isEqual:ICADInstalledRequestID]) ICADChanged();
            else ICADRead();
        });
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
