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
#import <stdlib.h>
#import "../Shared/ICShared.h"
#import "../Shared/ICDeviceSupport.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICDecorationMedia.h"
#import "ICDecorationBridge.h"
#import "ICExpandedAlbumGeometry.h"
#import "ICExpandedAlbumLink.h"
#import "../Shared/ICAlbumSidePolicy.h"
#import "ICAlbumReplacementPolicy.h"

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
static NSString * const ICADHeartbeatKey = @"com.jsxl.islandcanvas.album.heartbeat";
static NSString * const ICADSuppressionKey = @"com.jsxl.islandcanvas.album.native-suppression";
static NSString * const ICADAnimationOwnerKey = @"icAlbumDecorationOwner";
static char ICADStateKey, ICADLayerKey;
static NSHashTable *ICADStates, *ICADOwnedLayers;
static Class ICADArtworkClass, ICADPackageClass, ICADWindowClass;
static IMP ICADLayoutOriginal, ICADPackageOriginal, ICADImageOriginal, ICADMoveOriginal;
static NSDictionary *ICADConfiguration;
static ICDecorationFrames *ICADFrames, *ICADExpandedFrames;
static ICDecorationAsset *ICADAsset, *ICADExpandedAsset;
static NSString *ICADRequestID;
// Installed presentation retains only its original, unextended lease while a
// different generation awaits strict acknowledgement. It cannot adopt bytes.
static NSString *ICADInstalledRequestID;
static BOOL ICADChangeQueued;
static NSUInteger ICADGeneration, ICADLeaseToken, ICADPendingRetries;
static ICADLeaseHistory ICADHistory;
static CFTimeInterval ICADCompactAnimationEpoch, ICADExpandedAnimationEpoch;
static dispatch_queue_t ICADQueue;
static BOOL ICADReady, ICADReading, ICADReadAgain;
static char ICADSlotOwnerKey, ICADHostBindingKey;
static Class ICADPlayerClass, ICADAccessoryClass;
static IMP ICADSlotOriginals[4];
static BOOL ICADSlotInstalled[4];
static BOOL ICADSlotHooksReady, ICADSlotRefreshQueued, ICADSampleReentered;
static NSUInteger ICADSlotGeneration, ICADSampleDepth;
static BOOL ICADType(Method method, unsigned index, const char *expected, BOOL result);
static BOOL ICADSubclass(Class candidate, Class base);
static void ICADRead(void);
static void ICADRestoreAll(void);
static void ICADRefresh(void);

@class ICADState;
@interface ICADLayerSnapshot : NSObject
@property(nonatomic, weak) CALayer *layer;
@property(nonatomic, weak) UIView *clipView;
@property(nonatomic, copy) NSString *token;
@property(nonatomic) BOOL hasTransform, hasRadius, hasMasks, hasClips, hasContents, seen;
@property(nonatomic, weak) ICADState *state;
@property(nonatomic, strong) ICDecorationFrames *frames;
@property(nonatomic) double spin, phase, phaseTime, playback;
@property(nonatomic) BOOL hasOpacity, heartbeatEnabled, synchronizedPlayback;
@property(nonatomic) BOOL hasSuppressionMask;
@property(nonatomic, strong) CALayer *originalSuppressionMask, *suppressionMask;
@property(nonatomic) BOOL hasShapeMask;
@property(nonatomic, strong) CALayer *originalShapeMask;
@property(nonatomic, strong) CAShapeLayer *shapeMask;
@property(nonatomic) float originalOpacity, appliedOpacity;
@property(nonatomic) double heartbeatSpeed;
@property(nonatomic) float heartbeatOpacity;
- (void)applyHeartbeat:(BOOL)enabled speed:(double)speed;
- (void)restoreHeartbeat;
- (void)applyOpacity:(float)opacity;
- (void)restoreOpacity;
- (BOOL)applySuppression;
- (void)restoreSuppression;
- (void)prepareOpacityForNativeLayout;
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
    BOOL ownsMask=self.hasShapeMask && layer.mask == self.shapeMask;
    // The native mask was intersected without changing its own geometry.
    // Detach it before restoring that exact pointer, even after native reuse.
    if (self.hasShapeMask && self.shapeMask.mask == self.originalShapeMask)
        self.shapeMask.mask = nil;
    if (ownsMask) layer.mask = self.originalShapeMask;
    self.hasRadius = self.hasMasks = self.hasShapeMask = NO;
    self.originalShapeMask = nil;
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
- (void)restoreHeartbeat {
    CALayer *layer = self.layer;
    if (layer && objc_getAssociatedObject(layer, &ICADLayerKey) == self) {
        CAAnimation *animation = [layer animationForKey:ICADHeartbeatKey];
        if ([[animation valueForKey:ICADAnimationOwnerKey] isEqual:self.token])
            [layer removeAnimationForKey:ICADHeartbeatKey];
    }
    self.heartbeatEnabled = NO;
    self.heartbeatOpacity = 0;
}
- (void)applyHeartbeat:(BOOL)enabled speed:(double)speed {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    speed = isfinite(speed) ? fmin(3.0, fmax(.1, speed)) : 1.0;
    CAAnimation *existing = [layer animationForKey:ICADHeartbeatKey];
    BOOL owned = [[existing valueForKey:ICADAnimationOwnerKey] isEqual:self.token];
    if (!enabled) { [self restoreHeartbeat]; return; }
    if (existing && !owned) return;
    CGFloat base = self.hasOpacity ? self.appliedOpacity : layer.opacity;
    if (owned && self.heartbeatEnabled && self.heartbeatSpeed == speed && self.heartbeatOpacity == base) return;
    if (owned) [layer removeAnimationForKey:ICADHeartbeatKey];
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    animation.values = @[@(base), @(base * .18), @(base), @(base * .35), @(base)];
    animation.keyTimes = @[@0, @.18, @.36, @.68, @1];
    animation.duration = 1.0 / speed; animation.repeatCount = HUGE_VALF;
    animation.beginTime = [layer convertTime:CACurrentMediaTime() fromLayer:nil];
    animation.calculationMode = kCAAnimationLinear;
    [animation setValue:self.token forKey:ICADAnimationOwnerKey];
    [layer addAnimation:animation forKey:ICADHeartbeatKey];
    self.heartbeatEnabled = YES; self.heartbeatSpeed = speed; self.heartbeatOpacity = base;
}
- (void)prepareOpacityForNativeLayout {
    CALayer *layer = self.layer;
    if (self.hasOpacity && layer && objc_getAssociatedObject(layer, &ICADLayerKey) == self &&
        layer.opacity == self.appliedOpacity) layer.opacity = self.originalOpacity;
}
- (void)restoreSuppression {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;
    if (self.hasSuppressionMask && layer.mask == self.suppressionMask)
        layer.mask = self.originalSuppressionMask;
    self.hasSuppressionMask = NO; self.originalSuppressionMask = nil;
}
- (BOOL)applySuppression {
    CALayer *layer = self.layer;
    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return NO;
    if (!self.hasSuppressionMask || layer.mask != self.suppressionMask)
        self.originalSuppressionMask = layer.mask;
    if (!self.suppressionMask) {
        self.suppressionMask = [CALayer layer];
        self.suppressionMask.name = ICADSuppressionKey;
        // An empty alpha mask isolates native pixels independently of any
        // native contents/opacity presentation animation, without deleting it.
        self.suppressionMask.backgroundColor = UIColor.clearColor.CGColor;
    }
    self.hasSuppressionMask = YES;
    layer.mask = self.suppressionMask;
    [self applyOpacity:0];
    return layer.mask == self.suppressionMask && layer.opacity == self.appliedOpacity;
}
- (void)restoreOpacity {
    [self restoreSuppression];
    [self restoreHeartbeat];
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
@property(nonatomic) BOOL expanded, left, transitionQueued, side, applying;
@property(nonatomic, weak) UIView *identityHost, *identityPackage, *identityOwner;
@property(nonatomic, weak) UIWindow *identityWindow;
@property(nonatomic, strong) CALayer *clearArt, *clearArtContainer;
@property(nonatomic, strong) ICDecorationAsset *presentedAsset;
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
    self.identityHost=nil; self.identityPackage=nil; self.identityOwner=nil; self.identityWindow=nil;
    self.side=NO; self.presentedAsset=nil;
}
- (void)detachArt {
    [self.clearArt removeFromSuperlayer]; self.clearArt = nil;
    [self.clearArtContainer removeFromSuperlayer]; self.clearArtContainer = nil;
}
- (void)dealloc {
    CALayer *art = _clearArt, *container = _clearArtContainer;
    NSArray *snapshots = [_snapshots copy];
    dispatch_block_t cleanup = ^{ [art removeFromSuperlayer]; [container removeFromSuperlayer]; for (ICADLayerSnapshot *snapshot in snapshots) [snapshot restore]; };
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
    ICADRestoreAll(); ICADConfiguration = nil; ICADFrames = ICADExpandedFrames = nil;
    ICADAsset = ICADExpandedAsset = nil;
    ICADHistoryRevoke(&ICADHistory, NSDate.date.timeIntervalSince1970, CACurrentMediaTime());
    ++ICADLeaseToken;
    ICExpandedRightStyleChanged();
}
static BOOL ICADFresh(void) {
    return ICADHistoryFresh(&ICADHistory, ICADConfiguration != nil,
                            NSDate.date.timeIntervalSince1970, CACurrentMediaTime());
}

