mod common;
use common::*;
use serde_json::json;
use std::path::Path;
use thinku_core::relocate::{clear, copy};
use tokio_util::sync::CancellationToken;

fn write(dir: &Path, file: &str, text: &str) {
    let path = dir.join(file);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

fn models(dir: &Path) {
    write(dir, "blobs/sha256-aa", "isi model");
    write(dir, "blobs/sha256-bb-partial", "setengah");
    write(dir, "manifests/hf.co/u/x/Q4", "daftar");
    write(dir, "catatan.txt", "milik pengguna");
    // Ollama 0.40 lists models by links into blobs, and keeps notes on them.
    write(dir, "metadata/sha256-aa.json", "catatan model");
    std::fs::create_dir_all(dir.join("manifests-v2/hf.co/u/x")).unwrap();
    std::os::unix::fs::symlink("../../../../blobs/sha256-aa", dir.join("manifests-v2/hf.co/u/x/Q4")).unwrap();
}

#[test]
fn moves_what_is_ollamas_and_nothing_else() {
    // Across disks the bytes are copied; on one disk they are linked.
    for link in [true, false] {
        let d = tempfile::tempdir().unwrap();
        let (from, to) = (d.path().join("lama"), d.path().join("baru/folder"));
        models(&from);
        let mut seen = (0, 0);
        let moved = copy(&from, &to, link, &CancellationToken::new(), |done, total| seen = (done, total)).unwrap().unwrap();
        assert_eq!(seen.0, seen.1);
        assert!(from.join("blobs/sha256-aa").exists(), "asli dihapus sebelum waktunya");
        clear(&from, moved);
        assert_eq!(std::fs::read_to_string(to.join("blobs/sha256-aa")).unwrap(), "isi model");
        assert_eq!(std::fs::read_to_string(to.join("manifests/hf.co/u/x/Q4")).unwrap(), "daftar");
        let list = to.join("manifests-v2/hf.co/u/x/Q4");
        assert_eq!(std::fs::read_link(&list).unwrap(), Path::new("../../../../blobs/sha256-aa"));
        assert_eq!(std::fs::read_to_string(&list).unwrap(), "isi model");
        assert_eq!(std::fs::read_to_string(to.join("metadata/sha256-aa.json")).unwrap(), "catatan model");
        assert!(!from.join("manifests-v2").exists() && !from.join("metadata").exists());
        assert!(to.join("blobs/sha256-bb-partial").exists() && !to.join("catatan.txt").exists());
        assert!(!from.join("blobs").exists() && !from.join("manifests").exists() && from.join("catatan.txt").exists());
    }
}

#[test]
fn stopping_leaves_the_old_folder_whole_and_the_new_one_clean() {
    let d = tempfile::tempdir().unwrap();
    let (from, to) = (d.path().join("lama"), d.path().join("baru"));
    models(&from);
    write(&to, "blobs/sha256-lain", "sudah ada");
    let stop = CancellationToken::new();
    let result = copy(&from, &to, false, &stop, |done, _| if done > 0 { stop.cancel() }).unwrap();
    assert!(result.is_none());
    assert!(from.join("blobs/sha256-aa").exists() && from.join("manifests/hf.co/u/x/Q4").exists());
    let left: Vec<_> = std::fs::read_dir(to.join("blobs")).unwrap().map(|e| e.unwrap().file_name().into_string().unwrap()).collect();
    assert_eq!(left, ["sha256-lain"]);
}

#[test]
fn what_the_new_folder_already_holds_is_kept() {
    let d = tempfile::tempdir().unwrap();
    let (from, to) = (d.path().join("lama"), d.path().join("baru"));
    models(&from);
    write(&to, "manifests/hf.co/u/x/Q4", "daftar lain");
    write(&to, "blobs/sha256-aa", "isi");
    let moved = copy(&from, &to, true, &CancellationToken::new(), |_, _| {}).unwrap().unwrap();
    clear(&from, moved);
    // A clashing list stays where it was; a short model file was a broken copy.
    assert_eq!(std::fs::read_to_string(to.join("manifests/hf.co/u/x/Q4")).unwrap(), "daftar lain");
    assert_eq!(std::fs::read_to_string(from.join("manifests/hf.co/u/x/Q4")).unwrap(), "daftar");
    assert_eq!(std::fs::read_to_string(to.join("blobs/sha256-aa")).unwrap(), "isi model");
}

#[test]
fn a_folder_inside_the_old_one_is_refused() {
    let d = tempfile::tempdir().unwrap();
    let from = d.path().join("lama");
    models(&from);
    for to in [from.clone(), from.join("blobs/x"), d.path().to_path_buf(), "relatif".into()] {
        assert!(copy(&from, &to, true, &CancellationToken::new(), |_, _| {}).is_err(), "{to:?}");
    }
    assert!(from.join("blobs/sha256-aa").exists());
}

#[tokio::test]
async fn moving_from_the_app_changes_the_setting_after_the_files_are_there() {
    let s = ollama().await;
    let mut app = start(&s.uri());
    let (from, to) = (app.work.path().join("lama"), app.work.path().join("baru"));
    models(&from);
    app.send(json!({"type":"set_server","settings":{"models_dir":from}})).await;
    app.until("server").await;
    app.send(json!({"type":"move_models","path":to})).await;
    let done = app.until("move_done").await;
    assert_eq!((done["outcome"].as_str(), done["message"].as_str()), (Some("done"), Some("")));
    assert!(to.join("blobs/sha256-aa").exists() && !from.join("blobs").exists());
    app.send(json!({"type":"get_server"})).await;
    assert_eq!(app.until("server").await["settings"]["models_dir"], to.to_str().unwrap());
    app.send(json!({"type":"move_models","path":to})).await;
    assert_eq!(app.until("move_done").await["outcome"], "failed");
}
