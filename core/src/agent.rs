//! One turn of a chat, run by ocd and translated into our events and history.
use crate::ocd::{scan, Api, Ocd};
use crate::ollama::{split_leak, Ollama};
use crate::protocol::{DeltaKind, Event, ModelInfo};
use crate::skills::Skills;
use crate::store::{Chat, Message, Session, Stats, Store, ToolCall, ToolFunction};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::sync::mpsc::UnboundedSender;
use tokio::sync::oneshot;
use tokio_util::sync::CancellationToken;

pub type Pending = Arc<Mutex<HashMap<String, oneshot::Sender<bool>>>>;

const MAX_STEPS: u32 = 25;
const MAX_OUTPUT: usize = 20_000;
const MAX_HISTORY: usize = 12_000;

pub struct Ctx {
    pub ollama: Ollama,
    pub ocd: Ocd,
    pub skills: Skills,
    pub store: Store,
    pub events: UnboundedSender<Event>,
    pub pending: Pending,
    pub cancel: CancellationToken,
    pub think: bool,
    /// Set when the model thought although it was told not to.
    pub thought_anyway: Arc<AtomicBool>,
}

fn clip(text: &str) -> String {
    match text.char_indices().nth(MAX_OUTPUT) {
        Some((end, _)) => format!("{}\n… (dipotong)", &text[..end]),
        None => text.to_string(),
    }
}

/// What was said before, for a session that did not see it.
fn recap(messages: &[Message]) -> String {
    let lines: String = messages
        .iter()
        .filter(|m| matches!(m.role.as_str(), "user" | "assistant") && !m.content.is_empty())
        .map(|m| format!("{}: {}\n", if m.role == "user" { "Pengguna" } else { "Asisten" }, m.content))
        .collect();
    let skip = lines.chars().count().saturating_sub(MAX_HISTORY);
    lines.chars().skip(skip).collect()
}

fn rule(action: &str, resource: &str, effect: &str) -> Value {
    json!({"action": action, "resource": resource, "effect": effect})
}

/// Everything is denied unless listed; later rules win.
fn rules(folder: Option<&str>, skills: &[String], searches: bool) -> Vec<Value> {
    let mut rules = vec![rule("*", "*", "deny"), rule("webfetch", "*", "ask"), rule("websearch", "*", "ask")];
    rules.extend(skills.iter().map(|s| rule("skill", s, "allow")));
    let Some(folder) = folder else { return rules };
    let risks = scan(folder.as_ref());
    rules.push(rule("read", "*", "allow"));
    rules.extend([rule("read", "*.env", "ask"), rule("read", "*.env.*", "ask"), rule("read", "*.env.example", "allow")]);
    for link in &risks.links {
        rules.extend([rule("read", link, "ask"), rule("read", &format!("{link}/*"), "ask")]);
    }
    if searches {
        // Their resource is the pattern, not the files, so the whole tool asks or none of it does.
        let leaves = !risks.links.is_empty() || risks.unsure;
        let effect = |ask: bool| if ask { "ask" } else { "allow" };
        rules.extend([rule("grep", "*", effect(leaves || risks.secrets)), rule("glob", "*", effect(leaves))]);
    }
    for action in ["edit", "shell", "external_directory"] {
        rules.push(rule(action, "*", "ask"));
    }
    rules
}

#[derive(Default)]
struct Step {
    text: String,
    thinking: String,
    calls: Vec<ToolCall>,
    results: Vec<Message>,
    first_token: Option<Instant>,
    /// When the model finished its reply; tools and questions come after.
    streamed: Option<Instant>,
    thought_at: Option<Instant>,
    thinking_ms: u64,
}

impl Step {
    fn token(&mut self) {
        self.first_token.get_or_insert_with(Instant::now);
    }

    fn end_thinking(&mut self) {
        if let Some(since) = self.thought_at.take() {
            self.thinking_ms += since.elapsed().as_millis() as u64;
        }
    }
}

struct Call {
    name: String,
    input: Value,
}

struct Run<'a> {
    ctx: &'a Ctx,
    api: Api,
    chat: &'a mut Chat,
    session: String,
    folder: Option<String>,
    num_ctx: u32,
    step: Step,
    calls: HashMap<String, Call>,
    /// When the model was last asked for something.
    asked: Instant,
}

impl Ctx {
    fn emit(&self, event: Event) {
        let _ = self.events.send(event);
    }

    pub fn fail(&self, chat: &str, code: &str, message: String) {
        self.emit(Event::Error { chat_id: Some(chat.into()), code: code.into(), message });
    }

    fn done(&self, chat: &str, reason: &str) {
        self.emit(Event::TurnDone { chat_id: chat.into(), reason: reason.into() });
    }

