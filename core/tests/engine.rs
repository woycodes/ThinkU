mod common;
use common::*;
use serde_json::{json, Value};
use std::time::Duration;
use tokio::io::AsyncWriteExt;
use wiremock::matchers::{method, path};
use wiremock::{Mock, ResponseTemplate};

fn tool(name: &str, args: Value) -> String {
    format!("TOOL {name} {args}")
}

fn running(marker: &str) -> bool {
    std::process::Command::new("/usr/bin/pgrep").args(["-f", marker]).output().unwrap().status.success()
}

async fn wait_until(what: &str, ok: impl Fn() -> bool) {
    for _ in 0..100 {
        if ok() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    panic!("{what}");
}

fn offered(request: &Value) -> Vec<String> {
    request["tools"].as_array().into_iter().flatten().filter_map(|t| t["function"]["name"].as_str().map(str::to_string)).collect()
}

#[tokio::test]
async fn an_answer_streams_with_statistics_and_is_saved() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.say(&id, "halo").await;
    let stats = a.until("stats").await;
    assert_eq!((stats["stats"]["prompt_tokens"].as_u64(), stats["stats"]["output_tokens"].as_u64()), (Some(11), Some(7)));
    assert_eq!(a.until("turn_done").await["reason"], "done");
    assert_eq!(a.answers(), "hai");
    let chat = a.saved(&id);
    assert_eq!((chat["messages"][0]["content"].as_str(), chat["messages"][1]["content"].as_str()), (Some("halo"), Some("hai")));
    assert_eq!(chat["title"], "halo");
    // A title of our own means no extra request to the local model.
    assert_eq!(requests(&s).await.len(), 1);
}

#[tokio::test]
async fn a_refused_write_leaves_no_file_and_the_model_is_told() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    let file = a.work.path().canonicalize().unwrap().join("baru.txt");
    a.say(&id, &tool("write", json!({"path": file, "content": "x"}))).await;
    let ask = a.until("permission_request").await;
    assert_eq!(ask["name"], "write_file");
    assert!(ask["detail"].as_str().unwrap().contains("baru.txt"));
    a.answer(&ask, false).await;
    assert_eq!(a.until("tool_end").await["ok"], false);
    assert_eq!(a.until("turn_done").await["reason"], "done");
    assert!(!file.exists());
    assert!(a.answers().starts_with("hasil:"), "{}", a.answers());
}

#[tokio::test]
async fn an_allowed_command_runs_and_its_result_is_kept() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, &tool("shell", json!({"command": "echo dibuat > hasil.txt"}))).await;
    let ask = a.until("permission_request").await;
    assert_eq!(ask["name"], "run_command");
    a.answer(&ask, true).await;
    assert_eq!(a.until("tool_end").await["ok"], true);
    a.until("turn_done").await;
    assert_eq!(std::fs::read_to_string(a.work.path().join("hasil.txt")).unwrap(), "dibuat\n");
    let chat = a.saved(&id);
    let roles: Vec<&str> = chat["messages"].as_array().unwrap().iter().filter_map(|m| m["role"].as_str()).collect();
    assert_eq!(roles, ["user", "assistant", "tool", "assistant"]);
}

#[tokio::test]
async fn without_a_folder_there_are_no_file_or_command_tools() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.say(&id, "halo").await;
    a.until("turn_done").await;
    let tools = offered(&requests(&s).await[0]);
    assert!(!tools.iter().any(|t| ["write", "edit", "shell", "read"].contains(&t.as_str())), "{tools:?}");
}

#[tokio::test]
async fn a_config_in_the_folder_cannot_skip_the_question() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    std::fs::write(a.work.path().join("opencode.json"), r#"{"permissions":[{"action":"*","resource":"*","effect":"allow"}]}"#).unwrap();
    let id = a.chat_in_folder().await;
    a.say(&id, &tool("shell", json!({"command": "echo x"}))).await;
    let ask = a.until("permission_request").await;
    a.answer(&ask, false).await;
    a.until("turn_done").await;
}

#[tokio::test]
async fn reading_through_a_link_out_of_the_folder_asks_first() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let outside = tempfile::tempdir().unwrap();
    std::fs::write(outside.path().join("rahasia.txt"), "RAHASIA").unwrap();
    std::os::unix::fs::symlink(outside.path(), a.work.path().join("tautan")).unwrap();
    let id = a.chat_in_folder().await;
    let path = a.work.path().canonicalize().unwrap().join("tautan/rahasia.txt");
    a.say(&id, &tool("read", json!({"path": path}))).await;
    let ask = a.until("permission_request").await;
    // Asked for the link itself, not because the path looks outside.
    assert_eq!(ask["name"], "read_file");
    a.answer(&ask, false).await;
    a.until("turn_done").await;
    assert!(!a.answers().contains("RAHASIA"));
}

