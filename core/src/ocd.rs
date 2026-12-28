//! Runs the bundled `ocd` (opencode in Rust) and talks to its HTTP API.
use crate::ollama::LineBuffer;
use crate::mcp;
use crate::protocol::{Effort, ModelInfo, SkillInfo};
use crate::skills::{copy_dir, Skills};
use futures_util::StreamExt;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::{Child, Command};
use tokio::sync::Mutex;

/// Kills a process and everything it started. ocd leaves its shell commands behind when it exits.
fn kill_tree(root: i32) {
    let Ok(out) = std::process::Command::new("/bin/ps").args(["-axo", "pid=,ppid="]).output() else { return };
    let pairs: Vec<(i32, i32)> = String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|l| {
            let mut n = l.split_whitespace().map(|n| n.parse().ok());
            Some((n.next()??, n.next()??))
        })
        .collect();
    let mut all = vec![root];
    let mut i = 0;
    while i < all.len() {
        let parent = all[i];
        all.extend(pairs.iter().filter(|p| p.1 == parent).map(|p| p.0));
        i += 1;
    }
    for pid in all.into_iter().rev() {
        unsafe { libc::kill(pid, libc::SIGKILL) };
    }
}

struct Running {
    child: Child,
    /// Closing it tells ocd that its owner is gone.
    _stdin: tokio::process::ChildStdin,
    api: Api,
    key: String,
}

#[derive(Clone)]
pub struct Ocd {
    bin: PathBuf,
    /// Everything ocd reads and writes; the user's own opencode folders are not touched.
    pub dir: PathBuf,
    rg: Option<PathBuf>,
    state: Arc<Mutex<Option<Running>>>,
}

#[derive(Clone)]
pub struct Api {
    base: String,
    password: String,
    http: reqwest::Client,
    /// Counted to know whether a turn is using the server.
    _user: Arc<()>,
}

/// ripgrep, needed by the search tools; without it ocd would download one from GitHub.
fn find_rg(bundled: Option<PathBuf>) -> Option<PathBuf> {
    bundled.or_else(|| std::env::split_paths(&std::env::var_os("PATH")?).map(|d| d.join("rg")).find(|p| p.is_file()))
}

/// PATH as the user's terminal has it; apps started from the Finder only get the system folders,
/// where neither `npx` nor `python3` from Homebrew is found.
async fn login_path() -> Option<String> {
    static PATH: tokio::sync::OnceCell<Option<String>> = tokio::sync::OnceCell::const_new();
    PATH.get_or_init(|| async {
        let shell = std::env::var("SHELL").ok()?;
        let mut command = Command::new(shell);
        command.args(["-ilc", "printf '\\n<<%s>>' \"$PATH\""]).stdin(Stdio::null()).stderr(Stdio::null()).kill_on_drop(true);
        let output = tokio::time::timeout(Duration::from_secs(5), command.output()).await.ok()?.ok()?;
        let text = String::from_utf8_lossy(&output.stdout).into_owned();
        let path = text.rsplit_once("<<")?.1.split_once(">>")?.0.to_string();
        (!path.is_empty()).then_some(path)
    })
    .await
    .clone()
}

pub fn config(ollama_url: &str, models: &[ModelInfo], context: u32, servers: &mcp::Servers) -> String {
    let mut variants = vec![json!({"id": "off", "body": {"reasoning_effort": "none"}})];
    variants.extend(Effort::ALL.iter().map(|e| json!({"id": e.name(), "body": {"reasoning_effort": e.level()}})));
    let models: serde_json::Map<String, Value> = models
        .iter()
        .map(|m| {
            let model = json!({
                "limit": {"context": context, "output": (context / 4).clamp(256, 8192)},
                "capabilities": {"tools": m.supports_tools, "input": if m.supports_vision { vec!["text", "image"] } else { vec!["text"] }, "output": ["text"]},
                "variants": variants,
            });
            (m.name.clone(), model)
        })
        .collect();
    json!({
        "enabled_providers": ["ollama"],
        "providers": {"ollama": {
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": format!("{ollama_url}/v1"), "provider": "ollama", "apiKey": "ollama"},
            "models": models,
        }},
        "mcp": mcp::config(servers),
        // Without a choice ocd would ask with a form of its own.
        "websearch": {"provider": "exa"},
        "experimental": {"subagent_depth": 1, "subagent_join": true},
    })
    .to_string()
}

