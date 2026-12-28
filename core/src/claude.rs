//! The second engine: the bundled Claude Code CLI, pointed at the local Ollama.
use crate::agent::Ctx;
use crate::protocol::{DeltaKind, Event, ModelInfo};
use crate::store::{Chat, Message, Stats, ToolCall, ToolFunction};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::PathBuf;
use std::process::Stdio;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::process::{ChildStdin, Command};
use tokio::sync::oneshot;

const STOPPED: &str = "Dihentikan.";
const DENIED: &str = "Pengguna menolak. Jangan mencoba cara lain untuk hal yang sama; jelaskan singkat lalu tunggu arahan pengguna.";

#[derive(Debug, Clone)]
pub struct Claude {
    pub bin: PathBuf,
    /// Our own configuration folder; the user's Claude Code setup is never read.
    pub home: PathBuf,
    pub base_url: String,
}

/// The names the app already knows how to describe.
fn app_name(tool: &str) -> String {
    match tool {
        "Bash" => "run_command",
        "Write" => "write_file",
        "Edit" => "edit_file",
        "Read" => "read_file",
        "Grep" | "Glob" => "search",
        "Skill" => "use_skill",
        other => other,
    }
    .to_string()
}

fn app_args(input: &Value) -> Value {
    let mut args = input.clone();
    for (theirs, ours) in [("file_path", "path"), ("old_string", "old_text"), ("new_string", "new_text"), ("skill", "name")] {
        if let Some(v) = input.get(theirs) {
            args[ours] = v.clone();
        }
    }
    args
}

fn card(name: &str, input: &Value) -> String {
    let args = app_args(input);
    let get = |k: &str| args[k].as_str().unwrap_or("?").to_string();
    match name {
        "Bash" => get("command"),
        "Write" => format!("{}\n\n{}", get("path"), get("content")),
        "Edit" => format!("{}\n\n--- lama\n{}\n+++ baru\n{}", get("path"), get("old_text"), get("new_text")),
        _ => format!("{name}\n{}", serde_json::to_string_pretty(input).unwrap_or_default()),
    }
}

impl Claude {
    /// Writes our settings and mirrors the enabled skills, so the CLI sees what ThinkU does.
    fn prepare(&self, ctx: &Ctx) -> std::io::Result<bool> {
        let skills_dir = self.home.join("skills");
        std::fs::create_dir_all(&self.home)?;
        // Every command asks, including the read-only ones the CLI would run on its own.
        std::fs::write(self.home.join("settings.json"), json!({"permissions":{"ask":["Bash"]}}).to_string())?;
        let _ = std::fs::remove_dir_all(&skills_dir);
        let mut any = false;
        for skill in ctx.skills.list().into_iter().filter(|s| s.enabled) {
            crate::skills::copy_dir(&ctx.skills.path(&skill.name), &skills_dir.join(&skill.name))?;
            any = true;
        }
        Ok(any)
    }

    fn command(&self, chat: &Chat, model: &ModelInfo, think: bool, skills: bool, session: (&str, &str)) -> std::io::Result<Command> {
        let mut tools = vec![];
        if chat.workdir.is_some() {
            tools.extend(["Read", "Write", "Edit", "Bash", "Glob", "Grep"]);
        }
        if skills {
            tools.push("Skill");
        }
        let cwd = match &chat.workdir {
            Some(w) => PathBuf::from(w),
            None => self.home.join("scratch"),
        };
        if chat.workdir.is_none() {
            std::fs::create_dir_all(&cwd)?;
        }
        let mut cmd = Command::new(&self.bin);
        cmd.args(["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages"])
            .args(["--permission-prompt-tool", "stdio", "--permission-mode", "default"])
            .args(["--strict-mcp-config", "--setting-sources", "user"])
            .args(["--model", &model.name, "--tools", &tools.join(",")])
            .args([session.0, session.1])
            .current_dir(cwd)
            .env_clear();
        for key in ["HOME", "USER", "PATH", "TMPDIR", "LANG", "SHELL"] {
            if let Some(v) = std::env::var_os(key) {
                cmd.env(key, v);
            }
        }
        cmd.env("CLAUDE_CONFIG_DIR", &self.home)
            .env("ANTHROPIC_BASE_URL", &self.base_url)
            .env("ANTHROPIC_AUTH_TOKEN", "ollama")
            .env("ANTHROPIC_API_KEY", "")
            .env("ANTHROPIC_DEFAULT_HAIKU_MODEL", &model.name)
            .env("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1")
            .env("DISABLE_AUTOUPDATER", "1");
        if !think {
            cmd.env("MAX_THINKING_TOKENS", "0");
        }
        cmd.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).process_group(0).kill_on_drop(true);
        Ok(cmd)
    }
}

