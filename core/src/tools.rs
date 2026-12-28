use regex::Regex;
use serde_json::{json, Value};
use std::path::{Component, Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::io::{AsyncRead, AsyncReadExt};

const MAX_OUTPUT: usize = 30_000;
const MAX_READ: usize = 100_000;
const MAX_LINES: usize = 2_000;
const MAX_FILE: u64 = 10_000_000;
const MAX_MATCHES: usize = 200;
const COMMAND_TIMEOUT: Duration = Duration::from_secs(120);
const SEARCH_TIMEOUT: Duration = Duration::from_secs(30);

pub fn definitions() -> Vec<Value> {
    let f = |name: &str, description: &str, props: Value, required: &[&str]| {
        json!({"type":"function","function":{"name":name,"description":description,
            "parameters":{"type":"object","properties":props,"required":required}}})
    };
    let s = json!({"type":"string"});
    let i = json!({"type":"integer"});
    vec![
        f("read_file", "Read a UTF-8 text file. Path is relative to the work folder.", json!({"path":s,"offset":i,"limit":i}), &["path"]),
        f("list_dir", "List a directory.", json!({"path":s}), &["path"]),
        f("search", "Search file contents with a regular expression.", json!({"pattern":s,"path":s}), &["pattern"]),
        f("write_file", "Create or overwrite a file.", json!({"path":s,"content":s}), &["path", "content"]),
        f("edit_file", "Replace old_text, which must occur exactly once, with new_text.", json!({"path":s,"old_text":s,"new_text":s}), &["path", "old_text", "new_text"]),
        f("run_command", "Run a zsh command in the work folder (120 s limit).", json!({"command":s}), &["command"]),
    ]
}

/// `~` means the home folder; other relative paths start at the work folder.
fn resolve(path: &str, workdir: &Path) -> PathBuf {
    let home = || std::env::var_os("HOME").map(PathBuf::from);
    let rest = if path == "~" { Some("") } else { path.strip_prefix("~/") };
    match (rest, home()) {
        (Some(rest), Some(home)) => home.join(rest),
        _ => workdir.join(path),
    }
}

/// The path with symlinks followed, as far as it exists.
fn real(path: &Path) -> PathBuf {
    if let Ok(real) = path.canonicalize() {
        return real;
    }
    match (path.parent(), path.file_name()) {
        (Some(parent), Some(name)) => real(parent).join(name),
        _ => path.to_path_buf(),
    }
}

/// True only if `path` certainly stays inside `workdir` after symlinks are resolved.
fn inside(path: &Path, workdir: &Path) -> bool {
    let Ok(root) = workdir.canonicalize() else { return false };
    if let Ok(real) = path.canonicalize() {
        return real.starts_with(&root);
    }
    // Missing target: a `..` or a dangling link cannot be judged, so it is outside.
    if path.components().any(|c| c == Component::ParentDir) || path.symlink_metadata().is_ok() {
        return false;
    }
    path.parent().is_some_and(|p| inside(p, workdir))
}

pub fn needs_permission(name: &str, args: &Value, workdir: &Path) -> bool {
    match name {
        "read_file" | "list_dir" | "search" => {
            let path = args["path"].as_str().unwrap_or(".");
            !inside(&resolve(path, workdir), workdir)
        }
        _ => true,
    }
}

pub fn summary(name: &str, args: &Value) -> String {
    let get = |k: &str| args[k].as_str().unwrap_or("?").to_string();
    let text = match name {
        "read_file" => format!("Membaca {}", get("path")),
        "list_dir" => format!("Melihat isi {}", get("path")),
        "search" => format!("Mencari “{}”", get("pattern")),
        "write_file" => format!("Tulis {}", get("path")),
        "edit_file" => format!("Ubah {}", get("path")),
        "run_command" => format!("Jalankan {}", get("command")),
        "use_skill" => format!("Memakai skill {}", get("name")),
        other => other.to_string(),
    };
    text.lines().next().unwrap_or("").chars().take(120).collect()
}

/// Everything the user needs to judge a permission request; never shortened.
pub fn detail(name: &str, args: &Value, workdir: &Path) -> String {
    let get = |k: &str| args[k].as_str().unwrap_or("?");
    let path = || real(&resolve(get("path"), workdir)).display().to_string();
    match name {
        "run_command" => get("command").to_string(),
        "write_file" => format!("{}\n\n{}", path(), get("content")),
        "edit_file" => format!("{}\n\n--- lama\n{}\n+++ baru\n{}", path(), get("old_text"), get("new_text")),
        _ => path(),
    }
}

fn arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
    args[key].as_str().ok_or_else(|| format!("Argumen \"{key}\" (teks) wajib diisi."))
}

