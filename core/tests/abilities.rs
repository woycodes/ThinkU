//! Effort, attachments, MCP, subagents and web search, through the real engine.
mod common;
use common::*;
use serde_json::{json, Value};
use std::time::Duration;

fn tool(name: &str, args: Value) -> String {
    format!("TOOL {name} {args}")
}

fn running(marker: &str) -> bool {
    std::process::Command::new("/usr/bin/pgrep").args(["-f", marker]).output().unwrap().status.success()
}

const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

#[tokio::test]
async fn effort_reaches_the_model_as_a_level_and_an_instruction() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    let mut seen = vec![];
    for effort in ["low", "medium", "high", "extra", "max"] {
        a.send(json!({"type":"send","chat_id":id,"text":"halo","model":"m","effort":effort})).await;
        assert_eq!(a.until("turn_done").await["reason"], "done");
        let last = requests(&s).await.pop().unwrap();
        let guide = last["messages"].to_string();
        assert!(guide.contains(&format!("Tingkat usaha: {effort}")), "{effort}: {guide}");
        seen.push(last["reasoning_effort"].clone());
    }
    assert_eq!(seen, ["low", "medium", "high", "high", "max"]);
}

#[tokio::test]
async fn attachments_are_sent_kept_and_deleted_with_the_chat() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    let files = json!([
        {"name": "catatan.pdf", "mime": "text/plain", "data": "SVNJIERPS1VNRU4="},
        {"name": "foto.png", "mime": "image/png", "data": PNG},
    ]);
    a.send(json!({"type":"send","chat_id":id,"text":"baca","model":"m","files":files})).await;
    assert_eq!(a.until("turn_done").await["reason"], "done");
    let sent = requests(&s).await.pop().unwrap()["messages"].to_string();
    assert!(sent.contains("ISI DOKUMEN") && sent.contains("catatan.pdf") && sent.contains(PNG), "{sent}");
    let kept = a.saved(&id)["messages"][0]["attachments"].clone();
    assert_eq!((kept[0]["name"].as_str(), kept[1]["mime"].as_str()), (Some("catatan.pdf"), Some("image/png")));
    let folder = a.dir.path().join("attachments").join(&id);
    assert_eq!(std::fs::read_dir(&folder).unwrap().count(), 2);
    a.send(json!({"type":"delete_chat","chat_id":id})).await;
    while a.until("chats").await["chats"] != json!([]) {}
    assert!(!folder.exists());
}

#[tokio::test]
async fn an_attachment_of_another_kind_is_refused() {
    let mut a = start("http://127.0.0.1:1");
    let id = a.new_chat().await;
    let files = json!([{"name": "x.exe", "mime": "application/x-msdownload", "data": "AAAA"}]);
    a.send(json!({"type":"send","chat_id":id,"text":"baca","model":"m","files":files})).await;
    assert!(a.until("error").await["message"].as_str().unwrap().contains("x.exe"));
    assert_eq!(a.saved(&id)["messages"], json!([]));
}

fn fixture() -> String {
    format!("{}/tests/fixtures/mcp.py", env!("CARGO_MANIFEST_DIR"))
}

#[tokio::test]
async fn an_mcp_server_connects_and_its_tools_ask_first() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let text = json!({"mcpServers": {"uji": {"command": "/usr/bin/python3", "args": ["-I", fixture()], "env": {"TOKEN": "rahasia-mcp"}}}}).to_string();
    a.send(json!({"type":"add_mcp","text":text})).await;
    let server = loop {
        let list = a.until("mcp").await["servers"].clone();
        if list[0]["status"] != "checking" {
            break list[0].clone();
        }
    };
    assert_eq!((server["name"].as_str(), server["status"].as_str()), (Some("uji"), Some("connected")), "{server}");
    // The secret stays in the core.
    assert!(!format!("{:?}", a.seen).contains("rahasia-mcp"));

    let id = a.new_chat().await;
    a.say(&id, &tool("uji_gema", json!({"teks": "halo"}))).await;
    let ask = a.until("permission_request").await;
    assert_eq!(ask["name"], "mcp");
    assert!(ask["detail"].as_str().unwrap().contains("uji_gema") && ask["detail"].as_str().unwrap().contains("halo"));
    a.answer(&ask, true).await;
    a.until("turn_done").await;
    assert!(a.answers().contains("gema: halo"), "{}", a.answers());

    a.send(json!({"type":"set_mcp_enabled","name":"uji","enabled":false})).await;
    assert_eq!(a.until("mcp").await["servers"][0]["status"], "disabled");
    a.say(&id, "halo").await;
    a.until("turn_done").await;
    assert!(!requests(&s).await.pop().unwrap()["tools"].to_string().contains("uji_gema"));
    a.send(json!({"type":"delete_mcp","name":"uji"})).await;
    assert_eq!(a.until("mcp").await["servers"], json!([]));
}

