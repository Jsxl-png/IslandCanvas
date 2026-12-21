// SPDX-License-Identifier: MIT
#import "ICDecorationMedia.h"
#import "ICDecorations.h"
#import "ICShared.h"
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>

// BEGIN PORTABLE DECORATION MEDIA HELPERS
#define IC_DM_BYTES (30u * 1024u * 1024u)
#define IC_DM_PIXELS (32ull * 1024ull * 1024ull)
#define IC_DM_RGBA (32ull * 1024ull * 1024ull)
#define IC_DM_FRAMES 160u
#define IC_DM_SIDE 4096u
#define IC_DM_THUMB 300u
static int ICDMCount(size_t count) { return count > 0 && count <= IC_DM_FRAMES; }
static int ICDMDimensions(double width, double height, uint64_t *pixels) {
    if (!isfinite(width) || !isfinite(height) || width < 1 || height < 1 ||
        width > IC_DM_SIDE || height > IC_DM_SIDE ||
        floor(width) != width || floor(height) != height) return 0;
    *pixels = (uint64_t)width * (uint64_t)height;
    return 1;
}
static int ICDMEncodedCanvas(const unsigned char *bytes, size_t length, uint64_t *canvas) {
    if (!bytes) return 0;
    if (length >= 24 && !memcmp(bytes, "\211PNG\r\n\032\n", 8) &&
        bytes[8] == 0 && bytes[9] == 0 && bytes[10] == 0 && bytes[11] == 13 &&
        !memcmp(bytes + 12, "IHDR", 4)) {
        uint32_t width = ((uint32_t)bytes[16] << 24) | ((uint32_t)bytes[17] << 16) |
            ((uint32_t)bytes[18] << 8) | bytes[19];
        uint32_t height = ((uint32_t)bytes[20] << 24) | ((uint32_t)bytes[21] << 16) |
            ((uint32_t)bytes[22] << 8) | bytes[23];
        return ICDMDimensions(width, height, canvas) ? 1 : 0;
    }
    if (length >= 10 && (!memcmp(bytes, "GIF87a", 6) || !memcmp(bytes, "GIF89a", 6))) {
        unsigned width = bytes[6] | ((unsigned)bytes[7] << 8);
        unsigned height = bytes[8] | ((unsigned)bytes[9] << 8);
        return ICDMDimensions(width, height, canvas) ? 2 : 0;
    }
    return 0;
}
static int ICDMAccumulate(uint64_t pixels, uint64_t canvas, uint64_t *total) {
    uint64_t cost = pixels > canvas ? pixels : canvas;
    if (!cost || *total > IC_DM_PIXELS || cost > IC_DM_PIXELS - *total) return 0;
    *total += cost;
    return 1;
}
static int ICDMRGBA(size_t width, size_t height, uint64_t *total) {
    if (!width || !height || width > IC_DM_THUMB || height > IC_DM_THUMB) return 0;
    uint64_t cost = (uint64_t)width * height * 4u;
    if (*total > IC_DM_RGBA || cost > IC_DM_RGBA - *total) return 0;
    *total += cost;
    return 1;
}
static double ICDMDelay(double delay) {
    return !isfinite(delay) || delay <= 0 ? 0.1 : fmax(0.02, delay);
}
static double ICDMSpeed(double speed) {
    return isfinite(speed) ? fmin(3.0, fmax(0.1, speed)) : 1.0;
}
static int ICDMStat(const struct stat *st, uid_t uid) {
    return S_ISREG(st->st_mode) && st->st_nlink == 1 && st->st_uid == uid &&
        st->st_size > 0 && (uint64_t)st->st_size <= IC_DM_BYTES;
}
static int ICDMSame(const struct stat *a, const struct stat *b) {
#ifdef __APPLE__
    int timeEqual = a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec &&
        a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec;
#else
    int timeEqual = a->st_mtim.tv_sec == b->st_mtim.tv_sec &&
        a->st_mtim.tv_nsec == b->st_mtim.tv_nsec;
#endif
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino &&
        a->st_size == b->st_size && timeEqual;
}
// Caller opens a full path with O_NOFOLLOW_ANY on iOS. Test builds exercise this
// exact bounded reader on Linux descriptors, not a replacement decoder model.
static void *ICDMReadFD(int fd, size_t *length) {
    struct stat before, after;
    *length = 0;
    if (fstat(fd, &before) != 0 || !ICDMStat(&before, geteuid())) return NULL;
    size_t size = (size_t)before.st_size;
    unsigned char *bytes = malloc(size);
    if (!bytes) return NULL;
    size_t offset = 0;
    while (offset < size) {
        ssize_t count = read(fd, bytes + offset, size - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { free(bytes); return NULL; }
        offset += (size_t)count;
    }
    unsigned char extra;
    ssize_t end;
    do { end = read(fd, &extra, 1); } while (end < 0 && errno == EINTR);
    if (end != 0 || fstat(fd, &after) != 0 || !ICDMStat(&after, geteuid()) ||
        !ICDMSame(&before, &after)) { free(bytes); return NULL; }
    *length = size;
    return bytes;
}
static int ICDMAssetReuse(int sameIdentifier, int sameBytes) {
    return sameIdentifier && sameBytes;
}
static int ICDMAnimationChange(double appliedRate, double requestedRate, int hasAnimation) {
    return appliedRate != requestedRate || (!!hasAnimation != (requestedRate != 0));
}
static double ICDMPhase(double phase, double rate, double elapsed) {
    if (!isfinite(phase) || !isfinite(rate) || !isfinite(elapsed)) return 0;
    double turns = fmod(phase + rate * elapsed, 1.0);
    return turns < 0 ? turns + 1.0 : turns;
}
// END PORTABLE DECORATION MEDIA HELPERS

double ICDecorationAdvancePhase(double phase, double rate, double elapsed) {
    return ICDMPhase(phase, rate, elapsed);
}

@interface ICDecorationAsset ()
- (instancetype)initWithIdentifier:(NSString *)identifier material:(NSData *)material;
@end
@implementation ICDecorationAsset
- (instancetype)initWithIdentifier:(NSString *)identifier material:(NSData *)material {
    if ((self = [super init])) {
        _identifier = [identifier copy]; _material = [material copy];
        _frames = _material.length ? ICDecorationDecode(_material) : nil;
    }
    return self;
}
+ (BOOL)accessInstanceVariablesDirectly { return NO; }
@end
ICDecorationAsset *ICDecorationPrepareAsset(NSString *identifier, NSData *material,
                                           ICDecorationAsset *previous) {
    if (NSThread.isMainThread || ![identifier isKindOfClass:NSString.class] ||
        ![material isKindOfClass:NSData.class] || material.length > IC_DM_BYTES) return nil;
    NSString *canonical = identifier.length ? [[NSUUID alloc] initWithUUIDString:identifier].UUIDString.lowercaseString : @"";
    if (!canonical || ![canonical isEqualToString:identifier.lowercaseString]) return nil;
    NSData *snapshot = [material copy];
    if (ICDMAssetReuse([canonical isEqualToString:previous.identifier],
                      [snapshot isEqualToData:previous.material])) return previous;
    return [[ICDecorationAsset alloc] initWithIdentifier:canonical material:snapshot];
}

@interface ICDecorationFrames ()
- (instancetype)initWithImages:(NSArray<UIImage *> *)images
                     keyTimes:(NSArray<NSNumber *> *)keyTimes duration:(NSTimeInterval)duration;
@end
@implementation ICDecorationFrames
- (instancetype)initWithImages:(NSArray<UIImage *> *)images
                     keyTimes:(NSArray<NSNumber *> *)keyTimes duration:(NSTimeInterval)duration {
    if ((self = [super init])) {
        _images = [images copy]; _keyTimes = [keyTimes copy]; _duration = duration;
    }
    return self;
}
+ (BOOL)accessInstanceVariablesDirectly { return NO; }
@end

NSData *ICDecorationReadMaterial(NSString *uuid) {
    if (NSThread.isMainThread || !ICDecorationsCanAccessSource() ||
        ![uuid isKindOfClass:NSString.class] || uuid.length != 36) return nil;
    NSString *canonical = [[NSUUID alloc] initWithUUIDString:uuid].UUIDString;
    if (!canonical || ![canonical.lowercaseString isEqualToString:uuid.lowercaseString]) return nil;
    NSDictionary *found = nil;
    for (NSDictionary *asset in ICReadLibrary()) {
        if ([asset[@"id"] isEqualToString:canonical]) { found = asset; break; }
    }
    NSString *filename = found[@"filename"];
    BOOL png = [filename isEqualToString:@"media.png"] && [found[@"kind"] isEqualToString:@"image"];
    BOOL gif = [filename isEqualToString:@"media.gif"] && [found[@"kind"] isEqualToString:@"gif"];
    if (!png && !gif) return nil;
    // ICAssetPath revalidates the stored manifest; caller-supplied filenames or
    // the mutable expanded remote-store root can never redirect this reader.
    NSString *expected = [@"/var/mobile/Library/IslandCanvas/Library"
        stringByAppendingPathComponent:[canonical stringByAppendingPathComponent:filename]];
    NSString *path = ICAssetPath(found);
    if (![ICRootDirectoryPath() isEqualToString:@"/var/mobile/Library/IslandCanvas"] ||
        ![path isEqualToString:expected]) return nil;
    // /var is an OS symlink on iOS. Spell its known physical prefix literally;
    // do NOT realpath() untrusted components or fall back to O_NOFOLLOW.
    NSString *physical = [@"/private" stringByAppendingString:path];
    int fd = open(physical.fileSystemRepresentation,
        O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY);
    if (fd < 0) return nil;
    size_t length = 0;
    void *bytes = ICDMReadFD(fd, &length);
    close(fd);
    return bytes ? [[NSData alloc] initWithBytesNoCopy:bytes length:length freeWhenDone:YES] : nil;
}

static BOOL ICDMPropertyDimensions(NSDictionary *properties, uint64_t *pixels) {
    id width = properties[(id)kCGImagePropertyPixelWidth];
    id height = properties[(id)kCGImagePropertyPixelHeight];
    return [width isKindOfClass:NSNumber.class] && [height isKindOfClass:NSNumber.class] &&
        ICDMDimensions([width doubleValue], [height doubleValue], pixels);
}
static UIImage *ICDMThumbnail(CGImageSourceRef source, size_t index, uint64_t *rgba) {
    size_t limit = MIN((size_t)IC_DM_THUMB, (size_t)sqrt((double)IC_DM_RGBA / (4 * MAX(1UL, CGImageSourceGetCount(source)))));
    NSDictionary *options = @{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (id)kCGImageSourceThumbnailMaxPixelSize:@(limit),
        (id)kCGImageSourceShouldCacheImmediately:@YES};
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, index, (__bridge CFDictionaryRef)options);
    if (!thumb) return nil;
    size_t width = CGImageGetWidth(thumb), height = CGImageGetHeight(thumb);
    if (!ICDMRGBA(width, height, rgba)) { CGImageRelease(thumb); return nil; }
    // Force a known, eager 4-byte/pixel RGBA backing; never retain ImageIO's
    // lazy/full-resolution image or assume its bytes-per-pixel from a UTI.
    CGColorSpaceRef color = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = color ? CGBitmapContextCreate(NULL, width, height, 8, width * 4,
        color, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big) : NULL;
    if (color) CGColorSpaceRelease(color);
    if (!context) { CGImageRelease(thumb); return nil; }
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), thumb);
    CGImageRelease(thumb);
    CGImageRef raster = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    UIImage *image = raster ? [UIImage imageWithCGImage:raster scale:1 orientation:UIImageOrientationUp] : nil;
    if (raster) CGImageRelease(raster);
    return image;
}

