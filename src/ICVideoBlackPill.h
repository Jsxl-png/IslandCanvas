// SPDX-License-Identifier: MIT
// Original implementation; only class identities were consulted in read-only references.
#ifndef IC_VIDEO_BLACK_PILL_H
#define IC_VIDEO_BLACK_PILL_H
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <math.h>
#include <string.h>

// C policy is also compiled/exercised by test-video-black-pill.py.
// ICVBP_C_BEGIN
static inline int ICVBPAllow(int enabled, int windowOK, int relation, int safe) {
    return enabled && windowOK && relation && safe;
}
static inline int ICVBPOwns(int leased, int equal) { return leased && equal; }
static inline int ICVBPReentrantWriteBelongs(int writing, int activeSlot, int slot, int sameValue) {
    return writing && activeSlot==slot && sameValue;
}
static inline int ICVBPBlack(double r, double g, double b, double a) {
    return isfinite(r) && isfinite(g) && isfinite(b) && isfinite(a) &&
        r >= 0 && g >= 0 && b >= 0 && r <= .04 && g <= .04 && b <= .04 && a >= .5 && a <= 1;
}
// ICVBP_C_END

enum { ICVBPBackground, ICVBPBorder, ICVBPShadow, ICVBPFill, ICVBPStroke, ICVBPHidden, ICVBPSlots };
enum { ICVBPWindowLimit=48, ICVBPNodeLimit=192, ICVBPDepthLimit=14, ICVBPLeaseLimit=192 };
@interface ICVBPLease : NSObject {
@public
    id saved[5];
    unsigned owned;
    BOOL savedHidden, writing, writeHidden;
    unsigned writeSlot;
    __strong id writeColor;
}
@property(nonatomic,weak) CALayer *layer;
@property(nonatomic,weak) UIView *view;
@property(nonatomic,weak) UIWindow *window;
@property(nonatomic) Class base, observer;
@property(nonatomic) NSUInteger stamp;
@end
@implementation ICVBPLease @end
@interface ICVBPMethods : NSObject {
@public
    IMP setters[ICVBPSlots];
}
@end
@implementation ICVBPMethods @end
static char ICVBPLeaseKey, ICVBPMethodsKey;
static BOOL ICVBPEnabled, ICVBPRefreshing;
static NSUInteger ICVBPStamp, ICVBPLayoutDepth;
static NSMutableArray<ICVBPLease *> *ICVBPLeases;
static NSMutableSet *ICVBPHooked;
static NSArray *ICVBPNotifications;
static NSTimer *ICVBPTimer;
static NSHashTable<UIWindow *> *ICVBPQueuedWindows;
static BOOL ICVBPRefreshScheduled;
static void ICVBPRefresh(void);
static void ICVBPRefreshWindow(UIWindow *window);
static void ICVBPDrainQueued(void);

