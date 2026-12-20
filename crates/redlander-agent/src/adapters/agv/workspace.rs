//! Bind a new conversation to one local Antigravity project before sending a prompt.
//! Conversation summaries are a delayed history, not the list of available projects.

use super::{AgvBridgeConfig, language_server_request};
use anyhow::{Context, Result, ensure};
use reqwest::Url;
use serde_json::{Value, json};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

const LOCAL: &str = "BACKEND_TYPE_LOCAL";
const UNVERIFIED: &str = "无法核对 Antigravity 本地项目，尚未发送任务。请在电脑上检查工作区。";
const UNKNOWN_RESULT: &str =
    "无法核对 Antigravity 新会话的工作区，请先刷新列表确认，避免重复发送。";

pub(super) fn directory(cwd: &str) -> Result<Option<PathBuf>> {
    if cwd.is_empty() {
        return Ok(None);
    }
    let path = Path::new(cwd);
    let path = if let Ok(relative) = path.strip_prefix("~") {
        crate::config::home_dir()
            .context("无法读取主目录。")?
            .join(relative)
    } else {
        path.to_owned()
    };
    ensure!(
        !cwd.chars().any(char::is_control) && path.is_absolute() && path.is_dir(),
        "请在这台主机上选择已存在的工作目录。"
    );
    Ok(Some(path))
}

pub(super) fn local_path(raw: &str) -> Option<PathBuf> {
    if Path::new(raw).is_absolute() {
        return Some(PathBuf::from(raw));
    }
    let url = Url::parse(raw).ok()?;
    if url.scheme() != "file" || url.query().is_some() || url.fragment().is_some() {
        return None;
    }
    let path = url.to_file_path().ok()?;
    // Antigravity can persist drive letters with a percent-escaped colon.
    #[cfg(not(windows))]
    if let Some(s) = path.to_str()
        && matches!(
            s.as_bytes(),
            [b'/', b'A'..=b'Z' | b'a'..=b'z', b':', b'/', ..]
        )
    {
        return Some(PathBuf::from(&s[1..]));
    }
    Some(path)
}

#[derive(Debug, PartialEq)]
pub(super) struct Binding {
    project: String,
    environment: Option<String>,
}

impl Binding {
    pub(super) fn attach(&self, body: &mut Value) {
        body["projectId"] = json!(self.project);
        if let Some(env) = &self.environment {
            body["environmentId"] = json!(env);
        }
    }
}

pub(super) fn created_id(response: &Value, expected: Option<&Binding>) -> Result<String> {
    let conversation = &response["conversation"];
    let id = conversation["id"]
        .as_str()
        .filter(|id| !id.trim().is_empty())
        .context(UNKNOWN_RESULT)?;
    if let Some(binding) = expected {
        let metadata = &conversation["metadata"];
        ensure!(
            metadata["projectId"] == binding.project
                && binding
                    .environment
                    .as_ref()
                    .is_none_or(|env| metadata["environmentId"] == *env),
            UNKNOWN_RESULT
        );
    }
    Ok(id.to_owned())
}

// The daemon can confirm a project before conversation_summaries.db has a row.
// Keep a short, process-local bridge for this interval only. Never infer another
// session's directory from the most recent project or the conversation title.
struct Recent {
    session: String,
    project: String,
    environment: Option<String>,
    path: String,
    confirmed: Instant,
}

static RECENT: Mutex<VecDeque<Recent>> = Mutex::new(VecDeque::new());

pub(super) fn remember(id: &str, metadata: &Value, path: &Path) {
    let Some(project) = metadata["projectId"].as_str().filter(|p| !p.is_empty()) else {
        return;
    };
    let mut entries = RECENT.lock().unwrap_or_else(|e| e.into_inner());
    entries.retain(|e| e.session != id);
    entries.push_front(Recent {
        session: id.to_owned(),
        project: project.to_owned(),
        environment: metadata["environmentId"].as_str().map(str::to_owned),
        path: path.to_string_lossy().into_owned(),
        confirmed: Instant::now(),
    });
    entries.truncate(64);
}

pub(super) fn observe(id: &str, metadata: &Value) {
    let mut entries = RECENT.lock().unwrap_or_else(|e| e.into_inner());
    entries.retain(|e| {
        e.session != id
            || (metadata["projectId"] == e.project
                && metadata["environmentId"].as_str() == e.environment.as_deref())
    });
}

pub(super) fn displayed_path(id: &str, indexed: String) -> String {
    if !indexed.is_empty() {
        return indexed;
    }
    let mut entries = RECENT.lock().unwrap_or_else(|e| e.into_inner());
    entries.retain(|e| e.confirmed.elapsed() < Duration::from_secs(90));
    entries
        .iter()
        .find(|e| e.session == id)
        .map(|e| e.path.clone())
        .unwrap_or_default()
}

