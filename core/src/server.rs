use crate::agent::{run_turn, Ctx, Pending};
use crate::ollama::{Ollama, OllamaError};
use crate::protocol::{Command, Event, ModelInfo};
use crate::skills::Skills;
use crate::store::{Chat, Message, Store};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::mpsc::{unbounded_channel, UnboundedSender};
use tokio::task::JoinHandle;
use tokio_util::sync::CancellationToken;

const DEFAULT_NUM_CTX: u32 = 32_768;

pub struct Config {
    pub data_dir: PathBuf,
    pub ollama_url: String,
}

#[derive(Clone)]
struct Settings(PathBuf);

impl Settings {
    fn read(&self) -> Value {
        std::fs::read(&self.0).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_else(|| json!({}))
    }
    fn num_ctx(&self, model: &str) -> u32 {
        self.read()["num_ctx"][model].as_u64().map_or(DEFAULT_NUM_CTX, |n| n as u32)
    }
    fn set_num_ctx(&self, model: &str, num_ctx: u32) -> std::io::Result<()> {
        let mut all = self.read();
        all["num_ctx"][model] = json!(num_ctx.clamp(1024, 1_048_576));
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
}

fn error(events: &UnboundedSender<Event>, chat_id: Option<String>, code: &str, message: impl Into<String>) {
    let _ = events.send(Event::Error { chat_id, code: code.into(), message: message.into() });
}

fn ollama_error(events: &UnboundedSender<Event>, chat_id: Option<String>, e: OllamaError) {
    error(events, chat_id, e.code(), e.to_string());
}

async fn send_models(ollama: Ollama, settings: Settings, events: UnboundedSender<Event>) {
    match ollama.list_models().await {
        Ok(models) => {
            let models = models.into_iter().map(|m| ModelInfo { num_ctx: settings.num_ctx(&m.name), ..m }).collect();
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
        tokio::spawn(send_models(self.ollama.clone(), self.settings.clone(), self.events.clone()));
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
        let cancel = CancellationToken::new();
        let ctx = Ctx {
            ollama: self.ollama.clone(),
            skills: self.skills.clone(),
            store: self.store.clone(),
            events: self.events.clone(),
            pending: self.pending.clone(),
            cancel: cancel.clone(),
            think,
        };
        let settings = self.settings.clone();
        let id = chat.id.clone();
        let task = tokio::spawn(async move {
            let info = tokio::select! {
                _ = ctx.cancel.cancelled() => {
                    let _ = ctx.events.send(Event::TurnDone { chat_id: chat.id, reason: "stopped".into() });
                    return;
                }
                info = ctx.ollama.model(&model) => info,
            };
            match info {
                Ok(info) => run_turn(&ctx, &mut chat, &ModelInfo { num_ctx: settings.num_ctx(&model), ..info }).await,
                Err(e) => ollama_error(&ctx.events, Some(chat.id), e),
            }
            let _ = ctx.events.send(Event::Chats { chats: ctx.store.list() });
        });
        self.turns.insert(id, Turn { cancel, task });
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
                tokio::spawn(async move {
                    let result = ollama
                        .pull(&name, |status, completed, total| {
                            let _ = events.send(Event::PullProgress { name: name.clone(), status: status.into(), completed, total });
                        })
                        .await;
                    match result {
                        Ok(()) => send_models(ollama, settings, events).await,
                        Err(e) => ollama_error(&events, None, e),
                    }
                });
            }
            Command::SetNumCtx { model, num_ctx } => match self.settings.set_num_ctx(&model, num_ctx) {
                Ok(()) => self.models(),
                Err(e) => error(&self.events, None, "other", e.to_string()),
            },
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
            Command::Send { chat_id, text, model, think, engine: _ } => {
                if let Some(mut chat) = self.idle_chat(&chat_id) {
                    chat.messages.push(Message::user(text));
                    chat.model = Some(model.clone());
                    if self.save(&mut chat) {
                        self.chats();
                        self.start_turn(chat, model, think);
                    }
                }
            }
            Command::Retry { chat_id, model, think, engine: _ } => {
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
    let mut server = Server {
        ollama: Ollama::new(&cfg.ollama_url),
        skills: Skills::new(&cfg.data_dir.join("skills")),
        store: Store::new(&cfg.data_dir),
        settings: Settings(cfg.data_dir.join("settings.json")),
        events,
        pending: Pending::default(),
        turns: HashMap::new(),
    };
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
    drop(server);
    // Model listing or downloads may still hold a sender; do not wait for them.
    let _ = tokio::time::timeout(std::time::Duration::from_secs(1), writer).await;
}
