# Beta 15 — plain 空 CALayer 中间容器保守修复候选

## 身份与证据边界

- 展示版本 `0.1.0-beta.15`；Debian `0.1.0~beta15`；build `15`。
- 候选分支 `beta15-empty-waveform-containers`；tag `v0.1.0-beta.15`；main 不变。
- **未设备验收的定位候选／保守修复候选，不保证视觉修好，不认证六播放器。** 精确 predicate 与诊断格式以最终冻结生产源码和对应回归为准。
- 不预填测试总数、通过结果、提交 SHA、云端构建或发布成功。最终冻结树验证、打包、发布及下载复验结果统一记外部最终交付报告，不继承 beta14 的结果。

## 新现场证据能说明什么

用户新 JSON 将此前 `expanded-waveform-subtree-unverified` 进一步定位为 `layer-nonpositive`，`flags=29`、`depth=1`；own-cache `ready / pin=1`、bridge `acknowledged`、enabled／asset／playback 和几何／能力提示通过。上述数据不是显示资格或视觉成功证明，也不足以还原图层自身绘制、变换、动画及副作用状态，不能保证当前设备容器满足修复 predicate。

新截图确已展开，仍显示原生波形。诊断弹窗可能来自旧采样；必须对齐截图与即时诊断时间，不能据此声称用户未展开、未安装或操作有误。样本不认证 SpringBoard／MediaRemoteUI 的真实进程身份，也不是所有播放器的逐项验证。

## 经确认允许开发的保守修复范围

仅对满足严格公开属性快照契约的 **plain 空 CALayer 中间容器**继续完整遍历子层。此前“可证无自身绘制、无变换/动画/副作用”是保守目标的简写，不是对所有内部绘制机制、无键动画或未来变化的完备证明。新规则不是整个容器子树 skip，不是跳过后代验证，也不是接受所有零尺寸 layer。空叶继承既有特例；不满足精确 predicate 的容器不因此获准。

每个后代仍须通过原有资格检查并消耗原预算；非 plain 子类、有自身绘制、变换、动画或副作用、未知状态、非有限或越界几何、过深／超预算等不能借容器规则绕过。UIControl／protected views、视图与图层遍历预算、深度和几何约束保留。不能由 `flags=29` 直接推断 safe-empty 或生成授权白名单。

继承的封闭拒绝结果包括 `control`／`view-control`、`view-budget`、`layer-nonfinite`、`layer-nonpositive`、`layer-outside`、`layer-depth`、`layer-budget`。BOOL 最终资格仍 fail-closed；有界 scalar 与 bounded container masks 只沿已有异步快照传递，不能授权显示。展开快照 schema 为 `6`（紧凑 schema `4` 不变），新增 `subtreeContainerChecked` 与 `subtreeContainerPassed` 成对传递；各自范围 `0..16383`，passed 必须为 checked 子集。原 `subtreeFlags` 仍为 `0..2047`。

### 本轮生产 predicate 与诊断

- `Shared/ICEmptyContainerPolicy.h` 为实际生产纯 C 策略，`src/ICEmptyContainer.h` 为只读 Objective-C 采集器。
- 非根、有限且非正面积、带子层才考虑例外；原始 bounds 和转换 local 均需有限、非负且至少一维严格零，不修正负值或奇异变换。
- exact `CALayer`（不是子类）、nil delegate／contents、透明背景、零 borderWidth／shadowOpacity、nil shadowPath／mask、无 clipping／filters／backgroundFilters／compositingFilter；两个完整 3D 矩阵严格 identity。
- position／anchor 有限，zPosition／anchorPointZ 零，opacity 一、不 opaque／rasterize／flipped。model 无观察到的有键动画、style／actions 条目、pending display／layout。
- 只对 model 全通过的 candidate 获取一次 presentation；非 nil 时校验绘制效果和精确几何一致，不混用坐标树或递归获取。nil 是明确的 model-only 分支，不是 presentation 已认证。未调用强制 layout／display／flush。
- 14 类按位为：空非叶几何、exact class、delegate、contents、background、border、shadow、mask/clipping、filters/compositing、transforms、planar、render hints、quiescent model、presentation policy（从 `1` 到 `8192`）。类别仅在已判定后置 checked；不适用／未读不能冒充通过。类型不符仅记录 exact-class 失败，不调用自定义 subclass getters。
- 每层重置两个 masks；通过容器不会直接 continue，而会消耗原层预算、检查 depth 并将全部 children 入栈。后代失败不携带祖先 masks；整体成功清样本。

## 用户追加的装饰与素材库修复

本轮同时处理录屏点／专辑素材页加载、导入与素材管理、设置写入合并、同素材动画连续性，以及将原紧凑参数移入“缩小态独立设置”，开关命名“启用缩小态替换”；不新增或合并录屏／专辑背景参数。实现与验证范围另见对应 `BETA15-*` 文档及外部最终报告。不得把代码路径优化写成已实测无卡顿、零闪现。

