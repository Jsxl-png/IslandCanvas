// SPDX-License-Identifier: MIT
#import "ICVideoBackgroundController.h"
#import "../Shared/ICVideoBackground.h"
#import <Preferences/PSSpecifier.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <math.h>

static dispatch_queue_t ICVBPreferencesQueue(void) {
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once, ^{ queue=dispatch_queue_create("com.jsxl.islandcanvas.videobackground.preferences",DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static void ICVBPresentError(UIViewController *controller, NSString *message) {
    if (!controller.view.window || controller.presentedViewController) return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"视频背景" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}
@interface ICVideoBackgroundController ()
@property(nonatomic,copy) NSDictionary *videoSnapshot;
@property(nonatomic) NSUInteger videoRevision;
@property(nonatomic) BOOL videoLoaded;
@end
@implementation ICVideoBackgroundController
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers=[self loadSpecifiersFromPlistName:@"VideoBackground" target:self];
    return _specifiers;
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"灵动岛视频背景独立设置";
    self.videoSnapshot=ICVideoBackgroundDefaults();
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSUInteger revision=self.videoRevision;
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSDictionary *snapshot=ICVideoBackgroundReadSettings();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf; if (!self || revision!=self.videoRevision) return;
            self.videoLoaded=snapshot!=nil; self.videoSnapshot=snapshot?:ICVideoBackgroundDefaults();
            [self reloadSpecifiers];
            if (!snapshot) ICVBPresentError(self,@"无法安全读取独立配置；没有更改其他功能。");
        });
    });
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    return (self.videoSnapshot?:ICVideoBackgroundDefaults())[[specifier propertyForKey:@"key"]]?:[specifier propertyForKey:@"default"];
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key=[specifier propertyForKey:@"key"]; if (!key.length || !value) return;
    if (!self.videoLoaded) { ICVBPresentError(self,@"独立设置尚未读取完成，请稍后重试。"); [self reloadSpecifiers]; return; }
    if ([key isEqualToString:@"opacity"] || [key isEqualToString:@"speed"]) {
        double n=[value doubleValue]; if (!isfinite(n)) return;
        value=@([key isEqualToString:@"opacity"]?fmin(1,fmax(0,n)):fmin(4,fmax(.25,n)));
    }
    NSMutableDictionary *optimistic=[self.videoSnapshot mutableCopy]; optimistic[key]=value; self.videoSnapshot=optimistic;
    NSUInteger revision=++self.videoRevision; NSDictionary *patch=@{key:value};
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *error=nil; BOOL ok=ICVideoBackgroundWriteSettings(patch,&error);
        NSDictionary *snapshot=ICVideoBackgroundReadSettings();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf; if (!self) return;
            if (revision==self.videoRevision) { self.videoSnapshot=snapshot?:ICVideoBackgroundDefaults(); self.videoLoaded=snapshot!=nil; [self reloadSpecifiers]; }
            if (!ok) ICVBPresentError(self,error.localizedDescription?:@"保存失败；请重新读取设置。");
        });
    });
}
- (void)openLibrary {
    ICVideoBackgroundLibraryController *library=[[ICVideoBackgroundLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [self.navigationController pushViewController:library animated:YES];
}
- (void)editNumber:(NSString *)key title:(NSString *)title minimum:(double)low maximum:(double)high {
    if (!self.videoLoaded || self.presentedViewController) return;
    NSString *description=[NSString stringWithFormat:@"有效范围 %.2f–%.2f。调整参数不会启用视频背景。",low,high];
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:title message:description preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field){ field.keyboardType=UIKeyboardTypeDecimalPad; field.text=[NSString stringWithFormat:@"%.2f",[self.videoSnapshot[key] doubleValue]]; }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf=self;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){
        NSScanner *scanner=[NSScanner scannerWithString:alert.textFields.firstObject.text?:@""]; double n=0;
        if (![scanner scanDouble:&n] || !scanner.isAtEnd || !isfinite(n) || n<low || n>high) {
            dispatch_async(dispatch_get_main_queue(), ^{ICVBPresentError(weakSelf,@"请输入范围内的有限数字。");}); return;
        }
        PSSpecifier *s=[PSSpecifier preferenceSpecifierNamed:title target:weakSelf set:NULL get:NULL detail:Nil cell:PSButtonCell edit:Nil];
        [s setProperty:key forKey:@"key"]; [weakSelf setPreferenceValue:@(n) specifier:s];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)editOpacity { [self editNumber:@"opacity" title:@"透明度" minimum:0 maximum:1]; }
- (void)editSpeed { [self editNumber:@"speed" title:@"播放速度" minimum:.25 maximum:4]; }
@end
@implementation ICVideoBackgroundListController
@end

// Preview the same silent video-only media model as the SpringBoard renderer.
// Excluding source audio is stronger than merely muting an audio-bearing player.
static AVAsset *ICVBVideoOnlyPreviewAsset(NSURL *url) {
    AVURLAsset *source=[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@NO}];
    NSArray<AVAssetTrack *> *tracks=[source tracksWithMediaType:AVMediaTypeVideo];
    if (!source.playable || tracks.count!=1) return nil;
    AVAssetTrack *track=tracks.firstObject;
    double duration=CMTimeGetSeconds(source.duration);
    CGSize size=CGSizeApplyAffineTransform(track.naturalSize,track.preferredTransform);
    double width=fabs(size.width),height=fabs(size.height);
    if (!source.playable || !CMTIME_IS_NUMERIC(source.duration) || !isfinite(duration) || duration<=0 || duration>600 ||
        !isfinite(width) || !isfinite(height) || width<1 || height<1 || width>3840 || height>3840 ||
        width*height>8294400) return nil;
    AVMutableComposition *composition=[AVMutableComposition composition];
    AVMutableCompositionTrack *video=[composition addMutableTrackWithMediaType:AVMediaTypeVideo
        preferredTrackID:kCMPersistentTrackID_Invalid];
    if (!video || ![video insertTimeRange:CMTimeRangeMake(kCMTimeZero,source.duration)
        ofTrack:track atTime:kCMTimeZero error:nil]) return nil;
    video.preferredTransform=track.preferredTransform;
    return composition;
}
@interface ICVBPreviewController : AVPlayerViewController
@end
@implementation ICVBPreviewController
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [self.player pause]; self.player=nil; }
@end

