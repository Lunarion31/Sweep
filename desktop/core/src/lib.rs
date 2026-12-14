//! Sweep for Windows and Linux: everything except the window.

pub mod ai;
pub mod clean;
pub mod files;
pub mod fs;
pub mod history;
pub mod never;
pub mod outline;
pub mod projects;
pub mod storage;
pub mod triage;
pub mod uninstall;

/// Where Sweep keeps its own small files: history and the Never Touch list.
pub fn data_dir() -> std::path::PathBuf {
    let dir = dirs::data_dir().unwrap_or_else(std::env::temp_dir).join("Sweep");
    let _ = std::fs::create_dir_all(&dir);
    dir
}
