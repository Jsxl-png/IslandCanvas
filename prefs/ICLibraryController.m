// SPDX-License-Identifier: MIT
#import "ICLibraryController.h"
#import "../Shared/ICShared.h"
#import <Foundation/Foundation.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>
#import "ICImageImport.h"
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>
#import <string.h>

// Required frameworks: Foundation UIKit Preferences PhotosUI UniformTypeIdentifiers ImageIO.
// No Photos authorization request, private photo APIs, or third-party UI frameworks are used.
NSNotificationName const ICPrefsLibraryDidChangeNotification = @"ICPrefsLibraryDidChange";
static void ICPreferencesChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:ICPrefsLibraryDidChangeNotification object:nil];
    });
}
void ICInstallPreferencesObserver(void) {
    static dispatch_once_t once;
    static char observerToken;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), &observerToken, ICPreferencesChanged,
                                        (__bridge CFStringRef)ICSettingsNotification, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}
static dispatch_queue_t ICLibraryQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.jsxl.islandcanvas.prefs.library", DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static NSString *ICSelectionKey(BOOL expandedSelection) {
    return expandedSelection ? @"expandedSelectedID" : @"selectedID";
}
static NSString *ICScopeName(BOOL expandedSelection) {
    return expandedSelection ? @"展开态" : @"当前小岛";
}
static NSString *ICAssetName(NSDictionary *asset) {
    return [asset[@"name"] isKindOfClass:NSString.class] && [asset[@"name"] length] ? asset[@"name"] : @"未命名素材";
}
static NSString *ICKindLabel(NSDictionary *asset) {
    NSString *kind = asset[@"kind"];
    if ([kind isEqualToString:@"gif"]) return @"GIF 动图";
    return @"图片";
}
static NSString *ICSymbol(NSDictionary *asset) {
    if ([asset[@"kind"] isEqualToString:@"gif"]) return @"photo.on.rectangle.angled";
    return @"photo";
}
static NSError *ICPrefsError(NSString *description) {
    return [NSError errorWithDomain:@"com.jsxl.islandcanvas.prefs" code:1 userInfo:@{NSLocalizedDescriptionKey: description}];
}
static void ICShowMessage(UIViewController *controller, NSString *title, NSString *message) {
    if (!controller.isViewLoaded || !controller.view.window || controller.presentedViewController ||
        (controller.navigationController && controller.navigationController.topViewController != controller) ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}
static NSURL *ICNewStage(NSString *extension, NSError **error) {
    NSString *root = ICRootDirectory();
    NSURL *directory = [[NSURL fileURLWithPath:root isDirectory:YES] URLByAppendingPathComponent:[@"IslandCanvasImport-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:error]) return nil;
    NSString *name = extension.length ? [@"media" stringByAppendingPathExtension:extension.lowercaseString] : @"media";
    return [directory URLByAppendingPathComponent:name];
}
static void ICDisposeStage(NSURL *file) {
    if (file) [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
}
// Complete this bounded, non-symlink copy before the provider callback returns.
static NSURL *ICStageProviderURL(NSURL *url, NSString *type, NSError **error) {
    if (!url.isFileURL) { if (error) *error = ICPrefsError(@"只能导入本地媒体文件。"); return nil; }
    int input = open(url.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    struct stat st;
    const uint64_t limit = 30ull * 1024ull * 1024ull;
    if (input < 0) {
        if (error) *error = ICPrefsError([NSString stringWithFormat:@"无法读取文件：%s", strerror(errno)]);
        return nil;
    }
    if (fstat(input, &st) < 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || (uint64_t)st.st_size > limit) {
        close(input);
        if (error) *error = ICPrefsError(@"仅支持静态图片/GIF，单个文件不得超过 30MB（31457280字节）。");
        return nil;
    }
    NSString *extension = url.pathExtension;
    if (!extension.length || extension.length > 12 || [extension rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet.invertedSet].location != NSNotFound)
        extension = [UTType typeWithIdentifier:type].preferredFilenameExtension ?: @"bin";
    NSURL *staged = ICNewStage(extension, error);
    if (!staged) { close(input); return nil; }
    int output = open(staged.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    BOOL ok = output >= 0;
    uint8_t buffer[65536];
    uint64_t copied = 0;
    while (ok) {
        ssize_t count = read(input, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) { ok = NO; break; }
        if (count == 0) break;
        if ((uint64_t)count > limit - copied) { ok = NO; break; }
        copied += (uint64_t)count;
        ssize_t offset = 0;
        while (offset < count) {
            ssize_t written = write(output, buffer + offset, (size_t)(count - offset));
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) { ok = NO; break; }
            offset += written;
        }
    }
    close(input);
    if (output >= 0 && close(output) < 0) ok = NO;
    if (!ok || !copied) {
        ICDisposeStage(staged);
        if (error) *error = ICPrefsError(@"暂存媒体失败：文件过大、已失效或存储空间不足。");
        return nil;
    }
    return staged;
}
typedef void (^ICStageCompletion)(NSURL *file, NSError *error);
static NSProgress *ICStageProvider(NSItemProvider *provider, ICStageCompletion completion) {
    NSString *type = nil;
    BOOL gif = [provider hasItemConformingToTypeIdentifier:UTTypeGIF.identifier];
    if (gif) type = UTTypeGIF.identifier; // Never flatten GIF with UIImage fallback.
    if (!type) {
        for (NSString *registered in provider.registeredTypeIdentifiers) {
            UTType *candidate = [UTType typeWithIdentifier:registered];
            if ([candidate conformsToType:UTTypeImage] && ![candidate isEqual:UTTypeImage]) {
                type = registered; break;
            }
        }
    }
    if (!type && [provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) type = UTTypeImage.identifier;
    if (!type) { completion(nil, ICPrefsError(@"无法取得受支持的媒体原文件，请改从“文件”导入。")); return nil; }
    NSString *requestedType = type;
    return [provider loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *url, NSError *error) {
        if (url) {
            NSError *copyError = nil;
            NSURL *stage = ICStageProviderURL(url, requestedType, &copyError);
            if (stage && gif) {
                int fd = open(stage.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
                unsigned char signature[6]; ssize_t length=fd>=0 ? read(fd,signature,6) : -1;
                if (fd>=0) close(fd);
                if (length!=6 || (memcmp(signature,"GIF87a",6) && memcmp(signature,"GIF89a",6))) {
                    ICDisposeStage(stage); stage=nil;
                    copyError=ICPrefsError(@"照片提供方未返回 GIF 原件，请从文件导入以保留动画。");
                }
            }
            completion(stage, copyError);
            return;
        }
        // Data/UIImage fallbacks allocate or decode before their size can be
        // checked. Keep this beta file-backed, and never flatten a GIF.
        NSString *message = gif ? @"无法取得 GIF 原文件。请从“文件”导入以保留动画。" :
            @"媒体原文件暂时不可用。请确认已从 iCloud 下载，或改从“文件”导入。";
        completion(nil, error ?: ICPrefsError(message));
    }];
}

@interface ICCoverCell : UITableViewCell
@property(nonatomic, strong) UIImageView *cover;
@property(nonatomic, strong) UILabel *nameLabel;
@property(nonatomic, strong) UILabel *kindLabel;
@property(nonatomic, copy) NSString *representedID;
@end
@implementation ICCoverCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self) return nil;
    _cover = [UIImageView new];
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    _cover.clipsToBounds = YES;
    _cover.layer.cornerRadius = 10;
    _cover.backgroundColor = UIColor.tertiarySystemFillColor;
    _cover.tintColor = UIColor.secondaryLabelColor;
    _cover.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel = [UILabel new];
    _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _nameLabel.adjustsFontForContentSizeCategory = YES;
    _nameLabel.numberOfLines = 0;
    _kindLabel = [UILabel new];
    _kindLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _kindLabel.adjustsFontForContentSizeCategory = YES;
    _kindLabel.textColor = UIColor.secondaryLabelColor;
    _kindLabel.numberOfLines = 0;
    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _kindLabel]];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.spacing = 4;
    labels.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_cover];
    [self.contentView addSubview:labels];
    UILayoutGuide *m = self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_cover.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
        [_cover.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_cover.widthAnchor constraintEqualToConstant:56], [_cover.heightAnchor constraintEqualToConstant:56],
        [_cover.topAnchor constraintGreaterThanOrEqualToAnchor:m.topAnchor],
        [_cover.bottomAnchor constraintLessThanOrEqualToAnchor:m.bottomAnchor],
        [labels.leadingAnchor constraintEqualToAnchor:_cover.trailingAnchor constant:12],
        [labels.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        [labels.topAnchor constraintEqualToAnchor:m.topAnchor constant:4],
        [labels.bottomAnchor constraintEqualToAnchor:m.bottomAnchor constant:-4],
        [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:80]
    ]];
    return self;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.representedID = nil;
    self.cover.image = nil;
    self.accessoryType = UITableViewCellAccessoryNone;
}
@end

