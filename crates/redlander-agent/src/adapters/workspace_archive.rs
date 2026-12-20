//! Folder actions must never call the single-session cancellation path.
use super::{
    AgentManager, agv, archive_store_key, codebuddy, codex, read_local_archived_set,
    update_local_archived_set,
};
use anyhow::{Result, ensure};
use redlander_core::protocol::{
    AgentKind, SessionTargetParams as Target, WorkspaceArchiveParams, WorkspaceArchivePreview,
    WorkspaceArchiveResult,
};
use std::{collections::HashSet, sync::Arc};

/// Lightweight native metadata, never a list of full conversations.
pub(super) struct Member {
    pub target: Target,
    pub archived: bool,
    pub busy: bool,
    pub local_only: bool,
}

impl Member {
    pub(super) fn new(agent: AgentKind, id: String, archived: bool, busy: bool) -> Self {
        Self {
            target: Target {
                agent,
                session_id: id,
            },
            archived,
            busy,
            local_only: false,
        }
    }
}

fn validate_cwd(cwd: &str) -> Result<()> {
    ensure!(
        !cwd.trim().is_empty() && cwd.len() <= 4096 && !cwd.chars().any(char::is_control),
        "请选择有效的工作目录"
    );
    Ok(())
}

pub(super) fn valid_id(id: &str) -> bool {
    !id.trim().is_empty()
        && id.len() <= 512
        && id.trim() == id
        && !id.chars().any(char::is_control)
        && !id.starts_with("pending-")
        && !id.contains(['/', '\\', '\0'])
        && !matches!(id, "." | "..")
}

fn preview(
    cwd: String,
    members: Vec<Member>,
    local: &HashSet<String>,
    busy: &HashSet<Target>,
) -> WorkspaceArchivePreview {
    let mut targets = Vec::new();
    let mut skipped = 0;
    let mut seen = HashSet::new();
    for member in members {
        let target = member.target;
        if member.archived
            || local.contains(&archive_store_key(target.agent, &target.session_id))
            || !seen.insert(target.clone())
        {
            continue;
        }
        if member.busy || busy.contains(&target) || !valid_id(&target.session_id) {
            skipped += 1;
        } else {
            targets.push(target);
        }
    }
    targets.sort_unstable_by(|a, b| {
        (a.agent.as_str(), &a.session_id).cmp(&(b.agent.as_str(), &b.session_id))
    });
    WorkspaceArchivePreview {
        cwd,
        targets,
        skipped,
    }
}

impl AgentManager {
    async fn busy_archive_targets(&self) -> HashSet<Target> {
        let mut busy: HashSet<_> = self.active_runs.lock().await.keys().cloned().collect();
        busy.extend(
            self.prompt_queues
                .lock()
                .await
                .iter()
                .filter(|(_, q)| !q.is_empty())
                .map(|(key, _)| key.clone()),
        );
        busy.extend(
            self.live_codebuddy_inputs
                .lock()
                .await
                .keys()
                .map(|id| (AgentKind::Codebuddy, id.clone())),
        );
        busy.into_iter()
            .map(|(agent, session_id)| Target { agent, session_id })
            .collect()
    }

    pub async fn workspace_archive_preview(&self, cwd: String) -> Result<WorkspaceArchivePreview> {
        validate_cwd(&cwd)?;
        let meta = agv::fetch_conversation_meta_map().await;
        let (cwd, mut members, local, meta) = tokio::task::spawn_blocking(move || -> Result<_> {
            // No recent-session limit, age cutoff, client search or assistant filter.
            let mut members = codex::workspace_members(&cwd, None)?;
            members.extend(agv::workspace_members(&cwd, None, &meta)?);
            members.extend(codebuddy::workspace_members(&cwd, None)?);
            Ok((cwd, members, read_local_archived_set()?, meta))
        })
        .await??;
        // ListConversations is capped. Resolve older AGV rows by ID before
        // counting them, so an already archived conversation never enters undo.
        let mut unknown = members.iter_mut().filter(|m| {
            m.target.agent == AgentKind::Agv
                && !m.local_only
                && !meta.contains_key(&m.target.session_id)
                && valid_id(&m.target.session_id)
        });
        loop {
            let mut jobs = Vec::new();
            for member in unknown.by_ref().take(16) {
                let id = member.target.session_id.clone();
                jobs.push((
                    member,
                    tokio::spawn(async move { agv::fetch_conversation_meta(&id).await }),
                ));
            }
            if jobs.is_empty() {
                break;
            }
            for (member, job) in jobs {
                if let Ok(Some(live)) = job.await {
                    member.archived = live.archived;
                    member.busy |= live.running;
                } else {
                    member.busy = true;
                }
            }
        }
        Ok(preview(
            cwd,
            members,
            &local,
            &self.busy_archive_targets().await,
        ))
    }