    fn save(&self, chat: &mut Chat) {
        if let Err(e) = self.store.save(chat) {
            self.fail(&chat.id, "warning", format!("Gagal menyimpan chat: {e}"));
        }
    }
}

/// Where the session works and whether that is a folder the user chose.
fn location(ctx: &Ctx, chat: &Chat) -> Result<(String, Option<String>), String> {
    match &chat.workdir {
        Some(path) => {
            let dir = std::fs::canonicalize(path).ok().filter(|p| p.is_dir()).ok_or_else(|| format!("Folder kerja tidak ditemukan: {path}"))?;
            let dir = dir.display().to_string();
            Ok((dir.clone(), Some(dir)))
        }
        None => Ok((ctx.ocd.no_folder().map_err(|e| e.to_string())?.display().to_string(), None)),
    }
}

/// Finds or makes the chat's session. Returns it and what the model still has to be told.
async fn session(ctx: &Ctx, api: &Api, chat: &mut Chat, dir: &str, rules: Vec<Value>, model: Value) -> Result<(String, String), String> {
    if let Some(old) = chat.session.clone() {
        let path = format!("/api/session/{}", old.id);
        if old.dir == dir && api.get(&path).await.is_ok() {
            api.patch(&path, json!({"permissions": rules, "title": chat.title})).await?;
            api.post(&format!("{path}/model"), json!({ "model": model })).await?;
            return Ok((old.id, String::new()));
        }
    }
    let body = json!({"location": {"directory": dir}, "permissions": rules, "title": chat.title, "model": model});
    let created = api.post("/api/session", body).await?;
    let id = created["data"]["id"].as_str().ok_or("Mesin agent tidak memberi sesi.")?.to_string();
    chat.session = Some(Session { id: id.clone(), dir: dir.to_string() });
    ctx.save(chat);
    let before = chat.messages.iter().rposition(|m| m.role == "user").unwrap_or(0);
    let history = recap(&chat.messages[..before]);
    let history = if history.is_empty() { history } else { format!("<riwayat percakapan sebelumnya>\n{history}</riwayat>\n\n") };
    Ok((id, history))
}

/// Runs the last message of `chat` through ocd. Always ends with `TurnDone` or an error.
pub async fn run_turn(ctx: &Ctx, chat: &mut Chat, model: &ModelInfo, config: String) {
    let id = chat.id.clone();
    let (dir, folder) = match location(ctx, chat) {
        Ok(found) => found,
        Err(e) => return ctx.fail(&id, "other", e),
    };
    let enabled: Vec<_> = ctx.skills.list().into_iter().filter(|s| s.enabled).collect();
    let loaded = ctx.ollama.loaded().await.unwrap_or_default().iter().any(|m| m["name"] == model.name.as_str());
    ctx.emit(Event::Phase { chat_id: id.clone(), phase: if loaded { "prompt" } else { "loading_model" }.into() });

    let names: Vec<String> = enabled.iter().map(|s| s.name.clone()).collect();
    let mut reference = json!({"providerID": "ollama", "id": model.name});
    if !ctx.think && model.supports_thinking {
        reference["variant"] = json!("off");
    }
    let setup = async {
        let api = ctx.ocd.api(config, &ctx.skills, &enabled).await?;
        let rules = rules(folder.as_deref(), &names, ctx.ocd.searches());
        let (session, history) = session(ctx, &api, chat, &dir, rules, reference).await?;
        let events = api.events().await?;
        Ok::<_, String>((api, session, history, events))
    };
    let (api, session, history, mut events) = tokio::select! {
        _ = ctx.cancel.cancelled() => return ctx.done(&id, "stopped"),
        setup = setup => match setup {
            Ok(ready) => ready,
            Err(e) => return ctx.fail(&id, "other", e),
        },
    };

    let text = match chat.messages.last() {
        Some(m) if m.role == "user" => m.content.clone(),
        _ => "Lanjutkan.".to_string(),
    };
    let skill = text.strip_prefix('/').and_then(|t| t.split_whitespace().next()).filter(|n| names.iter().any(|s| s == n));
    let mut prompt = json!({"text": format!("{history}{text}")});
    if let Some(skill) = skill {
        prompt["skills"] = json!([{"id": skill}]);
    }
    let asked = Instant::now();
    if let Err(e) = api.post(&format!("/api/session/{session}/prompt"), prompt).await {
        return ctx.fail(&id, "other", e);
    }

    let mut run = Run { ctx, api, chat, session, folder, num_ctx: model.num_ctx, step: Step::default(), calls: HashMap::new(), asked };
    let mut steps = 0;
    let mut failure = String::new();
    // Set once we asked ocd to stop; the reason is what the turn ends with.
    let mut stopping: Option<&str> = None;
    loop {
        let event = tokio::select! {
            _ = ctx.cancel.cancelled(), if stopping.is_none() => {
                run.interrupt().await;
                stopping = Some("stopped");
                continue;
            }
            _ = tokio::time::sleep(Duration::from_secs(10)), if stopping.is_some() => break,
            event = events.next() => event,
        };
        let Some(event) = event else {
            run.flush();
            return ctx.fail(&id, "other", "Mesin agent berhenti di tengah jalan. Kirim ulang pesan.".into());
        };
        let data = &event["data"];
        if data["sessionID"] != run.session.as_str() {
            continue;
        }
        match event["type"].as_str().unwrap_or_default() {
            "session.step.started" => run.step = Step::default(),
            "session.step.streamed" => run.step.streamed = Some(Instant::now()),
            "session.reasoning.started" => {
                run.step.token();
                run.step.thought_at = Some(Instant::now());
            }
            "session.reasoning.delta" => run.delta(DeltaKind::Thinking, data),
            "session.reasoning.ended" => run.step.end_thinking(),
            "session.text.delta" => run.delta(DeltaKind::Text, data),
            "session.tool.input.started" => {
                run.step.token();
                let call = Call { name: data["name"].as_str().unwrap_or("alat").to_string(), input: Value::Null };
                run.calls.insert(data["id"].as_str().unwrap_or_default().to_string(), call);
            }
            "session.tool.called" => run.tool_called(data),
            "session.tool.success" => run.tool_ended(data, true),
            "session.tool.failed" => run.tool_ended(data, false),
            "permission.asked" => {
                if !run.ask(data).await && stopping.is_none() {
                    run.interrupt().await;
                    stopping = Some("stopped");
                }
            }
            "session.step.ended" => {
                run.step_ended(data);
                steps += 1;
                if steps >= MAX_STEPS && data["finish"] == "tool-calls" && stopping.is_none() {
                    run.interrupt().await;
                    stopping = Some("step_limit");
                }
            }
            "session.step.failed" => failure = data["error"]["message"].as_str().unwrap_or_default().to_string(),
            "session.execution.failed" => {
                run.flush();
                let message = data["error"]["message"].as_str().filter(|m| !m.is_empty()).unwrap_or(&failure);
                let code = if message.contains("memory") { "out_of_memory" } else { "other" };
                return ctx.fail(&id, code, format!("Mesin agent: {message}"));
            }
            "session.execution.succeeded" | "session.execution.interrupted" => break,
            _ => {}
        }
    }
    run.flush();
    ctx.done(&id, stopping.unwrap_or("done"));
}