@interface ICAssetController : UITableViewController
- (instancetype)initWithAsset:(NSDictionary *)asset expandedSelection:(BOOL)expandedSelection;
@property(nonatomic, readonly) BOOL expandedSelection;
@property(nonatomic, copy) NSDictionary *asset;
@property(nonatomic, copy) NSString *selectedID;
@property(nonatomic, strong) ICMediaView *mediaView;
@property(nonatomic) BOOL requestedPlayback;
@property(nonatomic) BOOL visible;
@property(nonatomic) BOOL busy;
@property(nonatomic) NSUInteger generation;
@property(nonatomic, copy) NSString *loadedID;
@property(nonatomic, weak) UIAlertAction *renameAction;
@property(nonatomic, copy) NSString *pendingError;
- (void)refreshAsset;
- (void)updatePlayback;
- (void)selectAsset;
- (void)renameAsset;
- (void)deleteAsset;
- (void)performChange:(BOOL (^)(NSError **error))change completion:(void (^)(void))completion;
@end

@interface ICLibraryController () <PHPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property(nonatomic, copy) NSArray<NSDictionary *> *assets;
@property(nonatomic, copy) NSString *selectedID;
@property(nonatomic, strong) NSCache<NSString *, UIImage *> *thumbnails;
@property(nonatomic, strong) NSOperationQueue *thumbnailQueue;
@property(nonatomic, strong) NSMutableSet<NSString *> *pendingThumbnails;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) BOOL busy;
@property(nonatomic) NSUInteger importIndex;
@property(nonatomic) NSUInteger importTotal;
@property(nonatomic) NSUInteger importSuccess;
@property(nonatomic, strong) NSMutableArray<NSString *> *importErrors;
@property(nonatomic, copy) NSArray *importItems;
@property(nonatomic) BOOL importFromFiles;
@property(nonatomic) BOOL importExpandedSelection;
@property(nonatomic, copy) NSString *pendingResult;
@property(nonatomic, strong) NSProgress *providerProgress;
@property(nonatomic, strong) NSMutableSet<NSURL *> *scopedURLs;
@property(nonatomic) NSUInteger itemToken;
- (void)refreshLibrary;
- (void)importNext;
- (void)beginImport:(NSArray *)items fromFiles:(BOOL)fromFiles;
- (void)finishImport;
- (void)updateEmptyState;
- (void)showPendingResult;
@end

