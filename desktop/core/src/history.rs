//! Moving to the Trash / Recycle Bin, with a record so items can be put back.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Entry {
    pub path: PathBuf,
    pub size: u64,
    pub source: String,
    /// Seconds since 1970.
    pub date: u64,
}

impl Entry {
    pub fn name(&self) -> String {
        crate::fs::name(&self.path)
    }
}

fn file() -> PathBuf {
    crate::data_dir().join("history.json")
}

pub fn load() -> Vec<Entry> {
    std::fs::read(file()).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()
}

fn save(list: &[Entry]) {
    let keep = &list[list.len().saturating_sub(2000)..];
    let _ = std::fs::write(file(), serde_json::to_vec(keep).unwrap_or_default());
}

#[derive(Default, Debug)]
pub struct Outcome {
    pub removed: Vec<Entry>,
    pub failed: Vec<(PathBuf, String)>,
}

impl Outcome {
    pub fn freed(&self) -> u64 {
        self.removed.iter().map(|e| e.size).sum()
    }
}

/// Paths Sweep refuses to remove whatever the list says.
pub fn protected(path: &Path) -> bool {
    let home = crate::fs::home();
    let essential = ["Desktop", "Documents", "Downloads", "Pictures", "Videos", "Music", "AppData", ".config", ".local", ".ssh", ".gnupg"];
    let outside = !path.starts_with(&home) && !path.starts_with(std::env::temp_dir());
    let core_folder = path.parent() == Some(home.as_path()) && essential.contains(&crate::fs::name(path).as_str());
    path == home || outside || core_folder || crate::never::excluded(path)
}

/// Moves items to the Trash (Recycle Bin on Windows) and records them.
pub fn trash(items: &[(PathBuf, u64)], source: &str) -> Outcome {
    let mut out = Outcome::default();
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    for (path, size) in items {
        if protected(path) {
            out.failed.push((path.clone(), "protected".into()));
            continue;
        }
        if !path.exists() {
            out.failed.push((path.clone(), "already gone".into()));
            continue;
        }
        match trash::delete(path) {
            Ok(()) => out.removed.push(Entry { path: path.clone(), size: *size, source: source.into(), date: now }),
            Err(e) => out.failed.push((path.clone(), e.to_string())),
        }
    }
    if !out.removed.is_empty() {
        let mut list = load();
        list.extend(out.removed.iter().cloned());
        save(&list);
    }
    out
}

/// Entries Sweep put in the Trash that are still there.
pub fn in_trash() -> Vec<Entry> {
    let items = trashed_items();
    load()
        .into_iter()
        .rev()
        .filter(|e| items.iter().any(|t| t.original_path() == e.path))
        .collect()
}

fn trashed_items() -> Vec<trash::TrashItem> {
    #[cfg(any(windows, all(unix, not(target_os = "macos"), not(target_os = "ios"), not(target_os = "android"))))]
    {
        trash::os_limited::list().unwrap_or_default()
    }
    #[cfg(not(any(windows, all(unix, not(target_os = "macos"), not(target_os = "ios"), not(target_os = "android")))))]
    {
        Vec::new()
    }
}

/// Puts entries back where they were. Returns how many came back.
pub fn put_back(entries: &[Entry]) -> usize {
    #[cfg(any(windows, all(unix, not(target_os = "macos"), not(target_os = "ios"), not(target_os = "android"))))]
    {
        let items: Vec<trash::TrashItem> = trashed_items()
            .into_iter()
            .filter(|t| entries.iter().any(|e| t.original_path() == e.path))
            .collect();
        let n = items.len();
        if trash::os_limited::restore_all(items).is_ok() { n } else { 0 }
    }
    #[cfg(not(any(windows, all(unix, not(target_os = "macos"), not(target_os = "ios"), not(target_os = "android")))))]
    {
        let _ = entries;
        0
    }
}
