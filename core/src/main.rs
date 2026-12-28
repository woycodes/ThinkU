use std::path::PathBuf;
use thinku_core::server::{run, Config};
use tokio::io::BufReader;

#[tokio::main]
async fn main() {
    let data_dir = std::env::var_os("THINKU_DATA_DIR").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("Library/Application Support/ThinkU")
    });
    let ollama_url = std::env::var("THINKU_OLLAMA_URL").unwrap_or_else(|_| "http://localhost:11434".into());
    run(BufReader::new(tokio::io::stdin()), tokio::io::stdout(), Config { data_dir, ollama_url }).await;
    // The blocking stdin read cannot be cancelled, so leave directly.
    std::process::exit(0);
}
