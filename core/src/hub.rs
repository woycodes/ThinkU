//! Models on Hugging Face that Ollama can download.
use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::Semaphore;

#[derive(Debug, Clone, Default, Deserialize)]
pub struct Search {
    #[serde(default)]
    pub query: String,
    #[serde(default)]
    pub sort: Sort,
    /// Only models that understand pictures.
    #[serde(default)]
    pub vision: bool,
    /// Leaves out models with more parameters than this.
    #[serde(default)]
    pub max_billions: Option<u32>,
    #[serde(default)]
    pub next: Option<String>,
}

#[derive(Debug, Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Sort {
    #[default]
    Trending,
    Downloads,
    Likes,
}

#[derive(Debug, Clone, Serialize)]
pub struct HubModel {
    pub id: String,
    pub downloads: u64,
    pub likes: u64,
    pub params: u64,
    pub context_length: u64,
    pub tools: bool,
    pub vision: bool,
    /// Its owner wants to know who downloads it.
    pub gated: bool,
    /// The day of the last change.
    pub updated: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct HubFile {
    /// Goes after the colon in the model's name.
    pub tag: String,
    /// With the part that sees pictures, if any.
    pub size_bytes: u64,
}

#[derive(Clone)]
pub struct Hub {
    base: String,
    http: reqwest::Client,
    /// The list asks for the sizes of every model in view; this keeps it from asking all at once.
    turns: Arc<Semaphore>,
}

fn explain(e: reqwest::Error) -> String {
    if e.is_connect() || e.is_timeout() {
        "Hugging Face tidak bisa dihubungi. Periksa koneksi internet.".into()
    } else if e.status().is_some_and(|s| s.as_u16() == 429) {
        "Terlalu banyak permintaan ke Hugging Face. Coba lagi beberapa menit lagi.".into()
    } else {
        format!("Hugging Face: {e}")
    }
}

/// `user/repo` out of an address or Ollama name; anything else stays as typed.
fn query(typed: &str) -> &str {
    let typed = typed.trim();
    let bare = typed.trim_start_matches("https://").trim_start_matches("http://");
    match bare.strip_prefix("huggingface.co/").or_else(|| bare.strip_prefix("hf.co/")) {
        Some(path) => {
            let end = path.match_indices('/').nth(1).map_or(path.len(), |(i, _)| i);
            path[..end].split(['?', '#', ':']).next().unwrap_or_default()
        }
        None => typed,
    }
}

/// The quantization a file is named after, such as `Q4_K_M` or `UD-Q4_K_XL`.
pub fn label(file: &str) -> Option<String> {
    let stem = file.strip_suffix(".gguf")?.to_uppercase();
    let start = stem.rfind(['-', '.'])? + 1;
    let quant = &stem[start..];
    let digits = quant.trim_start_matches(|c: char| c.is_ascii_uppercase());
    let known = ["Q", "IQ", "TQ", "F", "BF"].contains(&&quant[..quant.len() - digits.len()]);
    let clean = digits.starts_with(|c: char| c.is_ascii_digit()) && digits.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
    let dynamic = if stem[..start].ends_with("-UD-") { "UD-" } else { "" };
    (known && clean).then(|| format!("{dynamic}{quant}"))
}

/// Whether a file is a whole model, and not a helper or a piece of one.
fn is_model(file: &str) -> bool {
    let name = file.to_lowercase();
    let has = |word: &str| name.split(|c: char| !c.is_ascii_alphanumeric()).any(|w| w == word);
    // A labelled file with "lora" in its name is a model it was merged into.
    let helper = ["mmproj", "mtp", "dflash", "imatrix", "engram"].into_iter().any(has) || (has("lora") && label(file).is_none());
    name.ends_with(".gguf") && !name.contains("-of-") && !helper
}

impl Hub {
    pub fn new(base: Option<&str>) -> Self {
        let http = reqwest::Client::builder().timeout(Duration::from_secs(30)).connect_timeout(Duration::from_secs(10)).build();
        Hub { base: base.unwrap_or("https://huggingface.co").into(), http: http.unwrap_or_default(), turns: Arc::new(Semaphore::new(6)) }
    }

    fn url(&self, path: &str) -> Result<Url, String> {
        Url::parse(&format!("{}{path}", self.base)).map_err(|e| e.to_string())
    }

