# 本机三主机联调

在 macOS 仓库根目录执行以下命令。需要 Python 3.9 或更高版本。请使用独立的未配对 iOS 模拟器，连接时只确认本次生成的三个测试身份。

```sh
cargo build --locked -p redlander-agent
QA=$(mktemp -d /tmp/moonshot-lab-XXXXXX)
echo "$QA"
python3 scripts/moonshot-multihost.py "$QA"
```

脚本在前台运行。另开终端，将 `QA` 设为上面输出的目录。看到 `ready` 文件后，选择自动化或手动测试，在 10 分钟内完成配对。配对链接仅能使用一次，切换测试方式需重启测试环境。

## 自动化测试

先按[构建说明](../docs/workbench.md)生成 Xcode 工程并编译模拟器使用的 Rust 库。将 `SIMULATOR_ID` 设为未配对的独立模拟器标识，在仓库根目录运行[三主机界面测试](../ios/MoonshotUITests/MultiHostTests.swift)。

```sh
test -f "$QA/ready" && TEST_RUNNER_MOONSHOT_QA_DIR="$QA" \
  xcodebuild -project ios/Moonshot.xcodeproj -scheme Moonshot \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO -only-testing:MoonshotUITests/MultiHostTests test
```

测试自动配对三台主机、选择同步范围、核对来源并触发模拟回复、任务完成、失败和断线。异常任务先从详情页取消删除，再左滑确认删除。切换分组后核对异常和动态均已清除，原主机的离线提示仍会出现。测试结束后，回到脚本所在的终端按 Ctrl+C 停止服务。请勿公开带配对信息的测试日志。

### 目录折叠与迁移

使用另一个空目录和未配对的模拟器运行[工作区测试](../ios/MoonshotUITests/WorkspaceMoveTests.swift)。先启动专用测试服务，仅模拟「家里」。

```sh
QA=$(mktemp -d /tmp/moonshot-lab-XXXXXX)
echo "$QA"
MOONSHOT_QA_MOVE=1 python3 scripts/moonshot-multihost.py "$QA"
```

另开终端，将 `QA` 设为新输出的目录。测试会折叠 `Backup`，重启后再展开，把「整理相册」移入已折叠的 `Photo Library`，再重启并核对历史消息。模拟 Codex 仅在原会话的数据库目录和子进程实际工作目录均为目标目录，且收到固定文本 `Check42` 时生成 `move.verified`。

```sh
test -f "$QA/move.ready" && TEST_RUNNER_MOONSHOT_QA_MOVE_DIR="$QA" \
  xcodebuild -project ios/Moonshot.xcodeproj -scheme Moonshot \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO -only-testing:MoonshotUITests/WorkspaceMoveTests test
```

可在 xcresult 中查看 `folded`、`moveform`、`moved` 三张截图。结束后在服务终端按 Ctrl+C 清理测试数据。

### 拖动迁移、左滑归档与撤销

使用新的空目录和未配对的独立模拟器运行[手势测试](../ios/MoonshotUITests/WorkspaceGestureTests.swift)。在仓库根目录启动单主机服务。

```sh
QA=$(mktemp -d /tmp/moonshot-lab-XXXXXX)
echo "$QA"
MOONSHOT_QA_MOVE=1 MOONSHOT_QA_GESTURES=1 python3 scripts/moonshot-multihost.py "$QA"
```

另开终端，将 `QA` 设为刚输出的目录。在 Xcode 工程包含新测试文件后运行以下命令。

```sh
test -f "$QA/ready" && test -f "$QA/gesture.ready" && TEST_RUNNER_MOONSHOT_QA_GESTURES_DIR="$QA" \
  xcodebuild -project ios/Moonshot.xcodeproj -scheme Moonshot \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO -only-testing:MoonshotUITests/WorkspaceGestureTests test
```

如需在左侧抽屉里验证相同操作，重新启动一组干净的模拟器和测试主机，在上面的 xcodebuild 命令前增加环境变量 `TEST_RUNNER_MOONSHOT_QA_GESTURES_DRAWER=1`。关闭抽屉后还会检查当前对话显示的新路径。

测试将「整理相册」从 `Backup` 拖到已折叠的 `Photo Library`，核对自动展开，再左滑目录、确认归档并撤销。服务通过独立的只读 SQLite 连接核对每一步，依次写入以下回执。

|回执|预期|
|---|---|
|`gesture.moved`|仅「整理相册」的工作目录改变|
|`gesture.archived`|目标目录内两条可见空闲会话和一条 31 天前的空闲会话归档，运行中的会话、子目录和此前已归档的记录保持原样|
|`gesture.restored`|仅恢复本次归档的三条会话，保留迁移结果|

界面同时核对运行中的 Codex 会话和等待中的 AGV 会话仍在列表。可在 xcresult 中查看 `dragmoved`、`archiveswipe`、`archiveconfirm`、`archived`、`restored`。结束后在服务终端按 Ctrl+C 清理测试数据。

