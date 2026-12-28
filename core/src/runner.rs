//! Runs the bundled Ollama server.
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::process::{Child, Command};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ServerSettings {
    pub port: u16,
    /// Listen on every interface, not only this Mac.
    pub expose: bool,
    pub models_dir: String,
    pub context_length: u32,
    pub keep_alive: String,
    pub num_parallel: u32,
    pub max_loaded: u32,
    pub flash_attention: bool,
    pub kv_cache_type: String,
    pub auto_start: bool,
}

impl Default for ServerSettings {
    fn default() -> Self {
        ServerSettings::new("")
    }
}

impl ServerSettings {
    pub fn new(models_dir: &str) -> Self {
        ServerSettings {
            port: 11434,
            expose: false,
            models_dir: models_dir.into(),
            context_length: 32_768,
            keep_alive: "5m".into(),
            num_parallel: 1,
            max_loaded: 1,
            flash_attention: true,
            kv_cache_type: "f16".into(),
            auto_start: true,
        }
    }

    /// Brings every value back into a range Ollama accepts.
    pub fn checked(mut self) -> Self {
        if self.port == 0 {
            self.port = 11434;
        }
        self.context_length = self.context_length.clamp(1024, 1_048_576);
        self.num_parallel = self.num_parallel.clamp(1, 16);
        self.max_loaded = self.max_loaded.clamp(1, 16);
        if !["f16", "q8_0", "q4_0"].contains(&self.kv_cache_type.as_str()) {
            self.kv_cache_type = "f16".into();
        }
        if self.keep_alive.trim().is_empty() {
            self.keep_alive = "5m".into();
        }
        self
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Stopped,
    Starting,
    Running,
    /// Someone else's Ollama answers on the port.
    External,
    Failed,
}

#[derive(Default)]
struct Inner {
    child: Option<Child>,
    status: Option<Status>,
    version: String,
}

#[derive(Clone)]
pub struct Runner {
    bin: PathBuf,
    log: PathBuf,
    inner: Arc<Mutex<Inner>>,
    /// Serialises start and stop.
    busy: Arc<tokio::sync::Mutex<()>>,
    /// Set for good once the app is quitting.
    closing: Arc<AtomicBool>,
}

async fn version(port: u16) -> Option<String> {
    let http = reqwest::Client::builder().timeout(Duration::from_secs(2)).build().ok()?;
    let res = http.get(format!("http://127.0.0.1:{port}/api/version")).send().await.ok()?;
    let body: serde_json::Value = res.error_for_status().ok()?.json().await.ok()?;
    body["version"].as_str().map(str::to_string)
}

fn kill_group(child: &Child) {
    if let Some(pid) = child.id() {
        unsafe { libc::killpg(pid as i32, libc::SIGKILL) };
    }
}

impl Runner {
    pub fn new(bin: PathBuf, log: PathBuf) -> Self {
        Runner { bin, log, inner: Arc::default(), busy: Arc::default(), closing: Arc::default() }
    }

    pub fn status(&self) -> (Status, String) {
        let mut inner = self.inner.lock().unwrap();
        // Our own server may have died since it was last seen.
        if inner.child.as_mut().is_some_and(|c| !matches!(c.try_wait(), Ok(None))) {
            inner.child = None;
            inner.status = Some(Status::Failed);
        }
        (inner.status.unwrap_or(Status::Stopped), inner.version.clone())
    }

    pub fn log_tail(&self) -> String {
        let text = String::from_utf8_lossy(&std::fs::read(&self.log).unwrap_or_default()).into_owned();
        let skip = text.chars().count().saturating_sub(4000);
        text.chars().skip(skip).collect()
    }

    fn set(&self, status: Status, version: &str) {
        let mut inner = self.inner.lock().unwrap();
        inner.status = Some(status);
        inner.version = version.to_string();
    }

