# Moonshot user guide

[Home](../../README.en.md) · [简体中文](../workbench.md) · [Three-host simulator test](#three-host-simulator-test)

## Build the iOS client

Use a Mac with full Xcode, Rust and XcodeGen. Run these commands from the repository root to build the terminal library for both an iPhone and an Apple Silicon simulator. The app targets iOS 17 and later.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
for target in aarch64-apple-ios aarch64-apple-ios-sim; do
  IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --locked --release -p bluelander-mobile --target "$target"
done
(cd ios && xcodegen generate)
open ios/Moonshot.xcodeproj
```

Select the Moonshot scheme and a destination. Install the corresponding iOS runtime for simulator use. For a physical device, configure signing for both the app and its status extension. XcodeGen uses [project.yml](../../ios/project.yml). Keep machine-specific settings in the ignored `ios/LocalSigning.xcconfig`. Scope `IPHONEOS_DEPLOYMENT_TARGET` to the iOS library build to avoid affecting native host builds.

## Pair and select computers

1. **Start an agent.** On a computer with a coding assistant, run `cargo run --locked --release -p redlander-agent -- serve-lan`. The default listener uses port 7890 on all IPv4 interfaces. Use a trusted local network. For a simulator on the same Mac, append `--listen 127.0.0.1:0` to restrict the listener to loopback.
2. **Verify the host.** Copy the link from the terminal to Workbench (工作台). Check the name and fingerprint before confirming. Keep pairing links out of logs and shared messages. If you already operate a relay, see the [Redlander examples](../../deploy/redlander) and `redlander-agent pair --help`.
3. **Select hosts.** Open Task Center (任务中心) and tap **选择主机**. Switch on individual computers or tap **同步全部已配对主机** to include all currently paired computers. Moonshot remembers this selection locally. Turning off sync for a host disconnects it while preserving its pairing and remote tasks.
4. **Distinguish pairing, pinning and filtering.** Pairing saves a connection profile. Pinning changes its order in Workbench. A host filter changes which tasks appear onscreen. To stop syncing a computer, use **主机与通知** in the upper right.

Configure the terminal separately through [Bluelander](../../deploy/bluelander). In Terminal (终端), import a client configuration or use a pairing link from your terminal host. AI and terminal profiles retain separate credentials even if their names match.

## Pick up a task

Use the assistant icons to filter AI Sessions and Task Center. CodeBuddy (purple) and WorkBuddy (green) have separate counts. The host uses its CodeBuddy adapter for WorkBuddy sessions and determines which actions each session allows. The new task menu lists assistants that support session creation.

AI Sessions groups by workspace by default. Use the ellipsis menu to switch to recent updates. Your choice is saved on this phone across hosts and app restarts. Viewing archived sessions keeps that preference intact.

Open the sidebar in the upper left to filter by host and assistant. The counts reflect the other selection, search and current status. Apply the selection using the task count button, or swipe left to discard changes. To clear both filters, tap 重置 and apply.

Tap the conversation title to open the session drawer for that computer. Active tasks appear first, followed by sessions in your preferred grouping. Search by title, assistant or path, or start a session in the current directory.

The **全部** view groups tasks by priority. Each group shows the most recently updated sessions first. Search matches host names, project paths, assistants, titles, previews and current steps.

| Filter | What to do |
| --- | --- |
| 待处理 · Needs attention | Check the source computer, fingerprint, project path and request. Draft an answer or ask for changes. |
| 进行中 · Active | Tap an online task to continue the original conversation. This group includes queued work. |
| 异常 · Issues | Distinguish a task failure from a disconnected host. Open the latest output or reconnect and refresh. |
| 结果 · Results | Inspect idle sessions with no queued prompts. Verify success against the output, changed files or tests. |

In **全部** or **异常**, swipe left on a failed task and confirm **删除**. You can also choose **删除异常任务** in its details. This clears the failure and its alert on this phone across refreshes and restarts. The host keeps the conversation, files and queued prompts. The task reappears when it recovers or fails again. Offline hosts stay visible until you reconnect or stop syncing them.

AI Sessions (AI 会话) keeps the project list and task composer for an individual host. Workbench opens Git changes and files on the current connection. Conversation progress text follows actual steps, tool calls and streaming replies. Reduce Motion or Reduce Transparency turns off the text shimmer.

| Task filters | Clear a failure | Session switcher |
| :---: | :---: | :---: |
| <img src="../images/filters.png" alt="Filter by host and assistant" width="245" /> | <img src="../images/failure-swipe.png" alt="Swipe a failed task to reveal Delete" width="245" /> | <img src="../images/conversations.png" alt="Find and switch conversations on this computer" width="245" /> |

### Collapse folders and move a session

When grouped by workspace, tap a folder heading to collapse or expand it. The list and conversation drawer share this setting per host and full path across restarts. Search temporarily expands matches. Active tasks, pending replies and queued messages remain visible in their own section.

**Quick move** · In the session list or drawer, press and drag a conversation onto another folder heading on the same host. Release when 移到这里 appears. A collapsed destination opens automatically. Tap 撤销 to undo.

If the destination is missing from the list, enter the path manually.

1. Swipe right or long press a conversation and choose 迁移目录. You can also use the ellipsis menu inside a conversation.
2. Check the host, conversation and original path. Pick a recent folder or enter an existing absolute path on the same computer. Tap 迁移.
3. A confirmed move expands the destination. The next prompt uses the new directory. The session ID, history and in-memory draft are preserved. Project files and Git changes stay where they are. Choose the original path to move back.

The host needs a `redlander-agent` build with `session.move`. This works for database-backed Codex and WorkBuddy sessions. Antigravity and file-only records are unsupported. Resolve running, pending or queued work, restore archived sessions and release desktop writer locks first. A stale source path is rejected to avoid overwriting another move.

| Collapse Backup | Move the conversation to Photo Library |
| :---: | :---: |
| <img src="../images/folded.png" alt="Active tasks remain visible above collapsed folders" width="245" /> | <img src="../images/moved.png" alt="The destination expands to show the conversation" width="245" /> |

### Archive a folder

Swipe left on a folder heading, even when collapsed. Tap 归档目录 and check the host, full path and count before confirming. The host includes all assistants in that exact folder, even conversations older than 30 days or hidden by search. Subfolders, other hosts and project files stay untouched.

The host skips running, queued, pending or locked conversations. File-only CodeBuddy records and Antigravity conversations without a configured bridge use Moonshot’s local archive. Tap 撤销 to restore just the conversations confirmed archived in this operation. Refresh after a disconnect to check any unconfirmed changes. The host needs a build with `workspace.archive_preview` and `workspace.set_archived`.

| Swipe a folder heading | Undo the archive |
| :---: | :---: |
| <img src="../images/archiveswipe.png" alt="Swipe left to show the archive action" width="245" /> | <img src="../images/archived.png" alt="Three conversations archived while active ones stay visible" width="245" /> |

### Minimize and resume conversations

Tap the icon beside Back in a conversation to minimize it. A floating button stays visible across Moonshot tabs. Drag it to either edge or adjust its height. The phone remembers the position.

- Tap once to restore a single conversation. With several minimized, choose by title, host and status. Switching from another open conversation automatically minimizes that conversation.
- Long press a single floating button and choose 移出浮窗, or tap × in the list. Remote work continues. Archived sessions and sessions still being created cannot be minimized.
- The button appears only inside Moonshot. Returning tries to restore the last visible message. Drafts, attachments and reading positions stay in memory. After a restart, saved host IDs and session fingerprints bring back shortcuts once a matching session list syncs.

### Start an Antigravity conversation in a workspace

In AI 会话, choose a host, start a new session and select Antigravity. Choose a folder under 工作目录 or enter an absolute path on that host. Leave it blank to omit a workspace. With the desktop bridge, the host looks up the local project, registers the existing folder if needed and checks the binding before sending the prompt. Registration does not create folders, grant trust or reassign old conversations.

The phone keeps the original connection and displays your first message when the host accepts the task. If the result is unclear, refresh the same host before trying again.

### What a phone reply does

- Build iOS 0.2.20 (build 34) and `redlander-agent` 0.2.1 together. Task details allow a response for a pending plan or question when the session is controllable and unarchived and the host supplies a valid `reply_token`. Update older hosts if they lack this capability.
- Tap **核对并回复**, verify the destination and message, then confirm with **确认提交**. The host checks the current request again through `session.reply`. Ordinary text and plan replies send a user-authored message. Native Antigravity answers go to the specific question, without an extra chat message. Native desktop permission prompts still require approval on the source computer.
- Refresh if a request changed or was already handled. Restarting the agent invalidates outstanding tokens. If delivery is uncertain, inspect the original session before retrying. Moonshot does not resend automatically. After a receipt or queue confirmation, check the eventual result separately.

Tap the conversation title to switch threads on the same host. Use the plus button for attachments and shortcuts, or open the model menu for reasoning settings. Each host, assistant and thread keeps a separate in-memory draft. Drafts do not survive app termination.

Choose answers in the conversation or task details. A custom answer replaces a single choice and can supplement multiple selections. Pages retain your choices. If the question has changed, the host is offline or the desktop bridge cannot verify the request, you can still copy your answers.

| Multiple selection | Verify the destination and answers |
| :---: | :---: |
| <img src="../images/agv-options.png" alt="Two selected options on the phone" width="245" /> | <img src="../images/agv-confirm.png" alt="Review answers to all three questions" width="245" /> |

## Sync and notifications

Task Center refreshes each selected host independently while the app is in the foreground. By default, each host returns up to 80 recent sessions from the last 30 days. The 0.2.0 agent can include older running, waiting and queued tasks within the query limit. Archived sessions stay out of Task Center. Hosts with running or queued work refresh about every 4 seconds, others about every 10 seconds. Offline retry intervals increase to a maximum of 60 seconds. Pull to refresh or tap **重试** to retry a single host.

Open **主机与通知** in Task Center to select hosts and configure the two switches.

- **灵动岛与锁屏** enables one aggregate Live Activity by default while selected hosts have running, queued or pending tasks. Tap it to open Task Center or press and hold to expand. The card includes the last sync time. Moonshot requests a stale indicator after 45 seconds, but iOS may delay the update. Terminal activities open the Terminal tab.
- **任务通知** requires explicit permission. The first sync sets a baseline. Further syncs group new requests, failures, disconnections and transitions to idle by host and event type. Tapping a notification selects that host and filter. When a single current task matches, its detail can open directly. Replies require confirmation in the app.
- **Background refresh** is requested when notifications are on. Foreground polling stops when you leave the app. When iOS allows a refresh, Moonshot reads session lists from selected hosts, sends local notifications and updates existing Live Activities. Requests specify a minimum delay of 15 minutes. iOS may defer or skip them. There is no APNs push or guarantee of timely delivery.
- **Privacy**　System surfaces omit host names, paths and task text. The phone stores the host selection, random notification tokens, session identifier hashes and states for comparison across launches. Baselines older than one day are ignored. Deselecting a host clears its notifications. Task Center keeps 100 recent events in memory.

In SideStore, choose **Keep Extensions** if prompted. Sign the app and its embedded `MoonshotStatusWidget.appex`. If **主机与通知** reports a missing extension, reinstall the full IPA. To package an unsigned device build locally, use `scripts/package-ios.sh /path/to/Release-iphoneos/Moonshot.app target/Moonshot.ipa`.

## Run tests

Use `xcrun simctl list devices available` to find the ID of an unpaired simulator. Set `SIMULATOR_ID` to that value, then run the standard suite.

```sh
xcodebuild -project ios/Moonshot.xcodeproj -scheme Moonshot \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO test
```

The first-run UI test skips simulators that already have a pairing. The three-host scenario requires a separate fixture.

### Three-host simulator test

From the repository root, run the [fixture script](../../scripts/moonshot-multihost.py) with Python 3.9 or later.

```sh
cargo build --locked -p redlander-agent
QA=$(mktemp -d /tmp/moonshot-lab-XXXXXX)
echo "$QA"
python3 scripts/moonshot-multihost.py "$QA"
```

Leave the script running. In another terminal at the repository root, set `QA` to the directory printed above and `SIMULATOR_ID` to a disposable, unpaired simulator. Start the test within ten minutes. Keep invitation files and test logs private.

```sh
test -f "$QA/ready" && TEST_RUNNER_MOONSHOT_QA_DIR="$QA" \
  xcodebuild -project ios/Moonshot.xcodeproj -scheme Moonshot \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO -only-testing:MoonshotUITests/MultiHostTests test
```

Stop the fixture with Ctrl+C in its terminal. Each run needs fresh invitations and a clean test profile. The fixture runs three Rust agents on loopback, uses synthetic data and simulates assistant replies locally. The agents retain the local user's file access, so restrict testing to the temporary projects.

Simulator testing has verified three simultaneous connections, separate conversations with identical session IDs and receipt of a phone reply on the intended test host. The full [test scenario](../../ios/MoonshotUITests/MultiHostTests.swift) also verified desktop-only approvals, task completion, errors and switching to another host while one was offline. Verify device network handoffs, real model execution and remote terminal access separately in the intended environment.

## Implementation map

| Source | Design |
| --- | --- |
| [TaskCenter](../../ios/Moonshot/Core/TaskCenter.swift) · [HostTask](../../ios/Moonshot/Core/HostTask.swift) | Connections are independent. Each task combines host ID, assistant and session ID. |
| [AppStore](../../ios/Moonshot/Modules/Redlander/Store/AppStore.swift) · [Task review](../../ios/Moonshot/Shell/TaskReviewView.swift) | Keep connection state separate and inspect requests or results without changing the conversation subscription. |
| [Drag and drop](../../ios/Moonshot/Modules/Redlander/Views/WorkspaceDrag.swift) · [Folder archive](../../crates/redlander-agent/src/adapters/workspace_archive.rs) | A drag stays in the app on a single host. The host rechecks the directory and state before each write. |
| [Host replies](../../crates/redlander-agent/src/adapters/reply.rs) · [Alerts](../../ios/Moonshot/Core/TaskAlerts.swift) | Check the current request, reject duplicates and disclose only the event type in notifications. |
| [Modules and navigation](../../ios/Moonshot/Core/LanderModule.swift) | Redlander handles assistants and Bluelander handles terminals. Distributed compute, containers and cross-host file sync are planned. |

Interaction references include [Happy](https://github.com/slopus/happy) for cross-device handoff, [Home Assistant](https://www.home-assistant.io/dashboards/sections/) for conditional sections, [Blink Shell](https://github.com/blinksh/blink) for mobile terminals and [Apple’s tab bar guidance](https://developer.apple.com/design/human-interface-guidelines/tab-bars).
