use crate::ollama::{ChatRequest, Ollama};
use crate::protocol::{DeltaKind, Event, ModelInfo};
use crate::skills::{self, Skills};
use crate::store::{Chat, Message, Store, ToolCall};
use crate::tools;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;
use tokio::sync::{mpsc::UnboundedSender, oneshot};
use tokio_util::sync::CancellationToken;

const MAX_STEPS: usize = 25;
const STOPPED: &str = "Dihentikan.";
const SHORT_OUTPUT: usize = 500;
const CUT: &str = "\n[dipotong agar muat di konteks; baca lagi dengan offset bila perlu]";

pub type Pending = Arc<Mutex<HashMap<String, oneshot::Sender<bool>>>>;

#[derive(Clone)]
pub struct Ctx {
    pub ollama: Ollama,
    pub skills: Skills,
    pub store: Store,
    pub events: UnboundedSender<Event>,
    pub pending: Pending,
    pub cancel: CancellationToken,
    pub think: bool,
    /// Set when a model thought although it was told not to.
    pub thought_anyway: Arc<AtomicBool>,
}

impl Ctx {
    pub fn new(ollama: Ollama, skills: Skills, store: Store, events: UnboundedSender<Event>) -> Self {
        Ctx { ollama, skills, store, events, pending: Pending::default(), cancel: CancellationToken::new(), think: true, thought_anyway: Arc::default() }
    }

    pub fn reply(&self, request_id: &str, allow: bool) {
        if let Some(tx) = self.pending.lock().unwrap().remove(request_id) {
            let _ = tx.send(allow);
        }
    }

    pub(crate) fn emit(&self, event: Event) {
        let _ = self.events.send(event);
    }

    pub(crate) fn fail(&self, chat_id: &str, code: &str, message: String) {
        self.emit(Event::Error { chat_id: Some(chat_id.into()), code: code.into(), message });
    }

    pub(crate) fn push(&self, chat: &mut Chat, message: Message) {
        chat.messages.push(message);
        if let Err(e) = self.store.save(chat) {
            self.fail(&chat.id, "warning", format!("Gagal menyimpan chat: {e}"));
        }
    }

    pub(crate) fn done(&self, chat_id: &str, reason: &str) {
        self.emit(Event::TurnDone { chat_id: chat_id.into(), reason: reason.into() });
    }

    /// History as sent to the model: system prompt first, `/skill` messages expanded.
    fn request(&self, chat: &Chat, model: &ModelInfo, workdir: Option<&Path>) -> ChatRequest {
        let skills = self.skills.list();
        let mut system = String::from("You are ThinkU, an AI agent running on the user's Mac. Reply in the user's language.");
        let mut defs = vec![];
        if let Some(w) = workdir.filter(|_| model.supports_tools) {
            system.push_str(&format!("\nWork folder: {}. Use the tools to inspect files before changing them.", w.display()));
            defs = tools::definitions();
        }
        if model.supports_tools && skills.iter().any(|s| s.enabled) {
            system.push_str("\nSkills (call use_skill to load one before doing a task it covers):\n");
            system.push_str(&skills::prompt_index(&skills));
            defs.push(skills::tool_definition(&skills));
        }
        let mut messages = vec![Message::new("system", system)];
        messages.extend(chat.messages.iter().map(|m| {
            let mut m = m.for_model();
            let slash = m.content.strip_prefix('/').filter(|_| m.role == "user");
            if let Some(body) = slash.and_then(|rest| self.skills.body(rest.split_whitespace().next()?)) {
                m.content = format!("{}\n\n<skill>\n{body}\n</skill>", m.content);
            }
            m
        }));
        fit(&mut messages, model.num_ctx as usize);
        ChatRequest::new(&model.name, messages, defs, model.supports_thinking && self.think, model.num_ctx)
    }

    /// Runs one tool call, asking the user first when needed. `Err` text goes back to the model.
    async fn tool(&self, chat_id: &str, call: &ToolCall, model: &ModelInfo, workdir: Option<&PathBuf>) -> Result<String, String> {
        let (name, args) = (call.function.name.as_str(), &call.function.arguments);
        if self.cancel.is_cancelled() {
            return Err(STOPPED.into());
        }
        if name == "use_skill" {
            let skill = args["name"].as_str().unwrap_or("");
            return self.skills.body(skill).ok_or_else(|| format!("Skill \"{skill}\" tidak ada."));
        }
        let workdir = workdir.filter(|_| model.supports_tools);
        let Some(workdir) = workdir.filter(|_| tools::definitions().iter().any(|d| d["function"]["name"] == name)) else {
            return Err(format!("Tool \"{name}\" tidak tersedia."));
        };
        if tools::needs_permission(name, args, workdir) {
            let request_id = uuid::Uuid::new_v4().to_string();
            let (tx, rx) = oneshot::channel();
            self.pending.lock().unwrap().insert(request_id.clone(), tx);
            self.emit(Event::PermissionRequest {
                chat_id: chat_id.into(),
                request_id: request_id.clone(),
                name: name.into(),
                detail: tools::detail(name, args, workdir),
            });
            let allowed = tokio::select! {
                biased;
                _ = self.cancel.cancelled() => None,
                answer = rx => Some(answer.unwrap_or(false)),
            };
            self.pending.lock().unwrap().remove(&request_id);
            match allowed {
                None => return Err(STOPPED.into()),
                Some(false) => return Err("Pengguna menolak. Jangan mencoba cara lain untuk hal yang sama; jelaskan singkat lalu tunggu arahan pengguna.".into()),
                Some(true) => {}
            }
        }
        tokio::select! {
            biased;
            _ = self.cancel.cancelled() => Err(STOPPED.into()),
            result = tools::execute(name, args, workdir) => result,
        }
    }
}

