//! Guard explicit phone replies across every connection sharing one agent.
use super::{AgentManager, agv::questions::NativeQuestion};
use anyhow::{Result, ensure};
use redlander_core::protocol::{
    AgentKind, SessionDetail, SessionReplyParams, SessionRunResult, SessionSendParams,
    SessionStatus,
};
use sha2::{Digest, Sha256};
use std::{
    collections::HashSet,
    sync::{Arc, Mutex},
};

const REVIEW_LIMIT: usize = 150;
const DUPLICATE: &str = "reply_duplicate: reply already submitted or in progress";
const STALE: &str = "reply_stale: refresh this interaction before replying";
const UNAVAILABLE: &str = "reply_unavailable: this interaction cannot be answered on the phone";

#[derive(Default)]
struct Ledger {
    active: HashSet<(AgentKind, String)>,
    consumed: HashSet<String>,
}

pub(super) struct Replies {
    // Restarting the agent invalidates old tokens along with the in-memory ledger.
    instance: uuid::Uuid,
    ledger: Mutex<Ledger>,
}

impl Default for Replies {
    fn default() -> Self {
        Self {
            instance: uuid::Uuid::new_v4(),
            ledger: Mutex::default(),
        }
    }
}

impl Replies {
    fn token(&self, detail: &SessionDetail, native: Option<&NativeQuestion>) -> Option<String> {
        let session = &detail.session;
        let interaction = detail.pending_interaction.as_ref()?;
        if !session.controllable
            || session.archived
            || session.status != SessionStatus::WaitingInput
            || !interaction.pending
            || interaction.requires_desktop
            || !matches!(interaction.kind.as_str(), "plan_review" | "question")
            || native.is_some()
                != (session.agent == AgentKind::Agv && interaction.kind == "question")
        {
            return None;
        }

        // Summaries can be truncated and message_count is page-limited. Include the
        // interaction's text and time, but not volatile telemetry or generated UUIDs.
        let source = detail
            .entries
            .iter()
            .rev()
            .find(|entry| entry.interaction.as_ref() == Some(interaction))
            .or_else(|| detail.entries.last());
        let revision = source.map(|entry| {
            (
                (session.agent != AgentKind::Codebuddy).then_some(&entry.id),
                entry.timestamp_ms,
                &entry.text,
            )
        });
        let payload = serde_json::to_vec(&(
            self.instance.as_bytes(),
            session.agent,
            &session.id,
            &session.cwd,
            interaction,
            revision,
            native,
        ))
        .ok()?;
        Some(format!("{:x}", Sha256::digest(payload)))
    }

    fn claim(
        &self,
        params: SessionReplyParams,
        detail: &SessionDetail,
        native: Option<&NativeQuestion>,
    ) -> Result<(InFlight<'_>, Delivery)> {
        let session = &detail.session;
        ensure!(
            !params.prompt.trim().is_empty(),
            "reply_unavailable: empty reply"
        );
        ensure!(
            params.agent == session.agent
                && params.session_id == session.id
                && params.expected_message_count == session.message_count
                && Some(&params.expected_interaction) == detail.pending_interaction.as_ref(),
            STALE
        );
        let token = self
            .token(detail, native)
            .ok_or_else(|| anyhow::anyhow!(UNAVAILABLE))?;
        ensure!(params.reply_token == token, STALE);
        let delivery = match (native, params.answers) {
            (Some(question), Some(answers)) => Delivery::Question(question.payload(&answers)?),
            (None, None) => Delivery::Message(SessionSendParams {
                agent: session.agent,
                session_id: session.id.clone(),
                prompt: params.prompt,
                cwd: Some(session.cwd.clone()),
                model: None,
                effort: None,
                permission_mode: None,
                attachments: Vec::new(),
                queue_if_busy: false,
            }),
            _ => anyhow::bail!(UNAVAILABLE),
        };
        let key = (session.agent, session.id.clone());
        let mut ledger = self.ledger.lock().expect("reply ledger");
        ensure!(
            !ledger.consumed.contains(&token) && ledger.active.insert(key.clone()),
            DUPLICATE
        );
        // The adapter can fail after handing a prompt to the desktop. Don't replay
        // an uncertain dispatch. Keep only opaque revisions, never prompt contents.
        ledger.consumed.insert(token);
        Ok((InFlight { replies: self, key }, delivery))
    }
}