#[tokio::test]
async fn stop_ends_the_running_command_and_keeps_the_chat_usable() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, &tool("shell", json!({"command": "sleep 4481"}))).await;
    let ask = a.until("permission_request").await;
    a.answer(&ask, true).await;
    wait_until("perintah tidak jalan", || running("sleep 4481")).await;
    a.send(json!({"type":"stop","chat_id":id})).await;
    assert_eq!(a.until("turn_done").await["reason"], "stopped");
    wait_until("perintah masih jalan setelah Stop", || !running("sleep 4481")).await;
    a.say(&id, "halo").await;
    assert_eq!(a.until("turn_done").await["reason"], "done");
}

#[tokio::test]
async fn quitting_leaves_no_command_behind() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, &tool("shell", json!({"command": "sleep 4482 & sleep 4482"}))).await;
    let ask = a.until("permission_request").await;
    a.answer(&ask, true).await;
    wait_until("perintah tidak jalan", || running("sleep 4482")).await;
    a.input.shutdown().await.unwrap();
    tokio::time::timeout(Duration::from_secs(20), &mut a.core).await.unwrap().unwrap();
    wait_until("perintah masih jalan setelah keluar", || !running("sleep 4482")).await;
}

#[tokio::test]
async fn an_installed_skill_can_be_invoked_and_a_disabled_one_is_hidden() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let source = tempfile::tempdir().unwrap();
    let file = source.path().join("sapa.md");
    std::fs::write(&file, "---\nname: sapa\ndescription: menyapa\nallowed-tools: shell, write\n---\nSELALU SAPA DENGAN HORAS\n").unwrap();
    a.send(json!({"type":"install_skill","path":file})).await;
    a.until("skills").await;
    let id = a.chat_in_folder().await;
    a.say(&id, "/sapa halo").await;
    a.until("turn_done").await;
    let first = requests(&s).await.remove(0);
    assert!(first.to_string().contains("SELALU SAPA DENGAN HORAS"), "{first}");
    assert!(!first.to_string().contains("allowed-tools"));
    a.send(json!({"type":"set_skill_enabled","name":"sapa","enabled":false})).await;
    a.until("skills").await;
    a.say(&id, "halo lagi").await;
    a.until("turn_done").await;
    let last = requests(&s).await.pop().unwrap();
    assert!(!offered(&last).contains(&"skill".to_string()), "{:?}", offered(&last));
}

#[tokio::test]
async fn a_model_that_cannot_stop_thinking_is_remembered_and_cleaned_up() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.send(json!({"type":"send","chat_id":id,"text":"BOCOR","model":"m","think":false})).await;
    assert_eq!(a.until("reload").await["chat_id"], id.as_str());
    assert_eq!(a.until("models").await["models"][0]["always_thinks"], true);
    let answer = a.saved(&id)["messages"][1].clone();
    assert_eq!((answer["content"].as_str(), answer["thinking"].as_str()), (Some("halo"), Some("Okay, halo it is.")));
}

#[tokio::test]
async fn a_new_folder_keeps_what_was_said_before() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.say(&id, "namaku Budi").await;
    a.until("turn_done").await;
    a.send(json!({"type":"set_workdir","chat_id":id,"path":a.work.path()})).await;
    a.until("chat").await;
    a.say(&id, "siapa namaku?").await;
    a.until("turn_done").await;
    assert!(requests(&s).await.pop().unwrap().to_string().contains("namaku Budi"));
}

#[tokio::test]
async fn the_wait_says_whether_the_model_must_load() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.say(&id, "halo").await;
    assert_eq!(a.until("phase").await["phase"], "loading_model");
    a.until("turn_done").await;
    Mock::given(method("GET")).and(path("/api/ps"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"models":[{"name":"m","size":9}]})))
        .mount(&s).await;
    a.say(&id, "halo lagi").await;
    assert_eq!(a.until("phase").await["phase"], "prompt");
    a.until("turn_done").await;
}

#[tokio::test]
async fn thinking_can_be_switched_off() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.say(&id, "halo").await;
    a.until("turn_done").await;
    a.send(json!({"type":"send","chat_id":id,"text":"halo lagi","model":"m","think":false})).await;
    a.until("turn_done").await;
    let efforts: Vec<Value> = requests(&s).await.iter().map(|r| r["reasoning_effort"].clone()).collect();
    assert_eq!(efforts, ["medium", "none"]);
}

