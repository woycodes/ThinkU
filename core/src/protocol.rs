use crate::runner::{ServerSettings, Status};
use crate::store::{Chat, Stats};
use serde::{Deserialize, Serialize};

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Command {
    ListModels,
    ListChats,
    NewChat,
    ListSkills,
    PullModel { name: String },
    SetNumCtx { model: String, num_ctx: u32 },
    OpenChat { chat_id: String },
    DeleteChat { chat_id: String },
    Stop { chat_id: String },
    RenameChat { chat_id: String, title: String },
    SetWorkdir { chat_id: String, path: Option<String> },
    Send {
        chat_id: String,
        text: String,
        model: String,
        #[serde(default = "yes")]
        think: bool,
        #[serde(default = "thinku")]
        engine: String,
    },
    Retry {
        chat_id: String,
        model: String,
        #[serde(default = "yes")]
        think: bool,
        #[serde(default = "thinku")]
        engine: String,
    },
    PermissionReply { request_id: String, allow: bool },
    InstallSkill { path: String },
    SetSkillEnabled { name: String, enabled: bool },
    DeleteSkill { name: String },
    GetServer,
    SetServer { settings: ServerSettings },
    RestartServer,
    StopServer,
    DeleteModel { name: String },
    Memory,
}

fn yes() -> bool {
    true
}

fn thinku() -> String {
    "thinku".into()
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    Models { models: Vec<ModelInfo> },
    PullProgress { name: String, status: String, completed: u64, total: u64 },
    Chats { chats: Vec<ChatSummary> },
    Chat { chat: Chat },
    Skills { skills: Vec<SkillInfo> },
    Delta { chat_id: String, kind: DeltaKind, text: String },
    ToolStart { chat_id: String, call_id: String, name: String, summary: String },
    PermissionRequest { chat_id: String, request_id: String, name: String, detail: String },
    ToolEnd { chat_id: String, call_id: String, ok: bool, output: String },
    TurnDone { chat_id: String, reason: String },
    Phase { chat_id: String, phase: String },
    Stats { chat_id: String, stats: Stats },
    Server { status: Status, version: String, log: String, settings: ServerSettings },
    Memory { models: Vec<LoadedModel> },
    Error {
        #[serde(skip_serializing_if = "Option::is_none")]
        chat_id: Option<String>,
        code: String,
        message: String,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DeltaKind {
    Text,
    Thinking,
}

#[derive(Debug, Clone, Serialize)]
pub struct ModelInfo {
    pub name: String,
    pub size_bytes: u64,
    pub supports_tools: bool,
    pub supports_thinking: bool,
    /// Learned from use: switching thinking off has no effect on this model.
    #[serde(default)]
    pub always_thinks: bool,
    pub num_ctx: u32,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct LoadedModel {
    pub name: String,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub size_vram: u64,
    #[serde(default)]
    pub context_length: u64,
}

#[derive(Debug, Clone, Serialize)]
pub struct ChatSummary {
    pub id: String,
    pub title: String,
    pub updated_at: u64,
}

#[derive(Debug, Clone, Serialize)]
pub struct SkillInfo {
    pub name: String,
    pub description: String,
    pub enabled: bool,
}
