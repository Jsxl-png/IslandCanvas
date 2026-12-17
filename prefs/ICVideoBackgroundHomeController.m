// SPDX-License-Identifier: MIT
#import "ICVideoBackgroundController.h"
#import <Preferences/PSSpecifier.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <sys/stat.h>

// Pure gates exercised by the host-side regression, also used by production.
static int ICVBHomeCanEdit(int readable, int busy) { return readable && !busy; }
static int ICVBHomeTicketValid(unsigned long long current, unsigned long long request,
    long activeSlot, long requestedSlot, int visible, int cancelled) {
    return current == request && activeSlot == requestedSlot && visible && !cancelled;
}
static long ICVBHomeEffectiveScope(long scope, int hasSelection) {
    return !hasSelection && (scope == ICVideoBackgroundLibraryScopeCompact ||
        scope == ICVideoBackgroundLibraryScopeExpanded) ? ICVideoBackgroundLibraryScopeMain : scope;
}
static int ICVBHomeVideoBounds(double duration, double width, double height) {
    return isfinite(duration) && duration > 0 && duration <= 600 && isfinite(width) &&
        isfinite(height) && width >= 1 && height >= 1 && width <= 3840 && height <= 3840 &&
        width * height <= 8294400;
}
static BOOL ICVBHomeSameFile(const struct stat *a, const struct stat *b) {
    return S_ISREG(a->st_mode) && S_ISREG(b->st_mode) && a->st_dev == b->st_dev &&
        a->st_ino == b->st_ino && a->st_size == b->st_size &&
        a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec && a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec &&
        a->st_ctimespec.tv_sec == b->st_ctimespec.tv_sec && a->st_ctimespec.tv_nsec == b->st_ctimespec.tv_nsec;
}
static UIImage *ICVBHomeImage(NSURL *url, NSProgress *request) {
    CGImageSourceRef source=CGImageSourceCreateWithURL((__bridge CFURLRef)url,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
    if (!source) return nil;
    BOOL gif=[url.pathExtension.lowercaseString isEqual:@"gif"];
    CFStringRef type=CGImageSourceGetType(source); size_t count=CGImageSourceGetCount(source);
    BOOL ok=type && CFEqual(type,gif?CFSTR("com.compuserve.gif"):CFSTR("public.png")) &&
        CGImageSourceGetStatus(source)==kCGImageStatusComplete && count>0 && count<=(gif?40:1);
    NSMutableArray<UIImage *> *frames=[NSMutableArray array]; double pixels=0,duration=0;
    for(size_t i=0;ok && i<count;++i) { @autoreleasepool {
        if(request.cancelled){ok=NO;break;}
        NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,i,NULL));
        double w=[props[(id)kCGImagePropertyPixelWidth] doubleValue],h=[props[(id)kCGImagePropertyPixelHeight] doubleValue];
        if(!ICVBHomeVideoBounds(1,w,h) || (gif && (w>1600 || h>1600 || w*h>10000000-pixels))){ok=NO;break;}
        pixels+=w*h;
        CGImageRef image=CGImageSourceCreateThumbnailAtIndex(source,i,(__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(id)kCGImageSourceCreateThumbnailWithTransform:@YES,
            (id)kCGImageSourceShouldCacheImmediately:@YES,(id)kCGImageSourceThumbnailMaxPixelSize:gif?@256:@420});
        if(!image){ok=NO;break;}
        UIImage *frame=[UIImage imageWithCGImage:image]; CGImageRelease(image);
        if(!frame){ok=NO;break;} [frames addObject:frame];
        NSDictionary *info=props[(id)kCGImagePropertyGIFDictionary];
        double delay=[info[(id)kCGImagePropertyGIFUnclampedDelayTime]?:info[(id)kCGImagePropertyGIFDelayTime] doubleValue];
        duration+=isfinite(delay)&&delay>0?MIN(10.,MAX(1./24.,delay)):.1;
    }}
    CFRelease(source);
    if(!ok || !frames.count || request.cancelled)return nil;
    return frames.count>1?[UIImage animatedImageWithImages:frames duration:duration]:frames.firstObject;
}
static AVAsset *ICVBHomeVideo(NSURL *url) {
    AVURLAsset *source=[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@NO}];
    NSArray<AVAssetTrack *> *tracks=[source tracksWithMediaType:AVMediaTypeVideo];
    if(!source.playable || tracks.count!=1 || !CMTIME_IS_NUMERIC(source.duration))return nil;
    AVAssetTrack *track=tracks.firstObject; CGAffineTransform transform=track.preferredTransform;
    if(!isfinite(transform.a)||!isfinite(transform.b)||!isfinite(transform.c)||!isfinite(transform.d)||
        !isfinite(transform.tx)||!isfinite(transform.ty))return nil;
    CGSize size=CGSizeApplyAffineTransform(track.naturalSize,transform);
    if(!ICVBHomeVideoBounds(CMTimeGetSeconds(source.duration),fabs(size.width),fabs(size.height)))return nil;
    // A video-only composition: muting is additional protection, never change the audio session.
    AVMutableComposition *asset=[AVMutableComposition composition];
    AVMutableCompositionTrack *video=[asset addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    if(!video || ![video insertTimeRange:CMTimeRangeMake(kCMTimeZero,source.duration) ofTrack:track atTime:kCMTimeZero error:nil])return nil;
    video.preferredTransform=transform; return asset;
}
static NSDictionary *ICVBHomePrepare(NSDictionary *settings, ICVideoBackgroundLibraryScope requestedScope, NSProgress *request) {
    NSString *identifier=ICVideoBackgroundSelectedIDForIndependentScope(settings,requestedScope);
    ICVideoBackgroundLibraryScope scope=(ICVideoBackgroundLibraryScope)ICVBHomeEffectiveScope(requestedScope,identifier.length>0);
    identifier=ICVideoBackgroundSelectedIDForIndependentScope(settings,scope);
    if(!identifier.length || request.cancelled)return @{};
    NSURL *url=ICVideoBackgroundMaterialURL(scope,identifier); struct stat before,after;
    if(!url || lstat(url.fileSystemRepresentation,&before)!=0 || !S_ISREG(before.st_mode))return @{};
    NSString *ext=url.pathExtension.lowercaseString; UIImage *image=nil; AVAsset *asset=nil;
    if([@[@"mp4",@"mov",@"m4v"] containsObject:ext])asset=ICVBHomeVideo(url);
    else image=ICVBHomeImage(url,request);
    NSURL *verified=ICVideoBackgroundMaterialURL(scope,identifier);
    if(request.cancelled || ![verified isEqual:url] || lstat(url.fileSystemRepresentation,&after)!=0 || !ICVBHomeSameFile(&before,&after))return @{};
    return image?@{@"image":image}:(asset?@{@"asset":asset}:@{});
}
@interface ICVBHomeMediaView : UIView
@property(nonatomic,strong) UIImageView *imageView;
@property(nonatomic,strong) AVPlayerLayer *videoLayer;
@property(nonatomic,strong) AVQueuePlayer *player;
@property(nonatomic,strong) AVPlayerLooper *looper;
- (void)clearMedia;
- (void)installMedia:(NSDictionary *)media;
@end
@implementation ICVBHomeMediaView
- (instancetype)initWithFrame:(CGRect)frame {
    if((self=[super initWithFrame:frame])){ self.clipsToBounds=YES; self.userInteractionEnabled=NO;
        _imageView=[UIImageView new]; _imageView.contentMode=UIViewContentModeScaleAspectFill; [self addSubview:_imageView]; }
    return self;
}
- (void)layoutSubviews { [super layoutSubviews]; self.imageView.frame=self.bounds; self.videoLayer.frame=self.bounds; }
- (void)clearMedia {
    [self.player pause]; [self.looper disableLooping]; [self.player removeAllItems]; self.looper=nil;
    self.videoLayer.player=nil; [self.videoLayer removeFromSuperlayer]; self.videoLayer=nil; self.player=nil;
    [self.imageView stopAnimating]; self.imageView.image=nil;
}
- (void)installMedia:(NSDictionary *)media {
    [self clearMedia]; self.imageView.image=media[@"image"];
    AVAsset *asset=media[@"asset"]; if(!asset)return;
    self.player=[AVQueuePlayer queuePlayerWithItems:@[]]; self.player.muted=YES; self.player.volume=0;
    self.looper=[AVPlayerLooper playerLooperWithPlayer:self.player templateItem:[AVPlayerItem playerItemWithAsset:asset]];
    self.videoLayer=[AVPlayerLayer playerLayerWithPlayer:self.player]; self.videoLayer.videoGravity=AVLayerVideoGravityResizeAspectFill;
    self.videoLayer.frame=self.bounds; [self.layer addSublayer:self.videoLayer]; [self.player play];
}
- (void)dealloc { [_player pause]; [_looper disableLooping]; [_player removeAllItems]; _videoLayer.player=nil; }
@end

