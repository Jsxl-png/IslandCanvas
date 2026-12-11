# Beta 10：展开态桥根目录访问候选与 schema 3

**0.1.0-beta.10 是定向、未验证的桥访问候选及诊断（targeted unverified bridge-access candidate），不是已证实的 sandbox 根因修复，也不是已确认的展开波形／视觉修复。** 本次准备未做设备安装、注入或逐播放器验收。

## 已知证据，不作过度归因

- 基线 beta 9 提交：`15c89c2`；用户仍报告没有展开波形。
- 设备快照 `1796986506.593999` 为 schema 2：`requestStage=open-root`、`requestPersisted=false`、`requestNotified=false`、桥读取 `read-invalid`、`ackRequired=false`、`hostCount=0`。
- 快照在分析时约 45 分钟前，且不是逐播放器样本；不能当作当前状态、具体 errno 或六播放器结果。它支持“请求打开根目录未通过、读桥无效”的有限判断，不证明 sandbox 是根因，也不证明缺失 ack 是此刻唯一阻碍。
- 之前将 beta 8 故障归为“用户配置错误”的结论仍撤回；不能泛化为“iOS 16.3 都没有 ack”。桥访问恢复后，`hostCount=0` 仍可能需要后续宿主／私有波形匹配排查。

## 本候选针对的访问路径

1. 新增纯路径 getter `ICRootDirectoryPath()`，不隐式 mkdir 或建锁；源存储旧入口的初始化行为不变。远端读桥也不隐式建目录，不以 `O_CREAT` 创建源存储锁；必要的受限本地诊断不代表读桥成功。
2. 对根目录等绝对路径采用 Darwin `O_NOFOLLOW_ANY`，禁止**全部路径组件**跟随符号链接，避免为防链接而对每一级共享祖先逐一作 `O_RDONLY` 打开。内核路径遍历仍受权限约束，这不是绕过 sandbox。
3. **`O_NOFOLLOW` 单独只保护最后一个组件**，不等价于全组件保护。SDK 或运行环境不支持 `O_NOFOLLOW_ANY` 时必须安全拒绝；不去掉保护重试，也不退回普通绝对路径 open 或仅最终组件 nofollow 的不安全替代。
4. 保留自身 identity sidecar、打开后文件身份和根目录 device/inode 校验。自身 sidecar 的打开／创建仍可能被拒绝；绕开祖先目录读权限不意味着 sidecar、根目录或后续文件一定可访问。
5. 已存在的镜像先打开并验证，仅在确实 `ENOENT` 时尝试 mkdir；其他错误不伪装为“目录不存在”。当前 mode 已精确正确时不重复 chmod；需要修正时也不能跳过身份／安全验证。
6. 运行时诊断改用显式 `ICExpandedWriteRuntimeStatus`：后台、MRUI 进程校验、已验证根描述符、同一桥锁、固定文件名和 16 KiB 上限。没有裸路径回退；根／sidecar／mode／owner 验证失败时，诊断本身也不能更新，此时须警惕旧时间戳或缺失记录，不能承诺新细分错误一定能落盘。

这些是候选的定向设计边界，不是 Darwin 权限行为或设备修复效果的实测认证。

## ack、租期与素材边界不放宽

- 本进程收到**任意设置事件**后，始终严格要求当前请求的 publisher ack；不限于展开设置，也不因后续读取失败而重新进入启动豁免。
- 启动 bootstrap 仅在尚无设置事件且 ack **缺失**时适用，读桥、代次、六秒租期和素材校验仍须通过；存在但不匹配的 ack 始终拒绝。
- 请求持久化／通知成功不等于 publisher ack；ack 成功也不等于宿主或波形替换成功。
- 素材身份仍是 id／filename／size，**不是媒体字节内容哈希保证**；等大小内容替换留待后续，不因源码归档的 SHA-256 清单而获得媒体哈希保障。

## schema 3：封闭、脱敏的阶段诊断

新增 `requestRootStage/requestRootError`、`readStage/readRootStage/readRootError`；保留宽粒度 `requestStage` 和既有请求／通知／ack 状态。阶段和错误只输出受控的封闭类别，不输出原始路径、UUID、曲名、素材文件名或原始系统错误文本；不把 schema 2 推断成已有这些细分字段。

排查应先核对记录版本和时间，再区分请求根打开、身份 sidecar、请求写入／通知与读桥阶段；最后核对当前 ack、代次、租期、素材和宿主／波形门控。需保留新的实际错误类别，不能由旧 `open-root` 一词直接宣布 sandbox 根因。旧快照、`requestPersisted=true` 或 `requestNotified=true` 都不能充当视觉成功证据。

## 保持不变与未验证范围

- 展开独立开关和独立选材，默认关闭；紧凑模式维持 beta 6 行为，仅诊断版本更新。既有最多 0.75 秒未知媒体连续性窗口不承诺音频切视频零误覆盖。
- 原创 512px 图标与 29pt Settings 图标均不变；包标识、升级路径、素材目录和品牌不变。
- 范围为 **汽水／酷狗／QQ／系统音乐／网易云／Spotify**，六者均未在本候选中取得逐播放器认证。未做设备安装／注入；静态测试、模拟测试及成功构建不等于真机展开效果。
- 合并后 13 套测试普通／`-O` 模式各 **375 项通过**；七个生产／设置文件的 `arm64`、`arm64e` 共 **14 个严格对象编译通过**。包含封闭诊断模型、源码契约及有限生产 C helper 执行；Linux shim 不验证 Darwin `O_NOFOLLOW_ANY` 或 sandbox。独立复核发现的诊断裸路径写入已改为根描述符和桥锁绑定。上述均不冒充设备／Objective-C runtime／跨进程 IPC／视觉验收。

## 版本与可追溯发布约束

- Debian：`0.1.0~beta10`；显示：`0.1.0-beta.10`；Preferences bundle build：`10`；候选标签：`v0.1.0-beta.10`；分支：`beta10-expanded-root-access`。
- 保留五件资产：`IslandCanvas-0.1.0-beta.10-rootless.deb`、`IslandCanvas-0.1.0-beta.10-roothide.deb`、`IslandCanvas-0.1.0-beta.10-source.zip`、`BUILD-SOURCE.txt`、`SHA256SUMS.txt`。仅 Rootless／RootHide，勿混装；源码 ZIP 内有逐文件大小／SHA-256 的 `SOURCE-MANIFEST.json`。
- 发布仅手动 `workflow_dispatch`；引用构建必须 completed/success、来自本仓库 `.github/workflows/build.yml`，且事件只接受 `push|workflow_dispatch`，构建 head SHA 必须等于发布的 `GITHUB_SHA`。检出后再核对 HEAD 与 `BUILD_SHA` 及干净工作树，从该 run 下载两环境包并静态校验。
- 源码归档、包、构建 URL 与提交绑定；`SHA256SUMS.txt` 覆盖两个包、源码 ZIP 和 provenance 文件，不以 source 哈希冒充媒体字节校验。
- 任何同名标签已存在都拒绝发布，轻量／附注标签均包括在内，即使已指向同一 SHA；不覆盖、删除、强推或复用。准备本候选不等于已经提交、推送、触发 workflow 或创建 release。

历史语义见 [Beta 9 bootstrap](BETA9-BOOTSTRAP.md) 与 [Beta 6 紧凑连续性基线](BETA6-CONTINUITY.md)。
