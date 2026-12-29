use crate::protocol::ModelInfo;
use crate::store::Message;
use futures_util::StreamExt;
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::time::Duration;

#[derive(Debug)]
pub enum OllamaError {
    Down,
    ModelMissing,
    OutOfMemory,
    Other(String),
}

impl OllamaError {
    pub fn code(&self) -> &'static str {
        match self {
            Self::Down => "ollama_down",
            Self::ModelMissing => "model_missing",
            Self::OutOfMemory => "out_of_memory",
            Self::Other(_) => "other",
        }
    }
    fn from_text(text: &str) -> Self {
        if text.contains("memory") {
            Self::OutOfMemory
        } else if text.contains("model") && text.contains("not found") {
            Self::ModelMissing
        } else {
            Self::Other(text.to_string())
        }
    }
}

impl std::fmt::Display for OllamaError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Down => write!(f, "Ollama belum berjalan."),
            Self::ModelMissing => write!(f, "Model tidak ditemukan di Ollama."),
            Self::OutOfMemory => write!(f, "Memori tidak cukup untuk model ini. Coba model yang lebih kecil atau kecilkan konteks."),
            Self::Other(t) => write!(f, "Ollama: {t}"),
        }
    }
}

impl From<reqwest::Error> for OllamaError {
    fn from(e: reqwest::Error) -> Self {
        if e.is_connect() { Self::Down } else { Self::Other(e.to_string()) }
    }
}

/// Splits a byte stream into lines, decoding only complete lines.
#[derive(Default)]
pub struct LineBuffer(Vec<u8>);

impl LineBuffer {
    pub fn push(&mut self, bytes: &[u8]) -> Vec<String> {
        self.0.extend_from_slice(bytes);
        let mut lines = vec![];
        while let Some(i) = self.0.iter().position(|&b| b == b'\n') {
            let line: Vec<u8> = self.0.drain(..=i).collect();
            lines.push(String::from_utf8_lossy(&line[..i]).into_owned());
        }
        lines
    }
    pub fn rest(&mut self) -> String {
        String::from_utf8_lossy(&std::mem::take(&mut self.0)).into_owned()
    }
}

#[derive(Clone)]
pub struct Ollama {
    base: String,
    http: reqwest::Client,
}

impl Ollama {
    pub fn new(base_url: &str) -> Self {
        let http = reqwest::Client::builder().connect_timeout(Duration::from_secs(5)).build().unwrap_or_default();
        Ollama { base: base_url.trim_end_matches('/').to_string(), http }
    }

    fn url(&self, path: &str) -> String {
        format!("{}{path}", self.base)
    }

    async fn check(res: reqwest::Response) -> Result<reqwest::Response, OllamaError> {
        let status = res.status();
        if status.is_success() {
            return Ok(res);
        }
        if status.as_u16() == 404 {
            return Err(OllamaError::ModelMissing);
        }
        let text = res.text().await.unwrap_or_default();
        Err(OllamaError::from_text(&text))
    }

    pub async fn list_models(&self) -> Result<Vec<ModelInfo>, OllamaError> {
        let tags: Value = Self::check(self.http.get(self.url("/api/tags")).send().await?).await?.json().await?;
        let mut out = vec![];
        for m in tags["models"].as_array().into_iter().flatten() {
            let Some(name) = m["name"].as_str() else { continue };
            out.push(ModelInfo { size_bytes: m["size"].as_u64().unwrap_or(0), ..self.model(name).await? });
        }
        Ok(out)
    }

    /// Capabilities of one model; size and context length are left at 0.
    pub async fn model(&self, name: &str) -> Result<ModelInfo, OllamaError> {
        let res = self.http.post(self.url("/api/show")).json(&json!({ "model": name })).send().await?;
        let show: Value = Self::check(res).await?.json().await?;
        let has = |c: &str| show["capabilities"].as_array().is_some_and(|a| a.iter().any(|v| v == c));
        Ok(ModelInfo {
            name: name.to_string(),
            size_bytes: 0,
            supports_tools: has("tools"),
            supports_thinking: has("thinking"),
            supports_vision: has("vision"),
            always_thinks: false,
            num_ctx: 0,
        })
    }

    /// POSTs and calls `on_line` for every JSON line of the reply; an `error` field ends it.
    async fn stream(&self, path: &str, body: &impl Serialize, mut on_line: impl FnMut(Value)) -> Result<(), OllamaError> {
        let res = Self::check(self.http.post(self.url(path)).json(body).send().await?).await?;
        let mut chunks = res.bytes_stream();
        let mut buffer = LineBuffer::default();
        let mut handle = |line: String| -> Result<(), OllamaError> {
            if line.trim().is_empty() {
                return Ok(());
            }
            let v: Value = serde_json::from_str(&line).map_err(|e| OllamaError::Other(e.to_string()))?;
            if let Some(err) = v["error"].as_str() {
                return Err(OllamaError::from_text(err));
            }
            on_line(v);
            Ok(())
        };
        while let Some(chunk) = chunks.next().await {
            for line in buffer.push(&chunk?) {
                handle(line)?;
            }
        }
        handle(buffer.rest())
    }

    /// Models currently in memory, as Ollama reports them.
    pub async fn loaded(&self) -> Result<Vec<Value>, OllamaError> {
        // Only informational, so it must never hold up a turn.
        let res = self.http.get(self.url("/api/ps")).timeout(Duration::from_secs(3)).send().await?;
        let body: Value = Self::check(res).await?.json().await?;
        Ok(body["models"].as_array().cloned().unwrap_or_default())
    }

    pub async fn delete(&self, name: &str) -> Result<(), OllamaError> {
        let res = self.http.delete(self.url("/api/delete")).json(&json!({ "model": name })).send().await?;
        Self::check(res).await.map(drop)
    }

    /// Progress is over all parts seen so far; a model with pictures has several big ones.
    pub async fn pull(&self, name: &str, mut on_progress: impl FnMut(&str, u64, u64)) -> Result<(), OllamaError> {
        let mut parts: HashMap<String, (u64, u64)> = HashMap::new();
        self.stream("/api/pull", &json!({ "model": name, "stream": true }), |v| {
            if let (Some(digest), Some(total)) = (v["digest"].as_str(), v["total"].as_u64()) {
                parts.insert(digest.into(), (v["completed"].as_u64().unwrap_or(0), total));
            }
            let (completed, total) = parts.values().fold((0, 0), |sum, part| (sum.0 + part.0, sum.1 + part.1));
            on_progress(v["status"].as_str().unwrap_or(""), completed, total);
        })
        .await
    }
}

/// Some models think even when told not to, and close with `</think>` inside the answer.
pub(crate) fn split_leak(msg: &mut Message) {
    let Some((thinking, answer)) = msg.content.split_once("</think>") else { return };
    let thinking = thinking.trim().trim_start_matches("<think>").trim().to_string();
    msg.content = answer.trim().to_string();
    if !thinking.is_empty() {
        msg.thinking = Some(thinking);
    }
}
