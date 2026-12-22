// SPDX-License-Identifier: MIT
#import "ICDecorationMaterialController.h"
#import "../Shared/ICDecorationMedia.h"
#import "../Shared/ICRecordingRightStore.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICShared.h"
#import "../Shared/ICRecordingPlayback.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>
#import "ICImageImport.h"
#import <notify.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdlib.h>
#import <stdint.h>
#import <math.h>
#import "ICLibraryLoadingLogic.h"
#import <CommonCrypto/CommonDigest.h>

static NSData *ICDMMaterialDigest(NSData *data) {
    if (!data.length || data.length > 30u * 1024u * 1024u) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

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
    return bytes && ICDMByteRoom(0, length) ? [[NSData alloc] initWithBytesNoCopy:bytes length:length freeWhenDone:YES] : nil;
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
// NSData from NSItemProvider is a byte capability, NOT a trusted provider path.
// Size-check and take an immutable snapshot before staging into our own 0600 file.
static NSDictionary *ICDMImportData(NSData *input, NSString *name, BOOL requireGIF, NSError **error) {
    if (NSThread.isMainThread || !ICDecorationsCanAccessSource()) {
        if (error) *error = ICDMMaterialError(@"独立素材仅允许系统设置的后台源库访问。");
        return nil;
    }
    if (!input.length || input.length > 30u * 1024u * 1024u) {
        if (error) *error = ICDMMaterialError(@"素材为空或超过30MB（31457280字节），未导入。");
        return nil;
    }
    NSData *data = ICNormalizeImport([input copy], YES, requireGIF, error);
    if (!data) return nil;
    BOOL decodable = NO;
    @autoreleasepool { decodable = ICDecorationDecode(data) != nil; }
    if (!decodable) {
        if (error) *error = ICDMMaterialError(@"图片解码失败。请确认原图能完整播放，或尝试缩小后导入。");
        return nil;
    }
    NSString *temp = ICDMPhysicalPath(ICRootDirectory());
    int parent = open(temp.fileSystemRepresentation,
        O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY);
    struct stat parentStat;
    if (parent < 0 || fstat(parent, &parentStat) != 0 ||
        !S_ISDIR(parentStat.st_mode) || parentStat.st_uid != geteuid()) {
        if (parent >= 0) close(parent);
        if (error) *error = ICDMMaterialError(@"无法写入 IslandCanvas 素材目录，请检查权限与可用存储空间。");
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
        // provider paths never escape, the final bytes match those checked by the runtime decoder.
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
@interface ICDMMaterialCell : UITableViewCell
@property(nonatomic, copy) NSString *representedID;
@property(nonatomic, strong) UIImageView *cover;
@property(nonatomic, strong) UILabel *nameLabel;
@property(nonatomic, strong) UILabel *typeLabel;
@end
@implementation ICDMMaterialCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self) return nil;
    _cover = [UIImageView new]; _cover.translatesAutoresizingMaskIntoConstraints = NO;
    _cover.contentMode = UIViewContentModeScaleAspectFill; _cover.clipsToBounds = YES;
    _cover.layer.cornerRadius = 10; _cover.backgroundColor = UIColor.tertiarySystemFillColor;
    _cover.tintColor = UIColor.secondaryLabelColor;
    _nameLabel = [UILabel new]; _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _nameLabel.adjustsFontForContentSizeCategory = YES; _nameLabel.numberOfLines = 1;
    _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _typeLabel = [UILabel new]; _typeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _typeLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _typeLabel.adjustsFontForContentSizeCategory = YES; _typeLabel.textColor = UIColor.secondaryLabelColor;
    _typeLabel.numberOfLines = 1; _typeLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _typeLabel]];
    labels.axis = UILayoutConstraintAxisVertical; labels.spacing = 4; labels.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_cover]; [self.contentView addSubview:labels];
    UILayoutGuide *m = self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_cover.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
        [_cover.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_cover.widthAnchor constraintEqualToConstant:56], [_cover.heightAnchor constraintEqualToConstant:56],
        [labels.leadingAnchor constraintEqualToAnchor:_cover.trailingAnchor constant:12],
        [labels.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        [labels.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:80]
    ]];
    return self;
}
- (void)prepareForReuse {
    [super prepareForReuse]; self.representedID = nil; self.cover.image = nil;
    self.accessoryType = UITableViewCellAccessoryNone;
}
@end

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
@property(nonatomic, strong) NSNumber *syncedPreviewSpeed;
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
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *thumbnailRetryAfter;
@property(nonatomic) NSUInteger thumbnailGeneration;
@property(nonatomic, strong) NSProgress *providerProgress;
@property(nonatomic, strong) NSItemProvider *importProvider;
@property(nonatomic, strong) ICDMMaterialTicket *importTicket;
@property(nonatomic, copy) NSString *previewID;
@property(nonatomic, copy) NSString *validatedPreviewID;
@property(nonatomic, copy) NSData *validatedPreviewDigest;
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
    if (![selectionKey isKindOfClass:NSString.class]) return nil;
    BOOL rightKey = [selectionKey isEqualToString:@"recordingRightSelectedID"];
    BOOL compactKey = rightKey || [@[@"recordingSelectedID", @"albumSelectedID"] containsObject:selectionKey];
    if (!compactKey && ![selectionKey isEqualToString:@"albumExpandedSelectedID"]) return nil;
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _selectionKey = [selectionKey copy]; _materials = @[];
        _snapshot = rightKey ? ICRightDefaults() : ICDecorationDefaults(); _selectedID = @"";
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
    self.thumbnailRetryAfter = [NSMutableDictionary dictionary];
    self.thumbnailGeneration = 1;
    self.thumbnailQueue = [NSOperationQueue new];
    self.thumbnailQueue.maxConcurrentOperationCount = 2;
    self.thumbnailQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    self.tableView.rowHeight = 80;
    self.tableView.estimatedRowHeight = 80;
    self.previewQueue = [NSOperationQueue new];
    self.previewQueue.maxConcurrentOperationCount = 1;
    self.previewQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    self.title = [self.selectionKey isEqualToString:@"albumExpandedSelectedID"] ? @"展开态专辑素材" :
        ([self.selectionKey isEqualToString:@"albumSelectedID"] ? @"专辑独立素材" :
        ([self.selectionKey isEqualToString:@"recordingRightSelectedID"] ? @"录屏右侧独立素材" : @"录屏点独立素材"));
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
        target:self action:@selector(chooseImport)];
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 156)];
    self.preview = [[ICDecorationImageView alloc] initWithFrame:CGRectMake(0, 0, 96, 96)];
    self.preview.translatesAutoresizingMaskIntoConstraints = NO;
    self.preview.accessibilityLabel = @"独立素材动画预览";
    self.preview.isAccessibilityElement = YES;
    self.previewLabel = [UILabel new];
    self.previewLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.previewLabel.textAlignment = NSTextAlignmentCenter;
    self.previewLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.previewLabel.textColor = UIColor.secondaryLabelColor;
    self.previewLabel.numberOfLines = 1;
    self.previewLabel.lineBreakMode = NSLineBreakByTruncatingTail;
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
    const char *configNotification = [self.selectionKey isEqualToString:@"recordingRightSelectedID"] ?
        ICRecordingRightChangedNotification.UTF8String : ICDecorationsChangedNotification.UTF8String;
    if (notify_register_dispatch(configNotification, &token, dispatch_get_main_queue(),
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
    self.validatedPreviewID = nil; self.validatedPreviewDigest = nil;
    [self.previewQueue cancelAllOperations]; self.previewID = nil; self.preview.frames = nil;
    self.thumbnailGeneration++;
    for (ICDMMaterialTicket *ticket in self.thumbnailTickets.allValues) ticket.cancelled = YES;
    [self.thumbnailTickets removeAllObjects]; [self.thumbnailQueue cancelAllOperations];
}
- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    self.ticket.cancelled = YES; ++self.generation;
    self.refreshing = NO; self.refreshAgain = NO;
    [self cancelDisplayWork]; [self.thumbnails removeAllObjects];
    [self.thumbnailFailures removeAllObjects]; [self.thumbnailRetryAfter removeAllObjects];
    self.previewLabel.text = @"已释放预览内存；重新点击素材可加载";
    if (self.visible) [self requestVisibleThumbnails];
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
- (void)setWorking:(BOOL)working { [self setWorking:working preservingDisplay:NO]; }
- (void)setWorking:(BOOL)working preservingDisplay:(BOOL)preservingDisplay {
    self.busy = working;
    if (working) {
        self.ticket.cancelled = YES; ++self.generation;
        self.refreshing = NO; self.refreshAgain = NO;
        if (preservingDisplay) {
            self.settingsTicket.cancelled = YES; ++self.settingsGeneration;
        } else [self cancelDisplayWork];
    }
    self.navigationItem.rightBarButtonItem.enabled = !working;
    self.tableView.userInteractionEnabled = !working;
    self.navigationItem.prompt = working ? @"正在后台验证 PNG/GIF…" : nil;
}
- (void)applyPreviewSettings {
    BOOL expandedAlbum = [self.selectionKey isEqualToString:@"albumExpandedSelectedID"];
    BOOL compactAlbum = [self.selectionKey isEqualToString:@"albumSelectedID"];
    BOOL rightProfile = [self.selectionKey isEqualToString:@"recordingRightSelectedID"];
    BOOL album = expandedAlbum || compactAlbum;
    NSString *albumPrefix = expandedAlbum ? @"albumExpanded" : @"album";
    NSString *speedKey = rightProfile ? @"recordingRightRotationSpeed" : (album ? [albumPrefix stringByAppendingString:@"Speed"] : @"rotationSpeed");
    NSString *rotationKey = album ? [albumPrefix stringByAppendingString:@"Rotation"] : nil;
    NSString *directionKey = album ? [albumPrefix stringByAppendingString:@"RotationDirection"] : @"rotationDirection";
    NSString *playbackKey = rightProfile ? @"recordingRightPlaybackSpeed" : (expandedAlbum ? @"albumExpandedPlaybackSpeed" :
        (compactAlbum ? @"albumPlaybackSpeed" : @"recordingPlaybackSpeed"));
    NSString *heartbeatKey = rightProfile ? @"recordingRightHeartbeatEnabled" : (expandedAlbum ? @"albumExpandedHeartbeatEnabled" :
        (compactAlbum ? @"albumHeartbeatEnabled" : @"heartbeatEnabled"));
    NSString *heartbeatSpeedKey = rightProfile ? @"recordingRightHeartbeatSpeed" : (expandedAlbum ? @"albumExpandedHeartbeatSpeed" :
        (compactAlbum ? @"albumHeartbeatSpeed" : @"heartbeatSpeed"));
    NSString *opacityKey = rightProfile ? @"recordingRightOpacity" : (album ? [albumPrefix stringByAppendingString:@"Opacity"] : @"recordingOpacity");
    NSString *circleKey = album ? [albumPrefix stringByAppendingString:@"Circle"] : nil;
    self.preview.rotationsPerSecond = [self.snapshot[speedKey] doubleValue];
    NSInteger direction = album && ![self.snapshot[rotationKey] boolValue] ? 0 : [self.snapshot[directionKey] integerValue];
    if (rightProfile) {
        BOOL clockwise = [self.snapshot[@"recordingRightClockwiseEnabled"] boolValue];
        BOOL counterclockwise = [self.snapshot[@"recordingRightCounterclockwiseEnabled"] boolValue];
        // Keep preview semantics identical to ICRRightDirection: clockwise is
        // +1, counterclockwise is -1, and counterclockwise wins when both are on.
        direction = !clockwise && !counterclockwise ? 0 : (counterclockwise ? -1 : 1);
    }
    self.preview.direction = direction;
    self.preview.playbackSpeed = [(self.syncedPreviewSpeed ?: self.snapshot[playbackKey]) doubleValue];
    self.preview.alpha = [self.snapshot[opacityKey] doubleValue];
    self.preview.heartbeatSpeed = [self.snapshot[heartbeatSpeedKey] doubleValue];
    self.preview.heartbeatUsesVisibilityFloor = !album && !rightProfile;
    self.preview.heartbeatUsesRecordEyeXTiming = rightProfile;
    self.preview.heartbeat = [self.snapshot[heartbeatKey] boolValue];
    BOOL round = circleKey && [self.snapshot[circleKey] boolValue];
    self.preview.layer.cornerRadius = round ? 48 : 0;
    self.preview.clipsToBounds = round;
    self.preview.active = self.visible;
}
- (void)refreshMaterials {
    if (!self.visible || self.busy) { self.refreshAgain = YES; return; }
    // Coalesce notification bursts: at most one running + one pending scan.
    if (self.refreshing) { self.refreshAgain = YES; return; }
    self.refreshing = YES; self.refreshAgain = NO;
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
            BOOL materialsChanged = ICLLAssetsNeedReload(owner.materials.count, result.count,
                [owner.materials isEqualToArray:result]);
            if (materialsChanged) owner.materials = result;
            BOOL previewExists = NO;
            for (NSDictionary *asset in result)
                if ([asset[@"id"] isEqualToString:owner.previewID]) { previewExists = YES; break; }
            if (owner.previewID.length && !previewExists) {
                owner.previewTicket.cancelled = YES; ++owner.previewGeneration;
                owner.previewID = nil; owner.validatedPreviewID = nil; owner.validatedPreviewDigest = nil; owner.preview.frames = nil;
            }
            owner.navigationItem.prompt = nil;
            if (materialsChanged) [owner.tableView reloadData];
            else [owner updateVisibleSelection];
            [owner requestVisibleThumbnails];
            [owner refreshSelection]; [owner showPendingError];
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
        NSDictionary *snapshot = [key isEqualToString:@"recordingRightSelectedID"] ? ICRightRead() : ICReadDecorations();
        // Resolve the matching right-side GIF rate off-main, without changing the saved local speed.
        NSNumber *syncedSpeed = nil;
        if ([key isEqualToString:@"albumExpandedSelectedID"] && [snapshot[@"albumExpandedSyncPlayback"] boolValue]) {
            NSDictionary *settings = ICReadSettings();
            // As in the expanded player, keep the album's own rate without an active right asset.
            if ([settings[@"expandedEnabled"] boolValue] &&
                [ICSelectedExpandedAsset()[@"id"] isEqualToString:settings[@"expandedSelectedID"]])
                syncedSpeed = settings[@"expandedSpeed"];
        } else if ([key isEqualToString:@"recordingSelectedID"] && [snapshot[@"recordingSyncCompactPlayback"] boolValue]) {
            BOOL followsCompactMedia = [snapshot[@"albumSyncPlayback"] boolValue];
            double compactSpeed = followsCompactMedia ? [ICReadSettings()[@"speed"] doubleValue] : NAN;
            syncedSpeed = @(ICRResolvePlaybackSpeed(YES, followsCompactMedia,
                [snapshot[@"recordingPlaybackSpeed"] doubleValue],
                [snapshot[@"albumPlaybackSpeed"] doubleValue], compactSpeed));
        } else if ([key isEqualToString:@"albumSelectedID"] && [snapshot[@"albumSyncPlayback"] boolValue]) {
            syncedSpeed = ICReadSettings()[@"speed"] ?: @1.0;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner || ticket.cancelled || generation != owner.settingsGeneration || !owner.visible) return;
            if (!snapshot) {
                owner.previewTicket.cancelled = YES; ++owner.previewGeneration;
                if (ICLLPreviewUpdateDecision(1, 0, 0) == ICLLPreviewClear) owner.preview.frames = nil;
                owner.previewID = nil; owner.validatedPreviewID = nil;
                owner.previewLabel.text = @"独立配置不可读；未更改原选择";
                return;
            }
            NSString *uuid = snapshot[key] ?: @"";
            owner.snapshot = snapshot; owner.selectedID = uuid;
            owner.syncedPreviewSpeed = syncedSpeed;
            [owner applyPreviewSettings]; [owner updateVisibleSelection];
            // Animation sliders and directory notifications retain the same animated frames.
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
    self.previewID = [uuid copy];
    if (!uuid.length) {
        if (ICLLPreviewUpdateDecision(1, 0, 0) == ICLLPreviewClear) self.preview.frames = nil;
        self.validatedPreviewID = nil; self.validatedPreviewDigest = nil;
        self.previewLabel.text = @"未选择独立素材 · 点击下方素材预览和管理";
        return;
    }
    // Keep the currently displayed frame/animation alive while the requested asset decodes.
    (void)ICLLPreviewUpdateDecision(0, 0, 0);
    self.previewLabel.text = @"正在后台加载此素材预览…";
    __weak typeof(self) weakSelf = self;
    [self.previewQueue addOperationWithBlock:^{
        @autoreleasepool {
            if (ticket.cancelled) return;
            NSData *data = ICDecorationReadMaterial(uuid);
            if (ticket.cancelled) return;
            NSData *digest = ICDMMaterialDigest(data);
            ICDecorationFrames *frames = data ? ICDecorationDecode(data) : nil;
            if (ticket.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) owner = weakSelf;
                if (!owner || ticket.cancelled || generation != owner.previewGeneration ||
                    !ICLLThumbnailTicketIsCurrent(generation, owner.previewGeneration,
                    (__bridge const void *)ticket, (__bridge const void *)owner.previewTicket, owner.visible)) return;
                ICLLPreviewDecision decision = ICLLPreviewUpdateDecision(0, 1, frames != nil);
                if (decision == ICLLPreviewReplace) {
                    owner.preview.frames = frames;
                    owner.validatedPreviewID = [uuid copy];
                    owner.validatedPreviewDigest = digest;
                } else if (decision == ICLLPreviewClear) {
                    owner.preview.frames = nil;
                    owner.validatedPreviewID = nil;
                    owner.validatedPreviewDigest = nil;
                }
                [owner applyPreviewSettings];
                owner.previewLabel.text = frames ? (asset ?
                    [NSString stringWithFormat:@"预览：%@ · 尚未更改选择", asset[@"name"]] :
                    @"当前独立选择 · 预览不会开启功能") : @"素材不可用或超出独立解码限制；可重命名、删除或取消选择";
            });
        }
    }];
}
- (void)requestThumbnail:(NSDictionary *)asset {
    NSString *uuid = asset[@"id"];
    if (![uuid isKindOfClass:NSString.class] || !self.visible || self.busy || self.refreshing ||
        self.thumbnailTickets[uuid] || [self.thumbnails objectForKey:uuid]) return;
    NSNumber *retry = self.thumbnailRetryAfter[uuid];
    NSTimeInterval now = NSDate.date.timeIntervalSinceReferenceDate;
    if (retry && !ICLLThumbnailRetryDue(now, retry.doubleValue)) return;
    if (retry) { [self.thumbnailRetryAfter removeObjectForKey:uuid]; [self.thumbnailFailures removeObject:uuid]; }
    // At most 16 outstanding requests; only on-screen rows are submitted.
    if (self.thumbnailTickets.count >= 16 || !ICLLCanScheduleThumbnail(self.visible, self.thumbnailTickets.count, 16)) return;
    ICDMMaterialTicket *ticket = [ICDMMaterialTicket new]; self.thumbnailTickets[uuid] = ticket;
    NSUInteger generation = self.thumbnailGeneration;
    // Do not bind this to the metadata-scan generation (generation != owner.generation):
    // selection/library notifications must not invalidate an otherwise current decode.
    __weak typeof(self) weakSelf = self;
    [self.thumbnailQueue addOperationWithBlock:^{
        @autoreleasepool {
            if (ticket.cancelled) return;
            // Existing thumbnail.png is bounded (512 KiB, 192px), never full GIF.
            UIImage *thumbnail = ICDMListThumbnail(ICAssetThumbnail(asset));
            if (ticket.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) owner = weakSelf;
                if (!owner) return;
                ICDMMaterialTicket *currentTicket = owner.thumbnailTickets[uuid];
                if (owner.thumbnailTickets[uuid] != ticket) return;
                BOOL current = ICLLThumbnailTicketIsCurrent(generation, owner.thumbnailGeneration,
                    (__bridge const void *)ticket, (__bridge const void *)currentTicket, owner.visible) && !ticket.cancelled;
                if (currentTicket == ticket) [owner.thumbnailTickets removeObjectForKey:uuid];
                BOOL assetExists = NO;
                if (current) for (NSDictionary *candidate in owner.materials)
                    if ([candidate[@"id"] isEqualToString:uuid]) { assetExists = YES; break; }
                if (current && assetExists && thumbnail) {
                    [owner.thumbnailRetryAfter removeObjectForKey:uuid]; [owner.thumbnailFailures removeObject:uuid];
                    [owner.thumbnails setObject:thumbnail forKey:uuid cost:40u * 40u * 4u];
                    for (NSIndexPath *path in owner.tableView.indexPathsForVisibleRows) {
                        if (path.section != 1 || (NSUInteger)path.row >= owner.materials.count) continue;
                        NSDictionary *rowAsset = owner.materials[(NSUInteger)path.row];
                        ICDMMaterialCell *cell = (ICDMMaterialCell *)[owner.tableView cellForRowAtIndexPath:path];
                        BOOL matches = [cell isKindOfClass:ICDMMaterialCell.class] &&
                            ICLLVisibleCellIdentityMatches([rowAsset[@"id"] isEqualToString:uuid],
                                [cell.representedID isEqualToString:uuid],
                                [owner.tableView cellForRowAtIndexPath:path] == cell);
                        if (matches) { cell.cover.image = thumbnail; [cell setNeedsLayout]; }
                    }
                } else if (current && assetExists) {
                    if (owner.thumbnailFailures.count < 1000) [owner.thumbnailFailures addObject:uuid];
                    NSTimeInterval retryAt = NSDate.date.timeIntervalSinceReferenceDate + 15.0;
                    owner.thumbnailRetryAfter[uuid] = @(retryAt);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        typeof(self) target = weakSelf;
                        if (target && [target.thumbnailRetryAfter[uuid] doubleValue] == retryAt) {
                            [target.thumbnailRetryAfter removeObjectForKey:uuid]; [target.thumbnailFailures removeObject:uuid];
                            [target requestVisibleThumbnails];
                        }
                    });
                }
                if (owner.visible) [owner requestVisibleThumbnails];
            });
        }
    }];
}
- (void)bindThumbnailToCell:(ICDMMaterialCell *)cell asset:(NSDictionary *)asset {
    // UIKit may prepare a cell before it is visible. Rebind the cache at display
    // time even if the decode completed while that prepared cell was offscreen.
    NSString *uuid = asset[@"id"];
    if (![cell isKindOfClass:ICDMMaterialCell.class] || ![uuid isKindOfClass:NSString.class] ||
        ![cell.representedID isEqualToString:uuid]) return;
    UIImage *image = [self.thumbnails objectForKey:uuid];
    if (image) { cell.cover.image = image; [cell setNeedsLayout]; }
    else [self requestThumbnail:asset];
}
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    if (tableView != self.tableView || path.section != 1 || (NSUInteger)path.row >= self.materials.count) return;
    [self bindThumbnailToCell:(ICDMMaterialCell *)cell asset:self.materials[(NSUInteger)path.row]];
}
- (void)requestVisibleThumbnails {
    if (!self.visible || self.busy || self.refreshing) return;
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        if (path.section != 1 || (NSUInteger)path.row >= self.materials.count) continue;
        ICDMMaterialCell *cell = (ICDMMaterialCell *)[self.tableView cellForRowAtIndexPath:path];
        [self bindThumbnailToCell:cell asset:self.materials[(NSUInteger)path.row]];
    }
}
- (void)updateVisibleSelection {
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        if (path.section != 1 || (NSUInteger)path.row >= self.materials.count) continue;
        NSDictionary *asset = self.materials[(NSUInteger)path.row];
        ICDMMaterialCell *cell = (ICDMMaterialCell *)[self.tableView cellForRowAtIndexPath:path];
        if (![cell isKindOfClass:ICDMMaterialCell.class] || ![cell.representedID isEqualToString:asset[@"id"]]) continue;
        cell.accessoryType = [asset[@"id"] caseInsensitiveCompare:self.selectedID] == NSOrderedSame ?
            UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryDisclosureIndicator;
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
    return section == 0 ? @"只改本页选择；不自动启用。" :
        @"图片/GIF≤30 MiB；受解码限制，不支持视频。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ICDMMaterialCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DecorationMaterial"];
    if (!cell) cell = [[ICDMMaterialCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"DecorationMaterial"];
    cell.representedID = nil; cell.cover.image = nil; cell.accessoryType = UITableViewCellAccessoryNone;
    if (!indexPath.section) {
        cell.nameLabel.text = @"清除本页独立选择"; cell.nameLabel.textColor = UIColor.systemRedColor;
        cell.typeLabel.text = @"仅清除此页面的选择";
        cell.cover.image = [UIImage systemImageNamed:@"xmark.circle"];
        return cell;
    }
    if ((NSUInteger)indexPath.row >= self.materials.count) return cell;
    NSDictionary *asset = self.materials[(NSUInteger)indexPath.row];
    NSString *uuid = asset[@"id"];
    cell.representedID = uuid; cell.nameLabel.text = asset[@"name"];
    cell.nameLabel.textColor = UIColor.labelColor;
    cell.typeLabel.text = [asset[@"filename"] isEqualToString:@"media.gif"] ? @"GIF 动图 · 预览与管理" : @"PNG 图片 · 预览与管理";
    cell.cover.image = [self.thumbnails objectForKey:uuid] ?: [UIImage systemImageNamed:@"photo"];
    [self requestThumbnail:asset];
    cell.accessoryType = [uuid caseInsensitiveCompare:self.selectedID] == NSOrderedSame ?
        UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)writeSelection:(NSString *)uuid {
    if (self.busy) return;
    BOOL previouslyValidated = uuid.length && [self.validatedPreviewID caseInsensitiveCompare:uuid] == NSOrderedSame;
    NSData *expectedPreviewDigest = [self.validatedPreviewDigest copy];
    [self setWorking:YES preservingDisplay:YES]; self.ticket.cancelled = YES; ++self.generation;
    NSString *key = self.selectionKey;
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        NSError *error = nil;
        BOOL valid = !uuid.length;
        if (!valid) {
            @autoreleasepool {
                NSData *data = ICDecorationReadMaterial(uuid);
                NSData *digest = ICDMMaterialDigest(data);
                BOOL sameValidatedBytes = previouslyValidated && expectedPreviewDigest &&
                    [expectedPreviewDigest isEqualToData:digest];
                // A committed preview already passed the full decoder. Require identical bytes
                // from the secure manifest/no-follow reader before reusing that validation.
                valid = data && digest && (sameValidatedBytes || ICDecorationDecode(data) != nil);
            }
        }
        BOOL saved = valid && ([key isEqualToString:@"recordingRightSelectedID"] ?
            ICRightWrite(@{key:uuid}, &error) : ICWriteDecorations(@{key:uuid}, &error));
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner) return;
            [owner setWorking:NO];
            if (!saved) owner.pendingError = error.localizedDescription ?: @"素材已失效或超出独立限制；独立选择没有保存。";
            else {
                NSMutableDictionary *snapshot = [owner.snapshot mutableCopy];
                snapshot[key] = uuid;
                owner.snapshot = snapshot; owner.selectedID = uuid;
                [owner updateVisibleSelection];
                [owner refreshSelection];
            }
            [owner requestVisibleThumbnails]; [owner showPendingError];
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
            BOOL rightCleared = NO;
            if (!ICRightClearSelectionMatchingAsset(uuid, &rightCleared, cleanupError)) return NO;
            if (!ICClearDecorationSelectionsMatchingAsset) {
                if (rightCleared) (void)ICRightRestoreSelectionIfEmpty(uuid, NULL);
                if (cleanupError) *cleanupError = ICDMMaterialError(@"关联选择的条件清理接口尚未就绪；已取消删除，未清除其他选择。");
                return NO;
            }
            BOOL legacyCleared = ICClearDecorationSelectionsMatchingAsset(uuid, cleanupError);
            if (!legacyCleared && rightCleared) {
                // The other domain vetoed deletion. Restore only if the right-side
                // selection is still empty so a newer choice wins.
                (void)ICRightRestoreSelectionIfEmpty(uuid, NULL);
            }
            return legacyCleared;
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
        initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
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
        message:@"支持系统可解码的静态图片和 GIF。大图自动缩小，部分动图转为 GIF，超过 160 帧会抽帧。单文件最多 30 MB，不支持视频。导入不自动选用。"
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
        // Prefer original GIF/PNG, then a concrete image representation, and
        // only finally public.image. Never request a UIImage object fallback.
        NSString *type = nil;
        if ([provider hasItemConformingToTypeIdentifier:UTTypeGIF.identifier]) type = UTTypeGIF.identifier;
        else if ([provider hasItemConformingToTypeIdentifier:UTTypePNG.identifier]) type = UTTypePNG.identifier;
        else {
            for (NSString *registered in provider.registeredTypeIdentifiers) {
                if ([[UTType typeWithIdentifier:registered] conformsToType:UTTypeImage] && ![registered isEqualToString:UTTypeImage.identifier]) {
                    type = registered; break;
                }
            }
        }
        if (!type && [provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) type = UTTypeImage.identifier;
        if (!type) {
            [owner finishImport:NO error:ICDMMaterialError(@"相册未提供图片原件，请从文件导入。")];
            return;
        }
        BOOL requireGIF = [type isEqualToString:UTTypeGIF.identifier];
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
                        BOOL imported = snapshot && ICDMImportData(snapshot, name, requireGIF, &error) != nil;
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