fn read_text(path: &Path) -> Result<String, String> {
    let meta = std::fs::metadata(path).map_err(|e| format!("{}: {e}", path.display()))?;
    if !meta.is_file() {
        return Err("Bukan file biasa.".into());
    }
    if meta.len() > MAX_FILE {
        return Err("File terlalu besar (lebih dari 10 MB).".into());
    }
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
    match String::from_utf8(bytes) {
        Ok(t) if !t.contains('\0') => Ok(t),
        _ => Err("File biner atau bukan teks UTF-8.".into()),
    }
}

fn truncate(mut text: String, max: usize) -> String {
    if text.len() > max {
        let mut end = max;
        while !text.is_char_boundary(end) {
            end -= 1;
        }
        text.truncate(end);
        text.push_str("\n[keluaran dipotong]");
    }
    text
}

fn read_file(args: &Value, workdir: &Path) -> Result<String, String> {
    let text = read_text(&resolve(arg(args, "path")?, workdir))?;
    let offset = args["offset"].as_u64().unwrap_or(1).max(1) as usize - 1;
    let limit = args["limit"].as_u64().map_or(MAX_LINES, |n| (n as usize).min(MAX_LINES));
    let mut lines = text.split_inclusive('\n').skip(offset);
    let mut out: String = lines.by_ref().take(limit).collect();
    if lines.next().is_some() {
        out = truncate(out, MAX_READ - 100);
        if !out.ends_with('\n') {
            out.push('\n');
        }
        out.push_str("[dipotong; pakai offset untuk lanjut]");
        return Ok(out);
    }
    Ok(truncate(out, MAX_READ))
}

fn list_dir(args: &Value, workdir: &Path) -> Result<String, String> {
    let mut names: Vec<String> = std::fs::read_dir(resolve(arg(args, "path")?, workdir))
        .map_err(|e| e.to_string())?
        .flatten()
        .map(|e| {
            let slash = if e.path().is_dir() { "/" } else { "" };
            format!("{}{slash}", e.file_name().to_string_lossy())
        })
        .collect();
    names.sort();
    Ok(truncate(names.join("\n"), MAX_OUTPUT))
}

fn search(args: &Value, workdir: &Path, abandoned: &AtomicBool) -> Result<String, String> {
    let started = Instant::now();
    let re = Regex::new(arg(args, "pattern")?).map_err(|e| e.to_string())?;
    let root = resolve(args["path"].as_str().unwrap_or("."), workdir);
    let walk = ignore::WalkBuilder::new(&root)
        .require_git(false)
        .filter_entry(|e| !matches!(e.file_name().to_str(), Some(".git" | "target" | "node_modules")))
        .build();
    let mut found = vec![];
    'files: for entry in walk.flatten().filter(|e| e.file_type().is_some_and(|t| t.is_file())) {
        if abandoned.load(Ordering::Relaxed) || started.elapsed() > SEARCH_TIMEOUT {
            found.push("[pencarian dihentikan sebelum selesai; persempit path]".into());
            break;
        }
        let Ok(text) = read_text(entry.path()) else { continue };
        let shown = entry.path().strip_prefix(workdir).unwrap_or(entry.path());
        for (n, line) in text.lines().enumerate().filter(|(_, l)| re.is_match(l)) {
            let line: String = line.chars().take(300).collect();
            found.push(format!("{}:{}: {line}", shown.display(), n + 1));
            if found.len() >= MAX_MATCHES {
                found.push("[hasil dipotong]".into());
                break 'files;
            }
        }
    }
    Ok(if found.is_empty() { "Tidak ada hasil.".into() } else { truncate(found.join("\n"), MAX_OUTPUT) })
}