impl Run<'_> {
    async fn interrupt(&self) {
        let _ = self.api.post(&format!("/api/session/{}/interrupt", self.session), Value::Null).await;
    }

    fn delta(&mut self, kind: DeltaKind, data: &Value) {
        let text = data["delta"].as_str().unwrap_or_default();
        if text.is_empty() {
            return;
        }
        self.step.token();
        if kind == DeltaKind::Text {
            self.step.end_thinking();
            self.step.text.push_str(text);
        } else {
            self.step.thinking.push_str(text);
        }
        self.ctx.emit(Event::Delta { chat_id: self.chat.id.clone(), kind, text: text.into() });
    }

    /// The part of a tool's input worth showing, relative to the folder.
    fn target(&self, input: &Value) -> String {
        let text = ["command", "pattern", "path", "url", "id"].iter().find_map(|k| input[*k].as_str()).unwrap_or_default();
        match &self.folder {
            Some(folder) => text.strip_prefix(&format!("{folder}/")).unwrap_or(text).to_string(),
            None => text.to_string(),
        }
    }

    fn tool_called(&mut self, data: &Value) {
        let call_id = data["id"].as_str().unwrap_or_default().to_string();
        let input = data["input"].clone();
        let target = self.target(&input);
        let call = self.calls.entry(call_id.clone()).or_insert_with(|| Call { name: "alat".into(), input: Value::Null });
        call.input = input.clone();
        let name = call.name.clone();
        self.step.end_thinking();
        self.step.calls.push(ToolCall { function: ToolFunction { name: name.clone(), arguments: input } });
        let summary = format!("{name} {target}").trim().to_string();
        self.ctx.emit(Event::ToolStart { chat_id: self.chat.id.clone(), call_id, name, summary });
    }

    fn tool_ended(&mut self, data: &Value, ok: bool) {
        let call_id = data["id"].as_str().unwrap_or_default().to_string();
        let output = if ok {
            data["content"].as_array().into_iter().flatten().filter_map(|c| c["text"].as_str()).collect::<Vec<_>>().join("\n")
        } else {
            data["error"]["message"].as_str().unwrap_or("Gagal.").to_string()
        };
        let output = clip(&output);
        let name = self.calls.get(&call_id).map(|c| c.name.clone());
        self.step.results.push(Message { tool_name: name, ..Message::new("tool", output.clone()) });
        self.ctx.emit(Event::ToolEnd { chat_id: self.chat.id.clone(), call_id, ok, output });
    }

    /// Shows the card and passes the answer on. False when the turn was stopped instead.
    async fn ask(&mut self, data: &Value) -> bool {
        let request = data["id"].as_str().unwrap_or_default().to_string();
        let action = data["action"].as_str().unwrap_or_default();
        let call = data["source"]["id"].as_str().and_then(|id| self.calls.get(id));
        let input = call.map(|c| c.input.clone()).unwrap_or(Value::Null);
        let resources: Vec<&str> = data["resources"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
        let resources = resources.join("\n");
        let patches: String = data["metadata"]["files"].as_array().into_iter().flatten().filter_map(|f| f["patch"].as_str()).collect();
        let (name, detail) = match action {
            "edit" => {
                let name = if call.is_some_and(|c| c.name == "write") { "write_file" } else { "edit_file" };
                (name, if patches.is_empty() { resources } else { format!("{resources}\n\n{patches}") })
            }
            "shell" => ("run_command", input["command"].as_str().map(str::to_string).unwrap_or(resources)),
            "webfetch" | "websearch" => ("web", input["url"].as_str().or(input["query"].as_str()).map(str::to_string).unwrap_or(resources)),
            "external_directory" => ("external_directory", format!("{resources}\n\n{}", self.target(&input))),
            "read" => ("read_file", resources),
            "grep" | "glob" => ("search_files", resources),
            other => (other, resources),
        };
        let (tx, rx) = oneshot::channel();
        self.ctx.pending.lock().unwrap().insert(request.clone(), tx);
        self.ctx.emit(Event::PermissionRequest { chat_id: self.chat.id.clone(), request_id: request.clone(), name: name.into(), detail: clip(&detail) });
        let allow = tokio::select! {
            _ = self.ctx.cancel.cancelled() => None,
            allow = rx => Some(allow.unwrap_or(false)),
        };
        self.ctx.pending.lock().unwrap().remove(&request);
        let Some(allow) = allow else { return false };
        // A message with the refusal lets the model carry on instead of ending the turn.
        let reply = if allow { json!({"decision": "once"}) } else { json!({"decision": "reject", "message": "Pengguna menolak aksi ini. Jangan dicoba lagi."}) };
        if let Err(e) = self.api.post(&format!("/api/session/{}/permission/{request}/reply", self.session), reply).await {
            self.ctx.fail(&self.chat.id, "warning", e);
        }
        true
    }

    fn step_ended(&mut self, data: &Value) {
        self.step.end_thinking();
        let tokens = &data["tokens"];
        let n = |v: &Value| v.as_u64().unwrap_or(0);
        let now = Instant::now();
        let end = self.step.streamed.unwrap_or(now);
        let started = self.asked;
        let first = self.step.first_token.unwrap_or(end);
        self.asked = now;
        let ms = |from: Instant, to: Instant| to.saturating_duration_since(from).as_millis() as u64;
        let stats = Stats {
            prompt_tokens: n(&tokens["input"]) + n(&tokens["cache"]["read"]) + n(&tokens["cache"]["write"]),
            output_tokens: n(&tokens["output"]) + n(&tokens["reasoning"]),
            load_ms: 0,
            prompt_ms: ms(started, first),
            eval_ms: ms(first, end),
            total_ms: ms(started, end),
            num_ctx: self.num_ctx,
        };
        self.keep(Some(stats.clone()));
        self.ctx.emit(Event::Stats { chat_id: self.chat.id.clone(), stats });
    }

    /// Moves what the current step produced into the chat and saves it.
    fn keep(&mut self, stats: Option<Stats>) {
        let step = std::mem::take(&mut self.step);
        if step.text.is_empty() && step.thinking.is_empty() && step.calls.is_empty() {
            return;
        }
        let mut message = Message::new("assistant", step.text);
        if !step.thinking.is_empty() {
            message.thinking = Some(step.thinking);
            message.thinking_ms = Some(step.thinking_ms);
        }
        message.tool_calls = step.calls;
        message.stats = stats;
        if !self.ctx.think && message.content.contains("</think>") {
            split_leak(&mut message);
            self.ctx.thought_anyway.store(true, Ordering::Relaxed);
        }
        // Each call needs a result, or the saved history no longer lines up.
        let mut results = step.results;
        results.resize_with(message.tool_calls.len(), || Message::new("tool", "Dibatalkan."));
        self.chat.messages.push(message);
        self.chat.messages.extend(results);
        self.ctx.save(self.chat);
    }

    /// Keeps a reply that was cut short.
    fn flush(&mut self) {
        self.step.end_thinking();
        self.keep(None);
    }
}
