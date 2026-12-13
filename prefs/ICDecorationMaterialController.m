// SPDX-License-Identifier: MIT
#import "ICDecorationMaterialController.h"
#import "../Shared/ICDecorationMedia.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICShared.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>
#import <notify.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdlib.h>
#import <stdint.h>
#import <math.h>

static dispatch_queue_t ICDMMaterialQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.jsxl.islandcanvas.decorations.materials", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
static NSError *ICDMMaterialError(NSString *message) {
    return [NSError errorWithDomain:ICDecorationsDomain code:20 userInfo:@{NSLocalizedDescriptionKey:message}];
}
// Only canonicalize known OS aliases, never resolve provider-controlled symlinks.
static NSString *ICDMPhysicalPath(NSString *path) {
    if ([path hasPrefix:@"/var/"] || [path hasPrefix:@"/tmp/"])
        return [@"/private" stringByAppendingString:path];
    return path;
}

// BEGIN PORTABLE DECORATION EXTERNAL READER
static size_t ICDMByteRoom(size_t length, size_t incoming) {
    const size_t limit = 30u * 1024u * 1024u;
    return length <= limit && incoming <= limit - length;
}
static int ICDMExternalStat(const struct stat *st) {
    return S_ISREG(st->st_mode) && st->st_nlink == 1 && st->st_uid == geteuid() &&
        st->st_size > 0 && (uint64_t)st->st_size <= 30u * 1024u * 1024u;
}
static int ICDMExternalSame(const struct stat *a, const struct stat *b) {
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
static void *ICDMReadExternalFD(int fd, size_t *length) {
    *length = 0;
    struct stat before, after;
    if (fstat(fd, &before) != 0 || !ICDMExternalStat(&before)) return NULL;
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
    unsigned char byte;
    ssize_t end;
    do { end = read(fd, &byte, 1); } while (end < 0 && errno == EINTR);
    if (end != 0 || fstat(fd, &after) != 0 || !ICDMExternalStat(&after) ||
        !ICDMExternalSame(&before, &after)) { free(bytes); return NULL; }
    *length = size;
    return bytes;
}
// END PORTABLE DECORATION EXTERNAL READER

static NSData *ICDMReadExternal(NSURL *url, NSError **error) {
    if (NSThread.isMainThread || !url.isFileURL) {
        if (error) *error = ICDMMaterialError(@"文件提供方没有返回可后台读取的本地文件。");
        return nil;
    }
    NSString *path = ICDMPhysicalPath(url.path);
    int fd = open(path.fileSystemRepresentation,
        O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY);
    if (fd < 0) {
        if (error) *error = ICDMMaterialError(@"无法安全打开文件：可能尚未下载、无访问权限或路径含符号链接；请在文件App下载后重新选择。");
        return nil;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !ICDMExternalStat(&st)) {
        close(fd);
        if (error) *error = ICDMMaterialError(@"文件不是当前用户拥有、单硬链接的普通文件，或为空/超过30MB；没有放宽文件安全限制。");
        return nil;
    }
    size_t length = 0;
    void *bytes = ICDMReadExternalFD(fd, &length);
    close(fd);
    if (!bytes && error) *error = ICDMMaterialError(@"读取期间文件发生变化或读取失败；没有导入。");
    return bytes ? [[NSData alloc] initWithBytesNoCopy:bytes length:length freeWhenDone:YES] : nil;
}
static BOOL ICDMWriteBytes(int fd, NSData *data) {
    const unsigned char *bytes = data.bytes;
    size_t remaining = data.length;
    while (remaining) {
        ssize_t written = write(fd, bytes, remaining);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return NO;
        bytes += written; remaining -= (size_t)written;
    }
    return fsync(fd) == 0;
}
typedef struct {
    CFMutableDataRef bytes;
    BOOL failed;
} ICDMPNGSink;
static size_t ICDMPNGPut(void *info, const void *buffer, size_t count) {
    ICDMPNGSink *sink = info;
    if (sink->failed || !ICDMByteRoom((size_t)CFDataGetLength(sink->bytes), count)) {
        sink->failed = YES; return 0;
    }
    CFDataAppendBytes(sink->bytes, buffer, (CFIndex)count);
    return count;
}
static NSData *ICDMPhotoPNG(NSData *data, NSError **error) {
    // Explicit opt-in policy: ONLY single-frame JPEG/HEIC/HEIF from Photos.
    // Never ask a provider for public.image/UIImage (that could flatten a GIF).
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
    NSData *png = nil;
    if (source) {
        NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        double width = [properties[(id)kCGImagePropertyPixelWidth] doubleValue];
        double height = [properties[(id)kCGImagePropertyPixelHeight] doubleValue];
        NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
        BOOL staticPhoto = [@[@"public.jpeg", @"public.heic", @"public.heif"] containsObject:type ?: @""];
        BOOL valid = staticPhoto && CGImageSourceGetCount(source) == 1 &&
            CGImageSourceGetStatus(source) == kCGImageStatusComplete &&
            isfinite(width) && isfinite(height) && width >= 1 && height >= 1 &&
            width <= 4096 && height <= 4096 && width * height <= 32u * 1024u * 1024u;
        CGImageRef image = valid ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
        if (image) {
            NSMutableData *output = [NSMutableData data];
            ICDMPNGSink sink = {(__bridge CFMutableDataRef)output, NO};
            CGDataConsumerCallbacks callbacks = {ICDMPNGPut, NULL};
            CGDataConsumerRef consumer = CGDataConsumerCreate(&sink, &callbacks);
            CGImageDestinationRef destination = consumer ? CGImageDestinationCreateWithDataConsumer(consumer,
                CFSTR("public.png"), 1, NULL) : NULL;
            if (destination) {
                // Preserve EXIF orientation without a UIKit main-thread decode.
                NSDictionary *orientation = properties[(id)kCGImagePropertyOrientation] ?
                    @{(id)kCGImagePropertyOrientation:properties[(id)kCGImagePropertyOrientation]} : @{};
                CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef)orientation);
                if (CGImageDestinationFinalize(destination) && !sink.failed && output.length) png = [output copy];
                CFRelease(destination);
            }
            if (consumer) CGDataConsumerRelease(consumer);
            CGImageRelease(image);
        }
        CFRelease(source);
    }
    if (!png && error) *error = ICDMMaterialError(@"照片转 PNG 失败：只接受完整单帧 JPEG/HEIC/HEIF，单边不超过4096像素，转换后的PNG也必须不超过30MB。原选择未改变。");
    return png;
}
// NSData from NSItemProvider is a byte capability, NOT a trusted provider path.
// Size-check and take an immutable snapshot before staging into our own 0600 file.
static NSDictionary *ICDMImportData(NSData *input, NSString *name, BOOL photoConversion, NSError **error) {
    if (NSThread.isMainThread || !ICDecorationsCanAccessSource()) {
        if (error) *error = ICDMMaterialError(@"独立素材仅允许系统设置的后台源库访问。");
        return nil;
    }
    if (!input.length || input.length > 30u * 1024u * 1024u) {
        if (error) *error = ICDMMaterialError(@"素材为空或超过30MB（31457280字节），未导入。");
        return nil;
    }
    NSData *data = photoConversion ? ICDMPhotoPNG(input, error) : [input copy];
    if (!data) return nil;
    BOOL decodable = NO;
    @autoreleasepool { decodable = ICDecorationDecode(data) != nil; }
    if (!decodable) {
        if (error) *error = ICDMMaterialError(@"仅接受完整 PNG/GIF：不超过30MB、160帧、4096像素单边及累计解码预算；不支持视频或动态PNG。GIF不会展平。");
        return nil;
    }
    NSString *temp = ICDMPhysicalPath(NSTemporaryDirectory());
    int parent = open(temp.fileSystemRepresentation,
        O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY);
    struct stat parentStat;
    if (parent < 0 || fstat(parent, &parentStat) != 0 ||
        !S_ISDIR(parentStat.st_mode) || parentStat.st_uid != geteuid()) {
        if (parent >= 0) close(parent);
        if (error) *error = ICDMMaterialError(@"无法安全打开当前进程的临时目录。");
        return nil;
    }
    NSString *component = [@"ic-decoration-" stringByAppendingString:NSUUID.UUID.UUIDString];
    BOOL created = mkdirat(parent, component.fileSystemRepresentation, 0700) == 0;
    int directory = created ? openat(parent, component.fileSystemRepresentation,
        O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) : -1;
    NSDictionary *result = nil;
    if (directory >= 0) {
        int output = openat(directory, "material", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
        struct stat outputStat;
        BOOL ready = output >= 0 && ICDMWriteBytes(output, data) && fstat(output, &outputStat) == 0 &&
            ICDMExternalStat(&outputStat) && (uint64_t)outputStat.st_size == data.length;
        if (output >= 0 && close(output) != 0) ready = NO;
        NSString *path = [[temp stringByAppendingPathComponent:component] stringByAppendingPathComponent:@"material"];
        // The legacy importer receives only our validated immutable byte copy;
        // provider paths never escape, PNG/GIF are never re-encoded.
        if (ready) result = ICImportAsset([NSURL fileURLWithPath:path], name, error);
        (void)unlinkat(directory, "material", 0);
        close(directory);
    }
    if (created) (void)unlinkat(parent, component.fileSystemRepresentation, AT_REMOVEDIR);
    close(parent);
    if (!result && error && !*error) *error = ICDMMaterialError(@"安全暂存或导入失败，临时文件已清理。");
    return result;
}
static BOOL ICDMMaterialCandidate(NSDictionary *asset) {
    return ([asset[@"filename"] isEqualToString:@"media.png"] && [asset[@"kind"] isEqualToString:@"image"]) ||
        ([asset[@"filename"] isEqualToString:@"media.gif"] && [asset[@"kind"] isEqualToString:@"gif"]);
}
static UIImage *ICDMListThumbnail(UIImage *image) {
    if (!image.CGImage) return nil;
    const size_t side = 40; // Cached on demand, capped at 80 entries (500 KiB).
    CGColorSpaceRef color = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = color ? CGBitmapContextCreate(NULL, side, side, 8, side * 4,
        color, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big) : NULL;
    if (color) CGColorSpaceRelease(color);
    if (!context) return nil;
    double width = CGImageGetWidth(image.CGImage), height = CGImageGetHeight(image.CGImage);
    double scale = MIN(side / width, side / height);
    CGContextDrawImage(context, CGRectMake((side - width * scale) / 2, (side - height * scale) / 2,
        width * scale, height * scale), image.CGImage);
    CGImageRef raster = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    UIImage *thumb = raster ? [UIImage imageWithCGImage:raster scale:1 orientation:UIImageOrientationUp] : nil;
    if (raster) CGImageRelease(raster);
    return thumb;
}
@interface ICDMMaterialTicket : NSObject
@property(atomic) BOOL cancelled;
@end
@implementation ICDMMaterialTicket
@end

@interface ICDecorationMaterialController () <UIDocumentPickerDelegate, PHPickerViewControllerDelegate>
@property(nonatomic, copy) NSString *selectionKey;
@property(nonatomic, copy) NSString *selectedID;
@property(nonatomic, copy) NSArray<NSDictionary *> *materials;
@property(nonatomic, copy) NSDictionary *snapshot;
@property(nonatomic, strong) ICDecorationImageView *preview;
@property(nonatomic, strong) UILabel *previewLabel;
@property(nonatomic, strong) ICDMMaterialTicket *ticket; // metadata refresh only
@property(nonatomic, strong) ICDMMaterialTicket *previewTicket;
@property(nonatomic, strong) ICDMMaterialTicket *settingsTicket;
@property(nonatomic) NSUInteger settingsGeneration;
@property(nonatomic, strong) NSOperationQueue *previewQueue;
@property(nonatomic, strong) NSOperationQueue *thumbnailQueue;
@property(nonatomic, strong) NSCache<NSString *, UIImage *> *thumbnails;
@property(nonatomic, strong) NSMutableDictionary<NSString *, ICDMMaterialTicket *> *thumbnailTickets;
@property(nonatomic, strong) NSMutableSet<NSString *> *thumbnailFailures;
@property(nonatomic, strong) NSProgress *providerProgress;
@property(nonatomic, strong) NSItemProvider *importProvider;
@property(nonatomic, strong) ICDMMaterialTicket *importTicket;
@property(nonatomic, copy) NSString *previewID;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) NSUInteger previewGeneration;
@property(nonatomic) BOOL refreshing;
@property(nonatomic) BOOL refreshAgain;
@property(nonatomic) BOOL busy;
@property(nonatomic) BOOL visible;
@property(nonatomic) int libraryToken;
@property(nonatomic) int decorationsToken;
@property(nonatomic) BOOL hasLibraryToken;
@property(nonatomic) BOOL hasDecorationsToken;
@property(nonatomic, copy) NSString *pendingError;
@end

