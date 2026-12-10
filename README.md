# IslandCanvas

一个面向越狱设备的灵动岛音乐可视化插件：可选择图片、GIF 或静音循环视频，自定义大小、速度、透明度、位置，并在素材库中预览、重命名和删除。

**状态：工程预览，尚未发布可安装版本。** 本地已通过 iOS ARM64/ARM64e Objective-C 编译检查；完整链接、Theos 软件包构建和真机测试仍待 GitHub Actions / 测试设备验证。不能将“目标 iOS 15–17”误解为已在所有机型验证。

## 兼容性说明

- 目标 iOS/iPadOS 15.0–17.0，rootless 和 RootHide 软件包由 CI 分别构建。
- 在 iOS 16–17 且具备原生灵动岛的设备上，尝试只替换经确认的紧凑音乐岛右侧小附件。
- iOS 15、iPad 或没有原生灵动岛的设备不能改造系统原生灵动岛；自动模式设计为改用不抢焦点、触控穿透的浮动兼容显示。
- 私有视图类名、门户图层与各系统小版本可能不同。插件使用保守识别，无法确认时优先不隐藏系统图层。请先在备用设备上测试；“全机型”不是未经逐台测试的保证。

## 功能

- 设置面板：启用开关、自动/原生/兼容模式、0.25×–4×速度、尺寸、X/Y偏移、透明度、裁切方式。
- 素材库：通过系统照片选择器或“文件”导入图片/GIF/视频；GIF 尽量保留原始动画；视频静音循环。
- 素材卡片封面、动态预览、选择、重命名、确认后删除。
- 素材保存在设备本地 `/var/mobile/Library/IslandCanvas`；导入单文件上限 100 MiB；不会请求完整照片图库授权。

## 本地构建

需要安装 Theos、包含 Preferences 私有桩的 iPhoneOS SDK：

```sh
export THEOS="$HOME/theos"
make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless
make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
```

GitHub Actions 在 macOS 上分别链接并生成 arm64/arm64e Debian 包；tag `v*` 会自动创建 GitHub Release 并附上构建的软件包。安装前请核对 Release 状态、SHA 和设备架构。

## 研究参考与许可

本项目独立实现，采用 MIT 许可证；没有复制或捆绑许可不明的现成替换插件源码。公开资料参考：

- [DriftIsland](https://github.com/abgg332/driftisland-pub)：相关小岛右侧附件/帧图实现思路；本项目未复制其代码。
- [NextUp3](https://github.com/Yves000/NextUp3)：可参考 16/17 代际宿主差异，但不是右侧 GIF 替换器。
- [ShimaStyle](https://github.com/j4tech236/ShimaStyle)：图片/视频承载思路，不是原生音乐波形替换器。

[MIT License](LICENSE) · [界面预览](preview.html)
