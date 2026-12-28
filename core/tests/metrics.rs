mod common;
use common::*;
use serde_json::{json, Value};
use thinku_core::agent::{run_turn, Ctx};
use thinku_core::ollama::Ollama;
use thinku_core::protocol::{Command, ModelInfo};
use thinku_core::skills::Skills;
use thinku_core::store::{Message, Store};
use tokio::sync::mpsc::unbounded_channel;
use wiremock::matchers::{method, path};
use wiremock::{Mock, ResponseTemplate};

fn final_with_stats() -> ResponseTemplate {
    let lines = [
        json!({"message":{"role":"assistant","thinking":"hm","content":""},"done":false}),
        json!({"message":{"role":"assistant","content":"ok"},"done":true,"prompt_eval_count":100,"eval_count":20,
               "load_duration":5_000_000u64,"prompt_eval_duration":7_000_000u64,"eval_duration":1_000_000_000u64,"total_duration":2_000_000_000u64}),
    ];
    ResponseTemplate::new(200).set_body_string(lines.map(|l| l.to_string()).join("\n"))
}

async fn turn(loaded: bool, think: bool) -> (Vec<Value>, thinku_core::store::Chat, Value) {
    let s = ollama(vec![final_with_stats()]).await;
    let models = if loaded { json!([{"name":"m","size":9,"size_vram":8,"context_length":4096}]) } else { json!([]) };
    Mock::given(method("GET")).and(path("/api/ps"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "models": models })))
        .mount(&s).await;
    let dir = tempfile::tempdir().unwrap();
    let store = Store::new(dir.path());
    let mut chat = store.create().unwrap();
    chat.messages.push(Message::user("hai"));
    let (tx, mut rx) = unbounded_channel();
    let mut ctx = Ctx::new(Ollama::new(&s.uri()), Skills::new(dir.path()), store.clone(), tx);
    ctx.think = think;
    let model = ModelInfo { name: "m".into(), size_bytes: 1, supports_tools: true, supports_thinking: true, always_thinks: false, num_ctx: 4096 };
    run_turn(&ctx, &mut chat, &model).await;
    let events = std::iter::from_fn(|| rx.try_recv().ok()).map(|e| serde_json::to_value(e).unwrap()).collect();
    let request = requests(&s).await.remove(0);
    (events, store.load(&chat.id).unwrap(), request)
}

fn of<'a>(events: &'a [Value], kind: &str) -> Vec<&'a Value> {
    events.iter().filter(|e| e["type"] == kind).collect()
}

#[tokio::test]
async fn stats_are_reported_and_saved() {
    let (events, chat, _) = turn(true, true).await;
    let stats = &of(&events, "stats")[0]["stats"];
    assert_eq!((stats["prompt_tokens"].as_u64(), stats["output_tokens"].as_u64()), (Some(100), Some(20)));
    assert_eq!((stats["eval_ms"].as_u64(), stats["total_ms"].as_u64(), stats["num_ctx"].as_u64()), (Some(1000), Some(2000), Some(4096)));
    let saved = chat.messages[1].stats.as_ref().unwrap();
    assert_eq!(saved.output_tokens, 20);
    assert!(chat.messages[1].thinking_ms.is_some());
}

#[tokio::test]
async fn phase_says_whether_the_model_must_load() {
    assert_eq!(of(&turn(true, true).await.0, "phase")[0]["phase"], "prompt");
    assert_eq!(of(&turn(false, true).await.0, "phase")[0]["phase"], "loading_model");
}

#[tokio::test]
async fn think_can_be_switched_off() {
    assert_eq!(turn(true, true).await.2["think"], true);
    assert_eq!(turn(true, false).await.2["think"], false);
}

#[tokio::test]
async fn stats_and_thinking_time_are_not_sent_back_to_the_model() {
    let (_, chat, _) = turn(true, true).await;
    let sent = serde_json::to_value(chat.messages[1].for_model()).unwrap();
    assert!(sent.get("stats").is_none() && sent.get("thinking_ms").is_none());
}

#[test]
fn send_takes_think_and_engine_with_defaults() {
    let c: Command = serde_json::from_str(r#"{"type":"send","chat_id":"a","text":"h","model":"m"}"#).unwrap();
    assert!(matches!(c, Command::Send { think: true, engine, .. } if engine == "thinku"));
}
