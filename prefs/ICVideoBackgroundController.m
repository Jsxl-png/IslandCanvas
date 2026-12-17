// SPDX-License-Identifier: MIT
#import "ICVideoBackgroundController.h"
#import "../Shared/ICVideoBackground.h"
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <PhotosUI/PhotosUI.h>
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

static dispatch_queue_t ICVBPreferencesQueue(void) {
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once, ^{ queue=dispatch_queue_create("com.jsxl.islandcanvas.videobackground.preferences",DISPATCH_QUEUE_SERIAL); });
    return queue;
}
// Pure authorization decision, also executed by host C fault-injection tests.
static int ICVBMaterialTicketValid(int readable, unsigned long long generation,
    unsigned long long ticket, long activeScope, long requestedScope) {
    return readable && generation == ticket && activeScope == requestedScope;
}

static BOOL ICVBSharedBackground(NSDictionary *settings) {
    return [settings[@"sharedBackground"] ?: settings[@"shareBackground"] ?: @YES boolValue];
}
static BOOL ICVBVisible(UIViewController *controller) {
    return controller.viewIfLoaded.window && !controller.isMovingFromParentViewController &&
        !controller.isBeingDismissed && (!controller.navigationController ||
        controller.navigationController.topViewController == controller);
}
static void ICVBPresentError(UIViewController *controller, NSString *message) {
    if (!ICVBVisible(controller) || controller.presentedViewController) return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"视频背景" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}

static BOOL ICVBBundleIdentifierIsValid(id candidate) {
    if (![candidate isKindOfClass:NSString.class]) return NO;
    NSString *identifier=(NSString *)candidate;
    NSData *bytes=[identifier dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    if (!bytes || bytes.length<3 || bytes.length>255) return NO;
    const unsigned char *s=bytes.bytes; size_t label=0; unsigned int labels=0; unsigned char previous=0;
    for (NSUInteger i=0;i<bytes.length;i++) {
        unsigned char c=s[i];
        if (c=='.') { if (!label || previous=='-') return NO; labels++; label=0; previous=c; continue; }
        BOOL alnum=(c>='A'&&c<='Z')||(c>='a'&&c<='z')||(c>='0'&&c<='9');
        if (!alnum && c!='-') return NO;
        if (!label && c=='-') return NO;
        if (++label>63) return NO;
        previous=c;
    }
    return labels>0 && label>0 && previous!='-';
}
static BOOL ICVBMethodHasShape(Method method, NSUInteger argumentCount) {
    if (!method) return NO;
    NSMethodSignature *signature=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    return signature && signature.numberOfArguments==argumentCount &&
        signature.methodReturnType && signature.methodReturnType[0]=='@';
}
static id ICVBCallObject0(id receiver, SEL selector) {
    return ((id(*)(id,SEL))objc_msgSend)(receiver,selector);
}
static NSArray<NSDictionary *> *ICVBInstalledApplications(NSString **failure) {
    NSMutableArray<NSDictionary *> *entries=[NSMutableArray array]; NSMutableSet<NSString *> *seen=[NSMutableSet set];
    @try {
        Class workspaceClass=objc_getClass("LSApplicationWorkspace");
        Class proxyClass=objc_getClass("LSApplicationProxy");
        SEL defaultSelector=NSSelectorFromString(@"defaultWorkspace");
        SEL listSelector=NSSelectorFromString(@"allApplications");
        Method defaultMethod=workspaceClass?class_getClassMethod(workspaceClass,defaultSelector):NULL;
        if (!workspaceClass || !proxyClass || !ICVBMethodHasShape(defaultMethod,2)) {
            if (failure) *failure=@"系统应用列表接口不可用或签名不匹配。"; return nil;
        }
        id workspace=ICVBCallObject0((id)workspaceClass,defaultSelector);
        if (![workspace isKindOfClass:workspaceClass] ||
            !ICVBMethodHasShape(class_getInstanceMethod(workspaceClass,listSelector),2)) {
            if (failure) *failure=@"系统应用列表服务返回异常。"; return nil;
        }
        id raw=ICVBCallObject0(workspace,listSelector);
        if (![raw isKindOfClass:NSArray.class]) {
            if (failure) *failure=@"系统应用列表结果不可用。"; return nil;
        }
        SEL identifierSelector=NSSelectorFromString(@"applicationIdentifier");
        SEL nameSelector=NSSelectorFromString(@"localizedName");
        if (!ICVBMethodHasShape(class_getInstanceMethod(proxyClass,identifierSelector),2) ||
            !ICVBMethodHasShape(class_getInstanceMethod(proxyClass,nameSelector),2)) {
            if (failure) *failure=@"系统应用信息接口签名不匹配。"; return nil;
        }
        NSUInteger inspected=0;
        for (id app in (NSArray *)raw) {
            if (inspected++>=2048) break;
            if (![app isKindOfClass:proxyClass]) continue;
            id identifier=ICVBCallObject0(app,identifierSelector);
            if (!ICVBBundleIdentifierIsValid(identifier) || [seen containsObject:identifier]) continue;
            id name=ICVBCallObject0(app,nameSelector);
            [seen addObject:identifier];
            [entries addObject:@{@"identifier":identifier,
                @"name":([name isKindOfClass:NSString.class]&&[name length])?name:identifier}];
        }
    } @catch (__unused NSException *exception) {
        if (failure) *failure=@"读取系统应用列表时发生异常；已保留原有选择。"; return nil;
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    return [entries copy];
}

@interface ICVideoOpacitySliderCell : PSTableCell
@property(nonatomic,strong) UILabel *caption;
@property(nonatomic,strong) UILabel *valueLabel;
@property(nonatomic,strong) UISlider *slider;
@end
@implementation ICVideoOpacitySliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    self=[super initWithStyle:style reuseIdentifier:identifier specifier:specifier]; if(!self)return nil;
    self.selectionStyle=UITableViewCellSelectionStyleNone; self.textLabel.hidden=YES;
    _caption=[UILabel new]; _caption.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody]; _caption.adjustsFontForContentSizeCategory=YES;
    _valueLabel=[UILabel new]; _valueLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; _valueLabel.textColor=UIColor.secondaryLabelColor;
    _slider=[UISlider new]; [_slider addTarget:self action:@selector(updateValue:) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(commit:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside];
    [_slider addTarget:self action:@selector(cancelInteraction:) forControlEvents:UIControlEventTouchCancel];
    UIStackView *heading=[[UIStackView alloc]initWithArrangedSubviews:@[_caption,_valueLabel]]; heading.axis=UILayoutConstraintAxisHorizontal; heading.spacing=10;
    UIStackView *stack=[[UIStackView alloc]initWithArrangedSubviews:@[heading,_slider]]; stack.axis=UILayoutConstraintAxisVertical; stack.spacing=8; stack.translatesAutoresizingMaskIntoConstraints=NO;
    [self.contentView addSubview:stack]; UILayoutGuide *m=self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],[stack.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],[stack.topAnchor constraintEqualToAnchor:m.topAnchor constant:6],[stack.bottomAnchor constraintEqualToAnchor:m.bottomAnchor constant:-6],[_slider.heightAnchor constraintGreaterThanOrEqualToConstant:34]]];
    [self refreshCellContentsWithSpecifier:specifier]; return self;
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier]; if(!self.slider)return;
    self.caption.text=specifier.name; self.slider.minimumValue=0; self.slider.maximumValue=1;
    if (self.slider.tracking) return;
    self.slider.value=[[(ICVideoBackgroundController *)specifier.target readPreferenceValue:specifier] floatValue];
    self.slider.accessibilityLabel=specifier.name;
    [self refreshValueLabel];
}
- (void)refreshValueLabel {
    self.valueLabel.text=[NSString stringWithFormat:@"%.0f%%",self.slider.value*100];
    self.slider.accessibilityValue=self.valueLabel.text;
}
- (void)updateValue:(UISlider *)slider {
    slider.value=roundf(slider.value*100)/100;
    [self refreshValueLabel];
    // Keyboard and VoiceOver adjustments do not produce touch-up events.
    if (!slider.tracking) [self commit:slider];
}
- (void)cancelInteraction:(UISlider *)slider {
    slider.value=[[(ICVideoBackgroundController *)self.specifier.target readPreferenceValue:self.specifier] floatValue];
    [self refreshValueLabel];
}
- (void)commit:(UISlider *)slider {
    ICVideoBackgroundController *owner=(ICVideoBackgroundController *)self.specifier.target;
    if ([ [owner readPreferenceValue:self.specifier] floatValue] != slider.value)
        [owner setPreferenceValue:@(slider.value) specifier:self.specifier];
}
@end

