/* SPDX-License-Identifier: MIT
 * Read-only, main-thread host observations; independent of bridge/display gates.
 * No observation (including every bit being set) is permission to take over UI.
 * Capability bits deliberately omit layer/protected-subtree/lease checks.
 * The separate slotProbeBits observe local layer visibility, never ownership.
 */
#ifndef IC_EXPANDED_CAPABILITIES_H
#define IC_EXPANDED_CAPABILITIES_H
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdint.h>
#include <math.h>
#import "ICExpandedGeometry.h"
#import "ICExpandedSlotDiagnostics.h"

/* Stable uint16 projection, restricted to the current 14-bit notify payload.
 * Bit 6 combines getter availability; the dictionary keeps both getter flags.
 * Route-symbol activity is a separate negative scalar, never a positive bit.
 * Shared/ICExpandedDiagnostics.h owns the transport, not this UIKit-only helper.
 */
enum {
    ICCapRootObserved       = 1u << 0,  ICCapRootBoundsEligible = 1u << 1,
    ICCapRootVisible        = 1u << 2,  ICCapControllerGetter   = 1u << 3,
    ICCapControllerClass    = 1u << 4,  ICCapControllerOwner    = 1u << 5,
    ICCapSemanticGetters    = 1u << 6,  ICCapExpanded           = 1u << 7,
    ICCapOnScreen           = 1u << 8,  ICCapWaveGetter         = 1u << 9,
    ICCapWaveClass          = 1u << 10, ICCapWaveDescendant     = 1u << 11,
    ICCapWaveVisible        = 1u << 12, ICCapWaveRectEligible   = 1u << 13
};

typedef struct {
    BOOL rootObserved, rootBoundsEligible, rootVisible;
    BOOL controllerGetter, controllerClass, controllerDirectOwner;
    BOOL expandedGetter, onScreenGetter, expanded, onScreen;
    BOOL waveGetter, waveClass, waveDescendant, waveVisible, waveRectEligible;
    BOOL remoteRouteGetter, remoteRouteSymbolActive, sampleException;
    uint16_t rootWidth, rootHeight;
} ICCapObservation;

/* Non-nil class resolution alone is not evidence that a private method can be
 * called with a UIView/UIViewController ABI. Reject metaclasses/unrelated types.
 */
static inline BOOL ICCapSubclass(Class candidate, Class base) {
    if (!candidate || class_isMetaClass(candidate)) return NO;
    for (NSUInteger n = 0; candidate && n < 64; ++n, candidate = class_getSuperclass(candidate))
        if (candidate == base) return YES;
    return NO;
}

/* Same return/arity guards as ICXObjectGetter/ICXBooleanGetter. Only callers
 * holding the exact expected class evidence may use these helpers. Getter
 * flags mean ABI accepted AND invocation returned without an exception.
 */
static inline BOOL ICCapObjectGetter(id object, NSString *name, id *output) {
    if (output) *output = nil;
    @try {
        SEL selector = NSSelectorFromString(name);
        Method method = object ? class_getInstanceMethod(object_getClass(object), selector) : NULL;
        const char *encoding = method ? method_getTypeEncoding(method) : NULL;
        if (!encoding || encoding[0] != '@' || method_getNumberOfArguments(method) != 2) return NO;
        id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
        if (output) *output = value;
        return YES;
    } @catch (__unused NSException *exception) { return NO; }
}

static inline BOOL ICCapBooleanGetter(id object, NSString *name, BOOL *output) {
    if (output) *output = NO;
    @try {
        SEL selector = NSSelectorFromString(name);
        Method method = object ? class_getInstanceMethod(object_getClass(object), selector) : NULL;
        const char *encoding = method ? method_getTypeEncoding(method) : NULL;
        if (!encoding || (encoding[0] != 'B' && encoding[0] != 'c') || method_getNumberOfArguments(method) != 2) return NO;
        BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
        if (output) *output = value;
        return YES;
    } @catch (__unused NSException *exception) { return NO; }
}

static inline BOOL ICCapFiniteRect(CGRect rect) {
    return isfinite(rect.origin.x) && isfinite(rect.origin.y) &&
        isfinite(rect.size.width) && isfinite(rect.size.height) &&
        rect.size.width > 0 && rect.size.height > 0;
}

