//! Shared disk accounting. Every size in Sweep comes from here.
//!
//! On Linux sizes are allocated blocks (what `du` reports) and hard-linked files count once.
//! On Windows they are file lengths, which is what Explorer shows.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::SystemTime;
use walkdir::WalkDir;

/// Remembers hard-linked files so each is counted once across several measurements.
#[derive(Default)]
#[allow(dead_code)]
pub struct Links(Mutex<HashSet<(u64, u64)>>);

impl Links {
    pub fn new() -> Self {
        Self::default()
    }
    #[allow(unused_variables)]
    pub(crate) fn claim(&self, meta: &std::fs::Metadata) -> bool {
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if meta.nlink() > 1 {
                return self.0.lock().unwrap().insert((meta.dev(), meta.ino()));
            }
        }
        true
    }
}

/// Space a file takes on disk.
pub fn allocated(meta: &std::fs::Metadata) -> u64 {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        meta.blocks() * 512
    }
    #[cfg(not(unix))]
    {
        meta.len()
    }
}

/// Size of a file or folder, without following symlinks.
pub fn size(path: &Path, links: &Links) -> u64 {
    size_until(path, links, &AtomicBool::new(false))
}

pub fn size_until(path: &Path, links: &Links, stop: &AtomicBool) -> u64 {
    let mut total = 0;
    for entry in WalkDir::new(path).follow_links(false).into_iter().filter_map(Result::ok) {
        if stop.load(Ordering::Relaxed) {
            break;
        }
        let Ok(meta) = entry.metadata() else { continue };
        if meta.file_type().is_symlink() || !links.claim(&meta) {
            continue;
        }
        total += allocated(&meta);
    }
    total
}

/// A file found by a scan.
#[derive(Clone, Debug, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct Found {
    pub path: PathBuf,
    pub size: u64,
    /// File length; equal for identical copies.
    pub len: u64,
    pub modified: Option<SystemTime>,
    pub accessed: Option<SystemTime>,
}

impl Found {
    pub fn name(&self) -> String {
        name(&self.path)
    }
}

pub fn name(path: &Path) -> String {
    path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
}

/// Regular files at or above `min` bytes under `roots`. `skip` decides whether to enter a folder.
pub fn files(
    roots: &[PathBuf],
    min: u64,
    skip: &dyn Fn(&Path, usize) -> bool,
    stop: &AtomicBool,
    mut progress: impl FnMut(usize),
) -> Vec<Found> {
    let links = Links::new();
    let mut out = Vec::new();
    let mut count = 0usize;
    for root in roots {
        let walk = WalkDir::new(root).follow_links(false).into_iter().filter_entry(|e| {
            e.depth() == 0 || !e.file_type().is_dir() || !skip(e.path(), e.depth())
        });
        for entry in walk.filter_map(Result::ok) {
            if stop.load(Ordering::Relaxed) {
                return out;
            }
            count += 1;
            if count % 5000 == 0 {
                progress(count);
            }
            if !entry.file_type().is_file() {
                continue;
            }
            let Ok(meta) = entry.metadata() else { continue };
            if meta.len() < min || !links.claim(&meta) {
                continue;
            }
            out.push(Found {
                path: entry.into_path(),
                size: allocated(&meta),
                len: meta.len(),
                modified: meta.modified().ok(),
                accessed: meta.accessed().ok(),
            });
        }
    }
    progress(count);
    out
}

/// "1.4 GB", in decimal units like Finder and Explorer's newer views.
pub fn format(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["bytes", "KB", "MB", "GB", "TB"];
    if bytes < 1000 {
        return format!("{bytes} bytes");
    }
    let mut v = bytes as f64;
    let mut i = 0;
    while v >= 1000.0 && i < UNITS.len() - 1 {
        v /= 1000.0;
        i += 1;
    }
    if v >= 100.0 {
        format!("{v:.0} {}", UNITS[i])
    } else if v >= 10.0 {
        format!("{v:.1} {}", UNITS[i])
    } else {
        format!("{v:.2} {}", UNITS[i])
    }
}

pub fn home() -> PathBuf {
    dirs::home_dir().unwrap_or_else(|| PathBuf::from("."))
}

/// A standard user folder, or ~/<name> when the system doesn't report one (Linux without XDG user folders).
pub fn user_dir(found: Option<PathBuf>, name: &str) -> PathBuf {
    found.unwrap_or_else(|| home().join(name))
}

pub fn days_since(t: Option<SystemTime>) -> f64 {
    t.and_then(|t| SystemTime::now().duration_since(t).ok()).map(|d| d.as_secs_f64() / 86400.0).unwrap_or(99999.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats() {
        assert_eq!(format(512), "512 bytes");
        assert_eq!(format(1_500_000), "1.50 MB");
        assert_eq!(format(24_500_000), "24.5 MB");
        assert_eq!(format(153_300_000), "153 MB");
    }

    #[test]
    fn sizes_follow_platform_hard_link_accounting() {
        let dir = tempfile::tempdir().unwrap();
        let a = dir.path().join("a.bin");
        std::fs::write(&a, vec![1u8; 100_000]).unwrap();
        std::fs::hard_link(&a, dir.path().join("b.bin")).unwrap();
        let one = size(&a, &Links::new());
        assert!(one >= 100_000);
        #[cfg(unix)]
        assert!(size(dir.path(), &Links::new()) < one * 2);
        #[cfg(windows)]
        assert_eq!(size(dir.path(), &Links::new()), one * 2);
    }
}
