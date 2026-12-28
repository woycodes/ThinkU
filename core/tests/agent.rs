mod common;
use common::*;
use serde_json::{json, Value};
use std::path::Path;
use std::time::Duration;
use thinku_core::agent::{run_turn, Ctx};
use thinku_core::ollama::Ollama;
use thinku_core::protocol::{Event, ModelInfo};
use thinku_core::skills::Skills;
use thinku_core::store::{Chat, Message, Store};
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver};

struct Env {
    dir: tempfile::TempDir,
    ctx: Ctx,
    events: UnboundedReceiver<Event>,
    chat: Chat,
}

fn model() -> ModelInfo {
    ModelInfo { name: "m".into(), size_bytes: 1, supports_tools: true, supports_thinking: false, always_thinks: false, num_ctx: 4096 }
}

fn env(url: &str, workdir: bool) -> Env {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::new(dir.path());
    let mut chat = store.create().unwrap();
    if workdir {
        std::fs::create_dir(dir.path().join("w")).unwrap();
        chat.workdir = Some(dir.path().join("w").display().to_string());
    }
    chat.messages.push(Message::user("tolong"));
    let (tx, events) = unbounded_channel();
    let ctx = Ctx::new(Ollama::new(url), Skills::new(&dir.path().join("skills")), store, tx);
    Env { dir, ctx, events, chat }
}

fn drain(events: &mut UnboundedReceiver<Event>) -> Vec<Value> {
    std::iter::from_fn(|| events.try_recv().ok()).map(|e| serde_json::to_value(e).unwrap()).collect()
}

fn roles(chat: &Chat) -> Vec<&str> {
    chat.messages.iter().map(|m| m.role.as_str()).collect()
}

#[tokio::test]
async fn tool_call_runs_and_result_is_sent_back() {
    let s = ollama(vec![call("read_file", json!({"path":"a"})), text("selesai")]).await;
    let mut e = env(&s.uri(), true);
    std::fs::write(e.dir.path().join("w/a"), "ISI-A").unwrap();
    run_turn(&e.ctx, &mut e.chat, &model()).await;
    let reqs = requests(&s).await;
    assert_eq!(reqs[0]["messages"][0]["role"], "system");
    assert_eq!(reqs[0]["options"]["num_ctx"], 4096);
    assert_eq!(reqs[1]["messages"][3], json!({"role":"tool","content":"ISI-A","tool_name":"read_file"}));
    assert_eq!(roles(&e.chat), ["user", "assistant", "tool", "assistant"]);
    assert_eq!(e.ctx.store.load(&e.chat.id).unwrap().messages.len(), 4);
    assert_eq!(drain(&mut e.events).last().unwrap()["reason"], "done");
}

async fn answer_permission(e: &mut Env, allow: bool) {
    loop {
        if let Event::PermissionRequest { request_id, .. } = e.events.recv().await.unwrap() {
            e.ctx.reply(&request_id, allow);
            return;
        }
    }
}

#[tokio::test]
async fn denied_write_leaves_disk_untouched() {
    let s = ollama(vec![call("write_file", json!({"path":"new","content":"x"})), text("baik")]).await;
    let mut e = env(&s.uri(), true);
    let ctx = e.ctx.clone();
    let mut chat = e.chat.clone();
    let turn = tokio::spawn(async move { run_turn(&ctx, &mut chat, &model()).await; chat });
    answer_permission(&mut e, false).await;
    let chat = turn.await.unwrap();
    assert!(!e.dir.path().join("w/new").exists());
    assert!(chat.messages[2].content.starts_with("Pengguna menolak."));
    assert!(chat.messages[2].content.contains("Jangan"), "model is not told to stop trying");
}

#[tokio::test]
async fn step_limit_stops_at_25() {
    let s = ollama(vec![call("list_dir", json!({"path":"."}))]).await;
    let mut e = env(&s.uri(), true);
    run_turn(&e.ctx, &mut e.chat, &model()).await;
    assert_eq!(requests(&s).await.len(), 25);
    assert_eq!(drain(&mut e.events).last().unwrap()["reason"], "step_limit");
}

#[tokio::test]
async fn stop_while_waiting_permission_answers_all_calls() {
    let two = wiremock::ResponseTemplate::new(200).set_body_string(format!("{}\n", json!({"message":{"role":"assistant","content":"","tool_calls":[
        {"function":{"name":"run_command","arguments":{"command":"touch x"}}},
        {"function":{"name":"run_command","arguments":{"command":"touch y"}}}]},"done":true})));
    let s = ollama(vec![two]).await;
    let mut e = env(&s.uri(), true);
    let ctx = e.ctx.clone();
    let mut chat = e.chat.clone();
    let turn = tokio::spawn(async move { run_turn(&ctx, &mut chat, &model()).await; chat });
    while !matches!(e.events.recv().await.unwrap(), Event::PermissionRequest { .. }) {}
    e.ctx.cancel.cancel();
    let chat = turn.await.unwrap();
    assert_eq!(roles(&chat), ["user", "assistant", "tool", "tool"]);
    assert!(chat.messages[2..].iter().all(|m| m.content == "Dihentikan."));
    assert!(!e.dir.path().join("w/x").exists());
    assert_eq!(drain(&mut e.events).last().unwrap()["reason"], "stopped");
}