static ICDecorationFrames *ICDMDecodeSource(CGImageSourceRef source, int encodedType, uint64_t canvas) {
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    BOOL gif = [type isEqualToString:@"com.compuserve.gif"];
    if ((gif && encodedType != 2) || (!gif &&
        (![type isEqualToString:@"public.png"] || encodedType != 1))) return nil;
    size_t count = CGImageSourceGetCount(source);
    if (!ICDMCount(count) || (!gif && count != 1) ||
        CGImageSourceGetStatus(source) != kCGImageStatusComplete) return nil;
    NSDictionary *root = CFBridgingRelease(CGImageSourceCopyProperties(source, NULL));
    uint64_t totalPixels = 0, rootPixels = 0;
    if ((root[(id)kCGImagePropertyPixelWidth] || root[(id)kCGImagePropertyPixelHeight]) &&
        !ICDMPropertyDimensions(root, &rootPixels)) return nil;
    canvas = MAX(canvas, rootPixels);
    NSDictionary *png = root[(id)kCGImagePropertyPNGDictionary];
    if ([png isKindOfClass:NSDictionary.class] &&
        (png[(id)kCGImagePropertyAPNGCanvasPixelWidth] || png[(id)kCGImagePropertyAPNGCanvasPixelHeight])) {
        id w = png[(id)kCGImagePropertyAPNGCanvasPixelWidth];
        id h = png[(id)kCGImagePropertyAPNGCanvasPixelHeight];
        uint64_t apngCanvas = 0;
        if (![w isKindOfClass:NSNumber.class] || ![h isKindOfClass:NSNumber.class] ||
            !ICDMDimensions([w doubleValue], [h doubleValue], &apngCanvas)) return nil;
        canvas = MAX(canvas, apngCanvas);
    }
    NSMutableArray<NSNumber *> *delays = [NSMutableArray arrayWithCapacity:count];
    NSTimeInterval duration = 0;
    // Preflight EVERY frame BEFORE the first thumbnail is decoded. Charge the
    // full canvas per GIF/APNG frame, not only a small changed subrectangle.
    for (size_t index = 0; index < count; ++index) {
        @autoreleasepool {
            if (CGImageSourceGetStatusAtIndex(source, index) != kCGImageStatusComplete) return nil;
            NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, index, NULL));
            uint64_t pixels = 0;
            if (!ICDMPropertyDimensions(properties, &pixels) ||
                !ICDMAccumulate(pixels, canvas, &totalPixels)) return nil;
            NSDictionary *timing = properties[gif ? (id)kCGImagePropertyGIFDictionary : (id)kCGImagePropertyPNGDictionary];
            id delay = [timing isKindOfClass:NSDictionary.class] ?
                timing[gif ? (id)kCGImagePropertyGIFUnclampedDelayTime : (id)kCGImagePropertyAPNGUnclampedDelayTime] : nil;
            if (![delay isKindOfClass:NSNumber.class]) delay = [timing isKindOfClass:NSDictionary.class] ?
                timing[gif ? (id)kCGImagePropertyGIFDelayTime : (id)kCGImagePropertyAPNGDelayTime] : nil;
            double seconds = ICDMDelay([delay isKindOfClass:NSNumber.class] ? [delay doubleValue] : NAN);
            duration += seconds;
            if (!isfinite(duration)) return nil;
            [delays addObject:@(seconds)];
        }
    }
    NSMutableArray<UIImage *> *images = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:count + 1];
    uint64_t rgba = 0;
    double elapsed = 0;
    for (size_t index = 0; index < count; ++index) {
        @autoreleasepool {
            double boundary = elapsed / duration;
            if (index && boundary <= times.lastObject.doubleValue) return nil;
            [times addObject:@(boundary)];
            UIImage *image = ICDMThumbnail(source, index, &rgba);
            if (!image) return nil;
            [images addObject:image];
            elapsed += delays[index].doubleValue;
        }
    }
    if (times.lastObject.doubleValue >= 1) return nil;
    [times addObject:@1]; // Terminal duplicate in the view holds the last frame.
    return [[ICDecorationFrames alloc] initWithImages:images keyTimes:times duration:duration];
}
ICDecorationFrames *ICDecorationDecode(NSData *data) {
    if (NSThread.isMainThread || ![data isKindOfClass:NSData.class] ||
        !data.length || data.length > IC_DM_BYTES) return nil;
    NSData *snapshot = [data copy];
    uint64_t canvas = 0;
    int encodedType = ICDMEncodedCanvas(snapshot.bytes, snapshot.length, &canvas);
    if (!encodedType) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)snapshot,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
    if (!source) return nil;
    ICDecorationFrames *frames = ICDMDecodeSource(source, encodedType, canvas);
    CFRelease(source);
    return frames;
}

