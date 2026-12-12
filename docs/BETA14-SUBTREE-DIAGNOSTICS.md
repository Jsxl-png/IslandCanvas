# Beta 14：波形子树拒绝分支定位候选

版本 `0.1.0-beta.14`，Debian `0.1.0~beta14`，build `14`；分支 `beta14-waveform-subtree-diagnostics`。**未设备验收的定位候选，不保证视觉修好，不把 diagnostic 当成已恢复视觉。** 本文记录冻结前范围与实际证据；本地回归及对象编译数量见末尾，后续同 SHA 云端门槛与发布结果另记外部交付报告，不预填成功；设备安装或注入未执行。

## 新现场说明了什么

新提供的现场摘要为 own-cache `ready / pin=1`、桥 `acknowledged`、enabled／asset／playback 均为 `1`，几何与 capability 提示也均为 `1`，但最终拒绝原因仍为 `expanded-waveform-subtree-unverified`。它使本轮重点转为进一步定位波形子树拒绝分支，而不是继续用旧 `cache-open / invalid` 样本概括这个新现场。

- 这些是所提供样本的诊断值，不认证执行映像、进程身份、原始 errno 或所有时刻的状态。
- 前置数值为 1 不代表完整子树通过，更不代表原层已隐藏、替换输出可见或 GIF 已播放。
- 当前没有本轮逐播放器、逐机型视觉通过证据。汽水／酷狗／QQ／系统音乐／网易云／Spotify 均仍待分别验收。
- beta12 的旧缓存失败、beta13 的 Darwin 打开标志修复及分层版本证据仍保留在历史文档；不把旧现场改写为新失败原因，也不由新缓存 ready 反推旧根因已经认证。

## 本轮已实现的诊断分类

生产检查 `ICXOnlyWaveformSubtree` 保留原来的 fail-closed 条件，并把原聚合拒绝细分为以下有限结果，随已有异步文件快照写出：

| 拒绝后缀 | 对应拒绝分支 |
|---|---|
| `view-control` | 波形视图子树出现控件 |
| `view-budget` | 视图遍历预算耗尽 |
| `layer-nonfinite` | 图层转换矩形非有限 |
| `layer-nonpositive` | 图层尺寸非正 |
| `layer-outside` | 图层超出既有允许范围 |
| `layer-depth` | 有子节点时触及既有深度上限 |
| `layer-budget` | 图层遍历预算耗尽 |

schema 5 的 `subtreeResult` 使用封闭词表 `not-sampled / pass / view-control / view-budget / layer-nonfinite / layer-nonpositive / layer-outside / layer-depth / layer-budget`；当前写入快照的成功路径清空样本并报告 `not-sampled`，`pass` 只在单次遍历的临时结果中使用。另有 timestamp、view/layer 数、depth 和 flags scalar；数量上限分别为 views 64、layers 96、depth 8、flags 2047；timestamp 要求有限、正值且不超过 `UINT32_MAX`。Bridge 与 Preferences 只保留该封闭词表及通过相同纯 C validator 的数字，不透传任意错误文案、路径、对象身份、坐标或媒体内容。

采样仅描述本次子树验证拒绝，不能证明设备现场实际命中了哪一项。若本次 refresh 选出可接受宿主，会清除旁系候选拒绝样本；若没有选中宿主且有多个候选被拒，快照最多保留本次遍历最后一次拒绝，且不附带宿主身份，因此不能据此指认具体 owner。采样时间记录实际尝试时刻，但从状态内容去重比较中排除，避免稳定拒绝状态绕过原 30 秒 unchanged 抑制。任何诊断 packet 都不作为授权、ack、lease 或显示资格。BOOL 门槛、可见性／几何、控件保护、遍历和深度预算及受保护子树判断保持不变；保留原有空叶特例与读取短路，不通过跳过未知可见图层、扩大范围、隐藏 remote canvas 或绕过保护控件来制造“修好”。布局与刷新异常路径均清空未完成样本，避免前次宿主的拒绝原因污染异常快照。

## 继承且不改变的契约

