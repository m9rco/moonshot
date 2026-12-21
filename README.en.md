<p align="center">
  <img src="ios/Moonshot/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="156" height="156" alt="Moonshot" />
</p>

<h1 align="center">Moonshot</h1>

<p align="center">
  <strong>AI coding sessions and remote terminals on your iPhone</strong><br />
  Codex · Antigravity · CodeBuddy · WorkBuddy · tmux
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong> · <a href="docs/workbench.md">使用指南</a> · <a href="docs/en/workbench.md">User guide</a>
</p>

<p align="center">
  <a href="https://github.com/m9rco/moonshot/actions/workflows/ci.yml"><img src="https://github.com/m9rco/moonshot/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="docs/en/workbench.md"><img src="https://img.shields.io/badge/Docs-ZH%20%7C%20EN-0891b2" alt="Docs ZH / EN" /></a>
  <a href="ios/project.yml"><img src="https://img.shields.io/badge/App-0.2.12%20%2826%29-e94b28" alt="App 0.2.12 (26)" /></a>
  <a href="ios/Moonshot"><img src="https://img.shields.io/badge/iOS-17%2B-24292f?logo=apple" alt="iOS 17+" /></a>
  <a href="Cargo.toml"><img src="https://img.shields.io/badge/Rust-2024-24292f?logo=rust" alt="Rust edition 2024" /></a>
</p>

---

**Moonshot** brings Codex, Antigravity, CodeBuddy and WorkBuddy sessions from multiple computers to your iPhone. Identify each assistant by its icon, review pending plans and failures, and pick up the original conversation on the computer that owns it.

| Task Center | Review a plan | Resume a session |
| :---: | :---: | :---: |
| <img src="docs/images/center.png" width="240" alt="Tasks from selected hosts" /> | <img src="docs/images/approval.png" width="240" alt="Plan and reply draft" /> | <img src="docs/images/handoff.png" width="240" alt="Conversation on the source host" /> |

<details>
<summary>Minimize conversations and switch hosts</summary>

| Floating conversation | Choose a conversation | Resume with your draft |
| :---: | :---: | :---: |
| <img src="docs/images/floating.png" width="240" alt="A minimized conversation above Task Center" /> | <img src="docs/images/switcher.png" width="240" alt="Two conversations on different hosts" /> | <img src="docs/images/returned.png" width="240" alt="Restored office conversation with the unsent draft" /> |

</details>

<details>
<summary>Dynamic Island, Lock Screen and notification banners</summary>

| Dynamic Island | Lock Screen | Local alert |
| :---: | :---: | :---: |
| <img src="docs/images/expanded.png" width="240" alt="Expanded task counts" /> | <img src="docs/images/lock.png" width="240" alt="Live Activity on first use" /> | <img src="docs/images/banner.png" width="240" alt="Notification without task details" /> |

</details>

*iOS Simulator screenshots with synthetic tasks. The app interface is in Chinese.*

## Find your way around

| Tab | What you can do |
| --- | --- |
| **Workbench · 工作台** | Paste a pairing link, pin hosts and inspect Git changes or files in the current project. |
| **Task Center · 任务中心** | Filter by host or project, review requests and check results. Swipe left to clear a failure while keeping the original conversation on its host. |
| **AI Sessions · AI 会话** | Start a task in a workspace and answer Antigravity questions on iPhone. Drag conversations between folders, swipe to archive and resume from the floating switcher. |
| **Terminal · 终端** | Connect to tmux over SSH, search sessions, create new ones or switch between them. The terminal uses its own connection settings. |

## Connect your first computer

Build the iOS client using the [user guide](docs/en/workbench.md). On a computer with Rust installed, run the following from the repository root on a trusted local network.

```sh
cargo run --locked --release -p redlander-agent -- serve-lan
```

1. Keep the agent running. Copy the one-time link to the iPhone and tap **粘贴配对链接** in Workbench. Compare the fingerprint with the one on the computer before confirming.
2. Repeat for each computer. In Task Center, tap **选择主机** to select the hosts to sync. Use **主机与通知** to change the selection later.
3. Open **待处理** to check the destination and request. Supported plans and questions require your confirmation before Moonshot sends a reply. Desktop permission prompts still require action on the source computer.

> **Dynamic Island and notifications**　Keep the status extension when installing with SideStore. Open **主机与通知** in Task Center. Live Activities show only counts and freshness. Enable notifications to receive local alerts and request occasional background refreshes. iOS controls timing. [Details](docs/en/workbench.md#sync-and-notifications)

## Build and test

- [iOS builds, usage and troubleshooting](docs/en/workbench.md) · [Three-host simulator setup](docs/en/workbench.md#three-host-simulator-test)
- [iOS client](ios/Moonshot) · [Rust workspace](Cargo.toml) · [CI workflow](.github/workflows/ci.yml)

```sh
cargo fmt --all -- --check
cargo test --locked --workspace
cargo clippy --locked --workspace --all-targets -- -D warnings
```

## Repository layout

| Module | Responsibility |
| --- | --- |
| [Redlander](crates/redlander-agent) | AI host agent, [end-to-end encryption protocol](crates/redlander-core) and [optional relay](crates/redlander-center) |
| [Bluelander](crates/bluelander-host) | tmux host service and [Rust static library for iOS](crates/bluelander-mobile) |
| [Moonshot](ios/Moonshot) | Native SwiftUI interface, [multi-host sync](ios/Moonshot/Core/TaskCenter.swift) and [pairing routes](ios/Moonshot/Core/MoonshotRouter.swift) |