    fn spawn(&self, s: &ServerSettings) -> std::io::Result<Child> {
        if let Some(dir) = self.log.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let log = std::fs::File::create(&self.log)?;
        let host = if s.expose { "0.0.0.0" } else { "127.0.0.1" };
        Command::new(&self.bin)
            .arg("serve")
            .env("OLLAMA_HOST", format!("{host}:{}", s.port))
            .env("OLLAMA_MODELS", &s.models_dir)
            .env("OLLAMA_CONTEXT_LENGTH", s.context_length.to_string())
            .env("OLLAMA_KEEP_ALIVE", &s.keep_alive)
            .env("OLLAMA_NUM_PARALLEL", s.num_parallel.to_string())
            .env("OLLAMA_MAX_LOADED_MODELS", s.max_loaded.to_string())
            .env("OLLAMA_FLASH_ATTENTION", if s.flash_attention { "1" } else { "0" })
            .env("OLLAMA_KV_CACHE_TYPE", &s.kv_cache_type)
            .stdin(Stdio::null())
            .stdout(log.try_clone()?)
            .stderr(log)
            .process_group(0)
            .kill_on_drop(true)
            .spawn()
    }

    /// Remembers which process is ours, so a later run can find it after a crash.
    fn pid_file(&self) -> PathBuf {
        self.log.with_file_name("ollama.pid")
    }

    /// Kills the server an earlier run of this app left behind, if that is what the file points to.
    async fn reclaim(&self) {
        let Ok(text) = std::fs::read_to_string(self.pid_file()) else { return };
        let mut numbers = text.split_whitespace().map(|n| n.parse::<i32>());
        let (Some(Ok(pid)), Some(Ok(owner))) = (numbers.next(), numbers.next()) else { return };
        // Another open copy of the app still looks after it.
        if owner != std::process::id() as i32 && unsafe { libc::kill(owner, 0) } == 0 {
            return;
        }
        let _ = std::fs::remove_file(self.pid_file());
        let Ok(out) = Command::new("/bin/ps").args(["-ww", "-o", "command=", "-p", &pid.to_string()]).output().await else { return };
        // The number may belong to something else by now.
        if !String::from_utf8_lossy(&out.stdout).contains(&*self.bin.to_string_lossy()) {
            return;
        }
        unsafe { libc::killpg(pid, libc::SIGKILL) };
        for _ in 0..50 {
            if unsafe { libc::kill(pid, 0) } != 0 {
                break;
            }
            // It may be our own dead child, waiting to be collected.
            unsafe { libc::waitpid(pid, std::ptr::null_mut(), libc::WNOHANG) };
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    pub async fn start(&self, settings: &ServerSettings) {
        let _busy = self.busy.lock().await;
        if self.closing.load(Ordering::SeqCst) || self.inner.lock().unwrap().child.is_some() {
            return;
        }
        self.reclaim().await;
        if let Some(v) = version(settings.port).await {
            return self.set(Status::External, &v);
        }
        self.set(Status::Starting, "");
        let child = match self.spawn(settings) {
            Ok(child) => child,
            Err(e) => {
                let _ = std::fs::write(&self.log, format!("Tidak bisa menjalankan {}: {e}", self.bin.display()));
                return self.set(Status::Failed, "");
            }
        };
        if let Some(pid) = child.id() {
            let _ = std::fs::write(self.pid_file(), format!("{pid} {}", std::process::id()));
        }
        self.inner.lock().unwrap().child = Some(child);
        for _ in 0..150 {
            if let Some(v) = version(settings.port).await {
                return self.set(Status::Running, &v);
            }
            let dead = self.inner.lock().unwrap().child.as_mut().is_none_or(|c| !matches!(c.try_wait(), Ok(None)));
            if dead {
                break;
            }
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
        self.kill().await;
        self.set(Status::Failed, "");
    }

    async fn kill(&self) {
        let child = self.inner.lock().unwrap().child.take();
        if let Some(mut child) = child {
            kill_group(&child);
            let _ = child.wait().await;
            let _ = std::fs::remove_file(self.pid_file());
        }
    }

    /// Stops our server and refuses to start another: the app is quitting.
    pub async fn close(&self) {
        self.closing.store(true, Ordering::SeqCst);
        self.stop().await;
    }

    /// Stops only a server this runner started.
    pub async fn stop(&self) {
        let _busy = self.busy.lock().await;
        self.kill().await;
        self.set(Status::Stopped, "");
    }
}
