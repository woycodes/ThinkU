use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use thinku_core::runner::{Runner, ServerSettings, Status};

/// A stand-in for `ollama serve` that answers /api/version and records its environment.
fn fake(dir: &std::path::Path) -> PathBuf {
    let bin = dir.join("ollama");
    std::fs::write(&bin, format!(r#"#!/bin/sh
env | grep ^OLLAMA_ > "{}/env"
exec /usr/bin/python3 -I -c '
import http.server, os
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"{{\"version\":\"9.9\"}}")
host, port = os.environ["OLLAMA_HOST"].split(":")
print("serving", flush=True)
http.server.HTTPServer((host, int(port)), H).serve_forever()
' "$0"
"#, dir.display())).unwrap();
    std::fs::set_permissions(&bin, std::fs::Permissions::from_mode(0o755)).unwrap();
    bin
}

fn free_port() -> u16 {
    std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port()
}

#[tokio::test]
async fn starts_with_settings_as_environment_and_stops() {
    let d = tempfile::tempdir().unwrap();
    let mut s = ServerSettings::new("/models di sini");
    s.port = free_port();
    s.keep_alive = "1h".into();
    s.flash_attention = false;
    let r = Runner::new(fake(d.path()), d.path().join("ollama.log"));
    r.start(&s).await;
    assert_eq!(r.status(), (Status::Running, "9.9".to_string()));
    let env = std::fs::read_to_string(d.path().join("env")).unwrap();
    for line in ["OLLAMA_MODELS=/models di sini", "OLLAMA_KEEP_ALIVE=1h", "OLLAMA_CONTEXT_LENGTH=32768", "OLLAMA_FLASH_ATTENTION=0", "OLLAMA_NUM_PARALLEL=1", "OLLAMA_MAX_LOADED_MODELS=1", "OLLAMA_KV_CACHE_TYPE=f16"] {
        assert!(env.contains(line), "{line} missing in {env}");
    }
    assert!(r.log_tail().contains("serving"));
    r.stop().await;
    assert_eq!(r.status().0, Status::Stopped);
    assert!(std::net::TcpStream::connect(("127.0.0.1", s.port)).is_err());
}

#[tokio::test]
async fn an_ollama_already_on_the_port_is_used_and_left_alone() {
    let d = tempfile::tempdir().unwrap();
    let mut s = ServerSettings::new("m");
    s.port = free_port();
    let first = Runner::new(fake(d.path()), d.path().join("a.log"));
    first.start(&s).await;
    let second = Runner::new(d.path().join("tidak-ada"), d.path().join("b.log"));
    second.start(&s).await;
    assert_eq!(second.status().0, Status::External);
    second.stop().await;
    assert!(std::net::TcpStream::connect(("127.0.0.1", s.port)).is_ok());
    first.stop().await;
}

#[tokio::test]
async fn a_binary_that_dies_is_reported() {
    let d = tempfile::tempdir().unwrap();
    let mut s = ServerSettings::new("m");
    s.port = free_port();
    let r = Runner::new("/usr/bin/false".into(), d.path().join("c.log"));
    r.start(&s).await;
    assert_eq!(r.status().0, Status::Failed);
}

#[test]
fn settings_from_the_app_are_checked() {
    let mut s = ServerSettings::new("m");
    s.port = 0;
    s.num_parallel = 999;
    s.kv_cache_type = "rm -rf".into();
    let s = s.checked();
    assert_eq!((s.port, s.num_parallel, s.kv_cache_type.as_str()), (11434, 16, "f16"));
}

fn listening(port: u16) -> bool {
    std::net::TcpStream::connect(("127.0.0.1", port)).is_ok()
}

#[tokio::test]
async fn a_server_that_died_is_not_reported_as_running() {
    let d = tempfile::tempdir().unwrap();
    let mut s = ServerSettings::new("m");
    s.port = free_port();
    let r = Runner::new(fake(d.path()), d.path().join("a.log"));
    r.start(&s).await;
    let pid = std::fs::read_to_string(d.path().join("ollama.pid")).unwrap();
    std::process::Command::new("/bin/kill").args(["-9", pid.split(' ').next().unwrap()]).status().unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    assert_eq!(r.status().0, Status::Failed);
}

#[tokio::test]
async fn a_server_left_by_a_crashed_run_is_taken_back() {
    let d = tempfile::tempdir().unwrap();
    let mut s = ServerSettings::new("m");
    s.port = free_port();
    let bin = fake(d.path());
    let crashed = Runner::new(bin.clone(), d.path().join("a.log"));
    crashed.start(&s).await;
    // A crash never runs destructors.
    std::mem::forget(crashed);
    let next = Runner::new(bin, d.path().join("a.log"));
    next.start(&s).await;
    assert_eq!(next.status().0, Status::Running);
    next.stop().await;
    assert!(!listening(s.port));
}

#[tokio::test]
async fn nothing_starts_after_the_app_is_closing() {
    let d = tempfile::tempdir().unwrap();
    let mut s = ServerSettings::new("m");
    s.port = free_port();
    let r = Runner::new(fake(d.path()), d.path().join("a.log"));
    r.close().await;
    r.start(&s).await;
    assert_eq!(r.status().0, Status::Stopped);
    assert!(!listening(s.port));
}

#[tokio::test]
async fn a_server_of_an_app_that_is_still_open_is_left_alone() {
    let d = tempfile::tempdir().unwrap();
    let mut s = ServerSettings::new("m");
    s.port = free_port();
    let bin = fake(d.path());
    let first = Runner::new(bin.clone(), d.path().join("a.log"));
    first.start(&s).await;
    let mut other_app = std::process::Command::new("/bin/sleep").arg("30").spawn().unwrap();
    let pid_file = d.path().join("ollama.pid");
    let server = std::fs::read_to_string(&pid_file).unwrap().split(' ').next().unwrap().to_string();
    std::fs::write(&pid_file, format!("{server} {}", other_app.id())).unwrap();
    let second = Runner::new(bin, d.path().join("a.log"));
    second.start(&s).await;
    assert_eq!(second.status().0, Status::External);
    assert!(listening(s.port));
    other_app.kill().unwrap();
    other_app.wait().unwrap();
    first.stop().await;
}
