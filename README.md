# 鹏的灵动岛跳舞 · Pgg

![原创品牌图标](branding/icon.png)

使用独立编写的 Objective-C 运行时和设置面板，在带原生灵动岛的设备上对右侧小型媒体附件进行保守适配；素材大小上限 30 MiB（31,457,280 字节），可导入格式见下文的系统解码及转码边界。内部工程名仍为 IslandCanvas，以保持覆盖升级的包标识和素材目录不变。

**本地 0.1.9 独立录屏跳舞配置候选：`0.1.9` / Debian `0.1.9` / build `32`。** 基于公开分支 `fix/recording-shortcut-visibility-recovery-0.1.9`，新增独立录屏跳舞首页入口、动画/位置子页、配置域 `com.jsxl.islandcanvas.recordingdance` 和素材选择。保留既有录屏样式页与 hook owner；不另装重复系统 hook，两个功能共享安全素材库，runtime 按独立配置路由。静态合同和 arm64/arm64e 语法已检查；仍未真机安装或验证视觉效果，不能视为兼容性认证。

用户新 JSON 将此前的 `expanded-waveform-subtree-unverified` 定位为 `layer-nonpositive`，记录 `flags=29`、`depth=1`；own-cache `ready / pin=1`、桥 `acknowledged`、enabled／asset／playback 和几何／能力提示通过，不等于显示成功。新截图确已展开，仍是原生波形；诊断弹窗可能来自旧采样，不能归因为用户未展开或未安装。此样本无法证明当前设备上的失败图层满足空容器条件。经确认允许开发保守修复：仅对可证无自身绘制、无变换/动画/副作用的 plain 空 CALayer 中间容器，继续完整遍历子层；不是将整个容器子树 skip。精确 predicate 由冻结生产源码及对应回归约束，本文不猜测新的 mask 位数或 schema 常量。

本轮还处理录屏点／专辑调参时的重复装载与动画重建、两个素材库的按需加载／导入／重命名／确认删除／取消当前素材，并将原紧凑态整组参数收进“缩小态独立设置”，页内总开关为“启用缩小态替换”，与展开态入口并列。素材库采用 metadata 优先和按需缩略图／预览；Beta15 历史：Photos 保留 PNG/GIF，静态 JPEG/HEIC/HEIF 转 PNG，Files 仅接收静态 PNG/GIF；beta16 以新导入说明为准。优化目标是避免全库解码和重复动画安装，不代表设备上已证明零卡顿或零闪现。详见 [素材库范围与边界](docs/BETA15-MATERIAL-LIBRARY.md)。

继承的封闭拒绝词表包括 `control`、`view-budget`、`layer-nonfinite`、`layer-nonpositive`、`layer-outside`、`layer-depth`、`layer-budget`；有界 scalar 与可能新增的 bounded container masks 仅经已有异步快照传递。UIControl／protected views、视图与图层预算、深度、几何和 ack／六秒租期保持，不能因空容器、诊断提示或 `acknowledged` 就放宽其他资格。不宣称已修复设备视觉或认证六播放器。范围与验收边界见 [Beta 15 空容器候选](docs/BETA15-EMPTY-CONTAINERS.md)、[Beta 14 历史定位证据](docs/BETA14-SUBTREE-DIAGNOSTICS.md) 及 [构建报告](docs/BUILD-REPORT.md)。

实际 beta 10 包没有 `postinst`（no postinst）；只重启 SpringBoard、旧 MediaRemoteUI 仍驻留，或诊断失写，都可能继续留下 beta 9 文件。beta 15 的包脚本仅在 `configure` 时对固定 **Preferences / MediaRemoteUI / SpringBoard** 各尝试一次 `TERM`；不强杀、不循环、不重启用户空间，也不结束音乐 App。缺工具、进程不存在或信号失败均清晰报告但不令安装失败；发出信号不保证宿主已重启或加载新版。开发 `make install` 的三目标不代替包脚本。

本候选把 **own-cache trusted pin** 与 **foreign sidecar** 身份检查分离；不把外部容器元数据不可达误归为自身缓存 pin 失败，也不因此放宽读桥、根或素材验证。**source/config** 是源配置，**remote adopted** 是读取端实际采纳状态，不能混为一谈。独立 **64-bit notify** 请求／读取／health 心跳各自带独立 timestamp，仅为未经认证诊断提示；不证明进程身份、ack、租期、素材资格或视觉成功。能力诊断独立于 bridge 成败，不能授予显示资格。旧文件必须明确视为 **stale**；心跳新鲜也不使旧快照有效。文件失写不等于新版一定未运行。