/// What one assistant message has collected so far.
#[derive(Default)]
struct Draft {
    message: Message,
    thinking: String,
}

impl Draft {
    fn flush(&mut self, ctx: &Ctx, chat: &mut Chat) {
        let Draft { mut message, thinking } = std::mem::take(self);
        if message.content.is_empty() && thinking.is_empty() && message.tool_calls.is_empty() {
            return;
        }
        message.role = "assistant".into();
        message.thinking = Some(thinking).filter(|t| !t.is_empty());
        if !ctx.think {
            crate::ollama::split_leak(&mut message);
            if message.thinking.is_some() {
                ctx.thought_anyway.store(true, std::sync::atomic::Ordering::Relaxed);
            }
        }
        ctx.push(chat, message);
    }
}

async fn write(stdin: &mut ChildStdin, value: Value) -> bool {
    stdin.write_all(format!("{value}\n").as_bytes()).await.is_ok()
}

/// Asks the app; `None` means the turn was stopped while waiting.
async fn ask(ctx: &Ctx, chat_id: &str, tool: &str, input: &Value) -> Option<bool> {
    let request_id = uuid::Uuid::new_v4().to_string();
    let (tx, rx) = oneshot::channel();
    ctx.pending.lock().unwrap().insert(request_id.clone(), tx);
    ctx.emit(Event::PermissionRequest {
        chat_id: chat_id.into(),
        request_id: request_id.clone(),
        name: app_name(tool),
        detail: card(tool, input),
    });
    let answer = tokio::select! {
        biased;
        _ = ctx.cancel.cancelled() => None,
        a = rx => Some(a.unwrap_or(false)),
    };
    ctx.pending.lock().unwrap().remove(&request_id);
    answer
}

