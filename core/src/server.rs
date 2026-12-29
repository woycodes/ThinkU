use crate::agent::{run_turn, Ctx, Pending};
use crate::hub::Hub;
use crate::relocate;
use crate::ocd::{self, Ocd};
use crate::runner::{Runner, ServerSettings, Status};
use crate::ollama::{Ollama, OllamaError};
use crate::mcp;
use crate::protocol::{Command, Effort, Event, McpInfo, ModelInfo};
use crate::skills::Skills;
use crate::store::{Chat, Message, Store};
use serde_json::{json, Value};
use std::sync::atomic::Ordering;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::mpsc::{unbounded_channel, UnboundedSender};
use tokio::task::JoinHandle;
use tokio_util::sync::CancellationToken;

#[derive(Default)]
pub struct Config {
    pub data_dir: PathBuf,
    /// Use this Ollama as it is; otherwise the settings decide and we may start one.
    pub ollama_url: Option<String>,
    pub ollama_bin: Option<PathBuf>,
    /// The agent engine.
    pub ocd_bin: Option<PathBuf>,
    /// ripgrep for its search tools.
    pub rg_bin: Option<PathBuf>,
    /// Where models go until the user picks another folder.
    pub models_dir: Option<PathBuf>,
    /// In place of Hugging Face, for tests.
    pub hub_url: Option<String>,
}

#[derive(Clone)]
struct Settings(PathBuf);

impl Settings {
    fn read(&self) -> Value {
        std::fs::read(&self.0).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_else(|| json!({}))
    }
    fn server(&self, models_dir: &str) -> ServerSettings {
        let mut s: ServerSettings = serde_json::from_value(self.read()["server"].clone()).unwrap_or_default();
        if s.models_dir.is_empty() {
            s.models_dir = models_dir.into();
        }
        s.checked()
    }
    fn always_thinks(&self, model: &str) -> bool {
        self.read()["always_thinks"][model].as_bool().unwrap_or(false)
    }
    fn set_always_thinks(&self, model: &str) -> std::io::Result<()> {
        let mut all = self.read();
        all["always_thinks"][model] = json!(true);
        self.write(all)
    }
    fn set_server(&self, server: &ServerSettings) -> std::io::Result<()> {
        let mut all = self.read();
        all["server"] = json!(server);
        self.write(all)
    }
    fn mcp(&self) -> mcp::Servers {
        serde_json::from_value(self.read()["mcp"].clone()).unwrap_or_default()
    }
    fn change_mcp(&self, change: impl FnOnce(&mut mcp::Servers)) -> std::io::Result<()> {
        let mut servers = self.mcp();
        change(&mut servers);
        let mut all = self.read();
        all["mcp"] = json!(servers);
        self.write(all)
    }
    fn write(&self, all: Value) -> std::io::Result<()> {
        std::fs::create_dir_all(self.0.parent().unwrap_or(Path::new(".")))?;
        // MCP servers often come with keys.
        ocd::write_private(&self.0, &all.to_string())
    }
}

struct Turn {
    cancel: CancellationToken,
    task: JoinHandle<()>,
}

struct Server {
    ollama: Ollama,
    skills: Skills,
    store: Store,
    settings: Settings,
    events: UnboundedSender<Event>,
    pending: Pending,
    turns: HashMap<String, Turn>,
    /// Downloads by model name.
    pulls: HashMap<String, Turn>,
    hub: Hub,
    server: ServerSettings,
    default_models: String,
    /// Absent when the caller supplied its own Ollama.
    runner: Option<Runner>,
    ocd: Option<Ocd>,
    external_url: String,
    /// The move of the models folder under way, and where its result comes back.
    moving: Option<Move>,
    moved: UnboundedSender<Moved>,
}

struct Move {
    cancel: CancellationToken,
    task: JoinHandle<()>,
    /// Whether our server was up and should come back.
    restart: bool,
}

struct Moved {
    from: PathBuf,
    to: String,
    result: Result<Option<relocate::Moved>, String>,
}

