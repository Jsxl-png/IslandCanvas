# IslandCanvas 0.1.0-beta.21 · 本地候选说明

**候选版本**：`0.1.0-beta.21` / Debian `0.1.0~beta21` / build `21`；分支 `feature/video-background-rebuild`。本说明描述当前源码候选，不是设备验收或发布声明。Beta 20 的历史文档 [`BETA20-CHANGES.md`](BETA20-CHANGES.md) 原样保留。

## 本轮完整范围

本候选对视频背景设置/配置与runtime策略进行了较大重做，保留产品品牌“鹏的灵动岛跳舞”与 Pgg 作者标识。首页只更换视频背景入口的图示/呈现；首页既有 **七个 route** 保持原样，没有合并其他功能入口。新的视频页覆盖以下角色与选项：

- **Main 主岛**复用旧 `Shared` 物理素材目录，改用 `mainSelectedID` 独立保存选择；仅在新 key 缺失时兼容旧 shared 选择。紧凑、展开态继续独立启用/选择。
- **Side 副岛**与 **LockScreen 锁屏**各有独立素材根与选择键（`selectedSideID`、`lockScreenSelectedID`）。Main/Side/LockScreen 的库入口绕过旧的 sharedBackground 选择投影；共享根删除仅清理匹配该资产的选择，不清空不相关选项。
- **通知背景**与锁屏背景有各自开关和宿主判断；选择/开启设置并不构成宿主已匹配或画面已显示的证明。相关私有系统宿主仍必须在运行时逐机型确认，异常或不可验证时不得按“已成功”处理。
- **触发条件**提供 native-visible、仅媒体播放、指定来源 App 三类；来源 App 清单由应用选择器维护，bundle identifier 有字符/长度约束并有读取上限。配置默认主岛启用、通知及锁屏禁用、诊断日志禁用；循环默认开启。实际偏好以 `ICVideoBackgroundDefaults` / `VideoBackground.plist` 为准。
- **显示与播放**包括通用透明度、隐藏黑色药丸、磨砂/玻璃开关、loop，以及锁屏暂停隐藏设置。磨砂只使用普通 UIKit blur，不是 iOS 26 Liquid Glass。播放及画面生命周期仍受runtime状态/宿主条件限制。
- **安全存储与删选联动**增加 Main/LockScreen 的有效 scope、合法 bundle ID 校验、选择键兼容解析及针对删除资产的条件性选择清理；离线策略/存储测试覆盖的是纯逻辑/源码契约，不是 iOS 文件系统或 Preferences/SpringBoard 实机行为。

录屏装饰源码和说明也有一个与既有视频/同 host 场景相关的补丁；它仅是本地源码候选，不证明录屏私有宿主类存在、两个功能可同时正确显示或恢复。原有录屏功能与该补丁的限制以 [`RECORDING-DECORATIONS.md`](RECORDING-DECORATIONS.md) 为准，设备上仍须验证。

## 不变与兼容边界

- 不改包 identifier、品牌资产、Pgg/作者标识；没有引入第三方二进制。
- 首页仍是既有七 route；非视频入口 route 不在本候选重排或删除。
- 既有 Beta 20 共享/独立视频库与播放基础、素材和预算限制仍按历史文档及当前源码继承；本候选的 scope/default/key 细节不应与旧版行为混为一谈。
- 历史旧 `selectedID` / shared selection 只按源码定义的缺键兼容路径读取；新选择不应通过旧 `sharedBackground` 映射串扰到 compact/expanded。
- 支持范围仍继承项目现有 iOS 16.0–17.3.1 与闭集 Island 机型契约。该支持范围不等于每个 OS、机型或越狱环境已测试。

## 验证边界与待设备检查

源码中的可验证标记、静态 Python 测试、source-contract 测试、包验收脚本以及 actionlint 都只能证明其各自离线/静态契约。它们不能证明应用列表私有接口签名、通知/锁屏宿主匹配、video view 可见性、药丸恢复、玻璃层级、媒体播放连续性、发热/耗电、或录屏补丁实际效果。不得把编译字符串/marker 当作真机功能完成，也不宣称私有 API 已实测。

设备测试至少应分别覆盖：受支持机型与系统版本；Main/compact/expanded/Side/通知/LockScreen 的独立开关和素材选择；共享根/独立根的导入、切换、删除和旧设置升级；三类触发条件及应用列表异常；loop、锁屏、亮屏、通知离开/重进；关闭时原始界面和黑色背景恢复；玻璃开关两态；视频与录屏功能同 host 并发、移除/恢复；多次重载、崩溃与内存/温控观察。需记录宿主和OS版本、日志/截图与回归，不使用旧快照代替新运行证据。

本地版本/打包准备未提交、未推送、未触发 CI、未安装或发布。Theos 未设置，本地没有执行 Rootless/RootHide DEB 构建；包和设备验证状态必须以外部后续报告更新。
