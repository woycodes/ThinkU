use crate::protocol::ChatSummary;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub const NEW_TITLE: &str = "Chat baru";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Chat {
    pub id: String,
    pub title: String,
    /// Milliseconds since the Unix epoch.
    pub updated_at: u64,
    #[serde(default)]
    pub workdir: Option<String>,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub messages: Vec<Message>,
    /// Session of the bundled Claude Code CLI, when that engine has been used.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub claude_session: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Message {
    pub role: String,
    #[serde(default)]
    pub content: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thinking: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tool_calls: Vec<ToolCall>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stats: Option<Stats>,
    /// How long the model spent thinking before this message.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thinking_ms: Option<u64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Stats {
    pub prompt_tokens: u64,
    pub output_tokens: u64,
    pub load_ms: u64,
    pub prompt_ms: u64,
    pub eval_ms: u64,
    pub total_ms: u64,
    pub num_ctx: u32,
}

impl Message {
    pub fn new(role: &str, content: impl Into<String>) -> Self {
        Message { role: role.into(), content: content.into(), ..Default::default() }
    }
    /// A copy without the fields that only the app cares about.
    pub fn for_model(&self) -> Self {
        Message { stats: None, thinking_ms: None, ..self.clone() }
    }
    pub fn user(content: impl Into<String>) -> Self {
        Self::new("user", content)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolCall {
    pub function: ToolFunction,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolFunction {
    pub name: String,
    #[serde(default)]
    pub arguments: Value,
}

#[derive(Debug, Clone)]
pub struct Store {
    dir: PathBuf,
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

impl Store {
    pub fn new(data_dir: &Path) -> Self {
        Store { dir: data_dir.join("chats") }
    }

    fn path(&self, id: &str) -> io::Result<PathBuf> {
        let ok = !id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-');
        if !ok {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "id chat tidak sah"));
        }
        Ok(self.dir.join(format!("{id}.json")))
    }

    pub fn list(&self) -> Vec<ChatSummary> {
        let mut out: Vec<ChatSummary> = std::fs::read_dir(&self.dir)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| {
                let name = e.file_name().into_string().ok()?;
                let chat = self.load(name.strip_suffix(".json")?).ok()?;
                Some(ChatSummary { id: chat.id, title: chat.title, updated_at: chat.updated_at })
            })
            .collect();
        out.sort_by_key(|c| std::cmp::Reverse(c.updated_at));
        out
    }

    pub fn load(&self, id: &str) -> io::Result<Chat> {
        let bytes = std::fs::read(self.path(id)?)?;
        serde_json::from_slice(&bytes).map_err(io::Error::other)
    }

    pub fn save(&self, chat: &mut Chat) -> io::Result<()> {
        if chat.title == NEW_TITLE {
            if let Some(first) = chat.messages.iter().find(|m| m.role == "user") {
                let title: String = first.content.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(40).collect();
                if !title.is_empty() {
                    chat.title = title;
                }
            }
        }
        chat.updated_at = now();
        let path = self.path(&chat.id)?;
        std::fs::create_dir_all(&self.dir)?;
        let tmp = path.with_extension("tmp");
        std::fs::write(&tmp, serde_json::to_vec(chat)?)?;
        std::fs::rename(tmp, path)
    }

    pub fn create(&self) -> io::Result<Chat> {
        let mut chat = Chat {
            id: uuid::Uuid::new_v4().to_string(),
            title: NEW_TITLE.into(),
            updated_at: 0,
            workdir: None,
            model: None,
            messages: vec![],
            claude_session: None,
        };
        self.save(&mut chat)?;
        Ok(chat)
    }

    pub fn delete(&self, id: &str) -> io::Result<()> {
        std::fs::remove_file(self.path(id)?)
    }
}
