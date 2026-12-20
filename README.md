# Moonshot（流浪计划）

Unified, end-to-end encrypted multi-**Lander** iOS & Rust remote control platform.

Moonshot merges **Redlander** (AI Coding Agents) and **Bluelander** (encrypted tmux Terminal, formerly `tmux-link`, re-themed in Ocean Blue) into a single pluggable iOS app and Rust monorepo, with a color-coded **Lander Registry** ready for future Landers.

## Color-Coded Landers

| Lander | Color | Role | Status |
|---|---|---|---|
| **Redlander** | Crimson `#E14B32` | Remote control for local Codex, Antigravity (AGV), and CodeBuddy sessions | Active |
| **Bluelander** | Ocean Blue `#0EA5E9` | mTLS + SSH-pinned tmux terminal with new-session creation, grouped sidebar & instant network-switch reconnect | Active |
| **Greenlander** | Emerald `#10B981` | Braid mesh & multi-node GPU/compute orchestration | Planned slot |
| **Amberlander** | Amber `#F59E0B` | Remote services, Docker containers & log streams | Planned slot |
| **Violetlander** | Violet `#8B5CF6` | Cross-host workspace explorer & clipboard sync | Planned slot |

## Monorepo Layout

- `crates/redlander-core`, `crates/redlander-agent`, `crates/redlander-center` — Redlander E2E protocol, host daemon, and zero-knowledge relay
- `crates/bluelander-host` — Bluelander (`tmux-link`-compatible) SSH forced-command agent & mTLS relay
- `crates/bluelander-mobile` — Rust FFI static library (`libbluelander_mobile.a`) linked into Moonshot iOS
- `ios/Moonshot/` — Unified iOS app (`dev.moonshot.mobile`) with `LanderRegistry`, unified URL router (`moonshot://`, `redlander://`, `tmuxlink://`), and modular `Modules/Redlander` + `Modules/Bluelander`
- `scripts/publish-sidestore.sh` — Builds unsigned Release `Moonshot.ipa` and publishes to a self-hosted SideStore source

## Development

```bash
# 1. Verify all Rust crates
cargo fmt --all -- --check
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings

# 2. Build iOS arm64 Rust library & generate Xcode project
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  IPHONEOS_DEPLOYMENT_TARGET=17.0 \
  cargo build --locked -p bluelander-mobile --release --target aarch64-apple-ios
(cd ios && xcodegen generate)
```
