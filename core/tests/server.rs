mod common;
use common::*;
use serde_json::{json, Value};
use std::time::Duration;
use thinku_core::server::{run, Config};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, DuplexStream, Lines, ReadHalf, WriteHalf};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

struct App {
    dir: tempfile::TempDir,
    input: WriteHalf<DuplexStream>,
    output: Lines<BufReader<ReadHalf<DuplexStream>>>,
    core: tokio::task::JoinHandle<()>,
}

fn start(url: &str) -> App {
    let dir = tempfile::tempdir().unwrap();
    let (mine, theirs) = tokio::io::duplex(1 << 16);
    let (read, write) = tokio::io::split(theirs);
    let cfg = Config { data_dir: dir.path().to_path_buf(), ollama_url: url.into() };
    let core = tokio::spawn(run(BufReader::new(read), write, cfg));
    let (read, input) = tokio::io::split(mine);
    App { dir, input, output: BufReader::new(read).lines(), core }
}

impl App {
    async fn send(&mut self, v: Value) {
        self.input.write_all(format!("{v}\n").as_bytes()).await.unwrap();
    }
    async fn until(&mut self, kind: &str) -> Value {
        loop {
            let line = tokio::time::timeout(Duration::from_secs(5), self.output.next_line()).await.expect(kind).unwrap().unwrap();
            let v: Value = serde_json::from_str(&line).unwrap();
            if v["type"] == kind {
                return v;
            }
        }
    }
    async fn new_chat(&mut self) -> String {
        self.send(json!({"type":"new_chat"})).await;
        self.until("chat").await["chat"]["id"].as_str().unwrap().to_string()
    }
}

async fn server(reply: ResponseTemplate) -> MockServer {
    let s = ollama(vec![reply]).await;
    Mock::given(method("POST")).and(path("/api/show"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"capabilities":["tools"]})))
        .mount(&s).await;
    Mock::given(method("GET")).and(path("/api/tags"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"models":[{"name":"m","size":1}]})))
        .mount(&s).await;
    s
}

#[tokio::test]
async fn bad_line_then_new_chat_still_works() {
    let mut a = start("http://127.0.0.1:1");
    a.input.write_all(b"{nonsense\n").await.unwrap();
    assert_eq!(a.until("error").await["code"], "other");
    a.new_chat().await;
}

#[tokio::test]
async fn send_streams_delta_then_turn_done() {
    let s = server(text("hai")).await;
    let mut a = start(&s.uri());
    a.send(json!({"type":"set_num_ctx","model":"m","num_ctx":8192})).await;
    assert_eq!(a.until("models").await["models"][0]["num_ctx"], 8192);
    let id = a.new_chat().await;
    a.send(json!({"type":"send","chat_id":id,"text":"halo","model":"m"})).await;
    assert_eq!(a.until("delta").await["text"], "hai");
    assert_eq!(a.until("turn_done").await["reason"], "done");
    assert_eq!(a.until("chats").await["chats"][0]["title"], "halo");
    assert_eq!(requests(&s).await[0]["options"]["num_ctx"], 8192);
}

#[tokio::test]
async fn busy_chat_rejects_second_send() {
    let s = server(text("x").set_delay(Duration::from_secs(20))).await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    let send = json!({"type":"send","chat_id":id,"text":"satu","model":"m"});
    a.send(send.clone()).await;
    a.send(send).await;
    assert!(a.until("error").await["message"].as_str().unwrap().contains("masih"));
    a.send(json!({"type":"delete_chat","chat_id":id})).await;
    loop {
        if a.until("chats").await["chats"] == json!([]) {
            break;
        }
    }
    assert!(!a.dir.path().join(format!("chats/{id}.json")).exists());
}

#[tokio::test]
async fn eof_exits() {
    let s = server(text("x").set_delay(Duration::from_secs(20))).await;
    let mut a = start(&s.uri());
    let id = a.new_chat().await;
    a.send(json!({"type":"send","chat_id":id,"text":"satu","model":"m"})).await;
    a.input.shutdown().await.unwrap();
    tokio::time::timeout(Duration::from_secs(5), a.core).await.unwrap().unwrap();
}