@implementation ICDecorationMaterialController
- (instancetype)initWithSelectionKey:(NSString *)selectionKey {
    if (![selectionKey isKindOfClass:NSString.class] ||
        ![@[@"recordingSelectedID", @"albumSelectedID"] containsObject:selectionKey]) return nil;
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _selectionKey = [selectionKey copy]; _materials = @[];
        _snapshot = ICDecorationDefaults(); _selectedID = @"";
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.thumbnails = [NSCache new];
    self.thumbnails.countLimit = 80;
    self.thumbnails.totalCostLimit = 512u * 1024u; // 80 x 40 x 40 x 4, no frame cache.
    self.thumbnailTickets = [NSMutableDictionary dictionary];
    self.thumbnailFailures = [NSMutableSet set];
    self.thumbnailQueue = [NSOperationQueue new];
    self.thumbnailQueue.maxConcurrentOperationCount = 2;
    self.thumbnailQueue.qualityOfService = NSQualityOfServiceUtility;
    self.previewQueue = [NSOperationQueue new];
    self.previewQueue.maxConcurrentOperationCount = 1;
    self.previewQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    self.title = [self.selectionKey isEqualToString:@"albumSelectedID"] ? @"专辑独立素材" : @"录屏点独立素材";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
        target:self action:@selector(chooseImport)];
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 172)];
    self.preview = [[ICDecorationImageView alloc] initWithFrame:CGRectMake(0, 0, 96, 96)];
    self.preview.translatesAutoresizingMaskIntoConstraints = NO;
    self.preview.accessibilityLabel = @"独立素材动画预览";
    self.preview.isAccessibilityElement = YES;
    self.previewLabel = [UILabel new];
    self.previewLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.previewLabel.textAlignment = NSTextAlignmentCenter;
    self.previewLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.previewLabel.textColor = UIColor.secondaryLabelColor;
    self.previewLabel.numberOfLines = 3;
    [header addSubview:self.preview]; [header addSubview:self.previewLabel];
    [NSLayoutConstraint activateConstraints:@[
        [self.preview.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [self.preview.centerXAnchor constraintEqualToAnchor:header.centerXAnchor],
        [self.preview.widthAnchor constraintEqualToConstant:96], [self.preview.heightAnchor constraintEqualToConstant:96],
        [self.previewLabel.topAnchor constraintEqualToAnchor:self.preview.bottomAnchor constant:8],
        [self.previewLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [self.previewLabel.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16]
    ]];
    self.tableView.tableHeaderView = header;
    __weak typeof(self) weakSelf = self;
    int token = -1;
    if (notify_register_dispatch(ICSettingsNotification.UTF8String, &token, dispatch_get_main_queue(),
        ^(int observed) { (void)observed; [weakSelf refreshMaterials]; }) == NOTIFY_STATUS_OK) {
        self.libraryToken = token; self.hasLibraryToken = YES;
    }
    if (notify_register_dispatch(ICDecorationsChangedNotification.UTF8String, &token, dispatch_get_main_queue(),
        ^(int observed) { (void)observed; [weakSelf refreshSelection]; }) == NOTIFY_STATUS_OK) {
        self.decorationsToken = token; self.hasDecorationsToken = YES;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(becameActive)
        name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (void)dealloc {
    _ticket.cancelled = YES; _previewTicket.cancelled = YES; _settingsTicket.cancelled = YES;
    _importTicket.cancelled = YES;
    for (ICDMMaterialTicket *ticket in _thumbnailTickets.allValues) ticket.cancelled = YES;
    [_thumbnailQueue cancelAllOperations]; [_previewQueue cancelAllOperations]; [_providerProgress cancel];
    if (_hasLibraryToken) notify_cancel(_libraryToken);
    if (_hasDecorationsToken) notify_cancel(_decorationsToken);
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; self.visible = YES;
    self.preview.active = YES; [self refreshMaterials];
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated]; self.visible = NO; self.preview.active = NO;
    self.ticket.cancelled = YES; ++self.generation;
    self.refreshing = NO; self.refreshAgain = NO;
    [self cancelDisplayWork];
}
- (void)cancelDisplayWork {
    self.settingsTicket.cancelled = YES; ++self.settingsGeneration;
    self.previewTicket.cancelled = YES; ++self.previewGeneration;
    [self.previewQueue cancelAllOperations]; self.previewID = nil; self.preview.frames = nil;
    for (ICDMMaterialTicket *ticket in self.thumbnailTickets.allValues) ticket.cancelled = YES;
    [self.thumbnailTickets removeAllObjects]; [self.thumbnailQueue cancelAllOperations];
}
- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    self.ticket.cancelled = YES; ++self.generation;
    self.refreshing = NO; self.refreshAgain = NO;
    [self cancelDisplayWork]; [self.thumbnails removeAllObjects];
    self.previewLabel.text = @"已释放预览内存；重新点击素材可加载";
}
- (void)becameActive { if (self.visible) [self refreshMaterials]; }
- (void)showPendingError {
    if (!self.pendingError || !self.visible || !self.view.window || self.presentedViewController) return;
    NSString *message = self.pendingError; self.pendingError = nil;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"独立素材" message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)setWorking:(BOOL)working {
    self.busy = working;
    if (working) {
        self.ticket.cancelled = YES; ++self.generation;
        self.refreshing = NO; self.refreshAgain = NO;
        [self cancelDisplayWork];
    }
    self.navigationItem.rightBarButtonItem.enabled = !working;
    self.tableView.userInteractionEnabled = !working;
    self.navigationItem.prompt = working ? @"正在后台验证 PNG/GIF…" : nil;
}
- (void)applyPreviewSettings {
    BOOL album = [self.selectionKey isEqualToString:@"albumSelectedID"];
    self.preview.rotationsPerSecond = [self.snapshot[album ? @"albumSpeed" : @"rotationSpeed"] doubleValue];
    self.preview.direction = album && ![self.snapshot[@"albumRotation"] boolValue] ? 0 :
        [self.snapshot[album ? @"albumRotationDirection" : @"rotationDirection"] integerValue];
    self.preview.heartbeatSpeed = [self.snapshot[@"heartbeatSpeed"] doubleValue];
    self.preview.heartbeat = !album && [self.snapshot[@"heartbeatEnabled"] boolValue];
    self.preview.layer.cornerRadius = album && [self.snapshot[@"albumCircle"] boolValue] ? 48 : 0;
    self.preview.clipsToBounds = album && [self.snapshot[@"albumCircle"] boolValue];
    self.preview.active = self.visible;
}
- (void)refreshMaterials {
    if (!self.visible || self.busy) { self.refreshAgain = YES; return; }
    // Coalesce notification bursts: at most one running + one pending scan.
    if (self.refreshing) { self.refreshAgain = YES; return; }
    self.refreshing = YES; self.refreshAgain = NO;
    for (ICDMMaterialTicket *pending in self.thumbnailTickets.allValues) pending.cancelled = YES;
    [self.thumbnailTickets removeAllObjects]; [self.thumbnailQueue cancelAllOperations];
    self.ticket.cancelled = YES;
    ICDMMaterialTicket *ticket = [ICDMMaterialTicket new]; self.ticket = ticket;
    NSUInteger generation = ++self.generation;
    self.navigationItem.prompt = @"正在读取素材目录…";
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        if (ticket.cancelled) return;
        NSMutableArray *materials = [NSMutableArray array];
        if (ICDecorationsCanAccessSource()) {
            NSUInteger visited = 0;
            for (NSDictionary *asset in ICReadLibrary()) {
                if (ticket.cancelled || ++visited > 1000) break;
                // Manifest metadata only. No material reads or GIF frame decode.
                if (ICDMMaterialCandidate(asset)) [materials addObject:asset];
            }
        }
        NSArray *result = [materials copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner || ticket.cancelled || generation != owner.generation || !owner.visible) return;
            owner.refreshing = NO;
            owner.materials = result;
            BOOL previewExists = NO;
            for (NSDictionary *asset in result)
                if ([asset[@"id"] isEqualToString:owner.previewID]) { previewExists = YES; break; }
            if (owner.previewID.length && !previewExists) {
                owner.previewTicket.cancelled = YES; ++owner.previewGeneration;
                owner.previewID = nil; owner.preview.frames = nil;
            }
            owner.navigationItem.prompt = nil;
            [owner.tableView reloadData]; [owner refreshSelection]; [owner showPendingError];
            if (owner.refreshAgain) [owner refreshMaterials];
        });
    });
}
- (void)refreshSelection {
    if (!self.visible || self.busy) return;
    self.settingsTicket.cancelled = YES;
    ICDMMaterialTicket *ticket = [ICDMMaterialTicket new]; self.settingsTicket = ticket;
    NSUInteger generation = ++self.settingsGeneration;
    NSString *key = self.selectionKey;
    __weak typeof(self) weakSelf = self;
    // Settings are lightweight; do not queue behind GIF decoding.
    dispatch_async(ICDMMaterialQueue(), ^{
        if (ticket.cancelled) return;
        NSDictionary *snapshot = ICReadDecorations();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner || ticket.cancelled || generation != owner.settingsGeneration || !owner.visible) return;
            if (!snapshot) {
                owner.previewTicket.cancelled = YES; ++owner.previewGeneration;
                owner.preview.frames = nil; owner.previewID = nil;
                owner.previewLabel.text = @"独立配置不可读；未更改原选择";
                return;
            }
            NSString *uuid = snapshot[key] ?: @"";
            owner.snapshot = snapshot; owner.selectedID = uuid;
            [owner applyPreviewSettings]; [owner.tableView reloadData];
            // Animation sliders/rename/library notifications reuse the same frames.
            if (owner.previewID && [owner.previewID caseInsensitiveCompare:uuid] == NSOrderedSame) return;
            [owner loadPreview:uuid asset:nil];
        });
    });
}
- (void)loadPreview:(NSString *)uuid asset:(NSDictionary *)asset {
    self.settingsTicket.cancelled = YES; ++self.settingsGeneration;
    self.previewTicket.cancelled = YES; [self.previewQueue cancelAllOperations];
    ICDMMaterialTicket *ticket = [ICDMMaterialTicket new]; self.previewTicket = ticket;
    NSUInteger generation = ++self.previewGeneration;
    self.previewID = uuid; self.preview.frames = nil;
    if (!uuid.length) {
        self.previewLabel.text = @"未选择独立素材 · 点击下方素材预览和管理";
        return;
    }
    self.previewLabel.text = @"正在后台加载此素材预览…";
    __weak typeof(self) weakSelf = self;
    [self.previewQueue addOperationWithBlock:^{
        @autoreleasepool {
            if (ticket.cancelled) return;
            NSData *data = ICDecorationReadMaterial(uuid);
            if (ticket.cancelled) return;
            ICDecorationFrames *frames = data ? ICDecorationDecode(data) : nil;
            if (ticket.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) owner = weakSelf;
                if (!owner || ticket.cancelled || generation != owner.previewGeneration || !owner.visible) return;
                owner.preview.frames = frames; [owner applyPreviewSettings];
                owner.previewLabel.text = frames ? (asset ?
                    [NSString stringWithFormat:@"预览：%@ · 尚未更改选择", asset[@"name"]] :
                    @"当前独立选择 · 预览不会开启功能") : @"素材不可用或超出独立解码限制；可重命名、删除或取消选择";
            });
        }
    }];
}
- (void)requestThumbnail:(NSDictionary *)asset {
    NSString *uuid = asset[@"id"];
    if (!self.visible || self.busy || self.refreshing || self.thumbnailTickets[uuid] || [self.thumbnailFailures containsObject:uuid] ||
        [self.thumbnails objectForKey:uuid]) return;
    // Bound outstanding work even while the user rapidly scrolls 1000 rows.
    if (self.thumbnailTickets.count >= 16) return;
    ICDMMaterialTicket *ticket = [ICDMMaterialTicket new]; self.thumbnailTickets[uuid] = ticket;
    NSUInteger generation = self.generation;
    __weak typeof(self) weakSelf = self;
    [self.thumbnailQueue addOperationWithBlock:^{
        @autoreleasepool {
            if (ticket.cancelled) return;
            // Existing thumbnail.png is bounded (512 KiB, 192px), never full GIF.
            UIImage *thumbnail = ICDMListThumbnail(ICAssetThumbnail(asset));
            if (ticket.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) owner = weakSelf;
                if (!owner || ticket.cancelled || generation != owner.generation ||
                    owner.thumbnailTickets[uuid] != ticket || !owner.visible) return;
                [owner.thumbnailTickets removeObjectForKey:uuid];
                if (thumbnail) [owner.thumbnails setObject:thumbnail forKey:uuid cost:40u * 40u * 4u];
                else if (owner.thumbnailFailures.count < 1000) [owner.thumbnailFailures addObject:uuid];
                for (NSIndexPath *path in owner.tableView.indexPathsForVisibleRows) {
                    if (path.section != 1 || (NSUInteger)path.row >= owner.materials.count ||
                        ![owner.materials[(NSUInteger)path.row][@"id"] isEqualToString:uuid]) continue;
                    UITableViewCell *cell = [owner.tableView cellForRowAtIndexPath:path];
                    cell.imageView.image = thumbnail ?: [UIImage systemImageNamed:@"photo"];
                    [cell setNeedsLayout];
                }
                [owner requestVisibleThumbnails];
            });
        }
    }];
}
- (void)requestVisibleThumbnails {
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        if (path.section == 1 && (NSUInteger)path.row < self.materials.count) {
            NSDictionary *asset = self.materials[(NSUInteger)path.row];
            if (![self.thumbnails objectForKey:asset[@"id"]]) [self requestThumbnail:asset];
        }
    }
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { (void)tableView; return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; return section == 0 ? 1 : (NSInteger)self.materials.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView; return section == 0 ? @"独立选择" : @"PNG / GIF 素材目录";
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    return section == 0 ? @"只更改本页独立选择；不影响小岛/展开态，也不自动开启任何开关。" :
        @"目录先显示，预览/使用时验证。文件仅PNG/GIF；照片额外支持静态JPEG/HEIC/HEIF转PNG（有损来源，不恢复透明度）。GIF保留原动画。最多30MB、160帧、单边4096像素、累计32 MiPixels；30MB以内不保证均可解码；不支持视频/动态PNG。素材文件共享，重命名/删除影响所有素材库；取消选择仅影响本页。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DecorationMaterial"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"DecorationMaterial"];
    cell.imageView.image = nil; cell.detailTextLabel.text = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    if (!indexPath.section) {
        cell.textLabel.text = @"清除本页独立选择";
        cell.textLabel.textColor = UIColor.systemRedColor;
        return cell;
    }
    NSDictionary *asset = self.materials[(NSUInteger)indexPath.row];
    cell.textLabel.text = asset[@"name"]; cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.text = [asset[@"filename"] isEqualToString:@"media.gif"] ? @"GIF · 点击预览与管理" : @"PNG · 点击预览与管理";
    cell.imageView.image = [self.thumbnails objectForKey:asset[@"id"]] ?: [UIImage systemImageNamed:@"photo"];
    [self requestThumbnail:asset];
    if ([asset[@"id"] caseInsensitiveCompare:self.selectedID] == NSOrderedSame)
        cell.accessoryType = UITableViewCellAccessoryCheckmark;
    return cell;
}
- (void)writeSelection:(NSString *)uuid {
    if (self.busy) return;
    [self setWorking:YES]; self.ticket.cancelled = YES; ++self.generation;
    NSString *key = self.selectionKey;
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        NSError *error = nil;
        BOOL valid = !uuid.length;
        if (!valid) {
            @autoreleasepool {
                NSData *data = ICDecorationReadMaterial(uuid);
                valid = data && ICDecorationDecode(data) != nil;
            }
        }
        BOOL saved = valid && ICWriteDecorations(@{key:uuid}, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner) return;
            [owner setWorking:NO];
            if (!saved) owner.pendingError = error.localizedDescription ?: @"素材已失效或超出限制；独立选择没有保存。";
            [owner refreshMaterials]; [owner showPendingError];
        });
    });
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.busy) return;
    if (!indexPath.section) { [self writeSelection:@""]; return; }
    if ((NSUInteger)indexPath.row >= self.materials.count) return;
    NSDictionary *asset = self.materials[(NSUInteger)indexPath.row];
    [self loadPreview:asset[@"id"] asset:asset];
    // Management is available immediately, even for an invalid/huge GIF.
    [self showActionsForAsset:asset usable:YES];
}
- (void)showActionsForAsset:(NSDictionary *)asset usable:(BOOL)usable {
    if (!self.visible || self.busy || self.presentedViewController) return;
    NSString *uuid = asset[@"id"];
    UIAlertController *choice = [UIAlertController alertControllerWithTitle:asset[@"name"]
        message:@"使用前验证独立解码限制；不会开启功能。重命名/删除作用于共享素材文件；取消选择只影响本页。"
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    if (usable) [choice addAction:[UIAlertAction actionWithTitle:@"使用此素材" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { (void)action; [weakSelf writeSelection:uuid]; }]];
    if ([uuid caseInsensitiveCompare:self.selectedID] == NSOrderedSame)
        [choice addAction:[UIAlertAction actionWithTitle:@"取消本页选择" style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *action) { (void)action; [weakSelf writeSelection:@""]; }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"重命名" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { (void)action;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf renameAsset:asset]; }); }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"删除素材…" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) { (void)action;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf confirmDeleteAsset:asset]; }); }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"仅预览 / 取消" style:UIAlertActionStyleCancel handler:nil]];
    choice.popoverPresentationController.sourceView = self.view;
    choice.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), 160, 1, 1);
    [self presentViewController:choice animated:YES completion:nil];
}
- (void)renameAsset:(NSDictionary *)asset {
    if (self.busy || !self.visible || self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"重命名共享素材"
        message:@"只改显示名称，不改变任何素材选择或开关。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = asset[@"name"]; field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSString *name = [weakAlert.textFields.firstObject.text copy] ?: @"";
        [weakSelf changeAsset:asset name:name deleting:NO];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)confirmDeleteAsset:(NSDictionary *)asset {
    if (self.busy || !self.visible || self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除共享素材？"
        message:[NSString stringWithFormat:@"将删除“%@”。所有使用此素材的选择将取消，但不会关闭功能；其他素材及其选择保持不变。此操作无法撤销。", asset[@"name"]]
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) { (void)action; [weakSelf changeAsset:asset name:nil deleting:YES]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)changeAsset:(NSDictionary *)asset name:(NSString *)name deleting:(BOOL)deleting {
    if (self.busy) return;
    [self setWorking:YES];
    NSString *uuid = asset[@"id"];
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        NSError *error = nil;
        BOOL saved;
        if (!deleting) saved = ICRenameAsset(uuid, name, &error);
        else saved = ICDeleteAssetWithCleanup(uuid, ^BOOL(NSError **cleanupError) {
            // Conditional compare+clear MUST share the writer's mutex. A
            // read snapshot followed by ICWriteDecorations can overwrite a
            // newer choice from another source; never use that fallback.
            if (!ICClearDecorationSelectionsMatchingAsset) {
                if (cleanupError) *cleanupError = ICDMMaterialError(@"关联选择的条件清理接口尚未就绪；已取消删除，未清除其他选择。");
                return NO;
            }
            return ICClearDecorationSelectionsMatchingAsset(uuid, cleanupError);
        }, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner) return;
            [owner setWorking:NO];
            if (!saved) owner.pendingError = error.localizedDescription ?: @"操作失败，没有确认成功；请刷新后重试。";
            if (deleting && saved) {
                [owner.thumbnails removeObjectForKey:uuid]; [owner.thumbnailFailures removeObject:uuid];
            }
            [owner refreshMaterials]; [owner showPendingError];
        });
    });
}