impl Ocd {
    pub fn new(bin: PathBuf, dir: PathBuf, rg: Option<PathBuf>) -> Self {
        Ocd { bin, dir, rg: find_rg(rg), state: Arc::default() }
    }

    pub fn searches(&self) -> bool {
        self.rg.is_some()
    }

    /// Where a chat without a work folder lives.
    pub fn no_folder(&self) -> std::io::Result<PathBuf> {
        let dir = self.dir.join("tanpa-folder");
        std::fs::create_dir_all(&dir)?;
        dir.canonicalize()
    }

    /// Gives ocd a copy of the enabled skills with nothing but a name, a description and the text.
    pub fn sync_skills(&self, skills: &Skills, enabled: &[SkillInfo]) -> std::io::Result<()> {
        let target = self.dir.join("config/opencode/skills");
        let staging = self.dir.join("skills.baru");
        let _ = std::fs::remove_dir_all(&staging);
        std::fs::create_dir_all(&staging)?;
        for skill in enabled {
            let Some(body) = skills.text(&skill.name) else { continue };
            let to = staging.join(&skill.name);
            copy_dir(&skills.path(&skill.name), &to)?;
            // JSON strings are valid YAML, so nothing in the description can add another field.
            let file = format!("---\nname: {}\ndescription: {}\n---\n{body}", skill.name, json!(skill.description));
            std::fs::write(to.join("SKILL.md"), file)?;
        }
        std::fs::create_dir_all(target.parent().unwrap_or(&self.dir))?;
        let _ = std::fs::remove_dir_all(&target);
        std::fs::rename(staging, target)
    }

    /// A server running with `config` and these skills; restarted when either changed and nobody is using it.
    pub async fn api(&self, config: String, skills: &Skills, enabled: &[SkillInfo]) -> Result<Api, String> {
        let texts: Vec<_> = enabled.iter().map(|s| (&s.name, &s.description, skills.text(&s.name))).collect();
        let key = format!("{config}{}", json!(texts));
        let mut state = self.state.lock().await;
        if let Some(running) = state.as_mut() {
            let alive = matches!(running.child.try_wait(), Ok(None));
            let busy = Arc::strong_count(&running.api._user) > 1;
            if alive && (busy || running.key == key) {
                return Ok(running.api.clone());
            }
            stop(state.take()).await;
        }
        self.sync_skills(skills, enabled).map_err(|e| format!("Gagal menyiapkan skill: {e}"))?;
        let running = self.start(config, key).await?;
        let api = running.api.clone();
        *state = Some(running);
        Ok(api)
    }