fn single_root(resources: &Value) -> Option<PathBuf> {
    let [resource] = resources["resources"].as_array()?.as_slice() else {
        return None;
    };
    let uri = resource["folderUri"]
        .as_str()
        .or_else(|| resource["gitFolder"]["folderUri"].as_str())?;
    local_path(uri)
}

fn binding_for(project: &Value, path: &Path) -> Option<Binding> {
    if project["archived"] == true
        || !project["sidecar"].is_null()
        || project["backendType"]
            .as_str()
            .is_some_and(|kind| kind != LOCAL && kind != "BACKEND_TYPE_UNSPECIFIED")
    {
        return None;
    }
    let id = project["id"].as_str().filter(|id| !id.is_empty())?;
    if single_root(&project["projectResources"]).as_deref() == Some(path) {
        return Some(Binding {
            project: id.to_owned(),
            environment: None,
        });
    }
    project["environments"]["environments"]
        .as_array()?
        .iter()
        .find_map(|env| {
            let env_id = env["id"].as_str().filter(|id| !id.is_empty())?;
            (single_root(&env["resources"]).as_deref() == Some(path)).then(|| Binding {
                project: id.to_owned(),
                environment: Some(env_id.to_owned()),
            })
        })
}

pub(super) async fn resolve(bridge: &AgvBridgeConfig, path: &Path) -> Result<Binding> {
    // Serialize the short lookup / registration sequence so two phones don't
    // both create the same local project. The prompt is sent outside this lock.
    static REGISTER: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let _guard = tokio::time::timeout(std::time::Duration::from_secs(4), REGISTER.lock())
        .await
        .context("正在登记另一个工作区，请稍后重试。")?;
    resolve_with(path, |method, body| {
        language_server_request(bridge, method, body)
    })
    .await
}