static SEL ICVBPSetter(unsigned slot) {
    switch (slot) {
        case ICVBPBackground: return @selector(setBackgroundColor:);
        case ICVBPBorder: return @selector(setBorderColor:);
        case ICVBPShadow: return @selector(setShadowColor:);
        case ICVBPFill: return @selector(setFillColor:);
        case ICVBPStroke: return @selector(setStrokeColor:);
        default: return @selector(setHidden:);
    }
}
static CGColorRef ICVBPRead(CALayer *layer, unsigned slot) {
    switch (slot) {
        case ICVBPBackground: return layer.backgroundColor;
        case ICVBPBorder: return layer.borderColor;
        case ICVBPShadow: return layer.shadowColor;
        case ICVBPFill: return [(CAShapeLayer *)layer fillColor];
        case ICVBPStroke: return [(CAShapeLayer *)layer strokeColor];
        default: return NULL;
    }
}
static BOOL ICVBPEqual(CGColorRef a, CGColorRef b) {
    return a==b || (a && b && CGColorEqualToColor(a,b));
}
static BOOL ICVBPIsBlack(CGColorRef color) {
    if (!color) return NO;
    const CGFloat *v=CGColorGetComponents(color);
    size_t n=CGColorGetNumberOfComponents(color);
    CGColorSpaceModel model=CGColorSpaceGetModel(CGColorGetColorSpace(color));
    if (model==kCGColorSpaceModelRGB && n==4) return ICVBPBlack(v[0],v[1],v[2],v[3]);
    if (model==kCGColorSpaceModelMonochrome && n==2) return ICVBPBlack(v[0],v[0],v[0],v[1]);
    return NO; // Pattern/extended/unknown color spaces are not guessed.
}
static BOOL ICVBPExact(id object, NSString *name) {
    Class cls=NSClassFromString(name);
    return cls && object_getClass(object)==cls;
}
static BOOL ICVBPWindowOK(UIWindow *window) {
    Class cls=NSClassFromString(@"SBSystemApertureWindow");
    return cls && [window isKindOfClass:cls];
}
static BOOL ICVBPContent(UIView *view) {
    return [view isKindOfClass:UIControl.class] || [view isKindOfClass:UIImageView.class] ||
        [view isKindOfClass:UILabel.class] || view.isAccessibilityElement ||
        view.accessibilityElements.count || view.gestureRecognizers.count;
}
// Strict ABI proof, including the BOOL getter ('isHidden', never an object getter).
static BOOL ICVBPSignature(Class cls, SEL selector, const char *result, const char *argument) {
    Method m=class_getInstanceMethod(cls,selector);
    if (!m || method_getNumberOfArguments(m)!=(argument?3u:2u)) return NO;
    char *r=method_copyReturnType(m), *selfType=method_copyArgumentType(m,0), *cmd=method_copyArgumentType(m,1);
    BOOL ok=r && selfType && cmd && !strcmp(r,result) && !strcmp(selfType,@encode(id)) && !strcmp(cmd,@encode(SEL));
    free(r); free(selfType); free(cmd);
    if (argument) { char *a=method_copyArgumentType(m,2); ok=ok && a && !strcmp(a,argument); free(a); }
    return ok;
}
static ICVBPMethods *ICVBPMethodInfo(CALayer *layer) {
    for (Class cls=object_getClass(layer); cls; cls=class_getSuperclass(cls)) {
        ICVBPMethods *info=objc_getAssociatedObject(cls,&ICVBPMethodsKey);
        if (info) return info;
    }
    return nil;
}
static void ICVBPAfterWrite(ICVBPLease *lease) {
    if (!lease || lease->writing || !ICVBPEnabled) return;
    UIWindow *window=lease.window;
    if (!window) return;
    if (!ICVBPQueuedWindows)
        ICVBPQueuedWindows=[NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    if (ICVBPQueuedWindows.count<ICVBPWindowLimit) [ICVBPQueuedWindows addObject:window];
    if (ICVBPRefreshScheduled) return;
    ICVBPRefreshScheduled=YES;
    dispatch_async(dispatch_get_main_queue(), ^{ ICVBPDrainQueued(); });
}
static void ICVBPDrainQueued(void) {
    if (!NSThread.isMainThread) return;
    ICVBPRefreshScheduled=NO;
    NSHashTable *queued=ICVBPQueuedWindows;
    ICVBPQueuedWindows=nil;
    if (!ICVBPEnabled || ICVBPRefreshing) return;
    for (UIWindow *window in queued) ICVBPRefreshWindow(window);
}
static void ICVBPSetColor(CALayer *layer, SEL selector, CGColorRef value) {
    ICVBPMethods *info=ICVBPMethodInfo(layer);
    unsigned slot=0;
    while (slot<ICVBPHidden && ICVBPSetter(slot)!=selector) ++slot;
    if (!info || slot>=ICVBPHidden) return;
    ICVBPLease *lease=objc_getAssociatedObject(layer,&ICVBPLeaseKey);
    @synchronized(layer) {
        if (lease && !ICVBPReentrantWriteBelongs(lease->writing,lease->writeSlot,slot,
            ICVBPEqual(value,(__bridge CGColorRef)lease->writeColor))) {
            lease->saved[slot]=(__bridge id)value; lease->owned &= ~(1u<<slot);
        }
        ((void (*)(id,SEL,CGColorRef))info->setters[slot])(layer,selector,value);
    }
    ICVBPAfterWrite(lease);
}
static void ICVBPSetHidden(CALayer *layer, SEL selector, BOOL value) {
    ICVBPMethods *info=ICVBPMethodInfo(layer);
    if (!info) return;
    ICVBPLease *lease=objc_getAssociatedObject(layer,&ICVBPLeaseKey);
    @synchronized(layer) {
        if (lease && !ICVBPReentrantWriteBelongs(lease->writing,lease->writeSlot,ICVBPHidden,
            value==(BOOL)lease->writeHidden)) {
            lease->savedHidden=value; lease->owned &= ~(1u<<ICVBPHidden);
        }
        ((void (*)(id,SEL,BOOL))info->setters[ICVBPHidden])(layer,selector,value);
    }
    ICVBPAfterWrite(lease);
}
static BOOL ICVBPKnownLayer(CALayer *layer) {
    if (!layer || ![layer isKindOfClass:CALayer.class]) return NO;
    Class cls=object_getClass(layer);
    ICVBPLease *lease=objc_getAssociatedObject(layer,&ICVBPLeaseKey);
    if (lease && cls==lease.observer) cls=lease.base;
    // The view class gate is the security boundary; all CALayer subclasses are
    // accepted here so private per-instance layer subclasses remain observable.
    return cls && class_getInstanceMethod(cls,@selector(backgroundColor)) &&
        class_getInstanceMethod(cls,@selector(setBackgroundColor:));
}
static ICVBPLease *ICVBPObserve(CALayer *layer, UIView *view, UIWindow *window) {
    ICVBPLease *lease=objc_getAssociatedObject(layer,&ICVBPLeaseKey);
    if (lease) {
        if (object_getClass(layer)!=lease.observer || lease.view!=view || lease.window!=window) return nil;
        return lease;
    }
    if (ICVBPLeases.count>=ICVBPLeaseLimit || !ICVBPKnownLayer(layer)) return nil;
    Class base=object_getClass(layer);
    BOOL shape=[layer isKindOfClass:CAShapeLayer.class];
    const SEL getters[]={@selector(backgroundColor),@selector(borderColor),@selector(shadowColor),@selector(fillColor),@selector(strokeColor)};
    for (unsigned i=0;i<ICVBPSlots;++i) {
        if ((i==ICVBPFill || i==ICVBPStroke) && !shape) continue;
        const char *type=i==ICVBPHidden?@encode(BOOL):@encode(CGColorRef);
        SEL getter=i==ICVBPHidden?@selector(isHidden):getters[i];
        if (!ICVBPSignature(base,getter,type,NULL) || !ICVBPSignature(base,ICVBPSetter(i),@encode(void),type)) return nil;
    }
    NSString *name=[@"ICVBPObserved_" stringByAppendingString:NSStringFromClass(base)];
    Class observer=NSClassFromString(name);
    if (!observer) {
        observer=objc_allocateClassPair(base,name.UTF8String,0);
        if (!observer) return nil;
        ICVBPMethods *info=[ICVBPMethods new];
        for (unsigned i=0;i<ICVBPSlots;++i) {
            if ((i==ICVBPFill || i==ICVBPStroke) && !shape) continue;
            Method method=class_getInstanceMethod(base,ICVBPSetter(i));
            info->setters[i]=method_getImplementation(method);
            class_addMethod(observer,ICVBPSetter(i),i==ICVBPHidden?(IMP)ICVBPSetHidden:(IMP)ICVBPSetColor,method_getTypeEncoding(method));
        }
        objc_setAssociatedObject(observer,&ICVBPMethodsKey,info,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_registerClassPair(observer);
    }
    if (class_getSuperclass(observer)!=base || !objc_getAssociatedObject(observer,&ICVBPMethodsKey)) return nil;
    lease=[ICVBPLease new]; lease.layer=layer; lease.view=view; lease.window=window; lease.base=base; lease.observer=observer;
    objc_setAssociatedObject(layer,&ICVBPLeaseKey,lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    object_setClass(layer,observer);
    [ICVBPLeases addObject:lease];
    return lease;
}
static void ICVBPWrite(ICVBPLease *lease, unsigned slot, CGColorRef value, BOOL hidden) {
    CALayer *layer=lease.layer;
    ICVBPMethods *info=ICVBPMethodInfo(layer);
    if (!layer || !info) return;
    lease->writing=YES; lease->writeSlot=slot; lease->writeHidden=hidden;
    lease->writeColor=slot==ICVBPHidden?nil:(__bridge id)value;
    if (slot==ICVBPHidden) ((void (*)(id,SEL,BOOL))info->setters[slot])(layer,ICVBPSetter(slot),hidden);
    else ((void (*)(id,SEL,CGColorRef))info->setters[slot])(layer,ICVBPSetter(slot),value);
    lease->writing=NO; lease->writeColor=nil;
}
static void ICVBPRelease(ICVBPLease *lease) {
    CALayer *layer=lease.layer;
    @synchronized(layer) {
        for (unsigned slot=0;slot<ICVBPSlots;++slot) {
            if (!(lease->owned & (1u<<slot))) continue;
            BOOL equal=slot==ICVBPHidden?layer.hidden:ICVBPEqual(ICVBPRead(layer,slot),NULL);
            if (ICVBPOwns((lease->owned & (1u<<slot))!=0,equal))
                ICVBPWrite(lease,slot,slot<ICVBPHidden?(__bridge CGColorRef)lease->saved[slot]:NULL,lease->savedHidden);
        }
        lease->owned=0;
        if (layer && object_getClass(layer)==lease.observer) object_setClass(layer,lease.base);
        if (layer) objc_setAssociatedObject(layer,&ICVBPLeaseKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [ICVBPLeases removeObjectIdenticalTo:lease];
}
static void ICVBPClear(ICVBPLease *lease, unsigned slot) {
    CALayer *layer=lease.layer;
    @synchronized(layer) {
        CGColorRef current=ICVBPRead(layer,slot);
        if (ICVBPOwns((lease->owned & (1u<<slot))!=0,ICVBPEqual(current,NULL))) return;
        lease->owned &= ~(1u<<slot);
        if (!ICVBPIsBlack(current)) return;
        lease->saved[slot]=(__bridge id)current; lease->owned |= 1u<<slot;
        ICVBPWrite(lease,slot,NULL,NO);
    }
}
// A leaf may be hidden only when its entire known layer tree is decoration.
static BOOL ICVBPPure(CALayer *layer, NSUInteger *budget, NSUInteger depth) {
    if (!*budget || depth>=ICVBPDepthLimit) return NO;
    --*budget;
    if (!ICVBPKnownLayer(layer) || layer.contents || layer.mask || layer.animationKeys.count ||
        [layer isKindOfClass:CAShapeLayer.class] || (layer.delegate && ![layer.delegate isKindOfClass:UIView.class])) return NO;
    for (CALayer *child in layer.sublayers) if (!ICVBPPure(child,budget,depth+1)) return NO;
    return YES;
}
static BOOL ICVBPFull(CGRect child, CGRect parent) {
    return !CGRectIsEmpty(parent) && CGRectGetWidth(parent)>=32 && CGRectGetHeight(parent)>=12 && CGRectEqualToRect(child,parent);
}
static BOOL ICVBPFullShape(CAShapeLayer *shape) {
    if (!shape || ![shape isKindOfClass:CAShapeLayer.class]) return NO;
    if (!shape.path || shape.sublayers.count || shape.contents || shape.mask || shape.animationKeys.count ||
        !CGAffineTransformIsIdentity(shape.affineTransform) || !ICVBPFull(shape.frame,shape.superlayer.bounds)) return NO;
    CGPathRef path=CGPathCreateWithRect(shape.bounds,NULL);
    BOOL match=CGPathEqualToPath(path,shape.path); CGPathRelease(path);
    if (!match && shape.cornerRadius>0) {
        path=CGPathCreateWithRoundedRect(shape.bounds,shape.cornerRadius,shape.cornerRadius,NULL);
        match=CGPathEqualToPath(path,shape.path); CGPathRelease(path);
    }
    return match;
}
static void ICVBPTrim(CALayer *layer, UIView *view, UIWindow *window, NSUInteger stamp, BOOL shape) {
    if (layer.animationKeys.count || layer.contents || layer.mask || !ICVBPKnownLayer(layer)) return;
    ICVBPLease *lease=ICVBPObserve(layer,view,window);
    if (!lease) return;
    lease.stamp=stamp;
    ICVBPClear(lease,ICVBPBackground); ICVBPClear(lease,ICVBPBorder); ICVBPClear(lease,ICVBPShadow);
    if (shape) { ICVBPClear(lease,ICVBPFill); ICVBPClear(lease,ICVBPStroke); }
}
// Walk the host's layer subtree with the same global scan budget. A child
// with content, a mask, animation, or an unknown layer contract stops there.
static void ICVBPVisitLayer(CALayer *layer, UIView *view, UIWindow *window,
                            NSUInteger depth, NSUInteger *budget, NSUInteger stamp) {
    if (!layer || !*budget || depth>=ICVBPDepthLimit) return;
    --*budget;
    // Stop at every UIView-owned backing layer. The UIView walker will apply
    // its own content/class gate to that child instead of inheriting the parent.
    if (layer.delegate && layer.delegate!=view) return;
    for (UIView *childView in view.subviews) {
        if (!*budget) return;
        --*budget;
        if (childView.layer==layer) return;
    }
    if (!ICVBPKnownLayer(layer) || layer.contents || layer.mask || layer.animationKeys.count) return;
    BOOL shape=[layer isKindOfClass:CAShapeLayer.class] && ICVBPFullShape((CAShapeLayer *)layer);
    ICVBPTrim(layer,view,window,stamp,shape);
    for (CALayer *child in layer.sublayers) {
        if (!*budget) break;
        ICVBPVisitLayer(child,view,window,depth+1,budget,stamp);
    }
}
static BOOL ICVBPDecorative(UIView *view, NSUInteger depth, NSUInteger *budget) {
    if (!*budget || depth>=ICVBPDepthLimit || ICVBPContent(view) || view.layer.animationKeys.count) return NO;
    --*budget;
    for (UIView *child in view.subviews)
        if (!ICVBPDecorative(child,depth+1,budget)) return NO;
    return YES;
}
static void ICVBPVisit(UIView *view, UIWindow *window, unsigned parentRole, NSUInteger depth, NSUInteger *budget, NSUInteger stamp) {
    if (!*budget || depth>=ICVBPDepthLimit || view.window!=window || ICVBPContent(view)) return;
    --*budget;
    unsigned role=0;
    if (ICVBPExact(view,@"SBSystemApertureContainerView")) role=1;
    else if (parentRole==1 && ICVBPExact(view,@"_SBSystemApertureMagiciansCurtainView")) role=2;
    else if ((parentRole==1 || parentRole==2) && ICVBPExact(view,@"_SBSystemApertureGainMapView")) role=3;
    else if (parentRole && (ICVBPExact(view,@"_SBGainMapView") || ICVBPExact(view,@"MTMaterialView"))) role=4;
    NSUInteger decorationBudget=ICVBPNodeLimit;
    BOOL safe=!view.layer.animationKeys.count && (role!=4 || ICVBPDecorative(view,depth,&decorationBudget));
    if (ICVBPAllow(ICVBPEnabled,ICVBPWindowOK(window),role,safe)) {
        ICVBPVisitLayer(view.layer,view,window,depth,budget,stamp);
        if (role==4 && !view.subviews.count && ICVBPFull(view.frame,view.superview.bounds) && ICVBPPure(view.layer,budget,depth)) {
            ICVBPLease *lease=ICVBPObserve(view.layer,view,window);
            if (lease) { @synchronized(view.layer) {
                lease.stamp=stamp;
                if (!(lease->owned & (1u<<ICVBPHidden)) && !view.layer.hidden) {
                    lease->savedHidden=NO; lease->owned |= 1u<<ICVBPHidden; ICVBPWrite(lease,ICVBPHidden,NULL,YES);
                }
            } }
        }
    }
    for (UIView *child in view.subviews) {
        if (!*budget) break;
        ICVBPVisit(child,window,role==4?0:role,depth+1,budget,stamp);
    }
}
static void ICVBPRefreshWindow(UIWindow *window) {
    if (!NSThread.isMainThread || !ICVBPEnabled || ICVBPRefreshing || !ICVBPWindowOK(window)) return;
    ICVBPRefreshing=YES;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    NSUInteger budget=ICVBPNodeLimit, stamp=++ICVBPStamp;
    ICVBPVisit(window,window,0,0,&budget,stamp);
    for (ICVBPLease *lease in ICVBPLeases.copy)
        if (lease.window==window && lease.stamp!=stamp) ICVBPRelease(lease);
    [CATransaction commit]; ICVBPRefreshing=NO;
}
static void ICVBPHook(Class cls) {
    if (!cls || [ICVBPHooked containsObject:cls] || ICVBPHooked.count>=ICVBPWindowLimit ||
        !ICVBPSignature(cls,@selector(layoutSubviews),@encode(void),NULL)) return;
    Method inherited=class_getInstanceMethod(cls,@selector(layoutSubviews));
    // Materialize an inherited method on this class; never mutate UIWindow/UIView.
    class_addMethod(cls,@selector(layoutSubviews),method_getImplementation(inherited),method_getTypeEncoding(inherited));
    __block IMP original=NULL;
    IMP replacement=imp_implementationWithBlock(^(UIWindow *window) {
        BOOL main=NSThread.isMainThread;
        if (main) ++ICVBPLayoutDepth;
        if (original) ((void (*)(id,SEL))original)(window,@selector(layoutSubviews));
        if (main && --ICVBPLayoutDepth==0) ICVBPRefreshWindow(window);
    });
    MSHookMessageEx(cls,@selector(layoutSubviews),replacement,&original);
    if (original) [ICVBPHooked addObject:cls];
}
static void ICVBPRefresh(void) {
    if (!NSThread.isMainThread || !ICVBPEnabled || ICVBPRefreshing) return;
    Class aperture=NSClassFromString(@"SBSystemApertureWindow");
    if (aperture) ICVBPHook(aperture); // Class may appear after configuration.
    NSHashTable<UIWindow *> *windows=[NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    void (^add)(UIWindow *)=^(UIWindow *window) {
        if (windows.count<ICVBPWindowLimit && ICVBPWindowOK(window)) [windows addObject:window];
    };
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *window in UIApplication.sharedApplication.windows) add(window);
#pragma clang diagnostic pop
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class]) for (UIWindow *window in ((UIWindowScene *)scene).windows) add(window);
    for (UIWindow *window in windows) { ICVBPHook(object_getClass(window)); ICVBPRefreshWindow(window); }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (ICVBPLease *lease in ICVBPLeases.copy) if (!lease.window || ![windows containsObject:lease.window] || lease.view.window!=lease.window) ICVBPRelease(lease);
    [CATransaction commit];
}
// Sole parent API. Call on main, independently of video enabled/selection/playback.
static void __attribute__((unused)) ICVBPConfigure(BOOL enabled) {
    if (!NSThread.isMainThread) return;
    ICVBPEnabled=enabled;
    if (!enabled) {
        [ICVBPTimer invalidate]; ICVBPTimer=nil;
        for (id token in ICVBPNotifications) [NSNotificationCenter.defaultCenter removeObserver:token];
        ICVBPNotifications=nil;
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        for (ICVBPLease *lease in ICVBPLeases.copy) ICVBPRelease(lease);
        [CATransaction commit]; return;
    }
    if (!ICVBPLeases) ICVBPLeases=[NSMutableArray new];
    if (!ICVBPHooked) ICVBPHooked=[NSMutableSet new];
    if (!ICVBPNotifications) {
        NSMutableArray *tokens=[NSMutableArray new];
        for (NSNotificationName name in @[UIWindowDidBecomeVisibleNotification,UIWindowDidBecomeHiddenNotification,
                UIScreenCapturedDidChangeNotification,UIApplicationUserDidTakeScreenshotNotification,
                UISceneDidActivateNotification,UISceneDidDisconnectNotification])
            [tokens addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *note) { ICVBPRefresh(); }]];
        ICVBPNotifications=tokens;
    }
    if (!ICVBPTimer) {
        ICVBPTimer=[NSTimer timerWithTimeInterval:.75 repeats:YES block:^(__unused NSTimer *timer) { ICVBPRefresh(); }];
        [NSRunLoop.mainRunLoop addTimer:ICVBPTimer forMode:NSRunLoopCommonModes];
    }
    ICVBPRefresh();
}
#endif
