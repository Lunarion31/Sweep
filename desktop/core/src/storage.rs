//! Read-only folder sizes and the volume containing Home.
use crate::fs::{self, Links};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use walkdir::WalkDir;

#[derive(Clone, Copy, Debug)]
pub struct Disk {
    pub total: u64,
    pub free: u64,
}
impl Disk {
    pub fn used(self) -> u64 {
        self.total.saturating_sub(self.free)
    }
}
#[cfg(unix)]
pub fn disk(path: &Path) -> Option<Disk> {
    let info = rustix::fs::statvfs(path).ok()?;
    let block = info.f_frsize as u64;
    let total = block.checked_mul(info.f_blocks as u64)?;
    (total > 0).then_some(Disk {
        total,
        free: block.saturating_mul(info.f_bfree as u64),
    })
}
#[cfg(windows)]
pub fn disk(path: &Path) -> Option<Disk> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
    let name: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
    let (mut free, mut total) = (0, 0);
    // The directory is nul-terminated and both outputs live through the call.
    let ok = unsafe { GetDiskFreeSpaceExW(name.as_ptr(), &mut free, &mut total, std::ptr::null_mut()) };
    (ok != 0 && total > 0).then_some(Disk { total, free })
}
#[derive(Debug)]
pub struct Entry {
    pub path: PathBuf,
    pub bytes: u64,
    pub folder: bool,
}
#[derive(Debug, Default)]
pub struct Listing {
    pub path: PathBuf,
    pub entries: Vec<Entry>,
    pub groups: [Group; CATEGORIES.len()],
    pub partial: bool,
    pub total: u64,
}

// Keep this order in sync with the legend and its icon strip.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Category {
    Apps,
    Data,
    Developer,
    Documents,
    Photos,
    Movies,
    Music,
    Caches,
    Downloads,
    Mail,
    Trash,
    Other,
}
use Category::*;
pub const CATEGORIES: [Category; 12] = [
    Apps, Data, Developer, Documents, Photos, Movies, Music, Caches, Downloads, Mail, Trash, Other,
];

#[derive(Debug, Default)]
pub struct Group {
    pub partial: bool,
    pub bytes: u64,
    pub items: Vec<Entry>,
}

// Split only container directories. A subtree belongs to exactly one row,
// even when the map shows its parent as a single tile.
fn category(path: &Path) -> Option<Category> {
    let key = path.to_string_lossy().replace('\\', "/").to_lowercase();
    Some(match key.as_str() {
        "library" | "appdata" | "appdata/local" | ".local" | ".local/share" => return None,
        "applications"
        | "apps"
        | ".local/bin"
        | ".local/share/applications"
        | ".local/share/flatpak"
        | "appdata/local/programs" => Apps,
        "library/developer" | "developer" | "projects" | "source" | "go" | ".rustup" | ".cargo" | ".gradle"
        | ".npm" | ".nuget" | ".m2" => Developer,
        "pictures" | "photos" => Photos,
        "movies" | "videos" => Movies,
        "music" => Music,
        "downloads" => Downloads,
        ".cache" | "library/caches" | "appdata/local/temp" | "appdata/local/cache" => Caches,
        "library/mail"
        | "library/messages"
        | ".thunderbird"
        | ".local/share/evolution"
        | "appdata/roaming/thunderbird" => Mail,
        ".trash" | ".local/share/trash" | "$recycle.bin" => Trash,
        ".config"
        | ".var"
        | "snap"
        | "library/application support"
        | "library/containers"
        | "library/group containers" => Data,
        _ if key.starts_with("appdata/") || key.starts_with(".local/") => Data,
        _ if key.starts_with("library/") || key.starts_with('.') => Other,
        _ => Documents,
    })
}

#[derive(Default)]
struct Owner {
    depth: usize,
    group: Option<Category>,
}
impl Owner {
    fn add(&mut self, list: &mut Listing, e: &walkdir::DirEntry, bytes: u64) {
        if self.group.is_none() || e.depth() <= self.depth {
            self.depth = e.depth();
            self.group = category(e.path().strip_prefix(&list.path).unwrap());
            if let Some(kind) = self.group {
                list.groups[kind as usize].items.push(Entry {
                    path: e.path().to_owned(),
                    bytes: 0,
                    folder: e.file_type().is_dir(),
                });
            }
        }
        if let Some(kind) = self.group {
            let group = &mut list.groups[kind as usize];
            group.bytes += bytes;
            group.items.last_mut().unwrap().bytes += bytes;
        } else {
            list.groups[Other as usize].bytes += bytes;
        }
    }
}

