use serde_json::json;
use std::path::PathBuf;
use std::time::Duration;
use thinku_core::tools::{execute, needs_permission, run_with_timeout};

fn work() -> (tempfile::TempDir, PathBuf) {
    let d = tempfile::tempdir().unwrap();
    let w = d.path().join("kerja saya (1)");
    std::fs::create_dir(&w).unwrap();
    std::fs::write(w.join("a.txt"), "satu dua satu").unwrap();
    std::fs::write(d.path().join("secret"), "x").unwrap();
    (d, w)
}

#[tokio::test]
async fn edit_replaces_single_match() {
    let (_d, w) = work();
    execute("edit_file", &json!({"path":"a.txt","old_text":"dua","new_text":"$1"}), &w).await.unwrap();
    assert_eq!(std::fs::read_to_string(w.join("a.txt")).unwrap(), "satu $1 satu");
}

#[tokio::test]
async fn edit_zero_or_two_matches_errors_and_leaves_file() {
    let (_d, w) = work();
    for old in ["tiga", "satu", ""] {
        assert!(execute("edit_file", &json!({"path":"a.txt","old_text":old,"new_text":"z"}), &w).await.is_err());
    }
    assert_eq!(std::fs::read_to_string(w.join("a.txt")).unwrap(), "satu dua satu");
}

#[test]
fn read_inside_is_free() {
    let (_d, w) = work();
    assert!(!needs_permission("read_file", &json!({"path":"a.txt"}), &w));
    assert!(!needs_permission("list_dir", &json!({"path":"."}), &w));
    assert!(!needs_permission("search", &json!({"pattern":"x"}), &w));
}

#[test]
fn read_parent_absolute_and_symlink_escape_need_permission() {
    let (d, w) = work();
    std::os::unix::fs::symlink(d.path().join("secret"), w.join("link")).unwrap();
    std::os::unix::fs::symlink(d.path().join("belum-ada"), w.join("dangling")).unwrap();
    for p in ["../secret", "/etc/hosts", "link", "dangling", "no/../../secret"] {
        assert!(needs_permission("read_file", &json!({"path":p}), &w), "{p}");
    }
    assert!(needs_permission("search", &json!({"pattern":"x","path":".."}), &w));
}

#[test]
fn writes_and_commands_need_permission() {
    let (_d, w) = work();
    for n in ["write_file", "edit_file", "run_command"] {
        assert!(needs_permission(n, &json!({"path":"a.txt","command":"ls"}), &w));
    }
}

#[tokio::test]
async fn bad_arguments_return_err_message() {
    let (_d, w) = work();
    assert!(execute("read_file", &json!({}), &w).await.unwrap_err().contains("path"));
    assert!(execute("nope", &json!({}), &w).await.is_err());
}

#[tokio::test]
async fn binary_file_is_refused() {
    let (_d, w) = work();
    std::fs::write(w.join("b"), [0u8, 159, 146, 150]).unwrap();
    assert!(execute("read_file", &json!({"path":"b"}), &w).await.is_err());
    assert!(execute("read_file", &json!({"path":"/dev/zero"}), &w).await.is_err());
}

#[tokio::test]
async fn long_output_is_truncated_with_note() {
    let (_d, w) = work();
    let out = execute("run_command", &json!({"command":"yes | head -c 5000000"}), &w).await.unwrap();
    assert!(out.len() < 31_000 && out.contains("dipotong"));
    std::fs::write(w.join("big"), "x\n".repeat(5000)).unwrap();
    let out = execute("read_file", &json!({"path":"big"}), &w).await.unwrap();
    assert!(out.lines().count() <= 2001 && out.contains("dipotong"));
}

#[tokio::test]
async fn command_times_out_and_kills_children() {
    let (_d, w) = work();
    let e = run_with_timeout("sleep 1 && touch late & wait", &w, Duration::from_millis(200)).await.unwrap_err();
    assert!(e.contains("Waktu habis"));
    tokio::time::sleep(Duration::from_millis(1300)).await;
    assert!(!w.join("late").exists());
}

#[tokio::test]
async fn command_reports_exit_code_and_does_not_wait_for_background() {
    let (_d, w) = work();
    assert!(execute("run_command", &json!({"command":"echo no >&2; exit 3"}), &w).await.unwrap().contains("exit 3"));
    let t = std::time::Instant::now();
    execute("run_command", &json!({"command":"sleep 5 & echo ok"}), &w).await.unwrap();
    assert!(t.elapsed() < Duration::from_secs(3));
}

#[tokio::test]
async fn command_runs_in_a_login_shell() {
    let (_d, w) = work();
    let out = execute("run_command", &json!({"command":"[[ -o login ]] && echo ya"}), &w).await.unwrap();
    assert!(out.contains("ya"), "{out}");
}

#[tokio::test]
async fn tilde_means_home_and_card_shows_real_path() {
    let (_d, w) = work();
    let home = std::env::var("HOME").unwrap();
    let e = execute("read_file", &json!({"path":"~/thinku-tidak-ada"}), &w).await.unwrap_err();
    assert!(e.contains(&format!("{home}/thinku-tidak-ada")), "{e}");
    assert!(needs_permission("read_file", &json!({"path":"~/x"}), &w));
    let card = thinku_core::tools::detail("write_file", &json!({"path":"~/x.txt","content":"c"}), &w);
    assert!(card.starts_with(&format!("{home}/x.txt\n")), "{card}");
    let real = w.canonicalize().unwrap();
    let card = thinku_core::tools::detail("edit_file", &json!({"path":"a.txt"}), &w);
    assert!(card.starts_with(&real.join("a.txt").display().to_string()), "{card}");
}

#[tokio::test]
async fn search_can_be_abandoned_midway() {
    let (_d, w) = work();
    for i in 0..3000 {
        std::fs::write(w.join(format!("f{i}")), "x\n".repeat(200)).unwrap();
    }
    let args = json!({"pattern":"tidak-ada"});
    let r = tokio::time::timeout(Duration::from_millis(1), execute("search", &args, &w)).await;
    assert!(r.is_err(), "search blocked the runtime");
}
