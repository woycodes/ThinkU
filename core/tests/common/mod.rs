//! A stand-in Ollama for the real ocd: `TOOL name {json}` in a message becomes that tool call.
#![allow(dead_code)]
use serde_json::{json, Value};
use std::path::PathBuf;
use std::time::Duration;
use thinku_core::server::{run, Config};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, DuplexStream, Lines, ReadHalf, WriteHalf};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

/// The engine built from source on the SSD.
pub fn ocd_bin() -> PathBuf {
    let bin = std::env::var_os("THINKU_OCD_BIN").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../toolchains/ocd-src/target/release/ocd"));
    assert!(bin.is_file(), "ocd belum dibangun: {}", bin.display());
    bin
}

fn text_of(message: &Value) -> String {
    match &message["content"] {
        Value::String(s) => s.clone(),
        parts => parts.as_array().into_iter().flatten().filter_map(|p| p["text"].as_str()).collect::<Vec<_>>().join(" "),
    }
}

struct Model;

impl Respond for Model {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        let body: Value = request.body_json().unwrap();
        let messages = body["messages"].as_array().unwrap();
        let user = messages.iter().rposition(|m| m["role"] == "user").unwrap();
        let prompt = text_of(&messages[user]);
        let result = messages[user..].iter().find(|m| m["role"] == "tool");
        // A subagent's report quotes its own answer, which must not run again.
        let ask = prompt.lines().find_map(|l| l.strip_prefix("TOOL ")).filter(|_| !prompt.contains("<background-result"));
        let (delta, finish) = match (ask, result) {
            (Some(ask), None) if body["tools"].as_array().is_some_and(|t| !t.is_empty()) => {
                let (name, args) = ask.split_once(' ').unwrap();
                (json!({"tool_calls":[{"index":0,"id":format!("call_{}", messages.len()),"type":"function","function":{"name":name,"arguments":args}}]}), "tool_calls")
            }
            (_, Some(result)) => (json!({"content": format!("hasil: {}", text_of(result))}), "stop"),
            _ if prompt.contains("BOCOR") => (json!({"content":"Okay, halo it is.\n</think>\n\nhalo"}), "stop"),
            _ => (json!({"content":"hai"}), "stop"),
        };
        let chunk = |v: Value| format!("data: {v}\n\n");
        let base = |choice: Value| json!({"id":"c","object":"chat.completion.chunk","created":1,"model":"m","choices":[choice]});
        let mut last = base(json!({"index":0,"delta":{},"finish_reason":finish}));
        last["usage"] = json!({"prompt_tokens":11,"completion_tokens":7,"total_tokens":18});
        let stream = chunk(base(json!({"index":0,"delta":delta}))) + &chunk(last) + "data: [DONE]\n\n";
        let reply = ResponseTemplate::new(200).set_body_raw(stream, "text/event-stream");
        if prompt.contains("LAMBAT") { reply.set_delay(Duration::from_millis(700)) } else { reply }
    }
}

pub async fn ollama() -> MockServer {
    let s = MockServer::start().await;
    Mock::given(method("POST")).and(path("/v1/chat/completions")).respond_with(Model).mount(&s).await;
    Mock::given(method("POST")).and(path("/api/show"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"capabilities":["tools","thinking","vision"]}))).mount(&s).await;
    Mock::given(method("GET")).and(path("/api/tags"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"models":[{"name":"m","size":1}]}))).mount(&s).await;
    s
}

/// What the engine sent to the model, oldest first.
pub async fn requests(s: &MockServer) -> Vec<Value> {
    s.received_requests().await.unwrap().iter().filter(|r| r.url.path() == "/v1/chat/completions").map(|r| r.body_json().unwrap()).collect()
}

pub struct App {
    pub dir: tempfile::TempDir,
    pub work: tempfile::TempDir,
    pub input: WriteHalf<DuplexStream>,
    pub output: Lines<BufReader<ReadHalf<DuplexStream>>>,
    pub core: tokio::task::JoinHandle<()>,
    /// Every event read so far.
    pub seen: Vec<Value>,
}