async fn resolve_with<F, Fut>(path: &Path, mut request: F) -> Result<Binding>
where
    F: FnMut(&'static str, Value) -> Fut,
    Fut: Future<Output = Result<Value>>,
{
    let listed = request("ListProjects", json!({"backend": LOCAL})).await?;
    let ids = match listed.get("projectIds") {
        Some(ids) => serde_json::from_value::<Vec<String>>(ids.clone()).context(UNVERIFIED)?,
        None if listed.as_object().is_some_and(|map| map.is_empty()) => Vec::new(),
        None => anyhow::bail!(UNVERIFIED),
    };
    if !ids.is_empty() {
        let results = request("ReadProjects", json!({"ids": ids})).await?;
        let projects = results["projects"].as_array().context(UNVERIFIED)?;
        let returned: std::collections::HashSet<_> = projects
            .iter()
            .filter_map(|project| project["id"].as_str())
            .collect();
        ensure!(
            returned.len() == ids.len()
                && projects.len() == ids.len()
                && ids
                    .iter()
                    .all(|id| !id.is_empty() && returned.contains(id.as_str())),
            UNVERIFIED
        );
        if let Some(binding) = projects
            .iter()
            .find_map(|project| binding_for(project, path))
        {
            return Ok(binding);
        }
    }

    // Never grant trust, change project permissions, or modify a user's existing project.
    // CreateProject accepts a client-supplied ID and returns an empty object.
    let id = uuid::Uuid::new_v4().to_string();
    let uri = Url::from_file_path(path).map_err(|_| anyhow::anyhow!(UNVERIFIED))?;
    let name = path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("Workspace");
    request(
        "CreateProject",
        json!({
            "backend": LOCAL,
            "project": {
                "id": id,
                "name": name,
                "isWorkspaceOnly": false,
                "projectResources": {"resources": [{"folderUri": uri.as_str()}]}
            }
        }),
    )
    .await?;
    let read = request("ReadProject", json!({"id": id})).await?;
    let project = &read["project"];
    ensure!(
        project["id"] == id && read["notFoundOnDisk"] != true,
        UNVERIFIED
    );
    binding_for(project, path).context(UNVERIFIED)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::future::ready;

    fn selected() -> PathBuf {
        std::env::temp_dir().join("Photo #42 /测试+%目录")
    }

    #[test]
    fn workspace_fills_only_missing_paths_for_the_exact_confirmed_conversation() {
        let meta = json!({"projectId":"p", "environmentId":"e"});
        let id = "workspace-test-id";
        remember(id, &meta, &selected());
        observe(id, &meta);
        assert_eq!(Path::new(&displayed_path(id, String::new())), selected());
        assert!(displayed_path("unrelated", String::new()).is_empty());
        assert_eq!(displayed_path(id, "indexed".into()), "indexed");
        observe(id, &json!({"projectId":"p","environmentId":"other"}));
        assert!(displayed_path(id, String::new()).is_empty());
    }

    fn uri() -> String {
        Url::from_file_path(selected()).unwrap().into()
    }

    #[test]
    fn workspace_paths_round_trip_and_reject_missing_or_nonlocal_paths() {
        let persisted = json!([uri()]).to_string();
        assert_eq!(
            Path::new(&super::super::parse_first_workspace(&persisted)),
            selected()
        );
        assert_eq!(local_path("https://example.com/repo"), None);
        assert_eq!(local_path("file:///tmp/a?arg=1"), None);
        assert_eq!(directory("").unwrap(), None);
        assert!(directory("./ambiguous").is_err());
        assert!(
            directory(
                std::env::temp_dir()
                    .join(uuid::Uuid::new_v4().to_string())
                    .to_str()
                    .unwrap()
            )
            .is_err()
        );
        let temp = std::env::temp_dir();
        assert_eq!(directory(temp.to_str().unwrap()).unwrap(), Some(temp));
    }

    #[tokio::test]
    async fn workspace_uses_full_native_project_list_and_never_matches_a_prefix() {
        let mut ids: Vec<String> = (0..140).map(|n| format!("project-{n}")).collect();
        ids.push("exact".to_owned());
        let mut calls = Vec::new();
        let binding = resolve_with(&selected(), |method, body| {
            calls.push(method);
            let data = match method {
                "ListProjects" => json!({"projectIds": ids}),
                "ReadProjects" => {
                    assert_eq!(body["ids"],json!(ids));
                    let rows: Vec<_> = ids.iter().map(|id| {
                        let path = if id == "exact" { uri() } else { format!("{}/child",uri()) };
                        json!({"id":id,"projectResources":{"resources":[{"gitFolder":{"folderUri":path}}]}})
                    }).collect();
                    json!({"projects":rows})
                }
                _ => panic!("matching projects must not be changed"),
            };
            ready(Ok(data))
        }).await.unwrap();
        assert_eq!(calls, ["ListProjects", "ReadProjects"]);
        let mut body = json!({});
        binding.attach(&mut body);
        assert_eq!(body, json!({"projectId":"exact"}));
    }

    #[tokio::test]
    async fn workspace_registers_one_local_project_and_verifies_readback_before_sending() {
        let mut saved = Value::Null;
        let mut calls = Vec::new();
        let binding = resolve_with(&selected(), |method, body| {
            calls.push(method);
            let data = match method {
                "ListProjects" => json!({}),
                "CreateProject" => {
                    let id = body["project"]["id"].as_str().unwrap();
                    assert!(uuid::Uuid::parse_str(id).is_ok());
                    assert_eq!(
                        body,
                        json!({"backend":LOCAL, "project":{
                            "id":id,"name":"测试+%目录","isWorkspaceOnly":false,
                            "projectResources":{"resources":[{"folderUri":uri()}]}
                        }})
                    );
                    saved = body["project"].clone();
                    json!({})
                }
                "ReadProject" => {
                    assert_eq!(body["id"], saved["id"]);
                    json!({"project":saved})
                }
                _ => panic!("unexpected project request"),
            };
            ready(Ok(data))
        })
        .await
        .unwrap();
        assert_eq!(calls, ["ListProjects", "CreateProject", "ReadProject"]);
        assert_eq!(binding.project, saved["id"]);
    }

    #[tokio::test]
    async fn workspace_aborts_on_incomplete_listing_or_wrong_project_readback() {
        let failed = resolve_with(&selected(), |method, _| {
            ready(Ok(match method {
                "ListProjects" => json!({"projectIds":["known"]}),
                "ReadProjects" => json!({"failedIds":["known"]}),
                _ => panic!("do not create projects on a partial read"),
            }))
        })
        .await;
        assert!(failed.is_err());
        let mismatch = resolve_with(&selected(), |method, body| ready(Ok(match method {
            "ListProjects" | "CreateProject" => json!({}),
            "ReadProject" => json!({"project":{"id":body["id"],"projectResources":{"resources":[{"folderUri": format!("{}/other",uri())}]}}}),
            _ => panic!("unexpected request"),
        }))).await;
        assert!(mismatch.is_err());
    }

    #[test]
    fn workspace_confirms_the_project_and_environment_and_rejects_wrong_receipts() {
        let project = json!({
            "id": "p1",
            "environments":{"environments":[{"id":"e1","resources":{"resources":[{"folderUri":uri()}]}}]}
        });
        let binding = binding_for(&project, &selected()).unwrap();
        let mut body = json!({});
        binding.attach(&mut body);
        assert_eq!(body, json!({"projectId":"p1","environmentId":"e1"}));
        let mut result = json!({"conversation":{"id":"c1","metadata":body}});
        assert_eq!(created_id(&result, Some(&binding)).unwrap(), "c1");
        result["conversation"]["metadata"]["environmentId"] = json!("e2");
        assert!(created_id(&result, Some(&binding)).is_err());
        result["conversation"]["metadata"]["environmentId"] = json!("e1");
        result["conversation"]["metadata"]["projectId"] = json!("other");
        assert!(created_id(&result, Some(&binding)).is_err());
        result["conversation"]["metadata"] = json!({});
        assert!(created_id(&result, Some(&binding)).is_err());
        assert_eq!(created_id(&result, None).unwrap(), "c1");
    }
}