@interface ICVBInstalledAppPickerController : UITableViewController <UISearchResultsUpdating>
- (instancetype)initWithSelectedApps:(NSArray<NSString *> *)selectedApps;
@end

@interface ICVBInstalledAppPickerController ()
@property(nonatomic,strong) NSMutableOrderedSet<NSString *> *selection;
@property(nonatomic,copy) NSArray<NSDictionary *> *applications;
@property(nonatomic,copy) NSArray<NSDictionary *> *filteredApplications;
@property(nonatomic,strong) UISearchController *searchController;
@property(nonatomic,strong) UILabel *statusLabel;
@property(nonatomic,copy) NSString *loadError;
@property(nonatomic) BOOL loadFinished;
@property(nonatomic) NSUInteger loadGeneration;
@end
@implementation ICVBInstalledAppPickerController
- (instancetype)initWithSelectedApps:(NSArray<NSString *> *)selectedApps {
    if ((self=[super initWithStyle:UITableViewStyleInsetGrouped])) {
        _selection=[NSMutableOrderedSet orderedSet];
        for (id identifier in selectedApps) if (ICVBBundleIdentifierIsValid(identifier)) [_selection addObject:identifier];
        _applications=@[]; _filteredApplications=@[];
    }
    return self;
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) ++self.loadGeneration;
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"选择来源 App"; self.tableView.rowHeight=54;
    self.searchController=[[UISearchController alloc]initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater=self; self.searchController.obscuresBackgroundDuringPresentation=NO;
    self.navigationItem.searchController=self.searchController; self.navigationItem.hidesSearchBarWhenScrolling=NO;
    UIBarButtonItem *done=[[UIBarButtonItem alloc]initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(saveSelection)];
    self.navigationItem.rightBarButtonItem=done;
    self.statusLabel=[UILabel new]; self.statusLabel.numberOfLines=0; self.statusLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.statusLabel.textColor=UIColor.secondaryLabelColor; self.statusLabel.textAlignment=NSTextAlignmentCenter;
    self.statusLabel.frame=CGRectMake(0,0,CGRectGetWidth(self.tableView.bounds),100); self.tableView.tableFooterView=self.statusLabel;
    self.definesPresentationContext=YES;
    NSUInteger generation=++self.loadGeneration; __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSString *error=nil; NSArray *apps=ICVBInstalledApplications(&error);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self || generation!=self.loadGeneration || !self.isViewLoaded || self.isBeingDismissed) return;
            self.loadFinished=YES; self.loadError=error;
            NSMutableArray *rows=[NSMutableArray arrayWithArray:apps?:@[]]; NSMutableSet *seen=[NSMutableSet set];
            for (NSDictionary *app in rows) [seen addObject:app[@"identifier"]];
            for (NSString *identifier in self.selection.array) if (![seen containsObject:identifier])
                [rows addObject:@{@"identifier":identifier,@"name":[NSString stringWithFormat:@"%@ · 不在系统应用列表中",identifier]}];
            self.applications=[rows copy]; self.filteredApplications=self.applications;
            if (error) {
                self.statusLabel.text=[NSString stringWithFormat:@"%@\n不会清除已保存的允许列表。可手动添加 ASCII bundle ID。",error];
                self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc]initWithTitle:@"手动添加" style:UIBarButtonItemStylePlain target:self action:@selector(addBundleIdentifiers)];
            } else {
                self.statusLabel.text=@"仅列出运行时可验证的已安装应用。来源匹配使用 bundle ID，不依据前台应用猜测。最多选择 128 个。";
            }
            [self.tableView reloadData];
        });
    });
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query=searchController.searchBar.text?:@"";
    if (!query.length) self.filteredApplications=self.applications;
    else self.filteredApplications=[self.applications filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *entry, __unused NSDictionary *bindings) {
        NSString *name=entry[@"name"], *identifier=entry[@"identifier"];
        return [name rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound ||
            [identifier rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound;
    }]];
    [self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.filteredApplications.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuse=@"installed-video-source"; UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:reuse];
    if (!cell) cell=[[UITableViewCell alloc]initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse];
    NSDictionary *entry=self.filteredApplications[(NSUInteger)indexPath.row]; NSString *identifier=entry[@"identifier"];
    cell.textLabel.text=entry[@"name"]; cell.detailTextLabel.text=identifier;
    cell.accessoryType=[self.selection containsObject:identifier]?UITableViewCellAccessoryCheckmark:UITableViewCellAccessoryNone;
    cell.accessibilityLabel=[NSString stringWithFormat:@"%@, %@",entry[@"name"],identifier];
    cell.accessibilityTraits=UIAccessibilityTraitButton|( [self.selection containsObject:identifier]?UIAccessibilityTraitSelected:0);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *identifier=self.filteredApplications[(NSUInteger)indexPath.row][@"identifier"];
    if ([self.selection containsObject:identifier]) [self.selection removeObject:identifier];
    else if (self.selection.count>=128) { ICVBPresentError(self,@"最多允许选择 128 个来源 App。"); return; }
    else [self.selection addObject:identifier];
    [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
}
- (void)addBundleIdentifiers {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"手动添加 bundle ID" message:@"仅在系统应用列表不可用时使用。可用逗号或换行分隔多个 ASCII 标识。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field){field.placeholder=@"com.example.app";field.autocapitalizationType=UITextAutocapitalizationTypeNone;field.autocorrectionType=UITextAutocorrectionTypeNo;field.keyboardType=UIKeyboardTypeASCIICapable;}];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf=self;
    [alert addAction:[UIAlertAction actionWithTitle:@"添加" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){
        typeof(self) self=weakSelf; if (!self) return;
        NSString *text=alert.textFields.firstObject.text?:@"";
        NSArray *parts=[text componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",; \n\r\t"]];
        NSMutableArray *valid=[NSMutableArray array];
        for (NSString *part in parts) { if (!part.length) continue; if (!ICVBBundleIdentifierIsValid(part)) { ICVBPresentError(self,@"标识格式无效；只接受 ASCII bundle ID，如 com.example.app。原有选择未更改。"); return; } [valid addObject:part]; }
        if (!valid.count) { ICVBPresentError(self,@"没有输入有效的 bundle ID。"); return; }
        NSMutableOrderedSet *combined=[self.selection mutableCopy]; for (NSString *identifier in valid) [combined addObject:identifier];
        if (combined.count>128) { ICVBPresentError(self,@"允许列表最多 128 个；原有选择未更改。"); return; }
        self.selection=combined;
        NSMutableArray *rows=[self.applications mutableCopy]; NSMutableSet *seen=[NSMutableSet set]; for (NSDictionary *row in rows) [seen addObject:row[@"identifier"]];
        for (NSString *identifier in valid) if (![seen containsObject:identifier]) [rows addObject:@{@"identifier":identifier,@"name":[NSString stringWithFormat:@"%@ · 手动标识",identifier]}];
        self.applications=[rows copy]; [self updateSearchResultsForSearchController:self.searchController];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)saveSelection {
    if (!self.loadFinished) { ICVBPresentError(self,@"仍在检查系统应用列表，请稍后保存。"); return; }
    if (self.selection.count>128) { ICVBPresentError(self,@"允许列表最多 128 个。"); return; }
    NSArray *selected=self.selection.array; for (NSString *identifier in selected) if (!ICVBBundleIdentifierIsValid(identifier)) { ICVBPresentError(self,@"列表包含无效标识；原有设置未更改。"); return; }
    NSUInteger generation=++self.loadGeneration; __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *error=nil; BOOL ok=ICVideoBackgroundWriteSettings(@{@"selectedApps":selected},&error);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self || generation!=self.loadGeneration || !ICVBVisible(self)) return;
            if (ok) [self.navigationController popViewControllerAnimated:YES];
            else ICVBPresentError(self,error.localizedDescription?:@"保存允许列表失败；原设置保持不变，请重试。");
        });
    });
}
@end

