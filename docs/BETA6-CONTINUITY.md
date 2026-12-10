# Beta 6 — 播放连续性、原生缓存与品牌

> 状态：源码实验版设计与验收要求。构建／发布结果以随包构建报告和 GitHub Actions 为准；本文件不代表 beta 6 真机通过。

## 起因与证据

beta 5 用户在 iPhone 14 Pro／iOS 16.3／RootHide 上反馈：“切歌会闪右侧波形，正常听歌右侧波形偶尔闪”。schema 3 快照中播放门槛通过、`reason=native-loading`、原层隐藏／持有为 0／0，上次退出原因为 `playback-unverified`。这是累计诊断和单次状态，不是逐帧视频；225 次退出等计数不能当作可见闪现次数。

在固定基线 `566325dbe5e8ba17e6e094ca21097add5d25b3e5` 中，三类 MediaRemote 通知均走撤销资格→重新查询→立即刷新，即使普通信息更新也可能卸载并重新加载素材。这是可以引起退出／重载的源码路径，但未证明它是本机每次闪现的唯一原因。beta 6 不放大素材硬盖、不增加黑罩、不扩大原层隐藏范围。

## 有意改变的资格政策

- 普通 Info、以及明确数值为有限正数且已有完整合格音频样本的 Playing 通知，进入同一重验周期；未知／缺字段／字符串／负值不算 positive。
- 首个未验证通知捕获原有已显示输出的 owner、parent、window、asset、mode。续用只限该输出；不能给新 native owner、闲置缓存或新浮窗授权。
- 截止时间固定为 `min(首次事件时刻 + 0.75 秒, 原样本时刻 + 7 秒)`；后续 Info／positive Playing 交替也不续期。timer 有代次 token；授权和提交入口也检查截止。
- **这不是与 beta 5 相同的即时 fail-closed。** 信息更新可能意味着同播放器音频变视频；重验未知时旧展示短暂延续，因此不能保证零视频误覆盖。截止是主队列的逻辑期限，不是 iOS 忙碌时的硬实时调度保证。
- 负／未知 Playing、播放器变更、锁定、音频中断／路线变化立即撤销并恢复原层。`showWhenPaused` 仅允许新鲜完整验证的暂停音频，不能软化负／未知通知。
- 当前 epoch／revision 的视频、空或无效 info，或不允许的暂停回调一到即撤销，不等另一半。旧 probe 的正负结果均不得影响新会话。

## 两个异步查询的一致性

hard epoch 隔离播放器／锁屏／中断，metadata revision 隔离软事件。软事件不反复取消当前 probe；完整 pair 若已过时则不提交，也不刷新样本时间，并合并一次限频重查。强制请求遇在途 probe 保存 pending；完成／超时后消费。请求启动至少间隔约 0.25 秒，非每条通知重新推迟的尾缘 debounce。

样本新鲜度从请求开始时算，不从慢回调完成时算。3 秒 probe timeout 与 0.75 秒显示期限分离。持续高频事件令所有 pair 都过时时，恢复系统是设计退化，不能忽略 revision 来保住显示。两个 MR API 仍不是原子快照；无法排除系统缓存／通知延迟。

## 十秒原生资源缓存

restore 先关闭内容、暂停、隐藏、脱离视图并精确恢复所有原层，清空 records；缓存只保留同素材 decoder。正常主队列生命周期 active／warm 原生 decoder 共享一个槽位；换 owner 在加载前驱逐旧缓存，不在 owner 之间转移 media。浮窗是独立显示模式，不是原生缓存条目。

- TTL 从首次 suspend 算十秒，重复 restore／heartbeat 不续期。
- 同 owner／弱 host／原 container／window／asset 合法复用后消费缓存并废弃旧 timer；缓存 hit 不提供任何播放资格。
- host／container／window 失效、TTL、锁定、禁用、透明、强制浮窗、素材失效及内存警告按策略清理。内存警告清闲置缓存，不强行终止正常合法的 active 输出。
- 被保留的 ready 回调必须仍属于当前 media、活跃且附着可见；旧解码 ticket／generation、旧 TTL 不能复活或误清新媒体。
- 观察 leaf 销毁但 compact 祖先仍存活时，state 析构捕获 media 和 records，在同一个主队列清理中先停输出／decoder、detach，再恢复原层；不捕获正在析构的 self，不进入缓存。离主线程析构到主队列执行之间仍可能有实际调度延迟，不宣称即时资源硬上限或总内存字节上限。

## 品牌与升级

展示名称：**鹏的灵动岛跳舞**；Author／Maintainer：**Pgg**。包标识 `com.jsxl.islandcanvas`、Preferences bundle、内部可执行名和 `/var/mobile/Library/IslandCanvas` 不变，覆盖升级不迁移或删除素材。

`branding/icon.svg` 是原创可编辑源；`render-icon.py` 以 2048 渲染再 Lanczos 缩至 512 RGB 不透明 PNG。`branding/icon.png`、Preferences 资源和 PreferenceLoader 入口使用逐字节相同 PNG。control 的 `Icon` 指向 beta 6 tag 下同一文件；tag 发布后可访问。包管理器或第三方软件源可能缓存图标，刷新源后是否即时更新不由此源码保证；没有改写任何第三方软件源索引。

## 回归与诊断边界

保留 beta 5 源码、动画、测得尺寸、布局和 native-update 抽象模型检查。新增 `test-playback-continuity.py` 是独立 Python 规格模型＋静态源码契约；`test-branding.py` 核对包信息、三份 PNG 和 plist。普通／`-O` 均执行；它们不是 UIKit／CA／MR 或设备测试。精确计数、arm64／arm64e 对象及完整云端链接／包检查另记构建报告。

schema 4 在事务收尾后采样模型状态，优先输出 selected owner。包括普通／Playing／Application 事件、最近撤销、probe 开始／完成／超时／旧 revision 丢弃、metadata 到期、原层隐藏／持有、applyReason、ready／active／attached／output、加载／缓存命中／驱逐。累计计数及样本年龄不参与未变状态的 30 秒节流比较；写入至少间隔 2 秒，后台原子写一个有界文件，不记曲名／App 身份／素材路径。模型快照不是最终渲染像素或逐事件时间线。

## 真机验收（尚未执行）

每次记录播放器名、系统／设备／bootstrap、PNG／GIF／视频类型及即时完整诊断。Spotify、汽水、酷狗、网易云、QQ 和系统音乐均需各自验证，不把一个 App 的 native-ready 推广到全部。

1. 小 PNG 连续听歌 2 分钟，再连续切歌 20 次；观察右侧是否露出并比较 loadCount、probe 事件、applyReason。
2. 分别换 GIF 与短静音视频，检查首帧／恢复；开启可选旋转后重复。
3. 暂停／恢复、音频→视频、换播放器、锁屏／解锁、录屏／来电／中断：确认按政策恢复原层，不动左封面和无关指示器。
4. 连续 Info／positive 事件在 t=0、0.6、0.74 无新结果时，逻辑截止仍为 t=0.75；旧样本仅剩 0.1 秒不能增到 0.75。
5. 缓存 t=0 suspend、t=9 restore 仍 t=10 到期；t=9.9 合法复用不被旧 TTL 清；布局 owner／container 变动、内存警告、换素材后旧回调不可复活。
6. 任何闪现仍收集即时诊断或录屏，不能用一次 native-ready 或构建成功宣告彻底解决。
