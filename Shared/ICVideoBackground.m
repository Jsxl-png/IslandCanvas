// SPDX-License-Identifier: MIT
#import "ICVideoBackground.h"
#import "ICDecorations.h"
#import "ICShared.h"
#import <CoreFoundation/CoreFoundation.h>
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
#import <dispatch/dispatch.h>
#import <pthread.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>
#import <string.h>
#import <dirent.h>

NSString * const ICVideoBackgroundDomain = @"com.jsxl.islandcanvas.videobackground";
NSString * const ICVideoBackgroundChangedNotification = @"com.jsxl.islandcanvas.videobackground.changed";
static const NSUInteger ICVBMaxBytes = 60u * 1024u * 1024u;
static pthread_mutex_t ICVBSettingsLock = PTHREAD_MUTEX_INITIALIZER;
static dispatch_queue_t ICVBQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("com.jsxl.islandcanvas.videobackground.io", DISPATCH_QUEUE_SERIAL); });
    return q;
}
static NSError *ICVBError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:ICVideoBackgroundDomain code:code userInfo:@{NSLocalizedDescriptionKey:message}];
}
NSDictionary<NSString *, id> *ICVideoBackgroundDefaults(void) {
    return @{@"enabled":@NO, @"selectedID":@"", @"opacity":@1.0, @"speed":@1.0,
        @"compactEnabled":@YES, @"expandedEnabled":@YES, @"fitMode":@0, @"hideWhenLocked":@YES};
}
static NSString *ICVBCanonicalID(id raw, BOOL emptyAllowed) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSString *s = raw;
    if (!s.length && emptyAllowed) return @"";
    NSUUID *u = s.length == 36 ? [[NSUUID alloc] initWithUUIDString:s] : nil;
    return u && [u.UUIDString isEqualToString:s] ? s : nil;
}
static NSDictionary *ICVBNormalize(NSDictionary *raw) {
    NSDictionary *defaults = ICVideoBackgroundDefaults();
    if (![raw isKindOfClass:NSDictionary.class] || raw.count > defaults.count) return nil;
    for (id k in raw) if (![k isKindOfClass:NSString.class] || !defaults[k]) return nil;
    NSMutableDictionary *r = [defaults mutableCopy];
    for (NSString *key in @[@"enabled", @"compactEnabled", @"expandedEnabled", @"hideWhenLocked"]) {
        id v = raw[key]; if (v) {
            if (![v isKindOfClass:NSNumber.class] || ([(NSNumber *)v doubleValue] != 0 && [(NSNumber *)v doubleValue] != 1)) return nil;
            r[key] = @([(NSNumber *)v boolValue]);
        }
    }
    id selected = raw[@"selectedID"];
    if (selected) { NSString *uuid = ICVBCanonicalID(selected, YES); if (!uuid) return nil; r[@"selectedID"] = uuid; }
    for (NSString *key in @[@"opacity", @"speed"]) {
        id v = raw[key]; if (v) {
            if (![v isKindOfClass:NSNumber.class] || !isfinite([v doubleValue])) return nil;
            double n = [v doubleValue]; r[key] = @(key.length && [key isEqualToString:@"opacity"] ? fmin(1, fmax(0, n)) : fmin(4, fmax(.25, n)));
        }
    }
    id fit = raw[@"fitMode"];
    if (fit) { double n=[fit isKindOfClass:NSNumber.class]?[fit doubleValue]:NAN; if (!isfinite(n)||(n!=0&&n!=1)) return nil; r[@"fitMode"] = @(n); }
    return [r copy];
}
static BOOL ICVBAllowedActor(void) {
    return ICDecorationsCanAccessSource(); // exact UID, executable, bundle and process allowlist
}
static BOOL ICVBSync(void) {
    return CFPreferencesSynchronize((__bridge CFStringRef)ICVideoBackgroundDomain,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}
static NSDictionary *ICVBReadLocked(void) {
    if (!ICVBSync()) return nil;
    CFDictionaryRef copied = CFPreferencesCopyMultiple(NULL, (__bridge CFStringRef)ICVideoBackgroundDomain,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!copied) return ICVideoBackgroundDefaults(); // an absent new domain is a first-run default.
    NSDictionary *normal = ICVBNormalize(CFBridgingRelease(copied));
    return normal;
}
NSDictionary *ICVideoBackgroundReadSettings(void) {
    if (NSThread.isMainThread || !ICVBAllowedActor()) return nil;
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *raw = ICVBReadLocked();
    pthread_mutex_unlock(&ICVBSettingsLock);
    return raw;
}
BOOL ICVideoBackgroundWriteSettings(NSDictionary *patch, NSError **error) {
    if (error) *error = nil;
    if (NSThread.isMainThread || !ICVBAllowedActor()) { if (error) *error = ICVBError(1, @"视频背景设置仅允许 mobile 身份的 Preferences/SpringBoard 在后台读写。"); return NO; }
    NSDictionary *validPatch = ICVBNormalize(patch);
    if (!validPatch) { if (error) *error = ICVBError(2, @"配置字段、UUID 或值类型无效。"); return NO; }
    if (!patch.count) return YES;
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *current = ICVBReadLocked();
    if (!current) { pthread_mutex_unlock(&ICVBSettingsLock); if (error) *error = ICVBError(3, @"无法读取现有配置；已取消以避免覆盖。"); return NO; }
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (NSString *key in patch) changes[key] = validPatch[key];
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL, (__bridge CFStringRef)ICVideoBackgroundDomain,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    BOOL ok = ICVBSync();
    pthread_mutex_unlock(&ICVBSettingsLock);
    if (!ok) { if (error) *error = ICVBError(4, @"视频背景配置同步失败。"); return NO; }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICVideoBackgroundChangedNotification, NULL, NULL, true);
    return YES;
}

