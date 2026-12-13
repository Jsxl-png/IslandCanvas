# beta15 独立录屏点 / 专辑素材库

## 行为边界

录屏点与专辑入口共用媒体库，但分别保存 `recordingSelectedID` 和 `albumSelectedID`。导入、重命名不会自动选择或开启功能。取消选择只清当前页面的 slot；删除共享素材时，只清引用同一 UUID 的这两个独立选择及共享库原有的紧凑／展开选择，不改任何开关，也不清理无关素材。

## 快速目录、缩略图与预览

列表先读取 manifest 元数据，不再逐项读取媒体并解码整个库。PNG/GIF 列表项是可管理的候选素材，不代表已通过独立预览／使用的解码限制。

只为可见项异步读取既有 `thumbnail.png`：后台并发上限 2、最多 16 个待处理任务；40×40 RGBA；控制器缓存最多 80 项／512 KiB。全帧预览只加载当前素材，使用独立串行队列，不缓存全库 GIF 帧。目录、设置、预览和缩略图均绑定各自 ticket／generation；迟到结果不能更新新页面。退出页面和内存告警会取消显示工作、释放预览帧；设置通知只刷新选择与参数，不触发全库解码。

已进入一次不可中断的解码工作可能继续运行，但页面离开、素材或设置已变化时，其迟到结果不会被采用。

## 导入策略

**文件入口：**仅接受静态 PNG/GIF 并保留原字节，不把文件 JPEG 静默转换。安全读取继续要求 regular、当前 owner、单硬链接、前后 inode／size／mtime 一致、EOF、全路径 no-follow，输入上限 30 MiB（31,457,280 bytes）；通过 security scope 和 `NSFileCoordinator` 在后台读取。

**照片入口：**使用 `loadDataRepresentationForTypeIdentifier` 请求具体表示，优先 GIF，其次 PNG；PNG/GIF 保留原字节。静态 JPEG/HEIC/HEIF 经 ImageIO 校验后明确转换成 PNG。不会请求通用 `public.image`／`UIImage` 表示，不展平 GIF/APNG，不接受视频或多帧 HEIF。输出使用有界 PNG consumer，转换前验证完整性、单帧与尺寸；最终仍通过现有独立素材解码限制，最多 160 帧、单边 4096 像素及累计解码预算。30 MiB 输入／输出上限不代表小于此值必然可用。

NSItemProvider 可能在回调前已分配完整 representation；接收后的大小限制不能保证 provider 内部峰值内存。provider 返回的临时 URL不交给库读取器；取得不可变字节快照后才写入应用控制的 0700 临时目录／0600 单链接文件，随后调用共享导入器并清理暂存。

## 素材管理及删除失败处理

菜单提供使用、取消本页选择、重命名和删除。重命名可取消；删除需单独确认；导入不自动选择、不启用。损坏或超限素材仍可从 metadata 列表管理，只有预览／使用时才做实际解码校验。

共享删除通过 `ICDeleteAssetWithCleanup`：先按共享库既有流程隐藏素材及清理紧凑／展开引用，再调用 `ICClearDecorationSelectionsMatchingAsset`。清理函数在 `ICWriteDecorations` 使用的同一 `ICDecorationsMutex` 下重新读取、比较规范 UUID，只清理匹配的录屏点／专辑 slot；若没有匹配项则不写入。写入同步失败会尝试恢复原选择并返回错误，媒体删除流程据此回滚并取消删除。旧 `ICDeleteAsset` 保留兼容包装。

该 mutex 只协调本进程的装饰写入，不构成跨进程 CFPreferences 事务。偏好同步失败时恢复是 best effort；不宣称 CFPreferences 具有事务性。缺少 cleanup 实现或清理失败时必须 fail-closed，不可用控制器“读快照再普通写空”的竞态替代。

## 验证范围与未验证项

新增 `scripts/test-decoration-material-library.py` 覆盖 metadata 快速清单、缩略图队列／缓存边界、按需预览、文件安全读取、照片表示与转换限制、素材管理契约和生产 C reader。脚本普通 Python 与 `python3 -O` 均需通过；`--compile` 对控制器及共享素材实现作独立 arm64／arm64e 严格对象编译。另有 `scripts/test-decoration-media.py` 旧契约需跟随新 Photos 字节 capability 和安全 reader 更新。

这些检查不等同于真实 Photos/iCloud provider、UIKit 菜单、ImageIO 转换输出、CFPreferences 故障恢复或大量素材设备滚动的运行时验证。不能据静态／本机 C 测试宣称已在设备上消除卡顿或确认所有 provider 兼容。