static inline uint16_t ICCapDimension(double value) {
    /* Integer points, rounded then saturated; never serialize NaN/Inf/origins. */
    if (!isfinite(value) || value <= 0) return 0;
    return (uint16_t)floor(fmin(value, 4096.0) + .5);
}

static inline BOOL ICCapVisibleHierarchy(UIView *view) {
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

static inline BOOL ICCapDescendant(UIView *wave, UIView *root) {
    if (wave == root) return NO;
    UIView *parent = wave.superview;
    for (NSUInteger n = 0; parent && n < 32; ++n, parent = parent.superview)
        if (parent == root) return YES;
    return NO;
}

static inline uint16_t ICCapBits(ICCapObservation o) {
    uint16_t bits = 0;
#define IC_CAP_BIT(field, bit) do { if (o.field) bits |= (bit); } while (0)
    IC_CAP_BIT(rootObserved, ICCapRootObserved);
    IC_CAP_BIT(rootBoundsEligible, ICCapRootBoundsEligible);
    IC_CAP_BIT(rootVisible, ICCapRootVisible);
    IC_CAP_BIT(controllerGetter, ICCapControllerGetter);
    IC_CAP_BIT(controllerClass, ICCapControllerClass);
    IC_CAP_BIT(controllerDirectOwner, ICCapControllerOwner);
    if (o.expandedGetter && o.onScreenGetter) bits |= ICCapSemanticGetters;
    IC_CAP_BIT(expanded, ICCapExpanded);
    IC_CAP_BIT(onScreen, ICCapOnScreen);
    IC_CAP_BIT(waveGetter, ICCapWaveGetter);
    IC_CAP_BIT(waveClass, ICCapWaveClass);
    IC_CAP_BIT(waveDescendant, ICCapWaveDescendant);
    IC_CAP_BIT(waveVisible, ICCapWaveVisible);
    IC_CAP_BIT(waveRectEligible, ICCapWaveRectEligible);
#undef IC_CAP_BIT
    return bits;
}

/* This does NOT choose a takeover target. MRUActivityNowPlayingView's public
 * class-dump declaration lists BOTH waveformView and equalizerView. Observe the
 * latter only to distinguish a still-native branch from a rejected waveform;
 * never route it into ICXWaveform/ICXApply or emit a class name/object/path. */
static inline unsigned ICCapSlotProbe(UIView *root, Class waveClass) {
    unsigned bits = 0;
    @try {
        if (!root) return 0;
        bits = ICSlotRoot;
        id wave = nil, equalizer = nil;
        if (ICCapObjectGetter(root,@"waveformView",&wave)) bits |= ICSlotWaveGetter;
        if (ICCapSubclass(waveClass,UIView.class) && [wave isKindOfClass:waveClass]) {
            bits |= ICSlotWaveClass;
            if (ICCapDescendant(wave,root)) {
                bits |= ICSlotWaveDescendant;
                if (ICCapVisibleHierarchy(wave)) bits |= ICSlotWaveVisible;
                CALayer *layer = [(UIView *)wave layer];
                if (!layer.hidden && isfinite(layer.opacity) && layer.opacity > .02) bits |= ICSlotWaveLayerVisible;
            }
        }
        if (ICCapObjectGetter(root,@"equalizerView",&equalizer)) bits |= ICSlotEqualizerGetter;
        Class equalizerClass = NSClassFromString(@"MRUEqualizerView");
        if (ICCapSubclass(equalizerClass,UIView.class) && [equalizer isKindOfClass:equalizerClass]) {
            bits |= ICSlotEqualizerClass;
            if (ICCapDescendant(equalizer,root)) {
                bits |= ICSlotEqualizerDescendant;
                if (ICCapVisibleHierarchy(equalizer)) bits |= ICSlotEqualizerVisible;
                CALayer *layer = [(UIView *)equalizer layer];
                if (!layer.hidden && isfinite(layer.opacity) && layer.opacity > .02) bits |= ICSlotEqualizerLayerVisible;
            }
        }
        if (wave && wave == equalizer) bits |= ICSlotAlias;
        return bits;
    } @catch (__unused NSException *exception) { return ICSlotException; }
}

/* Input is an already-observed, stable root snapshot in caller order, NOT a
 * state array. Never enumerate UIApplication/windows/scenes or private states.
 * observedRootCount = input slots saturated to 255 (not a class verdict).
 * sampledRootCount = prefix slots actually examined, at most 8. Within that
 * prefix select the FIRST class-proven window-visible root, otherwise the first
 * class-proven root. Selection never depends on geometry or semantic success.
 * Every per-root field and every capability bit below comes from THAT object;
 * no OR across roots and no fallback to a second root when a getter fails.
 * Call on the main thread. Off-main returns only false/zero observations.
 */
static NSDictionary *ICExpandedCapabilities(NSArray<UIView *> *roots,
    Class rootClass, Class waveClass, Class controllerClass) {
    ICCapObservation o = {0};
    NSUInteger observed = 0, sampled = 0;
    BOOL mainThread = NSThread.isMainThread;
    BOOL rootClassAvailable = ICCapSubclass(rootClass, UIView.class);
    BOOL waveClassAvailable = ICCapSubclass(waveClass, UIView.class);
    BOOL controllerClassAvailable = ICCapSubclass(controllerClass, UIViewController.class);
    UIView *selected = nil;
    BOOL selectedVisible = NO;
    if (mainThread) {
        @try {
            NSUInteger count = [roots isKindOfClass:NSArray.class] ? roots.count : 0;
            observed = MIN(count, (NSUInteger)255);
            if (rootClassAvailable) {
                for (NSUInteger i = 0; i < MIN(count, (NSUInteger)8); ++i) {
                    ++sampled;
                    id candidate = roots[i];
                    if (![candidate isKindOfClass:rootClass]) continue;
                    BOOL visible = NO;
                    @try { visible = ICCapVisibleHierarchy(candidate); }
                    @catch (__unused NSException *exception) { visible = NO; }
                    if (!selected) selected = candidate;
                    if (visible) { selected = candidate; selectedVisible = YES; break; }
                }
            }
            if (selected) {
                o.rootObserved = YES;
                o.rootVisible = selectedVisible;
                CGRect bounds = selected.bounds;
                o.rootWidth = ICCapDimension(bounds.size.width);
                o.rootHeight = ICCapDimension(bounds.size.height);
                o.rootBoundsEligible = ICCapFiniteRect(bounds) &&
                    ICExpandedBounds(bounds.size.width, bounds.size.height);
                id controller = nil;
                o.controllerGetter = ICCapObjectGetter(selected, @"_viewControllerForAncestor", &controller);
                o.controllerClass = o.controllerGetter && controllerClassAvailable &&
                    [controller isKindOfClass:controllerClass];
                if (o.controllerClass) {
                    BOOL loaded = NO;
                    id owner = nil;
                    o.controllerDirectOwner = ICCapBooleanGetter(controller, @"isViewLoaded", &loaded) && loaded &&
                        ICCapObjectGetter(controller, @"view", &owner) && owner == selected;
                    o.expandedGetter = ICCapBooleanGetter(controller, @"isExpanded", &o.expanded);
                    o.onScreenGetter = ICCapBooleanGetter(controller, @"isOnScreen", &o.onScreen);
                }
                id target = nil;
                o.waveGetter = ICCapObjectGetter(selected, @"waveformView", &target);
                o.waveClass = o.waveGetter && waveClassAvailable && [target isKindOfClass:waveClass];
                if (o.waveClass) {
                    UIView *wave = target;
                    o.waveDescendant = ICCapDescendant(wave, selected);
                    o.waveVisible = o.waveDescendant && wave.window == selected.window &&
                        ICCapVisibleHierarchy(wave);
                    CGRect waveBounds = wave.bounds;
                    if (o.waveDescendant && ICCapFiniteRect(waveBounds)) {
                        CGRect rect = [wave convertRect:waveBounds toView:selected];
                        o.waveRectEligible = ICCapFiniteRect(rect) &&
                            ICExpandedWaveformRect(bounds.size.width, bounds.size.height,
                                rect.origin.x - bounds.origin.x, rect.origin.y - bounds.origin.y,
                                rect.size.width, rect.size.height);
                    }
                    id route = nil;
                    o.remoteRouteGetter = ICCapObjectGetter(wave, @"remoteRouteSymbol", &route);
                    /* Match the runtime's non-whitespace symbol test, but never
                     * retain or emit the string (or any description of it).
                     */
                    o.remoteRouteSymbolActive = o.remoteRouteGetter && [route isKindOfClass:NSString.class] &&
                        [[route stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length] > 0;
                }
            }
        } @catch (__unused NSException *exception) {
            /* A traversal/geometry exception cannot leave partial success bits.
             * Private getter exceptions are individually represented as false.
             */
            o = (ICCapObservation){0};
            o.rootObserved = selected != nil;
            o.sampleException = YES;
        }
    }
    NSString *sampleSelected = !selected ? @"none" :
        (selectedVisible ? @"window-visible" : @"first-observed");
    NSString *reason = @"observed";
    if (!mainThread) reason = @"off-main-thread";
    else if (o.sampleException) reason = @"sample-exception";
    else if (!rootClassAvailable) reason = @"root-class-unavailable";
    else if (!o.rootObserved) reason = observed ? @"no-matching-root" : @"no-observed-root";
    else if (!o.rootBoundsEligible) reason = @"root-bounds-rejected";
    else if (!o.rootVisible) reason = @"root-not-window-visible";
    else if (!o.controllerGetter) reason = @"controller-getter-unavailable";
    else if (!o.controllerClass) reason = @"controller-class-unverified";
    else if (!o.controllerDirectOwner) reason = @"controller-not-direct-owner";
    else if (!o.expandedGetter || !o.onScreenGetter) reason = @"semantic-getters-unavailable";
    else if (!o.expanded || !o.onScreen) reason = @"not-expanded-or-offscreen";
    else if (!o.waveGetter) reason = @"wave-getter-unavailable";
    else if (!o.waveClass) reason = @"wave-class-unverified";
    else if (o.remoteRouteSymbolActive) reason = @"remote-route-symbol-active";
    else if (!o.waveDescendant) reason = @"wave-not-descendant";
    else if (!o.waveVisible) reason = @"wave-not-window-visible";
    else if (!o.waveRectEligible) reason = @"wave-rect-rejected";
    return @{
        @"schema": @1, @"mainThread": @(mainThread),
        @"rootClassAvailable": @(rootClassAvailable),
        @"waveClassAvailable": @(waveClassAvailable),
        @"controllerClassAvailable": @(controllerClassAvailable),
        @"observedRootCount": @(observed), @"sampledRootCount": @(sampled),
        @"sampleSelected": sampleSelected, @"sampleReason": reason,
        /* Wire enum: 0 none, 1 first-observed, 2 window-visible. */
        @"sampleSelection": @(!selected ? 0 : (selectedVisible ? 2 : 1)),
        @"sampleException": @(o.sampleException),
        @"rootObserved": @(o.rootObserved), @"rootBoundsEligible": @(o.rootBoundsEligible),
        @"rootVisible": @(o.rootVisible), @"rootWidth": @(o.rootWidth), @"rootHeight": @(o.rootHeight),
        @"controllerGetter": @(o.controllerGetter), @"controllerClass": @(o.controllerClass),
        @"controllerDirectOwner": @(o.controllerDirectOwner),
        @"expandedGetter": @(o.expandedGetter), @"onScreenGetter": @(o.onScreenGetter),
        @"expanded": @(o.expanded), @"onScreen": @(o.onScreen),
        @"waveGetter": @(o.waveGetter), @"waveClass": @(o.waveClass),
        @"waveDescendant": @(o.waveDescendant), @"waveVisible": @(o.waveVisible),
        @"waveRectEligible": @(o.waveRectEligible),
        @"remoteRouteGetter": @(o.remoteRouteGetter),
        @"remoteRouteSymbolActive": @(o.remoteRouteSymbolActive),
        @"slotProbeBits": @(mainThread ? ICCapSlotProbe(selected,waveClass) : 0),
        @"capabilityBits": @(ICCapBits(o))
    };
}
#endif