fn url(server: &ServerSettings) -> String {
    format!("http://127.0.0.1:{}", server.port)
}

fn error(events: &UnboundedSender<Event>, chat_id: Option<String>, code: &str, message: impl Into<String>) {
    let _ = events.send(Event::Error { chat_id, code: code.into(), message: message.into() });
}

fn ollama_error(events: &UnboundedSender<Event>, chat_id: Option<String>, e: OllamaError) {
    error(events, chat_id, e.code(), e.to_string());
}

async fn send_models(ollama: Ollama, settings: Settings, context: u32, events: UnboundedSender<Event>) {
    match ollama.list_models().await {
        Ok(models) => {
            let models = models.into_iter().map(|m| ModelInfo { num_ctx: context, always_thinks: settings.always_thinks(&m.name), ..m }).collect();
            let _ = events.send(Event::Models { models });
        }
        Err(e) => ollama_error(&events, None, e),
    }
}

/// `found` is what the engine says about them, once it was asked.
fn mcp_infos(servers: &mcp::Servers, found: Option<&[Value]>) -> Vec<McpInfo> {
    let info = |(name, server): (&String, &mcp::Server)| {
        let state = found.and_then(|all| all.iter().find(|s| s["name"] == name.as_str())).map(|s| s["status"].clone()).unwrap_or_default();
        let status = match (server.enabled, found) {
            (false, _) => "disabled",
            (_, None) => "checking",
            _ => state["status"].as_str().unwrap_or("failed"),
        };
        let error = state["error"].as_str().unwrap_or_default().to_string();
        McpInfo { name: name.clone(), target: server.target(), enabled: server.enabled, status: status.into(), error }
    };
    servers.iter().map(info).collect()
}

impl Server {
    fn emit(&self, event: Event) {
        let _ = self.events.send(event);
    }

    fn chats(&self) {
        self.emit(Event::Chats { chats: self.store.list() });
    }

    fn list_skills(&self) {
        self.emit(Event::Skills { skills: self.skills.list() });
    }

    fn models(&self) {
        // While our server starts, the list is sent once it is up.
        if self.runner.as_ref().is_some_and(|r| r.status().0 == Status::Starting) {
            return;
        }
        tokio::spawn(send_models(self.ollama.clone(), self.settings.clone(), self.server.context_length, self.events.clone()));
    }

    async fn report_server(&self) {
        let (status, version, log) = match &self.runner {
            Some(r) => (r.status().0, r.status().1, r.log_tail()),
            None => (Status::External, String::new(), String::new()),
        };
        self.emit(Event::Server { status, version, log, settings: self.server.clone() });
    }

    /// Stops and/or starts our server in the background, then reports and lists models.
    fn run_server(&self, stop: bool, start: bool) {
        let Some(runner) = self.runner.clone() else { return };
        let (server, settings, events, ollama) = (self.server.clone(), self.settings.clone(), self.events.clone(), self.ollama.clone());
        tokio::spawn(async move {
            let report = |r: &Runner| {
                let (status, version) = r.status();
                let _ = events.send(Event::Server { status, version, log: r.log_tail(), settings: server.clone() });
            };
            if stop {
                runner.stop().await;
                report(&runner);
            }
            if start {
                runner.start(&server).await;
                report(&runner);
                send_models(ollama, settings, server.context_length, events.clone()).await;
            }
        });
    }

    fn busy(&self, id: &str) -> bool {
        self.turns.get(id).is_some_and(|t| !t.task.is_finished())
    }

    /// Loads a chat that is free to change, or explains why it cannot be.
    fn idle_chat(&self, id: &str) -> Option<Chat> {
        if self.busy(id) {
            error(&self.events, Some(id.into()), "busy", "Chat ini masih berjalan. Tunggu atau hentikan dulu.");
            return None;
        }
        self.store.load(id).map_err(|e| error(&self.events, Some(id.into()), "other", format!("Chat tidak bisa dibuka: {e}"))).ok()
    }

