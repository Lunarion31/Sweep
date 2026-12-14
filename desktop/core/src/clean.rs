//! Clean Up: caches, temp files and generated project folders.

use crate::fs::{self, Links};
use rayon::prelude::*;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use walkdir::WalkDir;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Item {
    pub path: PathBuf,
    pub size: u64,
}

#[derive(Clone, Debug)]
pub struct Category {
    pub id: &'static str,
    pub name: &'static str,
    pub why: &'static str,
    /// Safe categories regrow on their own; the rest are worth a look first.
    pub safe: bool,
    pub items: Vec<Item>,
}

impl Category {
    pub fn total(&self) -> u64 {
        self.items.iter().map(|i| i.size).sum()
    }
}

struct Rule {
    id: &'static str,
    name: &'static str,
    why: &'static str,
    safe: bool,
    collect: fn(&Path) -> Vec<PathBuf>,
}

fn children(dir: PathBuf) -> Vec<PathBuf> {
    std::fs::read_dir(&dir)
        .map(|r| r.filter_map(Result::ok).map(|e| e.path()).collect())
        .unwrap_or_default()
}

fn existing(home: &Path, rels: &[&str]) -> Vec<PathBuf> {
    rels.iter().map(|r| home.join(r)).filter(|p| p.exists()).collect()
}

fn rules() -> Vec<Rule> {
    let mut list = vec![
        Rule {
            id: "dev-caches",
            name: "Developer caches",
            why: "Package managers keep downloads here and fetch them again when needed.",
            safe: true,
            collect: |h| {
                existing(h, &[
                    ".npm/_cacache", ".cache/pip", ".cache/yarn", ".cache/pnpm", ".pnpm-store", ".cargo/registry/cache",
                    ".cache/go-build", ".gradle/caches", ".nuget/packages", ".m2/repository", ".cache/bun",
                    "AppData/Local/npm-cache", "AppData/Local/pip/Cache", "AppData/Local/Yarn/Cache",
                    "AppData/Local/pnpm-cache", "AppData/Local/go-build", "AppData/Local/NuGet/v3-cache",
                ])
            },
        },
        Rule {
            id: "projects",
            name: "Project build folders",
            why: "node_modules, target, .venv and other folders your tools rebuild from the project files.",
            safe: false,
            collect: |h| crate::projects::discover(h).into_iter().map(|p| p.path).collect(),
        },
    ];
    if cfg!(windows) {
        list.extend([
            Rule {
                id: "temp",
                name: "Temporary files",
                why: "Files apps leave in the temp folder. Anything still in use is skipped.",
                safe: true,
                collect: |h| children(h.join("AppData/Local/Temp")),
            },
            Rule {
                id: "browser",
                name: "Browser caches",
                why: "Saved copies of web pages. Browsers download them again as you browse.",
                safe: true,
                collect: |h| {
                    let mut out = existing(h, &[
                        "AppData/Local/Google/Chrome/User Data/Default/Cache",
                        "AppData/Local/Google/Chrome/User Data/Default/Code Cache",
                        "AppData/Local/Microsoft/Edge/User Data/Default/Cache",
                        "AppData/Local/Microsoft/Edge/User Data/Default/Code Cache",
                        "AppData/Local/BraveSoftware/Brave-Browser/User Data/Default/Cache",
                    ]);
                    for profile in children(h.join("AppData/Local/Mozilla/Firefox/Profiles")) {
                        let cache = profile.join("cache2");
                        if cache.exists() {
                            out.push(cache);
                        }
                    }
                    out
                },
            },
            Rule {
                id: "app-caches",
                name: "App caches",
                why: "Caches from chat and media apps. They rebuild when the app needs them.",
                safe: true,
                collect: |h| {
                    existing(h, &[
                        "AppData/Roaming/discord/Cache", "AppData/Roaming/discord/Code Cache",
                        "AppData/Roaming/Slack/Cache", "AppData/Roaming/Slack/Code Cache",
                        "AppData/Roaming/Microsoft/Teams/Cache", "AppData/Local/Spotify/Data",
                        "AppData/Local/Microsoft/Windows/INetCache", "AppData/Local/D3DSCache",
                        "AppData/Local/NVIDIA/DXCache", "AppData/Local/AMD/DxCache",
                    ])
                },
            },
            Rule {
                id: "crash",
                name: "Crash dumps and logs",
                why: "Reports from apps that crashed. Only useful if you're sending them to a developer.",
                safe: true,
                collect: |h| {
                    let mut out = children(h.join("AppData/Local/CrashDumps"));
                    out.extend(existing(h, &["AppData/Local/Microsoft/Windows/WER/ReportArchive"]));
                    out
                },
            },
            Rule {
                id: "thumbs",
                name: "Thumbnail cache",
                why: "Explorer's saved previews. It redraws them when you open a folder.",
                safe: true,
                collect: |h| {
                    children(h.join("AppData/Local/Microsoft/Windows/Explorer"))
                        .into_iter()
                        .filter(|p| fs::name(p).starts_with("thumbcache_"))
                        .collect()
                },
            },
        ]);
    } else {
        list.extend([
            Rule {
                id: "cache",
                name: "App caches",
                why: "Everything in ~/.cache is meant to be disposable. Apps rebuild it when needed.",
                safe: true,
                collect: |h| {
                    children(h.join(".cache"))
                        .into_iter()
                        .filter(|p| !["pip", "yarn", "pnpm", "go-build", "bun"].contains(&fs::name(p).as_str()))
                        .collect()
                },
            },
            Rule {
                id: "browser",
                name: "Browser caches",
                why: "Saved copies of web pages from Flatpak and Snap browsers.",
                safe: true,
                collect: |h| {
                    let mut out = Vec::new();
                    for base in [h.join(".var/app"), h.join("snap")] {
                        for app in children(base) {
                            for sub in [".cache", "cache", "common/.cache"] {
                                let p = app.join(sub);
                                if p.is_dir() {
                                    out.push(p);
                                }
                            }
                        }
                    }
                    out
                },
            },
            Rule {
                id: "trash",
                name: "Trash",
                why: "Files you already deleted. Emptying the Trash frees the space for good.",
                safe: false,
                collect: |h| children(h.join(".local/share/Trash/files")),
            },
            Rule {
                id: "logs",
                name: "Crash reports and logs",
                why: "Logs and crash reports from your apps.",
                safe: true,
                collect: |h| existing(h, &[".xsession-errors.old", ".local/share/xorg", ".local/state/wireplumber"]),
            },
        ]);
    }
    list
}

/// Runs every rule and measures what it finds.
pub fn scan(stop: &AtomicBool) -> Vec<Category> {
    let home = fs::home();
    rules()
        .into_par_iter()
        .map(|rule| {
            let links = Links::new();
            let mut items: Vec<Item> = (rule.collect)(&home)
                .into_iter()
                .filter(|p| !crate::never::excluded(p))
                .map(|p| Item { size: fs::size_until(&p, &links, stop), path: p })
                .filter(|i| i.size > 0)
                .collect();
            items.sort_by(|a, b| b.size.cmp(&a.size));
            Category { id: rule.id, name: rule.name, why: rule.why, safe: rule.safe, items }
        })
        .filter(|c| !c.items.is_empty())
        .collect()
}

/// Used by tests and the project scan: the size of everything under `dir`.
pub fn total(dir: &Path) -> u64 {
    WalkDir::new(dir).into_iter().filter_map(Result::ok).filter_map(|e| e.metadata().ok()).map(|m| fs::allocated(&m)).sum()
}
