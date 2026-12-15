// Authorized source port of NotificationIconFlight by saoqiang.
// Not licensed or relicensed as MIT; see ThirdParty/NotificationIconFlight/NOTICE.md.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>

extern void ICNIFAddTrail(CALayer *stage, const CGPoint *curve, NSInteger style, CFTimeInterval start, CFTimeInterval duration, BOOL closing);
extern void ICNIFCleanupEmptyOverlayNative(CALayer *stage);

static CGFloat jitter(CGFloat low, CGFloat high) {
    return low + (high - low) * (CGFloat)arc4random_uniform(4096) / 4095.0;
}

static void flightKeyframes(CALayer *layer, NSString *key, NSArray *values,
                            NSArray *times, CFTimeInterval start, CFTimeInterval duration) {
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:key];
    animation.values = values;
    animation.keyTimes = times;
    animation.beginTime = start;
    animation.duration = duration;
    [layer addAnimation:animation forKey:key];
}

void ICNIFStartIslandAnimation(CALayer *stage, CGImageRef icon, CGFloat scale, BOOL trails) {
    if (!stage || !icon || CGRectIsEmpty(stage.bounds)) return;
    CGRect b = stage.bounds;
    CGFloat left = CGRectGetMinX(b), top = CGRectGetMinY(b);
    CGFloat width = CGRectGetWidth(b), height = CGRectGetHeight(b);
    NSInteger style = trails ? CFPreferencesGetAppIntegerValue(CFSTR("FlightTrailStyleV10"), CFSTR("com.jsxl.islandcanvas.notificationflight"), NULL) : 2;
    if (style < 0 || style > 3) style = 2;
    CFTimeInterval now = CACurrentMediaTime(), delay = 0;

    for (CALayer *child in [stage.sublayers copy]) {
        if ([child.name isEqualToString:@"icnif.flight.batch"]) [child removeFromSuperlayer];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *batch = [CALayer layer];
    batch.name = @"icnif.flight.batch";
    batch.bounds = b;
    batch.position = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
    [stage addSublayer:batch];

    BOOL reverse = arc4random_uniform(2) != 0;
    for (NSUInteger i = 0; i < 6; i++) {
        BOOL flip = ((i + (reverse ? 1 : 0)) % 2) != 0;
        BOOL closing = i >= 3;
        CGFloat x0 = jitter(.07, .29), x1 = jitter(.31, .58);
        CGFloat x2 = closing ? jitter(.39, .50) : jitter(.55, .81);
        CGFloat x3 = closing ? jitter(.28, .40) : jitter(.70, .89);
        CGFloat y0 = jitter(.11, .25), y3 = closing ? jitter(.16, .29) : jitter(.12, .30);
        BOOL dips = arc4random_uniform(2) != 0;
        CGFloat y1 = dips ? jitter(.25, .31) : jitter(.075, .13);
        CGFloat y2 = dips ? jitter(.11, .18) : jitter(.22, .31);
        CGPoint a = CGPointMake(left + width * (flip ? 1-x0 : x0), top + height*y0);
        CGPoint p = CGPointMake(left + width * (flip ? 1-x1 : x1), top + height*y1);
        CGPoint q = CGPointMake(left + width * (flip ? 1-x2 : x2), top + height*y2);
        CGPoint z = CGPointMake(left + width * (flip ? 1-x3 : x3), top + height*y3);
        delay += i ? jitter(.11, .22) : 0;
        CFTimeInterval duration = closing ? jitter(3.10, 3.55) : jitter(2.65, 3.05);
        CGMutablePathRef path = CGPathCreateMutable();
        if (!path) continue;
        CGPathMoveToPoint(path, NULL, a.x, a.y);
        CGPathAddCurveToPoint(path, NULL, p.x, p.y, q.x, q.y, z.x, z.y);
        CALayer *layer = [CALayer layer];
        CGFloat size = jitter(22., 26.);
        layer.bounds = CGRectMake(0, 0, size, size);
        layer.position = z;
        layer.opacity = 0;
        layer.contents = (__bridge id)icon;
        layer.contentsScale = MAX(scale, 1.0);
        layer.contentsGravity = kCAGravityResizeAspect;
        layer.cornerRadius = 5;
        layer.masksToBounds = YES;
        [batch addSublayer:layer];
        CAKeyframeAnimation *move = [CAKeyframeAnimation animationWithKeyPath:@"position"];
        move.path = path;
        move.calculationMode = kCAAnimationPaced;
        move.duration = duration;
        if (closing) {
            move.timingFunction = [CAMediaTimingFunction functionWithControlPoints:.22f :.20f :.64f :1.f];
        }
        CFTimeInterval start = [layer convertTime:now + delay fromLayer:nil];
        move.beginTime = start;
        [layer addAnimation:move forKey:@"position"];
        if (trails) {
            const CGPoint curve[] = {a, p, q, z};
            ICNIFAddTrail(batch, curve, style, now + delay, duration, closing);
        }
        CGPathRelease(path);
        NSArray *alpha = closing ? @[@0, @1, @1, @.55, @.18, @0] : @[@0, @1, @1, @0];
        NSArray *alphaTimes = closing ? @[@0, @.10, @.49, @.72, @.90, @1] : @[@0, @.10, @.74, @1];
        flightKeyframes(layer, @"opacity", alpha, alphaTimes, start, duration);
        flightKeyframes(layer, @"transform.scale", @[@.72, @1, @.92, @(closing ? .18 : .44)], @[@0, @.19, @.60, @1], start, duration);
        CGFloat s = flip ? -1 : 1;
        flightKeyframes(layer, @"transform.rotation.z", @[@(s * .20), @(-s * .14), @(s * .12)], @[@0, @.50, @1], start, duration);
    }
    [CATransaction commit];
    // Maximum stagger + flight is 5*.22 + 3.55 = 4.65 seconds. The
    // original left this zero-opacity batch attached forever when no text
    // burst existed. Remove only our captured batch after the visual ends.
    __weak CALayer *weakBatch = batch;
    __weak CALayer *weakStage = stage;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        CALayer *finishedBatch = weakBatch;
        CALayer *ownerStage = weakStage;
        [finishedBatch removeFromSuperlayer];
        if (ownerStage && ownerStage.sublayers.count == 0)
            ICNIFCleanupEmptyOverlayNative(ownerStage);
    });
}
