use serde_json::json;
use thinku_core::ollama::{ChatRequest, LineBuffer, Ollama, OllamaError};
use thinku_core::store::Message;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn req() -> ChatRequest {
    ChatRequest::new("m", vec![Message::user("hi")], vec![], false, 4096)
}

async fn chat_server(body: &str, status: u16) -> MockServer {
    let s = MockServer::start().await;
    Mock::given(method("POST")).and(path("/api/chat"))
        .respond_with(ResponseTemplate::new(status).set_body_string(body))
        .mount(&s).await;
    s
}

#[tokio::test]
async fn list_models_reads_capabilities() {
    let s = MockServer::start().await;
    Mock::given(method("GET")).and(path("/api/tags"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"models":[{"name":"q","size":10}]})))
        .mount(&s).await;
    Mock::given(method("POST")).and(path("/api/show"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"capabilities":["completion","tools"]})))
        .mount(&s).await;
    let m = Ollama::new(&s.uri()).list_models().await.unwrap();
    assert_eq!((m[0].name.as_str(), m[0].size_bytes, m[0].supports_tools, m[0].supports_thinking), ("q", 10, true, false));
}

#[tokio::test]
async fn chat_accumulates_stream_and_tool_calls() {
    let body = [
        json!({"message":{"role":"assistant","content":"Ha"},"done":false}),
        json!({"message":{"role":"assistant","content":"lo"},"done":false}),
        json!({"message":{"role":"assistant","content":"","tool_calls":[{"function":{"name":"read_file","arguments":{"path":"a"}}}]},"done":false}),
        json!({"message":{"role":"assistant","content":""},"done":true}),
    ].map(|v| v.to_string()).join("\n");
    let s = chat_server(&body, 200).await;
    let mut seen = String::new();
    let msg = Ollama::new(&s.uri()).chat(&req(), |_, t| seen.push_str(t)).await.unwrap();
    assert_eq!((msg.content.as_str(), seen.as_str(), msg.tool_calls.len()), ("Halo", "Halo", 1));
    assert_eq!(msg.role, "assistant");
}

#[test]
fn stream_split_mid_utf8_is_reassembled() {
    let bytes = "{\"a\":\"é\"}\nrest".as_bytes();
    let cut = 7; // inside the two bytes of é
    let mut b = LineBuffer::default();
    assert!(b.push(&bytes[..cut]).is_empty());
    assert_eq!(b.push(&bytes[cut..]), vec!["{\"a\":\"é\"}".to_string()]);
}

#[tokio::test]
async fn error_line_in_stream_is_error() {
    let s = chat_server("{\"error\":\"model requires more system memory\"}\n", 200).await;
    let e = Ollama::new(&s.uri()).chat(&req(), |_, _| {}).await.unwrap_err();
    assert_eq!(e.code(), "out_of_memory");
}

#[tokio::test]
async fn connection_refused_is_down() {
    let e = Ollama::new("http://127.0.0.1:1").list_models().await.unwrap_err();
    assert!(matches!(e, OllamaError::Down));
}

#[tokio::test]
async fn not_found_is_model_missing() {
    let s = chat_server("{\"error\":\"model 'm' not found\"}", 404).await;
    let e = Ollama::new(&s.uri()).chat(&req(), |_, _| {}).await.unwrap_err();
    assert_eq!(e.code(), "model_missing");
}
