//! Moves Ollama's models to another folder. Nothing leaves the old one until everything is in the new one.
use std::io::{Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use tokio_util::sync::CancellationToken;

/// What Ollama keeps in its models folder, data before the lists that point to it; the rest is not ours.
const PARTS: [&str; 4] = ["blobs", "metadata", "manifests", "manifests-v2"];

/// The old files that now have a double in the new folder.
pub struct Moved(Vec<PathBuf>);

fn files(dir: &Path, found: &mut Vec<PathBuf>) -> std::io::Result<()> {
    if !dir.exists() {
        return Ok(());
    }
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        if entry.file_type()?.is_dir() {
            files(&entry.path(), found)?;
        } else if entry.file_type()?.is_file() || entry.file_type()?.is_symlink() {
            found.push(entry.path());
        }
    }
    Ok(())
}

fn free(dir: &Path) -> Option<u64> {
    let path = std::ffi::CString::new(dir.as_os_str().as_bytes()).ok()?;
    let mut stat: libc::statvfs = unsafe { std::mem::zeroed() };
    (unsafe { libc::statvfs(path.as_ptr(), &mut stat) } == 0).then(|| stat.f_bavail as u64 * stat.f_frsize as u64)
}

fn same(a: &Path, b: &Path) -> bool {
    match (std::fs::read_link(a), std::fs::read_link(b)) {
        (Ok(a), Ok(b)) => a == b,
        (Err(_), Err(_)) => std::fs::read(a).ok() == std::fs::read(b).ok(),
        _ => false,
    }
}

/// Makes the new folder, refusing one that holds the old or sits in it.
fn prepare(from: &Path, to: &Path) -> Result<(), String> {
    if !to.is_absolute() {
        return Err("Pilih folder dengan alamat lengkap.".into());
    }
    let from = from.canonicalize().map_err(|e| format!("Folder model yang lama tidak bisa dibuka: {e}"))?;
    // Judged before anything is created, by the part of the path that exists.
    let known = to.ancestors().find(|a| a.exists()).unwrap_or(Path::new("/"));
    let real = known.canonicalize().map_err(|e| e.to_string())?.join(to.strip_prefix(known).unwrap_or(Path::new("")));
    if real.starts_with(&from) || from.starts_with(&real) {
        return Err("Pilih folder lain: folder baru tidak boleh sama dengan, di dalam, atau membungkus folder lama.".into());
    }
    std::fs::create_dir_all(to).map_err(|e| format!("Folder baru tidak bisa dibuat: {e}"))
}

/// Puts a double of every model file in `to`; `None` when stopped. With `link`, a file on the same
/// disk is linked, which is instant and takes no room. A failed or stopped copy removes what it made.
pub fn copy(from: &Path, to: &Path, link: bool, stop: &CancellationToken, mut progress: impl FnMut(u64, u64)) -> Result<Option<Moved>, String> {
    prepare(from, to)?;
    let mut all = Vec::new();
    for part in PARTS {
        files(&from.join(part), &mut all).map_err(|e| format!("Folder model tidak bisa dibaca: {e}"))?;
    }
    let (mut sources, mut todo, mut total) = (Vec::new(), Vec::new(), 0);
    for source in all {
        let relative = source.strip_prefix(from).map_err(|e| e.to_string())?;
        let target = to.join(relative);
        let found = source.symlink_metadata().map_err(|e| e.to_string())?;
        let size = if found.is_symlink() { 0 } else { found.len() };
        if !relative.starts_with("blobs") && target.symlink_metadata().is_ok() {
            // Another version of this model is there already: both stay as they are.
            if same(&source, &target) {
                sources.push(source);
            }
        } else if !found.is_symlink() && target.metadata().is_ok_and(|t| t.len() == size) {
            sources.push(source);
        } else {
            total += size;
            todo.push((source, target, size));
        }
    }
    let same_disk = from.metadata().and_then(|a| to.metadata().map(|b| a.dev() == b.dev())).unwrap_or(false);
    if !(link && same_disk) && free(to).is_some_and(|room| room < total) {
        return Err(format!("Ruang di disk tujuan kurang: perlu {:.1} GB.", total as f64 / 1e9));
    }
    let mut made = Vec::new();
    let mut done = 0;
    progress(0, total);
    let result = (|| -> std::io::Result<bool> {
        for (source, target, size) in &todo {
            if stop.is_cancelled() {
                return Ok(false);
            }
            std::fs::create_dir_all(target.parent().unwrap_or(to))?;
            if target.symlink_metadata().is_ok() {
                std::fs::remove_file(target)?;
            }
            if let Ok(points_to) = std::fs::read_link(source) {
                // Ollama's links are relative; a full one has to follow the move.
                let points_to = points_to.strip_prefix(from).map(|p| to.join(p)).unwrap_or(points_to);
                std::os::unix::fs::symlink(points_to, target)?;
                made.push(target.clone());
                continue;
            }
            if link && std::fs::hard_link(source, target).is_ok() {
                made.push(target.clone());
                done += size;
                progress(done, total);
                continue;
            }
            let mut part = target.clone().into_os_string();
            part.push(".thinku-part");
            let part = PathBuf::from(part);
            made.push(part.clone());
            let (mut reader, mut writer) = (std::fs::File::open(source)?, std::fs::File::create(&part)?);
            let mut buffer = vec![0; 8 << 20];
            loop {
                if stop.is_cancelled() {
                    return Ok(false);
                }
                let n = reader.read(&mut buffer)?;
                if n == 0 {
                    break;
                }
                writer.write_all(&buffer[..n])?;
                done += n as u64;
                progress(done, total);
            }
            writer.sync_all()?;
            if part.metadata()?.len() != *size {
                return Err(std::io::Error::other("salinan tidak utuh"));
            }
            std::fs::rename(&part, target)?;
            made.push(target.clone());
        }
        Ok(!stop.is_cancelled())
    })();
    match result {
        Ok(true) => {
            sources.extend(todo.into_iter().map(|(source, ..)| source));
            Ok(Some(Moved(sources)))
        }
        other => {
            for path in made {
                let _ = std::fs::remove_file(path);
            }
            other.map(|_| None).map_err(|e| format!("Gagal menyalin: {e}"))
        }
    }
}

/// Removes the old files and the folders that end up empty.
pub fn clear(from: &Path, moved: Moved) {
    for path in moved.0 {
        let _ = std::fs::remove_file(&path);
        let mut dir = path.parent();
        // `remove_dir` leaves a folder that still holds something.
        while let Some(d) = dir.filter(|d| *d != from && d.starts_with(from)) {
            if std::fs::remove_dir(d).is_err() {
                break;
            }
            dir = d.parent();
        }
    }
}
