//! Change only the workspace metadata of a known, idle thread. No files or messages move.
use super::{AgentManager, codebuddy, codex};
use anyhow::{Result, bail, ensure};
use redlander_core::protocol::{
    AgentKind, AgentSession, SessionDetail, SessionMoveParams, SessionSendParams, SessionStatus,
};
use std::{
    collections::HashMap,
    path::Path,
    sync::{Arc, Weak},
};
use tokio::sync::{Mutex, OwnedMutexGuard};

type Key = (AgentKind, String);

/// Serialize the check-and-change operation with queue pops, dispatch and archive for this thread.
/// No global guard is held across disk, network or process work.
#[derive(Default)]
pub(super) struct Operations(Mutex<HashMap<Key, Weak<Mutex<()>>>>);

impl Operations {
    pub(super) async fn lock(&self, agent: AgentKind, id: &str) -> OwnedMutexGuard<()> {
        let gate = {
            let mut gates = self.0.lock().await;
            gates.retain(|_, gate| gate.strong_count() > 0);
            let entry = gates.entry((agent, id.to_owned())).or_default();
            entry.upgrade().unwrap_or_else(|| {
                let gate = Arc::new(Mutex::new(()));
                *entry = Arc::downgrade(&gate);
                gate
            })
        };
        gate.lock_owned().await
    }
}

fn destination_path(expected: &str, destination: &str) -> Result<String> {
    ensure!(
        !destination.is_empty()
            && destination.len() <= 4096
            && !destination.chars().any(char::is_control),
        "目标目录无效"
    );
    let path = Path::new(destination);
    ensure!(path.is_absolute(), "请输入主机上的绝对路径");
    ensure!(path.is_dir(), "目标目录不存在或无法访问");
    ensure!(std::fs::read_dir(path).is_ok(), "目标目录不可读");
    let canonical = std::fs::canonicalize(path)?;
    ensure!(
        destination != expected
            && (expected.is_empty()
                || std::fs::canonicalize(expected).ok().as_ref() != Some(&canonical)),
        "请选择其他目录"
    );
    // Keep the user's spelling (including aliases and Windows drive paths) for grouping.
    Ok(destination.to_owned())
}

fn check_session(p: &SessionMoveParams, detail: &SessionDetail) -> Result<()> {
    let session = &detail.session;
    ensure!(
        session.agent == p.agent && session.id == p.session_id,
        "会话不匹配，请刷新列表"
    );
    ensure!(
        session.cwd == p.expected_cwd,
        "工作目录已变化，请刷新后重试"
    );
    ensure!(!session.archived, "请先恢复已归档的会话");
    ensure!(
        matches!(session.status, SessionStatus::Idle | SessionStatus::Error)
            && !detail
                .pending_interaction
                .as_ref()
                .is_some_and(|i| i.pending)
            && session.queued_count == 0
            && detail.queued_prompts.is_empty(),
        "请先完成运行、处理待回复事项和队列"
    );
    ensure!(
        session.agent == AgentKind::Codex
            || (session.agent == AgentKind::Codebuddy
                && session.source.as_deref() == Some("workbuddy")),
        "此会话不支持迁移工作目录"
    );
    Ok(())
}

impl AgentManager {
    /// An older phone can still be displaying the old workspace after another client moved it.
    pub(super) async fn check_send_workspace(&self, p: &SessionSendParams) -> Result<()> {
        if p.agent != AgentKind::Agv
            && !p.session_id.starts_with("pending-")
            && let Some(cwd) = p.cwd.as_deref().filter(|cwd| !cwd.is_empty())
        {
            let current = self.get_session(p.agent, &p.session_id, 1).await?.session;
            ensure!(
                current.cwd.is_empty() || current.cwd == cwd,
                "工作目录已变化，请刷新会话后再发送"
            );
        }
        Ok(())
    }

