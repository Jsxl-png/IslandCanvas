# beta15 装饰连续性修复

## 根因与范围

- 录屏：`ICRReload` 原先每次收到独立配置或素材库通知便清空当前快照、restore 原生、重新读取并解码；slider 的每个保存都走完整替换链。
- 专辑：源通知立即 revoke；每次 configuration 改动 restore 全部效果；两秒 refresh 也逐层 restore/reapply。`layoutSubviews` 原钩子无条件 restore，移除 GIF/rotation，再从首帧/零角度安装。
- 共用 image view：窗口/隐藏/active 回调无条件重装三个动画；旋转/心跳变速从零相位重建。
- 桥：每次读取都落盘 request、fsync、notify；高频相同请求还会触发大 envelope 重写。原 publisher 可把新 configuration/material 配到旧 request 上；只修 presentation、不修这一点，会误把旧 ACK 当作新意愿授权。

改动仅限 `src/ICRecordingDecorations.m`、`src/ICAlbumDecorations.m`、`src/ICDecorationBridge.{m,h}`、`Shared/ICDecorationMedia.{m,h}`，以及本文件和新增测试。未改 `Shared/ICShared.*`、prefs、已有测试、版本/已有文档；未提交、打包、推送或操作设备。

## 实现

### 不可变素材与有界 decode cache

`ICDecorationAsset` 保存 canonical UUID、完整不可变 encoded bytes、完全解码的 frames。复用必须 UUID 相同且 `NSData isEqualToData:` 精确字节相等；同 UUID/size/mtime 但内容换过不会复用。每个 runtime 的 BG serial queue 只有一个 cache entry，失败 decode 也可缓存；不是无界字典或按 UUID 猜测。

录屏 disable/读不到素材不清掉唯一 cache，但必须 restore 系统；再次有资格时仍重新读/校验来源与字节，不能靠 cache 授权。

### 录屏

源事件立即增加 generation，40ms 合并读取，不先清空仍有效展示。后台读取 normalized config、验证素材字节；禁用/换选先通知主线程 restore，同 ID 字节变化在 decode 前 restore。参数-only 使用原 asset/frames 更新 bounds/center/appearance；不停止现有 GIF。decode 完再读 config，generation/config 均吻合才采用。

保留 exact recording identity、foreground、attached、portal 唯一性、原生 setter 观察、reentrant revoke、末次 setter 后校验，以及两秒静默删除/字节变化检查。frames 和 overlay attach 仍先于原生 suppression。已持有透明 image 时不再每次 layout 重写相同 image。

### 专辑与严格 ACK

待确认 request 与 installed request 分开。源事件只 invalidate in-flight generation、产生新 UUID 并 40ms 合并；不能用旧 envelope 采用新 config/material、续新 lease 或提前隐藏新系统图像。新 request 尚未 ACK 时，只能保留**原本已安装的旧快照及其原剩余 lease**，不能解释为新意愿生效。

`ICDecorationReadEnvelopeStatus` 只有在 owner/mode/locked private file/root pin/canonical ID/format/六秒 freshness 全部通过、自己 request 仍匹配而 envelope ACK 是不同 canonical UUID 时，才标记 awaiting。任何 owner/root/lock/格式/过期失败仍 revoke。awaiting 不返回可采用 envelope、不延长 deadline；80ms 快速读取最多 12 次，其后走原两秒兜底。新 strict ACK 真正到达后才能开启新 history；decode/adoption 仍受 verified monotonic deadline、generation、request UUID 和六秒 wall lease 限制。

publisher 比较完整 configuration 和完整 bytes：payload 变化而 request 与 previous 相同则不发布，不给旧 request 新授权，发仅唤醒用途的 `needs-request` 通知。MRUI 申请新 UUID 后才发布。相同 UUID 内容静默变化也走这一链；通知本身从不授权。

### 专辑增量效果和 hooks

两秒 refresh /同 asset 参数改动不再 restore all。geometry、shape、rotation、contents 各自 compare-and-restore；保留原生较新的 model 值，检查关联 snapshot ownership。rotation 仅 rate 改变/动画缺失时重装，GIF 仅 frames 改变/动画缺失时重装；静态 PNG 也不反复写相同 contents。禁用 replacement 只恢复 contents，不无关重置旋转。