@interface ICVideoBackgroundLibraryController () <UIDocumentPickerDelegate>
@property(nonatomic,copy) NSArray<NSDictionary *> *materials;
@property(nonatomic,copy) NSString *selectedID;
@property(nonatomic) BOOL busy;
@property(nonatomic) NSUInteger generation;
@end
@implementation ICVideoBackgroundLibraryController
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"视频背景素材库"; self.materials=@[];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(importMaterial)];
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self refreshMaterials]; }
- (void)refreshMaterials {
    NSUInteger generation=++self.generation; __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSArray *items=ICVideoBackgroundListMaterials(); NSDictionary *settings=ICVideoBackgroundReadSettings();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf; if (!self || generation!=self.generation) return;
            self.materials=items?:@[]; self.selectedID=settings[@"selectedID"]?:@""; [self.tableView reloadData];
            if (!settings || !items) ICVBPresentError(self,@"无法读取视频背景配置或素材库。");
        });
    });
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return section==0?2:(NSInteger)self.materials.count; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section { return section==0?@"独立素材操作":@"已导入素材（点按选用）"; }
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section==0?@"导入、选用与预览都不会启用视频背景。文件≤60 MiB；视频≤600秒、≤3840×2160像素面积；图片转为PNG。视频预览始终静音。":@"点右侧信息按钮预览视频；向左滑动删除。删除当前素材只清除视频背景选择，不修改开关。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:@"videoMaterial"];
    if (!cell) cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"videoMaterial"];
    cell.accessoryType=UITableViewCellAccessoryNone; cell.detailTextLabel.text=nil; cell.imageView.image=nil;
    if (path.section==0) {
        cell.textLabel.text=path.row==0?@"从文件导入视频或图片":@"取消当前选择";
        cell.imageView.image=[UIImage systemImageNamed:path.row==0?@"square.and.arrow.down":@"xmark.circle"];
        return cell;
    }
    NSDictionary *item=self.materials[(NSUInteger)path.row]; BOOL selected=[item[@"id"] isEqualToString:self.selectedID];
    cell.textLabel.text=[NSString stringWithFormat:@"%@%@",selected?@"✓ ":@"",item[@"filename"]];
    cell.detailTextLabel.text=[NSString stringWithFormat:@"%@ · %.2f MiB",[item[@"kind"] isEqualToString:@"video"]?@"视频（静音）":@"PNG 图片",[item[@"bytes"] doubleValue]/(1024*1024)];
    cell.accessoryType=UITableViewCellAccessoryDetailButton;
    cell.imageView.image=[UIImage systemImageNamed:[item[@"kind"] isEqualToString:@"video"]?@"film":@"photo"];
    return cell;
}
- (void)writeSelection:(NSString *)identifier {
    if (self.busy) return; self.busy=YES; __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *e=nil; BOOL ok=ICVideoBackgroundWriteSettings(@{@"selectedID":identifier},&e);
        dispatch_async(dispatch_get_main_queue(), ^{typeof(self) self=weakSelf; if (!self)return;self.busy=NO;[self refreshMaterials];if(!ok)ICVBPresentError(self,e.localizedDescription?:@"未能保存选择。");});
    });
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES]; if(self.busy)return;
    if(path.section==0){if(path.row==0)[self importMaterial];else [self writeSelection:@""];return;}
    [self writeSelection:self.materials[(NSUInteger)path.row][@"id"]];
}
- (void)importMaterial {
    if(self.busy||self.presentedViewController)return;
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeMovie,UTTypeImage] asCopy:YES];
    picker.delegate=self; picker.allowsMultipleSelection=NO;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url=urls.firstObject;if(!url||self.busy)return;self.busy=YES;self.navigationItem.rightBarButtonItem.enabled=NO;
    __weak typeof(self) weakSelf=self;
    ICVideoBackgroundImportURL(url,^(NSString *identifier,NSError *error){typeof(self) self=weakSelf;if(!self)return;self.busy=NO;self.navigationItem.rightBarButtonItem.enabled=YES;[self refreshMaterials];if(!identifier)ICVBPresentError(self,error.localizedDescription?:@"导入失败，未修改当前选择。");});
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)path { return path.section==1&&!self.busy; }
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if(style!=UITableViewCellEditingStyleDelete||self.busy||path.section!=1)return;
    NSString *identifier=self.materials[(NSUInteger)path.row][@"id"]; self.busy=YES;
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{NSError *error=nil;BOOL ok=ICVideoBackgroundDeleteMaterial(identifier,&error);dispatch_async(dispatch_get_main_queue(), ^{typeof(self) self=weakSelf;if(!self)return;self.busy=NO;[self refreshMaterials];if(!ok)ICVBPresentError(self,error.localizedDescription?:@"删除失败。");});});
}
- (void)tableView:(UITableView *)tableView accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)path {
    if(path.section!=1||self.busy)return;NSDictionary *item=self.materials[(NSUInteger)path.row];
    if(![item[@"kind"] isEqualToString:@"video"]){ICVBPresentError(self,@"PNG图片可直接选为背景；视频通过此按钮静音预览。");return;}
    self.busy=YES;NSString *identifier=item[@"id"];__weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSURL *url=ICVideoBackgroundMaterialURL(identifier);
        AVAsset *asset=url?ICVBVideoOnlyPreviewAsset(url):nil;
        dispatch_async(dispatch_get_main_queue(), ^{typeof(self) self=weakSelf;if(!self)return;self.busy=NO;if(!self.view.window||self.presentedViewController)return;if(!asset){ICVBPresentError(self,@"视频素材无法构造静音预览。");return;}
        ICVBPreviewController *preview=[ICVBPreviewController new];
        AVPlayer *player=[AVPlayer playerWithPlayerItem:[AVPlayerItem playerItemWithAsset:asset]];
        player.muted=YES;player.volume=0;preview.player=player;
        preview.allowsPictureInPicturePlayback=NO;[self presentViewController:preview animated:YES completion:^{[player play];}];
    });});
}
@end
