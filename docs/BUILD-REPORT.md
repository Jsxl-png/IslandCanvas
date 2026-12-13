## Beta 15 当前候选 — plain 空 CALayer 中间容器保守修复

版本 `0.1.0-beta.15`，Debian `0.1.0~beta15`，build `15`，分支 `beta15-empty-waveform-containers`，候选 tag `v0.1.0-beta.15`。未设备验收，不保证视觉修好；不是六播放器认证。

用户新 JSON 把 `expanded-waveform-subtree-unverified` 进一步定位为 `layer-nonpositive`、`flags=29`、`depth=1`。新截图确已展开而仍显示原生波形；弹窗可能是旧采样，不能据此声称用户未展开或未安装。flags 不足以证明真实图层满足空容器 predicate，也不是放宽资格的凭证。

已确认允许开发保守修复：仅对可证无自身绘制、无变换/动画/副作用的 plain 空 CALayer 中间容器，继续完整遍历子层；此语句仅指公开属性快照契约，不是对全部无键动画、内部渲染或未来状态的保证。不是整个 skip，不放过任何后代验证。实际展开快照 schema 为 6，新增 14-bit 成对 checked/passed container masks（passed 必须是 checked 子集），原 subtreeFlags 上限 2047 不变。UIControl／protected views、预算、深度、几何、当前请求 ack、六秒 lease、根及素材校验全部保留；诊断仍不能授权显示。

用户追加范围包括录屏点／专辑素材库加载与导入、重命名／确认删除／取消当前素材、偏好写入合并及同素材动画连续性。原紧凑参数整组移入“缩小态独立设置”，开关为“启用缩小态替换”，旧 key／数值／素材保持，录屏与专辑布局键不重解释为背景缩放。代码路径优化不等于设备无卡顿或无闪现。

当前 beta15 未提交工作树：全部 32 个 `scripts/test-*.py` 在普通 Python 与 `python3 -O` 下各 **686 项通过**，无跳过；实际分批执行，汇总输入 SHA-256 见外部候选证据。测试含独立模型、源码契约及实际便携 C helper／文件读取执行，不等于 UIKit、ImageIO、Foundation、Photos provider、CFPreferences、Darwin sandbox 或 notify IPC 动态验收。14 个生产源文件 × arm64／arm64e，以 iPhoneOS16.5 SDK、iOS 16.0 deployment、ARC／blocks、`-Wall -Wextra -Werror` 严格对象编译 **28/28** 通过，输入及对象 hash 已复核稳定。只证明对象编译，不是全量链接、签名、DEB 包或真机视觉证明。

本节记录候选冻结前状态：当时未提交、未推送、未触发云端构建或发布；main 不变。不预填后续提交、云端构建或发布成功；实际同 SHA CI、Rootless／RootHide 包及下载复验以外部交付报告为准。真机安装、注入、素材 provider 实测、卡顿／闪现和六播放器均待设备验收。所有静态门槛不替代真实设备结果。

范围与逐项验收见 [BETA15-EMPTY-CONTAINERS.md](BETA15-EMPTY-CONTAINERS.md)、[BETA15-MATERIAL-LIBRARY.md](BETA15-MATERIAL-LIBRARY.md) 及 [DEVICE-TESTS.md](DEVICE-TESTS.md)。以下 beta14 及更早章节逐字保留为当时历史记录，不作 beta15 结果背书。

---

## Beta 14 当前候选 — 波形子树拒绝分支定位

版本 `0.1.0-beta.14`，分支 `beta14-waveform-subtree-diagnostics`；未设备验收，不保证视觉修好。新提供的样本摘要为 own-cache ready/pin=1、桥 acknowledged、enabled/asset/playback=1、几何与能力提示=1，仍拒绝 `expanded-waveform-subtree-unverified`。当前实现已把该聚合拒绝细分，并用封闭结果名及有界 scalar 上下文沿已有异步快照传递；细节以本节冻结验证的生产源码为准，诊断不构成视觉恢复声明，也不能证明设备命中了特定拒绝分支。

完整 `scripts/test-*.py` 普通与 `-O` 回归各 **590 项**通过，无 skip，输入 hash 稳定；包含独立模型、源码契约及真实纯 C codec `-O0/-O2` 执行，不等于运行 UIKit、Foundation、MediaRemote、Darwin sandbox 或 notify IPC。