    async fn start(&self, config: String, key: String) -> Result<Running, String> {
        let fail = |e: std::io::Error| format!("Mesin agent (ocd) tidak bisa dijalankan: {e}");
        std::fs::create_dir_all(self.dir.join("home")).map_err(fail)?;
        let password = uuid::Uuid::new_v4().to_string();
        let log = std::fs::File::create(self.dir.join("ocd.log")).map_err(fail)?;
        // In a file, not in the environment: that is inherited by every command the agent runs.
        let settings = self.dir.join("config/opencode/opencode.json");
        std::fs::create_dir_all(self.dir.join("config/opencode")).map_err(fail)?;
        write_private(&settings, &config).map_err(fail)?;
        let mut command = Command::new(&self.bin);
        // Keys or settings meant for another opencode must not reach this one.
        for (name, _) in std::env::vars_os() {
            let name = name.to_string_lossy().into_owned();
            if ["OPENCODE", "OCD_", "XDG_", "ANTHROPIC_", "OPENAI_"].iter().any(|p| name.starts_with(p)) {
                command.env_remove(name);
            }
        }
        command
            .args(["serve", "--stdio", "--port", "0"])
            .current_dir(&self.dir)
            .env("XDG_DATA_HOME", self.dir.join("data"))
            .env("XDG_CONFIG_HOME", self.dir.join("config"))
            .env("XDG_STATE_HOME", self.dir.join("state"))
            .env("XDG_CACHE_HOME", self.dir.join("cache"))
            .env("OPENCODE_TEST_HOME", self.dir.join("home"))
            .env("OPENCODE_PASSWORD", &password)
            // Nothing from the work folder may change what ocd is allowed to do.
            .env("OPENCODE_DISABLE_PROJECT_CONFIG", "1")
            .env("OPENCODE_DISABLE_CLAUDE_CODE", "1")
            .env("OPENCODE_DISABLE_AUTOUPDATE", "1")
            .env("OPENCODE_DISABLE_MODELS_FETCH", "1")
            .env("OPENCODE_DISABLE_FREE_MODELS", "1")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(log)
            .process_group(0)
            .kill_on_drop(true);
        if let Some(path) = login_path().await {
            command.env("PATH", path);
        }
        if let Some(rg) = &self.rg {
            command.env("OPENCODE_RIPGREP_PATH", rg);
        }
        let mut child = command.spawn().map_err(fail)?;
        let stdin = child.stdin.take().ok_or("ocd tanpa stdin")?;
        let mut lines = BufReader::new(child.stdout.take().ok_or("ocd tanpa stdout")?).lines();
        let ready = tokio::time::timeout(Duration::from_secs(30), lines.next_line()).await;
        let url = match ready {
            Ok(Ok(Some(line))) => serde_json::from_str::<Value>(&line).ok().and_then(|v| v["url"].as_str().map(str::to_string)),
            _ => None,
        };
        let Some(base) = url else {
            return Err(format!("Mesin agent (ocd) tidak siap. Log: {}", self.dir.join("ocd.log").display()));
        };
        tokio::spawn(async move { while let Ok(Some(_)) = lines.next_line().await {} });
        let http = reqwest::Client::builder().no_proxy().connect_timeout(Duration::from_secs(5)).build().map_err(|e| e.to_string())?;
        Ok(Running { child, _stdin: stdin, api: Api { base, password, http, _user: Arc::default() }, key })
    }

    /// Removes a session and its history, starting ocd for it if needed.
    pub async fn forget(&self, session: &str) {
        let mut state = self.state.lock().await;
        if state.as_mut().is_none_or(|r| !matches!(r.child.try_wait(), Ok(None))) {
            // The key matches no real settings, so the next turn starts ocd afresh.
            *state = self.start("{}".into(), String::new()).await.ok();
        }
        let Some(api) = state.as_ref().map(|r| r.api.clone()) else { return };
        let _ = api.send(reqwest::Method::DELETE, &format!("/api/session/{session}"), Value::Null).await;
    }

    /// Stops ocd and whatever it still runs.
    pub async fn close(&self) {
        stop(self.state.lock().await.take()).await;
    }
}

/// Writes a file only this user can read.
pub fn write_private(path: &Path, text: &str) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
    let mut file = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(path)?;
    file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    file.write_all(text.as_bytes())
}

async fn stop(running: Option<Running>) {
    let Some(mut running) = running else { return };
    if let Some(pid) = running.child.id() {
        kill_tree(pid as i32);
    }
    let _ = running.child.wait().await;
}

/// The events of the whole server, one JSON object per `data:` line.
pub struct Events {
    stream: futures_util::stream::BoxStream<'static, reqwest::Result<Vec<u8>>>,
    buffer: LineBuffer,
    ready: std::collections::VecDeque<Value>,
}

impl Events {
    /// `None` once the server is gone. Safe to cancel.
    pub async fn next(&mut self) -> Option<Value> {
        loop {
            if let Some(event) = self.ready.pop_front() {
                return Some(event);
            }
            let chunk = self.stream.next().await?.ok()?;
            let lines = self.buffer.push(&chunk);
            self.ready.extend(lines.iter().filter_map(|l| serde_json::from_str(l.strip_prefix("data: ")?).ok()));
        }
    }
}

impl Api {
    fn request(&self, method: reqwest::Method, path: &str) -> reqwest::RequestBuilder {
        self.http.request(method, format!("{}{path}", self.base)).basic_auth("opencode", Some(&self.password))
    }

