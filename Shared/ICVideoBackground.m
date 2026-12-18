// SPDX-License-Identifier: MIT
#import "ICVideoBackground.h"
#import "ICVideoBudget.h"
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
static const uint64_t ICVBMaxImagePixels = 8294400u;
static const NSUInteger ICVBMaxGIFFrames = 40u;
static const uint64_t ICVBMaxGIFFramePixels = 2560000u;
static const uint64_t ICVBMaxGIFFullPixels = 10000000u;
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
    return @{@"enabled":@NO, @"selectedID":@"", @"selectedSharedID":@"", @"sharedSelectedID":@"",
        @"compactSelectedID":@"", @"expandedSelectedID":@"", @"selectedSideID":@"", @"sideEnabled":@NO,
        @"sharedBackground":@YES, @"shareBackground":@YES, @"opacity":@1.0,
        @"compactEnabled":@YES, @"expandedEnabled":@YES, @"fitMode":@0,
        @"hideWhenLocked":@YES, @"hideBlackPill":@YES};
}
static NSSet *ICVBSettingKeys(void) {
    static NSSet *keys; static dispatch_once_t once;
    dispatch_once(&once, ^{ keys = [NSSet setWithArray:@[@"enabled",@"selectedID",@"selectedSharedID",@"sharedSelectedID",
        @"compactSelectedID",@"expandedSelectedID",@"selectedSideID",@"sideEnabled",@"sharedBackground",@"shareBackground",@"opacity",@"compactEnabled",
        @"expandedEnabled",@"fitMode",@"hideWhenLocked",@"hideBlackPill",@"hideNotificationBackground"]]; });
    return keys;
}
static NSString *ICVBCanonicalID(id raw, BOOL emptyAllowed) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSString *s = raw;
    if (!s.length && emptyAllowed) return @"";
    NSUUID *u = s.length == 36 ? [[NSUUID alloc] initWithUUIDString:s] : nil;
    return u && [u.UUIDString isEqualToString:s] ? s : nil;
}
// Strict patches; tolerant read projection. Invalid/unrelated stored fields are
// never rewritten merely because another control changed.
static id ICVBSettingValue(NSString *key, id value) {
    if ([key hasSuffix:@"SelectedID"] || [@[@"selectedID",@"selectedSharedID",@"selectedSideID"] containsObject:key])
        return ICVBCanonicalID(value,YES);
    if ([key isEqual:@"opacity"]) {
        if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue])) return nil;
        return @(fmin(1,fmax(0,[value doubleValue])));
    }
    if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue]) ||
        ([value doubleValue] != 0 && [value doubleValue] != 1)) return nil;
    return [key isEqual:@"fitMode"] ? @([value integerValue]) : @([value boolValue]);
}
static NSString *ICVBCanonicalKey(NSString *key) {
    if ([key isEqual:@"selectedID"] || [key isEqual:@"sharedSelectedID"]) return @"selectedSharedID";
    if ([key isEqual:@"shareBackground"]) return @"sharedBackground";
    return key;
}
static NSDictionary *ICVBChanges(NSDictionary *patch) {
    if (![patch isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *changes=[NSMutableDictionary dictionary];
    for (id key in patch) {
        if (![key isKindOfClass:NSString.class] || ![ICVBSettingKeys() containsObject:key]) return nil;
        id value=ICVBSettingValue(key,patch[key]); if (!value) return nil;
        NSString *canonical=ICVBCanonicalKey(key);
        if (changes[canonical] && ![changes[canonical] isEqual:value]) return nil;
        changes[canonical]=value;
    }
    return [changes copy];
}
static NSDictionary *ICVBNormalize(NSDictionary *raw) {
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *result=[ICVideoBackgroundDefaults() mutableCopy];
    for (NSString *key in ICVideoBackgroundDefaults()) {
        if (![ICVBCanonicalKey(key) isEqual:key]) continue;
        id value=ICVBSettingValue(key,raw[key]);
        if (value) result[key]=value;
    }
    // Canonical keys win. Legacy aliases are read-only compatibility inputs.
    for (NSString *key in @[@"sharedSelectedID",@"selectedID",@"shareBackground"]) {
        NSString *canonical=ICVBCanonicalKey(key);
        if (ICVBSettingValue(canonical,raw[canonical])) continue;
        id value=ICVBSettingValue(key,raw[key]);
        if (value) { result[canonical]=value; if ([canonical isEqual:@"selectedSharedID"]) break; }
    }
    // Sharing fallback is independent of selection fallback.
    if (!ICVBSettingValue(@"sharedBackground",raw[@"sharedBackground"])) {
        id value=ICVBSettingValue(@"shareBackground",raw[@"shareBackground"]);
        if (value) result[@"sharedBackground"]=value;
    }
    result[@"shareBackground"]=result[@"sharedBackground"];
    result[@"sharedSelectedID"]=result[@"selectedID"]=result[@"selectedSharedID"];
    return [result copy];
}
static BOOL ICVBAllowedActor(void) { return ICDecorationsCanAccessSource(); }
static BOOL ICVBSync(void) {
    return CFPreferencesSynchronize((__bridge CFStringRef)ICVideoBackgroundDomain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
}
// NULL is ambiguous. Require both no reported keys and a securely verified
// absent plist or a bounded, valid empty dictionary on disk; never an error.
static BOOL ICVBEmptyDomainOnDisk(void) {
    int parent=open("/private/var/mobile/Library/Preferences",O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY);
    struct stat st;
    if (parent<0) return NO;
    BOOL owned=fstat(parent,&st)==0 && S_ISDIR(st.st_mode) && st.st_uid==geteuid();
    int status=owned?fstatat(parent,"com.jsxl.islandcanvas.videobackground.plist",&st,AT_SYMLINK_NOFOLLOW):0;
    int saved=errno;
    if (owned && status<0 && saved==ENOENT) { close(parent); return YES; }
    int fd=owned && status==0 ? openat(parent,"com.jsxl.islandcanvas.videobackground.plist",O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW) : -1;
    close(parent);
    struct stat after;
    BOOL safe=fd>=0 && fstat(fd,&after)==0 && S_ISREG(after.st_mode) && after.st_uid==geteuid() &&
        after.st_nlink==1 && !(after.st_mode&0022) && after.st_size>0 && after.st_size<=1048576 &&
        after.st_dev==st.st_dev && after.st_ino==st.st_ino;
    NSMutableData *data=safe?[NSMutableData dataWithLength:(NSUInteger)after.st_size]:nil;
    NSUInteger count=0;
    while (safe && count<data.length) {
        ssize_t n=read(fd,(uint8_t *)data.mutableBytes+count,data.length-count);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) { safe=NO; break; } count+=(NSUInteger)n;
    }
    struct stat end;
    safe=safe && fstat(fd,&end)==0 && end.st_size==after.st_size && end.st_mtime==after.st_mtime;
    if (fd>=0) close(fd);
    id plist=safe?[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL]:nil;
    return [plist isKindOfClass:NSDictionary.class] && [plist count]==0;
}
static NSDictionary *ICVBReadRawLocked(void) {
    if (!ICVBSync()) return nil;
    CFDictionaryRef copied=CFPreferencesCopyMultiple(NULL,(__bridge CFStringRef)ICVideoBackgroundDomain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (copied) {
        id raw=CFBridgingRelease(copied);
        return [raw isKindOfClass:NSDictionary.class] ? [raw copy] : nil;
    }
    CFArrayRef keys=CFPreferencesCopyKeyList((__bridge CFStringRef)ICVideoBackgroundDomain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    BOOL noKeys=!keys || CFArrayGetCount(keys)==0;
    if (keys) CFRelease(keys);
    return noKeys && ICVBEmptyDomainOnDisk() ? @{} : nil;
}
NSDictionary *ICVideoBackgroundReadSettings(void) {
    if (NSThread.isMainThread || !ICVBAllowedActor()) return nil;
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *snapshot=ICVBNormalize(ICVBReadRawLocked());
    pthread_mutex_unlock(&ICVBSettingsLock);
    return snapshot;
}
// Caller owns the lock. Persist only explicit canonical patch keys. Roll back
// just those keys on failure; unknown values, aliases and legacy speed survive.
static BOOL ICVBWriteChangesLocked(NSDictionary *changes, NSDictionary *raw, NSError **error) {
    NSMutableDictionary *delta=[NSMutableDictionary dictionary];
    for (NSString *key in changes) if (![raw[key] isEqual:changes[key]]) delta[key]=changes[key];
    if (!delta.count) return YES;
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)delta,NULL,
        (__bridge CFStringRef)ICVideoBackgroundDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    BOOL ok=ICVBSync();
    NSDictionary *saved=ok?ICVBReadRawLocked():nil;
    for (NSString *key in delta) if (![saved[key] isEqual:delta[key]]) ok=NO;
    if (!ok) {
        NSMutableDictionary *restore=[NSMutableDictionary dictionary];
        NSMutableArray *remove=[NSMutableArray array];
        for (NSString *key in delta) { if (raw[key]) restore[key]=raw[key]; else [remove addObject:key]; }
        CFPreferencesSetMultiple((__bridge CFDictionaryRef)restore,(__bridge CFArrayRef)remove,
            (__bridge CFStringRef)ICVideoBackgroundDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
        BOOL restored=ICVBSync();
        if (error) *error=ICVBError(4,restored?@"视频背景配置保存失败；已尝试恢复原值，请重新读取。":@"视频背景配置同步失败，恢复也未能确认；请重新读取后重试。");
        return NO;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)ICVideoBackgroundChangedNotification,NULL,NULL,true);
    return YES;
}
BOOL ICVideoBackgroundWriteSettings(NSDictionary *patch, NSError **error) {
    if (error) *error=nil;
    if (NSThread.isMainThread || !ICVBAllowedActor()) {
        if (error) *error=ICVBError(1,@"视频背景设置仅允许 mobile 身份的 Preferences/SpringBoard 在后台读写。"); return NO;
    }
    NSDictionary *changes=ICVBChanges(patch);
    if (!changes) { if (error) *error=ICVBError(2,@"配置字段、UUID、别名或值类型无效。"); return NO; }
    if (!changes.count) return YES;
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *raw=ICVBReadRawLocked();
    BOOL ok=raw && ICVBWriteChangesLocked(changes,raw,error);
    pthread_mutex_unlock(&ICVBSettingsLock);
    if (!raw && error) *error=ICVBError(3,@"无法读取现有配置；已取消以避免覆盖。");
    return ok;
}
NSString *ICVideoBackgroundSelectionKeyForScope(ICVideoBackgroundScope scope, BOOL shared) {
    if (scope < ICVideoBackgroundLibraryScopeShared || scope > ICVideoBackgroundLibraryScopeSide) return @"";
    if (shared || scope == ICVideoBackgroundLibraryScopeShared) return @"selectedSharedID";
    switch (scope) {
        case ICVideoBackgroundLibraryScopeCompact: return @"compactSelectedID";
        case ICVideoBackgroundLibraryScopeExpanded: return @"expandedSelectedID";
        case ICVideoBackgroundLibraryScopeSide: return @"selectedSideID";
        default: return @"";
    }
}
NSString *ICVideoBackgroundSelectedIDForScope(NSDictionary<NSString *,id> *settings, ICVideoBackgroundScope scope) {
    if (![settings isKindOfClass:NSDictionary.class] || scope < ICVideoBackgroundLibraryScopeShared || scope > ICVideoBackgroundLibraryScopeSide) return nil;
    NSString *key = ICVideoBackgroundSelectionKeyForScope(scope,[settings[@"sharedBackground"] boolValue]);
    id value = settings[key]; return [value isKindOfClass:NSString.class] ? value : nil;
}

NSString *ICVideoBackgroundDirectoryPath(void) {
    NSString *root = ICRootDirectoryPath();
    if (![root isEqualToString:@"/var/mobile/Library/IslandCanvas"]) return nil;
    NSString *library = [root stringByDeletingLastPathComponent];
    return [[library stringByAppendingPathComponent:@"Application Support"] stringByAppendingPathComponent:@"IslandCanvas/VideoBackground"];
}
static NSString *ICVBPathForScope(ICVideoBackgroundScope scope) {
    if (scope < ICVideoBackgroundLibraryScopeShared || scope > ICVideoBackgroundLibraryScopeSide) return nil;
    ICVideoBackgroundLibraryScope actual = scope;
    NSString *base = ICVideoBackgroundDirectoryPath();
    if (!base || actual == ICVideoBackgroundLibraryScopeShared) return base;
    NSString *folder = actual == ICVideoBackgroundLibraryScopeCompact ? @"Compact" :
        (actual == ICVideoBackgroundLibraryScopeExpanded ? @"Expanded" : @"Side");
    return [base stringByAppendingPathComponent:folder];
}
static NSString *ICVBPhysical(NSString *p) { return [p hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:p] : p; }
static int ICVBOpenOwnedChild(int parent, const char *name, BOOL create, BOOL privateMode) {
    int fd = openat(parent,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
    if (fd < 0 && create && errno == ENOENT && (mkdirat(parent,name,0700) == 0 || errno == EEXIST))
        fd = openat(parent,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
    struct stat st;
    if (fd < 0 || fstat(fd,&st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid() ||
        (privateMode && (st.st_mode & 0077))) { if (fd >= 0) close(fd); return -1; }
    return fd;
}
static BOOL ICVBOpenRoot(ICVideoBackgroundScope scope, int *fdOut, NSError **error, BOOL create) {
    NSString *path = ICVideoBackgroundDirectoryPath();
    if (!path || !ICVBAllowedActor() || scope < ICVideoBackgroundLibraryScopeShared || scope > ICVideoBackgroundLibraryScopeSide) {
        if(error)*error=ICVBError(5,@"视频背景目录不可访问或当前进程无授权。"); return NO;
    }
    int library = open("/private/var/mobile/Library",O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY);
    struct stat st;
    if (library < 0 || fstat(library,&st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid()) {
        if(library>=0)close(library); if(error)*error=ICVBError(6,@"无法安全打开 mobile Library。"); return NO;
    }
    int support = ICVBOpenOwnedChild(library,"Application Support",create,NO); close(library);
    int island = support < 0 ? -1 : ICVBOpenOwnedChild(support,"IslandCanvas",create,YES);
    if(support>=0)close(support);
    int root = island < 0 ? -1 : ICVBOpenOwnedChild(island,"VideoBackground",create,YES);
    if(island>=0)close(island);
    if(root>=0 && scope != ICVideoBackgroundScopeShared) {
        const char *child = scope == ICVideoBackgroundLibraryScopeCompact ? "Compact" :
            (scope == ICVideoBackgroundLibraryScopeExpanded ? "Expanded" : "Side");
        int scoped = ICVBOpenOwnedChild(root,child,create,YES); close(root); root=scoped;
    }
    if(root<0){if(error)*error=ICVBError(7,@"无法创建或验证 mobile 私有视频目录。");return NO;}
    *fdOut=root; return YES;
}
NSString *ICVideoBackgroundDirectoryPathForScope(ICVideoBackgroundScope scope) {
    int root = -1;
    if (NSThread.isMainThread || !ICVBOpenRoot(scope,&root,NULL,YES)) return nil;
    close(root); return ICVBPathForScope(scope);
}
static BOOL ICVBUUID(NSString *uuid) { return ICVBCanonicalID(uuid,NO)!=nil; }
static BOOL ICVBFileOK(int fd, struct stat *st) {
    return fstat(fd,st)==0 && S_ISREG(st->st_mode) && st->st_nlink == 1 && st->st_uid==geteuid() &&
        st->st_size>0 && (uint64_t)st->st_size<=ICVBMaxBytes;
}
static BOOL ICVBWriteAll(int fd,const uint8_t *bytes,size_t count) {
    while(count){ssize_t n=write(fd,bytes,count);if(n<0&&errno==EINTR)continue;if(n<=0)return NO;bytes+=n;count-=(size_t)n;}return YES;
}
static NSArray *ICVBListLocked(int root) {
    NSMutableArray *items=[NSMutableArray array]; int dupFD=dup(root); if(dupFD<0)return nil;
    DIR *dir=fdopendir(dupFD);if(!dir){close(dupFD);return nil;} struct dirent *entry;
    while((entry=readdir(dir))){
        NSString *name=[NSString stringWithUTF8String:entry->d_name];
        if(!name||name.length<40||name.length>41)continue;
        NSString *ext=name.pathExtension.lowercaseString;
        if(![@[@"png",@"mp4",@"mov",@"m4v",@"gif"] containsObject:ext])continue;
        NSString *uuid=[name substringToIndex:36]; if(!ICVBUUID(uuid))continue;
        int fd=openat(root,name.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
        struct stat st; BOOL ok=fd>=0&&ICVBFileOK(fd,&st); if(fd>=0)close(fd); if(!ok)continue;
        NSString *kind=([@[@"mp4",@"mov",@"m4v"] containsObject:ext])?@"video":([ext isEqual:@"gif"]?@"animated-image":@"image");
        [items addObject:@{@"id":uuid,@"filename":name,@"kind":kind,@"bytes":@(st.st_size)}];
    }
    closedir(dir);[items sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [a[@"id"] compare:b[@"id"]];}];return [items copy];
}
static NSURL *ICVBURLForID(int root,NSString *uuid,NSString *directory) {
    if(!ICVBUUID(uuid)||!directory)return nil;
    // A fixed number of probes, independent of library size. Never enumerate
    // or sort the full library for a thumbnail, host change or validation.
    for (NSString *ext in @[@"mp4",@"mov",@"m4v",@"png",@"gif"]) {
        NSString *name = [uuid stringByAppendingPathExtension:ext];
        int fd = openat(root,name.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
        if (fd < 0) continue;
        struct stat st; BOOL valid = ICVBFileOK(fd,&st) && !(st.st_mode & 0022); close(fd);
        if (valid) return [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:name]];
    }
    return nil;
}
NSArray<NSDictionary<NSString *,id> *> *ICVideoBackgroundListMaterials(ICVideoBackgroundLibraryScope scope) {
    if(NSThread.isMainThread||!ICVBAllowedActor())return nil;
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,NULL,NO))return @[];
    NSArray *items=ICVBListLocked(root);close(root);return items?:@[];
}
NSURL *ICVideoBackgroundMaterialURL(ICVideoBackgroundLibraryScope scope,NSString *identifier) {
    if(NSThread.isMainThread||!ICVBAllowedActor())return nil;
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,NULL,NO))return nil;
    NSURL *url=ICVBURLForID(root,identifier,ICVBPathForScope(scope));close(root);return url;
}

static BOOL ICVBCopyURLToFD(NSURL *url,int output,NSError **error) {
    if(!url.isFileURL){if(error)*error=ICVBError(10,@"请选择本地视频或图片文件。");return NO;}
    BOOL scoped=[url startAccessingSecurityScopedResource]; NSString *path=ICVBPhysical(url.path);
    int input=open(path.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW_ANY);struct stat before,after;
    if(input<0||!ICVBFileOK(input,&before)){if(input>=0)close(input);if(scoped)[url stopAccessingSecurityScopedResource];if(error)*error=ICVBError(11,@"文件非普通文件、含符号链接、为空或超过60 MiB。");return NO;}
    uint8_t buf[65536];NSUInteger total=0;BOOL ok=YES;
    for(;;){ssize_t n=read(input,buf,sizeof(buf));if(n<0&&errno==EINTR)continue;if(n<0){ok=NO;break;}if(!n)break;if((NSUInteger)n>ICVBMaxBytes-total||!ICVBWriteAll(output,buf,(size_t)n)){ok=NO;break;}total+=(NSUInteger)n;}
    if(fstat(input,&after)||before.st_dev!=after.st_dev||before.st_ino!=after.st_ino||before.st_size!=after.st_size||before.st_mtime!=after.st_mtime||total!=(NSUInteger)before.st_size)ok=NO;
    if(ok&&fsync(output)!=0)ok=NO;close(input);if(scoped)[url stopAccessingSecurityScopedResource];
    if(!ok&&error)*error=ICVBError(12,@"复制期间文件变化或暂存写入失败。");return ok;
}
static BOOL ICVBImageBounds(CGImageSourceRef source,BOOL gif,NSError **error) {
    size_t count=CGImageSourceGetCount(source); if(!count){if(error)*error=ICVBError(18,@"图片没有可解码帧。");return NO;}
    if(gif&&(count>ICVBMaxGIFFrames)){if(error)*error=ICVBError(18,@"GIF帧数超过40帧安全上限。");return NO;}
    if(!gif&&count!=1){if(error)*error=ICVBError(18,@"静态图片包含多个帧；仅支持单帧静态图片或受限GIF。");return NO;}
    uint64_t total=0;
    for(size_t i=0;i<count;i++){
        NSDictionary *p=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,i,NULL));
        id wi=p[(id)kCGImagePropertyPixelWidth],hi=p[(id)kCGImagePropertyPixelHeight];
        if(![wi respondsToSelector:@selector(unsignedLongLongValue)]||![hi respondsToSelector:@selector(unsignedLongLongValue)])return NO;
        uint64_t w=[wi unsignedLongLongValue],h=[hi unsignedLongLongValue];
        if(!w||!h||w>3840||h>3840||w>UINT64_MAX/h)return NO;
        uint64_t pixels=w*h;
        if(gif){if(w>1600||h>1600||pixels>ICVBMaxGIFFramePixels||pixels>ICVBMaxGIFFullPixels-total)return NO;}
        else if(pixels>ICVBMaxImagePixels)return NO;
        total+=pixels;
    }
    return YES;
}
static BOOL ICVBGIFValid(NSURL *url,NSError **error) {
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);if(!src)return NO;
    CFStringRef type=CGImageSourceGetType(src);BOOL ok=type&&CFEqual(type,CFSTR("com.compuserve.gif"))&&ICVBImageBounds(src,YES,error);
    size_t count=ok?CGImageSourceGetCount(src):0;
    for(size_t i=0;ok&&i<count;i++){
        CGImageRef frame=CGImageSourceCreateThumbnailAtIndex(src,i,(__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(id)kCGImageSourceThumbnailMaxPixelSize:@1600});
        if(!frame)ok=NO; if(frame)CGImageRelease(frame);
    }
    if(ok&&CGImageSourceGetStatus(src)!=kCGImageStatusComplete)ok=NO;CFRelease(src);
    if(!ok&&error&&!*error)*error=ICVBError(18,@"GIF无法完整解码或超出帧/像素/内存限制。");return ok;
}
static BOOL ICVBPNGValid(NSURL *url) {
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)url,NULL);if(!src)return NO;
    CFStringRef type=CGImageSourceGetType(src);BOOL ok=type&&CFEqual(type,CFSTR("public.png"))&&CGImageSourceGetStatus(src)==kCGImageStatusComplete&&ICVBImageBounds(src,NO,NULL);
    CGImageRef image=ok?CGImageSourceCreateImageAtIndex(src,0,NULL):NULL;if(!image)ok=NO;if(image)CGImageRelease(image);CFRelease(src);return ok;
}
static BOOL ICVBImageToPNG(NSURL *input,NSURL *output,NSError **error) {
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)input,NULL);if(!src)return NO;
    CFStringRef type=CGImageSourceGetType(src);BOOL accepted=NO;
    for(NSString *uti in @[@"public.jpeg",@"public.heic",@"public.heif",@"org.webmproject.webp",@"public.tiff",@"com.microsoft.bmp",@"public.png"])
        if(type&&CFStringCompare(type,(__bridge CFStringRef)uti,0)==kCFCompareEqualTo){accepted=YES;break;}
    BOOL bounded=accepted&&ICVBImageBounds(src,NO,error)&&CGImageSourceGetStatus(src)==kCGImageStatusComplete;
    CGImageRef image=bounded?CGImageSourceCreateImageAtIndex(src,0,NULL):NULL;CFRelease(src);if(!image)return NO;
    CGImageDestinationRef dst=CGImageDestinationCreateWithURL((__bridge CFURLRef)output,CFSTR("public.png"),1,NULL);
    BOOL ok=dst!=NULL;if(dst){CGImageDestinationAddImage(dst,image,NULL);ok=CGImageDestinationFinalize(dst);CFRelease(dst);}CGImageRelease(image);
    if(!ok||!ICVBPNGValid(output)){if(error&&!*error)*error=ICVBError(18,@"图片无法解码或转换；尺寸≤3840×3840且总像素≤8,294,400。");return NO;}return YES;
}
static BOOL ICVBValidateVideo(NSURL *url,NSString *extension,NSError **error) {
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
    dispatch_semaphore_t sem=dispatch_semaphore_create(0);__block BOOL tracksOK=NO;__block NSUInteger count=0;
    [asset loadValuesAsynchronouslyForKeys:@[@"tracks",@"duration"] completionHandler:^{NSError *e=nil;count=[[asset tracksWithMediaType:AVMediaTypeVideo] count];tracksOK=[asset statusOfValueForKey:@"tracks" error:&e]==AVKeyValueStatusLoaded&&[asset statusOfValueForKey:@"duration" error:&e]==AVKeyValueStatusLoaded;dispatch_semaphore_signal(sem);}];
    if(dispatch_semaphore_wait(sem,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(60*NSEC_PER_SEC)))||!tracksOK){if(error)*error=ICVBError(13,@"视频轨道不可播放或读取超时。");return NO;}
    if(count!=1||!asset.playable){if(error)*error=ICVBError(13,@"仅支持恰好包含一个视频轨道的 MP4/MOV/M4V 文件。");return NO;}
    double duration=CMTimeGetSeconds(asset.duration);if(!CMTIME_IS_NUMERIC(asset.duration)||!isfinite(duration)||duration<=0||duration>600){if(error)*error=ICVBError(14,@"视频时长须大于0且不超过600秒。");return NO;}
    AVAssetTrack *track=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;CGSize size=CGSizeApplyAffineTransform(track.naturalSize,track.preferredTransform);
    double w=fabs(size.width),h=fabs(size.height);if(!isfinite(w)||!isfinite(h)||w<1||h<1||w>3840||h>3840||w*h>ICVBMaxImagePixels){if(error)*error=ICVBError(15,@"视频画面尺寸超过3840×2160像素面积限制。");return NO;}
    if(![@[@"mp4",@"mov",@"m4v"] containsObject:extension]){if(error)*error=ICVBError(16,@"仅接受 MP4、MOV 或 M4V 视频。");return NO;}return YES;
}
// SPDX-License-Identifier: MIT
// Import-time derivative only: never transcode on a SpringBoard layout path.
// The picker source remains unchanged. A failed export never commits a partial file.
static BOOL ICVBOptimizeMovie(NSURL *input, NSURL *output, BOOL *converted, NSError **error) {
    *converted = NO;
    AVURLAsset *source = [AVURLAsset URLAssetWithURL:input options:nil];
    AVAssetTrack *track = [source tracksWithMediaType:AVMediaTypeVideo].firstObject;
    CGSize size = track.naturalSize;
    if (!track || !isfinite(size.width) || !isfinite(size.height) || size.width<1 || size.height<1) return NO;
    if (!ICVBUseProxy(size.width,size.height,track.nominalFrameRate)) return YES;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Preferences"]) return NO;
    AVMutableComposition *silent = [AVMutableComposition composition];
    AVMutableCompositionTrack *video = [silent addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    CMTimeRange range = track.timeRange;
    if (!CMTIMERANGE_IS_VALID(range) || ![video insertTimeRange:range ofTrack:track atTime:kCMTimeZero error:error]) return NO;
    CGRect rect = CGRectApplyAffineTransform((CGRect){CGPointZero,size},track.preferredTransform);
    if (!isfinite(rect.size.width) || !isfinite(rect.size.height) || rect.size.width<1 || rect.size.height<1) return NO;
    CGFloat scale = MIN(1,MIN(640/MAX(rect.size.width,rect.size.height),480/MIN(rect.size.width,rect.size.height)));
    CGSize renderSize = CGSizeMake(MAX(2,2*floor(rect.size.width*scale/2)),MAX(2,2*floor(rect.size.height*scale/2)));
    AVMutableVideoComposition *layout = [AVMutableVideoComposition videoComposition];
    layout.renderSize = renderSize;
    int fps = track.nominalFrameRate > 0 && track.nominalFrameRate < 24 ? MAX(1,(int)round(track.nominalFrameRate)) : 24;
    layout.frameDuration = CMTimeMake(1,fps);
    AVMutableVideoCompositionLayerInstruction *layer = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:video];
    CGAffineTransform origin = CGAffineTransformConcat(track.preferredTransform,CGAffineTransformMakeTranslation(-rect.origin.x,-rect.origin.y));
    [layer setTransform:CGAffineTransformConcat(origin,CGAffineTransformMakeScale(scale,scale)) atTime:kCMTimeZero];
    AVMutableVideoCompositionInstruction *instruction = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
    instruction.timeRange = CMTimeRangeMake(kCMTimeZero,silent.duration);
    instruction.layerInstructions = @[layer]; layout.instructions = @[instruction];
    AVAssetExportSession *exporter = [[AVAssetExportSession alloc] initWithAsset:silent presetName:AVAssetExportPresetHighestQuality];
    if (![exporter.supportedFileTypes containsObject:AVFileTypeMPEG4]) return NO;
    exporter.videoComposition = layout; exporter.outputFileType = AVFileTypeMPEG4;
    exporter.outputURL = output; exporter.fileLengthLimit = ICVBMaxBytes;
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    [exporter exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(finished); }];
    if (dispatch_semaphore_wait(finished,dispatch_time(DISPATCH_TIME_NOW,180LL*NSEC_PER_SEC))) {
        [exporter cancelExport]; if (error) *error = ICVBError(27,@"视频优化超时，请使用更短的视频。"); return NO;
    }
    if (exporter.status != AVAssetExportSessionStatusCompleted || !ICVBValidateVideo(output,@"mp4",error)) {
        if (error && !*error) *error = exporter.error ?: ICVBError(27,@"无法生成低负载视频，请改用较短的 MP4。");
        return NO;
    }
    struct stat st;
    int fd = open(ICVBPhysical(output.path).fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW_ANY);
    BOOL ok = fd>=0 && ICVBFileOK(fd,&st) && fchmod(fd,0600)==0;
    if (fd>=0) close(fd);
    *converted = ok; return ok;
}
static BOOL ICVBExtensionAllowed(NSString *ext) {
    return [@[@"png",@"jpg",@"jpeg",@"heic",@"heif",@"webp",@"tiff",@"tif",@"bmp",@"gif",@"mp4",@"mov",@"m4v"] containsObject:ext];
}
static NSString *ICVBImportStaged(NSURL *source,ICVideoBackgroundScope scope,NSError **error) {
    if(NSThread.isMainThread||!ICVBAllowedActor()){if(error)*error=ICVBError(17,@"导入仅允许授权的后台进程。");return nil;}
    NSString *ext=source.pathExtension.lowercaseString;if(!ICVBExtensionAllowed(ext)){if(error)*error=ICVBError(17,@"文件扩展名不在支持列表内。");return nil;}
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,error,YES))return nil;
    NSString *directory=ICVBPathForScope(scope);
    NSString *stage=[NSString stringWithFormat:@".stage-%@.%@",NSUUID.UUID.UUIDString,ext];
    int out=openat(root,stage.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
    BOOL copied=out>=0&&ICVBCopyURLToFD(source,out,error);if(out>=0&&close(out))copied=NO;
    NSURL *staged=[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:stage]];
    NSString *finalExt=nil,*chosenStage=stage;BOOL valid=NO;NSString *result=nil;
    if(copied&&[@[@"mp4",@"mov",@"m4v"] containsObject:ext]){
        valid=ICVBValidateVideo(staged,ext,error); finalExt=ext;
        if (valid) {
            NSString *proxy = [NSString stringWithFormat:@".stage-%@.mp4",NSUUID.UUID.UUIDString];
            NSURL *output = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:proxy]];
            BOOL converted = NO;
            valid = ICVBOptimizeMovie(staged,output,&converted,error);
            if (valid && converted) { chosenStage=proxy; finalExt=@"mp4"; }
            else if (!valid) (void)unlinkat(root,proxy.fileSystemRepresentation,0);
        }
    }
    else if(copied&&[ext isEqual:@"gif"]){valid=ICVBGIFValid(staged,error);finalExt=@"gif";}
    else if(copied){
        NSString *pngStage=[NSString stringWithFormat:@".stage-%@.png",NSUUID.UUID.UUIDString];
        int pngFD=openat(root,pngStage.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
        if(pngFD>=0){close(pngFD);NSURL *pngURL=[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:pngStage]];
            valid=ICVBImageToPNG(staged,pngURL,error);struct stat st;
            if(valid&&(lstat(ICVBPhysical(pngURL.path).fileSystemRepresentation,&st)||!S_ISREG(st.st_mode)||st.st_uid!=geteuid()||st.st_nlink!=1||st.st_size<=0||(uint64_t)st.st_size>ICVBMaxBytes))valid=NO;
            if(valid){chosenStage=pngStage;finalExt=@"png";}else (void)unlinkat(root,pngStage.fileSystemRepresentation,0);
        }
    }
    if(valid){NSString *uuid=NSUUID.UUID.UUIDString;NSString *name=[NSString stringWithFormat:@"%@.%@",uuid,finalExt];
        if(linkat(root,chosenStage.fileSystemRepresentation,root,name.fileSystemRepresentation,0)==0){(void)unlinkat(root,chosenStage.fileSystemRepresentation,0);if(![chosenStage isEqual:stage])(void)unlinkat(root,stage.fileSystemRepresentation,0);if(fsync(root)==0)result=uuid;else(void)unlinkat(root,name.fileSystemRepresentation,0);}
        if(!result&&error&&!*error)*error=ICVBError(20,@"提交素材失败；没有覆盖现有素材。");
    }
    if(!result){(void)unlinkat(root,stage.fileSystemRepresentation,0);if(![chosenStage isEqual:stage])(void)unlinkat(root,chosenStage.fileSystemRepresentation,0);}
    close(root);return result;
}
void ICVideoBackgroundImportURL(NSURL *url,ICVideoBackgroundLibraryScope scope,ICVideoBackgroundImportCompletion completion) {
    BOOL scoped=[url startAccessingSecurityScopedResource];NSURL *stable=[url copy];ICVideoBackgroundImportCompletion callback=[completion copy];
    dispatch_async(ICVBQueue(),^{@autoreleasepool{NSError *error=nil;NSString *identifier=ICVBImportStaged(stable,scope,&error);if(scoped)[stable stopAccessingSecurityScopedResource];dispatch_async(dispatch_get_main_queue(),^{if(callback)callback(identifier,error);});}});
}
BOOL ICVideoBackgroundDeleteMaterial(ICVideoBackgroundLibraryScope scope,NSString *identifier,NSError **error) {
    if(error)*error=nil;if(NSThread.isMainThread||!ICVBAllowedActor()){if(error)*error=ICVBError(22,@"删除仅允许授权的后台进程。");return NO;}
    int root=-1;
    if(!ICVBOpenRoot(scope,&root,error,NO))return NO;
    NSURL *url=ICVBURLForID(root,identifier,ICVBPathForScope(scope));
    if(!url){close(root);if(error)*error=ICVBError(23,@"素材不存在或ID无效。");return NO;}
    NSString *name=url.lastPathComponent;struct stat st;int fd=openat(root,name.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
    BOOL safe=fd>=0&&ICVBFileOK(fd,&st);if(fd>=0)close(fd);
    pthread_mutex_lock(&ICVBSettingsLock);
    NSDictionary *raw=ICVBReadRawLocked();
    if (!raw) {
        pthread_mutex_unlock(&ICVBSettingsLock); close(root);
        if (error) *error=ICVBError(25,@"无法读取当前选择；未删除素材。"); return NO;
    }
    if(!safe||unlinkat(root,name.fileSystemRepresentation,0)||fsync(root)){
        pthread_mutex_unlock(&ICVBSettingsLock); close(root);
        if(error)*error=ICVBError(24,@"素材删除失败或安全校验不通过；请重新读取素材库。");return NO;
    }
    close(root);
    NSString *key=ICVideoBackgroundSelectionKeyForScope(scope,NO);
    // Compare and clear only this physical library's selection under the same
    // settings lock. An unselected deletion must not clear any other selection.
    BOOL ok=YES;
    if ([ICVBNormalize(raw)[key] isEqual:identifier])
        ok=ICVBWriteChangesLocked(@{key:@""},raw,error);
    pthread_mutex_unlock(&ICVBSettingsLock);
    if (!ok && error) *error=ICVBError(25,@"文件已删除，但当前选择未能清除；请重新读取后选择素材。");
    return ok;
}