/// One content chunk, then silence: wiremock cannot stall mid-body.
async fn stalling_server() -> String {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", l.local_addr().unwrap());
    tokio::spawn(async move {
        let mut sock = loop {
            let (mut sock, _) = l.accept().await.unwrap();
            let mut head = [0; 65536];
            let n = sock.read(&mut head).await.unwrap();
            if !head[..n].starts_with(b"GET /api/ps") {
                break sock;
            }
            let _ = sock.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await;
        };
        let line = "{\"message\":{\"content\":\"sebagian\"},\"done\":false}\n";
        let head = format!("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n{:x}\r\n{line}\r\n", line.len());
        sock.write_all(head.as_bytes()).await.unwrap();
        tokio::time::sleep(Duration::from_secs(60)).await;
    });
    url
}

#[tokio::test]
async fn stop_mid_stream_keeps_partial_text() {
    let mut e = env(&stalling_server().await, false);
    let ctx = e.ctx.clone();
    let mut chat = e.chat.clone();
    let turn = tokio::spawn(async move { run_turn(&ctx, &mut chat, &model()).await; chat });
    while !matches!(e.events.recv().await.unwrap(), Event::Delta { .. }) {}
    e.ctx.cancel.cancel();
    let mut chat = turn.await.unwrap();
    assert_eq!(chat.messages[1].content, "sebagian");

    let s = ollama(vec![text("lanjut")]).await;
    let (tx, _rx) = unbounded_channel();
    let ctx = Ctx::new(Ollama::new(&s.uri()), Skills::new(Path::new("/nonexistent")), e.ctx.store.clone(), tx);
    chat.messages.push(Message::user("lagi"));
    run_turn(&ctx, &mut chat, &model()).await;
    assert_eq!(chat.messages.last().unwrap().content, "lanjut");
}

#[tokio::test]
async fn slash_skill_injects_body() {
    let s = ollama(vec![text("ok")]).await;
    let mut e = env(&s.uri(), false);
    let md = e.dir.path().join("s.md");
    std::fs::write(&md, "---\nname: rapi\ndescription: d\n---\nBADAN-SKILL").unwrap();
    e.ctx.skills.install(&md).unwrap();
    e.chat.messages[0].content = "/rapi file ini".into();
    run_turn(&e.ctx, &mut e.chat, &model()).await;
    assert!(requests(&s).await[0]["messages"][1]["content"].as_str().unwrap().contains("BADAN-SKILL"));
    assert_eq!(e.chat.messages[0].content, "/rapi file ini");
}

#[tokio::test]
async fn no_workdir_offers_no_file_tools() {
    let s = ollama(vec![call("write_file", json!({"path":"/tmp/zz-thinku","content":"x"})), text("ok")]).await;
    let mut e = env(&s.uri(), false);
    run_turn(&e.ctx, &mut e.chat, &model()).await;
    assert!(requests(&s).await[0].get("tools").is_none());
    assert!(e.chat.messages[2].content.contains("tidak tersedia"));
}

#[tokio::test]
async fn ollama_down_emits_error_event() {
    let mut e = env("http://127.0.0.1:1", false);
    run_turn(&e.ctx, &mut e.chat, &model()).await;
    let last = drain(&mut e.events).pop().unwrap();
    assert_eq!((last["type"].as_str(), last["code"].as_str()), (Some("error"), Some("ollama_down")));
}

#[tokio::test]
async fn large_tool_output_does_not_crowd_out_the_request() {
    let read = |p: &str| call("read_file", json!({ "path": p }));
    let s = ollama(vec![read("big"), read("big"), read("big"), read("big"), text("ok")]).await;
    let mut e = env(&s.uri(), true);
    std::fs::write(e.dir.path().join("w/big"), "abcdefgh\n".repeat(1500)).unwrap();
    e.chat.messages.insert(0, Message::new("assistant", "LAMA".repeat(5000)));
    e.chat.messages.insert(0, Message::user("permintaan lama"));
    run_turn(&e.ctx, &mut e.chat, &model()).await;
    let last = requests(&s).await.pop().unwrap();
    let sent = last["messages"].as_array().unwrap();
    let total: usize = sent.iter().map(|m| m["content"].as_str().unwrap_or("").len()).sum();
    assert!(total <= 4096 * 3, "{total}");
    assert!(sent.iter().any(|m| m["content"] == "tolong"), "latest user message lost");
    // The saved history stays complete.
    assert!(e.chat.messages.iter().any(|m| m.role == "tool" && m.content.len() > 10_000));
}
