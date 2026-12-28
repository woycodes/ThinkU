use serde_json::json;
use thinku_core::ollama::{LineBuffer, Ollama};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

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

#[test]
fn stream_split_mid_utf8_is_reassembled() {
    let bytes = "{\"a\":\"é\"}\nrest".as_bytes();
    let cut = 7; // inside the two bytes of é
    let mut b = LineBuffer::default();
    assert!(b.push(&bytes[..cut]).is_empty());
    assert_eq!(b.push(&bytes[cut..]), vec!["{\"a\":\"é\"}".to_string()]);
}

#[tokio::test]
async fn an_error_line_in_a_download_is_an_error() {
    let s = MockServer::start().await;
    Mock::given(method("POST")).and(path("/api/pull"))
        .respond_with(ResponseTemplate::new(200).set_body_string("{\"status\":\"x\"}\n{\"error\":\"model tidak cukup memory\"}\n"))
        .mount(&s).await;
    let e = Ollama::new(&s.uri()).pull("m", |_, _, _| {}).await.unwrap_err();
    assert_eq!(e.code(), "out_of_memory");
}

#[tokio::test]
async fn connection_refused_is_down() {
    let e = Ollama::new("http://127.0.0.1:1").list_models().await.unwrap_err();
    assert_eq!(e.code(), "ollama_down");
}

#[tokio::test]
async fn not_found_is_model_missing() {
    let s = MockServer::start().await;
    Mock::given(method("POST")).and(path("/api/show")).respond_with(ResponseTemplate::new(404)).mount(&s).await;
    let e = Ollama::new(&s.uri()).model("x").await.unwrap_err();
    assert_eq!(e.code(), "model_missing");
}