fn shorten(text: &mut String, max: usize) {
    if text.len() > max {
        let mut end = max.saturating_sub(CUT.len());
        while !text.is_char_boundary(end) {
            end -= 1;
        }
        text.truncate(end);
        text.push_str(CUT);
    }
}

/// Keeps what is sent within the context window, assuming about 4 characters per token:
/// one tool result gets at most a quarter, the whole history three quarters. Old tool
/// results shrink first, then old turns go; the latest user message always stays.
fn fit(messages: &mut Vec<Message>, num_ctx: usize) {
    let budget = num_ctx * 3;
    let size = |m: &[Message]| m.iter().map(|m| m.content.len()).sum::<usize>();
    for m in messages.iter_mut().filter(|m| m.role == "tool") {
        shorten(&mut m.content, num_ctx);
    }
    let mut total = size(messages);
    for m in messages.iter_mut().filter(|m| m.role == "tool") {
        if total <= budget {
            return;
        }
        let before = m.content.len();
        shorten(&mut m.content, SHORT_OUTPUT);
        total -= before - m.content.len();
    }
    while total > budget {
        let Some(latest) = messages.iter().rposition(|m| m.role == "user") else { return };
        if latest <= 1 {
            return;
        }
        // Drop one whole old turn so no tool result is left without its call.
        let next = messages[2..=latest].iter().position(|m| m.role == "user").map_or(latest, |i| i + 2);
        total -= size(&messages[1..next]);
        messages.drain(1..next);
    }
}

pub async fn run_turn(ctx: &Ctx, chat: &mut Chat, model: &ModelInfo) {
    let id = chat.id.clone();
    let workdir = chat.workdir.as_ref().map(PathBuf::from);
    if let Some(w) = workdir.as_ref().filter(|w| !w.is_dir()) {
        return ctx.fail(&id, "other", format!("Folder kerja tidak ditemukan: {}", w.display()));
    }
    let mut steps = 0;
    loop {
        let request = ctx.request(chat, model, workdir.as_deref());
        let loaded = ctx.ollama.loaded().await.is_ok_and(|l| l.iter().any(|m| m["name"] == model.name.as_str()));
        let phase = if loaded { "prompt" } else { "loading_model" };
        ctx.emit(Event::Phase { chat_id: id.clone(), phase: phase.into() });
        let mut thought: Option<(Instant, Instant)> = None;
        let (mut content, mut thinking) = (String::new(), String::new());
        let result = tokio::select! {
            biased;
            _ = ctx.cancel.cancelled() => None,
            r = ctx.ollama.chat(&request, |kind, text| {
                match kind {
                    DeltaKind::Text => content.push_str(text),
                    DeltaKind::Thinking => {
                        thinking.push_str(text);
                        let now = Instant::now();
                        thought = Some((thought.map_or(now, |t| t.0), now));
                    }
                }
                ctx.emit(Event::Delta { chat_id: id.clone(), kind, text: text.into() });
            }) => Some(r),
        };
        let thinking_ms = thought.map(|(from, to)| (to - from).as_millis() as u64);
        let message = match result {
            Some(Ok(mut m)) => {
                if !ctx.think && m.thinking.is_some() {
                    ctx.thought_anyway.store(true, Ordering::Relaxed);
                }
                m.thinking_ms = thinking_ms;
                if let Some(stats) = m.stats.as_mut() {
                    stats.num_ctx = model.num_ctx;
                    ctx.emit(Event::Stats { chat_id: id.clone(), stats: stats.clone() });
                }
                m
            }
            stopped_or_failed => {
                if !content.is_empty() {
                    let thinking = Some(thinking).filter(|t| !t.is_empty());
                    ctx.push(chat, Message { thinking, thinking_ms, ..Message::new("assistant", content) });
                }
                match stopped_or_failed {
                    Some(Err(e)) => ctx.fail(&id, e.code(), e.to_string()),
                    _ => ctx.done(&id, "stopped"),
                }
                return;
            }
        };
        let calls = message.tool_calls.clone();
        ctx.push(chat, message);
        if calls.is_empty() {
            return ctx.done(&id, "done");
        }
        for call in &calls {
            let name = call.function.name.clone();
            let call_id = uuid::Uuid::new_v4().to_string();
            ctx.emit(Event::ToolStart {
                chat_id: id.clone(),
                call_id: call_id.clone(),
                name: name.clone(),
                summary: tools::summary(&name, &call.function.arguments),
            });
            let result = if steps < MAX_STEPS {
                ctx.tool(&id, call, model, workdir.as_ref()).await
            } else {
                Err("Batas langkah tercapai.".into())
            };
            steps += 1;
            let ok = result.is_ok();
            let output = result.unwrap_or_else(|e| e);
            ctx.emit(Event::ToolEnd { chat_id: id.clone(), call_id, ok, output: output.clone() });
            ctx.push(chat, Message { tool_name: Some(name), ..Message::new("tool", output) });
        }
        if ctx.cancel.is_cancelled() {
            return ctx.done(&id, "stopped");
        }
        if steps >= MAX_STEPS {
            return ctx.done(&id, "step_limit");
        }
    }
}
