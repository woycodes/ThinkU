#![allow(dead_code)]
use serde_json::{json, Value};
use std::sync::atomic::{AtomicUsize, Ordering};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

/// Replies to /api/chat with `replies` in order, repeating the last one.
struct Script(Vec<ResponseTemplate>, AtomicUsize);

impl Respond for Script {
    fn respond(&self, _: &Request) -> ResponseTemplate {
        let i = self.1.fetch_add(1, Ordering::SeqCst);
        self.0[i.min(self.0.len() - 1)].clone()
    }
}

pub fn text(t: &str) -> ResponseTemplate {
    reply(json!({"role":"assistant","content":t}))
}

pub fn call(name: &str, args: Value) -> ResponseTemplate {
    reply(json!({"role":"assistant","content":"","tool_calls":[{"function":{"name":name,"arguments":args}}]}))
}

fn reply(message: Value) -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_string(format!("{}\n", json!({"message":message,"done":true})))
}

pub async fn ollama(replies: Vec<ResponseTemplate>) -> MockServer {
    let s = MockServer::start().await;
    Mock::given(method("POST")).and(path("/api/chat")).respond_with(Script(replies, AtomicUsize::new(0))).mount(&s).await;
    s
}

pub async fn requests(s: &MockServer) -> Vec<Value> {
    s.received_requests().await.unwrap().iter().filter(|r| r.url.path() == "/api/chat").map(|r| r.body_json().unwrap()).collect()
}