    fn save(&self, chat: &mut Chat) -> bool {
        let result = self.store.save(chat);
        if let Err(e) = &result {
            error(&self.events, Some(chat.id.clone()), "other", format!("Gagal menyimpan chat: {e}"));
        }
        result.is_ok()
    }

    /// The servers as they are, then once more when the engine has tried to connect.
    fn list_mcp(&self) {
        let servers = self.settings.mcp();
        self.emit(Event::Mcp { servers: mcp_infos(&servers, None) });
        let Some(ocd) = self.ocd.clone().filter(|_| servers.values().any(|s| s.enabled)) else { return };
        let (events, ollama, skills) = (self.events.clone(), self.ollama.clone(), self.skills.clone());
        let (base, context) = (self.base(), self.server.context_length);
        tokio::spawn(async move {
            let models = ollama.list_models().await.unwrap_or_default();
            let models: Vec<_> = models.into_iter().map(|m| ModelInfo { num_ctx: context, ..m }).collect();
            let enabled: Vec<_> = skills.list().into_iter().filter(|s| s.enabled).collect();
            let config = ocd::config(&base, &models, context, &servers);
            let found = async {
                let api = ocd.api(config, &skills, &enabled).await?;
                let dir = ocd.no_folder().map_err(|e| e.to_string())?;
                // Servers get 30 seconds to start; `npx` may have to download first.
                for _ in 0..80 {
                    let found = api.mcp(&dir).await?;
                    if found.iter().all(|s| s["status"]["status"] != "pending") {
                        return Ok(found);
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(400)).await;
                }
                api.mcp(&dir).await
            };
            match found.await {
                Ok(found) => drop(events.send(Event::Mcp { servers: mcp_infos(&servers, Some(&found)) })),
                Err::<_, String>(e) => error(&events, None, "other", e),
            }
        });
    }

    fn change_mcp(&self, change: impl FnOnce(&mut mcp::Servers)) {
        if let Err(e) = self.settings.change_mcp(change) {
            error(&self.events, None, "other", format!("Gagal menyimpan setelan: {e}"));
        }
        self.list_mcp();
    }

    /// The address of the Ollama in use.
    fn base(&self) -> String {
        if self.runner.is_some() { url(&self.server) } else { self.external_url.clone() }
    }

    fn start_turn(&mut self, mut chat: Chat, model: String, think: bool, effort: Effort) {
        let Some(ocd) = self.ocd.clone() else {
            let message = "Mesin agent (ocd) tidak ada di dalam aplikasi ini. Bangun ulang dengan scripts/build-app.sh.";
            return error(&self.events, Some(chat.id), "other", message);
        };
        let cancel = CancellationToken::new();
        let servers = self.settings.mcp();
        let mut ctx = Ctx {
            ollama: self.ollama.clone(),
            ocd,
            skills: self.skills.clone(),
            store: self.store.clone(),
            events: self.events.clone(),
            pending: self.pending.clone(),
            cancel: cancel.clone(),
            think,
            effort,
            mcp: servers.iter().filter(|(_, s)| s.enabled).map(|(n, _)| n.clone()).collect(),
            thought_anyway: Default::default(),
        };
        let settings = self.settings.clone();
        // Asking such a model not to think only mixes its thoughts into the answer.
        ctx.think |= settings.always_thinks(&model);
        let context = self.server.context_length;
        let base = self.base();
        let id = chat.id.clone();
        let task = tokio::spawn(async move {
            let models = tokio::select! {
                _ = ctx.cancel.cancelled() => {
                    let _ = ctx.events.send(Event::TurnDone { chat_id: chat.id, reason: "stopped".into() });
                    return;
                }
                models = ctx.ollama.list_models() => models,
            };
            let models = models.map(|all| all.into_iter().map(|m| ModelInfo { num_ctx: context, ..m }).collect::<Vec<_>>());
            match models {
                Ok(models) => match models.iter().find(|m| m.name == model) {
                    Some(info) => run_turn(&ctx, &mut chat, info, ocd::config(&base, &models, context, &servers)).await,
                    None => ollama_error(&ctx.events, Some(chat.id.clone()), OllamaError::ModelMissing),
                },
                Err(e) => ollama_error(&ctx.events, Some(chat.id.clone()), e),
            }
            if ctx.thought_anyway.load(Ordering::Relaxed) {
                if let Err(e) = settings.set_always_thinks(&model) {
                    ctx.fail(&chat.id, "warning", format!("Gagal menyimpan setelan: {e}"));
                }
                // Show the cleaned-up answer and lock the switch for this model.
                let _ = ctx.events.send(Event::Reload { chat_id: chat.id.clone() });
                send_models(ctx.ollama.clone(), settings, context, ctx.events.clone()).await;
            }
            let _ = ctx.events.send(Event::Chats { chats: ctx.store.list() });
        });
        self.turns.insert(id, Turn { cancel, task });
    }

