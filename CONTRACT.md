# IslandCanvas shared implementation contract
Project /var/minis/workspace/IslandCanvas. All code is independently authored, MIT, deployment iOS15, UIKit Objective-C ARC (no Swift/Logos needed). Source filename extensions .m.
Shared/ICShared.h + .m provides:
NSString *ICRootDirectory(void); // /var/mobile/Library/IslandCanvas, create if necessary
NSDictionary *ICReadSettings(void); // read settings.plist in root, defaults merged
BOOL ICWriteSettings(NSDictionary *settings, NSError **error); // atomic write + Darwin notify
NSArray<NSDictionary *> *ICReadLibrary(void); // array of metadata from per-item directories
NSDictionary *ICSelectedAsset(void); // selectedID from settings, nil if absent
NSString *ICAssetPath(NSDictionary *asset); // media path from UUID dir + validated filename
UIImage *ICAssetThumbnail(NSDictionary *asset);
NSDictionary *ICImportAsset(NSURL *fileURL, NSString *displayName, NSError **error); // sync on background queue, copies temp URL, validates type/limits, thumbnail; metadata keys id,name,filename,kind(image/gif/video),duration
BOOL ICRenameAsset(NSString *assetID, NSString *name, NSError **error);
BOOL ICDeleteAsset(NSString *assetID, NSError **error); // deselect removed asset + notify
extern NSString * const ICSettingsNotification; // com.jsxl.islandcanvas.changed
extern NSString * const ICSettingsPath; // /var/mobile/Library/IslandCanvas/settings.plist
@interface ICMediaView : UIView
@property(nonatomic) double speed; // .25..4 GIF/video
@property(nonatomic,getter=isActive) BOOL active; // pauses timers/player hidden/detached
@property(nonatomic) NSInteger fitMode; // 0 aspectFit, 1 aspectFill
- (void)loadAsset:(NSDictionary *)asset; // nil stops/clears, async safely generation token
@end
Settings keys/defaults: enabled NO; mode 0 (0 auto native then floating if unavailable,1 native only,2 floating only); selectedID @""; speed 1.0; size 28.0 (16..64 pt); offsetX 0.0 (-120..120); offsetY 0.0 (-60..160); opacity 1.0; fitMode 0; showWhenPaused NO. Update Darwin notification on any library/config change. Hook and prefs share direct plist path to avoid CFPreferences inconsistency. Invalid files fail, do not overwrite previous item. No unbounded decoded GIF frames (downsample to 192px, cache bounded), no audio playback, video muted loop using AVQueuePlayer/AVPlayerLooper.
Prefs root class ICRootListController : PSListController in prefs/ICRootListController.m. Use UIKit custom child table/collection controllers. Root Info.plist principal class + PreferenceLoader entry. Build files owner is main agent (don't write Makefiles). Shared agent owns Shared/* ONLY. Prefs agent owns prefs/*.m, prefs/*.h, prefs/Resources/* and layout/Library/PreferenceLoader/Preferences/IslandCanvas.plist ONLY. Main owns src/*, Makefiles, build tooling, README, docs, Github. Shared.h contract can add optional methods but preserve these names/signatures. Do not run two parallel writes on same file.
