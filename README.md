<p align="center">
  <img src="ios/Moonshot/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="156" height="156" alt="Moonshot" />
</p>

<h1 align="center">Moonshot</h1>

<p align="center">
  <strong>AI coding sessions and remote terminals on your iPhone</strong><br />
  流浪计划 · 在手机上接手多台电脑的 AI 任务和终端会话
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a> · <a href="docs/workbench.md">使用指南</a> · <a href="docs/en/workbench.md">User guide</a>
</p>

<p align="center">
  <a href="https://github.com/m9rco/moonshot/actions/workflows/ci.yml"><img src="https://github.com/m9rco/moonshot/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="docs/workbench.md"><img src="https://img.shields.io/badge/Docs-ZH%20%7C%20EN-0891b2" alt="Docs ZH / EN" /></a>
  <a href="ios/project.yml"><img src="https://img.shields.io/badge/App-0.2.18%20%2832%29-e94b28" alt="App 0.2.18 (32)" /></a>
  <a href="ios/Moonshot"><img src="https://img.shields.io/badge/iOS-17%2B-24292f?logo=apple" alt="iOS 17+" /></a>
  <a href="Cargo.toml"><img src="https://img.shields.io/badge/Rust-2024-24292f?logo=rust" alt="Rust edition 2024" /></a>
</p>

---

**Moonshot** 把多台电脑上的 Codex、Antigravity、CodeBuddy 和 WorkBuddy 会话汇集到 iPhone。打开任务中心，按助手图标认出会话来源，查看待回复的计划和出错的任务，再回到对应电脑上的原会话继续工作。

| 多主机任务中心 | 核对计划 | 接手原会话 |
| :---: | :---: | :---: |
| <img src="docs/images/center.png" width="240" alt="选中主机的任务列表" /> | <img src="docs/images/approval.png" width="240" alt="计划和回复草稿" /> | <img src="docs/images/handoff.png" width="240" alt="来源主机上的会话" /> |

<details>
<summary>查看会话浮窗与跨主机切换</summary>

| 收起到浮窗 | 选择会话 | 带着草稿回来 |
| :---: | :---: | :---: |
| <img src="docs/images/floating.png" width="240" alt="收起对话后继续看任务中心" /> | <img src="docs/images/switcher.png" width="240" alt="在办公室和服务器上选择会话" /> | <img src="docs/images/returned.png" width="240" alt="恢复办公室会话和未发送的草稿" /> |

</details>

<details>
<summary>查看灵动岛、锁屏与通知横幅</summary>

| 灵动岛展开 | 锁屏实时活动 | 结果通知 |
| :---: | :---: | :---: |
| <img src="docs/images/expanded.png" width="240" alt="展开后查看任务计数" /> | <img src="docs/images/lock.png" width="240" alt="首次允许锁屏实时活动" /> | <img src="docs/images/banner.png" width="240" alt="隐藏主机和任务的结果提醒" /> |

</details>

*截图来自 iOS 模拟器，使用合成任务。*

## 从哪里开始

| 页面 | 可以做什么 |
| --- | --- |
| **工作台** | 粘贴配对链接，置顶常用主机，查看当前项目的 Git 变更和文件。 |
| **任务中心** | 按主机和项目筛选，统一处理审批、异常和结果。左滑删除本次异常，保留主机原会话。 |
| **AI 会话** | 选择工作区新建任务，直接回答 Antigravity 的单选和多选题。支持拖动迁移、整目录归档和浮窗切换。 |
| **终端** | 通过 SSH 接入 tmux，查找、新建和切换会话。终端使用独立的连接配置。 |

## 连接第一台电脑

先按[使用指南](docs/workbench.md)构建 iOS 客户端。在安装了 Rust 的电脑上，从仓库根目录启动主机服务。下例适用于受信任的局域网。

```sh
cargo run --locked --release -p redlander-agent -- serve-lan
```

1. 保持服务运行，将终端里的一次性链接复制到 iPhone。在「工作台」轻点「粘贴配对链接」，核对电脑显示的指纹后确认。
2. 为其他电脑重复配对。进入「任务中心」→「选择主机」，勾选需要同步的主机。以后可从右上角「主机与通知」调整。
3. 打开「待处理」核对目标和请求。支持手机回复的计划或问题需要你确认后才会发出。需要桌面授权的操作仍须在来源电脑处理。

> **灵动岛与通知**　用 SideStore 安装时保留状态扩展。进入「任务中心 → 主机与通知」，可分别设置灵动岛和任务通知。锁屏仅显示数量、状态和时间。打开通知后会申请后台刷新，具体时间由 iOS 决定。[查看说明](docs/workbench.md#同步与通知)

## 构建与验证

- [iOS 构建、使用和故障排查](docs/workbench.md) · [本机三主机联调](scripts/moonshot-multihost.md)
- [iOS 客户端](ios/Moonshot) · [Rust 工作区](Cargo.toml) · [持续集成](.github/workflows/ci.yml)

```sh
cargo fmt --all -- --check
cargo test --locked --workspace
cargo clippy --locked --workspace --all-targets -- -D warnings
```

## 项目结构

| 模块 | 职责 |
| --- | --- |
| [Redlander](crates/redlander-agent) | AI 主机服务、[端到端加密协议](crates/redlander-core)与[可选中继](crates/redlander-center) |
| [Bluelander](crates/bluelander-host) | tmux 终端主机服务与 [iOS 端 Rust 静态库](crates/bluelander-mobile) |
| [Moonshot](ios/Moonshot) | 原生 SwiftUI 界面、[多主机同步](ios/Moonshot/Core/TaskCenter.swift)和[设备配对路由](ios/Moonshot/Core/MoonshotRouter.swift) |
