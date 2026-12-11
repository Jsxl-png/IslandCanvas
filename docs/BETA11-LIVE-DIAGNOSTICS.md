# Beta 11：实时诊断、双宿主升级与可追溯发布

**0.1.0-beta.11 是未验证的实时诊断与升级候选，不是已证实的 sandbox 根因修复、展开波形修复或六播放器认证。** 本候选准备不包含设备安装、注入或真实进程刷新；shell 回归仅执行隔离 harness 中的 fake-killall。

## 版本与升级身份

- 分支 `beta11-expanded-live-diagnostics`，准备基线 `bd10c1b`。
- Debian `0.1.0~beta11`；显示 `0.1.0-beta.11`；Preferences bundle build `11`；候选 tag `v0.1.0-beta.11`。
- 包标识 `com.jsxl.islandcanvas`、品牌／作者 Pgg、素材目录不变；只提供 Rootless／RootHide 包，勿混装。每种包仍要求 arm64 + arm64e。
- 保留原创 512px 商店图和 29pt Settings 图；紧凑 beta 6 逻辑不借本次诊断修改而扩张。展开独立开关、独立选材且默认关闭。

## 为什么旧记录不能证明新进程状态

实际 beta 10 包**没有 postinst**（no postinst）。只刷新 SpringBoard 时旧 MediaRemoteUI 可能继续驻留；另外，诊断写入受根验证、权限或存储失败影响，即使进程已更新也可能留下 beta 9 文件。包版本、Settings bundle 版本、某次旧文件里的版本分别是不同证据，不可相互代替。

历史 beta 9 基线 `15c89c2` 的 schema 2 快照 `1796986506.593999` 包含 `requestStage=open-root`、`requestPersisted=false`、`requestNotified=false`、`read-invalid`、`ackRequired=false`、`hostCount=0`，分析时约 45 分钟前，非逐播放器采样。它不能证明当前 errno、sandbox 根因或六播放器通过；此前“用户配置错误”归因仍撤回。

## 包 configure 的固定双宿主契约

`layout/DEBIAN/postinst` 是 POSIX sh 控制区脚本，不是 payload 下的普通资源。源共享挂载可能显示 `0644`；两种方案共用的 `before-package` 明确把 staging 控制脚本设为 `0755`，并由最终 `.deb` control archive 检查确认执行权限，不执行安装脚本。只响应第一个参数**恰为 configure**；其他动作和缺参数均直接成功退出。

1. 固定顺序 `MediaRemoteUI`、`SpringBoard`，各尝试一次 `TERM`。先处理展开宿主，避免 SpringBoard teardown 影响它的刷新机会。
2. 无循环、重试、KILL／kill9、音乐 App 结束操作、用户空间重启、设备重启或动态进程目标。`configure` 后面的参数不能改变目标。
3. 清空继承 PATH 的影响，使用固定 Rootless `/var/jb` 与系统目录定位 killall；必要时仅调用固定位置的 RootHide `jbroot /usr/bin/killall`，只接受预期 `.jbroot-*` 隐藏 bootstrap 下的绝对路径。不能保证每个 bootstrap 都有这些工具；缺失时不作不安全 PATH 回退。
4. 工具不存在、宿主未运行或信号失败都写出明确说明并允许安装完成；另一宿主仍会得到一次尝试。成功日志只证明命令返回成功，不保证新进程已经启动、加载当前 dylib、ack 或画面成功。无法刷新时使用正常 bootstrap／包管理器重载动作，之后核对**两个宿主各自**的实时版本／时间。
5. Makefile 的 `INSTALL_TARGET_PROCESSES = SpringBoard MediaRemoteUI` 仅服务开发 `make install`，不能代替 `.deb` configure 控制脚本。

`check-package.py` 解出实际 `.deb` 的 control 区，要求 postinst 为普通文件、可执行且不可组／全局写，校验 configure guard、固定双目标与单次 TERM、安全动作及与审阅源脚本逐字节一致。所有检查使用显式异常，在 `python -O` 下也有效；shell 仅 `sh -n`，不会执行包脚本。