@implementation ICLibraryController
@synthesize expandedSelection = _expandedSelection;
- (void)setExpandedSelection:(BOOL)expandedSelection {
    if (_expandedSelection == expandedSelection) return;
    _expandedSelection = expandedSelection;
    self.generation++;
    self.selectedID = nil;
    if (self.isViewLoaded) {
        self.title = expandedSelection ? @"展开态素材库" : @"当前小岛素材库";
        [self.tableView reloadData];
        [self refreshLibrary];
    }
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.expandedSelection ? @"展开态素材库" : @"当前小岛素材库";
    self.assets = @[];
    self.thumbnails = [NSCache new];
    self.thumbnails.countLimit = 100;
    self.thumbnails.totalCostLimit = 8 * 1024 * 1024;
    self.pendingThumbnails = [NSMutableSet set];
    self.thumbnailQueue = [NSOperationQueue new];
    self.thumbnailQueue.maxConcurrentOperationCount = 2;
    self.thumbnailQueue.qualityOfService = NSQualityOfServiceUtility;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 86;
    [self.tableView registerClass:ICCoverCell.class forCellReuseIdentifier:@"asset"];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addMaterial)];
    self.navigationItem.rightBarButtonItem.accessibilityLabel = @"导入素材";
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(refreshLibrary) forControlEvents:UIControlEventValueChanged];
    ICInstallPreferencesObserver();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshLibrary) name:ICPrefsLibraryDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationActive) name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self.thumbnailQueue cancelAllOperations];
    [self.providerProgress cancel];
    for (NSURL *url in self.scopedURLs) [url stopAccessingSecurityScopedResource];
}
- (void)applicationActive {
    [self refreshLibrary];
    [self showPendingResult];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshLibrary];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self showPendingResult];
}
- (void)showPendingResult {
    if (self.pendingResult.length && self.view.window && !self.presentedViewController &&
        self.navigationController.topViewController == self && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        NSString *result = self.pendingResult;
        self.pendingResult = nil;
        ICShowMessage(self, @"导入结果", result);
    }
}
- (void)refreshLibrary {
    NSUInteger generation = ++self.generation;
    // Capture UI scope on main; background reads must not follow a later switch.
    BOOL expandedSelection = self.expandedSelection;
    NSString *selectionKey = ICSelectionKey(expandedSelection);
    dispatch_async(ICLibraryQueue(), ^{
        NSArray *assets = ICReadLibrary();
        NSString *selectedID = expandedSelection ? ICSelectedExpandedAsset()[@"id"] : ICReadSettings()[selectionKey];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.generation || expandedSelection != self.expandedSelection) return;
            self.assets = assets ?: @[];
            self.selectedID = selectedID;
            [self.tableView reloadData];
            [self.refreshControl endRefreshing];
            [self updateEmptyState];
        });
    });
}
- (void)updateEmptyState {
    if (self.assets.count) { self.tableView.backgroundView = nil; return; }
    UIView *background = [UIView new];
    UIImageView *symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"photo.on.rectangle.angled"]];
    symbol.tintColor = UIColor.tertiaryLabelColor;
    symbol.contentMode = UIViewContentModeScaleAspectFit;
    UILabel *label = [UILabel new];
    label.text = self.busy ? @"正在导入素材…" : @"还没有素材\n点右上角 ＋ 导入 静态图片/GIF（单个最多30MB/31457280字节）";
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = UIColor.secondaryLabelColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[symbol, label]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [background addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [symbol.heightAnchor constraintEqualToConstant:64],
        [stack.centerXAnchor constraintEqualToAnchor:background.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:background.centerYAnchor],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:background.leadingAnchor constant:24],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:background.trailingAnchor constant:-24]
    ]];
    self.tableView.backgroundView = background;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.assets.count; }
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.busy) return [NSString stringWithFormat:@"正在导入 %lu / %lu，请保持设置在前台…", (unsigned long)MIN(self.importIndex + 1, self.importTotal), (unsigned long)self.importTotal];
    return self.expandedSelection ?
        @"此处只选用展开态素材，不改变当前小岛选用项或任何开关。导入素材共用，仅支持静态图片/GIF，单个最多30MB（31457280字节）；重命名或删除会影响共用素材，删除会清空引用此素材的选用项，不改变开关或其他参数。" :
        @"此处只选用当前小岛素材，不改变展开态选用项或任何开关。导入素材共用，仅支持静态图片/GIF，单个最多30MB（31457280字节）；重命名或删除会影响共用素材，删除会清空引用此素材的选用项，不改变开关或其他参数。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ICCoverCell *cell = [tableView dequeueReusableCellWithIdentifier:@"asset" forIndexPath:indexPath];
    NSDictionary *asset = self.assets[indexPath.row];
    NSString *assetID = asset[@"id"];
    cell.representedID = assetID;
    cell.nameLabel.text = ICAssetName(asset);
    BOOL selected = [self.selectedID isEqualToString:assetID];
    NSString *kind = ICKindLabel(asset);
    if ([asset[@"kind"] isEqualToString:@"gif"] && [asset[@"duration"] doubleValue] > 0) {
        kind = [kind stringByAppendingFormat:@" · %.1f 秒", [asset[@"duration"] doubleValue]];
    }
    cell.kindLabel.text = selected ? [kind stringByAppendingFormat:@" · %@已选用", ICScopeName(self.expandedSelection)] : kind;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryDisclosureIndicator;
    cell.cover.image = [self.thumbnails objectForKey:assetID] ?: [UIImage systemImageNamed:ICSymbol(asset)];
    cell.isAccessibilityElement = YES;
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", ICAssetName(asset), cell.kindLabel.text];
    cell.accessibilityHint = @"轻点以预览和管理素材";
    cell.accessibilityTraits = UIAccessibilityTraitButton | (selected ? UIAccessibilityTraitSelected : 0);
    if (![self.thumbnails objectForKey:assetID] && ![self.pendingThumbnails containsObject:assetID]) {
        [self.pendingThumbnails addObject:assetID];
        __weak typeof(self) weakSelf = self;
        [self.thumbnailQueue addOperationWithBlock:^{
            @autoreleasepool {
                UIImage *thumbnail = ICAssetThumbnail(asset);
                UIImage *decoded = nil;
                if (thumbnail) {
                    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
                    format.scale = 2;
                    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(56, 56) format:format];
                    // Force thumbnail decoding off the main thread and bound the cache footprint.
                    decoded = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) { (void)context;
                        CGSize size = thumbnail.size;
                        CGFloat scale = MAX(56 / MAX(size.width, 1), 56 / MAX(size.height, 1));
                        CGRect rect = CGRectMake((56 - size.width * scale) / 2, (56 - size.height * scale) / 2, size.width * scale, size.height * scale);
                        [thumbnail drawInRect:rect];
                    }];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    ICLibraryController *strongSelf = weakSelf;
                    if (!strongSelf) return;
                    [strongSelf.pendingThumbnails removeObject:assetID];
                    if (decoded) [strongSelf.thumbnails setObject:decoded forKey:assetID cost:112 * 112 * 4];
                    for (ICCoverCell *visible in strongSelf.tableView.visibleCells) {
                        if ([visible.representedID isEqualToString:assetID] && decoded) visible.cover.image = decoded;
                    }
                });
            }
        }];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.busy) return;
    BOOL expandedSelection = self.expandedSelection;
    ICAssetController *detail = [[ICAssetController alloc] initWithAsset:self.assets[indexPath.row] expandedSelection:expandedSelection];
    [self.navigationController pushViewController:detail animated:YES];
}
- (void)addMaterial {
    if (self.busy) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"导入素材" message:@"从照片选取无需授予整个照片图库权限；GIF 优先读取原文件以保留动画。支持系统可解码的静态图片、GIF 和可读取的动态 PNG / WebP，大图自动缩小，不支持视频；单个最多30MB（31457280字节），仍受尺寸、帧数和解码预算限制。每次最多选取 20 项。" preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"从照片选择" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { (void)action;
        PHPickerConfiguration *configuration = [PHPickerConfiguration new];
        configuration.filter = PHPickerFilter.imagesFilter;
        configuration.selectionLimit = 20;
        configuration.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"从文件导入" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { (void)action;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:NO];
        picker.delegate = self;
        picker.allowsMultipleSelection = YES;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    // Both anchors are configured; UIKit uses barButtonItem on iPad and never gets a nil source.
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), self.view.safeAreaInsets.top, 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:^{
        if (!results.count) return;
        NSMutableArray *providers = [NSMutableArray array];
        for (PHPickerResult *result in results) [providers addObject:result.itemProvider];
        [self beginImport:providers fromFiles:NO];
    }];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (self.busy) { [controller dismissViewControllerAnimated:YES completion:nil]; return; }
    // Acquire access while the delegate callback is still live, not after
    // dismissal. Each lease transfers to its worker and is released after copy.
    self.scopedURLs = [NSMutableSet set];
    for (NSURL *url in [urls subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)20, urls.count))]) {
        if (![self.scopedURLs containsObject:url] && [url startAccessingSecurityScopedResource]) [self.scopedURLs addObject:url];
    }
    [controller dismissViewControllerAnimated:YES completion:^{ [self beginImport:urls fromFiles:YES]; }];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    [controller dismissViewControllerAnimated:YES completion:nil];
}
- (void)beginImport:(NSArray *)items fromFiles:(BOOL)fromFiles {
    if (!items.count || self.busy) return;
    self.busy = YES;
    self.importItems = [items subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)20, items.count))];
    self.importFromFiles = fromFiles;
    self.importExpandedSelection = self.expandedSelection;
    self.importIndex = 0;
    self.importTotal = self.importItems.count;
    self.importSuccess = 0;
    self.importErrors = [NSMutableArray array];
    if (items.count > 20) [self.importErrors addObject:@"本次只处理前 20 项，其余素材请分批导入。"];
    self.navigationItem.rightBarButtonItem.enabled = NO;
    self.tableView.userInteractionEnabled = NO;
    [self updateEmptyState];
    [self importNext];
}
- (void)importNext {
    if (self.importIndex >= self.importTotal) { [self finishImport]; return; }
    self.navigationItem.prompt = [NSString stringWithFormat:@"正在导入 %lu / %lu", (unsigned long)self.importIndex + 1, (unsigned long)self.importTotal];
    id item = self.importItems[self.importIndex];
    NSString *name = self.importFromFiles ? [(NSURL *)item lastPathComponent] : [(NSItemProvider *)item suggestedName];
    if (!name.length) name = @"未命名素材";
    NSString *displayName = name.stringByDeletingPathExtension;
    if (!displayName.length) displayName = name;
    NSUInteger token = ++self.itemToken;
    __weak typeof(self) weakSelf = self;
    ICStageCompletion staged = ^(NSURL *file, NSError *stageError) {
        dispatch_async(dispatch_get_main_queue(), ^{
            ICLibraryController *self = weakSelf;
            // Provider completions can arrive after cancellation or the timeout.
            if (!self || !self.busy || token != self.itemToken) {
                dispatch_async(ICLibraryQueue(), ^{ ICDisposeStage(file); });
                return;
            }
            self.itemToken++;
            self.providerProgress = nil;
            dispatch_async(ICLibraryQueue(), ^{
                @autoreleasepool {
                    NSError *error = stageError;
                    NSData *input = file ? [NSData dataWithContentsOfURL:file options:NSDataReadingMappedIfSafe error:&error] : nil;
                    NSData *image = input ? ICNormalizeImport(input, NO, NO, &error) : nil;
                    BOOL ready = image && (input == image || [image writeToURL:file options:NSDataWritingAtomic error:&error]);
                    NSDictionary *asset = ready ? ICImportAsset(file, displayName, &error) : nil;
                    ICDisposeStage(file);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (asset) self.importSuccess++;
                        else [self.importErrors addObject:[NSString stringWithFormat:@"%@：%@", name, error.localizedDescription ?: @"导入失败，文件格式不受支持或已损坏。"]];
                        self.importIndex++;
                        [self importNext];
                    });
                }
            });
        });
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        ICLibraryController *strongSelf = weakSelf;
        if (strongSelf.busy && token == strongSelf.itemToken) {
            strongSelf.itemToken++;
            [strongSelf.providerProgress cancel];
            strongSelf.providerProgress = nil;
            [strongSelf.importErrors addObject:[NSString stringWithFormat:@"%@：读取原文件超时，请确认 iCloud 文件已下载后重试。", name]];
            strongSelf.importIndex++;
            [strongSelf importNext];
        }
    });
    if (self.importFromFiles) {
        NSURL *url = item;
        BOOL leased = [self.scopedURLs containsObject:url];
        [self.scopedURLs removeObject:url]; // The worker now owns this lease.
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
        progress.cancellationHandler = ^{ [coordinator cancel]; };
        self.providerProgress = progress;
        // Coordination may wait on a cloud provider; do not block the serial
        // library queue (refresh, metadata changes and completed imports).
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            BOOL scoped = leased || [url startAccessingSecurityScopedResource];
            __block NSError *copyError = nil;
            __block NSURL *file = nil;
            NSError *coordinationError = nil;
            if (!progress.cancelled) [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges error:&coordinationError byAccessor:^(NSURL *readingURL) {
                if (!progress.cancelled) file = ICStageProviderURL(readingURL, UTTypeData.identifier, &copyError);
            }];
            if (scoped) [url stopAccessingSecurityScopedResource];
            staged(file, copyError ?: coordinationError);
        });
    } else {
        // Sequential providers bound memory, temporary disk usage, and iCloud transfers.
        self.providerProgress = ICStageProvider(item, staged);
    }
}
- (void)finishImport {
    self.busy = NO;
    self.navigationItem.prompt = nil;
    self.navigationItem.rightBarButtonItem.enabled = YES;
    self.tableView.userInteractionEnabled = YES;
    self.importItems = nil;
    for (NSURL *url in self.scopedURLs) [url stopAccessingSecurityScopedResource];
    self.scopedURLs = nil;
    NSMutableString *message = [NSMutableString stringWithFormat:@"已成功导入 %lu 项。", (unsigned long)self.importSuccess];
    if (self.importSuccess) [message appendFormat:@"\n点开素材可预览并设为%@素材；选用项及所有开关保持不变。", ICScopeName(self.importExpandedSelection)];
    if (self.importErrors.count) {
        [message appendString:@"\n\n未完成的项目：\n"];
        [message appendString:[[self.importErrors subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)5, self.importErrors.count))] componentsJoinedByString:@"\n"]];
        if (self.importErrors.count > 5) [message appendFormat:@"\n另有 %lu 条错误。可分批重试。", (unsigned long)self.importErrors.count - 5];
    }
    self.importErrors = nil;
    [self refreshLibrary];
    self.pendingResult = message;
    [self showPendingResult];
}
@end