fn write_file(args: &Value, workdir: &Path) -> Result<String, String> {
    let path = resolve(arg(args, "path")?, workdir);
    let content = arg(args, "content")?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    std::fs::write(&path, content).map_err(|e| e.to_string())?;
    Ok(format!("Ditulis {} byte.", content.len()))
}

fn edit_file(args: &Value, workdir: &Path) -> Result<String, String> {
    let path = resolve(arg(args, "path")?, workdir);
    let (old, new) = (arg(args, "old_text")?, arg(args, "new_text")?);
    if old.is_empty() {
        return Err("old_text tidak boleh kosong.".into());
    }
    let text = read_text(&path)?;
    match text.matches(old).count() {
        1 => {
            std::fs::write(&path, text.replacen(old, new, 1)).map_err(|e| e.to_string())?;
            Ok("Berhasil diubah.".into())
        }
        0 => Err("old_text tidak ditemukan di file.".into()),
        n => Err(format!("old_text muncul {n} kali; sertakan lebih banyak konteks agar unik.")),
    }
}

/// Kills the whole process group unless the command finished by itself.
struct Group(Option<i32>);

impl Drop for Group {
    fn drop(&mut self) {
        if let Some(pid) = self.0 {
            unsafe { libc::killpg(pid, libc::SIGKILL) };
        }
    }
}

fn collect(pipe: Option<impl AsyncRead + Unpin + Send + 'static>, into: Arc<Mutex<Vec<u8>>>) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let Some(mut pipe) = pipe else { return };
        let mut chunk = [0u8; 8192];
        while let Ok(n @ 1..) = pipe.read(&mut chunk).await {
            let mut all = into.lock().unwrap();
            let room = (MAX_OUTPUT * 2).saturating_sub(all.len());
            all.extend_from_slice(&chunk[..n.min(room)]);
        }
    })
}

pub async fn run_with_timeout(command: &str, workdir: &Path, limit: Duration) -> Result<String, String> {
    let mut child = tokio::process::Command::new("/bin/zsh")
        .args(["-lc", command])
        .current_dir(workdir)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .process_group(0)
        .kill_on_drop(true)
        .spawn()
        .map_err(|e| e.to_string())?;
    let mut group = Group(child.id().map(|id| id as i32));
    let output = Arc::new(Mutex::new(Vec::new()));
    let readers = [collect(child.stdout.take(), output.clone()), collect(child.stderr.take(), output.clone())];
    let status = tokio::time::timeout(limit, child.wait()).await;
    let Ok(status) = status else {
        drop(group);
        return Err(format!("Waktu habis setelah {} detik; perintah dihentikan.", limit.as_secs()));
    };
    group.0 = None;
    // A background process may hold the pipes open; do not wait for it.
    for mut reader in readers {
        if tokio::time::timeout(Duration::from_millis(300), &mut reader).await.is_err() {
            reader.abort();
        }
    }
    let text = String::from_utf8_lossy(&output.lock().unwrap()).into_owned();
    let status = status.map_err(|e| e.to_string())?;
    let mut out = truncate(text, MAX_OUTPUT);
    if !status.success() {
        out.push_str(&format!("\n[exit {}]", status.code().map_or("sinyal".into(), |c| c.to_string())));
    }
    Ok(if out.is_empty() { "(tanpa keluaran)".into() } else { out })
}

pub async fn execute(name: &str, args: &Value, workdir: &Path) -> Result<String, String> {
    if name == "run_command" {
        return run_with_timeout(arg(args, "command")?, workdir, COMMAND_TIMEOUT).await;
    }
    // File work runs off the async threads so Stop and other chats stay responsive.
    let flag = Arc::new(AtomicBool::new(false));
    let _abandon = Abandon(flag.clone());
    let (name, args, workdir) = (name.to_string(), args.clone(), workdir.to_path_buf());
    tokio::task::spawn_blocking(move || match name.as_str() {
        "read_file" => read_file(&args, &workdir),
        "list_dir" => list_dir(&args, &workdir),
        "search" => search(&args, &workdir, &flag),
        "write_file" => write_file(&args, &workdir),
        "edit_file" => edit_file(&args, &workdir),
        _ => Err(format!("Tool \"{name}\" tidak dikenal.")),
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Tells a blocking tool that nobody is waiting for it any more.
struct Abandon(Arc<AtomicBool>);

impl Drop for Abandon {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
    }
}
