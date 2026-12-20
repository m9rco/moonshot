//! Resolve a pending transcript question against the live Antigravity request.
//! Text in the transcript is for display. Only the daemon supplies trajectory,
//! step and option identities, and only the askQuestion branch can be sent.

use super::{
    AgvBridgeConfig, build_agv_question_interaction, language_server_request, load_bridge_config,
};
use anyhow::{Result, ensure};
use redlander_core::protocol::{
    AgentKind, QuestionAnswer, SessionDetail, SessionRunResult, SessionStatus,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::HashSet;

#[derive(Deserialize, Serialize)]
struct Choice {
    id: String,
    text: String,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Question {
    question: String,
    #[serde(default)]
    options: Vec<Choice>,
    #[serde(default)]
    is_multi_select: bool,
}

/// Included in the server-only revision used to generate reply_token. Never
/// accept these identifiers, bridge configuration or an RPC name from a phone.
#[derive(Serialize)]
pub(crate) struct NativeQuestion {
    #[serde(skip)]
    bridge: AgvBridgeConfig,
    cascade_id: String,
    trajectory_id: String,
    step_index: u32,
    questions: Vec<Question>,
}

/// The planner's tool calls become the following native steps in call order.
/// Match the exact step too: identical questions can recur in later turns.
fn pending_step(detail: &SessionDetail) -> Option<(usize, usize)> {
    let request = detail.pending_interaction.as_ref()?;
    if detail.session.agent != AgentKind::Agv
        || detail.session.archived
        || !detail.session.controllable
        || detail.session.status != SessionStatus::WaitingInput
        || !request.pending
        || request.kind != "question"
        || request.questions.is_empty()
    {
        return None;
    }
    let (index, entry) = detail
        .entries
        .iter()
        .enumerate()
        .rev()
        .find(|(_, entry)| entry.interaction.as_ref() == Some(request))?;
    let (planner, call) = entry.id.strip_prefix("agv-step-")?.split_once("-ask-")?;
    let step = planner
        .parse::<usize>()
        .ok()?
        .checked_add(1)?
        .checked_add(call.parse().ok()?)?;
    Some((index, step))
}

pub(crate) async fn resolve_question(detail: &mut SessionDetail) -> Option<NativeQuestion> {
    let (entry, step) = pending_step(detail)?;
    let bridge = load_bridge_config()?;
    let data = language_server_request(
        &bridge,
        "GetCascadeTrajectory",
        json!({"cascadeId": detail.session.id, "trajectoryVerbosity":"CLIENT_TRAJECTORY_VERBOSITY_PROD_UI"}),
    ).await.ok()?;
    bind(detail, entry, step, bridge, &data)
}

fn bind(
    detail: &mut SessionDetail,
    entry: usize,
    step: usize,
    bridge: AgvBridgeConfig,
    data: &Value,
) -> Option<NativeQuestion> {
    let trajectory = data.get("trajectory")?;
    let trajectory_id = trajectory.get("trajectoryId")?.as_str()?;
    let steps = trajectory.get("steps")?.as_array()?;
    let active = steps.get(step)?;
    let requested = active.get("requestedInteraction")?.as_object()?;
    if trajectory_id.is_empty()
        || trajectory.get("cascadeId")?.as_str()? != detail.session.id
        || !matches!(
            data["status"].as_str()?,
            "CASCADE_RUN_STATUS_RUNNING" | "CASCADE_RUN_STATUS_BUSY"
        )
        || data
            .get("numTotalSteps")
            .is_some_and(|n| n.as_u64() != Some(steps.len() as u64))
        || active["type"] != "CORTEX_STEP_TYPE_ASK_QUESTION"
        || !matches!(
            active["status"].as_str()?,
            "CORTEX_STEP_STATUS_WAITING" | "CORTEX_STEP_STATUS_RUNNING"
        )
        || requested.len() != 1
        || active
            .get("completedInteractions")
            .is_some_and(|v| !v.as_array().is_some_and(Vec::is_empty))
        || steps
            .iter()
            .enumerate()
            .any(|(other, s)| other != step && !s["requestedInteraction"].is_null())
    {
        return None;
    }

    let spec = requested.get("askQuestion")?;
    let shown = detail.pending_interaction.as_mut()?;
    if build_agv_question_interaction(spec)?.questions != shown.questions {
        return None;
    }
    let questions: Vec<Question> = serde_json::from_value(spec.get("questions")?.clone()).ok()?;
    for question in &questions {
        let mut ids = HashSet::new();
        if question.question.trim().is_empty()
            || question.options.iter().any(|choice| {
                choice.text.trim().is_empty()
                    || choice.id.trim().is_empty()
                    || !ids.insert(&choice.id)
            })
        {
            return None;
        }
    }
    let native = NativeQuestion {
        bridge,
        cascade_id: detail.session.id.clone(),
        trajectory_id: trajectory_id.into(),
        step_index: step.try_into().ok()?,
        questions,
    };
    shown.requires_desktop = false;
    detail.entries[entry].interaction = Some(shown.clone());
    Some(native)
}

impl NativeQuestion {
    /// Build only the native answer oneof. An answer never queues a message or
    /// acknowledges a command, permission, file edit, or other desktop action.
    pub(crate) fn payload(&self, answers: &[QuestionAnswer]) -> Result<Value> {
        const INVALID: &str = "reply_unavailable: invalid question answers";
        ensure!(answers.len() == self.questions.len(), INVALID);
        let mut responses = Vec::with_capacity(answers.len());
        for (q, a) in self.questions.iter().zip(answers) {
            let text = a.text.trim();
            let count = a.selected.len() + usize::from(!text.is_empty());
            ensure!(count > 0 && (q.is_multi_select || count == 1), INVALID);
            let mut ids = Vec::new();
            let mut seen = HashSet::new();
            for &i in &a.selected {
                ensure!(i < q.options.len() && seen.insert(i), INVALID);
                ids.push(&q.options[i].id);
            }
            responses.push(json!({
                "question": q.question, "isMultiSelect": q.is_multi_select,
                "options":q.options, "selectedOptionIds":ids, "writeInResponse":text
            }));
        }
        Ok(json!({
            "cascadeId": self.cascade_id,
            "interaction": {
                "trajectoryId": self.trajectory_id, "stepIndex": self.step_index,
                "askQuestion": {"responses": responses}
            }
        }))
    }

    pub(crate) async fn submit(&self, payload: Value) -> Result<SessionRunResult> {
        let reply =
            language_server_request(&self.bridge, "HandleCascadeUserInteraction", payload).await?;
        ensure!(
            reply.as_object().is_some_and(serde_json::Map::is_empty),
            "Antigravity 未确认答题结果"
        );
        Ok(SessionRunResult {
            session_id: self.cascade_id.clone(),
            run_id: uuid::Uuid::new_v4().to_string(),
            queued: false,
            queue_id: None,
            queue_length: 0,
        })
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    fn example() -> (SessionDetail, Value) {
        let args = json!({"questions": [
            {"question":"Project?", "is_multi_select":false, "options":["(Recommended) Here", "Other"]},
            {"question":"Targets?", "is_multi_select":true, "options":["First", "Second"]},
            {"question":"Note?"}
        ]});
        let mut request = build_agv_question_interaction(&args).unwrap();
        request.pending = true;
        request.requires_desktop = true;
        let detail = serde_json::from_value(json!({
            "session":{"id":"test", "agent":"agv", "title":"Test", "preview":"", "cwd":"/test",
                "status":"waiting_input","updated_at_ms":99,"message_count":1,"controllable":true},
            "entries":[{"id":"agv-step-0-ask-0","kind":"assistant","text":"Project?","timestamp_ms":1,
                "interaction":request}],"pending_interaction":request
        })).unwrap();
        let data = json!({
            "status":"CASCADE_RUN_STATUS_RUNNING", "numTotalSteps":2,
            "trajectory":{"trajectoryId":"revision","cascadeId":"test","steps":[{},
                {"type":"CORTEX_STEP_TYPE_ASK_QUESTION","status":"CORTEX_STEP_STATUS_WAITING",
                 "requestedInteraction":{"askQuestion":{"questions":[
                    {"question":"Project?", "options":[{"id":"here", "text":"(Recommended) Here"},{"id":"other","text":"Other"}]},
                    {"question":"Targets?", "isMultiSelect":true, "options":[{"id":"one", "text":"First"},{"id":"two","text":"Second"}]},
                    {"question":"Note?"}
                 ]}}}
            ]}
        });
        (detail, data)
    }

    fn bind_mock(detail: &mut SessionDetail, data: &Value) -> Option<NativeQuestion> {
        let (idx, step) = pending_step(detail)?;
        bind(
            detail,
            idx,
            step,
            AgvBridgeConfig {
                ls_address: "unused".into(),
                csrf_token: "fixture-only".into(),
            },
            data,
        )
    }

    pub(crate) fn fixture(revision: &str) -> (SessionDetail, NativeQuestion, Vec<QuestionAnswer>) {
        let (mut detail, mut data) = example();
        data["trajectory"]["trajectoryId"] = json!(revision);
        let native = bind_mock(&mut detail, &data).unwrap();
        assert!(
            !detail
                .pending_interaction
                .as_ref()
                .unwrap()
                .requires_desktop
        );
        assert_eq!(detail.entries[0].interaction, detail.pending_interaction);
        let answers = serde_json::from_value(json!([
            {"selected":[0]}, {"selected":[0,1],"text":" Extra "},{"text":"New entry"}
        ]))
        .unwrap();
        (detail, native, answers)
    }

    #[test]
    fn parses_both_transcripts_and_native_options() {
        let values =
            json!([{"question":"Pick", "options":["(Recommended) A","B"], "is_multi_select":true}]);
        let full = build_agv_question_interaction(&json!({"questions":values})).unwrap();
        let lite =
            build_agv_question_interaction(&json!({"questions":values.to_string()})).unwrap();
        let structured = build_agv_question_interaction(&json!({"questions":[
            {"question":"Pick","options":[{"id":"a","text":"(Recommended) A"},{"label":"B"}],"isMultiSelect":true}
        ]})).unwrap();
        assert_eq!(full, lite);
        assert_eq!(lite, structured);
        assert!(structured.questions[0].multi_select);
        assert!(structured.questions[0].options[0].recommended);
        assert_eq!(structured.questions[0].options[0].label, "A");
    }

    #[test]
    fn answers_use_native_ids_and_order_and_allow_write_ins() {
        let (_, native, answers) = fixture("abc");
        let payload = native.payload(&answers).unwrap();
        assert_eq!(payload["cascadeId"], "test");
        let interaction = &payload["interaction"];
        assert_eq!(interaction["stepIndex"], 1);
        assert_eq!(interaction["trajectoryId"], "abc");
        let responses = &interaction["askQuestion"]["responses"];
        assert_eq!(responses[0]["selectedOptionIds"], json!(["here"]));
        assert_eq!(responses[1]["selectedOptionIds"], json!(["one", "two"]));
        assert_eq!(responses[1]["writeInResponse"], "Extra");
        assert_eq!(responses[2]["writeInResponse"], "New entry");
        assert!(interaction.get("permission").is_none());
        assert!(
            !serde_json::to_string(&native)
                .unwrap()
                .contains("fixture-only")
        );
    }

    #[test]
    fn malformed_answers_never_build_a_dispatch() {
        let (_, native, answers) = fixture("abc");
        assert!(native.payload(&answers[..2]).is_err());
        for (idx, replacement) in [
            (0, json!({"selected":[0,1]})),
            (0, json!({"selected":[0],"text":"also"})),
            (1, json!({"selected":[1,1]})),
            (1, json!({"selected":[4]})),
            (2, json!({"text":" "})),
            (2, json!({"selected":[0]})),
        ] {
            let mut invalid = answers.clone();
            invalid[idx] = serde_json::from_value(replacement).unwrap();
            assert!(native.payload(&invalid).is_err());
        }
    }

    #[test]
    fn pending_permissions_closed_steps_and_stale_questions_stay_desktop_only() {
        for (path, replacement) in [
            ("/status", json!("CASCADE_RUN_STATUS_IDLE")),
            ("/trajectory/cascadeId", json!("different")),
            (
                "/trajectory/steps/1/type",
                json!("CORTEX_STEP_TYPE_RUN_COMMAND"),
            ),
            (
                "/trajectory/steps/1/status",
                json!("CORTEX_STEP_STATUS_DONE"),
            ),
            (
                "/trajectory/steps/1/requestedInteraction",
                json!({"permission":{}}),
            ),
            (
                "/trajectory/steps/1/requestedInteraction/askQuestion/questions/0/options/1/id",
                json!("here"),
            ),
            (
                "/trajectory/steps/1/requestedInteraction/askQuestion/questions/1/question",
                json!("New request"),
            ),
            (
                "/trajectory/steps/0",
                json!({"requestedInteraction":{"permission":{}}}),
            ),
        ] {
            let (mut detail, mut data) = example();
            *data.pointer_mut(path).unwrap() = replacement;
            assert!(bind_mock(&mut detail, &data).is_none(), "{path}");
            assert!(detail.pending_interaction.unwrap().requires_desktop);
        }
        let (mut detail, mut data) = example();
        data["trajectory"]["steps"][1]["completedInteractions"] = json!([{}]);
        assert!(bind_mock(&mut detail, &data).is_none());
        let (mut detail, data) = example();
        detail.entries[0].id = "agv-step-2-ask-0".into();
        assert!(bind_mock(&mut detail, &data).is_none());
    }
}
