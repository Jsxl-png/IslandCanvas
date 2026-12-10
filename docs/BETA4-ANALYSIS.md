# Beta 4：测得的原生入口、窄附件与动画选项

## 状态

本分支为 `beta4-player-compat`，以 beta 3 提交 `561dc86ede849c710c23a868adc9d55b1d02b60a` 为基线。
本报告记录源码实现和静态研究，不代表任何播放器或设备已运行通过。
二进制交付以 GitHub Actions 成功结果、Release 校验和及本地验包为准。

## 用户样本的静态结论

样本：灵动岛跳舞动画 1.1.8，40904 字节。
SHA-256：`6c2aacef3f80c99d1c40f2a38dfe486a563aaa75e2a484bee391d2c4fed09003`。
仅静态拆包和反汇编；未运行、安装或注入。以下为 dylib 未加 ASLR slide 的 VM 地址。

- `0x765c` 构造器在 `0x7668–0x7694` 注册 **`_SAUIProvidedViewContainerView -layoutSubviews`**，替换实现 `0x76dc`。注意类名开头的下划线。
- 另在 `0x7698–0x76d8` Hook **`SBSystemApertureContainerView -setFrame:`**，实现 `0x8514`，读取 NowPlaying / ScreenRecording 标识调整岛宽。IslandCanvas 不复制该 frame Hook。
- `layoutSubviews` 先调用原实现，再遍历 `self.layer.sublayers.copy`。不是递归识别某个 waveform 私有类。
- `Plugin3Knob` 的 dance 路径对原层 `bounds.size=(2,22)` 或 `(22,22)` 放置边长 56 的替代视图；对 `(17,22)` 的边长值是 0。后者仍会隐藏原层。
- `Plugin2Knob` 的 eye 路径对 `(17,22)` 使用边长 38，对 `(2,22)` / `(22,22)` 使用 0。两 pass 连续执行，不是二选一。
- 样本在 `0x7ba4–0x7bac` 和 `0x7f9c–0x7fa4` 调用 **原层 `setHidden:YES`**。动画中心是原层 frame 的中点；不是黑色覆盖，也未发现 setAlpha 路径。
- 两动画视图背景透明。dance 使用 `/var/mobile/DynamicIsland/dance/replay%d.png`（1–1000），eye 使用对应 eye 目录（1–900）。该 deb 本身不包含这些逐帧 PNG；构造器只建目录。
- mask 图片经 CIColorInvert 供 AlbumKnob 专辑图遮罩使用，不是遮盖右侧波形的黑块。
- 样本不验证正在播放、右半区或唯一候选；隐藏早于资源异步加载，失败不会自动恢复。关闭时将全部直属 sublayers 设为 hidden=NO，未保存每层原值。

这些是样本实现证据，不证明尺寸签名在用户设备或六款播放器上实测有效。先前“可能只是叠加”的初步判断已由上述隐藏调用修正。

## IslandCanvas 的独立实现

1. 保留 `SAUIElementView`，新增精确 `_SAUIProvidedViewContainerView -layoutSubviews` 入口；仅观察 SpringBoard。继承方法先添加本类入口，不改 UIView Method。
2. 保留原实现调用和每线程 receiver+hook 防递归，允许不同宿主 Hook 的正常 super 链。
3. 新增纯 C 尺寸签名：2×22 / 22×22，允许 0.01 点数值误差；**不是独立接受条件**。
4. 测得签名还要求直属 provided 容器、不是 UIView backing layer、位于经验证顶部紧凑容器的右半区、完整包含、唯一候选、完整子树检查，以及显式音乐身份和新鲜音频播放确认。测得路径不允许仅凭全局播放＋尺寸或大型画布通过。
5. 本地身份最多上查六级，在活动容器停止，不跨全屏根或窗口借用身份。展开、录屏、电话、计时、导航等拒绝条件继续保留。
6. 替代素材中心对齐原附件并限制在右区；不照搬 56 点溢出框，不更改系统岛 frame，不处理左封面或系统录屏指示器。
7. 素材可显示后才隐藏；保存并精确恢复改过的层，未改层不统一设 hidden=NO。
8. 图片 / GIF 增加可选旋转，默认关闭。仅自选素材的 imageView.layer 旋转；2–30 秒/圈（速度1时），不转安全裁剪容器，不改变视频或音频会话。不是读取当前专辑封面。
9. 诊断记录最多六个有界样本、每门槛最多16种计数、单文件最多16KiB，后台原子写入；含 class/bounds/拒绝原因，不含曲名、封面、remote context ID 或素材路径。设置支持复制完整诊断。

不包含第三方 dylib、反编译源码、逐帧图片或素材包。没有把参考工程的许可套用到样本。

## 检查与未完成验证

```sh
python3 scripts/test-source-contracts.py
python3 scripts/test-animation-contracts.py
python3 scripts/test-measured-signature.py
```

前两项为源码契约检查；第三项执行独立纯 C 数值谓词并检查入口契约。它们不是 UIKit / 私有类 / 播放器运行测试。另执行 arm64 和 arm64e 的 Objective-C `-Werror` 对象编译；完整链接、签名、打包由 macOS CI 完成，不改架构标记伪造切片。

播放器目标：Spotify、汽水音乐、酷狗音乐、网易云音乐、QQ音乐、系统音乐。**尚未逐 App 验证**，匹配发生在系统音乐岛，不以 App 名称白名单冒充音乐身份。

验收时逐个记录 App/版本、播放/暂停/切歌/切 App、左封面和右替换、与其他活动共存、展开/锁解锁/禁用/重挂载/损坏素材恢复情况。若不匹配，复制完整诊断，而非把门槛全部关闭。
