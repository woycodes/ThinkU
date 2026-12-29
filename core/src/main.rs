use std::path::{Path, PathBuf};
use thinku_core::server::{run, Config};
use tokio::io::BufReader;

/// `$VAR` when set, else the file inside the app's Resources folder, when it exists.
fn bundled(var: &str, resources: Option<&Path>, file: &str) -> Option<PathBuf> {
    std::env::var_os(var).map(PathBuf::from).or_else(|| resources.map(|r| r.join(file)).filter(|p| p.is_file()))
}

#[tokio::main]
async fn main() {
    let data_dir = std::env::var_os("THINKU_DATA_DIR").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("Library/Application Support/ThinkU")
    });
    // Contents/MacOS/thinku-core -> Contents/Resources
    let resources = std::env::current_exe().ok().and_then(|p| Some(p.parent()?.parent()?.join("Resources")));
    let resources = resources.as_deref();
    let models_dir = resources
        .and_then(|r| std::fs::read(r.join("defaults.json")).ok())
        .and_then(|b| serde_json::from_slice::<serde_json::Value>(&b).ok())
        .and_then(|v| v["models_dir"].as_str().map(PathBuf::from));
    let config = Config {
        data_dir,
        ollama_url: std::env::var("THINKU_OLLAMA_URL").ok(),
        ollama_bin: bundled("THINKU_OLLAMA_BIN", resources, "ollama/ollama"),
        ocd_bin: bundled("THINKU_OCD_BIN", resources, "ocd/ocd"),
        rg_bin: bundled("THINKU_RG_BIN", resources, "rg/rg"),
        models_dir,
        hub_url: std::env::var("THINKU_HUB_URL").ok(),
    };
    run(BufReader::new(tokio::io::stdin()), tokio::io::stdout(), config).await;
    // The blocking stdin read cannot be cancelled, so leave directly.
    std::process::exit(0);
}
