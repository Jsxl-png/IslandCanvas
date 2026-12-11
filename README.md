# 鹏的灵动岛跳舞 · Pgg

![原创品牌图标](branding/icon.png)

使用独立编写的 Objective-C 运行时和设置面板，让紧凑音乐岛右侧展示自选图片、GIF 或静音循环视频；素材库支持相册／文件导入、封面、预览、选用、重命名、删除。内部工程名仍为 IslandCanvas，以保持覆盖升级的包标识和素材目录不变。

**本分支：0.1.0-beta.9 展开态启动 bootstrap 与诊断实验版。仅在本进程尚未收到设置事件、且镜像读取／代次／六秒租期校验均通过时，允许 manifest 缺少 ack；一旦收到设置事件，本进程始终要求当前请求的 ack。存在但不匹配的 ack 始终拒绝。未确认真机运行或波形替换成功，不是“完全修复”版。展开态仍默认关闭并独立选材，紧凑小岛维持 beta 6 行为（仅诊断版本更新）。**

Beta 8 设备证据表明源配置已启用展开且 GIF 存在；有效一致的镜像 manifest 缺少 `requestID`，目录也缺少 `bridge-request.plist`，运行时因此被严格 ack 门槛拦截。**撤回此前“用户配置错误”的诊断**。这些证据不证明请求文件为何缺失，也不能概括为“iOS 16.3 都没有 ack”。Beta 9 增加 schema 2 脱敏桥读取／请求阶段、持久化／通知布尔值与 ack 锁存诊断；不保证修复持续写入失败、真实波形分支或六播放器兼容。素材身份仍为 id／filename／size，**不是媒体字节内容哈希保证**，等大小替换问题留待后续处理。详见本版说明。

普通 Info 和携带明确正播放状态的通知，只有在已有有效音频样本时，才允许原有同一输出在重验期间延续：最多首次未验证事件后 **0.75 秒**，且不超过旧样本的七秒有效期；后续通知不会续期。这个取舍存在短暂未知媒体窗口，**不保证同播放器音频切视频时零误覆盖**。负／未知播放状态、播放器变化、锁屏、中断仍立即撤销。十秒暂停且脱离界面的原生 decoder 缓存只保留资源，不延长显示资格。

- [Beta 9 启动 bootstrap、严格 ack 边界与证据更正](docs/BETA9-BOOTSTRAP.md)
- [Beta 7 独立展开设置、镜像与兼容边界（历史；启动 ack 规则以 Beta 9 为准）](docs/BETA7-EXPANDED.md)
- [Beta 6 连续性、缓存、品牌与验证边界（紧凑逻辑基线）](docs/BETA6-CONTINUITY.md)
- [Beta 5 布局稳定性修复与验证边界（历史）](docs/BETA5-STABILITY.md)
- [Beta 4 样本分析、实现范围与测试边界](docs/BETA4-ANALYSIS.md)
- [已发布的 beta 5](https://github.com/Jsxl-png/IslandCanvas/releases/tag/v0.1.0-beta.5)
- [历史 beta 1 构建与哈希校验记录](docs/BUILD-REPORT.md)
- [本分支 CI](https://github.com/Jsxl-png/IslandCanvas/actions?query=branch%3Abeta9-expanded-bootstrap)

构建成功不等于全机型兼容，仍需按设备测试清单验收。

## 支持范围与显示模式

- 最低编译目标 iOS 15.0；设计适配范围 **iOS／iPadOS 15.0–17.0**。
- 仅 **Rootless／RootHide** 两种包；每种包均构建 **arm64 + arm64e**。必须选择与越狱环境匹配的一种，不能同时安装。
- 有原生灵动岛的 iOS 16–17.0 设备：保守识别紧凑音乐岛右侧附件，只有唯一、明确的候选及准备好的素材才隐藏原内容；识别失败不强行替换。
- iOS 15、iPad 和没有原生灵动岛的 iPhone：自动模式使用自绘、触摸穿透的迷你音乐浮窗，**不是为这些设备添加系统原生灵动岛**。
- 模式：自动／仅原生／仅兼容。系统私有类或跨进程图层改变时，原生模式可能不匹配；自动模式可回退到兼容浮窗。
- 未对任何系统／设备组合作实测通过承诺。具体验收矩阵见 [设备测试清单](docs/DEVICE-TESTS.md)。

## 功能

- 设置总开关默认关闭；选择素材后手动启用。
- **展开态独立设置**：独立开关、素材与速度／大小／偏移／透明度／裁切／旋转／暂停显示。素材共用库但选择互不联动；删除共用素材会清空引用它的选择项，不改开关或其他参数。
- 展开仅在可确认的原生音乐活动中精确替换波形，私有语义接口、窗口或镜像不满足时保持原生；不向无岛设备提供展开浮窗。
- 播放速度 0.25×–4×、大小、位置偏移、透明度、等比适应／裁切铺满。
- Photos／Files 导入；单文件上限 100 MiB；保留可取得的原始 GIF；视频静音循环。
- 素材目录 `/var/mobile/Library/IslandCanvas`；原子写入和 Darwin 通知实现动态重载。
- 不主动启用音频会话，不改变音乐输出路线；兼容浮窗不获取 key-window 或触摸。
- 媒体解码资源有界；隐藏、停用、离开窗口等生命周期会暂停播放。

## 编译与打包

需要完整 Xcode／iPhoneOS16.5 SDK 和 Theos：Rootless 使用官方 Theos，RootHide 使用 RootHide 的 Theos 分支。不要只改包架构或安装前缀来伪造另一种环境。

```sh
export THEOS=/path/to/theos
sh build-packages.sh rootless
# 在使用 RootHide Theos 的独立目录构建：
THEOS=/path/to/roothide-theos sh build-packages.sh roothide
python3 scripts/check-package.py rootless packages/*iphoneos-arm64.deb
```

GitHub Actions 为两种环境独立安装工具链、编译链接并打包，静态核对每份包的安装路径、PreferenceLoader 入口、资源、两种 CPU slice、iOS 15.0 最低目标及 LC_CODE_SIGNATURE。签名存在性检查不等于在设备上完成签名加载验证。

源码归档含逐文件大小和 SHA-256 清单：

```sh
python3 scripts/source-archive.py ../IslandCanvas-source.zip
```

## 安装与验证

安装匹配环境的 `.deb`，按越狱工具的正常方式重启 SpringBoard，再打开 **设置 → 鹏的灵动岛跳舞 → 素材库**。先导入并选用小型 PNG，再开启总开关。首次测试推荐自动模式。展开效果需进入 **展开态独立设置 → 素材库** 单独选用并开启展开开关；播放音乐后长按系统音乐岛检查，不会因为启用小岛而自动启用展开。完整排查和安全模式卸载步骤见 [设备测试清单](docs/DEVICE-TESTS.md)。

[界面预览](preview.html) 是设计示意，**不是真机截图**。

## 原创与参考

本工程独立实现并采用 MIT 许可。调研过 DriftIsland 的右侧附件思路，但未发现明确覆盖其主插件的许可，因此不复制或重新分发其代码，也不把子项目许可证套用到整个仓库。

- 问题研究：<https://github.com/abgg332/driftisland-pub>
- 跨版本宿主参考（并非波形替换）：<https://github.com/Yves000/NextUp3>
- 整岛背景参考：<https://github.com/j4tech236/ShimaStyle>

这些参考项目不是构建依赖，本项目与 Apple 或上述项目无隶属关系。见 [MIT License](LICENSE)。
