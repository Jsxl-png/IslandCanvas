// SPDX-License-Identifier: MIT
#import "ICDecorationMaterialController.h"
#import "../Shared/ICDecorationMedia.h"
#import "../Shared/ICDecorations.h"
#import "../Shared/ICShared.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <notify.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdlib.h>
#import <stdint.h>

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

static NSData *ICDMReadExternal(NSURL *url) {
    if (NSThread.isMainThread || !url.isFileURL) return nil;
    NSString *path = ICDMPhysicalPath(url.path);
    int fd = open(path.fileSystemRepresentation,
        O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY);
    if (fd < 0) return nil;
    size_t length = 0;
    void *bytes = ICDMReadExternalFD(fd, &length);
    close(fd);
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
// Synchronous on the material queue, or INSIDE a provider callback dispatched
// synchronously to that queue so its ephemeral file cannot disappear mid-read.
static NSDictionary *ICDMImportURL(NSURL *url, NSString *name, NSError **error) {
    if (NSThread.isMainThread || !ICDecorationsCanAccessSource()) {
        if (error) *error = ICDMMaterialError(@"独立素材仅允许系统设置的后台源库访问。");
        return nil;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSData *data = ICDMReadExternal(url);
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!data || !ICDecorationDecode(data)) {
        if (error) *error = ICDMMaterialError(@"仅接受完整 PNG/GIF 原文件：不超过30MB（31457280字节）、160 帧、4096 像素单边及累计解码预算。30MB以内也可能因解码预算被拒绝；不支持视频或动态PNG。不会转换图片或展平 GIF。");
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
        BOOL ready = output >= 0 && ICDMWriteBytes(output, data);
        if (output >= 0 && close(output) != 0) ready = NO;
        NSString *path = [[temp stringByAppendingPathComponent:component] stringByAppendingPathComponent:@"material"];
        // The legacy importer receives only our validated immutable byte copy,
        // NEVER the original provider URL and NEVER a UIImage/PNG conversion.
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
    const size_t side = 40; // At most 1000 list items => 6.11 MiB RGBA.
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
@property(nonatomic, strong) ICDMMaterialTicket *ticket;
@property(nonatomic) NSUInteger generation;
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
        ^(int observed) { (void)observed; [weakSelf refreshMaterials]; }) == NOTIFY_STATUS_OK) {
        self.decorationsToken = token; self.hasDecorationsToken = YES;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(becameActive)
        name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (void)dealloc {
    _ticket.cancelled = YES;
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
    if (!self.visible || self.busy) return;
    self.ticket.cancelled = YES;
    ICDMMaterialTicket *ticket = [ICDMMaterialTicket new]; self.ticket = ticket;
    NSUInteger generation = ++self.generation;
    NSString *key = self.selectionKey;
    self.navigationItem.prompt = @"正在后台验证素材库…";
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        if (ticket.cancelled) return;
        NSDictionary *snapshot = ICReadDecorations();
        NSMutableArray *materials = [NSMutableArray array];
        ICDecorationFrames *selectedFrames = nil;
        NSString *selectedID = snapshot[key] ?: @"";
        if (snapshot && ICDecorationsCanAccessSource()) {
            NSUInteger visited = 0;
            for (NSDictionary *asset in ICReadLibrary()) {
                if (ticket.cancelled || ++visited > 1000) break;
                @autoreleasepool {
                    if (!ICDMMaterialCandidate(asset)) continue;
                    NSData *data = ICDecorationReadMaterial(asset[@"id"]);
                    ICDecorationFrames *frames = data ? ICDecorationDecode(data) : nil;
                    if (!frames) continue;
                    UIImage *thumbnail = ICDMListThumbnail(frames.images.firstObject);
                    if (!thumbnail) continue;
                    [materials addObject:@{@"id":asset[@"id"], @"name":asset[@"name"],
                        @"filename":asset[@"filename"], @"thumbnail":thumbnail}];
                    if ([asset[@"id"] caseInsensitiveCompare:selectedID] == NSOrderedSame) selectedFrames = frames;
                }
            }
        }
        if (ticket.cancelled) return;
        NSArray *result = [materials copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner || ticket.cancelled || generation != owner.generation || owner.busy) return;
            owner.materials = result; owner.snapshot = snapshot ?: ICDecorationDefaults();
            owner.selectedID = selectedID; owner.preview.frames = selectedFrames;
            owner.previewLabel.text = selectedFrames ? @"当前独立选择 · 预览不会开启功能" :
                (selectedID.length ? @"原独立素材已不可用；可重新选择或清除" : @"未选择独立素材 · 点击下方素材预览和选择");
            owner.navigationItem.prompt = snapshot ? nil : @"独立源配置不可读，未显示未验证素材";
            [owner applyPreviewSettings]; [owner.tableView reloadData]; [owner showPendingError];
        });
    });
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { (void)tableView; return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; return section == 0 ? 1 : (NSInteger)self.materials.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView; return section == 0 ? @"独立选择" : @"已验证 PNG / GIF";
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    return section == 0 ? @"只更改本页独立选择；不影响小岛/展开态，也不自动开启任何开关。" :
        @"仅静态PNG/GIF原文件，最多30MB（31457280字节）、160 帧、单边 4096 像素、累计 32 MiPixels。30MB以内不保证均可解码；不支持视频或动态PNG。可用右上角从文件或照片导入；不转换格式。";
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
    cell.detailTextLabel.text = [asset[@"filename"] isEqualToString:@"media.gif"] ? @"GIF · 点击预览与选择" : @"PNG · 点击预览与选择";
    cell.imageView.image = asset[@"thumbnail"];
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
    NSDictionary *asset = self.materials[(NSUInteger)indexPath.row];
    self.ticket.cancelled = YES; ++self.generation;
    NSUInteger generation = self.generation;
    NSString *uuid = asset[@"id"];
    [self setWorking:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        NSData *data = ICDecorationReadMaterial(uuid);
        ICDecorationFrames *frames = data ? ICDecorationDecode(data) : nil;
        NSDictionary *snapshot = ICReadDecorations();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner) return;
            [owner setWorking:NO];
            if (generation != owner.generation || !owner.visible) return;
            if (!frames || !snapshot) {
                owner.pendingError = @"素材或独立配置已不可读，未更改选择。";
                [owner refreshMaterials]; [owner showPendingError]; return;
            }
            owner.snapshot = snapshot; owner.preview.frames = frames; [owner applyPreviewSettings];
            owner.previewLabel.text = [NSString stringWithFormat:@"预览：%@ · 尚未更改选择", asset[@"name"]];
            UIAlertController *choice = [UIAlertController alertControllerWithTitle:asset[@"name"]
                message:@"预览按本页独立动画配置播放；使用素材不会开启功能。" preferredStyle:UIAlertControllerStyleActionSheet];
            [choice addAction:[UIAlertAction actionWithTitle:@"使用此素材" style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *action) { (void)action; [weakSelf writeSelection:uuid]; }]];
            [choice addAction:[UIAlertAction actionWithTitle:@"仅预览" style:UIAlertActionStyleCancel handler:nil]];
            choice.popoverPresentationController.sourceView = owner.view;
            choice.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(owner.view.bounds), 160, 1, 1);
            [owner presentViewController:choice animated:YES completion:nil];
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
    UIAlertController *choice = [UIAlertController alertControllerWithTitle:@"导入 PNG / GIF 原文件"
        message:@"仅静态PNG/GIF，单个最多30MB（31457280字节）；仍受160帧、4096单边像素及累计解码预算限制，30MB以内不保证均可解码。不支持视频；不会展平GIF或自动选择、开启功能。"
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
    if (!url) { [self setWorking:NO]; return; }
    NSString *name = url.lastPathComponent.stringByDeletingPathExtension;
    __weak typeof(self) weakSelf = self;
    dispatch_async(ICDMMaterialQueue(), ^{
        NSError *error = nil;
        BOOL imported = ICDMImportURL(url, name, &error) != nil;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finishImport:imported error:error]; });
    });
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    __weak typeof(self) weakSelf = self;
    [picker dismissViewControllerAnimated:YES completion:^{
        typeof(self) owner = weakSelf;
        if (!owner) return;
        NSItemProvider *provider = results.firstObject.itemProvider;
        if (!provider) { [owner setWorking:NO]; [owner refreshMaterials]; return; }
        // Only an explicitly registered original PNG/GIF representation, GIF
        // first. No public.image / UIImage / dataRepresentation fallback.
        NSString *type = nil;
        if ([provider.registeredTypeIdentifiers containsObject:UTTypeGIF.identifier]) type = UTTypeGIF.identifier;
        else if ([provider.registeredTypeIdentifiers containsObject:UTTypePNG.identifier]) type = UTTypePNG.identifier;
        if (!type) {
            [owner finishImport:NO error:ICDMMaterialError(@"照片不是 PNG/GIF 原文件；请选择这两种格式，或从文件导入。")];
            return;
        }
        NSString *name = provider.suggestedName ?: @"独立素材";
        [provider loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *url, NSError *providerError) {
            __block NSError *error = providerError;
            __block BOOL imported = NO;
            if (url && !NSThread.isMainThread) {
                // File representation is valid ONLY during this callback.
                // Complete validation + private staging + import before return.
                dispatch_sync(ICDMMaterialQueue(), ^{
                    @autoreleasepool { imported = ICDMImportURL(url, name, &error) != nil; }
                });
            } else if (!error) {
                error = ICDMMaterialError(@"提供方未能提供可后台读取的原文件；请改从文件导入。");
            }
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finishImport:imported error:error]; });
        }];
    }];
}
@end