    /// Downloads in the background. What was fetched stays on disk, so a stopped download can go on later.
    fn pull(&mut self, name: String, size: u64) {
        if self.pulls.get(&name).is_some_and(|p| !p.task.is_finished()) {
            return;
        }
        let (ollama, settings, events) = (self.ollama.clone(), self.settings.clone(), self.events.clone());
        let context = self.server.context_length;
        let cancel = CancellationToken::new();
        let (stopped, id) = (cancel.clone(), name.clone());
        let task = tokio::spawn(async move {
            let progress = |status: &str, completed, total: u64| {
                let _ = events.send(Event::PullProgress { name: name.clone(), status: status.into(), completed, total: total.max(size) });
            };
            progress("", 0, 0);
            let result = tokio::select! {
                _ = stopped.cancelled() => None,
                result = ollama.pull(&name, progress) => Some(result),
            };
            let (outcome, message) = match result {
                None => ("stopped", String::new()),
                Some(Ok(())) => {
                    send_models(ollama, settings, context, events.clone()).await;
                    ("done", String::new())
                }
                Some(Err(e)) => ("failed", e.to_string()),
            };
            let _ = events.send(Event::PullDone { name, outcome: outcome.into(), message });
        });
        self.pulls.insert(id, Turn { cancel, task });
    }

    fn move_done(&self, outcome: &str, message: impl Into<String>) {
        self.emit(Event::MoveDone { outcome: outcome.into(), message: message.into() });
    }

    fn move_models(&mut self, to: String) {
        let refuse = if self.moving.is_some() {
            Some("Model sedang dipindahkan.")
        } else if self.pulls.values().any(|p| !p.task.is_finished()) {
            Some("Tunggu unduhan selesai, atau batalkan dulu.")
        } else if self.turns.values().any(|t| !t.task.is_finished()) {
            Some("Tunggu jawaban chat selesai, atau hentikan dulu.")
        } else if self.runner.as_ref().is_some_and(|r| r.status().0 == Status::External) {
            Some("Ada Ollama lain yang sedang berjalan. Matikan dulu, lalu jalankan server dari ThinkU.")
        } else {
            None
        };
        if let Some(why) = refuse {
            return self.move_done("failed", why);
        }
        let restart = self.runner.as_ref().is_some_and(|r| matches!(r.status().0, Status::Running | Status::Starting));
        let (runner, events, moved) = (self.runner.clone(), self.events.clone(), self.moved.clone());
        let from = PathBuf::from(&self.server.models_dir);
        let cancel = CancellationToken::new();
        let stop = cancel.clone();
        let task = tokio::spawn(async move {
            // Ollama must not write to, or tidy, a folder that is being moved.
            if let Some(runner) = runner {
                runner.stop().await;
            }
            let (source, target) = (from.clone(), PathBuf::from(&to));
            let result = tokio::task::spawn_blocking(move || {
                let mut sent = std::time::Instant::now();
                relocate::copy(&source, &target, true, &stop, |completed, total| {
                    if completed == 0 || completed == total || sent.elapsed().as_millis() >= 250 {
                        sent = std::time::Instant::now();
                        let _ = events.send(Event::MoveProgress { completed, total });
                    }
                })
            })
            .await
            .unwrap_or_else(|e| Err(e.to_string()));
            let _ = moved.send(Moved { from, to, result });
        });
        self.moving = Some(Move { cancel, task, restart });
    }

