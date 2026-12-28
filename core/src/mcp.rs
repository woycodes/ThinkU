//! The MCP servers the user added, in the `mcpServers` format other apps use.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Server {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub args: Vec<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub env: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub headers: BTreeMap<String, String>,
    #[serde(default = "yes")]
    pub enabled: bool,
}

fn yes() -> bool {
    true
}

pub type Servers = BTreeMap<String, Server>;

impl Server {
    /// What runs or answers, without secrets.
    pub fn target(&self) -> String {
        match (&self.command, &self.url) {
            (Some(command), _) => std::iter::once(command).chain(&self.args).cloned().collect::<Vec<_>>().join(" "),
            (None, url) => url.clone().unwrap_or_default(),
        }
    }

    fn config(&self) -> Value {
        // Tools appear by their own name instead of through a scripting tool small models cannot use.
        match &self.command {
            Some(command) => {
                let command: Vec<&String> = std::iter::once(command).chain(&self.args).collect();
                json!({"type": "local", "command": command, "environment": self.env, "codemode": false})
            }
            None => json!({"type": "remote", "url": self.url, "headers": self.headers, "oauth": false, "codemode": false}),
        }
    }
}

/// Reads pasted JSON: `{"mcpServers": {...}}` or just the servers.
pub fn parse(text: &str) -> Result<Servers, String> {
    let value: Value = serde_json::from_str(text).map_err(|e| format!("JSON MCP tidak bisa dibaca: {e}"))?;
    let servers = value.get("mcpServers").cloned().unwrap_or(value);
    let servers: Servers = serde_json::from_value(servers).map_err(|e| format!("Isi MCP tidak sesuai: {e}"))?;
    if servers.is_empty() {
        return Err("Tidak ada server MCP di dalamnya.".into());
    }
    for (name, server) in &servers {
        let plain = |c: char| c.is_ascii_alphanumeric() || c == '-' || c == '_';
        if name.is_empty() || name.len() > 32 || !name.chars().all(plain) {
            return Err(format!("Nama MCP “{name}” hanya boleh huruf, angka, - dan _ (maksimum 32)."));
        }
        let web = server.url.as_deref().is_some_and(|u| u.starts_with("https://") || u.starts_with("http://"));
        if server.command.as_deref().is_none_or(|c| c.trim().is_empty()) && !web {
            return Err(format!("MCP “{name}” perlu perintah atau alamat http(s)."));
        }
    }
    Ok(servers)
}

pub fn config(servers: &Servers) -> Value {
    let on: serde_json::Map<String, Value> = servers.iter().filter(|(_, s)| s.enabled).map(|(n, s)| (n.clone(), s.config())).collect();
    json!({ "servers": on })
}
