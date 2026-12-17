# Beta 23 视频背景首页模块候选

## 版本

- 显示版本：`0.1.0-beta.23`
- Debian 版本：`0.1.0~beta23`
- Build：`23`
- 分支：`fix/video-background-source-port`

## 本轮内容

本轮按用户提供的 `SpringBoard-Plus-1.2.6-90-video-background-source.tar_2.gz` 中的 `VideoSettings.S` 配置代码重做视频背景首页模块。

- 删除旧的 `VideoBackground.plist` 独立设置页和旧控制中心子页资源。
- 新增 `ICVideoBackgroundHomeController` 与 `VideoBackgroundHome.plist`。
- 首页入口保持七个模块和原有顺序，视频入口显示为「视频背景独立设置」。
- 视频页顶部采用源码对应的总开关、预览区、三段选择器和两个操作按钮：
  - 共用背景
  - 展开时的背景
  - 小型灵动岛
  - 使用共用背景
  - 隐藏系统边框
- 三段映射为 Main、Expanded、Compact；选择、导入、静音预览和删除继续走 IslandCanvas 的严格素材库与配置校验。
- 首页内联预览已接入真实 PNG／GIF／视频素材：主轮廓随共用／展开段显示 Main／Expanded，小轮廓显示 Compact；空独立选择继承 Main，显式选择不跨目录回退。视频预览只保留视频轨道并静音，图片／GIF 解码有帧数和像素预算。
- 预览回调按请求身份、槽位和可见状态校验；离页、进入后台或切换槽位时取消旧请求并清理播放。预览不操作系统音频会话。
- 首页写入采用页面级忙状态互斥，清理不再依赖预览 revision；总开关、共用背景与边框操作不会交错吞掉控件恢复。重新载入设置同步刷新头部。
- Main／Compact／Expanded 的空覆盖回退和独立目录语义沿用当前已冻结的兼容合同；不会把明确独立选择重映射到旧 Shared 目录。
- 参考源码没有把视频声音开关放在灵动岛首页；控制中心声音属于另一路设置，不在本模块伪造。

## 验证边界

静态资源、配置、存储、素材操作、首页路由、源码风格模块专项测试和 arm64／arm64e 语法编译用于候选验证；没有替代 SpringBoard 私有宿主、真实视频播放、音频、功耗或设备验收。
