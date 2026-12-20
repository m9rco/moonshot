# Moonshot 使用指南

[返回首页](../README.md) · [English](en/workbench.md) · [本机三主机联调](../scripts/moonshot-multihost.md)

## 构建 iOS 客户端

需要装有完整 Xcode 的 Mac、Rust 和 XcodeGen。下列命令从仓库根目录运行，分别构建 iPhone 和 Apple Silicon 模拟器使用的 Rust 终端库。真机部署目标为 iOS 17 或更高版本。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
for target in aarch64-apple-ios aarch64-apple-ios-sim; do
  IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --locked --release -p bluelander-mobile --target "$target"
done
(cd ios && xcodegen generate)
open ios/Moonshot.xcodeproj
```

选择 Moonshot scheme 和目标设备。在模拟器上运行前先安装对应 iOS 运行时。真机安装需为 App 和状态扩展配置自己的签名。工程由 [project.yml](../ios/project.yml) 生成，本机签名配置可放在 Git 忽略的 `ios/LocalSigning.xcconfig` 中。请仅在编译 iOS 静态库时指定 `IPHONEOS_DEPLOYMENT_TARGET`，以免影响主机端构建。

## 配对与同步

1. **启动服务。** 在装有 AI 助手的电脑上运行 `cargo run --locked --release -p redlander-agent -- serve-lan`。默认监听所有 IPv4 接口的 7890 端口，请使用受信任的局域网。只在本机模拟器试用时，在命令末尾加 `--listen 127.0.0.1:0`。
2. **核对主机。** 将终端生成的链接复制到手机，在「工作台」粘贴。核对名称和指纹后确认配对。不要分享链接或将它写入日志。若使用已有的自建中继，参见 [Redlander 配置示例](../deploy/redlander) 和 `redlander-agent pair --help`。
3. **选择要同步的电脑。** 进入「任务中心」→「选择主机」，逐台打开开关，或点「同步全部已配对主机」。选择保存在手机上。关闭某台电脑的同步会断开它的连接，保留配对和远端任务。
4. **区分配对、置顶和筛选。** 配对保存连接资料，工作台置顶只改变排序。任务中心左上角的抽屉只筛选当前列表。要停止同步，请点右上角的「主机与通知」。

终端通过 [Bluelander](../deploy/bluelander) 独立配置。可从「终端」导入已有配置或使用终端主机生成的配对链接。AI 和终端主机可以同名，各自保留凭据。

## 接手任务

点左上角的侧栏图标，按主机和助手组合筛选。每个选项右侧的数字会随另一组选择、搜索词和当前任务状态变化。点「显示 … 项任务」应用选择，向左滑动或点空白处取消。点「重置」再确认即可恢复全部主机和助手。

「全部」按待处理、异常、进行中、结果分组，每组优先显示最近更新的会话。搜索可匹配主机、项目路径、助手名称、标题、摘要和当前步骤。

| 分组 | 建议操作 |
| --- | --- |
| 待处理 | 核对来源主机、指纹、项目路径和请求原文。可编辑回复或提出修改意见。 |
| 进行中 | 在线时轻点任务进入原会话。排队中的任务也在这里。 |
| 异常 | 先区分任务报错和主机离线。点开查看最近一轮输出，必要时重连并刷新。 |
| 结果 | 查看当前空闲且没有排队消息的会话。空闲状态本身不能证明任务成功，需核对输出、文件或测试结果。 |

「AI 会话」默认按工作区分组。点右上角「…」可切换为「按最近更新排序」。手机会记住最后的选择，所有主机共用，查看归档不会覆盖这个选择。「工作台」可进入当前连接的 Git 变更和文件列表。对话里的进度文字跟随实际事件，显示当前步骤、工具调用或回复生成状态。启用系统的减弱动态效果或降低透明度后，进度文字停止流光动画。

轻点对话标题打开会话抽屉。当前主机的活跃任务排在前面，其他对话沿用已选的分组方式。可以按标题、助手和目录搜索，也可在当前目录新建会话。下方输入框的加号可添加照片、文件和快捷指令。模型菜单可切换模型及可用的推理强度。未发送的文字和附件仅保留在手机内存里，按主机、助手和会话分开。退出进程后不会恢复。向上翻看历史消息时，流式输出不会强制回到底部。

| 筛选任务 | 切换会话 |
| :---: | :---: |
| <img src="images/filters.png" alt="按主机和助手筛选任务" width="245" /> | <img src="images/conversations.png" alt="搜索和切换当前主机的会话" width="245" /> |

### 折叠目录与迁移会话

在「按工作区分组」下，轻点文件夹标题收起或展开目录。会话列表和左侧抽屉共享折叠状态，分别按主机和完整路径记忆。搜索时临时展开匹配结果，清空后恢复。待回复、运行中和排队的任务仍单独显示。

**快速迁移**　在会话列表或左侧抽屉按住会话，拖到同一主机上另一个文件夹标题，看到「移到这里」后松手。折叠的目标目录会自动展开。移错了可在底部点「撤销」。

如果目标目录不在列表里，可以手动选择路径。

1. 在会话行向右滑或长按，选择「迁移目录」。也可从对话右上角「…」打开。
2. 核对主机、会话和原路径。选择常用目录，或输入**同一主机上已存在的绝对路径**，点「迁移」。
3. 主机确认后会自动展开目标目录。继续对话将使用新工作目录，原会话 ID、历史和内存里的草稿保留。项目文件和 Git 变更留在原处。要移回去，再次选择原目录即可。

迁移需要该主机运行包含 `session.move` 的新版 `redlander-agent`。支持有原生数据库记录的 Codex 和 WorkBuddy 会话。Antigravity、仅文件记录、已归档、运行中、排队中、待审批和被桌面端占用的会话不能直接迁移。主机发现原路径已改变时会拒绝覆盖，请刷新列表后再操作。

| 收起 Backup | 将「整理相册」迁移到 Photo Library |
| :---: | :---: |
| <img src="images/folded.png" alt="目录已折叠，正在运行的任务仍可见" width="245" /> | <img src="images/moved.png" alt="目标目录自动展开，显示迁移后的会话" width="245" /> |

### 整目录归档

向左滑动文件夹标题，点「归档目录」。确认主机、完整路径和会话数量后再提交。折叠时也能操作。主机会核对该目录下所有助手的历史会话，包括超过 30 天和被搜索条件隐藏的会话。子目录、其他主机和项目文件不受影响。

运行中、排队中、待审批或被占用的会话会跳过。主机未配置 Antigravity 桥接时，其会话与纯文件 CodeBuddy 会话只在 Moonshot 内标为归档。点底部「撤销」只恢复这次确认归档成功的会话。断线后若还有未确认的结果，请刷新列表核对。主机需更新到支持 `workspace.archive_preview` 和 `workspace.set_archived` 的版本。

| 左滑文件夹标题 | 归档完成后可撤销 |
| :---: | :---: |
| <img src="images/archiveswipe.png" alt="左滑露出归档目录按钮" width="245" /> | <img src="images/archived.png" alt="归档 3 个会话，跳过运行中和待回复的会话" width="245" /> |

### 收起对话，稍后继续

在对话左上角点返回键旁边的「收起到浮窗」。对话会缩到屏幕边缘，你可以继续看任务中心、工作台或终端。拖动浮窗可换边或调整高度，手机会记住位置。

- 只有一条时，轻点直接回到原会话。多条时，按标题、主机和状态选择。在对话里点浮窗切换，当前对话会自动收起。
- 长按单条浮窗选「移出浮窗」，或点列表里对应的 ×。移出不会停止远端任务。尚未创建完成或已归档的对话无法收起。
- 浮窗只在 Moonshot 内显示。切回来时会尝试回到刚才阅读的消息。草稿、附件和阅读位置只在内存里保留。重新启动后，手机用保存的主机标识和会话指纹匹配同步列表，匹配成功的入口会重新出现。

### 手机回复能做什么

- 建议一同构建 iOS 0.2.1（构建号 12）和 `redlander-agent` 0.2.1。只有可控、未归档的待处理计划和问题，且主机返回有效的 `reply_token` 时，任务详情才允许提交。旧版主机缺少此能力时，请先更新对应主机端。
- 在「核对并回复」中检查目标和正文，点「确认提交」后，主机通过 `session.reply` 再次核对当前请求。**这会向对应助手发送一条人工消息。** 桌面原生权限提示必须在来源电脑确认。手机不会代点桌面授权。
- 若请求已变更或已处理，请刷新。主机重启会使旧令牌失效。送达状态未知时，先打开原会话检查，客户端不会自动重发。收到回执或进入队列后，仍需等待助手执行并检查结果。

## 同步与通知

任务中心在前台为每台选中的主机独立刷新。默认每台读取近 30 天最多 80 条会话，0.2.0 主机端还会保留查询范围内运行中、待处理或排队中的较早任务。归档会话不进入任务中心。对同一主机，运行中或有排队任务时约每 4 秒刷新，其他时候约每 10 秒刷新。离线后逐步延长重试间隔，最长 60 秒。也可以下拉刷新，或对单台主机点「重试」。

在「任务中心 → 主机与通知」中选择需要同步的主机。两个开关分别控制系统显示。

- **灵动岛与锁屏**默认开启。已选主机有任务正在运行、排队或等待确认时，系统显示一条汇总。轻点回到任务中心，长按展开。运行结束后会收起。卡片显示上次同步时间。应用将过期时间设为 45 秒，iOS 可能延迟显示「待刷新」。终端活动另行显示，轻点回到终端。
- **任务通知**需手动允许。首次同步建立基准，后续检测到新审批、异常、断线或任务转为空闲时发送本地提醒，同一台主机同一批次的同类变化合并显示。轻点通知会定位主机和分类，能够匹配单个当前任务时直接打开详情。所有审批仍需在 App 内核对。
- **后台刷新**随任务通知开启。离开 App 后停止前台轮询，向 iOS 申请后台刷新。系统允许时单独读取已选主机的会话列表，发出本地通知并更新已有的实时活动。每次请求设置的最早执行时间为 15 分钟后。iOS 决定实际时间，可能不执行。没有 APNs 推送，锁屏无法保证即时提醒。短暂变化可能漏掉。
- **隐私**　系统卡片和通知隐藏主机名、路径与任务正文。手机保存主机选择、随机通知标识、会话标识摘要和状态，用于重启后比较变化。超过一天的比较基准不再恢复。取消同步会清理相关通知。「任务动态」仅在本次启动的内存中保留最近 100 条记录。

使用 SideStore 安装时，若出现移除扩展的选项，请选择**保留扩展**。主程序和 `MoonshotStatusWidget.appex` 都需要签名。若「主机与通知」提示缺少扩展，请用包含扩展的 IPA 覆盖安装。只在本机打包可运行 `scripts/package-ios.sh /path/to/Release-iphoneos/Moonshot.app target/Moonshot.ipa`，输入必须是无签名的真机 Release 构建。

## 复测

用 `xcrun simctl list devices available` 查看可用模拟器，并将选定设备的标识设为 `SIMULATOR_ID`。先在没有配对资料的模拟器上运行常规测试。

```sh
xcodebuild -project ios/Moonshot.xcodeproj -scheme Moonshot \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO test
```

首次使用测试在已有配对资料时跳过。三主机测试需要单独启动[临时测试环境](../scripts/moonshot-multihost.md)，使用合成数据和本地回复替身。模拟器已经验证三台主机同时在线、相同会话 ID 打开各自的正文，以及目标测试主机收到回复。测试还核对了桌面专属审批没有手机提交入口、任务结束与失败进入动态、单机离线后其余主机仍能打开。真机网络切换、真实模型执行及远端终端需要在对应环境中单独验证。

## 实现索引

| 位置 | 设计要点 |
| --- | --- |
| [TaskCenter](../ios/Moonshot/Core/TaskCenter.swift) · [HostTask](../ios/Moonshot/Core/HostTask.swift) | 每台主机独立连接。任务标识由主机 ID、助手和会话 ID 组成。 |
| [AppStore](../ios/Moonshot/Modules/Redlander/Store/AppStore.swift) · [任务详情](../ios/Moonshot/Shell/TaskReviewView.swift) | 隔离连接状态与会话数据，单独读取审批和结果。 |
| [目录手势](../ios/Moonshot/Modules/Redlander/Views/WorkspaceDrag.swift) · [批量归档](../crates/redlander-agent/src/adapters/workspace_archive.rs) | 拖动仅在本应用和同一主机内生效。主机在写入前重新核对目录和会话状态。 |
| [主机端回复](../crates/redlander-agent/src/adapters/reply.rs) · [通知](../ios/Moonshot/Core/TaskAlerts.swift) | 校验当前请求并拦截重复回复。通知只显示事件类型。 |
| [导航与模块](../ios/Moonshot/Core/LanderModule.swift) | Redlander 管理 AI 会话，Bluelander 管理终端。分布式计算、容器和跨主机文件同步仍在规划中。 |

界面交互参考了 [Happy](https://github.com/slopus/happy) 的跨设备接续、[Home Assistant](https://www.home-assistant.io/dashboards/sections/) 的条件分区、[Blink Shell](https://github.com/blinksh/blink) 的移动终端交互和 [Apple 标签栏指南](https://developer.apple.com/design/human-interface-guidelines/tab-bars)。
