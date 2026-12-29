use crate::hub::{HubFile, HubModel, Search};
use crate::runner::{ServerSettings, Status};
use crate::store::{Chat, Stats};
use serde::{Deserialize, Serialize};

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Command {
    ListModels,
    ListChats,
    NewChat {
        #[serde(default)]
        workdir: Option<String>,
    },
    ListSkills,
    PullModel {
        name: String,
        /// How big it is, when known.
        #[serde(default)]
        size: u64,
    },
    CancelPull { name: String },
    /// Moves the models to another folder and uses that one from then on.
    MoveModels { path: String },
    CancelMove,
    /// Looks for models on Hugging Face; `request` comes back with the answer.
    SearchHub {
        request: u64,
        #[serde(flatten)]
        search: Search,
    },
    /// The downloads one Hugging Face model offers.
    HubFiles { id: String },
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
        #[serde(default)]
        effort: Effort,
        #[serde(default)]
        files: Vec<Upload>,
    },
    Retry {
        chat_id: String,
        model: String,
        #[serde(default = "yes")]
        think: bool,
        #[serde(default)]
        effort: Effort,
    },
    PermissionReply { request_id: String, allow: bool },
    InstallSkill { path: String },
    SetSkillEnabled { name: String, enabled: bool },
    DeleteSkill { name: String },
    ListMcp,
    /// `text` is JSON in the usual `mcpServers` format.
    AddMcp { text: String },
    SetMcpEnabled { name: String, enabled: bool },
    DeleteMcp { name: String },
    GetServer,
    SetServer { settings: ServerSettings },
    RestartServer,
    StopServer,
    DeleteModel { name: String },
    Memory,
}

/// A file the app already turned into plain text or a PNG/JPEG image.
#[derive(Debug, Clone, Deserialize)]
pub struct Upload {
    pub name: String,
    pub mime: String,
    /// Base64.
    pub data: String,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Effort {
    Low,
    #[default]
    Medium,
    High,
    Extra,
    Max,
}

impl Effort {
    pub const ALL: [Effort; 5] = [Self::Low, Self::Medium, Self::High, Self::Extra, Self::Max];

    pub fn name(self) -> &'static str {
        match self {
            Self::Low => "low",
            Self::Medium => "medium",
            Self::High => "high",
            Self::Extra => "extra",
            Self::Max => "max",
        }
    }

    /// The level Ollama knows; models without levels only see whether to think.
    pub fn level(self) -> &'static str {
        match self {
            Self::Extra => "high",
            other => other.name(),
        }
    }

    /// How many replies one turn may take.
    pub fn steps(self) -> u32 {
        match self {
            Self::Low => 10,
            Self::Medium => 25,
            Self::High => 50,
            Self::Extra => 100,
            Self::Max => 200,
        }
    }

    /// Most local models have no levels, so they are told in words.
    pub fn guide(self) -> &'static str {
        match self {
            Self::Low => "Berpikirlah sesingkat mungkin, jangan memeriksa ulang, dan jawab langsung dalam beberapa kalimat.",
            Self::Medium => "Berpikirlah secukupnya, lalu jawab dengan ringkas dan jelas.",
            Self::High => "Pikirkan langkahnya dengan teliti dan periksa hasilnya sebelum menjawab.",
            Self::Extra => "Pikirkan dengan mendalam, bandingkan beberapa cara, dan uji hasil kerjamu sebelum menjawab.",
            Self::Max => "Kerahkan usaha penuh: gali semua kemungkinan dan kasus tepi, uji setiap hasil, dan jangan berhenti sebelum tuntas.",
        }
    }
}

fn yes() -> bool {
    true
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    Models { models: Vec<ModelInfo> },
    PullProgress { name: String, status: String, completed: u64, total: u64 },
    /// `outcome` is "done", "stopped" or "failed".
    PullDone { name: String, outcome: String, message: String },
    MoveProgress { completed: u64, total: u64 },
    /// `outcome` is "done", "stopped" or "failed".
    MoveDone { outcome: String, message: String },
    Hub {
        request: u64,
        models: Vec<HubModel>,
        /// Where the next page starts.
        next: Option<String>,
        error: Option<String>,
    },
    HubFiles { id: String, files: Vec<HubFile>, error: Option<String> },
    Chats { chats: Vec<ChatSummary> },
    Chat { chat: Chat },
    Skills { skills: Vec<SkillInfo> },
    Delta { chat_id: String, kind: DeltaKind, text: String },
    ToolStart { chat_id: String, call_id: String, name: String, summary: String },
    PermissionRequest { chat_id: String, request_id: String, name: String, detail: String },
    /// Something a running subagent did.
    ToolProgress { chat_id: String, call_id: String, line: String },
    ToolEnd {
        chat_id: String,
        call_id: String,
        ok: bool,
        output: String,
        /// What an edit changed, as a unified diff.
        #[serde(skip_serializing_if = "Option::is_none")]
        patch: Option<String>,
    },
    Mcp { servers: Vec<McpInfo> },
    TurnDone { chat_id: String, reason: String },
    /// The saved chat changed after the turn; open it again if it is on screen.
    Reload { chat_id: String },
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
    pub supports_vision: bool,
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
    pub workdir: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct McpInfo {
    pub name: String,
    pub target: String,
    pub enabled: bool,
    /// "disabled", "checking", or what the engine says: "connected", "failed", ...
    pub status: String,
    pub error: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct SkillInfo {
    pub name: String,
    pub description: String,
    pub enabled: bool,
}