enum Delivery {
    Message(SessionSendParams),
    Question(serde_json::Value),
}

struct InFlight<'a> {
    replies: &'a Replies,
    key: (AgentKind, String),
}

impl Drop for InFlight<'_> {
    fn drop(&mut self) {
        self.replies
            .ledger
            .lock()
            .expect("reply ledger")
            .active
            .remove(&self.key);
    }
}

impl AgentManager {
    pub(crate) fn reply_token(
        &self,
        detail: &SessionDetail,
        native: Option<&NativeQuestion>,
    ) -> Option<String> {
        self.replies.token(detail, native)
    }

    pub async fn reply(self: &Arc<Self>, params: SessionReplyParams) -> Result<SessionRunResult> {
        let (detail, native) = self
            .session_snapshot(params.agent, &params.session_id, REVIEW_LIMIT)
            .await?;
        let (_claim, delivery) = self.replies.claim(params, &detail, native.as_ref())?;
        match delivery {
            Delivery::Question(payload) => {
                native
                    .ok_or_else(|| anyhow::anyhow!(UNAVAILABLE))?
                    .submit(payload)
                    .await
            }
            Delivery::Message(message) => self.send_message(message).await,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn review() -> SessionDetail {
        let interaction = json!({"kind": "plan_review", "title": "Review", "pending": true});
        serde_json::from_value(json!({
            "session": {
                "id":"shared", "agent":"codex", "title":"Project", "preview":"",
                "cwd":"/fixture/office", "status":"waiting_input", "message_count":1,
                "updated_at_ms":45, "controllable":true
            },
            "entries":[{"id":"one", "kind":"assistant", "text":"Plan text", "timestamp_ms":44,
                        "interaction":interaction}],
            "pending_interaction":interaction
        }))
        .unwrap()
    }

    fn reply(guard: &Replies, detail: &SessionDetail) -> SessionReplyParams {
        SessionReplyParams {
            agent: detail.session.agent,
            session_id: detail.session.id.clone(),
            prompt: "Please change the plan".into(),
            expected_interaction: detail.pending_interaction.clone().unwrap(),
            expected_message_count: detail.session.message_count,
            reply_token: guard.token(detail, None).unwrap(),
            answers: None,
        }
    }

    #[test]
    fn explicit_reply_uses_only_server_context() {
        let guard = Replies::default();
        let mut detail = review();
        detail.pending_interaction.as_mut().unwrap().kind = "question".into();
        let request = reply(&guard, &detail);
        let mut forged = serde_json::to_value(&request).unwrap();
        forged["permission_mode"] = json!("test");
        assert!(serde_json::from_value::<SessionReplyParams>(forged).is_err());
        let (_claim, Delivery::Message(message)) = guard.claim(request, &detail, None).unwrap()
        else {
            panic!("expected a message");
        };
        assert_eq!(message.prompt, "Please change the plan");
        assert_eq!(message.cwd.as_deref(), Some("/fixture/office"));
        assert_eq!(message.session_id, "shared");
        assert!(message.attachments.is_empty());
        assert!(message.permission_mode.is_none());
        assert!(!message.queue_if_busy);
    }

    #[test]
    fn rejects_unsupported_or_desktop_only_interactions() {
        let guard = Replies::default();
        for edit in [
            (|d: &mut SessionDetail| d.pending_interaction.as_mut().unwrap().pending = false)
                as fn(&mut SessionDetail),
            |d| d.pending_interaction.as_mut().unwrap().requires_desktop = true,
            |d| d.pending_interaction.as_mut().unwrap().kind = "desktop_approval".into(),
            |d| d.pending_interaction.as_mut().unwrap().kind = "unknown".into(),
            |d| d.pending_interaction = None,
            |d| d.session.controllable = false,
            |d| d.session.archived = true,
            |d| d.session.status = SessionStatus::Running,
            |d| d.session.status = SessionStatus::Error,
        ] {
            let mut detail = review();
            let request = reply(&guard, &detail);
            edit(&mut detail);
            assert!(guard.token(&detail, None).is_none());
            assert!(guard.claim(request, &detail, None).is_err());
        }
    }

    #[test]
    fn stale_context_and_cross_host_tokens_are_rejected() {
        let guard = Replies::default();
        let detail = review();
        let request = reply(&guard, &detail);
        assert!(
            Replies::default()
                .claim(request.clone(), &detail, None)
                .is_err()
        );
        let mut blank = request.clone();
        blank.prompt = "  ".into();
        assert!(guard.claim(blank, &detail, None).is_err());
        for edit in [
            (|d: &mut SessionDetail| d.session.id = "other".into()) as fn(&mut SessionDetail),
            |d| d.session.agent = AgentKind::Agv,
            |d| d.session.cwd = "/other".into(),
            |d| d.session.message_count += 1,
            |d| d.pending_interaction.as_mut().unwrap().title = "Changed".into(),
            |d| d.entries[0].text.push_str(" changed beyond the summary"),
            |d| d.entries[0].timestamp_ms = Some(74),
        ] {
            let mut updated = detail.clone();
            edit(&mut updated);
            assert!(guard.claim(request.clone(), &updated, None).is_err());
        }
        assert!(guard.claim(request, &detail, None).is_ok());
    }

    #[test]
    fn two_clients_cannot_both_answer_or_replay_after_dispatch() {
        let guard = Replies::default();
        let mut detail = review();
        let request = reply(&guard, &detail);
        let (claim, _) = guard.claim(request.clone(), &detail, None).unwrap();
        let mut different_answer = request.clone();
        different_answer.prompt = "Proceed".into();
        assert!(guard.claim(different_answer, &detail, None).is_err());
        detail.entries[0].id = "next".into();
        let next = reply(&guard, &detail);
        assert!(guard.claim(next.clone(), &detail, None).is_err());
        drop(claim);
        assert!(guard.claim(request, &review(), None).is_err());
        assert!(guard.claim(next, &detail, None).is_ok());
    }

    #[test]
    fn native_questions_reject_missing_answers_changed_targets_and_replays() {
        use super::super::agv::questions::tests::fixture;
        let guard = Replies::default();
        let (detail, native, answers) = fixture("current");
        let token = guard.token(&detail, Some(&native)).unwrap();
        let (same, again, _) = fixture("current");
        assert_eq!(token, guard.token(&same, Some(&again)).unwrap());
        assert!(guard.token(&detail, None).is_none());
        let mut request = SessionReplyParams {
            agent: AgentKind::Agv,
            session_id: "test".into(),
            prompt: "human-readable confirmation".into(),
            expected_interaction: detail.pending_interaction.clone().unwrap(),
            expected_message_count: detail.session.message_count,
            reply_token: token,
            answers: None,
        };
        assert!(
            guard
                .claim(request.clone(), &detail, Some(&native))
                .is_err()
        );
        request.answers = Some(answers);
        let (new_detail, changed, _) = fixture("changed");
        assert!(
            guard
                .claim(request.clone(), &new_detail, Some(&changed))
                .is_err()
        );
        let (claim, delivery) = guard.claim(request.clone(), &same, Some(&again)).unwrap();
        let Delivery::Question(payload) = delivery else {
            panic!("native answer fell through to chat")
        };
        assert!(!payload.to_string().contains("human-readable"));
        drop(claim);
        assert!(guard.claim(request, &detail, Some(&native)).is_err());
        let mut fallback = reply(&guard, &review());
        fallback.answers = Some(vec![]);
        assert!(guard.claim(fallback, &review(), None).is_err());
    }

    #[test]
    fn codebuddy_generated_ids_and_refresh_telemetry_do_not_invalidate_review() {
        let guard = Replies::default();
        let mut detail = review();
        detail.session.agent = AgentKind::Codebuddy;
        let token = guard.token(&detail, None);
        detail.entries[0].id = "regenerated".into();
        detail.session.updated_at_ms += 1;
        detail.live_focus = Some("refresh".into());
        assert!(token.is_some());
        assert_eq!(guard.token(&detail, None), token);
    }
}
