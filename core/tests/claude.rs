use serde_json::{json, Value};
use std::os::unix::fs::PermissionsExt;
use thinku_core::agent::Ctx;
use thinku_core::claude::{run_claude, Claude};
use thinku_core::ollama::Ollama;
use thinku_core::protocol::{Event, ModelInfo};
use thinku_core::skills::Skills;
use thinku_core::store::{Chat, Message, Store};
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver};

/// Speaks the CLI's stream-json protocol: thinks, asks to run one command, reports.
const FAKE: &str = r#"#!/usr/bin/python3
import json, sys, os
here = os.path.dirname(os.path.abspath(__file__))
json.dump({"args": sys.argv[1:], "env": dict(os.environ)}, open(here + "/seen.json", "w"))
def out(o): print(json.dumps(o), flush=True)
def block(b): out({"type":"assistant","message":{"id":"m1","content":[b]}})
json.loads(sys.stdin.readline())
out({"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hm"}}})
block({"type":"thinking","thinking":"hm"})
block({"type":"tool_use","id":"t1","name":"Bash","input":{"command":"touch x"}})
out({"type":"control_request","request_id":"c1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"touch x"}}})
answer = json.loads(sys.stdin.readline())["response"]["response"]
json.dump(answer, open(here + "/answer.json", "w"))
out({"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"hasil","is_error":answer["behavior"]=="deny"}]}})
out({"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"beres"}}})
block({"type":"text","text":"beres"})
out({"type":"result","subtype":"success","is_error":False,"result":"beres","duration_ms":50,"duration_api_ms":40,"usage":{"input_tokens":30,"cache_read_input_tokens":5,"output_tokens":7}})
"#;

struct Env {
    dir: tempfile::TempDir,
    ctx: Ctx,
    events: UnboundedReceiver<Event>,
    chat: Chat,
    claude: Claude,
}

fn env(workdir: bool) -> Env {
    let dir = tempfile::tempdir().unwrap();
    let bin = dir.path().join("claude");
    std::fs::write(&bin, FAKE).unwrap();
    std::fs::set_permissions(&bin, std::fs::Permissions::from_mode(0o755)).unwrap();
    let store = Store::new(dir.path());
    let mut chat = store.create().unwrap();
    if workdir {
        chat.workdir = Some(dir.path().display().to_string());
    }
    chat.messages.push(Message::user("tolong"));
    let (tx, events) = unbounded_channel();
    let ctx = Ctx::new(Ollama::new("http://127.0.0.1:1"), Skills::new(&dir.path().join("skills")), store, tx);
    let claude = Claude { bin, home: dir.path().join("claude-home"), base_url: "http://127.0.0.1:1".into() };
    Env { dir, ctx, events, chat, claude }
}

fn model() -> ModelInfo {
    ModelInfo { name: "m".into(), size_bytes: 1, supports_tools: true, supports_thinking: true, always_thinks: false, num_ctx: 4096 }
}

fn read(e: &Env, name: &str) -> Value {
    serde_json::from_slice(&std::fs::read(e.dir.path().join(name)).unwrap()).unwrap()
}

async fn answered(allow: bool) -> (Env, Vec<Value>) {
    let mut e = env(true);
    let (ctx, claude, mut chat) = (e.ctx.clone(), e.claude.clone(), e.chat.clone());
    let turn = tokio::spawn(async move {
        run_claude(&ctx, &claude, &mut chat, &model()).await;
        chat
    });
    let mut seen = vec![];
    loop {
        let event = e.events.recv().await.unwrap();
        if let Event::PermissionRequest { request_id, .. } = &event {
            e.ctx.reply(request_id, allow);
        }
        let v = serde_json::to_value(event).unwrap();
        let done = v["type"] == "turn_done" || v["type"] == "error";
        seen.push(v);
        if done {
            break;
        }
    }
    e.chat = turn.await.unwrap();
    (e, seen)
}

fn of<'a>(events: &'a [Value], kind: &str) -> &'a Value {
    events.iter().find(|e| e["type"] == kind).unwrap_or_else(|| panic!("no {kind} in {events:?}"))
}

#[tokio::test]
async fn permission_goes_to_the_app_and_the_turn_is_saved() {
    let (e, events) = answered(true).await;
    let card = of(&events, "permission_request");
    assert_eq!((card["name"].as_str(), card["detail"].as_str()), (Some("run_command"), Some("touch x")));
    assert_eq!(read(&e, "answer.json"), json!({"behavior":"allow","updatedInput":{"command":"touch x"}}));
    assert_eq!(of(&events, "tool_end")["output"], "hasil");
    assert_eq!(of(&events, "stats")["stats"]["prompt_tokens"], 35);
    let roles: Vec<&str> = e.chat.messages.iter().map(|m| m.role.as_str()).collect();
    assert_eq!(roles, ["user", "assistant", "tool", "assistant"]);
    assert_eq!(e.chat.messages[1].tool_calls[0].function.name, "run_command");
    assert_eq!(e.chat.messages[3].content, "beres");
    assert_eq!(e.ctx.store.load(&e.chat.id).unwrap().claude_session, e.chat.claude_session);
}

#[tokio::test]
async fn denial_is_passed_on() {
    let (e, events) = answered(false).await;
    assert_eq!(read(&e, "answer.json")["behavior"], "deny");
    assert_eq!(of(&events, "tool_end")["ok"], false);
}

#[tokio::test]
async fn runs_isolated_and_never_bypasses_permissions() {
    let (e, _) = answered(true).await;
    let seen = read(&e, "seen.json");
    let args: Vec<&str> = seen["args"].as_array().unwrap().iter().map(|a| a.as_str().unwrap()).collect();
    let after = |flag: &str| args[args.iter().position(|a| *a == flag).unwrap() + 1];
    assert_eq!(after("--permission-prompt-tool"), "stdio");
    assert_eq!(after("--permission-mode"), "default");
    assert_eq!(after("--setting-sources"), "user");
    assert!(after("--tools").contains("Bash"));
    assert!(!args.iter().any(|a| a.contains("dangerously") || a.contains("bypass")));
    assert!(seen["env"]["CLAUDE_CONFIG_DIR"].as_str().unwrap().ends_with("claude-home"));
    assert_eq!(seen["env"]["ANTHROPIC_BASE_URL"], "http://127.0.0.1:1");
    let settings: Value = serde_json::from_slice(&std::fs::read(e.claude.home.join("settings.json")).unwrap()).unwrap();
    assert_eq!(settings["permissions"]["ask"], json!(["Bash"]));
}

#[tokio::test]
async fn second_turn_resumes_and_no_folder_means_no_file_tools() {
    let (mut e, _) = answered(true).await;
    let session = e.chat.claude_session.clone().unwrap();
    e.chat.workdir = None;
    e.chat.messages.push(Message::user("lagi"));
    let ctx = e.ctx.clone();
    let claude = e.claude.clone();
    let mut chat = e.chat.clone();
    let turn = tokio::spawn(async move { run_claude(&ctx, &claude, &mut chat, &model()).await });
    while !matches!(e.events.recv().await.unwrap(), Event::PermissionRequest { .. }) {}
    let seen = read(&e, "seen.json");
    let args: Vec<&str> = seen["args"].as_array().unwrap().iter().map(|a| a.as_str().unwrap()).collect();
    assert_eq!(args[args.iter().position(|a| *a == "--resume").unwrap() + 1], session);
    assert_eq!(args[args.iter().position(|a| *a == "--tools").unwrap() + 1], "");
    e.ctx.cancel.cancel();
    turn.await.unwrap();
    let last = e.ctx.store.load(&e.chat.id).unwrap().messages.pop().unwrap();
    assert_eq!((last.role.as_str(), last.content.as_str()), ("tool", "Dihentikan."));
}
