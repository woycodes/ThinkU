mod common;
use common::*;
use serde_json::{json, Value};
use std::time::Duration;
use thinku_core::hub::label;
use wiremock::matchers::{method, path, query_param, query_param_is_missing};
use wiremock::{Mock, MockServer, ResponseTemplate};

async fn get(s: &MockServer, at: &str, reply: ResponseTemplate) {
    Mock::given(method("GET")).and(path(at)).respond_with(reply).mount(s).await;
}

fn ok(v: Value) -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_json(v)
}

fn found() -> Value {
    json!([
        {"id":"a/Chat-GGUF","downloads":5,"likes":2,"gated":false,"pipeline_tag":"image-text-to-text","lastModified":"2026-12-01T10:00:00.000Z",
         "gguf":{"total":4000000000u64,"context_length":40960,"chat_template":"{% if tools %}"}},
        {"id":"a/Suara-GGUF","downloads":5,"likes":2,"gated":false,"pipeline_tag":"text-to-speech","gguf":{"total":1}},
        {"id":"a/Encoder-gguf","downloads":5,"likes":2,"gated":false,"gguf":{"total":1}},
        {"id":"a/Terkunci-GGUF","downloads":1,"likes":0,"gated":"manual","pipeline_tag":"text-generation","gguf":{"total":7,"chat_template":"x"}}
    ])
}

#[tokio::test]
async fn searching_lists_chat_models_and_the_next_page() {
    let s = MockServer::start().await;
    Mock::given(method("GET")).and(path("/api/models"))
        .and(query_param("apps", "ollama")).and(query_param("search", "qwen 3")).and(query_param("sort", "downloads"))
        .and(query_param("num_parameters", "max:12B")).and(query_param("pipeline_tag", "image-text-to-text"))
        .respond_with(ok(found()).insert_header("link", "<https://x/api/models?limit=30&cursor=ab%3D%3D>; rel=\"next\""))
        .mount(&s).await;
    let mut a = start_with_hub(&s.uri());
    a.send(json!({"type":"search_hub","request":7,"query":"qwen 3","sort":"downloads","vision":true,"max_billions":12})).await;
    let hub = a.until("hub").await;
    assert_eq!((hub["request"].as_u64(), hub["next"].as_str(), hub["error"].as_str()), (Some(7), Some("ab=="), None), "{hub}");
    let ids: Vec<_> = hub["models"].as_array().unwrap().iter().map(|m| m["id"].as_str().unwrap()).collect();
    assert_eq!(ids, ["a/Chat-GGUF", "a/Terkunci-GGUF"]);
    assert_eq!(hub["models"][0], json!({"id":"a/Chat-GGUF","downloads":5,"likes":2,"params":4000000000u64,"context_length":40960,"tools":true,"vision":true,"gated":false,"updated":"2026-12-01"}));
    assert_eq!(hub["models"][1]["gated"], true);
}

#[tokio::test]
async fn a_pasted_address_finds_that_model_whatever_the_filters() {
    let s = MockServer::start().await;
    Mock::given(method("GET")).and(path("/api/models")).and(query_param("search", "a/Chat-GGUF"))
        .and(query_param_is_missing("num_parameters")).and(query_param_is_missing("pipeline_tag"))
        .respond_with(ok(found())).mount(&s).await;
    let mut a = start_with_hub(&s.uri());
    a.send(json!({"type":"search_hub","request":1,"query":" https://huggingface.co/a/Chat-GGUF/tree/main ","vision":true,"max_billions":12})).await;
    assert_eq!(a.until("hub").await["models"].as_array().unwrap().len(), 2);
}

#[tokio::test]
async fn no_connection_is_explained_in_the_browser() {
    let mut a = start_with_hub("http://127.0.0.1:1");
    a.send(json!({"type":"search_hub","request":1,"query":""})).await;
    assert!(a.until("hub").await["error"].as_str().unwrap().contains("internet"));
}

#[tokio::test]
async fn sizes_count_the_picture_part_and_leave_out_what_ollama_cannot_pull() {
    let s = MockServer::start().await;
    get(&s, "/api/models/a/Chat-GGUF", ok(json!({"siblings":[
        {"rfilename":"README.md","size":3},
        {"rfilename":"Chat-Q8_0.gguf","size":800},
        {"rfilename":"Chat-Q4_K_M.gguf","size":400},
        {"rfilename":"Chat-abu-abu.gguf","size":500},
        {"rfilename":"mmproj-F16.gguf","size":70},
        {"rfilename":"mtp-Chat-Q4_K.gguf","size":9},
        {"rfilename":"Chat-F16-00001-of-00002.gguf","size":900},
        {"rfilename":"MTP/Chat-Q2_K.gguf","size":9},
        {"rfilename":"kecil/Chat-Q3_K_M.gguf","size":300},
        {"rfilename":"kecil/tanpa-label.gguf","size":1},
        {"rfilename":"dflash-Chat-Q5_K_M.gguf","size":9},
        {"rfilename":"Chat-LoRA.gguf","size":1},
        {"rfilename":"Chat-Engram-BF16.gguf","size":9}
    ]}))).await;
    get(&s, "/v2/a/Chat-GGUF/manifests/latest", ok(json!({"layers":[
        {"mediaType":"application/vnd.ollama.image.model","size":400},
        {"mediaType":"application/vnd.ollama.image.projector","size":70}
    ]}))).await;
    let mut a = start_with_hub(&s.uri());
    a.send(json!({"type":"hub_files","id":"a/Chat-GGUF"})).await;
    let files = a.until("hub_files").await;
    assert_eq!(files["files"], json!([
        {"tag":"Q3_K_M","size_bytes":370}, {"tag":"Q4_K_M","size_bytes":470}, {"tag":"Chat-abu-abu.gguf","size_bytes":570}, {"tag":"Q8_0","size_bytes":870}
    ]));
    assert_eq!((files["id"].as_str(), files["error"].as_str()), (Some("a/Chat-GGUF"), None));
}