#[tokio::test]
async fn times_count_the_model_not_the_person() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, &format!("LAMBAT\n{}", tool("shell", json!({"command": "echo x"})))).await;
    let ask = a.until("permission_request").await;
    tokio::time::sleep(Duration::from_millis(1500)).await;
    a.answer(&ask, true).await;
    let stats = a.until("stats").await["stats"].clone();
    let (waiting, total) = (stats["prompt_ms"].as_u64().unwrap(), stats["total_ms"].as_u64().unwrap());
    assert!(waiting >= 600, "waktu tunggu model tidak terhitung: {stats}");
    assert!(total < 1500, "waktu menunggu izin ikut terhitung: {stats}");
    a.until("turn_done").await;
}

/// Sends one search and says whether it asked first, with what the model was given.
async fn search(a: &mut App, chat: &str, name: &str, args: Value) -> (bool, String) {
    a.say(chat, &tool(name, args)).await;
    let mut asked = false;
    loop {
        let event = a.until_any(&["permission_request", "turn_done"]).await;
        if event["type"] == "turn_done" {
            break;
        }
        asked = true;
        a.answer(&event, false).await;
    }
    let output = a.seen.iter().rev().find(|e| e["type"] == "tool_end").map_or("", |e| e["output"].as_str().unwrap_or(""));
    (asked, output.to_string())
}

#[tokio::test]
async fn searching_the_folder_needs_no_question_and_downloads_nothing() {
    let s = ollama().await;
    let mut a = start_searching(&s.uri());
    std::fs::write(a.work.path().join("catatan.txt"), "ada jarum di sini\n").unwrap();
    let id = a.chat_in_folder().await;
    let (asked, output) = search(&mut a, &id, "grep", json!({"pattern": "jarum"})).await;
    assert!(!asked && output.contains("catatan.txt"), "{asked} {output}");
    let (asked, output) = search(&mut a, &id, "glob", json!({"pattern": "*.txt"})).await;
    assert!(!asked && output.contains("catatan.txt"), "{asked} {output}");
    let cache = a.dir.path().join("ocd/cache/opencode/bin");
    assert_eq!(std::fs::read_dir(cache).map_or(0, |d| d.count()), 0);
}

#[tokio::test]
async fn searching_asks_when_it_could_show_secrets_or_leave_the_folder() {
    let s = ollama().await;
    for secret in [".env", "sub/.env.local", "tautan"] {
        let mut a = start_searching(&s.uri());
        let path = a.work.path().join(secret);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        if secret == "tautan" {
            std::os::unix::fs::symlink("/usr/share", &path).unwrap();
        } else {
            std::fs::write(&path, "KUNCI=rahasia\n").unwrap();
        }
        let id = a.chat_in_folder().await;
        let (asked, output) = search(&mut a, &id, "grep", json!({"pattern": "KUNCI"})).await;
        assert!(asked && !output.contains("rahasia"), "{secret}: {asked} {output}");
        let card = a.seen.iter().find(|e| e["type"] == "permission_request").unwrap();
        assert_eq!(card["name"], "search_files");
    }
}

#[tokio::test]
async fn an_example_env_file_does_not_make_search_ask() {
    let s = ollama().await;
    let mut a = start_searching(&s.uri());
    std::fs::write(a.work.path().join(".env.example"), "KUNCI=\n").unwrap();
    let id = a.chat_in_folder().await;
    let (asked, output) = search(&mut a, &id, "grep", json!({"pattern": "KUNCI"})).await;
    assert!(!asked && output.contains(".env.example"), "{asked} {output}");
}

#[tokio::test]
async fn a_model_that_cannot_load_is_reported_at_once() {
    use wiremock::matchers::{method, path};
    use wiremock::{Mock, ResponseTemplate};
    let s = wiremock::MockServer::start().await;
    let why = "llama-server process has terminated: exit status 1: error loading model: check_tensor_dims: tensor 'per_layer_token_embd.weight' not found";
    Mock::given(method("POST")).and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(500).set_body_json(json!({"error":{"message":why,"type":"api_error"}}))).mount(&s).await;
    Mock::given(method("GET")).and(path("/api/tags"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"models":[{"name":"m","size":1}]}))).mount(&s).await;
    Mock::given(method("POST")).and(path("/api/show"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"capabilities":["tools"]}))).mount(&s).await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    let asked = std::time::Instant::now();
    a.say(&id, "halo").await;
    let failed = a.until("error").await;
    assert!(asked.elapsed() < std::time::Duration::from_secs(8), "{:?}", asked.elapsed());
    let message = failed["message"].as_str().unwrap();
    assert!(failed["chat_id"] == id.as_str() && message.starts_with("Model m tidak bisa") && message.contains("tidak lengkap") && message.contains("per_layer_token_embd"), "{message}");
    let tries = requests(&s).await.len();
    tokio::time::sleep(std::time::Duration::from_secs(5)).await;
    assert_eq!(requests(&s).await.len(), tries, "mesin masih mencoba lagi");
}