@interface ICVideoBackgroundController ()
@property(nonatomic,strong) NSArray<PSSpecifier *> *allVideoSpecifiers;
@property(nonatomic,copy) NSDictionary *videoSnapshot;
@property(nonatomic) NSUInteger videoRevision;
@property(nonatomic) BOOL videoLoaded;
@end
@implementation ICVideoBackgroundController
- (NSMutableArray *)specifiers {
    if(!self.allVideoSpecifiers)self.allVideoSpecifiers=[self loadSpecifiersFromPlistName:@"VideoBackground" target:self];
    for (PSSpecifier *specifier in self.allVideoSpecifiers) {
        if ([[specifier propertyForKey:@"key"] length]) [specifier setProperty:@(self.videoLoaded) forKey:@"enabled"];
    }
    _specifiers=[self.allVideoSpecifiers mutableCopy];
    return _specifiers;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"视频背景独立设置";
    NSString *version=[NSBundle bundleForClass:self.class].infoDictionary[@"CFBundleShortVersionString"];
    for(PSSpecifier *specifier in self.allVideoSpecifiers){
        if([specifier.name isEqualToString:@"关于"]){
            [specifier setProperty:[NSString stringWithFormat:@"IslandCanvas · %@",version.length?version:@"版本未知"] forKey:@"footerText"];
            break;
        }
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadConfiguration];
}
- (void)viewWillDisappear:(BOOL)animated {
    ++self.videoRevision;
    [super viewWillDisappear:animated];
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key=[specifier propertyForKey:@"key"];
    if (!key.length) return nil;
    return self.videoSnapshot[key] ?: [specifier propertyForKey:@"default"];
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key=[specifier propertyForKey:@"key"]; if(!key.length||!value)return;
    if([key isEqualToString:@"selectedApps"]){ICVBPresentError(self,@"来源 App 仅能通过应用选择器保存。");return;}
    if(!self.videoLoaded){ICVBPresentError(self,@"独立设置尚未读取完成，请稍后重试。");[self reloadSpecifiers];return;}
    if([key isEqualToString:@"opacity"]){double n=[value doubleValue];if(!isfinite(n))return;value=@(fmin(1,fmax(0,n)));}
    if([key isEqualToString:@"triggerMode"]){if(![value isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()||CFNumberIsFloatType((__bridge CFNumberRef)value)||[value integerValue]<0||[value integerValue]>2){ICVBPresentError(self,@"触发模式无效，原设置未更改。");return;} value=@([value integerValue]);}
    // Keep videoSnapshot as the last verified snapshot; do not publish optimistic values.
    self.videoLoaded=NO;
    self.navigationItem.prompt=@"正在保存独立配置…";
    [self reloadSpecifiers];
    NSUInteger revision=++self.videoRevision; NSDictionary *patch=@{key:value}; __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *writeError=nil, *readError=nil;
        BOOL ok=ICVideoBackgroundWriteSettings(patch,&writeError);
        NSDictionary *snapshot=ok?ICVideoBackgroundReadSettingsWithError(&readError):nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self || revision!=self.videoRevision) return;
            self.videoLoaded=ok && snapshot!=nil;
            if (self.videoLoaded) {
                self.videoSnapshot=snapshot;
                self.navigationItem.prompt=nil;
            } else if (!ok) {
                self.navigationItem.prompt=[NSString stringWithFormat:@"保存失败：%@；已保留最近一次成功读取的设置，请重新读取。",writeError.localizedDescription?:@"无法写入独立配置。"];
            } else {
                self.navigationItem.prompt=[NSString stringWithFormat:@"已保存，但无法验证配置：%@；已暂停编辑，请重新读取。",readError.localizedDescription?:@"无法读取独立配置。"];
            }
            [self reloadSpecifiers];
            if (!self.videoLoaded) ICVBPresentError(self,self.navigationItem.prompt);
        });
    });
}
- (void)openLibrary { [self openMainLibrary]; }
- (void)openMainLibrary { [self.navigationController pushViewController:[[ICVideoBackgroundLibraryController alloc]initWithScope:ICVideoBackgroundLibraryScopeMain] animated:YES]; }
- (void)openCompactLibrary { [self.navigationController pushViewController:[[ICVideoBackgroundLibraryController alloc]initWithScope:ICVideoBackgroundLibraryScopeCompact] animated:YES]; }
- (void)openExpandedLibrary { [self.navigationController pushViewController:[[ICVideoBackgroundLibraryController alloc]initWithScope:ICVideoBackgroundLibraryScopeExpanded] animated:YES]; }
- (void)openSideLibrary { [self.navigationController pushViewController:[[ICVideoBackgroundLibraryController alloc]initWithScope:ICVideoBackgroundLibraryScopeSide] animated:YES]; }
- (void)openLockScreenLibrary { [self.navigationController pushViewController:[[ICVideoBackgroundLibraryController alloc]initWithScope:ICVideoBackgroundLibraryScopeLockScreen] animated:YES]; }
- (void)openAppPicker {
    if (!self.videoLoaded) { ICVBPresentError(self,@"独立设置尚未读取完成，无法编辑来源 App。"); return; }
    id stored=self.videoSnapshot[@"selectedApps"]?:@[];
    if (![stored isKindOfClass:NSArray.class] || [stored count]>128) { ICVBPresentError(self,@"已保存的来源列表无效；为避免覆盖，未打开编辑器。"); return; }
    for (id identifier in stored) if (!ICVBBundleIdentifierIsValid(identifier)) { ICVBPresentError(self,@"已保存的来源标识无效；为避免覆盖，未打开编辑器。"); return; }
    [self.navigationController pushViewController:[[ICVBInstalledAppPickerController alloc]initWithSelectedApps:stored] animated:YES];
}
- (void)openMainMaterialDirectory { [ICVideoBackgroundLibraryController openDirectoryForScope:ICVideoBackgroundLibraryScopeMain presentingFrom:self]; }
- (void)openLockScreenMaterialDirectory { [ICVideoBackgroundLibraryController openDirectoryForScope:ICVideoBackgroundLibraryScopeLockScreen presentingFrom:self]; }
- (void)openSharedMaterialDirectory { [ICVideoBackgroundLibraryController openDirectoryForScope:ICVideoBackgroundLibraryScopeShared presentingFrom:self]; }
- (void)openCompactMaterialDirectory { [ICVideoBackgroundLibraryController openDirectoryForScope:ICVideoBackgroundLibraryScopeCompact presentingFrom:self]; }
- (void)openExpandedMaterialDirectory { [ICVideoBackgroundLibraryController openDirectoryForScope:ICVideoBackgroundLibraryScopeExpanded presentingFrom:self]; }
- (void)openSideMaterialDirectory { [ICVideoBackgroundLibraryController openDirectoryForScope:ICVideoBackgroundLibraryScopeSide presentingFrom:self]; }
- (void)reloadConfiguration {
    self.videoLoaded=NO;
    self.navigationItem.prompt=@"正在读取独立配置…";
    [self reloadSpecifiers];
    NSUInteger revision=++self.videoRevision; __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *readError=nil;
        NSDictionary *snapshot=ICVideoBackgroundReadSettingsWithError(&readError);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self || revision!=self.videoRevision) return;
            self.videoLoaded=snapshot!=nil;
            if (snapshot) {
                self.videoSnapshot=snapshot;
                self.navigationItem.prompt=nil;
            } else {
                self.navigationItem.prompt=[NSString stringWithFormat:@"配置读取失败：%@；已暂停编辑，可重新读取。",readError.localizedDescription?:@"无法读取独立配置。"];
            }
            [self reloadSpecifiers];
            if (!snapshot) ICVBPresentError(self,self.navigationItem.prompt);
        });
    });
}
@end

