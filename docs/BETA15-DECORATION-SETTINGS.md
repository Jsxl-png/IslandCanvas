# beta15 装饰设置保存流程

## 需求边界（以用户最新澄清为准）

“缩小态独立设置”是首页 compact 参数组，与“展开态独立设置”并列；compact 开关文案为“启用缩小态替换”。该入口、Compact.plist、Root/ICRoot 的修改由主代理整合。本补丁不把录屏点/专辑的缩放偏移重新解释为背景设置，不新增黑色胶囊背景缩放能力。

已撤回最初按含糊描述创建的 BackgroundStyle 页、控制器和三个链接。Decorations.plist、RecordingStyle.plist、AlbumStyle.plist 及 ICDecorationsListController.h 已恢复为任务开始的原状。录屏快捷入口、控制中心和专辑的各个 scale/offset 仍在原页、原分组；key、范围、默认值、source 域完全不变，无迁移、重置或自动启用。

紧凑/缩小态、展开态、录屏点、专辑四组仍互独立。本补丁只稳定录屏点/专辑独立装饰偏好控制器，不修改 Shared、src、素材控制器、Root 或其他测试。

## 已确认的 prefs 侧根因

1. ICSliderCell 基类已有 TouchUpInside / TouchUpOutside / TouchCancel 提交；ICDecorationSliderCell 的 tracking 期间只更新读数，非触摸无障碍输入即时提交。因此不能把问题归因于缺少松手提交，也不需要新增计时 debounce。
2. 旧 setPreferenceValue 对每个回调单独排队 ICWriteDecorations，再读回；相同参数也走保存/通知链，慢 I/O 时 pendingWrites 随事件数增长。
3. 旧读回和 Darwin/active 刷新在闲置时无条件 reloadSpecifiers，相同值、其他页面无关键改变也可能重建滑杆 cell。UI 刷新和 runtime 闪现必须区分，本补丁不宣称解决 runtime 动画问题。
4. 旧写入 block 只弱引用控制器，离页后后续处理/报错可能消失；没有明确 flush 中断滑动的最终值。旧 showDecorationError 在不可见/有弹窗时直接丢提示。

## 实现契约

- ICDecorationSliderCell.commit 将 0.01 步长提交为 canonical double，并从 plist 取 double 边界，避免 0.1f 等值与精确输入产生浮点噪声。保留继承的松手/取消事件及非 tracking 输入，不添加 debounce。
- 主线程维护状态；共享串行 I/O 队列不变。每个 controller 最多一个 read/write operation in-flight，一个按 schema key 有界的 pending patch，以及一个有界停止命令字典。相同 key 取最新值，不同 key 合并；同一 main-queue turn 合并调度，没有每事件一个 I/O block。
- 已确认的 snapshot 与新值一致时不保存；首次源尚未读取或失败后的显式 off/重试不被错误去重。写前再读 source，只把不相等的 key 传给 ICWriteDecorations；空 patch 不调用 writer，因此不新增 Darwin 通知。Shared 的 schema、权限、read/merge/write 和通知实现不变。
- enabled、recordingEnabled、heartbeatEnabled、albumEnabled、albumReplacementEnabled、albumRotation 的 false 和两个 rotationDirection 的 0 是停止屏障。先保存停止，再允许同 key 后来的 enable；不同 key 仍可合并。不是无限保存每次开关历史。如果停止保存/读回失败，不重放已排队的同 key enable；较新的显式 stop 保留，不自动循环重试失败批次。
- refresh 请求是单一 pending bit；新编辑和新通知均推进 generation，旧读结果不能覆盖新意图。旧写完成时在 source snapshot 上叠加尚未落盘的最新 patch；写后读如果已有更新的源通知则让后续新读取确认，不回显过期值。
- reload 只在当前页实际展示的 key 有改变、需要精确输入回显/错误回退，且无 tracking slider、pending write、弹窗时进行；其他页的 key 变化和相同 source 快照不重建当前页控件。被触摸阻挡的 reload 会在最终提交后重试。
- viewWillDisappear 与 UIApplicationWillResignActive flush tracking slider 当前值并启动最终异步 drain。已安排 main-turn/I/O completion 临时强持有 controller 到完成，避免 pop 丢最终 patch；主线程不做同步 I/O。不是进程被杀后的后台持久化保证。
- 保存错误存入 pending error/prompt。导航过渡完成后可向当前 top controller 展示 alert；已有 sheet 时保留可见 prompt，不静默丢弃。写后源不可读回退默认显示并明确提示“不能确认最终值”，不保留虚假的乐观启用。

## 文件清单

实际新增/修改：

- prefs/ICDecorationsListController.m
- scripts/test-decoration-preferences-flow.py
- docs/BETA15-DECORATION-SETTINGS.md

已恢复且与 HEAD 无差异：ICDecorationsListController.h、Decorations.plist、RecordingStyle.plist、AlbumStyle.plist。没有 BackgroundStyle.plist 或 ICBackgroundStyleListController；prefs/Makefile 无需更改。

## 验证

- python3 scripts/test-decoration-preferences-flow.py：26 项通过。
- python3 -O scripts/test-decoration-preferences-flow.py：26 项通过。
- 测试涵盖：原三页全部 key 唯一展示/范围默认值/source 域、录屏和专辑各自原页布局、无新增背景页、生产源码约束、3,000 次相同事件、5,000 次同轮合并、10,000 次 inflight 事件、停止屏障、停止失败不重启、旧读/旧写竞态、刷新风暴、无关键不重建、tracking 推迟刷新、离页最终值和失败提示、首次显式 off，以及固定种子随机流。
- 测试为 plist/source contracts + Python 确定性调度模型，不冒充 UIKit/CFPreferences/Darwin IPC 真机执行。
- 严格生产对象编译：最终 ICDecorationsListController.m 在 iPhoneOS16.5.sdk、iOS16 deployment、arm64/arm64e、ARC/blocks、-Wall -Wextra -Werror 下均通过；不链接、不打包、不操作设备。
- git diff --check 通过。

## 待主代理整合

1. check-package.py、test-package-resources.py、test-decorations-settings.py 若暂时仍枚举 BackgroundStyle，须改为用户最新明确的 Compact 资源与类合约。特别是本地旧装饰测试当前被其他任务改为加载已撤回 BackgroundStyle，会 FileNotFoundError；这是待整合的资源枚举，不能通过恢复错误页面规避。本任务没有修改现有测试。
2. 主代理负责 Root/ICRoot 的“缩小态独立设置 / 启用缩小态替换”及四组并列导航和包资源检查。
3. runtime 与素材页仍由其他代理处理；本补丁不碰这些文件，不保证仅靠 prefs 修复宿主旋转/GIF 闪现。
4. 不提交、不推送、不打包、不安装、不注入、不重启设备。现有未提交版本文案保持不动。
