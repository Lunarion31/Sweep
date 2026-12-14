//! Large Files and Duplicates.

use crate::fs::{self, Found};
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

/// Folders Large Files never enters: app data, caches and system folders.
fn skip_for_large(path: &Path, depth: usize) -> bool {
    let name = fs::name(path);
    if depth == 1 && name.starts_with('.') {
        return true;
    }
    ["AppData", "Library", ".git", "node_modules", "$Recycle.Bin", ".Trash"].contains(&name.as_str())
}

pub fn large(min: u64, stop: &AtomicBool, progress: impl FnMut(usize)) -> Vec<Found> {
    let mut found = fs::files(&[fs::home()], min, &skip_for_large, stop, progress);
    found.retain(|f| !crate::never::excluded(&f.path));
    found.sort_by(|a, b| b.size.cmp(&a.size));
    found.truncate(500);
    found
}

#[derive(Clone, Debug)]
pub struct Group {
    pub len: u64,
    pub files: Vec<Found>,
}

pub fn duplicate_roots() -> Vec<PathBuf> {
    [fs::user_dir(dirs::download_dir(), "Downloads"), fs::user_dir(dirs::document_dir(), "Documents"), fs::user_dir(dirs::desktop_dir(), "Desktop"), fs::user_dir(dirs::picture_dir(), "Pictures"), fs::user_dir(dirs::video_dir(), "Videos"), fs::user_dir(dirs::audio_dir(), "Music")]
        .into_iter()
        .filter(|p| p.is_dir())
        .collect()
}

fn hash(path: &Path, limit: Option<u64>) -> Option<blake3::Hash> {
    let file = std::fs::File::open(path).ok()?;
    let mut hasher = blake3::Hasher::new();
    let mut reader: Box<dyn Read> = match limit {
        Some(n) => Box::new(file.take(n)),
        None => Box::new(file),
    };
    std::io::copy(&mut reader, &mut hasher).ok()?;
    Some(hasher.finalize())
}

/// Files with identical contents: grouped by length, then by the first 64 KB, then by the whole file.
pub fn duplicates(roots: &[PathBuf], min: u64, stop: &AtomicBool, mut status: impl FnMut(String)) -> Vec<Group> {
    use rayon::prelude::*;
    let skip = |p: &Path, _: usize| {
        let n = fs::name(p);
        n.starts_with('.') || ["node_modules", "AppData", "Library"].contains(&n.as_str())
    };
    let files = fs::files(roots, min, &skip, stop, |n| status(format!("Read {n} files")));
    let mut by_len: HashMap<u64, Vec<Found>> = HashMap::new();
    for f in files {
        if !crate::never::excluded(&f.path) {
            by_len.entry(f.len).or_default().push(f);
        }
    }
    let candidates: Vec<Vec<Found>> = by_len.into_values().filter(|v| v.len() > 1).collect();
    status(format!("Comparing {} files", candidates.iter().map(Vec::len).sum::<usize>()));
    let mut groups: Vec<Group> = candidates
        .into_par_iter()
        .flat_map(|same_len| {
            if stop.load(Ordering::Relaxed) {
                return Vec::new();
            }
            let mut by_head: HashMap<blake3::Hash, Vec<Found>> = HashMap::new();
            for f in same_len {
                if let Some(h) = hash(&f.path, Some(65536)) {
                    by_head.entry(h).or_default().push(f);
                }
            }
            let mut out = Vec::new();
            for (_, same_head) in by_head.into_iter().filter(|(_, v)| v.len() > 1) {
                let mut by_full: HashMap<blake3::Hash, Vec<Found>> = HashMap::new();
                for f in same_head {
                    let full = if f.len <= 65536 { hash(&f.path, Some(65536)) } else { hash(&f.path, None) };
                    if let Some(h) = full {
                        by_full.entry(h).or_default().push(f);
                    }
                }
                out.extend(by_full.into_values().filter(|v| v.len() > 1).map(|mut files| {
                    files.sort_by_key(|f| f.modified);
                    Group { len: files[0].len, files }
                }));
            }
            out
        })
        .collect();
    groups.sort_by(|a, b| (b.len * (b.files.len() as u64 - 1)).cmp(&(a.len * (a.files.len() as u64 - 1))));
    groups
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_identical_files_only() {
        let dir = tempfile::tempdir().unwrap();
        let r = dir.path();
        let data: Vec<u8> = (0..200_000u32).map(|i| (i % 251) as u8).collect();
        std::fs::write(r.join("a.bin"), &data).unwrap();
        std::fs::write(r.join("b.bin"), &data).unwrap();
        let mut other = data.clone();
        *other.last_mut().unwrap() ^= 1;
        std::fs::write(r.join("c.bin"), &other).unwrap();
        let groups = duplicates(&[r.to_path_buf()], 1, &AtomicBool::new(false), |_| {});
        assert_eq!(groups.len(), 1);
        assert_eq!(groups[0].files.len(), 2);
    }
}