@implementation ICAssetController
- (instancetype)initWithAsset:(NSDictionary *)asset expandedSelection:(BOOL)expandedSelection {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) { _asset = [asset copy]; _expandedSelection = expandedSelection; _requestedPlayback = YES; }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = ICAssetName(self.asset);
    self.navigationItem.prompt = [NSString stringWithFormat:@"%@素材预览", ICScopeName(self.expandedSelection)];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 50;
    self.mediaView = [[ICMediaView alloc] initWithFrame:CGRectZero];
    self.mediaView.backgroundColor = UIColor.blackColor;
    self.mediaView.clipsToBounds = YES;
    self.mediaView.active = NO;
    ICInstallPreferencesObserver();
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(refreshAsset) name:ICPrefsLibraryDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(appInactive) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(appInactive) name:UIApplicationDidEnterBackgroundNotification object:nil];
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    _mediaView.active = NO;
    [_mediaView loadAsset:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshAsset];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.visible = YES;
    [self updatePlayback];
    if (self.pendingError.length) {
        NSString *message = self.pendingError;
        self.pendingError = nil;
        self.mediaView.active = NO;
        [self showError:message];
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    self.visible = NO;
    self.mediaView.active = NO;
}
- (void)appInactive { self.mediaView.active = NO; }
- (void)appActive { [self refreshAsset]; [self updatePlayback]; }
- (void)updatePlayback {
    BOOL top = self.navigationController.topViewController == self;
    self.mediaView.active = self.visible && top && self.requestedPlayback && self.asset != nil && !self.presentedViewController && !self.busy && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}