14 个生产源文件 × arm64/arm64e，以 `-target ...-apple-ios16.0`、ARC、`-Wall -Wextra -Werror` 严格对象编译 **28/28** 通过，源码／头文件哈希稳定；这是对象编译，不是完整链接、签名或安装包证明。

一次独立只读审查发现并促成三项收尾：布局原始调用失败及 finally 清理异常现在都作废子树样本；成功选中宿主时丢弃旁系拒绝样本；样本实际时间戳不再参与 unchanged 内容比较，以保留 30 秒稳定状态抑制。运行时测试同步锁定各拒绝 guard→result 映射、预算／空叶／越界 flags、异常清理和去重顺序。测试仍是源码契约／抽象模型，不是 UIKit 遍历行为执行；无宿主 ID 时多候选全拒绝只能表示该次遍历最后一次拒绝，不可定位 owner。

另尝试本地 Rootless Theos 打包，但该环境内 Theos 自带 arm64 `clang` 连 `--version` 都以 `std::system_error` abort；单线程重试亦同，未产出 DEB。该本地工具链故障不等同于源码编译失败；双方案包仍待可用的 CI 工具链验证。本节记录冻结前证据，不预填后续提交、云端构建或发布成功；实际同 SHA CI／发布及下载复验状态另记外部交付报告。设备安装／注入或视觉验收未执行，main 不改。

本节只增补当前候选；以下 beta13、beta12及 beta1 的原有记录均保留为其各自时期的历史证据，不作批量替换或当前版本背书。

---

## Beta 13 当前候选 — Darwin 标志与版本诊断

分支 `beta13-waveform-cache-version`。三处全路径打开移除 Darwin 明确拒绝的冲突 O_NOFOLLOW，保留 ANY 与身份校验；报告 schema2 分开编译版本、缓存/磁盘 metadata 与文件新鲜度。安装仅 configure 对 Preferences / MediaRemoteUI / SpringBoard 各一次 TERM 尝试。

本章节不预填测试数量、不预报云端成功、不把 semantic shim/对象编译当设备运行。最终冻结树测试、双架构对象、构建及下载复验以交付时外部 BUILD-REPORT 为准。当前没有真机视觉/六播放器验收。详见 [BETA13-DARWIN-OPEN.md](BETA13-DARWIN-OPEN.md)。下方 beta12 内容是当时冻结前历史记录，不是当前发布状态。

---

## Beta 12 当前候选 — 本地验收

2026-12-12，分支 `beta12-own-cache-bootstrap`，尚未发布、尚无本轮云端包或设备加载/视觉证据。此章节独立于下方 beta 1 历史记录。

- 系统闭区间 iOS 16.0–17.3.1；仅 iPhone 14 Pro/Pro Max、15/Plus/Pro/Pro Max 六型号。包依赖上下界、入口精确系统/硬件 gate 与每个 Mach-O 的 16.0 部署下界分别校验。
- 仅静态图片/GIF，30 MiB = 31,457,280 字节；库、导入、展开桥、录屏、专辑接收和 decoder 使用同一原始容量上限。旧视频拒绝加载且不自动删除。PNG/GIF 装饰仍保留尺寸、帧数、累计解码预算。
- 旧紧凑模式仅作运行时 `mode=1` 投影，不写回用户配置，不提供兼容浮窗；未变紧凑逻辑仍以原哈希约束，精确逆转本轮版本、启动 gate 和模式投影后复核，而非刷新整文件哈希。
- 展开首次 own-cache pin 前仅对闭集瞬态 syscall 失败按 1/2/4/8/16/30 秒退避（总计最多7次）；这是运行时调度预算，不是 Shared API 自身强制预算。成功 pin 不换 inode；延迟恢复先锁存严格 ack，再建立新请求和代次。初始化诊断不授权显示。
- 完整 `scripts/test-*.py` 普通/`-O` 各 **547 项**通过，无 skip，测试输入 hash 稳定。包括真实纯 C helper `-O0/-O2` 执行、文件描述符夹具、独立模型与源码契约；不等于执行了 UIKit、ImageIO、Foundation、Darwin sandbox 或 notify IPC。
- 14 生产源文件 × arm64/arm64e，以 `-target ...-apple-ios16.0`、ARC、`-Wall -Wextra -Werror` 严格对象编译 **28/28**通过，输入 hash 稳定。这里只是对象编译，尚不能当完整链接/签名/打包证明。
- 真机矩阵全部待验；不称缓存首次失败具体根因已证实、展开波形视觉已修好或六播放器全兼容。正式构建/发布记录和下载校验只在实际完成后另行记录。