### Antigravity 工作区和原生答题

用本地回环替身启动单主机测试。项目服务初始为空，创建回执比 SQLite 和会话记录早两秒。测试不会调用真实助手。

```sh
QA=$(mktemp -d /tmp/moonshot-lab-XXXXXX)
echo "$QA"
MOONSHOT_QA_MOVE=1 MOONSHOT_QA_AGV=1 python3 scripts/moonshot-multihost.py "$QA"
```

另开终端，将 `QA` 设为上述目录，使用未配对的独立模拟器。

```sh
test -f "$QA/ready" && TEST_RUNNER_MOONSHOT_QA_AGV_DIR="$QA" \
  xcodebuild -project ios/Moonshot.xcodeproj -scheme Moonshot \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO -only-testing:MoonshotUITests/AntigravitySessionTests test
```

测试选择带空格的目录，核对主机和首条消息，回答三题并返回上一题检查多选。仅在点确认后，替身才应收到指定会话和步骤的选项编号。检查 `agv.project`、`agv.created`、`agv.indexed`、`agv.answered`，不应出现 `agv.invalid`。完成后按 Ctrl+C 停止服务。

### 灵动岛与通知栏

选用支持灵动岛的独立 iPhone 模拟器，在上面的 xcodebuild 前同时设置 `TEST_RUNNER_MOONSHOT_QA_SYSTEM_UI=1`。测试会在这台测试模拟器上允许本地通知，进入主屏、长按灵动岛、下拉通知中心，再轻点回到任务中心。另设 `TEST_RUNNER_MOONSHOT_QA_STALENESS=1` 会多等 125 秒并截取过期状态。收到家里的结果通知后，轻点横幅应打开家里的任务详情。可在 xcresult 中查看 `island`、`expanded`、`lock`、`stale`、`banner`、`target` 附件。系统界面使用简体中文或英文，保持模拟器解锁。

## 手动测试

在工作台粘贴 `home.invite`、`office.invite`、`server.invite` 中的链接，逐台确认配对。在「任务中心」→「选择主机」打开全部三台主机的同步。可用 `pbcopy < "$QA/home.invite"` 复制第一条链接。链接包含配对码，请勿打印或分享，手动测试后清空剪贴板。

每个主机都运行本仓库的 `redlander-agent serve-lan`，只监听 `127.0.0.1` 的临时端口，使用独立的 HOME、身份和合成会话。Codex 在临时目录中由测试脚本模拟，只为已有会话写入固定应答，其他模型 CLI 已被禁用。主机进程仍有本机用户的文件权限，请只测试这些临时项目。这里不验证公网连接、真实模型执行或系统后台推送。

|主机|进行中 · Codex shared|空闲结果 · Codex result|额外会话|
|---|---|---|---|
|家里 · home|检查家庭备份|整理相册|AGV desktop「查看备份报告」等待电脑端确认|
|办公室 · office|审阅合并请求|生成周报|Codex plan「确认上线计划」可在手机回复|
|服务器 · server|排查服务延迟|汇总访问日志|Codex failed「检查部署健康」显示失败|

依次打开三个 `shared`，核对正文开头分别为「家里已检查」「办公室已检查」「服务器已检查」。在办公室回复计划后，只有对应会话出现「办公室已收到手机回复。」，目录中只有 `office.replied` 这一份回复回执。未发送的建议或本地草稿不应产生回执。

打开任务中心左上角的筛选抽屉，选择办公室和 Codex，先关闭再确认，核对取消和应用的区别。重置后，在办公室会话输入草稿，分别收起办公室和服务器的 `shared`。从工作台点浮窗选择办公室，核对正文和草稿。点会话标题打开抽屉，搜索 Codex，切到「生成周报」再切回来，草稿应还在。再点浮窗切到服务器，确认办公室对话自动收起，服务器输入框没有办公室草稿。拖动浮窗换边后重启应用，等主机列表同步，核对浮窗位置和原会话，草稿此时应为空。

以下示例每次只执行一条。在对应回执出现后刷新任务中心，确认其他主机保持原样。建议在启动后 10 分钟内完成，之后测试记录可能因长时间无更新显示空闲。

|命令|回执|预期|
|---|---|---|
|`touch "$QA/home.finish"`|`home.finished`|家里的 shared 转为空闲，结果为「家里已完成检查，测试结果已保存。」|
|`touch "$QA/server.fail"`|`server.failed`|服务器的 shared 转为失败，观察异常提醒|
|`touch "$QA/server.stop"`|`server.stopped`|服务器离线，其他两台可用|
|`touch "$QA/stop"`|前台进程退出|关闭所有测试服务，并清理身份、日志、数据库和邀请文件|

也可在前台按 Ctrl+C 停止。退出后仅留控制文件和空回执。需要重测时，创建新的空目录并从测试模拟器移除旧测试配置。