- (void)refreshAsset {
    NSUInteger generation = ++self.generation;
    NSString *assetID = self.asset[@"id"];
    if (!assetID) return;
    BOOL expandedSelection = self.expandedSelection;
    NSString *selectionKey = ICSelectionKey(expandedSelection);
    dispatch_async(ICLibraryQueue(), ^{
        NSDictionary *found = nil;
        for (NSDictionary *candidate in ICReadLibrary()) if ([candidate[@"id"] isEqualToString:assetID]) { found = candidate; break; }
        NSDictionary *all = ICReadSettings();
        NSDictionary *settings = expandedSelection ? ICExpandedDisplaySettings(all) : all;
        NSString *selectedID = expandedSelection ? ICSelectedExpandedAsset()[@"id"] : all[selectionKey];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.generation || expandedSelection != self.expandedSelection) return;
            self.asset = found;
            self.selectedID = selectedID;
            self.mediaView.speed = [settings[@"speed"] doubleValue];
            self.mediaView.fitMode = [settings[@"fitMode"] integerValue];
            if (expandedSelection) {
                self.mediaView.rotatesImages = [settings[@"rotateArtwork"] boolValue];
                self.mediaView.rotationDuration = [settings[@"rotationDuration"] doubleValue];
            }
            self.title = found ? ICAssetName(found) : @"素材已移除";
            if (![self.loadedID isEqualToString:found[@"id"]]) {
                self.loadedID = found[@"id"];
                [self.mediaView loadAsset:found];
            }
            [self.tableView reloadData];
            [self updatePlayback];
        });
    });
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return self.asset && ![self.asset[@"kind"] isEqualToString:@"image"] ? 2 : 1;
    return section == 1 ? 2 : 3;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @[self.expandedSelection ? @"展开态素材预览" : @"当前小岛素材预览", @"素材信息", @"管理共用素材"][section];
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (!self.asset && section == 0) return @"此素材已被移除，请返回素材库。";
    if (section == 0) return self.expandedSelection ?
        @"此处放大预览仅使用展开态的速度、裁切与旋转设置；实际大小、位置和透明度请返回展开态独立设置调整。仅支持静态图片/GIF，不支持视频。" :
        @"此处为当前小岛放大预览，使用当前小岛的速度和适配方式；实际大小、位置和透明度请返回主设置调整。仅支持静态图片/GIF，不支持视频。";
    if (section == 2) return self.expandedSelection ?
        @"选用只改变展开态素材，不影响当前小岛，也不会打开任何开关。重命名和删除针对共用素材；删除会清空引用此素材的选用项，不改变开关或其他参数，且不可撤销。" :
        @"选用只改变当前小岛素材，不影响展开态，也不会打开任何开关。重命名和删除针对共用素材；删除会清空引用此素材的选用项，不改变开关或其他参数，且不可撤销。";
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && indexPath.row == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"preview"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"preview"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = UIColor.blackColor;
        if (self.mediaView.superview != cell.contentView) {
            [self.mediaView removeFromSuperview];
            self.mediaView.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:self.mediaView];
            [NSLayoutConstraint activateConstraints:@[
                [self.mediaView.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:12],
                [self.mediaView.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-12],
                [self.mediaView.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
                [self.mediaView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12]
            ]];
        }
        cell.isAccessibilityElement = YES;
        cell.accessibilityLabel = self.asset ? [@"素材预览：" stringByAppendingString:ICAssetName(self.asset)] : @"素材已移除";
        cell.accessibilityTraits = UIAccessibilityTraitImage;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"detail"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"detail"];
    UIListContentConfiguration *content = cell.defaultContentConfiguration;
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    content.textProperties.color = UIColor.labelColor;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.userInteractionEnabled = NO;
    cell.accessibilityTraits = UIAccessibilityTraitStaticText;
    BOOL available = self.asset && !self.busy;
    if (indexPath.section == 1) {
        content.text = indexPath.row == 0 ? @"名称" : @"媒体类型";
        content.secondaryText = indexPath.row == 0 ? (self.asset ? ICAssetName(self.asset) : @"素材已移除") : (self.asset ? ICKindLabel(self.asset) : @"不可用");
        if (indexPath.row == 1 && [self.asset[@"duration"] doubleValue] > 0)
            content.secondaryText = [content.secondaryText stringByAppendingFormat:@" · %.2f 秒", [self.asset[@"duration"] doubleValue]];
    } else {
        cell.userInteractionEnabled = available;
        cell.selectionStyle = available ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        cell.accessibilityTraits = UIAccessibilityTraitButton | (available ? 0 : UIAccessibilityTraitNotEnabled);
        content.textProperties.color = available ? self.view.tintColor : UIColor.tertiaryLabelColor;
        if (indexPath.section == 0) {
            content.text = self.requestedPlayback ? @"暂停预览" : @"播放预览";
            content.image = [UIImage systemImageNamed:self.requestedPlayback ? @"pause.circle" : @"play.circle"];
        } else if (indexPath.row == 0) {
            BOOL selected = [self.selectedID isEqualToString:self.asset[@"id"]];
            NSString *scope = ICScopeName(self.expandedSelection);
            content.text = selected ? [NSString stringWithFormat:@"取消%@选用", scope] : [NSString stringWithFormat:@"设为%@素材", scope];
            content.secondaryText = selected ? [NSString stringWithFormat:@"此素材已被%@选用", scope] : @"仅改变此处选用项，保留另一处素材、所有开关及参数";
            content.image = [UIImage systemImageNamed:selected ? @"checkmark.circle.fill" : @"circle"];
        } else if (indexPath.row == 1) {
            content.text = @"重命名";
            content.image = [UIImage systemImageNamed:@"pencil"];
        } else {
            content.text = @"删除素材…";
            content.image = [UIImage systemImageNamed:@"trash"];
            if (available) content.textProperties.color = UIColor.systemRedColor;
        }
    }
    content.imageProperties.tintColor = content.textProperties.color;
    cell.contentConfiguration = content;
    return cell;
}
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 0 && indexPath.row == 0 ? MIN(320, MAX(180, CGRectGetWidth(tableView.bounds) * .65)) : UITableViewAutomaticDimension;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.busy || !self.asset) return;
    if (indexPath.section == 0 && indexPath.row == 1) {
        self.requestedPlayback = !self.requestedPlayback;
        [self updatePlayback];
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    } else if (indexPath.section == 2) {
        if (indexPath.row == 0) [self selectAsset];
        else if (indexPath.row == 1) [self renameAsset];
        else [self deleteAsset];
    }
}
// Explicit dismissal supplies a completion for resuming preview after alerts.
- (void)closeAlert:(UIAlertController *)alert then:(void (^)(void))completion {
    [alert dismissViewControllerAnimated:YES completion:^{
        if (completion) completion();
        [self updatePlayback];
    }];
}
- (void)showError:(NSString *)message {
    if (!self.visible || !self.view.window || self.presentedViewController ||
        self.navigationController.topViewController != self || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        self.pendingError = message;
        return;
    }
    self.mediaView.active = NO;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"操作失败" message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *weakAlert = alert;
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { (void)action;
        [weakSelf closeAlert:weakAlert then:nil];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)performChange:(BOOL (^)(NSError **error))change completion:(void (^)(void))completion {
    if (self.busy || !self.asset) return;
    self.busy = YES;
    self.generation++;
    self.navigationItem.prompt = @"正在保存…";
    [self updatePlayback];
    [self.tableView reloadData];
    dispatch_async(ICLibraryQueue(), ^{
        NSError *error = nil;
        BOOL success = change(&error);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO;
            self.navigationItem.prompt = [NSString stringWithFormat:@"%@素材预览", ICScopeName(self.expandedSelection)];
            if (success && completion) completion();
            else {
                [self refreshAsset];
                if (!success) [self showError:error.localizedDescription ?: @"无法更新素材，请检查目录权限或稍后重试。"];
            }
        });
    });
}
- (void)selectAsset {
    NSString *assetID = [self.selectedID isEqualToString:self.asset[@"id"]] ? @"" : self.asset[@"id"];
    if (!assetID) return;
    // Capture the write key on main before dispatching a shared-store change.
    BOOL expandedSelection = self.expandedSelection;
    NSString *selectionKey = ICSelectionKey(expandedSelection);
    [self performChange:^BOOL(NSError **error) {
        // Partial update changes exactly one scope and never enables either island.
        return ICWriteSettings(@{selectionKey:assetID}, error);
    } completion:nil];
}
- (NSString *)cleanName:(NSString *)name {
    return [[[name ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@""] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
- (void)renameNameChanged:(UITextField *)field {
    NSString *name = [self cleanName:field.text];
    self.renameAction.enabled = name.length > 0 && name.length <= 128;
}
- (void)renameAsset {
    if (self.presentedViewController || !self.asset) return;
    NSString *assetID = self.asset[@"id"];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"重命名素材" message:@"请输入 1–128 个字符。名称仅用于显示，不会修改原媒体文件。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = ICAssetName(self.asset);
        field.placeholder = @"素材名称";
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.accessibilityLabel = @"素材名称";
        [field addTarget:self action:@selector(renameNameChanged:) forControlEvents:UIControlEventEditingChanged];
    }];
    __weak UIAlertController *weakAlert = alert;
    __weak typeof(self) weakSelf = self;
    UIAlertAction *save = [UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { (void)action;
        ICAssetController *strongSelf = weakSelf;
        NSString *name = [strongSelf cleanName:weakAlert.textFields.firstObject.text];
        [strongSelf closeAlert:weakAlert then:^{
            if (!name.length || name.length > 128) return;
            [strongSelf performChange:^BOOL(NSError **error) { return ICRenameAsset(assetID, name, error); } completion:nil];
        }];
    }];
    self.renameAction = save;
    [alert addAction:save];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) { (void)action;
        [weakSelf closeAlert:weakAlert then:nil];
    }]];
    [self renameNameChanged:alert.textFields.firstObject];
    self.mediaView.active = NO;
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)deleteAsset {
    if (self.presentedViewController || !self.asset) return;
    NSString *assetID = self.asset[@"id"];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除素材？" message:[NSString stringWithFormat:@"将从共用素材库永久移除“%@”。删除会清空引用此素材的选用项，不改变开关或其他参数；两处均无法再显示此素材。原始照片或文件不会被删除。此操作不可撤销。", ICAssetName(self.asset)] preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *weakAlert = alert;
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) { (void)action;
        ICAssetController *strongSelf = weakSelf;
        [strongSelf closeAlert:weakAlert then:^{
            [strongSelf performChange:^BOOL(NSError **error) { return ICDeleteAsset(assetID, error); } completion:^{
                strongSelf.asset = nil;
                strongSelf.loadedID = nil;
                strongSelf.mediaView.active = NO;
                [strongSelf.mediaView loadAsset:nil];
                if (strongSelf.navigationController.topViewController == strongSelf) [strongSelf.navigationController popViewControllerAnimated:YES];
                else [strongSelf.tableView reloadData];
            }];
        }];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) { (void)action;
        [weakSelf closeAlert:weakAlert then:nil];
    }]];
    self.mediaView.active = NO;
    [self presentViewController:alert animated:YES completion:nil];
}
@end