    /// Switches to the new folder, and only then empties the old one.
    async fn finish_move(&mut self, moved: Moved) {
        let Some(job) = self.moving.take() else { return };
        let (outcome, message) = match moved.result {
            Ok(Some(files)) => {
                let mut next = self.server.clone();
                next.models_dir = moved.to;
                match self.settings.set_server(&next) {
                    Ok(()) => {
                        self.server = next;
                        relocate::clear(&moved.from, files);
                        ("done", String::new())
                    }
                    Err(e) => ("failed", format!("Setelan tidak bisa disimpan: {e}")),
                }
            }
            Ok(None) => ("stopped", String::new()),
            Err(e) => ("failed", e),
        };
        self.move_done(outcome, message);
        if job.restart {
            self.run_server(false, true);
        } else {
            self.report_server().await;
        }
    }

    /// Drops the engine's copy of a conversation.
    fn forget(&self, chat_id: &str) {
        let session = self.store.load(chat_id).ok().and_then(|c| c.session);
        if let (Some(ocd), Some(session)) = (self.ocd.clone(), session) {
            tokio::spawn(async move { ocd.forget(&session.id).await });
        }
    }

    async fn stop_and_wait(&mut self, id: &str) {
        if let Some(turn) = self.turns.remove(id) {
            turn.cancel.cancel();
            let _ = turn.task.await;
        }
    }