此前 beta 9（`15c89c2`）的 schema 2 快照 `1796986506.593999`：`requestStage=open-root`、`requestPersisted=false`、`requestNotified=false`、`read-invalid`、`ackRequired=false`、`hostCount=0`，分析时已约 45 分钟，且非逐播放器采样。它不证明具体 errno、sandbox 根因或六播放器通过；先前“用户配置错误”归因仍撤回。beta 10 的全组件 `O_NOFOLLOW_ANY`（不以最终组件 `O_NOFOLLOW` 替代）和真实 `ENOENT` 才创建的安全边界、schema 3 的封闭阶段类别仍见历史说明。

任意设置事件后严格要求当前请求 ack；仅进程启动且未收到设置事件时允许缺失 ack 的 bootstrap，代次、六秒租期和素材校验仍须通过。素材身份仍是 id／filename／size，**不是媒体字节内容哈希保证**；源码归档 SHA-256 不为媒体等大小替换背书。本候选未做设备安装或注入，不认证汽水／酷狗／QQ／系统音乐／网易云／Spotify 六播放器通过。测试数量仅以最终实际执行报告为准，不沿用 beta 10 数字。

普通 Info 和携带明确正播放状态的通知，只有在已有有效音频样本时，才允许原有同一输出在重验期间延续：最多首次未验证事件后 **0.75 秒**，且不超过旧样本的七秒有效期；后续通知不会续期。这个取舍存在短暂未知媒体窗口，**不保证同播放器音频切换其他媒体时零误覆盖**。负／未知播放状态、播放器变化、锁屏、中断仍立即撤销。