static BOOL ICADFiniteRect(CGRect r) {
    return ICADRect(r.origin.x, r.origin.y, r.size.width, r.size.height);
}
// Fixed numeric facts only: no addresses, class names, titles, paths or images.
// At most two messages per reason and 24 total per process; never authorizes UI.
enum { ICADDiagMatch=1, ICADDiagSlots, ICADDiagAliases, ICADDiagOwner,
       ICADDiagPresentation, ICADDiagLayers, ICADDiagImage };
static void ICADDiagnose(unsigned reason, unsigned facts) {
    static unsigned counts[8], total;
    if (!NSThread.isMainThread || reason >= 8 || counts[reason] >= 2 || total >= 24) return;
    ++counts[reason]; ++total;
    NSLog(@"[IslandCanvas album] reason=%u facts=%u", reason, facts);
}
// Expanded backdrop isolation suppresses this exact artwork only, not its
// accessory. Its own model zero is admissible solely with the installed live
// asset, original lease, unchanged identities, and our sibling actually present.
static BOOL ICADOwnsHiddenArtwork(UIView *root) {
    ICADLayerSnapshot *snapshot=objc_getAssociatedObject(root.layer,&ICADLayerKey);
    ICADState *state=snapshot.state;
    CALayer *container=state.clearArtContainer;
    return object_getClass(root)==ICADArtworkClass && snapshot && state.root==root &&
        state.expanded && state.left && !state.side && ICADFresh() &&
        [ICADConfiguration[@"enabled"] boolValue] &&
        [ICADConfiguration[@"albumExpandedEnabled"] boolValue] &&
        [ICADConfiguration[@"albumExpandedReplacementEnabled"] boolValue] &&
        // Allow the installed zero during a verified backdrop ON->OFF commit;
        // ICADApply below still recollects presentation and restores it in-place.
        ICADExpandedFrames && state.presentedAsset==ICADExpandedAsset &&
        state.identityHost==root.superview && state.identityWindow==root.window &&
        snapshot.hasOpacity && snapshot.originalOpacity>.001 &&
        snapshot.appliedOpacity==0 && root.layer.opacity==0 &&
        container && container.superlayer==root.superview.layer &&
        state.clearArt.superlayer==container && state.clearArt.contents &&
        snapshot.hasSuppressionMask && root.layer.mask==snapshot.suppressionMask;
}
static UIView *ICADMatch(UIView *root) {
    if (object_getClass(root) != ICADArtworkClass || !ICADWindowClass ||
        object_getClass(root.window) != ICADWindowClass ||
        object_getClass(root.superview) != NSClassFromString(@"MRUActivityAccessoryView") ||
        !ICADFiniteRect(root.bounds) || !ICADFiniteRect(root.window.bounds)) {
        ICADDiagnose(ICADDiagMatch,1); return nil;
    }
    BOOL reached = NO;
    for (UIView *view = root; view; view = view.superview) {
        if (view.hidden || !isfinite(view.alpha) ||
            (view.alpha <= .001 && !ICADOwnsHiddenArtwork(view))) return nil;
        if (view == root.window) { reached = YES; break; }
    }
    if (!reached) return nil;
    UIView *package = nil;
    for (UIView *child in root.subviews) {
        if (object_getClass(child) != ICADPackageClass) continue;
        if (package) { ICADDiagnose(ICADDiagMatch,3); return nil; } // Ambiguous package: never pick a prefix winner.
        package = child;
    }
    if (!package) { ICADDiagnose(ICADDiagMatch,2); return nil; } // Nested/unknown wrappers are not authority.
    ICADLayerSnapshot *base = objc_getAssociatedObject(package.layer,&ICADLayerKey);
    BOOL owned = base.hasOpacity && base.state.clearArt.superlayer == root.layer && base.originalOpacity > .001 &&
        base.appliedOpacity == 0 && package.layer.opacity == 0;
    return package && !package.hidden && isfinite(package.alpha) && (package.alpha > .001 || owned) &&
        ICADFiniteRect(package.bounds) ? package : nil;
}
// Slots are observed only on the exact player class. Associations retain
// records, never the player/accessory/window. A record is discovery, not authority.
@interface ICADSlotOwner : NSObject
@property(nonatomic, weak) UIView *leading, *trailing, *detached, *minimal;
@end
@implementation ICADSlotOwner
@end
@interface ICADHostBinding : NSObject
@property(nonatomic, strong) NSHashTable<UIView *> *owners;
@property(nonatomic) BOOL everDetached;
@end
@implementation ICADHostBinding
- (instancetype)init { if ((self=[super init])) _owners=[NSHashTable weakObjectsHashTable]; return self; }
@end
static SEL ICADSlotSelector(unsigned slot) {
    return NSSelectorFromString(slot==0 ? @"leadingView" : (slot==1 ? @"trailingView" :
        (slot==2 ? @"detachedMinimalView" : @"minimalView")));
}
static void ICADQueueSlotRefresh(void) {
    if (ICADSlotRefreshQueued || !ICADStates.count) return;
    ICADSlotRefreshQueued=YES;
    dispatch_async(dispatch_get_main_queue(), ^{ ICADSlotRefreshQueued=NO; ICADRefresh(); });
}
static void ICADObserveSlot(id owner, unsigned slot, id returned) {
    if (!NSThread.isMainThread || object_getClass(owner)!=ICADPlayerClass || slot>3) return;
    ICADSlotOwner *record=objc_getAssociatedObject(owner,&ICADSlotOwnerKey);
    if (!record) { record=[ICADSlotOwner new]; objc_setAssociatedObject(owner,&ICADSlotOwnerKey,record,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    UIView *host=object_getClass(returned)==ICADAccessoryClass ? returned : nil;
    UIView *old=slot==0 ? record.leading : (slot==1 ? record.trailing : (slot==2 ? record.detached : record.minimal));
    if (slot==0) record.leading=host; else if (slot==1) record.trailing=host;
    else if (slot==2) record.detached=host; else record.minimal=host;
    if (host) {
        ICADHostBinding *binding=objc_getAssociatedObject(host,&ICADHostBindingKey);
        if (!binding) { binding=[ICADHostBinding new]; objc_setAssociatedObject(host,&ICADHostBindingKey,binding,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        [binding.owners addObject:owner];
        if (slot>=2) binding.everDetached=YES;
    }
    if (old!=host) { ++ICADSlotGeneration; ICADQueueSlotRefresh(); }
}
static id ICADSlotGet(id object, SEL command, unsigned slot) {
    id returned=((id (*)(id,SEL))ICADSlotOriginals[slot])(object,command);
    ICADObserveSlot(object,slot,returned);
    return returned;
}
static id ICADLeading(id object, SEL command) { return ICADSlotGet(object,command,0); }
static id ICADTrailing(id object, SEL command) { return ICADSlotGet(object,command,1); }
static id ICADDetached(id object, SEL command) { return ICADSlotGet(object,command,2); }
static id ICADMinimal(id object, SEL command) { return ICADSlotGet(object,command,3); }
static BOOL ICADSlotObjects(UIView *owner, UIView **leading, UIView **trailing, UIView **detached) {
    if (!ICADSlotHooksReady || object_getClass(owner)!=ICADPlayerClass) return NO;
    UIView *values[4]={nil,nil,nil,nil};
    unsigned available=0;
    for (unsigned i=0;i<4;++i) {
        if (!ICADSlotInstalled[i]) continue;
        id value=((id (*)(id,SEL))objc_msgSend)(owner,ICADSlotSelector(i));
        if (value && object_getClass(value)!=ICADAccessoryClass) {
            ICADDiagnose(ICADDiagSlots,16u+i); return NO;
        }
        values[i]=value;
        if (i>=2) available|=1u<<(i-2);
    }
    int choice=ICAlbumDetachedGetterChoice(available,values[2]==values[3]);
    if (choice<0) { ICADDiagnose(ICADDiagAliases,available); return NO; }
    *leading=values[0]; *trailing=values[1]; *detached=values[choice];
    return YES;
}
static BOOL ICADVisibleInWindow(UIView *view, UIWindow *window) {
    if (!view || !window || object_getClass(window)!=ICADWindowClass || view.window!=window) return NO;
    for (unsigned depth=0;view && depth<32;++depth,view=view.superview) {
        if (view.hidden || !isfinite(view.alpha) ||
            (view.alpha<=.001 && !ICADOwnsHiddenArtwork(view))) return NO;
        if (view==window) return YES;
    }
    return NO;
}
static BOOL ICADSideController(UIView *owner, BOOL *expanded, BOOL *onScreen) {
    SEL getter=NSSelectorFromString(@"_viewControllerForAncestor");
    Method get=class_getInstanceMethod(object_getClass(owner),getter);
    if (!get || method_getNumberOfArguments(get)!=2 || !ICADType(get,0,"@",YES) ||
        !ICADType(get,0,"@",NO) || !ICADType(get,1,":",NO)) return NO;
    id controller=((id (*)(id,SEL))objc_msgSend)(owner,getter);
    Class type=NSClassFromString(@"MRUActivityNowPlayingViewController");
    if (!type || ![controller isKindOfClass:type] || ((UIViewController *)controller).viewIfLoaded!=owner) return NO;
    SEL selectors[]={NSSelectorFromString(@"isExpanded"),NSSelectorFromString(@"isOnScreen")};
    BOOL values[2];
    for (unsigned i=0;i<2;++i) {
        Method method=class_getInstanceMethod(object_getClass(controller),selectors[i]);
        if (!method || method_getNumberOfArguments(method)!=2 ||
            !(ICADType(method,0,"B",YES) || ICADType(method,0,"c",YES)) ||
            !ICADType(method,0,"@",NO) || !ICADType(method,1,":",NO)) return NO;
        values[i]=((BOOL (*)(id,SEL))objc_msgSend)(controller,selectors[i]);
    }
    *expanded=values[0]; *onScreen=values[1]; return YES;
}
// Recollect current evidence on every behavioral entry. Unknown observed hosts
// terminate; only a host never observed by this path keeps legacy compatibility.
static int ICADHostKind(UIView *root, UIView *package, UIView **resolvedOwner) {
    if (resolvedOwner) *resolvedOwner=nil;
    if (ICADSampleDepth) { ICADSampleReentered=YES; return ICAlbumSideUnknown; }
    ICADSampleReentered=NO; ++ICADSampleDepth;
    int decision=ICAlbumSideUnknown;
    @try {
        UIView *host=root.superview; UIWindow *window=root.window;
        // Bounded ancestry discovery is optional. Detached hosts are found by
        // the exact player's observed getter, not by scanning another tree.
        if (ICADSlotHooksReady) {
            UIView *ancestor=host;
            for (unsigned depth=0;ancestor && depth<16;++depth,ancestor=ancestor.superview) {
                if (object_getClass(ancestor)==ICADPlayerClass) {
                    UIView *l=nil,*t=nil,*d=nil;
                    (void)ICADSlotObjects(ancestor,&l,&t,&d); break;
                }
            }
        }
        ICADHostBinding *binding=objc_getAssociatedObject(host,&ICADHostBindingKey);
        ICAlbumSideEvidence evidence={0};
        evidence.observed=binding!=nil; evidence.everDetached=binding.everDetached;
        if (!binding) { decision=ICAlbumSideDecide(evidence); return decision; }
        NSUInteger generation=ICADSlotGeneration;
        UIView *selectedOwner=nil,*leading=nil,*trailing=nil,*detached=nil;
        BOOL slotsValid=ICADSlotHooksReady;
        for (UIView *owner in binding.owners.allObjects) {
            UIView *l=nil,*t=nil,*d=nil;
            if (!ICADSlotObjects(owner,&l,&t,&d)) { slotsValid=NO; continue; }
            if (l!=host && t!=host && d!=host) { [binding.owners removeObject:owner]; continue; }
            ++evidence.currentOwners;
            selectedOwner=owner; leading=l; trailing=t; detached=d;
        }
        evidence.slotsValid=slotsValid;
        evidence.exactHost=object_getClass(host)==ICADAccessoryClass;
        evidence.visibleWindow=ICADVisibleInWindow(root,window) && ICADVisibleInWindow(host,window) &&
            ICADVisibleInWindow(selectedOwner,window);
        BOOL expanded=NO,onScreen=NO;
        evidence.trustedController=selectedOwner && ICADSideController(selectedOwner,&expanded,&onScreen);
        evidence.expanded=expanded; evidence.onScreen=onScreen;
        evidence.leadingIsHost=leading==host; evidence.trailingIsHost=trailing==host;
        evidence.detachedIsHost=detached==host;
        CGPoint center=[package convertPoint:CGPointMake(CGRectGetMidX(package.bounds),CGRectGetMidY(package.bounds)) toView:window];
        evidence.centerX=isfinite(center.y) ? center.x : NAN;
        evidence.windowOrigin=window.bounds.origin.x; evidence.windowWidth=window.bounds.size.width;
        evidence.stableGeneration=generation==ICADSlotGeneration && root.superview==host &&
            root.window==window && ICADMatch(root)==package;
        evidence.reentered=ICADSampleReentered;
        decision=ICAlbumSideDecide(evidence);
        if (decision==ICAlbumSideUnknown) ICADDiagnose(ICADDiagOwner,
            (evidence.currentOwners==1 ? 1u : 0u) | (evidence.slotsValid ? 2u : 0u) |
            (evidence.visibleWindow ? 4u : 0u) | (evidence.trustedController ? 8u : 0u) |
            (evidence.onScreen ? 16u : 0u) | (evidence.detachedIsHost ? 32u : 0u) |
            (evidence.stableGeneration ? 64u : 0u) | (evidence.reentered ? 128u : 0u));
        if (decision!=ICAlbumSideUnknown && resolvedOwner) *resolvedOwner=selectedOwner;
    } @catch (__unused NSException *exception) { decision=ICAlbumSideUnknown; }
    @finally { --ICADSampleDepth; }
    return decision;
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
// Apply and image hooks share this authorization; unknown never falls through
// to the compact size fallback. Side is orthogonal to expanded presentation.
static int ICADResolvePresentation(UIView *root, UIView *package, BOOL *left,
                                   BOOL *side, UIView **owner) {
    int hostKind=ICADHostKind(root,package,owner);
    *side=hostKind==ICAlbumSideDetached;
    if (hostKind==ICAlbumSideUnknown) return -1;
    if (*side) { *left=NO; return 0; }
    return ICADPresentation(root,package,left);
}
static void ICADGeometry(ICADState *state, UIView *root, UIView *package) {
    ICADLayerSnapshot *snapshot = ICADOwn(state, package.layer);
    NSDictionary *config = ICADConfiguration;
    if (state.side) {
        // Never inherit main left/right scale or offset. A missing/invalid
        // side value is exactly 1, not another host's geometry setting.
        double scale=ICAlbumSideScale([config[@"albumSideScale"] doubleValue]);
        if (![config[@"albumEnabled"] boolValue] || scale==1 ||
            !ICADFiniteRect(root.bounds) || !ICADFiniteRect(package.bounds)) {
            [snapshot restoreGeometry];
            ICADLayerSnapshot *outer=objc_getAssociatedObject(root.layer,&ICADLayerKey);
            if (outer.state==state) [outer restoreGeometry];
            return;
        }
        CALayer *layer=package.layer;
        if (!snapshot.hasTransform || !CATransform3DEqualToTransform(layer.transform,snapshot.appliedTransform))
            snapshot.originalTransform=layer.transform;
        snapshot.hasTransform=YES;
        snapshot.appliedTransform=CATransform3DConcat(snapshot.originalTransform,CATransform3DMakeScale(scale,scale,1));
        if (!CATransform3DEqualToTransform(layer.transform,snapshot.appliedTransform)) layer.transform=snapshot.appliedTransform;
        if (!snapshot.hasClips || package.clipsToBounds!=snapshot.appliedClips) snapshot.originalClips=package.clipsToBounds;
        snapshot.clipView=package; snapshot.hasClips=YES; snapshot.appliedClips=NO;
        if (package.clipsToBounds) package.clipsToBounds=NO;
        ICADLayerSnapshot *outer=ICADOwn(state,root.layer);
        if (scale>1) {
            if (!outer.hasClips || root.clipsToBounds!=outer.appliedClips) outer.originalClips=root.clipsToBounds;
            outer.clipView=root; outer.hasClips=YES; outer.appliedClips=NO;
            if (root.clipsToBounds) root.clipsToBounds=NO;
        } else [outer restoreGeometry];
        return;
    }
    if (state.expanded) {
        [snapshot restoreGeometry];
        // Root is now also owned for shape/suppression, so it stays seen even
        // after scale/offset return to defaults. Release this geometry lease
        // explicitly before recomputing; do not tear down its other ownership.
        ICADLayerSnapshot *outerGeometry=objc_getAssociatedObject(root.layer,&ICADLayerKey);
        if (outerGeometry.state==state) [outerGeometry restoreGeometry];
        if (![config[@"albumExpandedEnabled"] boolValue] || !state.left ||
            !ICADFiniteRect(root.bounds) || !ICADFiniteRect(package.bounds)) return;
        CGRect box = [package convertRect:package.bounds toView:root];
        if (!ICADFiniteRect(box)) return;
        ICAlbumPlacement placement = ICExpandedAlbumPlacement(box.size.width, box.size.height, root.bounds.size.width, root.bounds.size.height,
            [config[@"albumExpandedScale"] doubleValue], [config[@"albumExpandedOffsetX"] doubleValue],
            [config[@"albumExpandedOffsetY"] doubleValue]);
        CGFloat scale = placement.scale, dx = placement.dx, dy = placement.dy;
        if (scale == 1 && dx == 0 && dy == 0) return;
        // Only the confirmed artwork view may clip its enlarged package or clearArt.
        // Restore its original clip flag on the next native layout or ownership loss.
        if (scale > 1 || dx != 0 || dy != 0) {
            ICADLayerSnapshot *outer = ICADOwn(state, root.layer);
            if (!outer.hasClips || root.clipsToBounds != outer.appliedClips) outer.originalClips = root.clipsToBounds;
            outer.clipView = root; outer.hasClips = YES; outer.appliedClips = NO;
            if (root.clipsToBounds) root.clipsToBounds = NO;
        }
        CALayer *layer = package.layer;
        snapshot.originalTransform = layer.transform; snapshot.hasTransform = YES;
        snapshot.appliedTransform = CATransform3DConcat(snapshot.originalTransform,
            CATransform3DTranslate(CATransform3DMakeScale(scale, scale, 1), dx/scale, dy/scale, 0));
        if (!CATransform3DEqualToTransform(layer.transform, snapshot.appliedTransform)) layer.transform = snapshot.appliedTransform;
        if (!snapshot.hasClips || package.clipsToBounds != snapshot.appliedClips) snapshot.originalClips = package.clipsToBounds;
        snapshot.clipView = package; snapshot.hasClips = YES; snapshot.appliedClips = NO;
        if (package.clipsToBounds) package.clipsToBounds = NO;
        return;
    }
    if (![config[@"albumEnabled"] boolValue] || !ICADCompact(root.bounds.size.width,root.bounds.size.height)) { [snapshot restoreGeometry]; return; }
    UIWindow *window = root.window;
    CGPoint center = [package convertPoint:CGPointMake(CGRectGetMidX(package.bounds), CGRectGetMidY(package.bounds)) toView:window];
    if (!isfinite(center.y)) { [snapshot restoreGeometry]; return; }
    int side = ICADSide(center.x, window.bounds.origin.x, window.bounds.size.width);
    if (!side) { [snapshot restoreGeometry]; return; }
    double scale = [config[side < 0 ? @"albumLeftScale" : @"albumRightScale"] doubleValue];
    double offset = side < 0 ? [config[@"albumLeftOffset"] doubleValue] : 0;
    if (!isfinite(scale) || scale < .5 || scale > 1.5 || !isfinite(offset) || offset < -5 || offset > 5 || (scale == 1 && offset == 0)) { [snapshot restoreGeometry]; return; }
    CALayer *layer = package.layer;
    if (!snapshot.hasTransform || !CATransform3DEqualToTransform(layer.transform, snapshot.appliedTransform)) snapshot.originalTransform = layer.transform;
    snapshot.hasTransform = YES;
    snapshot.appliedTransform = CATransform3DConcat(snapshot.originalTransform, CATransform3DTranslate(CATransform3DMakeScale(scale, scale, 1), offset / scale, 0, 0));
    if (!CATransform3DEqualToTransform(layer.transform, snapshot.appliedTransform)) layer.transform = snapshot.appliedTransform;
    if (!snapshot.hasClips || package.clipsToBounds != snapshot.appliedClips) snapshot.originalClips = package.clipsToBounds;
    snapshot.clipView = package; snapshot.hasClips = YES; snapshot.appliedClips = NO;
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
// Clip the exact rendered cover too, not only its optional front/back wrapper.
// Shape writes share the same compare-and-restore owner as contents/geometry.
static void ICADApplyCircle(ICADLayerSnapshot *snapshot, BOOL enabled) {
    CALayer *layer = snapshot.layer;
    if (!layer || objc_getAssociatedObject(layer,&ICADLayerKey) != snapshot) return;
    double radius = enabled ? ICAlbumCircleRadius(layer.bounds.size.width,layer.bounds.size.height) : 0;
    if (radius <= 0) { [snapshot restoreShape]; return; }
    if (!snapshot.hasRadius || layer.cornerRadius != snapshot.appliedRadius)
        snapshot.originalRadius = layer.cornerRadius;
    if (!snapshot.hasMasks || layer.masksToBounds != snapshot.appliedMasks)
        snapshot.originalMasks = layer.masksToBounds;
    snapshot.hasRadius = snapshot.hasMasks = YES;
    snapshot.appliedRadius = radius; snapshot.appliedMasks = YES;
    if (layer.cornerRadius != snapshot.appliedRadius) layer.cornerRadius = snapshot.appliedRadius;
    if (!layer.masksToBounds) layer.masksToBounds = YES;
}
// The exact artwork root may paint outside its named package leaves. Shape
// that same authorized root for native albums too; no material is required.
static BOOL ICADApplyNativeCircle(ICADState *state, UIView *root, UIView *package,
                                  BOOL enabled) {
    ICADLayerSnapshot *snapshot=ICADOwn(state,root.layer);
    if (!enabled) { [snapshot restoreShape]; return YES; }
    CGRect cover=[package convertRect:package.bounds toView:root];
    ICAlbumNativeCircleGeometry circle=ICAlbumNativeCircleBounds(cover.origin.x,
        cover.origin.y,cover.size.width,cover.size.height);
    if (!circle.valid || !ICADFiniteRect(root.bounds)) { [snapshot restoreShape]; return NO; }
    CALayer *layer=root.layer;
    if (!snapshot.hasShapeMask || layer.mask!=snapshot.shapeMask) {
        if (snapshot.hasShapeMask && snapshot.shapeMask.mask==snapshot.originalShapeMask)
            snapshot.shapeMask.mask=nil;
        snapshot.originalShapeMask=layer.mask;
    }
    if (!snapshot.shapeMask) snapshot.shapeMask=[CAShapeLayer layer];
    CAShapeLayer *mask=snapshot.shapeMask;
    mask.bounds=layer.bounds;
    mask.position=CGPointMake(CGRectGetMidX(layer.bounds),CGRectGetMidY(layer.bounds));
    mask.fillColor=UIColor.blackColor.CGColor;
    mask.path=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(circle.x,circle.y,
        circle.diameter,circle.diameter)].CGPath;
    snapshot.hasShapeMask=YES;
    // The circle's bounds/position are the target's local coordinates, so its
    // native mask can be intersected unchanged in those same coordinates.
    // Never attach a mask to two owners at once or mutate native geometry.
    if (layer.mask!=mask) layer.mask=nil;
    mask.mask=snapshot.originalShapeMask;
    layer.mask=mask;
    return layer.mask==mask;
}
static void ICADDecorateLayer(ICADState *state, CALayer *layer, int role) {
    if (!ICADSquare(layer.bounds.size.width, layer.bounds.size.height) || !ICADFiniteRect(layer.bounds)) return;
    NSDictionary *config = ICADConfiguration;
    ICADLayerSnapshot *snapshot = ICADOwn(state, layer);
    if (role == 1) {
        [snapshot restoreRotation]; [snapshot restoreContents]; [snapshot restoreOpacity];
        BOOL circle = [config[state.expanded ? @"albumExpandedCircle" : @"albumCircle"] boolValue];
        BOOL shapeEnabled = state.expanded ? [config[@"albumExpandedEnabled"] boolValue] : [config[@"albumEnabled"] boolValue];
        ICADApplyCircle(snapshot,shapeEnabled && circle);
    }
    if (role != 2 && role != -2) return;
    // Expanded native artwork can render outside an absent/unusable wrapper.
    // Apply clipping to this exact cover leaf before replacement is optional.
    if (state.expanded) ICADApplyCircle(snapshot,[config[@"albumExpandedEnabled"] boolValue] &&
        [config[@"albumExpandedCircle"] boolValue]);
    else [snapshot restoreShape];
    ICDecorationFrames *frames = state.expanded ? ICADExpandedFrames : ICADFrames;
    BOOL rotationEnabled = [ICADConfiguration[state.expanded ? @"albumExpandedRotation" : @"albumRotation"] boolValue];
    NSInteger rotationDirection = [ICADConfiguration[state.expanded ? @"albumExpandedRotationDirection" : @"albumRotationDirection"] intValue];
    double rotationSpeed = [ICADConfiguration[state.expanded ? @"albumExpandedSpeed" : @"albumSpeed"] doubleValue];
    BOOL decorationEnabled = state.expanded ? [config[@"albumExpandedEnabled"] boolValue] : [config[@"albumEnabled"] boolValue];
    double spin = ICADSpin([config[@"enabled"] boolValue], decorationEnabled, rotationEnabled,
        rotationDirection, rotationSpeed, role < 0);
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
    BOOL replace = state.expanded ? [config[@"albumExpandedReplacementEnabled"] boolValue] : [config[@"albumReplacementEnabled"] boolValue];
    if (!replace || !frames) {
        [snapshot restoreContents]; [snapshot restoreOpacity]; return;
    }
    existing = [layer animationForKey:ICADContentsKey];
    owned = [[existing valueForKey:ICADAnimationOwnerKey] isEqual:snapshot.token];
    if (existing && !owned) return;
    BOOL syncPlayback = [config[state.expanded ? @"albumExpandedSyncPlayback" : @"albumSyncPlayback"] boolValue];
    double playback = syncPlayback && !state.expanded ? [config[@"albumSyncPlaybackSpeed"] doubleValue] :
        [config[state.expanded ? @"albumExpandedPlaybackSpeed" : @"albumPlaybackSpeed"] doubleValue];
    if (state.expanded && syncPlayback) playback = ICExpandedRightPlaybackSpeed(playback);
    [snapshot applyOpacity:[config[state.expanded ? @"albumExpandedOpacity" : @"albumOpacity"] floatValue]];
    [snapshot applyHeartbeat:[config[state.expanded ? @"albumExpandedHeartbeatEnabled" : @"albumHeartbeatEnabled"] boolValue]
        speed:[config[state.expanded ? @"albumExpandedHeartbeatSpeed" : @"albumHeartbeatSpeed"] doubleValue]];
    BOOL sameFrames = snapshot.frames == frames && snapshot.playback == playback && snapshot.synchronizedPlayback == syncPlayback;
    snapshot.playback = playback; snapshot.synchronizedPlayback = syncPlayback;
    if (!snapshot.hasContents || layer.contents != snapshot.appliedContents)
        snapshot.originalContents = layer.contents;
    snapshot.hasContents = YES; snapshot.frames = frames;
    snapshot.appliedContents = (__bridge id)frames.images.firstObject.CGImage;
    if (layer.contents != snapshot.appliedContents) layer.contents = snapshot.appliedContents;
    if (sameFrames && (frames.images.count < 2 || owned)) return;
    if (owned) [layer removeAnimationForKey:ICADContentsKey];
    if (frames.images.count > 1) {
        NSMutableArray *values = [NSMutableArray arrayWithCapacity:frames.images.count + 1];
        for (UIImage *image in frames.images) [values addObject:(__bridge id)image.CGImage];
        [values addObject:values.lastObject];
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
        animation.values = values; animation.keyTimes = frames.keyTimes;
        animation.duration = frames.duration / playback; animation.repeatCount = HUGE_VALF;
        CFTimeInterval epoch = syncPlayback ? ICDecorationSynchronizedPlaybackEpoch() :
            (state.expanded ? ICADExpandedAnimationEpoch : ICADCompactAnimationEpoch);
        animation.beginTime = [layer convertTime:epoch fromLayer:nil];
        animation.calculationMode = kCAAnimationDiscrete;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        [animation setValue:snapshot.token forKey:ICADAnimationOwnerKey];
        [layer addAnimation:animation forKey:ICADContentsKey];
    }
}
// Only expanded backdrop ON moves art outside the exact native artwork tree.
// Mirror that root's model coordinates and original alpha; never modify its
// accessory, and never let our own zero alpha make the sibling disappear.
static BOOL ICADPlaceArt(ICADState *state, UIView *root, UIView *package,
                          BOOL hideExpandedRoot, CALayer *art) {
    ICADLayerSnapshot *outer=ICADOwn(state,root.layer);
    CALayer *native=root.layer;
    CGRect box=[package convertRect:package.bounds toView:root];
    if (!ICADFiniteRect(box) || !ICADFiniteRect(native.bounds)) return NO;
    CGFloat d=MIN(box.size.width,box.size.height);
    if (hideExpandedRoot) {
        // Unknown perspective/sublayer geometry is not a placement fallback.
        if (!CATransform3DIsAffine(native.transform) ||
            !CATransform3DIsIdentity(native.sublayerTransform) ||
            !isfinite(native.position.x) || !isfinite(native.position.y) ||
            !isfinite(native.anchorPoint.x) || !isfinite(native.anchorPoint.y) ||
            !isfinite(native.zPosition) || !isfinite(native.anchorPointZ)) return NO;
        CGAffineTransform transform=CATransform3DGetAffineTransform(native.transform);
        if (!isfinite(transform.a) || !isfinite(transform.b) || !isfinite(transform.c) ||
            !isfinite(transform.d) || !isfinite(transform.tx) || !isfinite(transform.ty)) return NO;
        if (!state.clearArtContainer) state.clearArtContainer=[CALayer layer];
        CALayer *container=state.clearArtContainer;
        container.bounds=native.bounds; container.position=native.position;
        container.anchorPoint=native.anchorPoint; container.anchorPointZ=native.anchorPointZ;
        container.transform=native.transform; container.zPosition=native.zPosition;
        container.opacity=outer.hasOpacity && native.opacity==outer.appliedOpacity ?
            outer.originalOpacity : native.opacity;
        if (!isfinite(container.opacity) || container.opacity<=.001) return NO;
        [root.superview.layer insertSublayer:container above:native];
        if (art.superlayer!=container) [container addSublayer:art];
    } else {
        [outer restoreOpacity];
        if (art.superlayer!=native) [native insertSublayer:art above:package.layer];
        [state.clearArtContainer removeFromSuperlayer]; state.clearArtContainer=nil;
    }
    art.bounds=CGRectMake(0,0,d,d);
    art.position=CGPointMake(CGRectGetMidX(box),CGRectGetMidY(box));
    return art.superlayer==(hideExpandedRoot ? state.clearArtContainer : native);
}
static void ICADApply(ICADState *state) {
    if (!state) return;
    if (state.applying) { if (ICADSampleDepth) ICADSampleReentered=YES; return; }
    state.applying=YES;
    @try {
    UIView *root = state.root;
    if (state.hookDepth) return;
    if (!root || !ICADFresh() || ![ICADConfiguration[@"enabled"] boolValue]) { [state restore]; return; }
    UIView *package = ICADMatch(root);
    if (!package) { [state restore]; return; }
    BOOL left = NO, side = NO; UIView *owner=nil;
    int presentation = -1;
    @try { presentation = ICADResolvePresentation(root,package,&left,&side,&owner); }
    @catch (__unused NSException *exception) { [state restore]; return; }
    if (presentation < 0 || ![ICADConfiguration[presentation == 1 ? @"albumExpandedEnabled" : @"albumModuleEnabled"] boolValue]) {
        if (presentation<0) ICADDiagnose(ICADDiagPresentation,side ? 1u : 0u);
        [state restore]; return;
    }
    if (state.side!=side || state.expanded!=(presentation==1) ||
        state.identityHost!=root.superview || state.identityPackage!=package ||
        state.identityOwner!=owner || state.identityWindow!=root.window) [state restore];
    state.side=side; state.expanded=presentation==1; state.left=left;
    state.identityHost=root.superview; state.identityPackage=package;
    state.identityOwner=owner; state.identityWindow=root.window;
    ICDecorationFrames *stateFrames = state.expanded ? ICADExpandedFrames : ICADFrames;
    state.presentedAsset=state.expanded ? ICADExpandedAsset : ICADAsset;
    for (ICADLayerSnapshot *snapshot in state.snapshots) snapshot.seen = NO;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        ICADGeometry(state, root, package);
        BOOL replace = state.expanded ? [ICADConfiguration[@"albumExpandedReplacementEnabled"] boolValue] : [ICADConfiguration[@"albumReplacementEnabled"] boolValue];
        BOOL hideBackdrop = [ICADConfiguration[state.side ? @"albumSideHideBackdrop" :
            (state.expanded ? @"albumExpandedHideBackdrop" : @"albumHideBackdrop")] boolValue];
        BOOL transparent = ICAlbumBackdropAllowed(state.side,left,replace,stateFrames!=nil,hideBackdrop);
        // Private replacement pixels are independent of native presentation
        // animations in compact, detached and authorized expanded-left modes.
        BOOL isolate = transparent || ICAlbumReplacementNeedsIsolation(state.expanded,left,replace,stateFrames!=nil);
        BOOL hideExpandedRoot = transparent && state.expanded && left && !state.side;
        ICADLayerSnapshot *base = ICADOwn(state,package.layer);
        ICADLayerSnapshot *outer = ICADOwn(state,root.layer);
        if (isolate) [outer restoreShape];
        if (isolate) {
            CALayer *art = state.clearArt;
            if (!art) {
                state.clearArt = art = [CALayer layer];
                art.contentsGravity = kCAGravityResizeAspect;
            }
            if (!ICADPlaceArt(state,root,package,hideExpandedRoot,art)) { [state restore]; return; }
            NSString *circleKey = state.expanded ? @"albumExpandedCircle" : @"albumCircle";
            BOOL shapeEnabled = state.expanded ? [ICADConfiguration[@"albumExpandedEnabled"] boolValue] : [ICADConfiguration[@"albumEnabled"] boolValue];
            ICADDecorateLayer(state,art,2);
            ICADApplyCircle(ICADOwn(state,art),shapeEnabled && [ICADConfiguration[circleKey] boolValue]);
            if (!art.contents || art.superlayer != (hideExpandedRoot ? state.clearArtContainer : root.layer)) {
                [state restore]; return;
            }
            if (hideExpandedRoot) {
                // This exact native artwork may also paint backing pixels or
                // siblings of its package. The private art is outside it now.
                [base restoreOpacity];
                [outer restoreShape];
                if (![outer applySuppression]) { [state restore]; return; }
            } else {
                [outer restoreOpacity];
                if (transparent) {
                    if (![base applySuppression]) { [state restore]; return; }
                } else [base restoreOpacity];
            }
        } else {
            [outer restoreOpacity]; [base restoreOpacity]; [state detachArt];
            BOOL expandedCircle=ICAlbumNativeCircleAllowed(ICADFresh(),
                [ICADConfiguration[@"enabled"] boolValue],
                [ICADConfiguration[@"albumExpandedEnabled"] boolValue],
                state.expanded,left,state.side,[ICADConfiguration[@"albumExpandedCircle"] boolValue]);
            // Compact and detached share the existing album style, including
            // native covers. No side selection/circle key or expanded linkage.
            BOOL compactCircle=!state.expanded && [ICADConfiguration[@"albumEnabled"] boolValue] &&
                [ICADConfiguration[@"albumCircle"] boolValue];
            if (!ICADApplyNativeCircle(state,root,package,expandedCircle || compactCircle)) {
                [state restore]; return;
            }
        }
        // Breadth-first: <=20 nodes at EACH depth, depth 0..7, <=160 total.
        // Restore never reuses this bounded discovery tree.
        NSArray<CALayer *> *level = transparent ? @[] : @[package.layer];
        unsigned total = 0, artworkRoles = 0;
        BOOL coverageComplete=YES;
        for (unsigned depth = 0; depth <= 7 && level.count; ++depth) {
            NSMutableArray *next = [NSMutableArray arrayWithCapacity:20];
            unsigned atDepth = 0;
            for (CALayer *layer in level) {
                if (!ICADVisit(depth, atDepth, total)) break;
                ++atDepth; ++total;
                int role = ICADRole(layer.name.UTF8String, layer.superlayer.name.UTF8String);
                if (isolate && (role==2 || role==-2) &&
                    ICADSquare(layer.bounds.size.width,layer.bounds.size.height) && ICADFiniteRect(layer.bounds)) {
                    // Private art owns replacement pixels. Keep front/back and
                    // all other package layers (including its backdrop) intact.
                    ICADLayerSnapshot *cover=ICADOwn(state,layer);
                    [cover restoreRotation]; [cover restoreContents];
                    [cover restoreShape];
                    if (![cover applySuppression]) { [state restore]; return; }
                    ++artworkRoles;
                } else if (!isolate && role) {
                    if (role==2 || role==-2) ++artworkRoles;
                    ICADDecorateLayer(state, layer, role);
                }
                if (depth < 7) {
                    NSArray *children = layer.sublayers;
                    NSUInteger remaining = 20 - next.count;
                    if (children.count>remaining) coverageComplete=NO;
                    for (NSUInteger i = 0; i < MIN(remaining, children.count); ++i) [next addObject:children[i]];
                } else if (layer.sublayers.count) coverageComplete=NO;
            }
            level = next;
        }
        if (!transparent && isolate && !coverageComplete) {
            ICADDiagnose(ICADDiagLayers,3); [state restore]; return;
        }
        if (!transparent && isolate && !artworkRoles) {
            // Unknown native cover hierarchy: never hide a parent as fallback.
            ICADDiagnose(ICADDiagLayers,2); [state restore]; return;
        }
        if (!isolate && replace && stateFrames && !artworkRoles)
            ICADDiagnose(ICADDiagLayers,state.side ? 1u : 0u);
        // Full ownership registry revokes detached/renamed/non-square/budget-
        // excluded layers; never trust discovery to find everything we own.
        for (ICADLayerSnapshot *snapshot in [state.snapshots copy]) {
            if (!snapshot.seen || objc_getAssociatedObject(snapshot.layer, &ICADLayerKey) != snapshot) {
                [snapshot restore]; [state.snapshots removeObject:snapshot];
            }
        }
    } @catch (__unused NSException *exception) { [state restore]; }
    @finally { [CATransaction commit]; }
    } @finally { state.applying=NO; }
}
static void ICADRefresh(void) {
    if (!ICADFresh()) { ICADRevoke(); return; }
    for (ICADState *state in ICADStates.allObjects) ICADApply(state);
}

#pragma mark - Layout continuity; structural hooks retain safety restore
static void ICADPrepareNativeLayout(ICADState *state) {
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (ICADLayerSnapshot *snapshot in state.snapshots) {
        // Native code does not own/read our art. Restoring its model contents
        // to its initial nil during UIKit layout creates an avoidable gap.
        if (snapshot.layer == state.clearArt) continue;
        [snapshot restoreGeometry]; [snapshot prepareOpacityForNativeLayout];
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
// Only the same CURRENT UIKit graph and installed immutable asset may survive
// a native package/image update. This never adopts settings or extends a lease.
static BOOL ICADKeepNativeUpdate(ICADState *state, UIView *root) {
    if (!state.snapshots.count || !ICADFresh()) return NO;
    UIView *package=ICADMatch(root), *owner=nil;
    BOOL left=NO, side=NO;
    int mode=-1;
    @try { if (package) mode=ICADResolvePresentation(root,package,&left,&side,&owner); }
    @catch (__unused NSException *exception) { return NO; }
    BOOL sameHost=mode>=0 && state.identityHost==root.superview &&
        state.identityPackage==package && state.identityOwner==owner &&
        state.identityWindow==root.window && state.expanded==(mode==1) &&
        state.side==side && state.left==left;
    ICDecorationAsset *asset=mode==1 ? ICADExpandedAsset : ICADAsset;
    ICDecorationFrames *frames=mode==1 ? ICADExpandedFrames : ICADFrames;
    return ICAlbumKeepInstalled(ICADFresh(),[ICADConfiguration[@"enabled"] boolValue],
        [ICADConfiguration[mode==1 ? @"albumExpandedEnabled" : @"albumModuleEnabled"] boolValue],
        [ICADConfiguration[mode==1 ? @"albumExpandedReplacementEnabled" : @"albumReplacementEnabled"] boolValue],
        sameHost,asset && asset==state.presentedAsset,frames!=nil);
}
static ICADState *ICADBefore(id object, BOOL structural) {
    if (!NSThread.isMainThread) return nil;
    // A previously decorated object may have been reused/reclassed. Matching
    // gates only NEW state creation, never restoration of existing ownership.
    ICADState *state = ICADStateFor(object, object_getClass(object) == ICADArtworkClass);
    if (!state) return nil;
    BOOL outermost = state.hookDepth++ == 0;
    if (outermost || structural) {
        if (!structural && ICADFresh() && ICADMatch(object)) {
            // Remove geometry feedback from native layout, not live contents
            // or rotation. Invalid layout still restores in ICADApply after.
            ICADPrepareNativeLayout(state);
            return state;
        }
        if (structural && ICADKeepNativeUpdate(state,object)) {
            // Native model reads still see their originals, while owned
            // animations/private art remain installed through this transaction.
            // ICADAfter revalidates and restores detached/replaced old layers.
            ICADPrepareNativeLayout(state);
            return state;
        }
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
    if (!state || --state.hookDepth != 0) return;
    ICADApply(state);
    // A minimal/leading hand-off can finish after this layout. Re-evaluate
    // the current host, never a retained old material or lease.
    if (state.transitionQueued || !state.root.window || !ICADFresh()) return;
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
    BOOL transaction = NSThread.isMainThread && ICADFresh();
    if (transaction) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, YES);
    @try { ((void (*)(id, SEL))ICADPackageOriginal)(object, command); }
    @finally { ICADAfter(state); if (transaction) [CATransaction commit]; }
}
static void ICADImage(id object, SEL command, id image, BOOL animated) {
    BOOL transaction = NSThread.isMainThread && ICADFresh();
    if (transaction) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, YES);
    @try {
        if (transaction && state) {
            UIView *package = ICADMatch(object); BOOL left = NO, side = NO; UIView *owner=nil;
            @try {
                int mode = package ? ICADResolvePresentation(object,package,&left,&side,&owner) : -1;
                if (mode >= 0 && (mode ? ICADExpandedFrames : ICADFrames) && [ICADConfiguration[@"enabled"] boolValue] &&
                    [ICADConfiguration[mode ? @"albumExpandedEnabled" : @"albumModuleEnabled"] boolValue] &&
                    [ICADConfiguration[mode ? @"albumExpandedReplacementEnabled" : @"albumReplacementEnabled"] boolValue]) animated = NO;
            } @catch (__unused NSException *ignored) { }
        }
        ((void (*)(id, SEL, id, BOOL))ICADImageOriginal)(object, command, image, animated); }
    @finally { ICADAfter(state); if (transaction) [CATransaction commit]; }
}
static void ICADMove(id object, SEL command) {
    BOOL transaction = NSThread.isMainThread && ICADFresh();
    if (transaction) { [CATransaction begin]; [CATransaction setDisableActions:YES]; }
    ICADState *state = ICADBefore(object, YES);
    @try { ((void (*)(id, SEL))ICADMoveOriginal)(object, command); }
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
static void ICADInstallSideHooks(void) {
    if (ICADSlotHooksReady) return;
    Class player=NSClassFromString(@"MRUActivityNowPlayingView");
    Class accessory=NSClassFromString(@"MRUActivityAccessoryView");
    if (!ICADSubclass(player,UIView.class) || !ICADSubclass(accessory,UIView.class)) return;
    Method methods[4]={NULL,NULL,NULL,NULL};
    unsigned available=0;
    for (unsigned i=0;i<4;++i) {
        methods[i]=class_getInstanceMethod(player,ICADSlotSelector(i));
        if (!methods[i]) {
            if (i<2) { ICADDiagnose(ICADDiagSlots,1u<<i); return; }
            continue;
        }
        if (method_getNumberOfArguments(methods[i])!=2 ||
            !ICADType(methods[i],0,"@",YES) || !ICADType(methods[i],0,"@",NO) ||
            !ICADType(methods[i],1,":",NO)) { ICADDiagnose(ICADDiagSlots,32u+i); return; }
        if (i>=2) available|=1u<<(i-2);
    }
    if (ICAlbumDetachedGetterChoice(available,YES)<0) { ICADDiagnose(ICADDiagSlots,4); return; }
    ICADPlayerClass=player; ICADAccessoryClass=accessory;
    IMP replacements[]={(IMP)ICADLeading,(IMP)ICADTrailing,(IMP)ICADDetached,(IMP)ICADMinimal};
    for (unsigned i=0;i<4;++i) {
        if (!methods[i]) continue;
        ICADSlotOriginals[i]=method_getImplementation(methods[i]);
        // An inherited implementation gets a local override, never a parent swizzle.
        if (!class_addMethod(player,ICADSlotSelector(i),replacements[i],method_getTypeEncoding(methods[i])))
            method_setImplementation(class_getInstanceMethod(player,ICADSlotSelector(i)),replacements[i]);
        ICADSlotInstalled[i]=YES;
    }
    ICADSlotHooksReady=YES;
    ICADDiagnose(ICADDiagSlots,64u|available);
}
static BOOL ICADInstall(void) {
    ICADInstallSideHooks();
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
        if (!ICADSignature(methods[i], i == 2)) { ICADDiagnose(ICADDiagImage,i); return NO; }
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
static ICDecorationAsset *ICADCachedAsset, *ICADCachedExpandedAsset; // ICADQueue; one entry per scope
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
    NSData *material = envelope[@"material"], *expandedMaterial = envelope[@"expandedMaterial"];
    if (![envelope isKindOfClass:NSDictionary.class] || envelope.count != 6 ||
        ![envelope[@"schema"] isEqual:@1] ||
        ![envelope[@"requestID"] isKindOfClass:NSString.class] ||
        ![envelope[@"requestID"] isEqualToString:requestID] ||
        ![material isKindOfClass:NSData.class] || ![expandedMaterial isKindOfClass:NSData.class] ||
        material.length > 30u * 1024u * 1024u || expandedMaterial.length > 30u * 1024u * 1024u ||
        material.length + expandedMaterial.length > 60u * 1024u * 1024u ||
        ![envelope[@"publishedAt"] isKindOfClass:NSNumber.class]) return nil;
    NSDictionary *normalized = ICNormalizeDecorations(envelope[@"configuration"]);
    if (!normalized || ![normalized isEqual:envelope[@"configuration"]]) return nil;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSTimeInterval published = [envelope[@"publishedAt"] doubleValue];
    if (!ICADLease(now, published, 0, 1)) return nil;
    return @{@"configuration":normalized, @"material":[material copy],
             @"expandedMaterial":[expandedMaterial copy], @"publishedAt":@(published),
             @"requestID":[requestID copy]};
}
// Background-only comparison of immutable, already verified snapshots.
// UUID alone is insufficient: same selection with changed bytes is a new asset.
static BOOL ICADAcknowledgedKeepsAssets(NSDictionary *previous, ICDecorationAsset *compact,
                                      ICDecorationAsset *expanded, NSDictionary *envelope) {
    NSDictionary *next=envelope[@"configuration"];
    if (![next[@"enabled"] boolValue]) return NO;
    NSArray *modules=@[@"albumModuleEnabled",@"albumExpandedEnabled"];
    NSArray *replacements=@[@"albumReplacementEnabled",@"albumExpandedReplacementEnabled"];
    for (unsigned i=0;i<2;++i) {
        if ([previous[modules[i]] boolValue] &&
            (![next[modules[i]] boolValue] || ([previous[replacements[i]] boolValue] &&
              ![next[replacements[i]] boolValue]))) return NO;
    }
    if ([previous[@"albumModuleEnabled"] boolValue] && [previous[@"albumReplacementEnabled"] boolValue] &&
        compact.material.length && (![compact.identifier isEqual:next[@"albumSelectedID"]] ||
        ![compact.material isEqualToData:envelope[@"material"]])) return NO;
    if ([previous[@"albumExpandedEnabled"] boolValue] && [previous[@"albumExpandedReplacementEnabled"] boolValue] &&
        expanded.material.length && (![expanded.identifier isEqual:next[@"albumExpandedSelectedID"]] ||
        ![expanded.material isEqualToData:envelope[@"expandedMaterial"]])) return NO;
    return YES;
}
static void ICADRead(void) {
    if (!ICADReady || !ICADRequestID || ICADChangeQueued) return;
    if (ICADReading) { ICADReadAgain = YES; return; }
    ICADReading = YES; ICADReadAgain = NO;
    NSUInteger generation = ICADGeneration;
    NSString *requestID = [ICADRequestID copy];
    NSDictionary *installedConfiguration=ICADConfiguration;
    ICDecorationAsset *installedCompact=ICADAsset, *installedExpanded=ICADExpandedAsset;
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
            ICDecorationAsset *asset = nil, *expandedAsset = nil;
            if (envelope) {
                NSDictionary *config = envelope[@"configuration"];
                NSData *material = envelope[@"material"], *expandedMaterial = envelope[@"expandedMaterial"];
                BOOL enabled = [config[@"enabled"] boolValue];
                /* Parameter-only refresh keeps verified frames and the OLD
                 * deadline while decoding. A confirmed disable/new identity
                 * retires old output before decode, never posing as that asset.
                 * All byte comparisons stay off the main thread. */
                BOOL compatible=ICADAcknowledgedKeepsAssets(installedConfiguration,
                    installedCompact,installedExpanded,envelope);
                if (!enabled || !compatible) dispatch_async(dispatch_get_main_queue(), ^{
                    if (ICADTicket(generation, ICADGeneration, [requestID isEqualToString:ICADRequestID]))
                        ICADRevoke();
                });
                asset = ICDecorationPrepareAsset(config[@"albumSelectedID"], material, ICADCachedAsset);
                expandedAsset = ICDecorationPrepareAsset(config[@"albumExpandedSelectedID"], expandedMaterial,
                                                          ICADCachedExpandedAsset);
                ICADCachedAsset = asset; ICADCachedExpandedAsset = expandedAsset;
            }
            ICDecorationFrames *frames = ICADUsableFrames(asset.frames) ? asset.frames : nil;
            ICDecorationFrames *expandedFrames = ICADUsableFrames(expandedAsset.frames) ? expandedAsset.frames : nil;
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
                            BOOL changed = ![ICADConfiguration isEqual:envelope[@"configuration"]] ||
                                ICADAsset != asset || ICADExpandedAsset != expandedAsset;
                            if (ICADFrames != frames) ICADCompactAnimationEpoch = monotonic;
                            else if (frames) {
                                double old = [ICADConfiguration[@"albumPlaybackSpeed"] doubleValue];
                                double rate = [envelope[@"configuration"][@"albumPlaybackSpeed"] doubleValue];
                                if (rate > 0 && old != rate)
                                    ICADCompactAnimationEpoch = monotonic - fmod((monotonic - ICADCompactAnimationEpoch) * old, frames.duration) / rate;
                            }
                            if (ICADExpandedFrames != expandedFrames) ICADExpandedAnimationEpoch = monotonic;
                            else if (expandedFrames) {
                                double old = [ICADConfiguration[@"albumExpandedPlaybackSpeed"] doubleValue];
                                double rate = [envelope[@"configuration"][@"albumExpandedPlaybackSpeed"] doubleValue];
                                if (rate > 0 && old != rate)
                                    ICADExpandedAnimationEpoch = monotonic - fmod((monotonic - ICADExpandedAnimationEpoch) * old, expandedFrames.duration) / rate;
                            }
                            ICADConfiguration = envelope[@"configuration"];
                            ICADAsset = asset; ICADFrames = frames;
                            ICADExpandedAsset = expandedAsset; ICADExpandedFrames = expandedFrames;
                            ICADArmLease();
                            if (changed) { ICADRefresh(); ICExpandedRightStyleChanged(); }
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

static BOOL ICADExpandedStyleActive(void) {
    return ICADFresh() && [ICADConfiguration[@"enabled"] boolValue] &&
        [ICADConfiguration[@"albumExpandedEnabled"] boolValue];
}
double ICExpandedAlbumRightScale(void) {
    return ICADExpandedStyleActive() ? [ICADConfiguration[@"albumExpandedRightScale"] doubleValue] : 1.;
}
BOOL ICExpandedAlbumSync(void) {
    return ICADExpandedStyleActive() && [ICADConfiguration[@"albumExpandedSyncPlayback"] boolValue];
}
void ICExpandedAlbumSpeedChanged(void) {
    if (ICExpandedAlbumSync()) ICADRefresh();
}
