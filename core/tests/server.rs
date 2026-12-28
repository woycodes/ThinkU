mod common;
use common::*;
use serde_json::json;
use std::time::Duration;
use tokio::io::AsyncWriteExt;
use wiremock::matchers::{method, path};
use wiremock::{Mock, ResponseTemplate};

#[tokio::test]
async fn bad_line_then_new_chat_still_works() {
    let mut a = start("http://127.0.0.1:1");
    a.input.write_all(b"{nonsense\n").await.unwrap();
    assert_eq!(a.until("error").await["code"], "other");
    a.new_chat().await;
}

#[tokio::test]
async fn busy_chat_rejects_second_send_and_can_still_be_deleted() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, r#"TOOL shell {"command":"echo x"}"#).await;
    a.until("permission_request").await;
    a.say(&id, "dua").await;
    assert_eq!(a.until("error").await["code"], "busy");
    a.send(json!({"type":"delete_chat","chat_id":id})).await;
    loop {
        if a.until("chats").await["chats"] == json!([]) {
            break;
        }
    }
    assert!(!a.dir.path().join(format!("chats/{id}.json")).exists());
}

#[tokio::test]
async fn eof_exits_while_waiting_for_an_answer() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, r#"TOOL shell {"command":"echo x"}"#).await;
    a.until("permission_request").await;
    a.input.shutdown().await.unwrap();
    tokio::time::timeout(Duration::from_secs(20), a.core).await.unwrap().unwrap();
}

#[tokio::test]
async fn a_missing_engine_explains_itself() {
    use thinku_core::server::{run, Config};
    let s = ollama().await;
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config { data_dir: dir.path().to_path_buf(), ollama_url: Some(s.uri()), ..Default::default() };
    let store = thinku_core::store::Store::new(dir.path());
    let id = store.create(None).unwrap().id;
    let line = format!("{}\n", json!({"type":"send","chat_id":id,"text":"h","model":"m"}));
    let (mine, theirs) = tokio::io::duplex(1 << 16);
    run(tokio::io::BufReader::new(std::io::Cursor::new(line.into_bytes())), theirs, cfg).await;
    let mut out = String::new();
    tokio::io::AsyncReadExt::read_to_string(&mut tokio::io::AsyncReadExt::take(mine, 1 << 15), &mut out).await.unwrap();
    assert!(out.contains("Mesin agent (ocd)"), "{out}");
}

#[tokio::test]
async fn server_settings_are_reported_saved_and_clamped() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    a.send(json!({"type":"get_server"})).await;
    let first = a.until("server").await;
    assert_eq!(first["settings"]["port"], 11434);
    assert_eq!(first["status"], "external");
    let mut settings = first["settings"].clone();
    settings["num_parallel"] = json!(99);
    settings["keep_alive"] = json!("1h");
    a.send(json!({"type":"set_server","settings":settings})).await;
    let saved = a.until("server").await["settings"].clone();
    assert_eq!((saved["num_parallel"].as_u64(), saved["keep_alive"].as_str()), (Some(16), Some("1h")));
    assert!(std::fs::read_to_string(a.dir.path().join("settings.json")).unwrap().contains("1h"));
}

#[tokio::test]
async fn memory_and_model_delete() {
    let s = ollama().await;
    Mock::given(method("GET")).and(path("/api/ps"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"models":[{"name":"m","size":10,"size_vram":8,"context_length":4096}]})))
        .mount(&s).await;
    Mock::given(method("DELETE")).and(path("/api/delete")).respond_with(ResponseTemplate::new(200)).expect(1).mount(&s).await;
    let mut a = start(&s.uri());
    a.send(json!({"type":"memory"})).await;
    assert_eq!(a.until("memory").await["models"][0]["size_vram"], 8);
    a.send(json!({"type":"delete_model","name":"m"})).await;
    a.until("models").await;
}

#[test]
fn send_thinks_unless_told_otherwise() {
    let c: thinku_core::protocol::Command = serde_json::from_str(r#"{"type":"send","chat_id":"a","text":"h","model":"m"}"#).unwrap();
    assert!(matches!(c, thinku_core::protocol::Command::Send { think: true, .. }));
}