- [Beta 15：plain 空 CALayer 中间容器保守修复候选（未设备验收）](docs/BETA15-EMPTY-CONTAINERS.md)
- [Beta 15：素材库按需加载、导入与管理边界](docs/BETA15-MATERIAL-LIBRARY.md)
- [Beta 14：波形子树拒绝分支定位（历史证据）](docs/BETA14-SUBTREE-DIAGNOSTICS.md)
- [Beta 13：Darwin 打开标志与分层版本证据（历史修复，继续继承）](docs/BETA13-DARWIN-OPEN.md)
- [Beta 12：系统／机型范围、图片素材限制与缓存恢复诊断](docs/BETA12-SUPPORT.md)
- [Beta 11 实时诊断与双宿主升级（历史）](docs/BETA11-LIVE-DIAGNOSTICS.md)
- [Beta 10 桥根目录访问候选与 schema 3（历史；pin 与诊断语义以 Beta 12 为准）](docs/BETA10-ROOT-ACCESS.md)
- [Beta 9 启动 bootstrap、严格 ack 边界与证据更正（历史；根目录访问以 Beta 10 为准）](docs/BETA9-BOOTSTRAP.md)
- [Beta 7 独立展开设置、镜像与兼容边界（历史；启动 ack 规则以 Beta 9／10 为准）](docs/BETA7-EXPANDED.md)
- [Beta 6 连续性、缓存、品牌与验证边界（紧凑逻辑基线）](docs/BETA6-CONTINUITY.md)
- [Beta 5 布局稳定性修复与验证边界（历史）](docs/BETA5-STABILITY.md)
- [Beta 4 样本分析、实现范围与测试边界](docs/BETA4-ANALYSIS.md)
- [已发布的 beta 5](https://github.com/Jsxl-png/IslandCanvas/releases/tag/v0.1.0-beta.5)
- [当前 beta 15 检查范围与历史构建记录](docs/BUILD-REPORT.md)
- [构建工作流](https://github.com/Jsxl-png/IslandCanvas/actions/workflows/build.yml)

构建成功不等于全机型兼容，仍需按设备测试清单验收。

## Beta 20 候选

详见 [beta20 变更和真机检查清单](docs/BETA19-CHANGES.md)。灵动岛视频背景支持共享或独立的缩小态、展开态和副岛图库。高负载视频在导入时生成较小的播放文件；锁屏按配置暂停，熄屏停止，低电量或热状态严重时显示静态帧。录屏点可跟随缩小态专辑播放速度。尚无真机帧率、功耗或温升结论。

## Beta 19 历史记录（[详情](docs/BETA19-CHANGES.md)）

上一版视频背景素材库和温控策略见 [beta19 文档](docs/BETA19-CHANGES.md)。

## Beta 18 历史记录（[详情](docs/BETA18-CHANGES.md)）

关闭播放器时短暂保留已替换右侧波形的隐藏状态，不延长播放。首页六个直达入口均使用自绘图标；展开态专辑、录屏点样式、专辑样式和视频背景各有独立启用开关。展开态专辑支持独立心跳、播放同步、偏移和 0.50–5.00 倍素材缩放。

新增视频背景为用户选择的独立重写，不捆绑 DynamicFX 二进制；单独配置域和素材库，静音循环、透明度、速度、填充/适应及锁屏暂停。它不是既有左右波形素材库的视频模式。非视频库补齐单元格显示时的缩略图缓存绑定，并为损坏缓存安全读取原素材首帧。完整范围和设备验收边界见 [beta20 说明](docs/BETA20-CHANGES.md)。

## Beta 17 历史记录

本候选继承 [beta16 专辑、导入与首页改动](docs/BETA16-CHANGES.md)，并新增缩小态专辑心跳开关／速度共享、跨进程 GIF 同步时钟、录屏关闭／撤销与周期验证恢复路径，以及拒绝脏工作树的源码归档门禁。详细行为、限制和未验证项见 [beta17 变更说明](docs/BETA17-CHANGES.md)。格式与导入边界仍以 beta16 文档及当前系统 ImageIO 能力为准；测试通过、静态检查或源码审阅均不等于设备上的私有宿主行为、无闪烁或视觉成功。当前未构建 DEB、未安装、未发布、未做真机验收。

beta15/beta16 文档和历史版本号保留为历史记录，不改写为 beta17 验收证据。

## 支持范围与显示模式

- **仅支持 iOS 16.0–17.3.1，严格包含边界；iOS 15、17.3.2 及更新系统不支持。** runtime 与 Preferences 均以 iOS 16.0 为最低部署目标，并由包元数据与每个 Mach-O slice 校验。
- **仅支持带原生灵动岛的 iPhone 机型**：iPhone 14 Pro / 14 Pro Max、iPhone 15 / 15 Plus / 15 Pro / 15 Pro Max（按 `uname().machine` 精确闭集判定：`iPhone15,2`、`iPhone15,3`、`iPhone15,4`、`iPhone15,5`、`iPhone16,1`、`iPhone16,2`）；iPad、非灵动岛机型、模拟器、未知／未来机型 fail-closed，不启动这些 tweak runtime，也不提供兼容浮窗。
- 机型与系统版本列入目标范围不等于全机型实测兼容认证；Apple 版本约束与越狱方案仍可能影响安装、注入或具体宿主。私有类／跨进程图层不匹配时保持原生内容，不强行替换。
- 仅 **Rootless／RootHide** 两种包；每种包均构建 **arm64 + arm64e**。必须选择与越狱环境匹配的一种，不能同时安装。
- 未对任何机型／系统／越狱组合宣称真机通过；具体验收矩阵见 [设备测试清单](docs/DEVICE-TESTS.md)。

## 功能

- **独立录屏点与专辑装饰（beta 12）**：独立总开关、录屏／专辑开关与各自素材选择，默认不启用；只接受有界 PNG／GIF，不复用紧凑／展开选择。录屏点支持旋转方向、速度、透明度双脉冲心跳、左右大小与偏移；专辑支持圆形、前后层旋转、左右大小、左偏移及独立封面替换。精确数值输入与动画预览不会自动启用功能。仅在明确录屏／专辑私有宿主匹配时应用；失配、离窗、停用或租期失效撤销自有修改。此实现未做真机视觉验证，不控制录屏启停，不隐藏麦克风／摄像头等其他隐私指示，也不根据播放／暂停状态驱动专辑。原包设备 ID／授权白名单及二进制均未引入。
- [录屏点实现与恢复边界](docs/RECORDING-DECORATIONS.md) · [专辑装饰与独立桥](docs/ALBUM-DECORATIONS.md)
- **六组设置独立**：缩小态、展开态、展开态专辑、录屏点、专辑和视频背景各自控制；导入／选用不会自动启用。三个样式页和视频背景各有独立开关，旧装饰总开关只用于兼容投影，不作为当前操作入口。
- 设置总开关默认关闭；选择素材后手动启用。
- **展开态独立设置**：独立开关、素材与速度／大小／偏移／透明度／裁切／旋转／暂停显示。素材共用库但选择互不联动；删除共用素材会清空引用它的选择项，不改开关或其他参数。
- 展开仅在可确认的原生音乐活动中精确替换波形，私有语义接口、窗口或镜像不满足时保持原生；不向无岛设备提供展开浮窗。
- 播放速度 0.25×–4×、大小、位置偏移、透明度、等比适应／裁切铺满。
- Photos／Files 导入；仅静态图片／GIF，单文件最多 30 MiB（31,457,280 字节；31457280 bytes）。不接受视频，历史视频素材不会加载。紧凑／展开库支持当前系统 ImageIO 可解码的静态图片及 GIF；四库导入支持系统可解码的静态图片和 GIF，保存为 PNG／GIF，详见 beta16 说明。尺寸、帧数与解码预算仍受限，文件小于上限不代表一定可解码。
- 素材目录 `/var/mobile/Library/IslandCanvas`；原子写入和 Darwin 通知实现动态重载。
- 不主动启用音频会话，不改变音乐输出路线。不提供无岛兼容入口；保留的旧浮窗代码不等于支持无岛设备，也未声称删除全部旧实现。
- 媒体解码资源有界；隐藏、停用、离开窗口等生命周期会暂停播放。

## 编译与打包

需要完整 Xcode／iPhoneOS16.5 SDK 和 Theos：Rootless 使用官方 Theos，RootHide 使用 RootHide 的 Theos 分支。不要只改包架构或安装前缀来伪造另一种环境。

```sh
export THEOS=/path/to/theos
sh build-packages.sh rootless
# 在使用 RootHide Theos 的独立目录构建：
THEOS=/path/to/roothide-theos sh build-packages.sh roothide
python3 scripts/check-package.py rootless packages/*iphoneos-arm64.deb
```

GitHub Actions 为两种环境独立安装工具链、编译链接并打包，静态核对每份包的安装路径、PreferenceLoader 入口、资源、两种 CPU slice、iOS 16.0 最低目标及 LC_CODE_SIGNATURE。签名存在性检查不等于在设备上完成签名加载验证。

源码归档绑定 Git 已跟踪文件并含逐文件大小和 SHA-256 清单；须先将候选提交，并保持暂存区、工作树干净且没有未跟踪源文件，否则脚本拒绝归档：

```sh
python3 scripts/source-archive.py ../IslandCanvas-source.zip
```

## 候选发布门槛（不预填执行结果）

仅手动触发 `.github/workflows/publish.yml`（当前分支门禁为 `fix/media-continuity`）：必须引用同仓库 `.github/workflows/build.yml` 在**同一精确 SHA** 上已 `completed / success` 的 push 或手动构建，检出后树干净，两种包均经静态检查。候选 tag 为 `v0.1.0-beta.20`；任何同名 tag 已存在即拒绝，不覆盖、补传或强推。`build.yml` 不监听 tag push，也不自动创建 Release；发布只由上述手动门禁完成。release 精确五资产：

1. `IslandCanvas-0.1.0-beta.20-rootless.deb`
2. `IslandCanvas-0.1.0-beta.20-roothide.deb`
3. `IslandCanvas-0.1.0-beta.20-source.zip`
4. `BUILD-SOURCE.txt`
5. `SHA256SUMS.txt`

源码 ZIP 的 `SOURCE-MANIFEST.json` 记录逐文件哈希；provenance 绑定构建 SHA／run，SHA256SUMS 覆盖两包、源码与 provenance。发布说明指向同一 SHA 的 [beta20 范围文档](docs/BETA19-CHANGES.md) 和 [beta15 历史记录](docs/BETA15-EMPTY-CONTAINERS.md)。这些是工作流门槛，不是已运行构建或已发布的声明。候选只在独立分支冻结；不改 main，不覆盖既有 tag，不删测试或放宽版本／安全契约。最终测试、对象编译、双方案包、提交、同 SHA CI／发布与下载复验结果统一记录外部最终交付报告，不在本文预填总数或成功。设备视觉与六播放器认证不能由静态门槛代替。

## 安装与验证

安装匹配环境的 `.deb`；`configure` 会对上述三固定宿主各尝试一次 TERM。若日志提示无法刷新，使用越狱工具／包管理器提供的正常重载，再检查两个宿主各自的实时版本／时间；不要把 Settings 版本、旧文件或通知提示当作加载成功证明。然后打开 **设置 → 鹏的灵动岛跳舞 → 缩小态独立设置 → 打开素材库**。先导入并选用小型 PNG，再打开「启用缩小态替换」。首次测试使用仅原生显示；匹配失败应保留系统界面，不承诺兼容浮窗回退。展开效果需进入 **展开态独立设置 → 素材库** 单独选用并开启展开开关；播放音乐后长按系统音乐岛检查，不会因为启用小岛而自动启用展开。完整排查和安全模式卸载步骤见 [设备测试清单](docs/DEVICE-TESTS.md)。

[界面预览](preview.html) 是设计示意，**不是真机截图**。

## 原创与参考

本工程独立实现并采用 MIT 许可。调研过 DriftIsland 的右侧附件思路，但未发现明确覆盖其主插件的许可，因此不复制或重新分发其代码，也不把子项目许可证套用到整个仓库。

- 问题研究：<https://github.com/abgg332/driftisland-pub>
- 跨版本宿主参考（并非波形替换）：<https://github.com/Yves000/NextUp3>
- 整岛背景参考：<https://github.com/j4tech236/ShimaStyle>

这些参考项目不是构建依赖，本项目与 Apple 或上述项目无隶属关系。见 [MIT License](LICENSE)。
