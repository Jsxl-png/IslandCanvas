# Beta 7：展开态独立设置与正常尺寸图标

## 变更范围

本版只增加展开音乐岛的独立设置／运行时，并把设置入口图标缩为正常大小。紧凑小岛的 beta 6 运行时 `src/Tweak.m` 除诊断版本字符串外不改；旧设置值、素材选择及图片／GIF／视频实现保持。

- 设置 → 鹏的灵动岛跳舞 → **展开态独立设置**。
- 独立开关默认关闭，单独选用素材，不继承紧凑小岛的选择或总开关。
- 单独调整速度、大小、X/Y 偏移、透明度、适应／裁切、暂停显示及图片／GIF 旋转。不新增展开显示模式，不会自动开启任何开关。
- 两处共用导入素材库，选择项和显示参数相互独立。重命名与删除作用于共用素材本身；删除被选素材会分别清空引用它的选择项，不改变开关或其他参数，也不会改为另一处的素材。
- 设置用 PNG 为 **29pt**：1× 29px、2× 58px、3× 87px；PreferenceLoader 与设置 bundle 均携带。原头像图案和软件源用 512px RGB 原图不变。

## 原生展开态接入

独立模块只在 `MediaRemoteUI` 进程、bundle identifier 小写为 `com.apple.mediaremoteui` 且系统主版本为 16 或 17 时初始化；SpringBoard 仍使用原紧凑逻辑。新增进程筛选不代表私有接口在所有版本存在。

目标是 `MRUActivityNowPlayingViewController` 所持有的 `MRUActivityNowPlayingView`，通过经 ABI 检查的 `waveformView` getter 取得 `MRUWaveformView`。系统必须能确认 `isExpanded` 与 `isOnScreen`；没有接口或签名不符时保持原生。**不猜 `SALayoutMode` 数字，不以几何尺寸代替展开语义，不将 equalizer 当成 waveform。**

还需满足窗口／层级可见、新鲜音频、未锁屏、独立开关及选材、几何边界和纯波形子树检查。封面、标题、时间与播放控件不能位于被隐藏分支；route 图标分支、越界或不完整遍历都拒绝接管。素材首帧 ready 后，仅隐藏 getter 已证实的波形 backing layer；保留原 hidden 值并精确恢复。不会给整块 SpringBoard portal 加黑罩、mask、透明度或扩大紧凑候选尺寸。

`ICExpandedMediaView` 仅对远程系统 scene 不一定使 UIApplication active 这一点提供独立适配，原 `ICMediaView.shouldPlay` 不变。仍要求实际 window 和可见祖先；远程视图无 window 时不输出，不冒充已支持此布局。

## 配置与素材镜像

MediaRemoteUI 的沙盒不假设能读取 SpringBoard 的素材目录：

- SpringBoard 后台串行桥只导出 11 个展开键和一个选中的素材；不复制紧凑配置或其他用户文件。
- 目标仅为经 bundle 元数据验证的 MediaRemoteUI 容器 `Library/Caches/com.jsxl.islandcanvas.expanded`。私有 LS getter 要检查 ABI；后备定位限于已批准的 Application 容器目录及有界 UUID 元数据检查，不递归扫描设备。
- 输出使用受限权限、`openat/O_NOFOLLOW`、普通单链接文件、固定文件名、原子替换与共享 `.lock`；媒体上限 100 MiB，以 64 KiB 缓冲复制，不整段读视频入内存。
- 提交前再次在源 store 锁内验证配置与素材，最后发布 manifest；失败或半提交不能当成有效快照。
- 每次展开进程启动或设置变更，生成新的 request UUID；通知本身只是提示。读取代次仍须有效，且最终 manifest 的 ack 必须等于本轮 UUID，旧通知、旧读或旧租期不能重新授权关闭前的输出。紧凑设置变化也允许相同配置 revision 的新 ack。
- 镜像 lease 最长 6 秒。进程退出、桥失败或过期后，下一次刷新恢复系统内容；不以缓存资源延长资格。

桥和运行时仅交换有界、无歌名／专辑图／文件路径的诊断字段。展开页“查看展开态运行状态”与“复制展开态诊断”独立于原小岛诊断。

## 播放与生命周期边界

展开模块单独重验播放状态。普通 Info 与明确 positive Playing 仅让原同 owner／wave／window／素材的已 ready 输出短暂延续，期限为 `min(首次未验证事件 + 0.75秒, 原样本开始 + 7秒)`；重复事件不续期，新 owner 不借用旧资格。负／未知状态、换播放器、锁屏、中断立即撤销；在主队列收到的负查询结果同步提交，不再额外延后一跳。旧 probe、revision 和 deadline token 不能更新新状态。

该有界连续性仍存在短暂未知媒体窗口，**不保证同播放器音频切视频零误覆盖**。两次 MediaRemote 查询也不是原子快照。布局原调用前恢复当前 owner，返回后在同事务重验；重入、epoch 变化或异常则恢复并退避。宿主析构先关闭并解除媒体，最后恢复记录的原层；不会将展开 decoder 放入紧凑 warm cache。

## 已知尚未确认的设备边界

公开头文件证实 iOS 17 的 `isExpanded/isOnScreen/waveformView` 声明；iOS 16.5 tbd 提供类／ivar 线索，但**没有证实用户 iOS 16.3 的同一 getter、实际可见 waveform/equalizer 分支、window 状态及尺寸**。没有用户设备展开树。私有 getter、沙盒镜像权限、容器元数据读取、模块注入、AVFoundation/KVO 首帧与真实场景时序均需设备检查。

因此本版是 **device-untested 展开实验版**，不能称 iOS 16.3 已适配成功、beta 6 闪现已修好或六播放器均兼容。接口或权限不满足时会保留系统内容，可复制独立展开诊断定位，而不是强行隐藏猜测位置。

## 验证层级

`scripts/test-expanded-settings.py`、`test-expanded-preferences.py`、`test-expanded-bridge.py`、`test-expanded-runtime.py` 配合既有测试执行；普通与 `-O` 的 unittest 断言保持有效。其中纯 C 几何谓词／有界读取器可在本机实际执行；源码契约和独立状态模型不执行 UIKit 或 Objective-C。双架构对象编译也不等于完成链接、打包或真机加载。最终测试数量、云端 run／精确提交、下载包 SHA 与本地资源核对结果以交付构建报告为准，不预先宣称成功。
