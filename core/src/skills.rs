use crate::protocol::SkillInfo;
use serde_json::{json, Value};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone)]
pub struct Skills {
    dir: PathBuf,
}

fn valid_name(name: &str) -> bool {
    let mut chars = name.chars();
    chars.next().is_some_and(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        && name.len() <= 64
        && chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-' || c == '_')
}

/// Returns (name, description, body). Only `name` and `description` are read.
fn parse(text: &str) -> Result<(String, String, String), String> {
    let text = text.trim_start_matches('\u{feff}').replace("\r\n", "\n");
    let (head, body) = text
        .strip_prefix("---\n")
        .and_then(|rest| rest.split_once("\n---"))
        .ok_or("Skill harus diawali bagian --- berisi name dan description.")?;
    let mut fields: Vec<(&str, Vec<&str>)> = vec![];
    for line in head.lines() {
        if line.starts_with([' ', '\t']) {
            if let Some(last) = fields.last_mut() {
                last.1.push(line.trim());
            }
        } else if let Some((key, value)) = line.split_once(':') {
            let value = value.trim();
            let block = matches!(value, ">" | "|" | ">-" | "|-" | ">+" | "|+");
            fields.push((key.trim(), if block { vec![] } else { vec![value] }));
        }
    }
    let get = |key: &str| {
        let value = fields.iter().find(|f| f.0 == key).map(|f| f.1.join(" "))?;
        let value = value.trim();
        let unquoted = ['"', '\''].iter().find_map(|&q| value.strip_prefix(q)?.strip_suffix(q));
        Some(unquoted.unwrap_or(value).to_string()).filter(|v| !v.is_empty())
    };
    let name = get("name").ok_or("Skill belum punya \"name\".")?;
    let description = get("description").ok_or("Skill belum punya \"description\".")?;
    let body = body.split_once('\n').map_or("", |b| b.1);
    Ok((name, description, body.to_string()))
}

/// Copies regular files and folders; symlinks are skipped so nothing outside is pulled in.
pub(crate) fn copy_dir(from: &Path, to: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let kind = entry.file_type()?;
        let target = to.join(entry.file_name());
        if kind.is_dir() {
            copy_dir(&entry.path(), &target)?;
        } else if kind.is_file() {
            std::fs::copy(entry.path(), target)?;
        }
    }
    Ok(())
}

impl Skills {
    pub fn new(dir: &Path) -> Self {
        Skills { dir: dir.to_path_buf() }
    }

    fn folder(&self, name: &str) -> Result<PathBuf, String> {
        if valid_name(name) {
            Ok(self.dir.join(name))
        } else {
            Err("Nama skill hanya boleh huruf kecil, angka, - dan _.".into())
        }
    }

    fn disabled(&self) -> BTreeSet<String> {
        std::fs::read(self.dir.join("disabled.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
    }

    fn read(&self, name: &str) -> Option<(String, String, String)> {
        let text = std::fs::read_to_string(self.folder(name).ok()?.join("SKILL.md")).ok()?;
        parse(&text).ok()
    }

    pub(crate) fn path(&self, name: &str) -> PathBuf {
        self.dir.join(name)
    }

    pub fn list(&self) -> Vec<SkillInfo> {
        let disabled = self.disabled();
        let mut out: Vec<SkillInfo> = std::fs::read_dir(&self.dir)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| {
                let name = e.file_name().into_string().ok()?;
                let (_, description, _) = self.read(&name)?;
                Some(SkillInfo { enabled: !disabled.contains(&name), name, description })
            })
            .collect();
        out.sort_by(|a, b| a.name.cmp(&b.name));
        out
    }

    pub fn install(&self, source: &Path) -> Result<SkillInfo, String> {
        let is_dir = source.is_dir();
        let file = if is_dir { source.join("SKILL.md") } else { source.to_path_buf() };
        if !is_dir && file.extension().is_none_or(|e| !e.eq_ignore_ascii_case("md")) {
            return Err("Pilih file .md atau folder berisi SKILL.md.".into());
        }
        let text = std::fs::read_to_string(&file).map_err(|e| format!("Tidak bisa membaca {}: {e}", file.display()))?;
        let (name, description, _) = parse(&text)?;
        let target = self.folder(&name)?;
        let staging = self.dir.join(".staging");
        let io = |e: std::io::Error| format!("Gagal memasang skill: {e}");
        let _ = std::fs::remove_dir_all(&staging);
        if is_dir {
            let real_source = source.canonicalize().map_err(io)?;
            std::fs::create_dir_all(&self.dir).map_err(io)?;
            if self.dir.canonicalize().map_err(io)?.starts_with(&real_source) {
                return Err("Folder skill tidak boleh memuat folder penyimpanan skill.".into());
            }
            copy_dir(source, &staging).map_err(io)?;
        } else {
            std::fs::create_dir_all(&staging).map_err(io)?;
        }
        // Written from what was read: a symlinked SKILL.md is not copied above.
        std::fs::write(staging.join("SKILL.md"), text).map_err(io)?;
        if target.exists() {
            std::fs::remove_dir_all(&target).map_err(io)?;
        }
        std::fs::rename(staging, target).map_err(io)?;
        let enabled = !self.disabled().contains(&name);
        Ok(SkillInfo { name, description, enabled })
    }

    pub fn set_enabled(&self, name: &str, enabled: bool) -> Result<(), String> {
        self.folder(name)?;
        let mut disabled = self.disabled();
        if enabled {
            disabled.remove(name);
        } else {
            disabled.insert(name.to_string());
        }
        std::fs::create_dir_all(&self.dir)
            .and_then(|_| std::fs::write(self.dir.join("disabled.json"), json!(disabled).to_string()))
            .map_err(|e| e.to_string())
    }

    pub fn delete(&self, name: &str) -> Result<(), String> {
        std::fs::remove_dir_all(self.folder(name)?).map_err(|e| e.to_string())?;
        self.set_enabled(name, true)
    }

    pub fn body(&self, name: &str) -> Option<String> {
        if self.disabled().contains(name) {
            return None;
        }
        let (_, _, body) = self.read(name)?;
        Some(format!("Folder skill: {}\n\n{body}", self.folder(name).ok()?.display()))
    }
}

pub fn tool_definition(skills: &[SkillInfo]) -> Value {
    let names: Vec<&str> = skills.iter().filter(|s| s.enabled).map(|s| s.name.as_str()).collect();
    json!({"type":"function","function":{"name":"use_skill",
        "description":"Load the full instructions of a skill before doing a task it covers.",
        "parameters":{"type":"object","properties":{"name":{"type":"string","enum":names}},"required":["name"]}}})
}

pub fn prompt_index(skills: &[SkillInfo]) -> String {
    skills.iter().filter(|s| s.enabled).map(|s| format!("- {}: {}\n", s.name, s.description)).collect()
}