普通、仍匹配且 lease 有效的 layout：同一禁用隐式动画事务中，先让原生 layout 读原生 model geometry/shape/contents，再重施所需值；保留 namespaced contents/rotation presentation animation，不把自己的 replacement/radius 反馈成新的原生 baseline。

**没有盲删安全 restore**：package/image/window 等结构性 hooks（包括 layout 内嵌套结构 hook）、失 lease、失身份、ambiguous package、隐藏/非 square/角色变化/树外或扫描预算外 layer、ownership 转移仍 restore。独立弱 registry 加 seen/prune 找回此前拥有但当前不再发现的 layer。必要失资格可显示原生，不能为消闪越权保留。

### 相位与桥 I/O

共用 view 的 contents/rotation/opacity 更新先判断实际变化；相同 frames/动画存在时不重装。变速/换向使用生产 C 的归一化 signed-turn phase helper；专辑也使用该 helper 接续已有相位。只改变旋转参数不碰 GIF。暂停/恢复和变速心跳保留归一化周期位置。

桥 publisher 40ms 合并事件；同 request、fresh 且验证通过的 request 文件复用，避免重复 fsync/notify；250ms 内相同 payload+request 的重复 publish 跳过大 envelope 重写。跳过不更新 publishedAt、不延 lease。原两秒周期发布、六秒上限及 file/owner/root/lock 安全不变。

## 验证与边界

新增 `scripts/test-decoration-continuity.py`：14 个 unittest。

1. **真实生产便携 C**：从源码提取 asset reuse、animation-change、phase、publisher payload ACK、waiting、generation、lease/history helpers，以 `-Wall -Wextra -Werror` 分别编译 O0/O2，再 ctypes 调用。穷举决策与 generation，固定种子随机变速/换向 phase，duplicate publication、过期 tombstone、decode 吃尽预算、六秒边界与回拨。
2. **Objective-C 源码契约**：单独验证上述 helper 接入生产调用点、精确字节身份、BG/serial/generation、request/strict ACK/status、等待不 adoption/续租、参数增量、layout/native-model 与结构安全 restore。源码检查不冒充 UIKit/IPC 动态测试。

实际执行：`python3 scripts/test-decoration-continuity.py` 与 `python3 -O scripts/test-decoration-continuity.py` 均 14/14 PASS；每次两种 C optimization 都运行。

四个修改 `.m` 已做 iPhoneOS16.5 SDK 的 arm64/arm64e targeted strict object compile（8 objects）：ARC/blocks、`-Wall -Wextra -Werror`，仅排除 SDK deprecated/nullability completeness 诊断。证据单独在 `/var/minis/workspace/ic15-decoration-continuity/strict/OBJECTS.json`；不是全量 link/package 证据，不覆盖主代理总证据。运行日志同目录上一级。

旧测试也尝试执行；部分断言仍要求“每通知立即 restore/直接在 runtime decode/所有 layout 都 restore/旧 API 内联实现”，需主代理更新集成；新增 helper 还使旧“整个便携区提取但只调用原函数”的 `-Wunused-function` harness 报错。未修改旧 tests。prefs 并行改动产生的旧源码断言失配不归本补丁动态回归。

未做设备测量，不能据此声称实际帧率、卡顿或闪现已经实机消失；尤其 Core Animation layer time conversion、native package 内部布局、结构 hook 频率及系统主动 flush 的 presentation 行为，必须设备验证。单项 cache 不是跨多个素材无限保存：切去另一素材再切回可能重新 decode；真实失资格也不保证视觉无缝。

## 给主代理/设置保存端的集成建议

prefs 的 slider save coalescing 由其他代理负责，本补丁未碰。source config 不携带变化类型，因此 runtime 只能 BG 读取后分类。建议 settings 端去重相同 patch、短窗口合并 slider 数值、结束拖动及时 flush；toggle/selection 按最新实际 normalized snapshot 发布，禁止用旧 ACK 代表新 enable/material。

剩余桥成本：周期 lease 仍需读取/比较最多 30 MiB 并序列化 envelope，另有 under-target-lock 的最终源 config 校验；这会消耗 BG CPU/I/O，但不能仅凭源码断定是主线程卡顿根因。若设备 profiling 证明这是瓶颈，可后续设计 independently validated immutable contentRevision/digest 与独立小 lease record，再由 strict request、root pin 和 byte digest 联合验证；不可仅 UUID+size/mtime，也不可删最终源校验或延长 lease 掩盖。当前尚未引入新 wire schema。
