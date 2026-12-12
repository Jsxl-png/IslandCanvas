# IslandCanvas beta 14 — 设备验收矩阵

**候选定位范围：iOS 16.0–17.3.1，且带原生灵动岛的六种受支持 iPhone；全部真机用例尚未验收。beta14 是波形子树拒绝分支诊断候选，不保证视觉修好，拒绝门槛仍原样 fail-closed。** 现场摘要（own-cache ready/pin=1、bridge acknowledged、enabled/asset/playback=1、几何／能力均为1）仍以 `expanded-waveform-subtree-unverified` 拒绝；这不是视觉输出证据。目标分类和验收顺序见 [BETA14-SUBTREE-DIAGNOSTICS.md](BETA14-SUBTREE-DIAGNOSTICS.md)，继承修复见 [BETA13-DARWIN-OPEN.md](BETA13-DARWIN-OPEN.md)，系统及素材范围见 [BETA12-SUPPORT.md](BETA12-SUPPORT.md)。下方 beta1 用例仅作历史，不能采用其中旧范围、视频或浮窗测试作为当前契约。

- 硬件：iPhone 14 Pro / Pro Max、15 / Plus / Pro / Pro Max；iOS15、17.3.2及以后、无岛、iPad、模拟器和未知机型应在入口拒绝，不安装Hook或发布桥。
- 仅Rootless/RootHide，安装匹配bootstrap的一种；firmware依赖 >=16.0且<=17.3.1。Preferences/MediaRemoteUI/SpringBoard 三目标 TERM 尝试不等于新版加载成功，须分别核当前版本、时间和即时证据。
- 模式UI只有仅原生；旧mode0/2在运行时投影到1而不写回存储，原生未匹配不能退回浮窗。四设置分别选材、开关、调整，不互相启用。
- 素材只静态图片/GIF，装饰独立PNG/GIF；验证0、30MiB-1、恰30MiB、30MiB+1、改名视频、历史MOV/MP4、损坏或过解码预算数据。上限31,457,280字节；视频不得发布或加载，不自动删除原文件。Photos/Files安全URL、取消/后台返回、失败无半成品、GIF不展平和预览/切换/删除均待验。
- 汽水、酷狗、QQ、系统音乐、网易云、Spotify逐App分别验证紧凑/展开播放、暂停、切歌、锁屏/AOD、方向、离窗复用、停用和内存警告；不以某一App或机型推广全部组合。
- own-cache首次失败后再就绪、有限退避/耗尽、owner/路径/符号链接负例；成功pin后inode替换必须拒绝。延迟恢复须新请求和严格当前ack；旧snapshot/nil ack/过期六秒租约不能显示。初始化/request/read各自时间不能被心跳刷新，notify不授身份或显示权。
- 只修改唯一明确小波形/录屏附件/专辑，不隐藏整个remote canvas、封面控制按钮、电话导航等非音乐活动、麦克风或摄像头指示；失资格、离窗、重入、停用与过期均须恢复原层。录屏不控制启停，专辑不宣称跟音乐暂停同步。
- 提供OS build、machine、bootstrap/注入方案、包版本/方案、播放器、四设置、素材字节、即时诊断时间/文件age、视觉结果和崩溃日志。源码/包检查不替代Darwin、UIKit、ImageIO、notify IPC或视觉验收。

---

# IslandCanvas 0.1.0 beta 1 — 历史 device test matrix（非当前支持契约）

**No rows below are marked passed on a real device.** Compiler, linker, archive and package checks do not satisfy these tests.

## Environments

| OS / hardware | Preferred mode | Status |
|---|---|---|
| iOS 15.x iPhone (no native island) | Floating compatibility pill | Not device-tested |
| iPadOS 15.x–17.0 | Floating compatibility pill | Not device-tested |
| iOS 16.x–17.0 iPhone without native island | Floating compatibility pill | Not device-tested |
| iOS 16.x native island iPhone | Native attachment, or floating fail-closed fallback | Not device-tested |
| iOS 17.0 native island iPhone | Native attachment, or floating fail-closed fallback | Not device-tested |
| Rootless bootstrap | Install only matching rootless package | Package structure checked by CI |
| RootHide bootstrap | Install only matching roothide package | Package structure checked by CI |

## Start safely

1. Install only the package matching the jailbreak environment. Dependencies: firmware >=15.0, mobilesubstrate-compatible hook provider, PreferenceLoader.
2. Restart SpringBoard through the jailbreak's normal interface. The default master switch is **off**; enabling requires choosing an imported asset.
3. Open Settings → IslandCanvas → material library. Import a small static PNG first; select it, return to the root page and enable.
4. Use automatic mode initially. On hardware without a native island, expect a custom floating display, not a system Dynamic Island.
5. To recover from runtime issues use the jailbreak's safe mode and remove `com.jsxl.islandcanvas`. No install-time script modifies SpringBoard files.

## Functional cases (all require a real device)

- Photos picker: PNG, JPEG, still image with orientation; animated GIF; short MP4/MOV; cancel; unsupported or >100 MiB file. No partial catalog item should remain after failure.
- Files picker: local file, iCloud/security-scoped file, revoked/unavailable URL, GIF with misleading extension. The source file must remain unchanged.
- Library: thumbnail and kind badge, detail preview, select, rename including Unicode, delete selected item with confirmation, rapid import and delete, return from picker after app backgrounding.
- Playback: GIF/frame timing and muted video loop at 0.25×, 1× and 4×; fit/fill; size, offsets and opacity. No audio session activation or music route change.
- Lifecycle: music start/pause/resume/stop; show-when-paused both ways; screen lock/unlock; always-on display; rotation and iPad multitasking; Settings app suspension; memory warning.
- Native match: compact music island only; expanded island, calls, timers, navigation and nonmusic live activities must not have portal content hidden. Disabling, changing mode, removing asset or detaching host must restore every changed original layer property.
- Floating mode: must not become key window, receive touches, cover lock screen or prevent status/system UI interactions.
- Filesystem: settings/assets readable by Settings and SpringBoard; imported media remains in `/var/mobile/Library/IslandCanvas`. Removal of the tweak intentionally preserves user media; delete through library or remove this directory manually if desired.

## Reporting a result

Provide OS build, device family, jailbreak/bootstrap, package scheme, package version, chosen mode, media kind, repeatable steps and crash log if available. Do not report a whole OS family as supported from one successful device run.