#[tokio::test]
async fn mcp_secrets_do_not_reach_commands() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let text = json!({"mcpServers": {"uji": {"command": "/usr/bin/python3", "args": ["-I", fixture()], "env": {"TOKEN": "rahasia-mcp"}}}}).to_string();
    a.send(json!({"type":"add_mcp","text":text})).await;
    a.until("mcp").await;
    let id = a.chat_in_folder().await;
    a.say(&id, &tool("shell", json!({"command": "env"}))).await;
    let ask = a.until("permission_request").await;
    a.answer(&ask, true).await;
    a.until("turn_done").await;
    assert!(a.answers().contains("HOME=") && !a.answers().contains("rahasia-mcp"));
}

#[tokio::test]
async fn a_broken_mcp_entry_is_explained() {
    let mut a = start("http://127.0.0.1:1");
    for text in ["bukan json", r#"{"mcpServers":{"a b":{"command":"x"}}}"#, r#"{"mcpServers":{"x":{}}}"#] {
        a.send(json!({"type":"add_mcp","text":text})).await;
        a.until("error").await;
    }
}

fn helper(command: &str) -> String {
    tool("subagent", json!({"agent": "general", "description": "tugas kecil", "prompt": tool("shell", json!({"command": command}))}))
}

#[tokio::test]
async fn a_turn_lasts_until_its_subagent_reported_back() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, &helper("echo dari-anak")).await;
    let ask = a.until("permission_request").await;
    // What a subagent wants to do is asked just like the main agent's.
    assert_eq!((ask["name"].as_str(), ask["detail"].as_str()), (Some("run_command"), Some("echo dari-anak")));
    a.answer(&ask, true).await;
    let end = a.until("tool_end").await;
    assert!(end["output"].as_str().unwrap().contains("dari-anak"), "{end}");
    assert_eq!(a.until("turn_done").await["reason"], "done");
    let start = a.seen.iter().find(|e| e["type"] == "tool_start").unwrap().clone();
    assert_eq!((start["name"].as_str(), start["call_id"].as_str()), (Some("subagent"), end["call_id"].as_str()));
    assert!(a.seen.iter().any(|e| e["type"] == "tool_progress" && e["call_id"] == end["call_id"] && e["line"].as_str().unwrap().contains("echo dari-anak")));
    let chat = a.saved(&id);
    let result = chat["messages"].as_array().unwrap().iter().find(|m| m["tool_name"] == "subagent").unwrap();
    assert!(result["content"].as_str().unwrap().contains("dari-anak"), "{result}");
    // The main agent answered after the report.
    assert_eq!(chat["messages"].as_array().unwrap().last().unwrap()["role"], "assistant");
    a.say(&id, "halo").await;
    assert_eq!(a.until("turn_done").await["reason"], "done");
}

#[tokio::test]
async fn stop_also_stops_the_subagent() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, &helper("sleep 4483")).await;
    let ask = a.until("permission_request").await;
    a.answer(&ask, true).await;
    for _ in 0..100 {
        if running("sleep 4483") { break }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(running("sleep 4483"));
    a.send(json!({"type":"stop","chat_id":id})).await;
    assert_eq!(a.until("turn_done").await["reason"], "stopped");
    let asked = requests(&s).await.len();
    tokio::time::sleep(Duration::from_millis(1500)).await;
    assert!(!running("sleep 4483"));
    let extra = requests(&s).await.split_off(asked);
    assert!(extra.is_empty(), "agent utama jalan lagi setelah Stop: {extra:?}");
    a.say(&id, "halo").await;
    assert_eq!(a.until("turn_done").await["reason"], "done");
}

#[tokio::test]
async fn web_search_asks_and_shows_the_query() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.say(&id, &tool("websearch", json!({"query": "cuaca medan"}))).await;
    let ask = a.until("permission_request").await;
    assert_eq!((ask["name"].as_str(), ask["detail"].as_str()), (Some("web_search"), Some("cuaca medan")));
    a.answer(&ask, false).await;
    a.until("turn_done").await;
}

#[tokio::test]
async fn an_edit_keeps_its_patch() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    let file = a.work.path().canonicalize().unwrap().join("baru.txt");
    a.say(&id, &tool("write", json!({"path": file, "content": "horas\n"}))).await;
    let ask = a.until("permission_request").await;
    a.answer(&ask, true).await;
    assert!(a.until("tool_end").await["patch"].as_str().unwrap().contains("+horas"));
    a.until("turn_done").await;
    assert!(a.saved(&id)["messages"][2]["patch"].as_str().unwrap().contains("+horas"));
}

#[tokio::test]
async fn a_new_chat_can_start_in_a_folder_and_the_list_says_where() {
    let mut a = start("http://127.0.0.1:1");
    let path = a.work.path().display().to_string();
    a.send(json!({"type":"new_chat","workdir":path})).await;
    assert_eq!(a.until("chat").await["chat"]["workdir"], path.as_str());
    assert_eq!(a.until("chats").await["chats"][0]["workdir"], path.as_str());
}

#[tokio::test]
async fn a_subagents_leaked_thoughts_are_not_shown() {
    let s = ollama().await;
    let mut a = start(&s.uri());
    let id = a.chat_in_folder().await;
    a.say(&id, &tool("subagent", json!({"agent": "general", "description": "x", "prompt": "BOCOR"}))).await;
    assert_eq!(a.until("tool_end").await["output"], "halo");
    a.until("turn_done").await;
}
