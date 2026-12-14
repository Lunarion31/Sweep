//! The Never Touch list: paths Sweep leaves alone everywhere.

use std::path::{Path, PathBuf};
use std::sync::Mutex;

static CACHE: Mutex<Option<Vec<PathBuf>>> = Mutex::new(None);

fn file() -> PathBuf {
    crate::data_dir().join("never-touch.json")
}

pub fn paths() -> Vec<PathBuf> {
    let mut cache = CACHE.lock().unwrap();
    if cache.is_none() {
        let list: Vec<PathBuf> = std::fs::read(file()).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        *cache = Some(list);
    }
    cache.clone().unwrap_or_default()
}

pub fn set(list: Vec<PathBuf>) {
    let _ = std::fs::write(file(), serde_json::to_vec_pretty(&list).unwrap_or_default());
    *CACHE.lock().unwrap() = Some(list);
}

pub fn add(path: &Path) {
    let mut list = paths();
    if !list.iter().any(|p| p == path) {
        list.push(path.to_path_buf());
        set(list);
    }
}

pub fn remove(path: &Path) {
    set(paths().into_iter().filter(|p| p != path).collect());
}

/// True for a listed path, anything inside one, and folders that contain one.
pub fn excluded(path: &Path) -> bool {
    paths().iter().any(|p| path.starts_with(p) || p.starts_with(path))
}