NSString *ICVideoBackgroundDirectoryPath(void) {
    NSString *root = ICRootDirectoryPath();
    if (![root isEqualToString:@"/var/mobile/Library/IslandCanvas"]) return nil;
    NSString *library = [root stringByDeletingLastPathComponent];
    return [[library stringByAppendingPathComponent:@"Application Support"]
        stringByAppendingPathComponent:@"IslandCanvas/VideoBackground"];
}
static NSString *ICVBPhysical(NSString *p) {
    return [p hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:p] : p;
}
static int ICVBOpenOwnedChild(int parent, const char *name, BOOL create, BOOL privateMode) {
    int fd = openat(parent, name, O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
    if (fd < 0 && create && errno == ENOENT) {
        if (mkdirat(parent, name, 0700) == 0 || errno == EEXIST)
            fd = openat(parent, name, O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
    }
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !S_ISDIR(st.st_mode) ||
        (privateMode && (st.st_uid != geteuid() || (st.st_mode & 0077)))) {
        if (fd >= 0) close(fd); return -1;
    }
    return fd;
}
static BOOL ICVBOpenRoot(int *fdOut, NSError **error, BOOL create) {
    NSString *path = ICVideoBackgroundDirectoryPath();
    if (!path || !ICVBAllowedActor()) { if (error) *error = ICVBError(5, @"视频背景目录不可访问或当前进程无授权。"); return NO; }
    // /var is the known iOS alias for /private/var; never resolve untrusted links.
    int library = open("/private/var/mobile/Library", O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY);
    struct stat st;
    if (library < 0 || fstat(library, &st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid()) {
        if (library >= 0) close(library); if (error) *error = ICVBError(6, @"无法安全打开 mobile Library。"); return NO;
    }
    int support = ICVBOpenOwnedChild(library, "Application Support", create, NO); close(library);
    int island = support < 0 ? -1 : ICVBOpenOwnedChild(support, "IslandCanvas", create, YES);
    if (support >= 0) close(support);
    int root = island < 0 ? -1 : ICVBOpenOwnedChild(island, "VideoBackground", create, YES);
    if (island >= 0) close(island);
    if (root < 0) { if (error) *error = ICVBError(7, @"无法创建或验证 mobile 私有视频目录。"); return NO; }
    *fdOut = root; return YES;
}
static BOOL ICVBUUID(NSString *uuid) { return ICVBCanonicalID(uuid, NO) != nil; }
static BOOL ICVBFileOK(int fd, struct stat *st) {
    return fstat(fd, st) == 0 && S_ISREG(st->st_mode) && st->st_nlink == 1 && st->st_uid == geteuid() &&
        st->st_size > 0 && (uint64_t)st->st_size <= ICVBMaxBytes;
}
static BOOL ICVBWriteAll(int fd, const uint8_t *bytes, size_t count) {
    while (count) { ssize_t n = write(fd, bytes, count); if (n < 0 && errno == EINTR) continue; if (n <= 0) return NO; bytes += n; count -= (size_t)n; }
    return YES;
}
static NSArray *ICVBListLocked(int root) {
    NSMutableArray *a = [NSMutableArray array]; int duplicate = dup(root); if (duplicate < 0) return nil;
    DIR *dir = fdopendir(duplicate); if (!dir) { close(duplicate); return nil; }
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        if (!name || name.length != 40 || (![name hasSuffix:@".mp4"] && ![name hasSuffix:@".mov"] && ![name hasSuffix:@".png"])) continue;
        NSString *uuid = [name substringToIndex:36]; if (!ICVBUUID(uuid)) continue;
        int fd = openat(root, name.fileSystemRepresentation, O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
        struct stat st; BOOL ok = fd >= 0 && ICVBFileOK(fd,&st); if (fd >= 0) close(fd); if (!ok) continue;
        NSString *ext = [name substringFromIndex:37]; NSString *kind = [ext isEqualToString:@"mp4"] ? @"video" : ([ext isEqualToString:@"mov"] ? @"video" : @"image");
        [a addObject:@{@"id":uuid,@"filename":name,@"kind":kind,@"bytes":@(st.st_size)}];
    }
    closedir(dir);
    [a sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [x[@"id"] compare:y[@"id"]]; }];
    return [a copy];
}
NSArray<NSDictionary<NSString *, id> *> *ICVideoBackgroundListMaterials(void) {
    if (NSThread.isMainThread || !ICVBAllowedActor()) return nil;
    int root=-1; if (!ICVBOpenRoot(&root,NULL,NO)) return @[];
    NSArray *a = ICVBListLocked(root); close(root); return a ?: @[];
}
static NSURL *ICVBURLForID(int root, NSString *uuid) {
    if (!ICVBUUID(uuid)) return nil;
    NSArray *list = ICVBListLocked(root);
    for (NSDictionary *item in list) if ([item[@"id"] isEqualToString:uuid]) {
        NSString *path = [ICVideoBackgroundDirectoryPath() stringByAppendingPathComponent:item[@"filename"]];
        return [NSURL fileURLWithPath:path];
    }
    return nil;
}
NSURL *ICVideoBackgroundMaterialURL(NSString *identifier) {
    if (NSThread.isMainThread || !ICVBAllowedActor()) return nil;
    int root=-1; if (!ICVBOpenRoot(&root,NULL,NO)) return nil;
    NSURL *url = ICVBURLForID(root, identifier); close(root); return url;
}

// Import staging uses a private, O_EXCL file rooted under the owned library.
// The external security-scoped URL is held only during the bounded copy; all
// validation and AVFoundation access uses the staged immutable private copy.
static BOOL ICVBCopyURLToFD(NSURL *url, int output, NSError **error) {
    if (!url.isFileURL) { if(error)*error=ICVBError(10,@"请选择本地视频或图片文件。"); return NO; }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *path = ICVBPhysical(url.path);
    int input = open(path.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW_ANY);
    struct stat before,after;
    if(input<0 || !ICVBFileOK(input,&before)) { if(input>=0)close(input); if(scoped)[url stopAccessingSecurityScopedResource]; if(error)*error=ICVBError(11,@"文件非普通文件、含符号链接、为空或超过60 MiB。"); return NO; }
    uint8_t buf[65536]; NSUInteger total=0; BOOL ok=YES;
    for (;;) { ssize_t n=read(input,buf,sizeof(buf)); if(n<0&&errno==EINTR)continue; if(n<0){ok=NO;break;} if(!n)break;
        if((NSUInteger)n>ICVBMaxBytes-total || !ICVBWriteAll(output,buf,(size_t)n)){ok=NO;break;} total+=(NSUInteger)n; }
    if(fstat(input,&after)||before.st_dev!=after.st_dev||before.st_ino!=after.st_ino||before.st_size!=after.st_size||before.st_mtime!=after.st_mtime||total!=(NSUInteger)before.st_size)ok=NO;
    if(ok && fsync(output)!=0)ok=NO;
    close(input); if(scoped)[url stopAccessingSecurityScopedResource];
    if(!ok && error)*error=ICVBError(12,@"复制期间文件变化或暂存写入失败。"); return ok;
}
static BOOL ICVBPNGValid(NSURL *url);
static BOOL ICVBImageToPNG(NSURL *input, NSURL *output) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)input, NULL);
    if (!source) return NO;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    id wi = props[(id)kCGImagePropertyPixelWidth], hi = props[(id)kCGImagePropertyPixelHeight];
    double w = [wi respondsToSelector:@selector(doubleValue)] ? [wi doubleValue] : 0;
    double h = [hi respondsToSelector:@selector(doubleValue)] ? [hi doubleValue] : 0;
    BOOL bounded = isfinite(w) && isfinite(h) && w >= 1 && h >= 1 && w <= 3840 && h <= 3840 && w*h <= 8294400;
    CGImageRef image = bounded && CGImageSourceGetCount(source) > 0 ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    CFRelease(source);
    if (!image) return NO;
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)output, CFSTR("public.png"), 1, NULL);
    BOOL ok = destination != NULL;
    if (destination) { CGImageDestinationAddImage(destination, image, NULL); ok = CGImageDestinationFinalize(destination); CFRelease(destination); }
    CGImageRelease(image);
    return ok && ICVBPNGValid(output);
}
static BOOL ICVBPNGValid(NSURL *url) {
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL); if(!src)return NO;
    CFStringRef type = CGImageSourceGetType(src);
    BOOL ok=CGImageSourceGetCount(src)==1 && type && CFEqual(type, CFSTR("public.png")) && CGImageSourceGetStatus(src)==kCGImageStatusComplete;
    NSDictionary *props=CFBridgingRelease(CGImageSourceCopyProperties(src,NULL)); id w=props[(id)kCGImagePropertyPixelWidth], h=props[(id)kCGImagePropertyPixelHeight];
    if(![w isKindOfClass:NSNumber.class]||![h isKindOfClass:NSNumber.class])ok=NO;
    double wd=[w doubleValue], ht=[h doubleValue]; if(!isfinite(wd)||!isfinite(ht)||wd<1||ht<1||wd>3840||ht>3840||wd*ht>8294400)ok=NO;
    CGImageRef image=CGImageSourceCreateImageAtIndex(src,0,NULL); if(!image)ok=NO; if(image)CGImageRelease(image); CFRelease(src); return ok;
}
static BOOL ICVBValidateVideo(NSURL *url, NSString *extension, NSError **error) {
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
    dispatch_semaphore_t sem=dispatch_semaphore_create(0); __block BOOL tracksOK=NO; __block NSUInteger videoTrackCount=0;
    [asset loadValuesAsynchronouslyForKeys:@[@"tracks",@"duration"] completionHandler:^{ NSError *e=nil; NSArray *tracks=[asset tracksWithMediaType:AVMediaTypeVideo]; videoTrackCount=tracks.count; tracksOK=[asset statusOfValueForKey:@"tracks" error:&e]==AVKeyValueStatusLoaded && [asset statusOfValueForKey:@"duration" error:&e]==AVKeyValueStatusLoaded; dispatch_semaphore_signal(sem); }];
    if(dispatch_semaphore_wait(sem,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(60*NSEC_PER_SEC)))!=0 || !tracksOK){if(error)*error=ICVBError(13,@"视频轨道不可播放或读取超时。");return NO;}
    if(videoTrackCount!=1){if(error)*error=ICVBError(13,@"仅支持恰好包含一个视频轨道的 MP4/MOV；多轨或无视频轨道文件不受支持。");return NO;}
    CMTime t=asset.duration; double duration=CMTimeGetSeconds(t); if(!CMTIME_IS_NUMERIC(t)||!isfinite(duration)||duration<=0||duration>600){if(error)*error=ICVBError(14,@"视频时长须大于0且不超过600秒。");return NO;}
    AVAssetTrack *track=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject; CGSize size=CGSizeApplyAffineTransform(track.naturalSize,track.preferredTransform); double w=fabs(size.width),h=fabs(size.height);
    if(!isfinite(w)||!isfinite(h)||w<1||h<1||w>3840||h>3840||w*h>8294400){if(error)*error=ICVBError(15,@"视频画面尺寸超过3840×2160像素面积限制。");return NO;}
    if(![@[@"mov",@"mp4"] containsObject:extension]){if(error)*error=ICVBError(16,@"仅接受 MP4 或 MOV 视频。");return NO;}
    return YES;
}
static NSString *ICVBImportStaged(NSURL *source, NSError **error) {
    if(NSThread.isMainThread||!ICVBAllowedActor()){if(error)*error=ICVBError(17,@"导入仅允许授权的后台进程。");return nil;}
    int root=-1; if(!ICVBOpenRoot(&root,error,YES))return nil;
    NSString *sourceExt=source.pathExtension.lowercaseString;
    BOOL mp4=[sourceExt isEqualToString:@"mp4"]||[sourceExt isEqualToString:@"m4v"];
    BOOL mov=[sourceExt isEqualToString:@"mov"];
    NSString *stageExt=mp4?@"mp4":(mov?@"mov":@"img");
    NSString *temp=[NSString stringWithFormat:@".stage-%@.%@",NSUUID.UUID.UUIDString,stageExt];
    int out=openat(root,temp.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
    BOOL copied=out>=0&&ICVBCopyURLToFD(source,out,error); if(out>=0&&close(out))copied=NO;
    NSString *result=nil; NSURL *staged=[NSURL fileURLWithPath:[ICVideoBackgroundDirectoryPath() stringByAppendingPathComponent:temp]];
    NSString *finalExt=nil,*chosenStage=temp; BOOL valid=NO;
    if(copied&&(mp4||mov)){finalExt=mp4?@"mp4":@"mov";valid=ICVBValidateVideo(staged,finalExt,error);}
    else if(copied){
        if([sourceExt isEqualToString:@"png"]&&ICVBPNGValid(staged)){finalExt=@"png";valid=YES;}
        else {
            NSString *pngTemp=[NSString stringWithFormat:@".stage-%@.png",NSUUID.UUID.UUIDString];
            int pngFD=openat(root,pngTemp.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
            if(pngFD>=0){close(pngFD); NSURL *pngURL=[NSURL fileURLWithPath:[ICVideoBackgroundDirectoryPath() stringByAppendingPathComponent:pngTemp]];
                valid=ICVBImageToPNG(staged,pngURL); if(valid){struct stat st; if(lstat(ICVBPhysical(pngURL.path).fileSystemRepresentation,&st)||!S_ISREG(st.st_mode)||st.st_uid!=geteuid()||st.st_size<=0||(uint64_t)st.st_size>ICVBMaxBytes)valid=NO;}
                if(valid){chosenStage=pngTemp;finalExt=@"png";} else (void)unlinkat(root,pngTemp.fileSystemRepresentation,0);
            }
            if(!valid&&error)*error=ICVBError(18,@"无法解码或转换图片；要求尺寸≤3840×2160像素面积且文件≤60 MiB。");
        }
    }
    if(valid){NSString *uuid=NSUUID.UUID.UUIDString; NSString *name=[NSString stringWithFormat:@"%@.%@",uuid,finalExt];
        if(linkat(root,chosenStage.fileSystemRepresentation,root,name.fileSystemRepresentation,0)==0){(void)unlinkat(root,chosenStage.fileSystemRepresentation,0);(void)unlinkat(root,temp.fileSystemRepresentation,0);if(fsync(root)==0)result=uuid;else (void)unlinkat(root,name.fileSystemRepresentation,0);}
        if(!result&&error&&!*error)*error=ICVBError(20,@"提交素材失败；没有覆盖现有素材。");
    }
    if(!result){(void)unlinkat(root,temp.fileSystemRepresentation,0);if(![chosenStage isEqualToString:temp])(void)unlinkat(root,chosenStage.fileSystemRepresentation,0);}
    close(root); return result;
}
void ICVideoBackgroundImportURL(NSURL *url, ICVideoBackgroundImportCompletion completion) {
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSURL *snapshot=[url copy]; void (^cb)(NSString *,NSError *)=[completion copy];
    dispatch_async(ICVBQueue(), ^{@autoreleasepool{NSError *e=nil; NSString *identifier=ICVBImportStaged(snapshot,&e); if(scoped)[snapshot stopAccessingSecurityScopedResource]; dispatch_async(dispatch_get_main_queue(),^{if(cb)cb(identifier,e);});}});
}

BOOL ICVideoBackgroundDeleteMaterial(NSString *identifier, NSError **error) {
    if(error)*error=nil; if(NSThread.isMainThread||!ICVBAllowedActor()){if(error)*error=ICVBError(22,@"删除仅允许授权的后台进程。");return NO;}
    int root=-1;if(!ICVBOpenRoot(&root,error,NO))return NO; NSURL *url=ICVBURLForID(root,identifier); if(!url){close(root);if(error)*error=ICVBError(23,@"素材不存在或ID无效。");return NO;}
    NSString *name=url.lastPathComponent; struct stat st; int fd=openat(root,name.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW); BOOL safe=fd>=0&&ICVBFileOK(fd,&st);if(fd>=0)close(fd);
    if(!safe||unlinkat(root,name.fileSystemRepresentation,0)||fsync(root)){close(root);if(error)*error=ICVBError(24,@"素材删除失败或安全校验不通过。");return NO;} close(root);
    NSDictionary *settings=ICVideoBackgroundReadSettings(); if(settings&&[settings[@"selectedID"] isEqualToString:identifier]){NSError *e=nil;if(!ICVideoBackgroundWriteSettings(@{@"selectedID":@""},&e)){if(error)*error=ICVBError(25,@"文件已删除，但当前选择未能清除；重新选择不会影响其他设置。");return NO;}}
    return YES;
}