pub fn rg_bin() -> PathBuf {
    let bin = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../toolchains/rg/bin/rg");
    assert!(bin.is_file(), "ripgrep belum dibangun: {}", bin.display());
    bin
}

pub fn start(url: &str) -> App {
    launch(url, None, None)
}

/// With `url` in place of Hugging Face, and no Ollama.
pub fn start_with_hub(url: &str) -> App {
    launch("http://127.0.0.1:1", None, Some(url.into()))
}

/// With the search tools the app has when ripgrep is bundled.
pub fn start_searching(url: &str) -> App {
    launch(url, Some(rg_bin()), None)
}

fn launch(url: &str, rg_bin: Option<PathBuf>, hub_url: Option<String>) -> App {
    let dir = tempfile::tempdir().unwrap();
    let (mine, theirs) = tokio::io::duplex(1 << 20);
    let (read, write) = tokio::io::split(theirs);
    let cfg = Config { data_dir: dir.path().to_path_buf(), ollama_url: Some(url.into()), ocd_bin: Some(ocd_bin()), rg_bin, hub_url, ..Default::default() };
    let core = tokio::spawn(run(BufReader::new(read), write, cfg));
    let (read, input) = tokio::io::split(mine);
    App { dir, work: tempfile::tempdir().unwrap(), input, output: BufReader::new(read).lines(), core, seen: vec![] }
}

impl App {
    pub async fn send(&mut self, v: Value) {
        self.input.write_all(format!("{v}\n").as_bytes()).await.unwrap();
    }
    pub async fn until(&mut self, kind: &str) -> Value {
        loop {
            let line = tokio::time::timeout(Duration::from_secs(30), self.output.next_line()).await
                .unwrap_or_else(|_| panic!("tidak ada \"{kind}\": {:?}", self.seen)).unwrap().unwrap();
            let v: Value = serde_json::from_str(&line).unwrap();
            self.seen.push(v.clone());
            if v["type"] == kind {
                return v;
            }
        }
    }
    pub async fn until_any(&mut self, kinds: &[&str]) -> Value {
        loop {
            let line = tokio::time::timeout(Duration::from_secs(30), self.output.next_line()).await
                .unwrap_or_else(|_| panic!("tidak ada {kinds:?}: {:?}", self.seen)).unwrap().unwrap();
            let v: Value = serde_json::from_str(&line).unwrap();
            self.seen.push(v.clone());
            if kinds.iter().any(|k| v["type"] == *k) {
                return v;
            }
        }
    }
    pub async fn new_chat(&mut self) -> String {
        self.send(json!({"type":"new_chat"})).await;
        self.until("chat").await["chat"]["id"].as_str().unwrap().to_string()
    }
    /// A chat working in `self.work`.
    pub async fn chat_in_folder(&mut self) -> String {
        let id = self.new_chat().await;
        self.send(json!({"type":"set_workdir","chat_id":id,"path":self.work.path()})).await;
        self.until("chat").await;
        id
    }
    pub async fn say(&mut self, chat: &str, text: &str) {
        self.send(json!({"type":"send","chat_id":chat,"text":text,"model":"m","think":true})).await;
    }
    pub async fn answer(&mut self, request: &Value, allow: bool) {
        self.send(json!({"type":"permission_reply","request_id":request["request_id"],"allow":allow})).await;
    }
    pub fn answers(&self) -> String {
        self.seen.iter().filter(|e| e["type"] == "delta" && e["kind"] == "text").filter_map(|e| e["text"].as_str()).collect()
    }
    pub fn saved(&self, chat: &str) -> Value {
        serde_json::from_slice(&std::fs::read(self.dir.path().join(format!("chats/{chat}.json"))).unwrap()).unwrap()
    }
}
