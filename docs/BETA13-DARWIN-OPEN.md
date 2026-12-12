# Beta 13：Darwin 全路径打开与分层版本诊断

本分支为 `0.1.0-beta.13`，是未设备验收候选。完整构建、发布和下载复验状态以交付时的外部报告为准；本文件不预先宣称发布成功或波形显示通过。

## 现场与归因强度

build12 的初始化样本报告 `cache-open / invalid`、attempt1、不可重试、未 pin，且 `homeApplication`、`cacheURLPresent`、`cacheRelated` 通过。初始化时间是尝试时间，不是心跳；Notify 内容未经认证，`invalid` 分类也可包括 ENAMETOOLONG，不能据此声称原始 errno 或执行映像已被认证。

确认的源码缺陷：三个全路径目录 opener 同时传入 `O_NOFOLLOW_ANY | O_NOFOLLOW`。Apple XNU `xnu-8792.61.2` 的 `bsd/vfs/vfs_vnops.c` 明确将 ANY 与 NOFOLLOW 或 SYMLINK 的组合拒绝为 EINVAL。这个确定缺陷与现场高度吻合，但修后缓存 pin、请求确认及可见波形仍待设备验证，不称 sandbox 根因已证实。

- [Apple XNU 冲突检查](https://github.com/apple-oss-distributions/xnu/blob/xnu-8792.61.2/bsd/vfs/vfs_vnops.c#L415)
- ANY 仍设置 NAMEI_NOFOLLOW_ANY，路径中任一符号链接（含末级）会被拒绝，不只是末级禁链。

## 最小路径修复

`ICOpenRemoteRootPath`、`ICBOpenAbsolute`、`ICDBOpenAbsolute` 的目录打开使用：

```c
O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
```

仅删除冲突的 O_NOFOLLOW。无 ANY 不可用时的弱 flag fallback；原有目录 fstat、owner、容器 sidecar、首次 pin 和重开 dev/inode 检查保留。相对 openat 的 O_NOFOLLOW 不删除。自身缓存成功也不能代替外国容器身份验证。

不修改显示资格：素材/当前请求 ack/六秒 lease/播放/宿主语义和几何/保护子树/代次检查全部保留；未就绪时保留原生波形，不用强行隐藏掩盖失败。beta12 的 1/2/4/8/16/30 秒、最多七次 runtime 调度、pin 不换 inode、延迟恢复必须当前 ack 的策略继续有效；Shared initializer 自身不实施调用者调度预算。

## schema 2 版本证据分层

`Shared/ICBuildVersion.h` 统一编译版本、构建号和 Debian 版本常量；资源/包元数据由回归交叉检查。

- `reporter.compiledVersion / compiledBuild`：当前报告器代码中的编译标记，不认证其他进程。
- `loadedPreferencesBundleMetadata`：NSBundle metadata，明确可能缓存；不是加载映像证明。
- `diskPreferencesBundleMetadata`：同一 FD、有界直接读取 Info.plist；只发布类型、长度及字符白名单合格的字符串。不是可执行文件或包内容认证。
- 缓存和磁盘版本值只接受非空 NSString、最多64字符、字母数字及 `._-`；非法值不会把嵌套对象复制进报告。
- `diskPackage`：明确未由报告器检查，不伪装为 dpkg 或 payload 认证。
- 文件的 `freshFileSnapshot` 与 `matchesCompiledReporterVersion` 独立。新鲜但版本不同的文件不再混称旧文件；始终 `currentProcessVersionConfirmed=false`。
- 五类 Notify 样本仍独立采样、未认证；own-init 时间始终是初始化尝试，不随健康心跳更新。

已删除含混的 `installedPreferencesVersion` / `matchesInstalledVersion` 含义。旧 beta9 展开文件可以继续存在，复制报告必须保留其时间与版本，而非把它当成新进程当前状态。设置版本、磁盘元数据、提示、文件任何一层都不授予显示权限。

## 覆盖升级

包 `configure` 时按顺序对固定 **Preferences / MediaRemoteUI / SpringBoard** 每个名字各尝试一次 TERM。无循环、强杀、音乐 App 或用户空间重启；工具缺失或单目标失败会清楚报告且不令安装失败。成功只证明信号命令成功，不证明进程已重启、加载新版或视觉成功。开发 make install 的三目标不代替正式包脚本。

验收时先用正常包管理/越狱工具重载，然后重新打开系统设置，核对 compiled reporter 和 Bundle/磁盘 metadata。保留原配置和素材，打开播放音乐的展开岛，立即复制完整诊断。先看 own-init pin/stage，再看新请求持久化/通知、读桥/current ack/lease，最后看 ready/hidden/output；不得仅凭一个数字宣称成功。

## 支持范围不变

仅 iOS 16.0–17.3.1，六个原生岛 machine：iPhone15,2、iPhone15,3、iPhone15,4、iPhone15,5、iPhone16,1、iPhone16,2。无 iPad/无岛/模拟器/未来机型兼容浮窗。仅 Rootless/RootHide，不能混装。

四组独立设置及图片/GIF限制沿用 beta12：静态图片/GIF，录屏点/专辑仅 PNG/GIF，每原始文件最多30 MiB = 31457280字节，格式/尺寸/帧数/解码预算不放宽。旧视频拒载不自动删除。未认证汽水、酷狗、QQ、系统音乐、网易云、Spotify六播放器通过。

## 测试证据边界

Darwin flag 语义使用提取的生产 C opener 加 Linux semantic shim，覆盖旧互斥组合 EINVAL 与全组件禁链；shim不是 Darwin 内核、sandbox 或原子路径解析执行。版本/报告器包括源码契约和边界模型；它们不冒充 Foundation/UIKit 运行。升级脚本测试只在临时 fake-killall harness 中执行，不向设备发信号。严格双架构对象编译不等于完整链接/打包，后者以云端结果为准。所有数量只使用最终冻结树实际执行结果，不沿用 beta12 数字。