CFTimeInterval ICDecorationSynchronizedPlaybackEpoch(void) {
    // CACurrentMediaTime uses the device-wide Mach monotonic clock. A process-
    // local first-call timestamp differs in SpringBoard and MediaRemoteUI.
    // Use one fixed nonzero origin: CAAnimation interprets beginTime == 0 as
    // "start now", so zero must not be used as the shared animation epoch.
    return 1.0;
}

static NSString * const ICDMContentsKey = @"com.jsxl.islandcanvas.decoration.contents";
static NSString * const ICDMRotationKey = @"com.jsxl.islandcanvas.decoration.rotation";
static NSString * const ICDMOpacityKey = @"com.jsxl.islandcanvas.decoration.opacity";
static BOOL ICDMMain(void) {
    NSCAssert(NSThread.isMainThread, @"ICDecorationImageView is main-thread-only");
    return NSThread.isMainThread;
}
@interface ICDecorationImageView ()
@property(nonatomic) BOOL applicationActive;
@property(nonatomic, strong) ICDecorationFrames *animatedFrames;
@property(nonatomic) double rotationPhase, rotationRate, rotationTime;
@property(nonatomic) double opacityPhase, opacityRate, opacityTime, appliedOpacityScale;
@property(nonatomic) BOOL appliedHeartbeatTiming;
@end
// Retiming one discrete contents animation must not affect the layer clock,
// rotation or heartbeat. beginTime/timeOffset are in the layer's local time.
static double ICDMPlaybackSpeed(double value) {
    return isfinite(value) ? fmin(4.0, fmax(0.25, value)) : 1.0;
}
static double ICDMPlaybackPhase(double now, double begin, double offset, double duration) {
    if (!isfinite(duration) || duration <= 0) return 0;
    return ICDMPhase(offset / duration, 1.0 / duration, now - begin);
}
@implementation ICDecorationImageView
- (void)configureDecorationView {
    _active = YES; _heartbeatSpeed = 1; _playbackSpeed = 1; _heartbeatUsesVisibilityFloor = YES;
    _applicationActive = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    self.layer.contentsGravity = kCAGravityResizeAspect;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationChanged:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationChanged:)
        name:UIApplicationWillResignActiveNotification object:nil];
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) [self configureDecorationView];
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) [self configureDecorationView];
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (BOOL)canAnimate {
    return self.active && self.window && !self.hidden && self.applicationActive && self.frames.images.count;
}
- (void)firstFrame {
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.layer.contents = (__bridge id)self.frames.images.firstObject.CGImage;
    [CATransaction commit];
}
- (void)updateContents {
    BOOL running = [self canAnimate] && self.frames.images.count > 1;
    if (self.animatedFrames == self.frames &&
        (!![self.layer animationForKey:ICDMContentsKey] == running)) return;
    [self.layer removeAnimationForKey:ICDMContentsKey];
    self.animatedFrames = self.frames;
    [self firstFrame];
    if (!running) return;
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:self.frames.images.count + 1];
    for (UIImage *image in self.frames.images) [values addObject:(__bridge id)image.CGImage];
    [values addObject:values.lastObject];
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
    animation.values = values; animation.keyTimes = self.frames.keyTimes;
    animation.calculationMode = kCAAnimationDiscrete;
    animation.beginTime = [self.layer convertTime:CACurrentMediaTime() fromLayer:nil];
    animation.duration = self.frames.duration / self.playbackSpeed; animation.repeatCount = HUGE_VALF;
    [self.layer addAnimation:animation forKey:ICDMContentsKey];
}
- (void)updateRotation {
    double rate = [self canAnimate] ? self.direction * self.rotationsPerSecond : 0;
    CAAnimation *existing = [self.layer animationForKey:ICDMRotationKey];
    if (!ICDMAnimationChange(self.rotationRate, rate, existing != nil)) return;
    double now = [self.layer convertTime:CACurrentMediaTime() fromLayer:nil];
    self.rotationPhase = ICDMPhase(self.rotationPhase, self.rotationRate, now - self.rotationTime);
    self.rotationTime = now; self.rotationRate = rate;
    [self.layer removeAnimationForKey:ICDMRotationKey];
    if (!rate) return;
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    animation.fromValue = @(self.rotationPhase * 2 * M_PI);
    animation.toValue = @((self.rotationPhase + (rate > 0 ? 1 : -1)) * 2 * M_PI);
    animation.beginTime = now;
    animation.duration = 1.0 / fabs(rate); animation.repeatCount = HUGE_VALF;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [self.layer addAnimation:animation forKey:ICDMRotationKey];
}
- (void)updateOpacity {
    double rate = [self canAnimate] && self.heartbeat ? self.heartbeatSpeed : 0;
    CAAnimation *existing = [self.layer animationForKey:ICDMOpacityKey];
    if (!ICDMAnimationChange(self.opacityRate, rate, existing != nil) &&
        self.appliedOpacityScale == self.alpha &&
        self.appliedHeartbeatTiming == self.heartbeatUsesRecordEyeXTiming) return;
    self.appliedOpacityScale = self.alpha;
    self.appliedHeartbeatTiming = self.heartbeatUsesRecordEyeXTiming;
    double now = [self.layer convertTime:CACurrentMediaTime() fromLayer:nil];
    self.opacityPhase = ICDMPhase(self.opacityPhase, self.opacityRate, now - self.opacityTime);
    self.opacityTime = now; self.opacityRate = rate;
    [self.layer removeAnimationForKey:ICDMOpacityKey];
    if (!rate) return;
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    double opacity = self.alpha;
    double low = self.heartbeatUsesRecordEyeXTiming ? opacity * .181818 :
        (self.heartbeatUsesVisibilityFloor ? fmax(.25, opacity * .18) : opacity * .18);
    double lower = self.heartbeatUsesRecordEyeXTiming ? opacity * .35 :
        (self.heartbeatUsesVisibilityFloor ? fmax(.25, opacity * .35) : opacity * .35);
    animation.values = @[@(opacity), @(low), @(opacity), @(lower), @(opacity)];
    animation.keyTimes = self.heartbeatUsesRecordEyeXTiming ?
        @[@0, @0.181818, @0.363636, @0.68, @1] : @[@0, @0.18, @0.36, @0.68, @1];
    animation.duration = 1.0 / self.heartbeatSpeed; animation.repeatCount = HUGE_VALF;
    animation.beginTime = now; animation.timeOffset = self.opacityPhase * animation.duration;
    animation.calculationMode = kCAAnimationLinear;
    [self.layer addAnimation:animation forKey:ICDMOpacityKey];
}
- (void)updateAnimations { [self updateContents]; [self updateRotation]; [self updateOpacity]; }
- (void)setFrames:(ICDecorationFrames *)frames {
    if (!ICDMMain() || _frames == frames) return;
    _frames = frames;
    [self updateContents];
    // Keep an existing rotation/opacity phase when only the GIF changes.
    if (![self canAnimate]) { [self updateRotation]; [self updateOpacity]; }
    else {
        if (![self.layer animationForKey:ICDMRotationKey]) [self updateRotation];
        if (![self.layer animationForKey:ICDMOpacityKey]) [self updateOpacity];
    }
}
- (void)setPlaybackSpeed:(double)speed {
    if (!ICDMMain()) return;
    double value = ICDMPlaybackSpeed(speed);
    if (_playbackSpeed == value) return;
    _playbackSpeed = value;
    CAAnimation *current = [self.layer animationForKey:ICDMContentsKey];
    if (!current || self.frames.images.count < 2) return;
    double now = [self.layer convertTime:CACurrentMediaTime() fromLayer:nil];
    double phase = ICDMPlaybackPhase(now,current.beginTime,current.timeOffset,current.duration);
    CAAnimation *updated = [current copy];
    updated.duration = self.frames.duration / value; updated.beginTime = now;
    updated.timeOffset = phase * updated.duration;
    [self.layer addAnimation:updated forKey:ICDMContentsKey];
}
- (void)setDirection:(NSInteger)direction {
    if (!ICDMMain()) return;
    NSInteger value = direction == -1 || direction == 1 ? direction : 0;
    if (_direction == value) return;
    _direction = value; [self updateRotation];
}
- (void)setRotationsPerSecond:(double)speed {
    if (!ICDMMain()) return;
    double value = ICDMSpeed(speed);
    if (_rotationsPerSecond == value) return;
    _rotationsPerSecond = value; [self updateRotation];
}
- (void)setHeartbeat:(BOOL)heartbeat {
    if (!ICDMMain() || _heartbeat == heartbeat) return;
    _heartbeat = heartbeat; [self updateOpacity];
}
- (void)setHeartbeatSpeed:(double)speed {
    if (!ICDMMain()) return;
    double value = ICDMSpeed(speed);
    if (_heartbeatSpeed == value) return;
    _heartbeatSpeed = value; [self updateOpacity];
}
- (void)setHeartbeatUsesRecordEyeXTiming:(BOOL)value {
    if (!ICDMMain() || _heartbeatUsesRecordEyeXTiming == value) return;
    _heartbeatUsesRecordEyeXTiming = value; [self updateOpacity];
}
- (void)setAlpha:(CGFloat)alpha {
    if (!ICDMMain()) return;
    CGFloat value = isfinite(alpha) ? fmin(1,fmax(0,alpha)) : 1;
    if (self.alpha == value) return;
    [super setAlpha:value]; [self updateOpacity];
}
- (void)setActive:(BOOL)active {
    if (!ICDMMain() || _active == active) return;
    _active = active; [self updateAnimations];
}
- (void)setHidden:(BOOL)hidden {
    if (!ICDMMain() || self.hidden == hidden) return;
    [super setHidden:hidden]; [self updateAnimations];
}
- (void)didMoveToWindow { [super didMoveToWindow]; [self updateAnimations]; }
- (void)applicationChanged:(NSNotification *)notification {
    if (!ICDMMain()) return;
    self.applicationActive = [notification.name isEqualToString:UIApplicationDidBecomeActiveNotification];
    [self updateAnimations];
}
@end