    pub async fn set_workspace_archived(
        self: &Arc<Self>,
        p: WorkspaceArchiveParams,
    ) -> Result<WorkspaceArchiveResult> {
        validate_cwd(&p.cwd)?;
        ensure!(
            (1..=16).contains(&p.targets.len()),
            "每批可处理 1 至 16 条会话"
        );
        let mut result = WorkspaceArchiveResult {
            cwd: p.cwd,
            archived: p.archived,
            changed: Vec::new(),
            skipped: 0,
            failed: 0,
        };
        let codebuddy_runs = if p
            .targets
            .iter()
            .any(|t| t.agent == AgentKind::Codebuddy && valid_id(&t.session_id))
        {
            codebuddy::archive_active_sessions().await
        } else {
            Ok(HashSet::new())
        };
        let mut seen = HashSet::new();
        let mut pending = Vec::new();
        // A slow desktop bridge should not hold up the rest of the batch. Each
        // independent operation keeps its lock through the write, even on disconnect.
        for target in p.targets {
            if !valid_id(&target.session_id) || !seen.insert(target.clone()) {
                result.skipped += 1;
                continue;
            }
            if target.agent == AgentKind::Codebuddy {
                let Ok(running) = &codebuddy_runs else {
                    result.failed += 1;
                    continue;
                };
                if running.contains(&target.session_id) {
                    result.skipped += 1;
                    continue;
                }
            }
            let owner = self.clone();
            let cwd = result.cwd.clone();
            let item = target.clone();
            pending.push((
                target,
                tokio::spawn(async move {
                    owner
                        .archive_workspace_member(&cwd, &item, p.archived)
                        .await
                }),
            ));
        }
        for (target, job) in pending {
            match job.await {
                Ok(Ok(true)) => result.changed.push(target),
                Ok(Ok(false)) => result.skipped += 1,
                Ok(Err(_)) | Err(_) => result.failed += 1,
            }
        }
        if !result.changed.is_empty() {
            *self.workspaces_cache.lock().await = None;
        }
        Ok(result)
    }