    async fn handle(&mut self, command: Command) {
        // These would use or restart Ollama in the middle of a move.
        if self.moving.is_some() {
            use Command::*;
            if matches!(command, PullModel { .. } | Send { .. } | Retry { .. } | SetServer { .. } | RestartServer | StopServer | DeleteModel { .. }) {
                // Named, so the chat stops waiting for an answer.
                let chat = match &command {
                    Send { chat_id, .. } | Retry { chat_id, .. } => Some(chat_id.clone()),
                    _ => None,
                };
                return error(&self.events, chat, "other", "Model sedang dipindahkan. Tunggu sampai selesai.");
            }
        }
        match command {
            Command::ListModels => self.models(),
            Command::PullModel { name, size } => self.pull(name, size),
            Command::CancelPull { name } => {
                if let Some(pull) = self.pulls.get(&name) {
                    pull.cancel.cancel();
                }
            }
            Command::MoveModels { path } => self.move_models(path),
            Command::CancelMove => {
                if let Some(job) = &self.moving {
                    job.cancel.cancel();
                }
            }
            Command::SearchHub { request, search } => {
                let (hub, events) = (self.hub.clone(), self.events.clone());
                tokio::spawn(async move {
                    let (models, next, error) = match hub.search(&search).await {
                        Ok((models, next)) => (models, next, None),
                        Err(e) => (vec![], None, Some(e)),
                    };
                    let _ = events.send(Event::Hub { request, models, next, error });
                });
            }
            Command::HubFiles { id } => {
                let (hub, events) = (self.hub.clone(), self.events.clone());
                tokio::spawn(async move {
                    let (files, error) = match hub.files(&id).await {
                        Ok(files) => (files, None),
                        Err(e) => (vec![], Some(e)),
                    };
                    let _ = events.send(Event::HubFiles { id, files, error });
                });
            }
            Command::ListChats => self.chats(),
            Command::NewChat { workdir } => match self.store.create(workdir) {
                Ok(chat) => {
                    self.emit(Event::Chat { chat });
                    self.chats();
                }
                Err(e) => error(&self.events, None, "other", format!("Gagal membuat chat: {e}")),
            },
            Command::OpenChat { chat_id } => match self.store.load(&chat_id) {
                Ok(chat) => self.emit(Event::Chat { chat }),
                Err(e) => error(&self.events, Some(chat_id), "other", format!("Chat tidak bisa dibuka: {e}")),
            },
            Command::DeleteChat { chat_id } => {
                self.stop_and_wait(&chat_id).await;
                self.forget(&chat_id);
                if let Err(e) = self.store.delete(&chat_id) {
                    error(&self.events, None, "other", e.to_string());
                }
                self.chats();
            }
            Command::RenameChat { chat_id, title } => {
                let title = title.trim().to_string();
                if let Some(mut chat) = self.idle_chat(&chat_id).filter(|_| !title.is_empty()) {
                    chat.title = title;
                    self.save(&mut chat);
                    self.chats();
                }
            }
            Command::SetWorkdir { chat_id, path } => {
                if let Some(mut chat) = self.idle_chat(&chat_id) {
                    chat.workdir = path;
                    self.save(&mut chat);
                    self.emit(Event::Chat { chat });
                    self.chats();
                }
            }
            Command::Send { chat_id, text, model, think, effort, files } => {
                if let Some(mut chat) = self.idle_chat(&chat_id) {
                    let attachments = match self.store.attach(&chat_id, &files) {
                        Ok(kept) => kept,
                        Err(e) => return error(&self.events, Some(chat_id), "other", e),
                    };
                    chat.messages.push(Message { attachments, ..Message::user(text) });
                    chat.model = Some(model.clone());
                    if self.save(&mut chat) {
                        self.chats();
                        self.start_turn(chat, model, think, effort);
                    }
                }
            }
            Command::Retry { chat_id, model, think, effort } => {
                if let Some(chat) = self.idle_chat(&chat_id) {
                    self.start_turn(chat, model, think, effort);
                }
            }
            Command::Stop { chat_id } => {
                if let Some(turn) = self.turns.get(&chat_id) {
                    turn.cancel.cancel();
                }
            }
            Command::PermissionReply { request_id, allow } => {
                if let Some(tx) = self.pending.lock().unwrap().remove(&request_id) {
                    let _ = tx.send(allow);
                }
            }
            Command::ListMcp => self.list_mcp(),
            Command::AddMcp { text } => match mcp::parse(&text) {
                Ok(new) => self.change_mcp(|all| all.extend(new)),
                Err(e) => error(&self.events, None, "mcp", e),
            },
            Command::SetMcpEnabled { name, enabled } => self.change_mcp(|all| {
                if let Some(server) = all.get_mut(&name) {
                    server.enabled = enabled;
                }
            }),
            Command::DeleteMcp { name } => self.change_mcp(|all| drop(all.remove(&name))),
            Command::GetServer => self.report_server().await,
            Command::SetServer { settings } => {
                let mut next = settings.checked();
                if next.models_dir.is_empty() {
                    next.models_dir = self.default_models.clone();
                }
                if let Err(e) = self.settings.set_server(&next) {
                    return error(&self.events, None, "other", e.to_string());
                }
                self.server = next;
                if self.runner.is_some() {
                    self.ollama = Ollama::new(&url(&self.server));
                    self.run_server(true, true);
                } else {
                    self.report_server().await;
                }
            }
            Command::RestartServer => self.run_server(true, true),
            Command::StopServer => self.run_server(true, false),
            Command::DeleteModel { name } => {
                let (ollama, settings, events) = (self.ollama.clone(), self.settings.clone(), self.events.clone());
                let default_ctx = self.server.context_length;
                tokio::spawn(async move {
                    match ollama.delete(&name).await {
                        Ok(()) => send_models(ollama, settings, default_ctx, events).await,
                        Err(e) => ollama_error(&events, None, e),
                    }
                });
            }
            Command::Memory => {
                let (ollama, events) = (self.ollama.clone(), self.events.clone());
                tokio::spawn(async move {
                    let loaded = ollama.loaded().await.unwrap_or_default();
                    let models = loaded.into_iter().filter_map(|m| serde_json::from_value(m).ok()).collect();
                    let _ = events.send(Event::Memory { models });
                });
            }
            Command::ListSkills => self.list_skills(),
            Command::InstallSkill { path } => {
                if let Err(e) = self.skills.install(Path::new(&path)) {
                    error(&self.events, None, "other", e);
                }
                self.list_skills();
            }
            Command::SetSkillEnabled { name, enabled } => {
                if let Err(e) = self.skills.set_enabled(&name, enabled) {
                    error(&self.events, None, "other", e);
                }
                self.list_skills();
            }
            Command::DeleteSkill { name } => {
                if let Err(e) = self.skills.delete(&name) {
                    error(&self.events, None, "other", e);
                }
                self.list_skills();
            }
        }
    }
}

