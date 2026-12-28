use crate::agent::{run_turn, Ctx, Pending};
use crate::ocd::{self, Ocd};
use crate::runner::{Runner, ServerSettings, Status};
use crate::ollama::{Ollama, OllamaError};
use crate::protocol::{Command, Event, ModelInfo};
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
    fn write(&self, all: Value) -> std::io::Result<()> {
        std::fs::create_dir_all(self.0.parent().unwrap_or(Path::new(".")))?;
        std::fs::write(&self.0, all.to_string())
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
    server: ServerSettings,
    default_models: String,
    /// Absent when the caller supplied its own Ollama.
    runner: Option<Runner>,
    ocd: Option<Ocd>,
    external_url: String,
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

    fn start_turn(&mut self, mut chat: Chat, model: String, think: bool) {
        let Some(ocd) = self.ocd.clone() else {
            let message = "Mesin agent (ocd) tidak ada di dalam aplikasi ini. Bangun ulang dengan scripts/build-app.sh.";
            return error(&self.events, Some(chat.id), "other", message);
        };
        let cancel = CancellationToken::new();
        let mut ctx = Ctx {
            ollama: self.ollama.clone(),
            ocd,
            skills: self.skills.clone(),
            store: self.store.clone(),
            events: self.events.clone(),
            pending: self.pending.clone(),
            cancel: cancel.clone(),
            think,
            thought_anyway: Default::default(),
        };
        let settings = self.settings.clone();
        // Asking such a model not to think only mixes its thoughts into the answer.
        ctx.think |= settings.always_thinks(&model);
        let context = self.server.context_length;
        let base = if self.runner.is_some() { url(&self.server) } else { self.external_url.clone() };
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
                    Some(info) => run_turn(&ctx, &mut chat, info, ocd::config(&base, &models, context)).await,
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
        match command {
            Command::ListModels => self.models(),
            Command::PullModel { name } => {
                let (ollama, settings, events) = (self.ollama.clone(), self.settings.clone(), self.events.clone());
                let default_ctx = self.server.context_length;
                tokio::spawn(async move {
                    let result = ollama
                        .pull(&name, |status, completed, total| {
                            let _ = events.send(Event::PullProgress { name: name.clone(), status: status.into(), completed, total });
                        })
                        .await;
                    match result {
                        Ok(()) => send_models(ollama, settings, default_ctx, events).await,
                        Err(e) => ollama_error(&events, None, e),
                    }
                });
            }
            Command::ListChats => self.chats(),
            Command::NewChat => match self.store.create() {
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
                }
            }
            Command::Send { chat_id, text, model, think } => {
                if let Some(mut chat) = self.idle_chat(&chat_id) {
                    chat.messages.push(Message::user(text));
                    chat.model = Some(model.clone());
                    if self.save(&mut chat) {
                        self.chats();
                        self.start_turn(chat, model, think);
                    }
                }
            }
            Command::Retry { chat_id, model, think } => {
                if let Some(chat) = self.idle_chat(&chat_id) {
                    self.start_turn(chat, model, think);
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
    let mut server = Server {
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
    };
    if server.server.auto_start {
        server.run_server(false, true);
    }
    let mut lines = input.lines();
    while let Ok(Some(line)) = lines.next_line().await {
        match serde_json::from_str::<Command>(&line) {
            Ok(command) => server.handle(command).await,
            Err(e) => error(&server.events, None, "other", format!("Perintah tidak dikenali: {e}")),
        }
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