// Root.plist resolves this class by name at runtime.
@implementation ICVideoBackgroundListController
@end

// Keep the full-screen preview video-only, even if the source includes audio.
static AVAsset *ICVBVideoOnlyPreviewAsset(NSURL *url) {
    if (!url) return nil;
    AVURLAsset *source=[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@NO}];
    NSArray<AVAssetTrack *> *tracks=[source tracksWithMediaType:AVMediaTypeVideo];
    if (!source.playable || tracks.count!=1) return nil;
    AVAssetTrack *track=tracks.firstObject;
    double duration=CMTimeGetSeconds(source.duration);
    CGSize size=CGSizeApplyAffineTransform(track.naturalSize,track.preferredTransform);
    double width=fabs(size.width),height=fabs(size.height);
    if (!CMTIME_IS_NUMERIC(source.duration) || !isfinite(duration) || duration<=0 || duration>600 ||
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

static UIImage *ICVBImageThumbnail(NSURL *url) {
    if (!url) return nil;
    NSDictionary *sourceOptions=@{(__bridge NSString *)kCGImageSourceShouldCache:@NO};
    CGImageSourceRef source=CGImageSourceCreateWithURL((__bridge CFURLRef)url,(__bridge CFDictionaryRef)sourceOptions);
    if (!source) return nil;
    NSDictionary *options=@{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
                            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@420,
                            (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES};
    CGImageRef frame=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!frame) return nil;
    UIImage *result=[UIImage imageWithCGImage:frame];
    CGImageRelease(frame);
    return result;
}

static UIImage *ICVBVideoThumbnail(NSURL *url) {
    if(!url)return nil;
    AVAsset *asset=[AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@NO}];
    AVAssetImageGenerator *generator=[AVAssetImageGenerator assetImageGeneratorWithAsset:asset]; generator.appliesPreferredTrackTransform=YES; generator.maximumSize=CGSizeMake(420,300);
    NSError *error=nil; CGImageRef image=[generator copyCGImageAtTime:kCMTimeZero actualTime:NULL error:&error];
    UIImage *result=image?[UIImage imageWithCGImage:image]:nil; if(image)CGImageRelease(image); return result;
}

@interface ICVBVideoGridCell : UICollectionViewCell
@property(nonatomic,strong) UIImageView *thumb;
@property(nonatomic,strong) UILabel *name;
@property(nonatomic,strong) UILabel *kind;
@property(nonatomic,strong) UIImageView *check;
@property(nonatomic,strong) UIButton *minus;
@property(nonatomic,strong) UIButton *preview;
@property(nonatomic,copy) dispatch_block_t previewAction;
@property(nonatomic,copy) NSString *representedID;
@property(nonatomic,copy) dispatch_block_t deleteAction;
@end
@implementation ICVBVideoGridCell
- (instancetype)initWithFrame:(CGRect)frame {
    self=[super initWithFrame:frame]; if(!self)return nil;
    self.contentView.backgroundColor=UIColor.secondarySystemGroupedBackgroundColor; self.contentView.layer.cornerRadius=13; self.contentView.clipsToBounds=YES;
    _thumb=[UIImageView new]; _thumb.translatesAutoresizingMaskIntoConstraints=NO; _thumb.contentMode=UIViewContentModeScaleAspectFill; _thumb.clipsToBounds=YES; _thumb.backgroundColor=UIColor.tertiarySystemFillColor;
    _name=[UILabel new]; _name.translatesAutoresizingMaskIntoConstraints=NO; _name.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]; _name.numberOfLines=1; _name.lineBreakMode=NSLineBreakByTruncatingTail;
    _kind=[UILabel new]; _kind.translatesAutoresizingMaskIntoConstraints=NO; _kind.font=[UIFont preferredFontForTextStyle:UIFontTextStyleCaption2]; _kind.textColor=UIColor.secondaryLabelColor;
    _check=[UIImageView new]; _check.translatesAutoresizingMaskIntoConstraints=NO; _check.image=[UIImage systemImageNamed:@"checkmark.circle.fill"]; _check.tintColor=UIColor.systemGreenColor; _check.backgroundColor=UIColor.systemBackgroundColor; _check.layer.cornerRadius=13;
    _minus=[UIButton buttonWithType:UIButtonTypeSystem]; _minus.translatesAutoresizingMaskIntoConstraints=NO; [_minus setImage:[UIImage systemImageNamed:@"minus.circle.fill"] forState:UIControlStateNormal]; _minus.tintColor=UIColor.systemRedColor; _minus.backgroundColor=UIColor.systemBackgroundColor; _minus.layer.cornerRadius=14; [_minus addTarget:self action:@selector(deleteTapped) forControlEvents:UIControlEventTouchUpInside];
    _minus.accessibilityLabel=@"删除素材";
    _preview=[UIButton buttonWithType:UIButtonTypeSystem];
    _preview.translatesAutoresizingMaskIntoConstraints=NO;
    [_preview setImage:[UIImage systemImageNamed:@"play.circle.fill"] forState:UIControlStateNormal];
    _preview.tintColor=UIColor.whiteColor;
    _preview.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:0.55];
    _preview.layer.cornerRadius=21;
    _preview.accessibilityLabel=@"静音预览视频";
    [_preview addTarget:self action:@selector(previewTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:_thumb];[self.contentView addSubview:_name];[self.contentView addSubview:_kind];[self.contentView addSubview:_check];[self.contentView addSubview:_minus];
    [self.contentView addSubview:_preview];
    [NSLayoutConstraint activateConstraints:@[[_preview.centerXAnchor constraintEqualToAnchor:_thumb.centerXAnchor],
        [_preview.centerYAnchor constraintEqualToAnchor:_thumb.centerYAnchor],
        [_preview.widthAnchor constraintEqualToConstant:42],[_preview.heightAnchor constraintEqualToConstant:42]]];
    [NSLayoutConstraint activateConstraints:@[[_thumb.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],[_thumb.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],[_thumb.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],[_thumb.heightAnchor constraintEqualToAnchor:self.contentView.heightAnchor multiplier:.70],[_name.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:8],[_name.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],[_name.topAnchor constraintEqualToAnchor:_thumb.bottomAnchor constant:4],[_kind.leadingAnchor constraintEqualToAnchor:_name.leadingAnchor],[_kind.trailingAnchor constraintEqualToAnchor:_name.trailingAnchor],[_kind.topAnchor constraintEqualToAnchor:_name.bottomAnchor constant:2],[_check.widthAnchor constraintEqualToConstant:27],[_check.heightAnchor constraintEqualToConstant:27],[_check.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:7],[_check.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-7],[_minus.widthAnchor constraintEqualToConstant:29],[_minus.heightAnchor constraintEqualToConstant:29],[_minus.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],[_minus.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:6]]];
    return self;
}
- (void)deleteTapped { if(self.deleteAction)self.deleteAction(); }
- (void)previewTapped { if(self.previewAction)self.previewAction(); }
- (void)prepareForReuse {
    [super prepareForReuse]; self.representedID=nil; self.thumb.image=nil;
    self.check.hidden=YES; self.minus.hidden=YES; self.deleteAction=nil;
    self.preview.hidden=YES; self.previewAction=nil;
}
@end