#[tokio::test]
async fn split_and_locked_models_say_why_they_cannot_be_downloaded() {
    for (reply, expected) in [("This repository only contains sharded GGUF files. Ollama does not", "terpecah"), ("Access to model a/b is restricted.", "izin")] {
        let s = MockServer::start().await;
        get(&s, "/api/models/a/b", ok(json!({"siblings":[{"rfilename":"b-Q4_K_M.gguf","size":4}]}))).await;
        get(&s, "/v2/a/b/manifests/latest", ResponseTemplate::new(400).set_body_json(json!({"error":reply}))).await;
        let mut a = start_with_hub(&s.uri());
        a.send(json!({"type":"hub_files","id":"a/b"})).await;
        let files = a.until("hub_files").await;
        assert!(files["error"].as_str().unwrap().contains(expected), "{files}");
        assert_eq!(files["files"], json!([]));
    }
}

#[test]
fn labels_are_the_ones_the_registry_knows() {
    for (file, expected) in [
        ("Qwen3-4B-Q4_K_M.gguf", Some("Q4_K_M")), ("Qwen3-4B-UD-Q4_K_XL.gguf", Some("UD-Q4_K_XL")), ("gemma-3-4b-it-f16.gguf", Some("F16")),
        ("model.q4_0.gguf", Some("Q4_0")), ("x-BF16.gguf", Some("BF16")), ("x-IQ4_NL.gguf", Some("IQ4_NL")),
        ("x-Q4_K_M-imat.gguf", None), ("Qwen3-4B.gguf", None), ("model.gguf", None),
    ] {
        assert_eq!(label(file).as_deref(), expected, "{file}");
    }
}

/// An Ollama whose download sends `lines`; `slow` keeps it from ending.
async fn puller(lines: &[Value], slow: bool) -> MockServer {
    let s = ollama().await;
    let body: String = lines.iter().map(|l| format!("{l}\n")).collect();
    let delay = Duration::from_secs(if slow { 20 } else { 0 });
    Mock::given(method("POST")).and(path("/api/pull")).respond_with(ResponseTemplate::new(200).set_body_string(body).set_delay(delay)).mount(&s).await;
    s
}

#[tokio::test]
async fn progress_adds_up_the_parts_of_a_download() {
    let s = puller(&[
        json!({"status":"pulling manifest"}),
        json!({"status":"pulling a","digest":"a","total":100,"completed":100}),
        json!({"status":"pulling b","digest":"b","total":50,"completed":10}),
        json!({"status":"success"}),
    ], false).await;
    let mut a = start(&s.uri());
    a.send(json!({"type":"pull_model","name":"hf.co/a/b:Q4_K_M","size":160})).await;
    let done = a.until("pull_done").await;
    assert_eq!((done["name"].as_str(), done["outcome"].as_str()), (Some("hf.co/a/b:Q4_K_M"), Some("done")));
    let steps: Vec<_> = a.seen.iter().filter(|e| e["type"] == "pull_progress").map(|e| (e["completed"].as_u64().unwrap(), e["total"].as_u64().unwrap())).collect();
    assert_eq!(steps, [(0, 160), (0, 160), (100, 160), (110, 160), (110, 160)]);
    assert!(a.seen.iter().any(|e| e["type"] == "models"), "daftar model harus diperbarui dulu");
}

#[tokio::test]
async fn a_failed_download_reports_itself_and_not_the_chat() {
    let s = puller(&[json!({"error":"pull model manifest: 400: tag salah"})], false).await;
    let mut a = start(&s.uri());
    a.send(json!({"type":"pull_model","name":"x"})).await;
    let done = a.until("pull_done").await;
    assert_eq!(done["outcome"], "failed");
    assert!(done["message"].as_str().unwrap().contains("tag salah"));
    assert!(!a.seen.iter().any(|e| e["type"] == "error"));
}

#[tokio::test]
async fn a_download_can_be_stopped_and_started_again() {
    let s = puller(&[], true).await;
    let mut a = start(&s.uri());
    for _ in 0..2 {
        a.send(json!({"type":"pull_model","name":"x"})).await;
        a.until("pull_progress").await;
        a.send(json!({"type":"cancel_pull","name":"x"})).await;
        assert_eq!(a.until("pull_done").await["outcome"], "stopped");
    }
}