本轮完整范围见 [BETA12-SUPPORT.md](BETA12-SUPPORT.md)，设备步骤见 [DEVICE-TESTS.md](DEVICE-TESTS.md)。

---

# IslandCanvas 0.1.0 beta 1 — 历史构建证据（非 beta12 支持范围）

Date: 2026-12-10. **No device installation, injection or runtime validation was performed.**

## Source and CI

- Build source commit: `011d60a757a2` (full SHA can be inspected from the run below).
- Successful build: <https://github.com/Jsxl-png/IslandCanvas/actions/runs/48500469845>
- Successful publication: <https://github.com/Jsxl-png/IslandCanvas/actions/runs/48501256206>
- Public prerelease: <https://github.com/Jsxl-png/IslandCanvas/releases/tag/v0.1.0-beta.1>
- Both `Build rootless package` and `Build roothide package`: install toolchain, compile/link, package, static validation and artifact upload all succeeded.

## Package verification

Both release `.deb` files were downloaded again. File sizes and SHA-256 matched GitHub Release asset metadata. The checked-in `scripts/check-package.py` was also run locally on both downloaded files.

| Package | Bytes | SHA-256 |
|---|---:|---|
| `IslandCanvas-0.1.0-beta.1-rootless.deb` | 118528 | `718e710b7c4574a118806a45735291e70d319aa8bd25695f2bce563a79f90d66` |
| `IslandCanvas-0.1.0-beta.1-roothide.deb` | 118516 | `b6037e887c6398cf4170622b51d9ec33a95cae33e15347d3a25f49c70b8c6090` |

Confirmed:

- Rootless package architecture `iphoneos-arm64`, payload under `/var/jb/Library`.
- RootHide package architecture `iphoneos-arm64e`, payload relative to `Library`.
- Runtime dylib and Preferences executable each contain arm64 and arm64e Mach-O slices.
- Every slice has iOS 15.0 minimum target and a nonempty `LC_CODE_SIGNATURE` data range.
- Runtime injection filter, Settings bundle, root preference specifiers and PreferenceLoader entry are present and nonempty.
- Preferences executable name/principal class and loader bundle name match.
- These are static checks. Signature presence does not certify successful loading by a specific device/bootstrap.

## Source verification

The complete build source is public in the repository and the release tag. A separately generated source ZIP was re-opened and checked against its per-file SHA-256 manifest (25 tracked files).

- Filename: `IslandCanvas-0.1.0-beta.1-source.zip`
- SHA-256: `530b60b3d084a1cb5c36772d2e0970283881c35c291f5be32959de87b03ffd57`
- The ZIP corresponds to the build commit, before this evidence report was added. GitHub's automatically generated Source code archives have different ZIP metadata/hashes.

## Important corrections completed before building

- Completed the previously missing `ICMediaView` implementation and confirmed import/rename/delete and media-view symbols, not merely successful object generation.
- Completed bounded GIF decoding and muted video looping, transactional asset imports and Photos/Files URL lifetime handling.
- Restored native attachments on ambiguity, disable, lock, removal or failed decoding; added original-IMP recursion protection and conservative host discovery.
- Wired the pause-display preference and corrected SpringBoard's nonforeground application state so it does not unconditionally pause system-overlay playback.
- Corrected framework linkage, package-prefix handling, scheme-specific tooling and the GitHub `runner` context scope.

## Remaining acceptance work

All device tests in [DEVICE-TESTS.md](DEVICE-TESTS.md) remain unverified. iOS/iPadOS 15.0–17.0 is a target, not an all-device guarantee. Native music-island attachment recognition may fail closed; automatic mode then uses the custom compatibility display. Hidden temporary asset directories can remain after abrupt process termination; no whole-library disk quota or crash-recovery sweeper is included in beta 1.