static NSURL *ICVBStablePhotoCopy(NSURL *source,NSString *typeIdentifier,NSError **error);
@interface ICVideoBackgroundLibraryController () <UICollectionViewDataSource,UICollectionViewDelegate,UICollectionViewDelegateFlowLayout,UIDocumentPickerDelegate,PHPickerViewControllerDelegate>
@property(nonatomic) ICVideoBackgroundLibraryScope requestedScope;
@property(atomic) ICVideoBackgroundLibraryScope activeScope;
@property(nonatomic,copy) NSArray<NSDictionary *> *materials;
@property(nonatomic,copy) NSString *selectedID;
@property(nonatomic,strong) NSDictionary *settings;
@property(nonatomic,strong) UICollectionView *grid;
@property(nonatomic,strong) NSCache<NSString *,UIImage *> *thumbnails;
@property(nonatomic,strong) NSOperationQueue *thumbnailQueue;
@property(atomic) NSUInteger generation;
@property(nonatomic) BOOL busy;
@property(nonatomic) BOOL editingMaterials;
@property(nonatomic) BOOL loadingMaterials;
@property(nonatomic,copy) NSString *libraryError;
@property(nonatomic,weak) UIViewController *materialPicker;
@property(nonatomic) NSUInteger pickerGeneration;
@property(nonatomic) ICVideoBackgroundLibraryScope pickerScope;
@end
@implementation ICVideoBackgroundLibraryController
- (instancetype)initWithScope:(ICVideoBackgroundLibraryScope)scope {
    if((self=[super initWithNibName:nil bundle:nil])){_requestedScope=scope;_activeScope=scope;_materials=@[];_selectedID=@"";}
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor=UIColor.systemGroupedBackgroundColor;
    self.thumbnails=[NSCache new]; self.thumbnails.countLimit=72; self.thumbnails.totalCostLimit=24*1024*1024;
    self.thumbnailQueue=[NSOperationQueue new]; self.thumbnailQueue.maxConcurrentOperationCount=2; self.thumbnailQueue.qualityOfService=NSQualityOfServiceUserInitiated;
    UICollectionViewFlowLayout *layout=[UICollectionViewFlowLayout new]; layout.sectionInset=UIEdgeInsetsMake(12,12,18,12); layout.minimumInteritemSpacing=10; layout.minimumLineSpacing=12;
    self.grid=[[UICollectionView alloc]initWithFrame:CGRectZero collectionViewLayout:layout]; self.grid.translatesAutoresizingMaskIntoConstraints=NO;
    self.grid.backgroundColor=UIColor.clearColor; self.grid.dataSource=self; self.grid.delegate=self; [self.grid registerClass:ICVBVideoGridCell.class forCellWithReuseIdentifier:@"videoGrid"];
    UILongPressGestureRecognizer *hold=[[UILongPressGestureRecognizer alloc]initWithTarget:self action:@selector(longPressGrid:)]; hold.minimumPressDuration=.48; [self.grid addGestureRecognizer:hold];
    [self.view addSubview:self.grid]; [NSLayoutConstraint activateConstraints:@[[self.grid.topAnchor constraintEqualToAnchor:self.view.topAnchor],[self.grid.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],[self.grid.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],[self.grid.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]]];
    self.grid.backgroundView=[self statusViewWithText:@"正在读取视频背景配置和素材库…"];
    [self updateNavigation];
}
- (UIView *)statusViewWithText:(NSString *)text {
    UILabel *label=[UILabel new]; label.text=text; label.textAlignment=NSTextAlignmentCenter; label.numberOfLines=0; label.textColor=UIColor.secondaryLabelColor; return label;
}
- (UIView *)emptyView {
    return [self statusViewWithText:@"暂无视频或图片素材\n点右上角 + 从照片或文件导入"];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (!self.busy && !self.materialPicker) [self refreshMaterials];
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Presenting this controller's own picker is not a navigation revocation.
    BOOL ownsPicker=self.materialPicker && self.presentedViewController==self.materialPicker &&
        !self.isMovingFromParentViewController && !self.navigationController.isBeingDismissed;
    if (!ownsPicker) {
        ++self.generation; self.settings=nil; self.loadingMaterials=NO;
        self.busy=NO; self.materialPicker=nil; self.editingMaterials=NO;
    }
    [self.thumbnailQueue cancelAllOperations];
}
- (BOOL)materialTicket:(NSUInteger)ticket scope:(ICVideoBackgroundLibraryScope)scope {
    return ICVBMaterialTicketValid(self.settings!=nil && !self.loadingMaterials,
        self.generation,ticket,self.activeScope,scope) && !self.isMovingFromParentViewController &&
        !self.isBeingDismissed && (!self.navigationController || self.navigationController.topViewController==self);
}
- (BOOL)queuedMaterialTicket:(NSUInteger)ticket scope:(ICVideoBackgroundLibraryScope)scope {
    // Queue-side cancellation only reads atomic scalar state, never UIKit.
    return ICVBMaterialTicketValid(1,self.generation,ticket,self.activeScope,scope);
}
- (BOOL)authorizeMaterialCommit:(NSUInteger)ticket scope:(ICVideoBackgroundLibraryScope)scope {
    // Called on the import worker, including after a potentially long transcode.
    return [self queuedMaterialTicket:ticket scope:scope] &&
        ICVideoBackgroundReadSettingsWithError(NULL)!=nil &&
        [self queuedMaterialTicket:ticket scope:scope];
}
- (BOOL)containsMaterialID:(NSString *)identifier {
    for (NSDictionary *item in self.materials) if ([item[@"id"] isEqualToString:identifier]) return YES;
    return NO;
}
- (void)materialReadOnly:(NSString *)message {
    ++self.generation;
    self.settings=nil; self.editingMaterials=NO; self.loadingMaterials=NO;
    self.libraryError=message;
    self.navigationItem.prompt=@"读取失败 · 只读；可后退或点重试";
    self.grid.backgroundView=[self statusViewWithText:message];
    self.grid.backgroundView.hidden=self.materials.count>0;
    [self.thumbnailQueue cancelAllOperations];
    [self.grid reloadData]; [self updateNavigation];
    ICVBPresentError(self,message);
}
- (NSString *)selectedKeyForScope:(ICVideoBackgroundLibraryScope)scope {
    if(scope==ICVideoBackgroundLibraryScopeMain||scope==ICVideoBackgroundLibraryScopeSide||scope==ICVideoBackgroundLibraryScopeLockScreen)
        return ICVideoBackgroundIndependentSelectionKeyForScope(scope);
    return ICVideoBackgroundSelectionKeyForScope(scope,scope==ICVideoBackgroundLibraryScopeShared);
}
- (void)refreshMaterials {
    if (self.busy) return;
    NSUInteger generation=++self.generation;
    ICVideoBackgroundLibraryScope requestedScope=self.requestedScope;
    self.settings=nil;
    self.loadingMaterials=YES;
    self.libraryError=nil;
    self.editingMaterials=NO;
    self.navigationItem.prompt=@"正在读取视频背景配置和素材库…";
    self.grid.backgroundView=[self statusViewWithText:self.navigationItem.prompt];
    self.grid.backgroundView.hidden=self.materials.count>0;
    [self updateNavigation];
    [self.grid reloadData];
    [self.thumbnailQueue cancelAllOperations];
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *readError=nil;
        NSDictionary *settings=ICVideoBackgroundReadSettingsWithError(&readError);
        ICVideoBackgroundLibraryScope scope=requestedScope;
        /* New video UI owns Main/Side/LockScreen scopes. Legacy sharedBackground
         * remapping remains only for the old compact/expanded compatibility entry. */
        if (settings && requestedScope!=ICVideoBackgroundLibraryScopeMain &&
            requestedScope!=ICVideoBackgroundLibraryScopeSide &&
            requestedScope!=ICVideoBackgroundLibraryScopeLockScreen &&
            ICVBSharedBackground(settings)) scope=ICVideoBackgroundLibraryScopeShared;
        NSArray *items=settings?ICVideoBackgroundListMaterials(scope):nil;
        dispatch_async(dispatch_get_main_queue(), ^{ typeof(self) self=weakSelf; if(!self||generation!=self.generation)return;
            self.loadingMaterials=NO;
            if (!settings || !items) {
                // Leave the last successful material/selection snapshot intact and read-only.
                self.libraryError=!settings?[NSString stringWithFormat:@"配置读取失败：%@",readError.localizedDescription?:@"无法读取独立配置。"]:@"素材库读取失败；无法列出素材，未更改当前选择。";
                self.navigationItem.prompt=@"读取失败 · 只读；可后退或点重试";
                self.grid.backgroundView=[self statusViewWithText:[NSString stringWithFormat:@"%@\n当前只读，点右上角重试；也可返回。",self.libraryError]];
                self.grid.backgroundView.hidden=self.materials.count>0;
                [self.grid reloadData];
                [self updateNavigation];
                ICVBPresentError(self,self.libraryError);
                return;
            }
            self.settings=settings; self.activeScope=scope; self.materials=items;
            if(scope==ICVideoBackgroundLibraryScopeMain||scope==ICVideoBackgroundLibraryScopeSide||scope==ICVideoBackgroundLibraryScopeLockScreen)
                self.selectedID=ICVideoBackgroundSelectedIDForIndependentScope(self.settings,scope)?:@"";
            else self.selectedID=self.settings[[self selectedKeyForScope:scope]]?:@"";
            switch(scope){
                case ICVideoBackgroundLibraryScopeMain:self.title=@"主岛视频素材";break;
                case ICVideoBackgroundLibraryScopeSide:self.title=@"副岛视频素材";break;
                case ICVideoBackgroundLibraryScopeLockScreen:self.title=@"锁屏通知背景素材";break;
                case ICVideoBackgroundLibraryScopeCompact:self.title=@"缩小态视频素材";break;
                case ICVideoBackgroundLibraryScopeExpanded:self.title=@"展开态视频素材";break;
                default:self.title=@"共享视频背景素材";break;
            }
            self.navigationItem.prompt=nil;
            self.libraryError=nil;
            self.grid.backgroundView=self.materials.count?nil:[self emptyView];
            [self.grid reloadData];
            [self updateNavigation];
        });
    });
}
- (void)updateNavigation {
    UIBarButtonItem *add=[[UIBarButtonItem alloc]initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(importOptions)];
    add.enabled=self.settings!=nil && !self.busy && !self.editingMaterials;
    self.grid.allowsSelection=add.enabled;
    if(self.editingMaterials){
        UIBarButtonItem *done=[[UIBarButtonItem alloc]initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(finishEditing)];
        self.navigationItem.rightBarButtonItems=@[done];
    } else if (!self.settings) {
        UIBarButtonItem *retry=[[UIBarButtonItem alloc]initWithTitle:@"重试" style:UIBarButtonItemStylePlain target:self action:@selector(refreshMaterials)];
        retry.enabled=!self.busy && !self.loadingMaterials;
        self.navigationItem.rightBarButtonItems=@[add,retry];
    } else self.navigationItem.rightBarButtonItems=@[add];
}
- (void)longPressGrid:(UILongPressGestureRecognizer *)gesture {
    if(gesture.state!=UIGestureRecognizerStateBegan||self.busy||!self.settings)return;
    NSIndexPath *path=[self.grid indexPathForItemAtPoint:[gesture locationInView:self.grid]];
    if(path){self.editingMaterials=YES;[self updateNavigation];[self.grid reloadData];}
}
- (void)finishEditing { self.editingMaterials=NO; [self updateNavigation]; [self.grid reloadData]; }
- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section { return self.materials.count; }
- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    ICVBVideoGridCell *cell=[collectionView dequeueReusableCellWithReuseIdentifier:@"videoGrid" forIndexPath:indexPath];
    NSDictionary *item=self.materials[(NSUInteger)indexPath.item]; NSString *identifier=item[@"id"]?:@"";
    cell.representedID=identifier; cell.name.text=item[@"filename"]?:@"素材";
    BOOL video=[item[@"kind"] isEqual:@"video"];
    BOOL gif=[item[@"kind"] isEqual:@"animated-image"] || [cell.name.text.pathExtension.lowercaseString isEqualToString:@"gif"];
    cell.kind.text=video?@"视频 · 静音预览":(gif?@"GIF · 首帧":@"图片");
    cell.preview.hidden=!video || self.editingMaterials;
    BOOL selected=[identifier isEqualToString:self.selectedID]; cell.check.hidden=!selected; cell.minus.hidden=!self.editingMaterials;
    cell.contentView.layer.borderWidth=selected?2:0; cell.contentView.layer.borderColor=selected?UIColor.systemGreenColor.CGColor:UIColor.clearColor.CGColor;
    cell.userInteractionEnabled=YES; NSString *cacheKey=[NSString stringWithFormat:@"%ld:%@",(long)self.activeScope,identifier];
    UIImage *cached=[self.thumbnails objectForKey:cacheKey]; cell.thumb.image=cached?:[UIImage systemImageNamed:[item[@"kind"] isEqual:@"video"]?@"film":@"photo"];
    __weak typeof(self) weakSelf=self; __weak ICVBVideoGridCell *weakCell=cell;
    cell.deleteAction=^{ typeof(self) owner=weakSelf; ICVBVideoGridCell *target=weakCell; if(owner&&target)[owner confirmDeleteItem:item]; };
    cell.previewAction=^{ [weakSelf previewVideo:identifier]; };
    if (!cached) {
        NSUInteger generation=self.generation;
        ICVideoBackgroundLibraryScope scope=self.activeScope;
        [self.thumbnailQueue addOperationWithBlock:^{
            NSURL *url=ICVideoBackgroundMaterialURL(scope,identifier);
            UIImage *image=video?ICVBVideoThumbnail(url):ICVBImageThumbnail(url);
            if (!image) return;
            [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                typeof(self) owner=weakSelf;
                if (!owner || generation!=owner.generation || scope!=owner.activeScope) return;
                [owner.thumbnails setObject:image forKey:cacheKey cost:CGImageGetBytesPerRow(image.CGImage)*CGImageGetHeight(image.CGImage)];
                ICVBVideoGridCell *target=weakCell;
                if ([target.representedID isEqualToString:identifier]) target.thumb.image=image;
            }];
        }];
    }
    return cell;
}
- (CGSize)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat width=CGRectGetWidth(collectionView.bounds); CGFloat itemWidth=floor((width-24-10)/2); return CGSizeMake(itemWidth,itemWidth*1.12);
}
- (void)previewVideo:(NSString *)identifier {
    if (!self.settings || self.busy || self.editingMaterials || self.presentedViewController) return;
    self.busy=YES;
    [self updateNavigation];
    ICVideoBackgroundLibraryScope scope=self.activeScope;
    NSUInteger generation=self.generation;
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        AVAsset *asset=ICVBVideoOnlyPreviewAsset(ICVideoBackgroundMaterialURL(scope,identifier));
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self) return;
            self.busy=NO;
            if (generation!=self.generation || !ICVBVisible(self)) return;
            [self updateNavigation];
            if (self.presentedViewController) return;
            if (!asset) { ICVBPresentError(self,@"视频素材无法构造静音预览。"); return; }
            ICVBPreviewController *preview=[ICVBPreviewController new];
            AVPlayer *player=[AVPlayer playerWithPlayerItem:[AVPlayerItem playerItemWithAsset:asset]];
            player.muted=YES; player.volume=0; preview.player=player;
            preview.allowsPictureInPicturePlayback=NO;
            [self presentViewController:preview animated:YES completion:^{ [preview.player play]; }];
        });
    });
}
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:NO];
    if(!self.settings || self.busy || self.editingMaterials || (NSUInteger)indexPath.item>=self.materials.count) return;
    [self writeSelection:self.materials[(NSUInteger)indexPath.item][@"id"]];
}
- (void)writeSelection:(NSString *)identifier {
    if (!self.settings || self.busy || self.editingMaterials || !identifier) return;
    self.busy=YES; [self updateNavigation];
    ICVideoBackgroundLibraryScope scope=self.activeScope;
    NSString *key=[self selectedKeyForScope:scope];
    NSUInteger generation=self.generation;
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *error=nil, *readError=nil;
        BOOL ok=[weakSelf queuedMaterialTicket:generation scope:scope] && ICVideoBackgroundWriteSettings(@{key:identifier},&error);
        NSDictionary *snapshot=ok?ICVideoBackgroundReadSettingsWithError(&readError):nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self) return;
            if (generation!=self.generation || !ICVBVisible(self) || scope!=self.activeScope) return;
            self.busy=NO;
            if (!ok || !snapshot) {
                NSString *message=ok?[NSString stringWithFormat:@"已保存，但无法验证选择：%@；已暂停编辑，请重试读取。",readError.localizedDescription?:@"配置读取失败。"]:
                    [NSString stringWithFormat:@"选择保存失败：%@；保留最近成功选择，已暂停编辑。",error.localizedDescription?:@"无法写入配置。"];
                [self materialReadOnly:message];
                return;
            }
            self.settings=snapshot;
            self.selectedID=snapshot[key]?:@"";
            [self.grid reloadData]; [self updateNavigation];
        });
    });
}
- (void)confirmDeleteItem:(NSDictionary *)item {
    if(!self.settings||self.busy||!self.editingMaterials)return;
    NSString *identifier=item[@"id"];
    if (![self containsMaterialID:identifier]) return;
    NSUInteger ticket=self.generation;
    ICVideoBackgroundLibraryScope scope=self.activeScope;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"删除素材？" message:item[@"filename"]?:@"此操作不可撤销。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf=self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action){
        typeof(self) self=weakSelf;
        if (!self || self.busy || !self.editingMaterials || ![self materialTicket:ticket scope:scope] || ![self containsMaterialID:identifier]) return;
        self.busy=YES; [self updateNavigation];
        dispatch_async(ICVBPreferencesQueue(), ^{
            NSError *error=nil, *readError=nil;
            NSDictionary *snapshot=ICVideoBackgroundReadSettingsWithError(&readError);
            BOOL ok=snapshot && [weakSelf queuedMaterialTicket:ticket scope:scope] && ICVideoBackgroundDeleteMaterial(scope,identifier,&error);
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self=weakSelf;
                if (!self || ![self materialTicket:ticket scope:scope]) return;
                self.busy=NO;
                if (!snapshot) { [self materialReadOnly:readError.localizedDescription?:@"配置读取失败；未删除素材，请重试。"]; return; }
                [self refreshMaterials];
                if(!ok) ICVBPresentError(self,error.localizedDescription?:@"删除失败。");
            });
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importOptions {
    if(self.busy||self.presentedViewController||!self.settings||self.editingMaterials)return;
    NSUInteger ticket=self.generation; ICVideoBackgroundLibraryScope scope=self.activeScope;
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:@"导入视频背景素材" message:@"素材只写入当前生效的共享/独立图库，不会自动启用视频背景。" preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:@"照片图库" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a){if ([self materialTicket:ticket scope:scope]) [self presentPhotoPicker];}]];
    [menu addAction:[UIAlertAction actionWithTitle:@"文件" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a){if ([self materialTicket:ticket scope:scope]) [self presentDocumentPicker];}]];
    [menu addAction:[UIAlertAction actionWithTitle:@"取消当前选择" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a){if ([self materialTicket:ticket scope:scope]) [self writeSelection:@""];}]];
    [menu addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    if(menu.popoverPresentationController){menu.popoverPresentationController.barButtonItem=self.navigationItem.rightBarButtonItems.lastObject;}
    [self presentViewController:menu animated:YES completion:nil];
}
- (void)presentPhotoPicker {
    if (!self.settings || self.busy || self.editingMaterials || self.loadingMaterials || self.materialPicker) return;
    PHPickerConfiguration *configuration=[[PHPickerConfiguration alloc]init]; configuration.preferredAssetRepresentationMode=PHPickerConfigurationAssetRepresentationModeCurrent; configuration.selectionLimit=1; configuration.filter=[PHPickerFilter anyFilterMatchingSubfilters:@[PHPickerFilter.imagesFilter,PHPickerFilter.videosFilter]];
    PHPickerViewController *picker=[[PHPickerViewController alloc]initWithConfiguration:configuration]; picker.delegate=self;
    self.pickerGeneration=self.generation; self.pickerScope=self.activeScope; self.materialPicker=picker;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)presentDocumentPicker {
    if (!self.settings || self.busy || self.editingMaterials || self.loadingMaterials || self.materialPicker) return;
    NSMutableArray<UTType *> *supported=[NSMutableArray array];
    for(NSString *extension in @[@"mp4",@"mov",@"m4v",@"png",@"jpg",@"jpeg",@"heic",@"heif",@"webp",@"tiff",@"tif",@"bmp",@"gif"]){
        UTType *type=[UTType typeWithFilenameExtension:extension conformingToType:UTTypeData]; if(type)[supported addObject:type];
    }
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]initForOpeningContentTypes:supported asCopy:YES]; picker.delegate=self; picker.allowsMultipleSelection=NO;
    self.pickerGeneration=self.generation; self.pickerScope=self.activeScope; self.materialPicker=picker;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSUInteger ticket=self.pickerGeneration;
    ICVideoBackgroundLibraryScope scope=self.pickerScope;
    BOOL allowed=picker==self.materialPicker && !self.busy && [self materialTicket:ticket scope:scope];
    PHPickerResult *result=results.firstObject;
    NSItemProvider *provider=allowed ? result.itemProvider : nil; NSString *type=nil;
    if ([provider hasItemConformingToTypeIdentifier:UTTypeGIF.identifier]) type=UTTypeGIF.identifier;
    if (!type) for(NSString *candidate in provider.registeredTypeIdentifiers){UTType *content=[UTType typeWithIdentifier:candidate];if([content conformsToType:UTTypeMovie]||[content conformsToType:UTTypeImage]){type=candidate;break;}}
    // Acquire busy before dismiss: UIKit may synchronously send viewWillAppear.
    // That appearance must not refresh/revoke the ticket of this valid import.
    BOOL willLoad=allowed && result && type;
    if (willLoad) { self.busy=YES; self.navigationItem.prompt=@"正在准备照片素材…"; [self updateNavigation]; }
    if (picker==self.materialPicker) self.materialPicker=nil;
    [picker dismissViewControllerAnimated:YES completion:^{
        if (allowed && result && !type) ICVBPresentError(self,@"照片提供方没有可读取的图片或视频文件。");
    }];
    if (!willLoad) return;
    __weak typeof(self) weakSelf=self;
    [provider loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *temporaryURL,NSError *providerError){
        NSError *copyError=providerError; NSURL *stableURL=temporaryURL?ICVBStablePhotoCopy(temporaryURL,type,&copyError):nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self=weakSelf;
            if (!self || ![self materialTicket:ticket scope:scope]) {
                if (stableURL) dispatch_async(ICVBPreferencesQueue(), ^{ [[NSFileManager defaultManager]removeItemAtURL:stableURL.URLByDeletingLastPathComponent error:nil]; });
                if (self && self.generation==ticket) { self.busy=NO; self.navigationItem.prompt=nil; [self updateNavigation]; }
                return;
            }
            if(!stableURL){self.busy=NO;self.navigationItem.prompt=nil;[self updateNavigation];ICVBPresentError(self,copyError.localizedDescription?:@"无法复制照片提供方的临时文件。");return;}
            [self importStableURL:stableURL scope:scope];
        });
    }];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSUInteger ticket=self.pickerGeneration;
    ICVideoBackgroundLibraryScope scope=self.pickerScope;
    BOOL allowed=controller==self.materialPicker && !self.busy && [self materialTicket:ticket scope:scope];
    if (controller==self.materialPicker) self.materialPicker=nil;
    NSURL *url=urls.firstObject;
    if (!url || !allowed) return;
    self.busy=YES; self.navigationItem.prompt=@"正在导入文件…"; [self updateNavigation];
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *readError=nil;
        NSDictionary *snapshot=ICVideoBackgroundReadSettingsWithError(&readError);
        if (!snapshot) {
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self=weakSelf; if (!self || ![self materialTicket:ticket scope:scope]) return; self.busy=NO;
                [self materialReadOnly:readError.localizedDescription?:@"配置读取失败；未导入素材，请重试。"]; });
            return;
        }
        if (![weakSelf queuedMaterialTicket:ticket scope:scope]) return;
        ICVideoBackgroundImportAuthorizedURL(url,scope,^{return [weakSelf authorizeMaterialCommit:ticket scope:scope];},^(NSString *identifier,NSError *error){
            typeof(self) self=weakSelf; if(!self || ![self materialTicket:ticket scope:scope])return; self.busy=NO;
            self.navigationItem.prompt=nil; [self refreshMaterials];
            if(!identifier)ICVBPresentError(self,error.localizedDescription?:@"导入失败；当前选择未更改。");
        });
    });
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    if (controller!=self.materialPicker) return;
    self.materialPicker=nil; self.navigationItem.prompt=nil; [self updateNavigation];
}
- (void)importStableURL:(NSURL *)stableURL scope:(ICVideoBackgroundLibraryScope)scope {
    NSUInteger ticket=self.generation;
    if (!self.busy || ![self materialTicket:ticket scope:scope]) {
        dispatch_async(ICVBPreferencesQueue(), ^{ [[NSFileManager defaultManager]removeItemAtURL:stableURL.URLByDeletingLastPathComponent error:nil]; });
        self.busy=NO; [self updateNavigation]; return;
    }
    __weak typeof(self) weakSelf=self;
    dispatch_async(ICVBPreferencesQueue(), ^{
        NSError *readError=nil;
        NSDictionary *snapshot=ICVideoBackgroundReadSettingsWithError(&readError);
        if (!snapshot) {
            [[NSFileManager defaultManager]removeItemAtURL:stableURL.URLByDeletingLastPathComponent error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self=weakSelf; if (!self || ![self materialTicket:ticket scope:scope]) return; self.busy=NO;
                [self materialReadOnly:readError.localizedDescription?:@"配置读取失败；未导入素材，请重试。"]; });
            return;
        }
        if (![weakSelf queuedMaterialTicket:ticket scope:scope]) {
            [[NSFileManager defaultManager]removeItemAtURL:stableURL.URLByDeletingLastPathComponent error:nil]; return;
        }
        ICVideoBackgroundImportAuthorizedURL(stableURL,scope,^{return [weakSelf authorizeMaterialCommit:ticket scope:scope];},^(NSString *identifier,NSError *error){
            dispatch_async(ICVBPreferencesQueue(), ^{[[NSFileManager defaultManager]removeItemAtURL:stableURL.URLByDeletingLastPathComponent error:nil];});
            typeof(self) self=weakSelf; if(!self || ![self materialTicket:ticket scope:scope])return; self.busy=NO;
            self.navigationItem.prompt=nil; [self refreshMaterials];
            if(!identifier)ICVBPresentError(self,error.localizedDescription?:@"导入失败；当前选择未更改。");
        });
    });
}
- (void)openDirectoryForScope:(ICVideoBackgroundLibraryScope)scope { [ICVideoBackgroundLibraryController openDirectoryForScope:scope presentingFrom:self]; }
+ (void)openDirectoryForScope:(ICVideoBackgroundLibraryScope)scope presentingFrom:(UIViewController *)controller {
    dispatch_async(ICVBPreferencesQueue(), ^{NSString *path=ICVideoBackgroundDirectoryPathForScope(scope);dispatch_async(dispatch_get_main_queue(), ^{
        if(!path.length){ICVBPresentError(controller,@"无法读取素材目录路径。");return;}
        NSCharacterSet *unreserved=[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
        NSString *encoded=[path stringByAddingPercentEncodingWithAllowedCharacters:unreserved];NSURL *url=encoded?[NSURL URLWithString:[@"filza://view/" stringByAppendingString:encoded]]:nil;
        if(url&&[UIApplication.sharedApplication canOpenURL:url]){[UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success){if(!success)[self showPath:path from:controller];}];}
        else [self showPath:path from:controller];
    });});
}
+ (void)showPath:(NSString *)path from:(UIViewController *)controller {
    if(!controller.view.window||controller.presentedViewController)return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"素材目录路径" message:path preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制路径" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){UIPasteboard.generalPasteboard.string=path;}]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];[controller presentViewController:alert animated:YES completion:nil];
}
@end

static NSURL *ICVBStablePhotoCopy(NSURL *source,NSString *typeIdentifier,NSError **error) {
    if(!source.isFileURL){if(error)*error=[NSError errorWithDomain:@"ICVideoBackgroundImport" code:1 userInfo:@{NSLocalizedDescriptionKey:@"照片图库未提供本地文件。"}];return nil;}
    NSFileManager *fm=NSFileManager.defaultManager; NSString *folder=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"ICVideoBackgroundImport-%@",NSUUID.UUID.UUIDString]];
    if(![fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:error])return nil;
    NSString *extension=source.pathExtension;
    if(!extension.length)extension=[UTType typeWithIdentifier:typeIdentifier].preferredFilenameExtension;
    if(!extension.length)extension=@"media";
    NSString *destination=[folder stringByAppendingPathComponent:[@"import." stringByAppendingString:extension]];
    if(![fm copyItemAtURL:source toURL:[NSURL fileURLWithPath:destination] error:error]){[fm removeItemAtPath:folder error:nil];return nil;}
    return [NSURL fileURLWithPath:destination];
}