- 仅 iOS **16.0–17.3.1** 闭区间，六个原生岛 machine：`iPhone15,2`、`iPhone15,3`、`iPhone15,4`、`iPhone15,5`、`iPhone16,1`、`iPhone16,2`。无岛、iPad、模拟器、未知／未来机型及范围外系统 fail-closed，不提供兼容浮窗。仅 Rootless／RootHide，不能混装。
- 静态图片／GIF；录屏点与专辑仅独立 PNG／GIF。每原始文件最多 **30 MiB = 31,457,280 字节 = 31457280 bytes**，尺寸／帧数／解码预算不变。旧视频拒绝加载，不自动删除原文件。
- 紧凑、展开、录屏点、专辑四组设置各自选材和启用；录屏点／专辑另受独立装饰总开关约束。不修改默认关闭，不用一个选择覆盖另外三组。
- 启动期且未发生设置事件才允许 missing-ack bootstrap；任意设置事件后严格要求当前请求 ack，六秒 lease、代次、素材与根校验不变。延迟 own-cache 恢复须锁存严格 ack；成功 pin 后不换 inode。
- own-cache trusted pin 不等于 foreign sidecar 身份；source/config 不等于 remote adopted。媒体身份仍是 id／filename／size，不宣称媒体字节哈希认证。
- 独立 64-bit notify 的 request/read/health 与 own-init 时间各按原含义解释；都是未经认证提示，不能作为 ack、lease 或显示授权。stale 文件不代表当前进程，新鲜心跳也不能替旧文件背书；失写不能反推新版必未运行。
- postinst 仅 configure，对固定 **Preferences / MediaRemoteUI / SpringBoard** 各一次 TERM 尝试；只有日志 beta 数字 13→14，不改变执行行为。不循环、不强杀、不结束音乐 App、不重启用户空间；失败报告但安装继续。信号成功不等于已加载新版或视觉成功。

## 后续现场验收顺序（本轮未执行）

1. 用匹配 bootstrap 的正常重载方式，再打开设置；分开核对 compiled reporter、可能缓存的 Bundle metadata、直接磁盘 metadata、文件版本与 freshness。任何一层都不认证另一个宿主已加载新映像。
2. 在一台受支持设备、一个明确播放器上开启独立展开设置，立即复制完整诊断，同时记录 OS build、machine、包方案／版本、素材字节、设置、时间／文件 age 和视觉结果。
3. 先核 own-init ready／pin、新请求持久化／通知、读桥 current ack 与 lease，再看 enabled／asset／playback、宿主语义／几何和子树拒绝。前置不通过时不要把后续未检测当作故障。
4. 若新分支仍拒绝，保留原 reason 与实际有界上下文，不改 gate；通过可重复用例再判定是控件、预算、非有限／非正尺寸、越界还是深度问题。若仍只见旧聚合原因，先核样本版本与新鲜度，不臆测某个具体分支。
5. 唯一小波形以外的封面、按钮、remote canvas、其他活动与隐私指示不得被隐藏；拒绝、失资格、停用、离窗及过期必须恢复原层。最终 visible／hidden／播放效果需现场观察，不能由新诊断或模型代替。

## 精确发布范围与证据

候选 tag `v0.1.0-beta.14`。手动发布仍必须绑定同仓库 `.github/workflows/build.yml` 的同一精确 SHA、已 completed/success 的 push 或 workflow_dispatch run，检出精确提交并要求工作树干净。两种包先做版本／结构静态检查，再准备恰五资产：

- `IslandCanvas-0.1.0-beta.14-rootless.deb`
- `IslandCanvas-0.1.0-beta.14-roothide.deb`
- `IslandCanvas-0.1.0-beta.14-source.zip`
- `BUILD-SOURCE.txt`
- `SHA256SUMS.txt`

源码 `SOURCE-MANIFEST.json` 记录逐文件 SHA-256；BUILD-SOURCE 记录精确构建提交与 run；SHA256SUMS 覆盖两包、源码与 provenance，并在发布前复验。任何同名 tag 已存在即拒绝，即使已指向同一提交；不覆盖、不补传、不 force tag、不强推候选分支。发布说明的当前范围链接必须指向同一构建 SHA 的本文，不把 beta13 文档冒作 beta14 源证据。

本地验证：完整 `scripts/test-*.py` 普通与 `-O` 各 **590 项**通过、输入哈希稳定；真实纯 C codec 另在 `-O0/-O2` 编译运行。14 个生产源文件的 arm64/arm64e 严格对象编译 **28/28** 通过、源码／头文件哈希稳定。主实现变更后必须重新冻结源码并重跑全套门槛。这些证据不代表 UIKit、Foundation、Darwin sandbox、notify IPC、双方案完整链接／打包或设备视觉通过。曾尝试本地 Rootless Theos 打包，但所用 Theos clang 本身在 `--version` 即因 `std::system_error` abort，单线程重试亦相同，未生成 DEB；两方案安装包仍待可用 CI 工具链复验。未执行设备安装／注入／视觉验收；后续仅在独立分支提交并按同 SHA 门槛构建／发布，不改 main。任何后续实现变更都须重跑全套测试，不弱化拒绝契约。本文不预报云端成功，最终事实以外部交付报告及其限制为准。

继承细节见 [BETA13-DARWIN-OPEN.md](BETA13-DARWIN-OPEN.md)、[BETA12-SUPPORT.md](BETA12-SUPPORT.md)；冻结前本地结果见 [BUILD-REPORT.md](BUILD-REPORT.md)，设备仍按 [DEVICE-TESTS.md](DEVICE-TESTS.md) 分别验收。后续云端及发布不得省略同 SHA 验证，不改 main、不执行设备操作。