## own-cache pin 与 foreign sidecar 不混为一谈

**own-cache trusted pin** 只用于自身缓存：仅 MRUI 主线程／进程名／bundle gate 内，取 Foundation 本进程 home 与 `URLForDirectory:NSCachesDirectory`（`create:NO`），验证固定容器与 `Library/Caches` 关系。它不是任意 `HOME` 环境变量、调用方路径或 UUID 外形授权。全路径 no-follow、目录／owner 验证后终身保留缓存 FD 和 dev/inode；再次打开必须匹配 pin，不重绑定被替换的缓存。Bridge 从该能力只 `openat` 固定 mirror，**不读取自身 MCM sidecar**。

**foreign sidecar** 仍用于 SpringBoard 发现并发布到目标容器，独立验证 MCM 身份并使用同一验证过的 container FD。该验证没有豁免、降级或更改全局可写权限；own 能力不能用于任意外部容器。Shared 远端读取仍不创建／chmod；请求和诊断写入可显式创建固定 mirror，但 owner、精确 mode、根 device/inode、单链接与 bridge 验证全部保留。

这不是 Darwin sandbox 绕过证明。既有全组件 `O_NOFOLLOW_ANY` 失败关闭边界仍在；最终组件 `O_NOFOLLOW` 不是等价替代，不支持时不能降级普通 open。已有镜像先验证，仅真实 `ENOENT` 才创建；这些设计不保证外部 sidecar 一定可读。准确细分错误必须来自当前实况，不能由历史 `open-root` 猜测。

## 独立诊断通道不授予显示资格

- **64-bit notify** 请求、读取、health、单一宿主 capability 四类诊断状态有各自独立 timestamp；请求／读取只在本轮操作重置或完成时采样，重发不会更改其 timestamp，不得借更新其中一项把另一项的旧状态“续鲜”。位宽与封闭字段仅限制编码，不提供认证。capability 每次至多观察 8 个已有 root，选首个可见 root、否则首个观察 root，14 位来自同一对象而非跨 root OR；只读 getter／几何不修改任何视图或原生 layer。
- notify 仅是**未经认证的提示**：不能证明发布者／进程身份、真实加载版本、publisher ack、租期、代次、素材资格或视觉替换。应检查每个通道的版本、时间、阶段和 freshness，未知版本／无值／旧时间分别保守处理。
- 能力／health 诊断独立于 **bridge** 成败；根或文件不可达时仍可给出有限提示，但不能绕过 bridge 或让显示 fail-open。诊断成功不等于桥读取成功，桥成功不等于找到宿主和波形。
- 旧文件明确标为 **stale**，只保留作历史证据，不因新心跳或新设置版本而获得显示资格；无法更新文件也不能直接推出新版进程未运行。文件与 notify 的时间来源和可达性不同，不应合并成一个“全绿”结果。
- **source/config** 表示源配置；**remote adopted** 才表示远端实际采纳的状态。源已选材／开启，不代表读取端已采纳；必须分别展示，不能用源配置填充远端结果。
- 自身缓存初始化本身失败时进入 **diagnostic-only** 模式：不注册 store 消息链、不请求／读镜像、不写状态文件，也不回到 Shared 源目录。仍可只读扫描宿主和发送 `own-cache-unavailable` 提示；此模式不自动重新 pin，需要重启宿主重新初始化。notify 访问也可能被拒，届时显示无有效提示而不是推断未安装。
- 不把 notify diagnostic word 用作 ack／generation／lease／asset 门控输入；不记录曲名、原始路径、UUID 或原始系统错误文本。

任意设置事件后严格当前请求 ack；仅启动前未收到任何设置事件且 ack 缺失时适用 bootstrap。读桥、代次、六秒租期、素材校验不能省略；存在但不匹配的 ack 始终拒绝。素材身份仍为 id／filename／size，**不是媒体字节哈希**，等大小替换未被本版解决。

## 精确构建与五资产发布