    async fn archive_workspace_member(
        &self,
        cwd: &str,
        target: &Target,
        archived: bool,
    ) -> Result<bool> {
        let agent = target.agent;
        let id = &target.session_id;
        let _operation = self.operations.lock(agent, id).await;
        if self.busy_archive_targets().await.contains(target) {
            return Ok(false);
        }
        let mut meta = std::collections::HashMap::new();
        if agent == AgentKind::Agv
            && let Some(live) = agv::fetch_conversation_meta(id).await
        {
            meta.insert(id.clone(), live);
        }
        let sid = id.clone();
        let directory = cwd.to_owned();
        let (mut members, local) = tokio::task::spawn_blocking(move || -> Result<_> {
            let local = read_local_archived_set()?.contains(&archive_store_key(agent, &sid));
            let members = match agent {
                AgentKind::Codex => codex::workspace_members(&directory, Some(&sid))?,
                AgentKind::Codebuddy => codebuddy::workspace_members(&directory, Some(&sid))?,
                AgentKind::Agv => agv::workspace_members(&directory, Some(&sid), &meta)?,
            };
            Ok((members, local))
        })
        .await??;
        let Some(member) = members.pop() else {
            return Ok(false);
        };
        if !members.is_empty()
            || member.target != *target
            || member.busy
            || (member.archived || local) == archived
            || self.busy_archive_targets().await.contains(target)
        {
            return Ok(false);
        }
        if member.local_only || (local && !member.archived) {
            return update_local_archived_set(agent, id, archived);
        }
        let sid = id.clone();
        let directory = cwd.to_owned();
        let changed = match agent {
            AgentKind::Codex => {
                tokio::task::spawn_blocking(move || {
                    codex::set_archived_in(&sid, archived, Some(&directory))
                })
                .await??
            }
            AgentKind::Codebuddy => {
                tokio::task::spawn_blocking(move || {
                    codebuddy::set_archived_in(&sid, archived, Some(&directory))
                })
                .await??
            }
            AgentKind::Agv => agv::set_archived(id, archived).await?,
        };
        if changed && local {
            update_local_archived_set(agent, id, false)?;
        }
        Ok(changed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use AgentKind::{Agv, Codebuddy, Codex};

    #[test]
    fn workspace_preview_uses_provider_identity_and_excludes_archives_and_busy_sessions() {
        let member =
            |agent, id: &str, archived, busy| Member::new(agent, id.into(), archived, busy);
        let target = |agent, id: &str| member(agent, id, false, false).target;
        let members = vec![
            member(Codex, "same", false, false),
            member(Codex, "same", false, false),
            member(Codebuddy, "same", false, false),
            member(Agv, "same", true, false),
            member(Codex, "archived", true, false),
            member(Codebuddy, "local", false, false),
            member(Codex, "local", false, false),
            member(Codex, "running", false, true),
            member(Agv, "queued", false, false),
            member(Codex, "pending-new", false, false),
        ];
        let result = preview(
            "/test".into(),
            members,
            &HashSet::from([archive_store_key(Codebuddy, "local")]),
            &HashSet::from([target(Agv, "queued")]),
        );
        assert_eq!(result.cwd, "/test");
        assert_eq!(result.skipped, 3);
        assert_eq!(
            result.targets,
            vec![
                target(Codebuddy, "same"),
                target(Codex, "local"),
                target(Codex, "same")
            ]
        );
    }

    // Use a subprocess so the fixture home cannot leak into other parallel tests.
    #[tokio::test]
    async fn workspace_batch_rechecks_state_and_undoes_only_successes() -> Result<()> {
        use std::{env, fs, process::Command};
        let marker = "REDLANDER_TEST_ARCHIVE_HOME";
        let Some(home) = env::var_os(marker) else {
            let root = env::temp_dir().join(format!("redlander-archive-{}", uuid::Uuid::new_v4()));
            fs::create_dir(&root)?;
            let result = Command::new(env::current_exe()?)
                .arg("workspace_batch_rechecks_state_and_undoes_only_successes")
                .env(marker, &root)
                .env("HOME", &root)
                .env("USERPROFILE", &root)
                .env("CODEX_HOME", &root)
                .env("REDLANDER_CONFIG_DIR", &root)
                .env_remove("ANTIGRAVITY_LS_ADDRESS")
                .env_remove("ANTIGRAVITY_CSRF_TOKEN")
                .output();
            fs::remove_dir_all(root)?;
            let result = result?;
            assert!(
                result.status.success(),
                "{}\n{}",
                String::from_utf8_lossy(&result.stdout),
                String::from_utf8_lossy(&result.stderr)
            );
            return Ok(());
        };
        let root = std::path::PathBuf::from(home);
        assert_eq!(crate::config::home_dir().as_ref(), Some(&root));
        assert_eq!(crate::config::config_root()?, root);
        assert_eq!(env::var_os("CODEX_HOME").as_deref(), Some(root.as_os_str()));
        assert!(
            root.file_name()
                .unwrap()
                .to_string_lossy()
                .starts_with("redlander-archive-")
        );
        let db = rusqlite::Connection::open(root.join("state_5.sqlite"))?;
        db.execute_batch(
            "
            CREATE TABLE threads(id TEXT, cwd TEXT DEFAULT '/repo', archived INTEGER DEFAULT 0,
                archived_at INTEGER, updated_at_ms INTEGER, updated_at INTEGER DEFAULT 1,
                source TEXT DEFAULT 'cli');
            INSERT INTO threads(id) VALUES ('idle'), ('moved'), ('running'), ('queued'), ('failed');
            INSERT INTO threads(id, archived) VALUES ('prior',1);
            CREATE TRIGGER reject_one BEFORE UPDATE ON threads WHEN OLD.id = 'failed'
                BEGIN SELECT RAISE(ABORT,'fixture failure'); END;
        ",
        )?;
        let agv = root.join(".gemini/antigravity");
        fs::create_dir_all(&agv)?;
        rusqlite::Connection::open(agv.join("conversation_summaries.db"))?.execute_batch(r#"
            CREATE TABLE conversation_summaries(conversation_id TEXT, workspace_uris TEXT,
                status TEXT, not_fully_idle INTEGER, parent_conversation_id TEXT DEFAULT '');
            INSERT INTO conversation_summaries(conversation_id,workspace_uris,status,not_fully_idle) VALUES
                ('a','["file:///repo"]','IDLE',0), ('b','["file:///repo"]','IDLE',0),
                ('sub','["file:///repo/sub"]','IDLE',0), ('busy','["file:///repo"]','RUNNING',1);
        "#)?;
        let manager = AgentManager::new("fixture".into());
        let batch = |targets, archived| WorkspaceArchiveParams {
            cwd: "/repo".into(),
            targets,
            archived,
        };
        let before = manager.workspace_archive_preview("/repo".into()).await?;
        assert_eq!((before.targets.len(), before.skipped), (7, 1));
        assert!(
            manager
                .set_workspace_archived(batch(vec![], true))
                .await
                .is_err()
        );
        assert!(
            manager
                .set_workspace_archived(batch(vec![before.targets[0].clone(); 17], true))
                .await
                .is_err()
        );
        let (stop, mut receiver) = tokio::sync::oneshot::channel();
        manager
            .active_runs
            .lock()
            .await
            .insert((Codex, "running".into()), stop);
        db.execute("UPDATE threads SET cwd='/moved' WHERE id='moved'", [])?;
        let queue = rusqlite::Connection::open(root.join("queue_1.sqlite"))?;
        queue.execute_batch("CREATE TABLE queued_items(thread_id TEXT); INSERT INTO queued_items VALUES ('queued');")?;
        let mut targets = before.targets;
        targets.push(targets[0].clone());
        let archived = manager.set_workspace_archived(batch(targets, true)).await?;
        assert_eq!(
            (archived.changed.len(), archived.skipped, archived.failed),
            (3, 4, 1)
        );
        assert_eq!(read_local_archived_set()?.len(), 2);
        assert!(matches!(
            receiver.try_recv(),
            Err(tokio::sync::oneshot::error::TryRecvError::Empty)
        ));
        assert_eq!(
            queue.query_row("SELECT count(*) FROM queued_items", [], |r| r
                .get::<_, i64>(0))?,
            1
        );
        assert_eq!(
            db.query_row(
                "SELECT id FROM threads WHERE archived=1 AND id!='prior'",
                [],
                |r| r.get::<_, String>(0)
            )?,
            "idle"
        );
        let undo = manager
            .set_workspace_archived(batch(archived.changed, false))
            .await?;
        assert_eq!((undo.changed.len(), undo.skipped, undo.failed), (3, 0, 0));
        assert!(read_local_archived_set()?.is_empty());
        assert_eq!(
            db.query_row(
                "SELECT group_concat(id) FROM threads WHERE archived=1",
                [],
                |r| r.get::<_, String>(0)
            )?,
            "prior"
        );
        Ok(())
    }

    #[test]
    fn workspace_rejects_empty_directory_and_unsafe_targets() {
        for cwd in ["", " ", "\n", "/test\0"] {
            assert!(validate_cwd(cwd).is_err());
        }
        assert!(validate_cwd("/历史目录/John's app").is_ok());
        for id in [
            "",
            " ",
            "..",
            ".",
            "pending-new",
            "../other",
            "a\\b",
            "a\nb",
            "a\0b",
        ] {
            assert!(!valid_id(id));
        }
    }
}