## 不变的安全与产品契约

- 仅 iOS 16.0–17.3.1（闭区间）；硬件闭集 `iPhone15,2`、`iPhone15,3`、`iPhone15,4`、`iPhone15,5`、`iPhone16,1`、`iPhone16,2`。iOS 15、17.3.2 及以后、iPad、无岛、模拟器与未知机型 fail-closed；不提供兼容浮窗。
- 素材只静态图片／GIF；录屏／专辑只 PNG／GIF；原始单文件最大 30 MiB = 31,457,280 字节（31457280 bytes），既有解码／帧数／内存预算保留。旧视频拒绝加载且不自动删除原文件。
- 紧凑 beta6 布局／播放基线与后续精确安全例外保留，原 baseline 紧凑哈希及精确逆变换不能重置。旧模式仅作 native-only 运行时投影，不改存储。四组设置独立、默认关闭，展开素材独立选择；品牌原图及 29pt 设置图标不变。
- own-cache trusted pin 与 foreign sidecar 身份检查分离；source/config 不等于 remote adopted。成功 pin 不换 inode；延迟恢复仍要求新请求和严格当前 ack。
- 任意设置事件后严格当前请求 ack；仅启动时缺失 ack 的 bootstrap 例外保留；代次、六秒 lease、根与素材校验不能因空容器放宽。媒体身份仍为 id／filename／size，不是媒体字节哈希保证。
- 独立 64-bit notify 请求／读取／health 各自保留 timestamp，只是未经认证诊断提示；能力诊断独立于桥成败，不能证明进程身份、ack、素材或显示资格。旧文件为 stale；新鲜心跳不能使旧文件有效，失写也不能证明新版未运行。
- 历史 beta10 包 no postinst；当前 configure 仅向固定 Preferences／MediaRemoteUI／SpringBoard 各尝试一次 TERM，无 force、重试、音乐 App 或 userspace 重启；日志更新不改变行为。信号成功不是新版加载或视觉验收。
- 不认证汽水／酷狗／QQ／系统音乐／网易云／Spotify；静态、模型、纯 C 或对象编译均不替代 Darwin sandbox、notify IPC、UIKit 遍历与视觉验收。

## 验证与发布门槛

1. 冻结身份与源码后执行完整源码契约、纯 C 及适用编译检查，普通与 `-O` 保持同等断言；不删测试来通过。空容器正例必须验证后代完整遍历，负例覆盖自身绘制、变换、动画、副作用、protected views、UIControl、深度、预算及几何拒绝，结果以最终实际报告为准。
2. 同仓库 `.github/workflows/build.yml` 在同一精确 SHA、同候选分支已 `completed / success`，来源仅 push／workflow_dispatch；Rootless 与 RootHide 均成功并各自产出唯一 DEB。
3. 发布仅手动触发，检出同 SHA 且树干净，逐包运行 `scripts/check-package.py`；CPU slice、最低 OS、资源、版本和 postinst 约束不减弱。
4. 精确五资产：`IslandCanvas-0.1.0-beta.15-rootless.deb`、`IslandCanvas-0.1.0-beta.15-roothide.deb`、`IslandCanvas-0.1.0-beta.15-source.zip`、`BUILD-SOURCE.txt`、`SHA256SUMS.txt`。源码含 `SOURCE-MANIFEST.json`；provenance 绑定 SHA／run，checksum 覆盖两包、源码和 provenance 并复核。
5. 拒绝任何既有 `v0.1.0-beta.15` tag，即使指向同 SHA；不覆盖、不补传、不强推；main 不变。上述是门槛，不是执行成功记录。

## 设备复验（尚未验收）

按 [DEVICE-TESTS.md](DEVICE-TESTS.md) 对齐已展开截图、包／编译版本、请求端／读取端时间、文件 age、拒绝结果和有界容器诊断。先证明实际图层满足冻结 predicate；若不满足，继续原生 fail-closed 并记录具体拒绝，不能承诺此次修复覆盖现场。

分别检查紧凑／展开开关与素材、逐播放器播放／暂停／切歌／锁屏／离窗／停用和恢复；空容器下的坏后代必须拒绝。仅有新鲜心跳、acknowledged、掩码或单次视觉变化不能推及六播放器或全机型。

历史证据保留：[Beta14 诊断](BETA14-SUBTREE-DIAGNOSTICS.md)、[Beta13 Darwin 标志及分层版本](BETA13-DARWIN-OPEN.md)、[Beta12 支持范围](BETA12-SUPPORT.md)、[Beta11 实时诊断](BETA11-LIVE-DIAGNOSTICS.md)。
