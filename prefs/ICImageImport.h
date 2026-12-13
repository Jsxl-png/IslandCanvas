// SPDX-License-Identifier: MIT
// Preferences only. Never trust an extension or a provider's advertised type.
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
static const NSUInteger ICInLimit = 30u * 1024u * 1024u;
static NSData *ICInFail(NSError **error, NSString *reason) {
    if (error) *error = [NSError errorWithDomain:@"com.jsxl.islandcanvas.import" code:16
        userInfo:@{NSLocalizedDescriptionKey:reason}];
    return nil;
}
typedef struct { CFMutableDataRef bytes; BOOL failed; } ICInSink;
static size_t ICInPut(void *info, const void *buffer, size_t count) {
    ICInSink *sink = info;
    if (sink->failed || count > ICInLimit - (size_t)CFDataGetLength(sink->bytes)) {
        sink->failed = YES; return 0;
    }
    CFDataAppendBytes(sink->bytes, buffer, (CFIndex)count);
    return count;
}
typedef struct { size_t first, end; double duration; } ICInGroup;
// BEGIN PORTABLE IMAGE TIME GROUPING
static size_t ICInGroupFrames(const double *delays, size_t count, size_t maximum,
                              ICInGroup *groups, size_t capacity) {
    if (!delays || !groups || !count || !maximum || !capacity) return 0;
    size_t bins = count < maximum ? count : maximum;
    size_t written = 0, pendingFirst = 0, pendingEnd = 0;
    double pendingDuration = 0;
    for (size_t bin = 0; bin < bins; ++bin) {
        size_t first = bin * count / bins, end = (bin + 1) * count / bins;
        if (pendingDuration == 0) pendingFirst = first;
        pendingEnd = end;
        for (size_t i = first; i < end; ++i) {
            if (!isfinite(delays[i]) || delays[i] <= 0) return 0;
            pendingDuration += delays[i];
            if (!isfinite(pendingDuration)) return 0;
        }
        if (pendingDuration >= .02) {
            if (written == capacity) return 0;
            groups[written++] = (ICInGroup){pendingFirst, pendingEnd, pendingDuration};
            pendingDuration = 0;
        }
    }
    if (pendingDuration > 0) {
        if (written) {
            groups[written - 1].end = count;
            groups[written - 1].duration += pendingDuration;
        } else if (pendingDuration >= .02 && capacity) {
            groups[written++] = (ICInGroup){0, count, pendingDuration};
        }
    }
    return written;
}
// END PORTABLE IMAGE TIME GROUPING
static NSData *ICInConvert(CGImageSourceRef src, NSString *type, NSData *data, BOOL decoration,
                           BOOL requireGIF, NSError **error) {
    size_t count = CGImageSourceGetCount(src);
    if (!type || ![[UTType typeWithIdentifier:type] conformsToType:UTTypeImage] ||
        [type isEqualToString:@"com.adobe.pdf"] || !count || CGImageSourceGetStatus(src) != kCGImageStatusComplete)
        return ICInFail(error,@"无法识别完整图片。请先下载原图，不支持视频或文档。");
    BOOL gif = [type isEqualToString:UTTypeGIF.identifier];
    BOOL png = [type isEqualToString:UTTypePNG.identifier];
    BOOL webp = [type isEqualToString:@"org.webmproject.webp"];
    BOOL animated = count > 1;
    if (requireGIF && !gif) return ICInFail(error,@"相册没有返回 GIF 原件。请从文件导入原图。");
    if (animated && !(gif || png || webp)) return ICInFail(error,@"暂不支持这种多页或序列图片，请导出为 GIF 后导入。");
    if (count > 1000) return ICInFail(error,@"动画超过 1000 帧，请缩短后再导入。");
    double canvas = 0, seconds = 0, largest = 0;
    double sourceDelays[1000] = {0};
    NSMutableArray<NSNumber *> *delays = [NSMutableArray arrayWithCapacity:count];
    NSDictionary *root = CFBridgingRelease(CGImageSourceCopyProperties(src, NULL));
    double cw = [root[(id)kCGImagePropertyPixelWidth] doubleValue];
    double ch = [root[(id)kCGImagePropertyPixelHeight] doubleValue];
    if (gif && data.length >= 10) {
        const uint8_t *b = data.bytes;
        cw = MAX(cw, b[6] + b[7] * 256); ch = MAX(ch, b[8] + b[9] * 256);
    }
    for (size_t i = 0; i < count; ++i) @autoreleasepool {
        NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,i,NULL));
        double w = [p[(id)kCGImagePropertyPixelWidth] doubleValue];
        double h = [p[(id)kCGImagePropertyPixelHeight] doubleValue];
        cw = fmax(cw,w); ch = fmax(ch,h); largest = fmax(cw,ch); canvas = cw * ch;
        if (!(w >= 1 && h >= 1 && largest <= 16384 && canvas <= 256000000 && canvas * count <= 256000000))
            return ICInFail(error,@"图片分辨率或动画总像素过大，请先缩小尺寸或缩短动画。");
        if (CGImageSourceGetStatusAtIndex(src,i) != kCGImageStatusComplete)
            return ICInFail(error,[NSString stringWithFormat:@"第 %zu 帧不完整，请重新下载原图。",i+1]);
        if (!animated) continue;
        NSDictionary *t = p[gif ? (id)kCGImagePropertyGIFDictionary : webp ? (id)kCGImagePropertyWebPDictionary : (id)kCGImagePropertyPNGDictionary];
        double delay = [t[gif ? (id)kCGImagePropertyGIFUnclampedDelayTime : webp ? (id)kCGImagePropertyWebPUnclampedDelayTime : (id)kCGImagePropertyAPNGUnclampedDelayTime] doubleValue];
        if (!(delay > 0)) delay = [t[gif ? (id)kCGImagePropertyGIFDelayTime : webp ? (id)kCGImagePropertyWebPDelayTime : (id)kCGImagePropertyAPNGDelayTime] doubleValue];
        delay = isfinite(delay) && delay > 0 ? delay : .1; seconds += delay;
        if (!isfinite(seconds) || seconds > 3600) return ICInFail(error,@"动画时长超过一小时或帧延时异常。");
        sourceDelays[i] = delay;
        [delays addObject:@(delay)];
    }
    if (animated && seconds < .02) return ICInFail(error,@"动画总时长过短，当前系统无法保持原播放速度。");
    BOOL shortDelay = NO;
    for (NSNumber *delay in delays) if (delay.doubleValue < .02) { shortDelay = YES; break; }
    if (gif && largest <= 4096 && !shortDelay &&
        (!decoration || (count <= 160 && canvas*count <= 32u*1024u*1024u))) return data;
    if (png && !animated && largest <= 4096) return data;
    ICInGroup groups[160];
    size_t outCount = animated ? ICInGroupFrames(sourceDelays,count,160,groups,160) : 1;
    if (!outCount) return ICInFail(error,@"无法在系统最小帧时长内保留动画，请换用较慢的 GIF。");
    size_t cap = animated ? MIN(300u,(size_t)sqrt(7000000.0 / outCount)) : 2048u;
    NSDictionary *options = @{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (id)kCGImageSourceCreateThumbnailWithTransform:@YES, (id)kCGImageSourceThumbnailMaxPixelSize:@(MIN(largest,cap)),
        (id)kCGImageSourceShouldCacheImmediately:@YES};
    NSMutableData *result = [NSMutableData data];
    ICInSink sink = {(__bridge CFMutableDataRef)result,NO};
    CGDataConsumerCallbacks callbacks = {ICInPut,NULL};
    CGDataConsumerRef consumer = CGDataConsumerCreate(&sink,&callbacks);
    CGImageDestinationRef dest = consumer ? CGImageDestinationCreateWithDataConsumer(consumer,
        animated ? CFSTR("com.compuserve.gif") : CFSTR("public.png"),outCount,NULL) : NULL;
    BOOL ok = dest != NULL;
    if (ok && animated) CGImageDestinationSetProperties(dest,(__bridge CFDictionaryRef)@{
        (id)kCGImagePropertyGIFDictionary:@{(id)kCGImagePropertyGIFLoopCount:@0}});
    for (size_t j=0; ok && j<outCount; ++j) @autoreleasepool {
        size_t first = animated ? groups[j].first : 0;
        CGImageRef frame = CGImageSourceCreateThumbnailAtIndex(src,first,(__bridge CFDictionaryRef)options);
        if (!frame) { ok = NO; break; }
        NSDictionary *attrs = animated ? @{(id)kCGImagePropertyGIFDictionary:
            @{(id)kCGImagePropertyGIFDelayTime:@(groups[j].duration)}} : nil;
        CGImageDestinationAddImage(dest,frame,(__bridge CFDictionaryRef)attrs);
        CGImageRelease(frame);
        ok = !sink.failed;
    }
    if (ok) ok = CGImageDestinationFinalize(dest) && !sink.failed && result.length > 0;
    if (dest) CFRelease(dest);
    if (consumer) CGDataConsumerRelease(consumer);
    if (!ok || sink.failed) return ICInFail(error,@"图片转换失败或转换后超过 30 MB，请尝试缩小原图。");
    CGImageSourceRef check = CGImageSourceCreateWithData((__bridge CFDataRef)result,NULL);
    ok = check && CGImageSourceGetCount(check) == outCount && CGImageSourceGetStatus(check)==kCGImageStatusComplete;
    if (check) CFRelease(check);
    return ok ? [result copy] : ICInFail(error,@"转码结果不完整，未保存。");
}
static NSData *ICNormalizeImport(NSData *data, BOOL decoration, BOOL requireGIF, NSError **error) {
    if (NSThread.isMainThread || !data.length || data.length > ICInLimit)
        return ICInFail(error,@"请选取 30 MB 以内的非空图片。");
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
    if (!source) return ICInFail(error,@"系统无法解码此图片，请下载原件或换一种图片格式。");
    NSData *output = ICInConvert(source,(__bridge NSString *)CGImageSourceGetType(source),data,decoration,requireGIF,error);
    CFRelease(source);
    return output;
}