static dispatch_queue_t ICVBHomeWriteQueue(void) {
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once, ^{ queue=dispatch_queue_create("com.jsxl.islandcanvas.videobackground.home", DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static dispatch_queue_t ICVBHomePreviewQueue(void) {
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once, ^{ queue=dispatch_queue_create("com.jsxl.islandcanvas.videobackground.home-preview", DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static void ICVBHomeAlert(UIViewController *controller, NSString *message) {
    if (!controller.viewIfLoaded.window || controller.presentedViewController) return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"视频背景" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}

@interface ICVBSourceHeaderView : UIView
@property(nonatomic,strong) UILabel *masterLabel;
@property(nonatomic,strong) UILabel *masterHint;
@property(nonatomic,strong) UISwitch *masterSwitch;
@property(nonatomic,strong) UILabel *previewLabel;
@property(nonatomic,strong) UIView *preview;
@property(nonatomic,strong) UIView *mainShell;
@property(nonatomic,strong) UIView *smallShell;
@property(nonatomic,strong) ICVBHomeMediaView *primaryMedia;
@property(nonatomic,strong) ICVBHomeMediaView *compactMedia;
@property(nonatomic,strong) UILabel *previewHint;
@property(nonatomic,strong) UISegmentedControl *segments;
@property(nonatomic,strong) UIButton *sharedButton;
@property(nonatomic,strong) UIButton *rimButton;
@end

@implementation ICVBSourceHeaderView
- (instancetype)initWithFrame:(CGRect)frame {
    self=[super initWithFrame:frame]; if(!self)return nil;
    self.backgroundColor=UIColor.systemBackgroundColor;
    _masterLabel=[UILabel new]; _masterLabel.text=@"启用灵动岛视频背景"; _masterLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _masterHint=[UILabel new]; _masterHint.text=@"VideoIslandEnabled · 默认关闭"; _masterHint.textColor=UIColor.secondaryLabelColor; _masterHint.font=[UIFont preferredFontForTextStyle:UIFontTextStyleCaption2];
    _masterSwitch=[UISwitch new]; _masterSwitch.accessibilityLabel=@"启用灵动岛视频背景";
    _previewLabel=[UILabel new]; _previewLabel.text=@"预览"; _previewLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _preview=[UIView new]; _preview.backgroundColor=UIColor.tertiarySystemGroupedBackgroundColor; _preview.layer.cornerRadius=12; _preview.layer.masksToBounds=YES;
    _mainShell=[UIView new]; _mainShell.backgroundColor=UIColor.blackColor; _mainShell.layer.cornerRadius=23; _mainShell.layer.shadowColor=UIColor.blackColor.CGColor; _mainShell.layer.shadowOpacity=.28; _mainShell.layer.shadowRadius=8;
    UIView *cover=[UIView new]; cover.backgroundColor=[UIColor colorWithRed:.25 green:.72 blue:.93 alpha:1]; cover.layer.cornerRadius=18; cover.tag=9101;
    [_mainShell addSubview:cover];
    UIView *wave=[UIView new]; wave.backgroundColor=[UIColor colorWithRed:.45 green:.48 blue:1 alpha:1]; wave.layer.cornerRadius=4; wave.tag=9102; [_mainShell addSubview:wave];
    _smallShell=[UIView new]; _smallShell.backgroundColor=UIColor.blackColor; _smallShell.layer.cornerRadius=15; _smallShell.layer.shadowColor=UIColor.blackColor.CGColor; _smallShell.layer.shadowOpacity=.25; _smallShell.layer.shadowRadius=5;
    UIView *smallDot=[UIView new]; smallDot.backgroundColor=[UIColor colorWithRed:1 green:.37 blue:.5 alpha:1]; smallDot.layer.cornerRadius=6.5; smallDot.tag=9103; [_smallShell addSubview:smallDot];
    _primaryMedia=[ICVBHomeMediaView new]; _compactMedia=[ICVBHomeMediaView new];
    [_mainShell insertSubview:_primaryMedia atIndex:0]; [_smallShell insertSubview:_compactMedia atIndex:0];
    _previewHint=[UILabel new]; _previewHint.text=@"系统轮廓保持可见，素材准备后替换"; _previewHint.textColor=UIColor.secondaryLabelColor; _previewHint.font=[UIFont preferredFontForTextStyle:UIFontTextStyleCaption2]; _previewHint.textAlignment=NSTextAlignmentCenter;
    [_preview addSubview:_mainShell]; [_preview addSubview:_smallShell]; [_preview addSubview:_previewHint];
    _segments=[[UISegmentedControl alloc]initWithItems:@[@"共用背景",@"展开时的背景",@"小型灵动岛"]]; _segments.selectedSegmentIndex=0; _segments.apportionsSegmentWidthsByContent=YES; _segments.accessibilityLabel=@"视频背景素材槽";
    _sharedButton=[UIButton buttonWithType:UIButtonTypeSystem]; [_sharedButton setTitle:@"使用共用背景" forState:UIControlStateNormal]; _sharedButton.titleLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; _sharedButton.layer.cornerRadius=8; _sharedButton.layer.borderWidth=.5; _sharedButton.layer.borderColor=UIColor.separatorColor.CGColor;
    _rimButton=[UIButton buttonWithType:UIButtonTypeSystem]; [_rimButton setTitle:@"隐藏系统边框" forState:UIControlStateNormal]; _rimButton.titleLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; _rimButton.layer.cornerRadius=8; _rimButton.layer.borderWidth=.5; _rimButton.layer.borderColor=UIColor.separatorColor.CGColor;
    for(UIView *view in @[_masterLabel,_masterHint,_masterSwitch,_previewLabel,_preview,_segments,_sharedButton,_rimButton]){view.translatesAutoresizingMaskIntoConstraints=YES;[self addSubview:view];}
    return self;
}
- (CGSize)intrinsicContentSize { return CGSizeMake(UIViewNoIntrinsicMetric,272); }
- (void)layoutSubviews {
    [super layoutSubviews]; CGFloat w=self.bounds.size.width; CGFloat half=MAX(80,(w-50)/2.0);
    self.masterLabel.frame=CGRectMake(20,12,w-92,24); self.masterHint.frame=CGRectMake(20,36,w-92,18); self.masterSwitch.frame=CGRectMake(w-71,18,51,31);
    self.previewLabel.frame=CGRectMake(20,63,w-40,22); self.preview.frame=CGRectMake(20,87,w-40,86);
    self.mainShell.frame=CGRectMake(20,18,MIN(190,w-100),42); self.smallShell.frame=CGRectMake(w-72,51,54,25); self.previewHint.frame=CGRectMake(20,65,w-40,16);
    UIView *cover=[self.mainShell viewWithTag:9101]; cover.frame=CGRectMake(4,3,36,36); UIView *wave=[self.mainShell viewWithTag:9102]; wave.frame=CGRectMake(self.mainShell.bounds.size.width-50,17,35,8);
    self.primaryMedia.frame=self.mainShell.bounds; self.primaryMedia.layer.cornerRadius=self.mainShell.layer.cornerRadius;
    self.compactMedia.frame=self.smallShell.bounds; self.compactMedia.layer.cornerRadius=self.smallShell.layer.cornerRadius;
    [self.smallShell viewWithTag:9103].frame=CGRectMake(5,6,13,13);
    self.segments.frame=CGRectMake(20,181,w-40,34); self.sharedButton.frame=CGRectMake(20,224,half,36); self.rimButton.frame=CGRectMake(30+half,224,half,36);
}
@end

@interface ICVideoBackgroundHomeController ()
@property(nonatomic,strong) ICVBSourceHeaderView *sourceHeader;
@property(nonatomic) NSInteger activeSlot;
@property(nonatomic) NSUInteger sourceRevision;
@property(nonatomic) BOOL sourceBusy;
@property(nonatomic) BOOL sourceReadable;
@property(nonatomic) BOOL previewVisible;
@property(nonatomic,strong) NSProgress *previewRequest;
@end

@implementation ICVideoBackgroundHomeController
/* Source preference compatibility: VideoIslandEnabled and
 * VideoIslandHideBlackRim map to IslandCanvas's strict enabled and
 * hideBlackPill keys; the visible module keeps the source wording. */
- (NSString *)videoSettingsResourceName { return @"VideoBackgroundHome"; }
- (NSString *)videoSettingsTitle { return @"视频背景"; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.activeSlot=0;
    [self installSourceHeader];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sourceBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sourceResignedActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [self updateSourceControls];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.previewVisible=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    [self refreshSourceHeader];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated]; self.previewVisible=NO; [self invalidateSourcePreview];
}
- (void)sourceResignedActive:(NSNotification *)note {
    self.previewVisible=NO; [self invalidateSourcePreview];
}
- (void)sourceBecameActive:(NSNotification *)note {
    if(self.viewIfLoaded.window && self.navigationController.topViewController==self){
        self.previewVisible=YES; [self refreshSourceHeader];
    }
}
- (void)invalidateSourcePreview {
    ++self.sourceRevision; [self.previewRequest cancel]; self.previewRequest=nil;
    [self.sourceHeader.primaryMedia clearMedia]; [self.sourceHeader.compactMedia clearMedia];
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; [_previewRequest cancel]; }
- (void)reloadConfiguration { [super reloadConfiguration]; [self refreshSourceHeader]; }
- (void)updateSourceControls {
    BOOL editable=ICVBHomeCanEdit(self.sourceReadable,self.sourceBusy);
    self.sourceHeader.masterSwitch.enabled=editable; self.sourceHeader.rimButton.enabled=editable;
    self.sourceHeader.sharedButton.enabled=editable && self.activeSlot!=0;
    self.sourceHeader.segments.enabled=!self.sourceBusy;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UITableView *table=(UITableView *)[self valueForKey:@"table"];
    if (table && self.sourceHeader && !CGSizeEqualToSize(self.sourceHeader.frame.size,CGSizeMake(table.bounds.size.width,272))) {
        self.sourceHeader.frame=CGRectMake(0,0,table.bounds.size.width,272);
        table.tableHeaderView=self.sourceHeader;
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshSourceHeader];
}
- (void)installSourceHeader {
    UITableView *table=(UITableView *)[self valueForKey:@"table"]; if(!table)return;
    self.sourceHeader=[[ICVBSourceHeaderView alloc]initWithFrame:CGRectMake(0,0,table.bounds.size.width,272)];
    [self.sourceHeader.masterSwitch addTarget:self action:@selector(sourceMasterChanged:) forControlEvents:UIControlEventValueChanged];
    [self.sourceHeader.segments addTarget:self action:@selector(sourceSlotChanged:) forControlEvents:UIControlEventValueChanged];
    [self.sourceHeader.sharedButton addTarget:self action:@selector(useSharedBackground:) forControlEvents:UIControlEventTouchUpInside];
    [self.sourceHeader.rimButton addTarget:self action:@selector(toggleSystemRim:) forControlEvents:UIControlEventTouchUpInside];
    table.tableHeaderView=self.sourceHeader;
}
- (ICVideoBackgroundLibraryScope)sourceScope {
    return self.activeSlot==1?ICVideoBackgroundLibraryScopeExpanded:(self.activeSlot==2?ICVideoBackgroundLibraryScopeCompact:ICVideoBackgroundLibraryScopeMain);
}
- (NSString *)sourceSelectionKey {
    return self.activeSlot==1?@"expandedSelectedID":(self.activeSlot==2?@"compactSelectedID":@"mainSelectedID");
}
- (void)sourceSlotChanged:(UISegmentedControl *)control {
    self.activeSlot=control.selectedSegmentIndex; [self refreshSourceHeader];
}
- (void)openLibrary {
    [self.navigationController pushViewController:[[ICVideoBackgroundLibraryController alloc]initWithScope:[self sourceScope]] animated:YES];
}
- (void)writeSourcePatch:(NSDictionary *)patch completion:(void (^)(BOOL,NSString *))completion {
    [self performSourceWrite:patch toggleRim:NO completion:completion];
}
- (void)performSourceWrite:(NSDictionary *)patch toggleRim:(BOOL)toggleRim completion:(void (^)(BOOL,NSString *))completion {
    if(!ICVBHomeCanEdit(self.sourceReadable,self.sourceBusy))return;
    self.sourceBusy=YES; [self invalidateSourcePreview]; [self updateSourceControls];
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBHomeWriteQueue(), ^{
        NSError *error=nil; NSDictionary *before=ICVideoBackgroundReadSettingsWithError(&error);
        NSDictionary *changes=toggleRim?@{@"hideBlackPill":@(![before[@"hideBlackPill"] boolValue])}:patch;
        BOOL ok=before && ICVideoBackgroundWriteSettings(changes,&error);
        NSDictionary *verified=ICVideoBackgroundReadSettingsWithError(NULL); ok=ok&&verified!=nil;
        NSString *message=ok?nil:(error.localizedDescription?:@"无法验证视频背景配置，请重新载入设置。");
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf; if(!self)return;
            // Always release this operation's busy state, never gate cleanup on preview revision.
            self.sourceBusy=NO; self.sourceReadable=verified!=nil; [self updateSourceControls];
            if(completion)completion(ok,message);
            [self refreshSourceHeader];
        });
    });
}
- (void)sourceMasterChanged:(UISwitch *)sender {
    BOOL value=sender.isOn; __weak typeof(self) weakSelf=self;
    [self writeSourcePatch:@{@"enabled":@(value)} completion:^(BOOL ok,NSString *message){
        typeof(self) self=weakSelf; if(!self)return;
        if(!ok){self.sourceHeader.masterSwitch.on=!value; ICVBHomeAlert(self,message);}
    }];
}
- (void)toggleSystemRim:(UIButton *)sender {
    __weak typeof(self) weakSelf=self;
    [self performSourceWrite:@{} toggleRim:YES completion:^(BOOL ok,NSString *message){
        typeof(self) self=weakSelf; if(self&&!ok)ICVBHomeAlert(self,message);
    }];
}
- (void)useSharedBackground:(UIButton *)sender {
    if(self.activeSlot==0){ ICVBHomeAlert(self,@"共用背景槽本身就是主岛素材。"); return; }
    NSString *key=[self sourceSelectionKey]; __weak typeof(self) weakSelf=self;
    [self writeSourcePatch:@{key:@""} completion:^(BOOL ok,NSString *message){
        typeof(self) self=weakSelf; if(self&&!ok)ICVBHomeAlert(self,message);
    }];
}
- (void)refreshSourceHeader {
    if(!self.sourceHeader)return;
    [self invalidateSourcePreview]; NSUInteger revision=self.sourceRevision; NSInteger slot=self.activeSlot;
    NSProgress *request=[NSProgress progressWithTotalUnitCount:1]; self.previewRequest=request;
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBHomeWriteQueue(), ^{
        if(request.cancelled)return;
        NSDictionary *settings=ICVideoBackgroundReadSettingsWithError(NULL);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if(!self || request!=self.previewRequest || revision!=self.sourceRevision || slot!=self.activeSlot || request.cancelled)return;
            self.sourceReadable=settings!=nil; [self updateSourceControls];
            if(!settings){self.sourceHeader.previewHint.text=@"配置读取失败，请重新载入设置";return;}
            self.sourceHeader.masterSwitch.on=[settings[@"enabled"] boolValue];
            BOOL hidden=[settings[@"hideBlackPill"] boolValue];
            [self.sourceHeader.rimButton setTitle:(hidden?@"显示系统边框":@"隐藏系统边框") forState:UIControlStateNormal];
            self.sourceHeader.mainShell.layer.borderWidth=hidden?0:1;
            self.sourceHeader.mainShell.layer.borderColor=UIColor.separatorColor.CGColor;
            self.sourceHeader.smallShell.layer.borderWidth=hidden?0:1;
            self.sourceHeader.smallShell.layer.borderColor=UIColor.separatorColor.CGColor;
            if(!self.previewVisible || self.sourceBusy)return;
            self.sourceHeader.previewHint.text=@"正在准备所选素材（静音预览）";
            ICVideoBackgroundLibraryScope primary=slot==1?ICVideoBackgroundLibraryScopeExpanded:ICVideoBackgroundLibraryScopeMain;
            dispatch_async(ICVBHomePreviewQueue(), ^{
                @autoreleasepool {
                    if(request.cancelled)return;
                    NSDictionary *mainMedia=ICVBHomePrepare(settings,primary,request);
                    NSDictionary *smallMedia=request.cancelled?@{}:ICVBHomePrepare(settings,ICVideoBackgroundLibraryScopeCompact,request);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        typeof(self) self=weakSelf;
                        if(!self || request!=self.previewRequest || !ICVBHomeTicketValid(self.sourceRevision,revision,self.activeSlot,slot,self.previewVisible,request.cancelled) || !self.viewIfLoaded.window)return;
                        [self.sourceHeader.primaryMedia installMedia:mainMedia];
                        [self.sourceHeader.compactMedia installMedia:smallMedia];
                        self.sourceHeader.previewHint.text=(mainMedia.count||smallMedia.count)?@"所选素材静音预览 · 不代表系统宿主效果":@"尚无可预览素材，请打开素材库选择";
                    });
                }
            });
        });
    });
}
@end
