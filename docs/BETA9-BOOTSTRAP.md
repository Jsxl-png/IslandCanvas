# Beta 9：展开态启动 bootstrap 与严格 ack 边界

版本：显示／标签 `0.1.0-beta.9`，Debian `0.1.0~beta9`，Preferences `CFBundleVersion=9`。这是 **device-untested 预发布版**，不是“展开已完全修复”或真机运行成功报告。Beta 7 文档中的“启动也必须 ack”规则仅作历史记录，以本页为准。

## Beta 8 设备证据与诊断更正

已取得的设备材料表明：源配置已启用展开，所选 GIF 存在；镜像 manifest 有效且配置／素材一致，但没有 `requestID`，镜像目录也没有 `bridge-request.plist`。Beta 8 运行时要求本轮请求 ack，因此即使镜像一致，仍被严格 ack 门槛拒绝。

**撤回此前“用户未正确启用展开／未选素材”的配置错误诊断。** 这些材料只定位到缺失请求／ack 与运行时拒绝之间的关系，并未确定请求文件为何缺失，不能推导为“iOS 16.3 一律没有 ack”，也不能据此证明 waveform 接入已成功。

## Beta 9 门控契约

| 读取结果 | 尚未收到设置事件的启动阶段 | 收到设置事件后（本进程余下生命周期） |
| --- | --- | --- |
| 有效镜像，ack 缺失 | 可作为 bootstrap 输入 | 拒绝，等待当前请求 ack |
| 有效镜像，ack 等于当前请求 | 可接受 | 可接受 |
| ack 存在但不匹配当前请求或格式非法 | 始终拒绝 | 始终拒绝 |
| 读取无效、旧代次、租期失效 | 始终拒绝 | 始终拒绝 |

- 例外只针对**缺失 ack**，不放宽镜像读取、配置／素材一致性、最终锁内快照、当前读取代次或最长六秒 lease 校验。过期或未来时间戳不授权显示，旧读和旧请求也不能重新授权。
- 任意设置事件（包括仅紧凑设置变化）先撤销资格、更新当前请求，并把 `bridgeAckRequired` 永久置为真；同 revision 的新 ack 可以确认，但 revision／通知／租期本身不能代替 ack。请求写入或通知失败不会退回 bootstrap。
- “永久”指这个 MediaRemoteUI 进程的剩余生命周期，并非设备永久状态；进程重新启动会重新进入启动阶段。Bootstrap 不等于一次读取后即锁严，也不自动开启展开或选择素材。
- 接受镜像仅代表桥输入资格成立。实际输出仍须独立开关、选材、未锁屏、新鲜音频、经类型检查的音乐活动／展开／屏上语义、唯一安全波形分支、可见 window／几何及素材首帧 ready 等原有门槛通过。

## Schema 2 脱敏诊断

展开诊断的 `diagnosticSchema` 升为 `2`；传输 manifest／request 的 `schema` 仍为 `1`，不是传输格式升级。

- `bridgeReadState`：`not-read`、`read-invalid`、`ack-missing`、`ack-mismatch`、`acknowledged`、`bootstrap`，区分最近的读取／ack 判断。
- `requestStage`：固定阶段 `gate`、`thread`、`process`、`invalid-id`、`open-root`、`lock`、`clock`、`write`、`notify`、`success`；运行时另有 `not-attempted`／`pending`／`no-status` 状态。阶段描述拒绝或完成位置，不把路径、errno 或任意错误文本插入诊断。
- `requestPersisted`：请求原子写入成功；`requestNotified`：请求已持久化且 Darwin 通知发送成功。`notify` 阶段可以是前者真、后者假。两者都真也不证明发布者收到通知、返回 ack 或已经显示波形。
- `bridgeAckRequired`：设置事件后的严格 ack 锁存状态；`bridgeAwaitingAck`：当前是否仍等待桥输入资格解除。启动 bootstrap 可能让后者为假，而严格锁存仍为假；这不是绕过设置事件后的门控。

诊断只输出固定词汇、布尔值和既有有界状态，不加入文件路径、容器／素材／请求 UUID 或曲名、艺人、专辑等歌曲元数据。通过独立展开设置页查看／复制诊断；紧凑状态页仍诊断 SpringBoard，不代表展开状态。

## 不变项与明确未解决事项

- 不改变其他匹配、隐私、源验证、租期策略；展开与紧凑设置仍独立，展开默认关闭。紧凑 `src/Tweak.m` 维持 beta 6 运行行为，仅更新诊断版本；29pt 设置图标与原 512px 软件源图案不变。
- **素材身份是 `id`／`filename`／`size`，不是媒体字节内容哈希保证。** 保留有界读取、复制及快照校验，不声称能识别所有同 ID、同文件名、等大小的内容替换；等大小替换问题留待后续处理。发布源码／包的 SHA-256 清单与媒体身份校验不是同一机制。
- 未确定缺失请求文件的根因，未保证修复持续的请求／镜像写入失败；严格阶段遇到这类失败仍会保持原生内容。
- 未确认 beta 9 真机运行、iOS 16.3 私有 getter／实际波形分支或沙盒／IPC 行为；没有六播放器全兼容结论，也不承诺 beta 6 闪现已经修复。
- 原有 `min(首次未验证事件 + 0.75 秒, 旧样本开始 + 7 秒)` 连续性边界不变，后续事件不续期。仍存在短暂未知媒体窗口，不保证同播放器音频切视频时零误覆盖。

## 验证与发布要求

静态校验可运行 `python3 scripts/test-branding.py` 及其 `-O` 版本，并解析 plist／YAML、执行 `git diff --check`。桥／运行时的源码契约、状态模型和本地可执行读取器测试不等于执行 Objective-C／UIKit，更不能代替真机检查；具体测试结果以本次交付报告为准。

`publish.yml` 只接受本仓库 `build.yml` 的 `push`／`workflow_dispatch` 构建事件，且须已完成成功、`head_sha` 与当前发布提交完全相同；拒绝可能检出 merge commit 的 PR 构建，每种环境须恰有一个包且通过静态包检查。同名 beta 9 tag 已存在时终止，不以 `--target` 假定旧标签会被重绑定。发布前检出并确认同一干净提交，以 `source-archive.py` 生成该提交的源码 ZIP 和逐文件 `SOURCE-MANIFEST.json`，同时附 `BUILD-SOURCE.txt` 与覆盖包／源码 ZIP／来源记录的 `SHA256SUMS.txt`。新文档须随精确构建提交纳入版本控制才会进入仅收录 tracked 文件的源码归档。

拟发布标签为 `v0.1.0-beta.9`，仅 Rootless／RootHide 双环境包，标记 prerelease。包和源码的可追溯性、编译／签名存在性检查都不是设备加载、波形成功或兼容性认证；按实际设备记录继续验收。