pub async fn run_claude(ctx: &Ctx, claude: &Claude, chat: &mut Chat, model: &ModelInfo) {
    let id = chat.id.clone();
    let Some(prompt) = chat.messages.iter().rev().find(|m| m.role == "user").map(|m| m.content.clone()) else { return };
    let skills = match claude.prepare(ctx) {
        Ok(any) => any,
        Err(e) => return ctx.fail(&id, "other", format!("Gagal menyiapkan Claude Code: {e}")),
    };
    let session = match &chat.claude_session {
        Some(s) => ("--resume", s.clone()),
        None => ("--session-id", uuid::Uuid::new_v4().to_string()),
    };
    let child = claude
        .command(chat, model, ctx.think, skills, (session.0, &session.1))
        .and_then(|mut c| c.spawn());
    let mut child = match child {
        Ok(c) => c,
        Err(e) => return ctx.fail(&id, "other", format!("Claude Code tidak bisa dijalankan: {e}")),
    };
    let group = child.id().map(|p| p as i32);
    let (Some(mut stdin), Some(stdout), Some(stderr)) = (child.stdin.take(), child.stdout.take(), child.stderr.take()) else { return };
    let errors = tokio::spawn(async move {
        let mut text = String::new();
        let _ = BufReader::new(stderr).take(8000).read_to_string(&mut text).await;
        text
    });
    ctx.emit(Event::Phase { chat_id: id.clone(), phase: "prompt".into() });
    write(&mut stdin, json!({"type":"user","message":{"role":"user","content":prompt},"parent_tool_use_id":null,"session_id":""})).await;

    let mut lines = BufReader::new(stdout).lines();
    let mut draft = Draft::default();
    // Tool calls still waiting for their result: id -> app name.
    let mut open: HashMap<String, String> = HashMap::new();
    let mut finished = false;
    loop {
        let line = tokio::select! {
            biased;
            _ = ctx.cancel.cancelled() => None,
            l = lines.next_line() => match l { Ok(Some(l)) => Some(l), _ => break },
        };
        let Some(line) = line else { break };
        let Ok(e) = serde_json::from_str::<Value>(&line) else { continue };
        match e["type"].as_str().unwrap_or("") {
            "stream_event" => {
                let delta = &e["event"]["delta"];
                let (kind, text) = match delta["type"].as_str() {
                    Some("text_delta") => (DeltaKind::Text, delta["text"].as_str()),
                    Some("thinking_delta") => (DeltaKind::Thinking, delta["thinking"].as_str()),
                    _ => continue,
                };
                if let Some(text) = text.filter(|t| !t.is_empty()) {
                    ctx.emit(Event::Delta { chat_id: id.clone(), kind, text: text.into() });
                }
            }
            "assistant" => {
                // The session exists from the first reply on.
                chat.claude_session = Some(session.1.clone());
                for block in e["message"]["content"].as_array().into_iter().flatten() {
                    match block["type"].as_str() {
                        Some("text") => draft.message.content.push_str(block["text"].as_str().unwrap_or("")),
                        Some("thinking") => draft.thinking.push_str(block["thinking"].as_str().unwrap_or("")),
                        Some("tool_use") => {
                            let call_id = block["id"].as_str().unwrap_or("").to_string();
                            let name = app_name(block["name"].as_str().unwrap_or("?"));
                            let arguments = app_args(&block["input"]);
                            ctx.emit(Event::ToolStart {
                                chat_id: id.clone(),
                                call_id: call_id.clone(),
                                name: name.clone(),
                                summary: crate::tools::summary(&name, &arguments),
                            });
                            open.insert(call_id, name.clone());
                            draft.message.tool_calls.push(ToolCall { function: ToolFunction { name, arguments } });
                        }
                        _ => {}
                    }
                }
            }
            "user" => {
                for block in e["message"]["content"].as_array().into_iter().flatten() {
                    let Some(call_id) = block["tool_use_id"].as_str() else { continue };
                    let Some(name) = open.remove(call_id) else { continue };
                    draft.flush(ctx, chat);
                    let output = match &block["content"] {
                        Value::String(s) => s.clone(),
                        other => other.as_array().into_iter().flatten().filter_map(|b| b["text"].as_str()).collect::<Vec<_>>().join("\n"),
                    };
                    let ok = !block["is_error"].as_bool().unwrap_or(false);
                    ctx.emit(Event::ToolEnd { chat_id: id.clone(), call_id: call_id.into(), ok, output: output.clone() });
                    ctx.push(chat, Message { tool_name: Some(name), ..Message::new("tool", output) });
                }
            }
            "control_request" => {
                let request = &e["request"];
                let response = if request["subtype"] == "can_use_tool" {
                    let input = &request["input"];
                    let tool = request["tool_name"].as_str().unwrap_or("?");
                    let Some(allowed) = ask(ctx, &id, tool, input).await else { break };
                    let body = if allowed {
                        json!({"behavior":"allow","updatedInput":input})
                    } else {
                        json!({"behavior":"deny","message":DENIED})
                    };
                    json!({"subtype":"success","request_id":e["request_id"],"response":body})
                } else {
                    json!({"subtype":"error","request_id":e["request_id"],"error":"tidak didukung"})
                };
                write(&mut stdin, json!({"type":"control_response","response":response})).await;
            }
            "result" => {
                finished = true;
                draft.flush(ctx, chat);
                let usage = &e["usage"];
                let n = |k: &str| usage[k].as_u64().unwrap_or(0);
                let stats = Stats {
                    prompt_tokens: n("input_tokens") + n("cache_read_input_tokens"),
                    output_tokens: n("output_tokens"),
                    eval_ms: e["duration_api_ms"].as_u64().unwrap_or(0),
                    total_ms: e["duration_ms"].as_u64().unwrap_or(0),
                    num_ctx: model.num_ctx,
                    ..Stats::default()
                };
                if let Some(last) = chat.messages.last_mut().filter(|m| m.role == "assistant") {
                    last.stats = Some(stats.clone());
                }
                if let Err(e) = ctx.store.save(chat) {
                    ctx.fail(&id, "warning", format!("Gagal menyimpan chat: {e}"));
                }
                ctx.emit(Event::Stats { chat_id: id.clone(), stats });
                if e["is_error"].as_bool().unwrap_or(false) {
                    ctx.fail(&id, "other", format!("Claude Code: {}", e["result"].as_str().unwrap_or("gagal")));
                } else {
                    ctx.done(&id, "done");
                }
                break;
            }
            _ => {}
        }
    }
    drop(stdin);
    if let Some(pid) = group {
        // Finished or not, nothing the CLI started may keep running.
        if !finished || tokio::time::timeout(std::time::Duration::from_secs(5), child.wait()).await.is_err() {
            unsafe { libc::killpg(pid, libc::SIGKILL) };
            let _ = child.wait().await;
        }
    }
    if finished {
        return;
    }
    draft.flush(ctx, chat);
    let stopped = ctx.cancel.is_cancelled();
    let unanswered: Vec<String> = chat
        .messages
        .iter()
        .rev()
        .find(|m| !m.tool_calls.is_empty())
        .map(|m| m.tool_calls.iter().map(|c| c.function.name.clone()).filter(|n| open.values().any(|o| o == n)).collect())
        .unwrap_or_default();
    for name in unanswered {
        ctx.push(chat, Message { tool_name: Some(name), ..Message::new("tool", STOPPED) });
    }
    if stopped {
        ctx.done(&id, "stopped");
    } else {
        let text = errors.await.unwrap_or_default();
        let last = text.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("berhenti tanpa jawaban");
        ctx.fail(&id, "other", format!("Claude Code: {last}"));
    }
}