    pub async fn move_session(&self, p: SessionMoveParams) -> Result<AgentSession> {
        ensure!(
            !p.session_id.is_empty()
                && p.session_id.len() <= 512
                && !p.session_id.starts_with("pending-")
                && !p.session_id.contains(['/', '\\', '\0'])
                && !matches!(p.session_id.as_str(), "." | ".."),
            "会话标识无效"
        );
        ensure!(
            p.agent != AgentKind::Agv,
            "Antigravity 不支持迁移现有会话的工作目录"
        );
        let operation = self.operations.lock(p.agent, &p.session_id).await;
        let detail = self.get_session(p.agent, &p.session_id, 150).await?;
        check_session(&p, &detail)?;
        ensure!(
            self.merged_queue(p.agent, &p.session_id).await.is_empty(),
            "请先处理排队中的消息"
        );
        if p.agent == AgentKind::Codebuddy {
            ensure!(
                !self
                    .live_codebuddy_inputs
                    .lock()
                    .await
                    .contains_key(&p.session_id),
                "WorkBuddy 仍在运行，请稍后重试"
            );
        }
        let mut session = detail.session;
        // Retain the guard if the client disconnects while SQLite is writing.
        session.cwd = tokio::task::spawn_blocking(move || -> Result<String> {
            let _operation = operation;
            let cwd = destination_path(&p.expected_cwd, &p.destination)?;
            match p.agent {
                AgentKind::Codex => {
                    ensure!(
                        !codex::has_active_writer_lock(&p.session_id),
                        "请先在电脑端关闭正在使用此会话的窗口"
                    );
                    codex::move_workspace(&p.session_id, &p.expected_cwd, &cwd)?;
                }
                AgentKind::Codebuddy => {
                    codebuddy::move_workspace(&p.session_id, &p.expected_cwd, &cwd)?
                }
                AgentKind::Agv => bail!("此助手不支持迁移工作目录"),
            }
            Ok(cwd)
        })
        .await??;
        *self.workspaces_cache.lock().await = None;
        Ok(session)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn validate_source_identity_and_busy_state() {
        let mut p = SessionMoveParams {
            agent: AgentKind::Codex,
            session_id: "s".into(),
            expected_cwd: "/a".into(),
            destination: "/b".into(),
        };
        let mut d: SessionDetail = serde_json::from_value(json!({
            "session": {"id":"s","agent":"codex","cwd":"/a","status":"idle","title":"a",
                        "preview":"","updated_at_ms":1,"message_count":1,"controllable":true},
            "entries":[]
        }))
        .unwrap();
        check_session(&p, &d).unwrap();
        for status in [SessionStatus::Running, SessionStatus::WaitingInput] {
            d.session.status = status;
            assert!(check_session(&p, &d).is_err());
        }
        d.session.status = SessionStatus::Idle;
        d.session.queued_count = 1;
        assert!(check_session(&p, &d).is_err());
        d.session.queued_count = 0;
        d.session.archived = true;
        assert!(check_session(&p, &d).is_err());
        d.session.archived = false;
        d.session.cwd = "/other".into();
        assert!(check_session(&p, &d).is_err());
        d.session.cwd = "/a".into();
        p.agent = AgentKind::Codebuddy;
        assert!(check_session(&p, &d).is_err());
        d.session.agent = p.agent;
        assert!(check_session(&p, &d).is_err());
        d.session.source = Some("workbuddy".into());
        check_session(&p, &d).unwrap();
    }

    #[test]
    fn accepts_existing_absolute_directory_and_rejects_alias_or_file() {
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let dest = root.join("test #1");
        let file = root.join("file");
        std::fs::create_dir_all(&dest).unwrap();
        std::fs::write(&file, "").unwrap();
        let cwd = root.to_str().unwrap();
        let target = dest.to_str().unwrap();
        assert_eq!(destination_path(cwd, target).unwrap(), target);
        for path in [
            ".",
            "",
            "relative",
            file.to_str().unwrap(),
            cwd,
            root.join("missing").to_str().unwrap(),
            dest.join("..").to_str().unwrap(),
        ] {
            assert!(destination_path(cwd, path).is_err());
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn session_operations_share_one_gate_only_for_same_provider_and_thread() {
        let gates = Operations::default();
        let held = gates.lock(AgentKind::Codex, "s").await;
        let _other = gates.lock(AgentKind::Codebuddy, "s").await;
        let _next = gates.lock(AgentKind::Codex, "t").await;
        let gate = gates.0.lock().await[&(AgentKind::Codex, "s".into())]
            .upgrade()
            .unwrap();
        assert!(gate.try_lock().is_err());
        drop(held);
        assert!(gate.try_lock().is_ok());
    }
}