- (void)finishImport:(BOOL)success error:(NSError *)error {
    [self setWorking:NO];
    if (!success) self.pendingError = error.localizedDescription ?: @"无法导入 PNG/GIF 原文件。";
    // Import never selects the new item and never enables any setting. The old
    // library importer already posts ICSettingsNotification on successful import.
    [self refreshMaterials]; [self showPendingError];
}
- (void)openFiles {
    if (self.busy) return;
    [self setWorking:YES];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypePNG, UTTypeGIF] asCopy:YES];
    picker.allowsMultipleSelection = NO; picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)openPhotos {
    if (self.busy) return;
    [self setWorking:YES];
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = PHPickerFilter.imagesFilter; configuration.selectionLimit = 1;
    configuration.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)chooseImport {
    if (self.busy || self.presentedViewController) return;
    UIAlertController *choice = [UIAlertController alertControllerWithTitle:@"导入独立素材"
        message:@"文件：仅静态PNG/GIF原文件。照片：PNG/GIF保留字节，静态JPEG/HEIC/HEIF会明确转换为PNG（不会恢复透明度）。GIF不会展平。输入和转换结果最多30MB，仍受160帧、4096像素单边、累计解码预算限制。不自动选择或开启功能。"
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [choice addAction:[UIAlertAction actionWithTitle:@"从文件导入" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { (void)action;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openFiles]; }); }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"从照片导入" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { (void)action;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openPhotos]; }); }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    choice.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:choice animated:YES completion:nil];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller; [self setWorking:NO]; [self refreshMaterials];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (!url) { [self setWorking:NO]; [self refreshMaterials]; return; }
    // Begin access in the delegate before yielding/dismissing, balance after ALL
    // coordinated background IO. A NO return is not failure for an asCopy URL.
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *name = url.lastPathComponent.stringByDeletingPathExtension;
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        @autoreleasepool {
            __block NSError *readError = nil;
            __block NSData *snapshot = nil;
            NSError *coordinationError = nil;
            NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
            @try {
                [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges
                    error:&coordinationError byAccessor:^(NSURL *readURL) {
                        // Still enforces owner/nlink/regular/size/fullpath no-follow.
                        snapshot = ICDMReadExternal(readURL, &readError);
                    }];
            } @finally {
                if (scoped) [url stopAccessingSecurityScopedResource];
            }
            NSError *error = readError ?: coordinationError;
            BOOL imported = snapshot && ICDMImportData(snapshot, name, NO, &error) != nil;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finishImport:imported error:error]; });
        }
    });
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    __weak typeof(self) weakSelf = self;
    [picker dismissViewControllerAnimated:YES completion:^{
        typeof(self) owner = weakSelf;
        if (!owner) return;
        NSItemProvider *provider = results.firstObject.itemProvider;
        if (!provider) { [owner setWorking:NO]; [owner refreshMaterials]; return; }
        // Exact advertised GIF first: never ask for generic public.image or a
        // UIImage that could silently flatten animation. JPEG conversion is
        // separately disclosed in the import UI, not an original-PNG promise.
        NSString *type = nil;
        if ([provider hasItemConformingToTypeIdentifier:UTTypeGIF.identifier]) type = UTTypeGIF.identifier;
        else if ([provider hasItemConformingToTypeIdentifier:UTTypePNG.identifier]) type = UTTypePNG.identifier;
        else {
            for (NSString *registered in provider.registeredTypeIdentifiers) {
                if ([@[UTTypeJPEG.identifier, UTTypeHEIC.identifier, UTTypeHEIF.identifier] containsObject:registered]) {
                    type = registered; break;
                }
            }
        }
        if (!type) {
            [owner finishImport:NO error:ICDMMaterialError(@"照片仅支持PNG/GIF原字节或静态JPEG/HEIC/HEIF转PNG；不支持视频、多帧HEIF或动态PNG，不会请求通用图片表示而展平动画。")];
            return;
        }
        BOOL conversion = ![type isEqualToString:UTTypeGIF.identifier] && ![type isEqualToString:UTTypePNG.identifier];
        NSString *name = provider.suggestedName ?: @"独立素材";
        ICDMMaterialTicket *ticket = [ICDMMaterialTicket new];
        owner.importTicket.cancelled = YES; owner.importTicket = ticket;
        owner.importProvider = provider; // Retain provider until byte delivery completes.
        owner.providerProgress = [provider loadDataRepresentationForTypeIdentifier:type
            completionHandler:^(NSData *data, NSError *providerError) {
                // Provider bytes are a separate capability: no provider-owned
                // URL, no symlink/path checks removed, no ephemeral file escape.
                // NSItemProvider allocates its representation before our callback;
                // reject >30MiB BEFORE any extra copy, staging or decoding.
                // Retaining data extends byte lifetime past this callback; the
                // potentially large immutable copy is taken ONLY off-main.
                NSData *representation = (!ticket.cancelled && data.length > 0 &&
                    data.length <= 30u * 1024u * 1024u) ? data : nil;
                dispatch_async(ICDMMaterialQueue(), ^{
                    @autoreleasepool {
                        if (ticket.cancelled) return;
                        NSData *snapshot = [representation copy];
                        NSError *error = providerError;
                        BOOL imported = snapshot && ICDMImportData(snapshot, name, conversion, &error) != nil;
                        if (!imported && !error) error = ICDMMaterialError(@"照片提供方返回空数据或超过30MB；没有导入。请下载原片后重试。");
                        dispatch_async(dispatch_get_main_queue(), ^{
                            typeof(self) target = weakSelf;
                            if (!target || ticket.cancelled || target.importTicket != ticket) return;
                            target.providerProgress = nil; target.importProvider = nil; target.importTicket = nil;
                            [target finishImport:imported error:error];
                        });
                    }
                });
            }];
    }];
}
@end