/// Reads one command per line until EOF, writing one event per line.
pub async fn run(input: impl AsyncBufRead + Unpin, mut output: impl AsyncWrite + Unpin + Send + 'static, cfg: Config) {
    let (events, mut outbox) = unbounded_channel::<Event>();
    let writer = tokio::spawn(async move {
        while let Some(event) = outbox.recv().await {
            let Ok(mut line) = serde_json::to_vec(&event) else { continue };
            line.push(b'\n');
            if output.write_all(&line).await.is_err() || output.flush().await.is_err() {
                break;
            }
        }
    });
    let settings = Settings(cfg.data_dir.join("settings.json"));
    let default_models = cfg.models_dir.unwrap_or_else(|| cfg.data_dir.join("models")).display().to_string();
    let server_settings = settings.server(&default_models);
    let external_url = cfg.ollama_url.unwrap_or_default();
    let runner = match (external_url.is_empty(), cfg.ollama_bin) {
        (true, Some(bin)) => Some(Runner::new(bin, cfg.data_dir.join("ollama.log"))),
        _ => None,
    };
    let base = if external_url.is_empty() { url(&server_settings) } else { external_url.clone() };
    let ocd = cfg.ocd_bin.map(|bin| Ocd::new(bin, cfg.data_dir.join("ocd"), cfg.rg_bin));
    let (moved, mut moves) = unbounded_channel();
    let mut server = Server {
        moving: None,
        moved,
        ollama: Ollama::new(&base),
        skills: Skills::new(&cfg.data_dir.join("skills")),
        store: Store::new(&cfg.data_dir),
        settings,
        server: server_settings,
        default_models,
        runner,
        ocd,
        external_url: base,
        events,
        pending: Pending::default(),
        turns: HashMap::new(),
        pulls: HashMap::new(),
        hub: Hub::new(cfg.hub_url.as_deref()),
    };
    if server.server.auto_start {
        server.run_server(false, true);
    }
    let mut lines = input.lines();
    loop {
        let line = tokio::select! {
            line = lines.next_line() => line,
            Some(moved) = moves.recv() => {
                server.finish_move(moved).await;
                continue;
            }
        };
        let Ok(Some(line)) = line else { break };
        match serde_json::from_str::<Command>(&line) {
            Ok(command) => server.handle(command).await,
            Err(e) => error(&server.events, None, "other", format!("Perintah tidak dikenali: {e}")),
        }
    }
    // Quitting in the middle of a move undoes it; the old folder is still whole.
    if let Some(job) = server.moving.take() {
        job.cancel.cancel();
        let _ = job.task.await;
    }
    let ids: Vec<String> = server.turns.keys().cloned().collect();
    for id in ids {
        server.stop_and_wait(&id).await;
    }
    if let Some(ocd) = server.ocd.take() {
        ocd.close().await;
    }
    if let Some(runner) = server.runner.take() {
        runner.close().await;
    }
    drop(server);
    // Model listing or downloads may still hold a sender; do not wait for them.
    let _ = tokio::time::timeout(std::time::Duration::from_secs(1), writer).await;
}