发布仅手动 `workflow_dispatch`。指定 run 必须为本仓库 `.github/workflows/build.yml` 的 completed/success，事件只接受 push／workflow_dispatch，head SHA 必须等于发布工作流 `GITHUB_SHA`。检出后再次核对 HEAD = BUILD_SHA 和干净工作树；只下载该 run 的产物，两个 scheme 各且仅一个 deb，并运行静态包检查。

精确保留五件资产：

1. `IslandCanvas-0.1.0-beta.11-rootless.deb`
2. `IslandCanvas-0.1.0-beta.11-roothide.deb`
3. `IslandCanvas-0.1.0-beta.11-source.zip`
4. `BUILD-SOURCE.txt`
5. `SHA256SUMS.txt`

源码 ZIP 包含 `SOURCE-MANIFEST.json`，逐文件记录源码大小和 SHA-256；BUILD-SOURCE 记录仓库、提交及构建 URL。SHA256SUMS 覆盖两个包、源码 ZIP 与 provenance，发布前校验精确五文件及哈希，不用源码哈希冒充媒体内容哈希。

任何现存同名 tag 都拒绝，包括轻量／附注以及已指向同一 SHA 的 tag；不删除、不复用、不覆盖、不强推。准备文件不等于已构建正式包、提交、推送或创建 release。发布契约不把静态验证包装成设备实测。

## 独立录屏点与专辑装饰

本版同时包含独立重实现的录屏／专辑装饰，不是第三方包的加载器或授权逻辑移植。`com.jsxl.islandcanvas.decorations` 使用独立总开关、功能开关、`recordingSelectedID`／`albumSelectedID`，默认关闭，不覆盖现有紧凑／展开设置和选材。PNG／GIF 导入、读取、解码和预览均有尺寸、帧数及内存预算；未选择有效素材时不取得隐藏原生内容的资格。

录屏只接受明确录屏标识与指定 getter／直接 portal 宿主；专辑仅接受 MediaRemoteUI 的精确 artwork／accessory／secure window 与有限 layer 名称。方向、速度、大小与偏移有数值范围，录屏心跳是透明度双脉冲而非音频驱动。专辑有独立请求／快照及单调 lease，失效撤销；它不复用展开波形的 ack 或显示状态。恢复仅撤销本模块仍拥有的修改，私有 UIKit 生命周期仍需真机验收。未复制第三方二进制、品牌、设备 ID 或白名单，不控制录屏启停，不隐藏其他隐私指示，不声称按播放／暂停旋转。

具体范围见 [录屏实现](RECORDING-DECORATIONS.md) 与 [专辑实现](ALBUM-DECORATIONS.md)。最终验包除既有边界外核对三个独立设置资源逐字节匹配源文件，并在运行时／Preferences 的每个 CPU slice 验证必要类／桥标记；标记存在仍不等于 Hook 在设备上可用。

## 验证范围与后续验收

新增升级回归用复制脚本的隔离 harness，把工具解析段替换为本地 fake-killall；不运行生产路径下的 configure，也不执行真实 killall。覆盖固定目标、configure-only、失败／缺进程／缺工具、无重试及安全静态检查；normal 和 `-O` 都应执行。品牌、plist、YAML 与 bash 语法检查属于本地静态回归，不是 ObjC 运行时、Darwin sandbox／notify IPC 或设备画面验收；最终测试数只认实际执行报告，不挪用历史 beta 10 的 375／14 数字。

汽水／酷狗／QQ／系统音乐／网易云／Spotify **均未在本候选得到逐播放器认证**。真机仍需逐项确认双宿主版本、请求／读取／health 各自新鲜度、桥访问与 ack、代次／租期／素材、宿主匹配及画面。原有最多 0.75 秒未知媒体连续性窗口不保证同播放器音频切视频零误覆盖。

历史说明保持原样：[Beta 10](BETA10-ROOT-ACCESS.md)、[Beta 9](BETA9-BOOTSTRAP.md)、[Beta 6](BETA6-CONTINUITY.md)。