fn mark_partial(result: &mut Listing, path: Option<&Path>) {
    result.partial = true;
    if let Some(relative) = path.and_then(|p| p.strip_prefix(&result.path).ok()) {
        // A failure inside an already assigned subtree belongs to its first category root.
        if let Some(kind) = relative
            .ancestors()
            .filter(|p| !p.as_os_str().is_empty())
            .filter_map(category)
            .last()
        {
            result.groups[kind as usize].partial = true;
        }
    }
}
pub type Totals = [u64; CATEGORIES.len()];
pub fn list(path: PathBuf, stop: &AtomicBool, progress: impl FnMut(Totals)) -> Listing {
    let group_home = path == fs::home();
    scan(path, stop, group_home, progress)
}
fn scan(path: PathBuf, stop: &AtomicBool, group_home: bool, mut progress: impl FnMut(Totals)) -> Listing {
    let mut last = std::time::Instant::now();
    let mut result = Listing {
        path: path.clone(),
        ..Default::default()
    };
    let mut owner = Owner::default();
    let links = Links::new();
    let excluded = crate::never::paths();
    let walk = WalkDir::new(path)
        .follow_root_links(false)
        .same_file_system(true)
        .into_iter()
        .filter_entry(|e| {
            #[cfg(windows)]
            if e.file_type().is_dir() {
                use std::os::windows::fs::MetadataExt;
                // Junctions can lead outside Home or loop back into an ancestor.
                if !e.metadata().is_ok_and(|m| m.file_attributes() & 0x400 == 0) {
                    return false;
                }
            }
            !e.file_type().is_symlink() && !excluded.iter().any(|p| e.path().starts_with(p))
        });
    for (index, item) in walk.enumerate() {
        if stop.load(Ordering::Relaxed) {
            break;
        }
        if group_home && index % 1024 == 0 && last.elapsed().as_millis() >= 300 {
            progress(CATEGORIES.map(|kind| result.groups[kind as usize].bytes));
            last = std::time::Instant::now();
        }
        let e = match item {
            Ok(e) => e,
            Err(error) => {
                mark_partial(&mut result, error.path());
                continue;
            }
        };
        if e.depth() == 0 {
            continue;
        }
        if e.depth() == 1 {
            result.entries.push(Entry {
                path: e.path().to_owned(),
                bytes: 0,
                folder: e.file_type().is_dir(),
            });
        }
        let size = match e.metadata() {
            Ok(meta) if links.claim(&meta) => fs::allocated(&meta),
            Ok(_) => 0,
            Err(_) => {
                mark_partial(&mut result, Some(e.path()));
                0
            }
        };
        if group_home {
            owner.add(&mut result, &e, size);
        }
        result.total += size;
        if let Some(top) = result.entries.last_mut() {
            top.bytes += size;
        }
    }
    for group in &mut result.groups {
        group.items.retain(|item| item.bytes > 0);
        group.items.sort_by_key(|item| std::cmp::Reverse(item.bytes));
    }
    result.entries.retain(|e| e.bytes > 0);
    result.entries.sort_by_key(|e| std::cmp::Reverse(e.bytes));
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inaccessible_children_mark_their_category() {
        let mut list = Listing {
            path: "home".into(),
            ..Default::default()
        };
        mark_partial(&mut list, Some(Path::new("home/Library/Caches/test")));
        assert!(list.groups[Caches as usize].partial);
        assert!(!list.groups[Documents as usize].partial);
    }
    #[test]
    fn groups_count_nested_folders_once() {
        let dir = tempfile::tempdir().unwrap();
        for sub in [
            ".local/share/Trash/files",
            "AppData/Local/Programs",
            "Library/Caches",
            "Projects/Studio",
            "Downloads",
            "Pictures",
            "AppData/Local/Other",
        ] {
            let path = dir.path().join(sub);
            std::fs::create_dir_all(&path).unwrap();
            std::fs::write(path.join("data"), vec![1; 5000]).unwrap();
        }
        let data = scan(dir.path().into(), &AtomicBool::new(false), true, |_| {});
        for kind in [Trash, Apps, Caches, Developer, Downloads, Photos, Data] {
            assert_eq!(data.groups[kind as usize].items.len(), 1, "{kind:?}");
            assert!(data.groups[kind as usize].bytes >= 5000);
        }
        assert_eq!(data.groups.iter().map(|g| g.bytes).sum::<u64>(), data.total);
    }
    #[test]
    fn sizes_match_direct_children() {
        let dir = tempfile::tempdir().unwrap();
        let sub = dir.path().join("sub");
        std::fs::create_dir(&sub).unwrap();
        std::fs::write(sub.join("data"), vec![2; 50000]).unwrap();
        std::fs::write(dir.path().join("small"), b"x").unwrap();
        #[cfg(unix)]
        std::os::unix::fs::symlink(&sub, dir.path().join("alias")).unwrap();
        let data = list(dir.path().into(), &AtomicBool::new(false), |_| {});
        assert_eq!(data.entries.len(), 2);
        assert_eq!(data.entries[0].path, sub);
        assert_eq!(data.total, data.entries.iter().map(|e| e.bytes).sum::<u64>());
        assert!(disk(dir.path()).unwrap().total > 0);
    }
}