    /// One page of chat models, and where the next one starts.
    pub async fn search(&self, search: &Search) -> Result<(Vec<HubModel>, Option<String>), String> {
        let mut url = self.url("/api/models")?;
        let text = query(&search.query);
        let sort = match search.sort {
            Sort::Trending => "trendingScore",
            Sort::Downloads => "downloads",
            Sort::Likes => "likes",
        };
        {
            let mut q = url.query_pairs_mut();
            q.append_pair("apps", "ollama").append_pair("sort", sort).append_pair("limit", "30");
            for field in ["downloads", "likes", "gated", "pipeline_tag", "gguf", "lastModified"] {
                q.append_pair("expand[]", field);
            }
            if !text.is_empty() {
                q.append_pair("search", text);
            }
            // Someone who names one model wants that one.
            if !text.contains('/') {
                if search.vision {
                    q.append_pair("pipeline_tag", "image-text-to-text");
                }
                if let Some(max) = search.max_billions {
                    q.append_pair("num_parameters", &format!("max:{max}B"));
                }
            }
            if let Some(cursor) = &search.next {
                q.append_pair("cursor", cursor);
            }
        }
        let res = self.http.get(url).send().await.map_err(explain)?.error_for_status().map_err(explain)?;
        let next = res.headers().get("link").and_then(|l| l.to_str().ok()).and_then(|l| {
            let link = l.split(',').find(|part| part.contains("rel=\"next\""))?;
            let url = Url::parse(link.split_once('<')?.1.split_once('>')?.0).ok()?;
            url.query_pairs().find(|(k, _)| k == "cursor").map(|(_, v)| v.into_owned())
        });
        let found: Vec<Value> = res.json().await.map_err(explain)?;
        Ok((found.iter().filter_map(model).collect(), next))
    }

    pub async fn files(&self, id: &str) -> Result<Vec<HubFile>, String> {
        let _turn = self.turns.acquire().await.map_err(|e| e.to_string())?;
        let mut info = self.url(&format!("/api/models/{id}"))?;
        info.set_query(Some("blobs=true"));
        // What Ollama itself will ask for, so it also tells whether the model can be pulled at all.
        let manifest = self.url(&format!("/v2/{id}/manifests/latest"))?;
        let (info, manifest) = tokio::try_join!(self.http.get(info).send(), self.http.get(manifest).send()).map_err(explain)?;
        let info = info.error_for_status().map_err(explain)?;
        let works = manifest.status().is_success();
        let manifest: Value = manifest.json().await.unwrap_or_default();
        if !works {
            return Err(match manifest["error"].as_str().unwrap_or_default() {
                e if e.contains("sharded") => "Berkas model ini terpecah-pecah, dan Ollama belum bisa mengunduhnya. Cari versi lain dengan nama yang sama.".into(),
                e if e.contains("restricted") => "Pemilik model ini meminta izin dulu di Hugging Face, jadi tidak bisa diunduh langsung dari sini.".into(),
                "" => "Hugging Face tidak menyediakan model ini untuk Ollama.".into(),
                e => format!("Hugging Face: {e}"),
            });
        }
        let layers = |kind: Option<&str>| -> u64 {
            let all = manifest["layers"].as_array().into_iter().flatten();
            all.filter(|l| kind.is_none_or(|k| l["mediaType"].as_str().is_some_and(|m| m.ends_with(k)))).filter_map(|l| l["size"].as_u64()).sum()
        };
        let eyes = layers(Some("projector"));
        let info: Value = info.json().await.map_err(explain)?;
        let found: Vec<(&str, u64)> = info["siblings"].as_array().into_iter().flatten()
            .filter_map(|f| Some((f["rfilename"].as_str()?, f["size"].as_u64()?)))
            .filter(|(name, _)| is_model(name))
            .collect();
        let labels: Vec<_> = found.iter().map(|(name, _)| label(name)).collect();
        let mut files: Vec<HubFile> = found.iter().zip(&labels).filter_map(|((name, size), label)| {
            // Two files with one label can only be told apart by their full names, which work as well.
            let unique = label.clone().filter(|_| labels.iter().filter(|l| *l == label).count() == 1);
            // Files in folders have no such name.
            let tag = unique.or_else(|| (!name.contains('/')).then(|| name.to_string()))?;
            Some(HubFile { tag, size_bytes: size + eyes })
        }).collect();
        if files.is_empty() {
            files.push(HubFile { tag: "latest".into(), size_bytes: layers(None) });
        }
        files.sort_by_key(|f| f.size_bytes);
        Ok(files)
    }
}

/// `None` for things one cannot chat with, such as speech or embedding models.
fn model(m: &Value) -> Option<HubModel> {
    let template = m["gguf"]["chat_template"].as_str().unwrap_or_default();
    let task = m["pipeline_tag"].as_str();
    let chats = match task {
        Some(task) => ["text-generation", "image-text-to-text", "any-to-any"].contains(&task),
        None => !template.is_empty(),
    };
    chats.then_some(())?;
    Some(HubModel {
        id: m["id"].as_str()?.into(),
        downloads: m["downloads"].as_u64().unwrap_or(0),
        likes: m["likes"].as_u64().unwrap_or(0),
        params: m["gguf"]["total"].as_u64().unwrap_or(0),
        context_length: m["gguf"]["context_length"].as_u64().unwrap_or(0),
        tools: template.contains("tools"),
        vision: task == Some("image-text-to-text"),
        gated: !matches!(m["gated"], Value::Bool(false) | Value::Null),
        updated: m["lastModified"].as_str().unwrap_or_default().chars().take(10).collect(),
    })
}