    async fn send(&self, method: reqwest::Method, path: &str, body: Value) -> Result<Value, String> {
        let request = self.request(method, path).timeout(Duration::from_secs(60));
        let request = if body.is_null() { request } else { request.json(&body) };
        let response = request.send().await.map_err(|e| format!("Mesin agent tidak menjawab: {e}"))?;
        let status = response.status();
        let text = response.text().await.unwrap_or_default();
        if !status.is_success() {
            return Err(format!("Mesin agent menolak ({status}): {text}"));
        }
        Ok(serde_json::from_str(&text).unwrap_or(Value::Null))
    }

    pub async fn post(&self, path: &str, body: Value) -> Result<Value, String> {
        self.send(reqwest::Method::POST, path, body).await
    }

    pub async fn delete(&self, path: &str) -> Result<Value, String> {
        self.send(reqwest::Method::DELETE, path, Value::Null).await
    }

    pub async fn put(&self, path: &str, body: Value) -> Result<Value, String> {
        self.send(reqwest::Method::PUT, path, body).await
    }

    /// The MCP servers as seen from `dir`, connecting them if needed.
    pub async fn mcp(&self, dir: &Path) -> Result<Vec<Value>, String> {
        let query = reqwest::Url::parse_with_params("http://x/api/mcp", [("location[directory]", dir.display().to_string())]).map_err(|e| e.to_string())?;
        let found = self.get(&format!("/api/mcp?{}", query.query().unwrap_or_default())).await?;
        Ok(found["data"].as_array().cloned().unwrap_or_default())
    }

    pub async fn get(&self, path: &str) -> Result<Value, String> {
        self.send(reqwest::Method::GET, path, Value::Null).await
    }

    pub async fn patch(&self, path: &str, body: Value) -> Result<Value, String> {
        self.send(reqwest::Method::PATCH, path, body).await
    }

    /// Subscribes first, so nothing published after this call is missed.
    pub async fn events(&self) -> Result<Events, String> {
        let response = self.request(reqwest::Method::GET, "/api/event").send().await.and_then(|r| r.error_for_status());
        let response = response.map_err(|e| format!("Mesin agent tidak menjawab: {e}"))?;
        let stream = response.bytes_stream().map(|c| c.map(|b| b.to_vec())).boxed();
        let mut events = Events { stream, buffer: LineBuffer::default(), ready: Default::default() };
        // The first event only says that we are connected.
        events.next().await.ok_or("Mesin agent menutup sambungan.")?;
        Ok(events)
    }
}

const MAX_SCANNED: usize = 200_000;

/// What in a work folder a tool could reach although reading it directly would ask.
#[derive(Debug, Default)]
pub struct Risks {
    /// Symlinks that lead out of the folder; ocd checks paths by their text only.
    pub links: Vec<String>,
    /// Files such as `.env`, which a text search would print without a question.
    pub secrets: bool,
    /// Too many files to be sure about either.
    pub unsure: bool,
}

/// The same names as the `read` rules that ask.
fn is_secret(name: &str) -> bool {
    (name.ends_with(".env") || name.contains(".env.")) && !name.ends_with(".env.example")
}

pub fn scan(dir: &Path) -> Risks {
    let mut risks = Risks::default();
    let Ok(root) = dir.canonicalize() else { return Risks { unsure: true, ..risks } };
    let walk = ignore::WalkBuilder::new(&root).standard_filters(false).follow_links(false).build();
    for (count, entry) in walk.flatten().enumerate() {
        if count == MAX_SCANNED {
            risks.unsure = true;
            break;
        }
        if entry.path_is_symlink() {
            // A broken link is treated as leading out too.
            if entry.path().canonicalize().map_or(true, |target| !target.starts_with(&root)) {
                if let Ok(link) = entry.path().strip_prefix(&root) {
                    risks.links.push(link.to_string_lossy().into_owned());
                }
            }
        }
        risks.secrets |= is_secret(&entry.file_name().to_string_lossy()) && !entry.path().is_dir();
    }
    risks
}
