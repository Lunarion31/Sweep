//! Uninstall Apps: list installed programs, run their own uninstaller, then clear what they leave behind.

use crate::fs::{self, Links};
use std::path::{Path, PathBuf};

#[cfg(windows)]
mod windows;
#[cfg(all(unix, not(target_os = "macos")))]
mod linux;

/// How a program is removed.
#[derive(Clone, Debug, PartialEq)]
pub enum Remover {
    /// A command line from the registry (Windows).
    Command(String),
    Flatpak { id: String, user: bool },
    Snap(String),
    /// A distro package: apt, dnf, zypper or pacman.
    Package { manager: &'static str, name: String },
    /// A standalone file, such as an AppImage, that's removed by moving it to the Trash.
    File(PathBuf),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Program {
    pub id: String,
    pub name: String,
    pub publisher: Option<String>,
    pub version: Option<String>,
    pub size: Option<u64>,
    pub location: Option<PathBuf>,
    pub remover: Remover,
    /// Names its data folders are likely to use, lowercase.
    pub hints: Vec<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Leftover {
    pub path: PathBuf,
    pub kind: &'static str,
    pub size: u64,
}

/// Installed programs, sorted by name.
pub fn installed() -> Vec<Program> {
    #[cfg(windows)]
    let mut list = windows::installed();
    #[cfg(all(unix, not(target_os = "macos")))]
    let mut list = linux::installed();
    #[cfg(target_os = "macos")]
    let mut list: Vec<Program> = Vec::new();
    list.sort_by_key(|p| p.name.to_lowercase());
    list.dedup_by(|a, b| a.id == b.id);
    list
}

/// Runs the program's own uninstaller and waits for it. Returns an error message if it failed.
pub fn run(program: &Program) -> Result<(), String> {
    #[cfg(windows)]
    return windows::run(program);
    #[cfg(all(unix, not(target_os = "macos")))]
    return linux::run(program);
    #[cfg(target_os = "macos")]
    {
        let _ = program;
        Err("Use Sweep for Mac to uninstall apps on this computer.".into())
    }
}

/// Whether the program is still installed after its uninstaller ran.
pub fn still_installed(program: &Program) -> bool {
    if let Remover::File(p) = &program.remover {
        return p.exists();
    }
    installed().iter().any(|p| p.id == program.id)
}

/// Where apps keep per-user data, and what to call it.
fn places() -> Vec<(PathBuf, &'static str)> {
    let h = fs::home();
    if cfg!(windows) {
        vec![
            (h.join("AppData/Roaming"), "App data"),
            (h.join("AppData/Local"), "Local data"),
            (h.join("AppData/LocalLow"), "Local data"),
            (h.join("AppData/Local/Programs"), "Program files"),
            (h.join("AppData/Local/Packages"), "Store app data"),
        ]
    } else {
        vec![
            (h.join(".config"), "Settings"),
            (h.join(".cache"), "Cache"),
            (h.join(".local/share"), "App data"),
            (h.join(".local/state"), "App state"),
            (h.join(".var/app"), "Flatpak data"),
            (h.join("snap"), "Snap data"),
        ]
    }
}

/// Normalises a name for matching: lowercase without spaces, dashes or dots.
pub fn squash(s: &str) -> String {
    s.to_lowercase().chars().filter(|c| c.is_alphanumeric()).collect()
}

const GENERIC: &[&str] = &["microsoft", "google", "apps", "app", "data", "cache", "temp", "programs", "packages", "common",
    "windows", "update", "updates", "local", "roaming", "share", "applications", "icons", "fonts", "mime", "systemd", "user", "users"];

/// Whether a folder name in a data location belongs to the program.
pub fn matches(folder: &str, program: &Program) -> bool {
    let f = squash(folder);
    if f.len() < 3 || GENERIC.contains(&f.as_str()) {
        return false;
    }
    // Store apps: "<Publisher>.<App>_<hash>".
    let store = folder.split('_').next().map(squash).unwrap_or_default();
    program.hints.iter().map(|h| squash(h)).filter(|h| h.len() >= 3 && !GENERIC.contains(&h.as_str())).any(|h| f == h || store == h)
}

/// The program's folders in the user's data locations. A publisher folder is included
/// only when it holds nothing but this program.
pub fn leftovers(program: &Program) -> Vec<Leftover> {
    let links = Links::new();
    let mut out = Vec::new();
    for (dir, kind) in places() {
        let Ok(read) = std::fs::read_dir(&dir) else { continue };
        for entry in read.filter_map(Result::ok) {
            let path = entry.path();
            let name = fs::name(&path);
            let hit = matches(&name, program) || program.publisher.as_ref().is_some_and(|p| {
                squash(p) == squash(&name) && only_child_matches(&path, program)
            });
            if hit && !crate::history::protected(&path) && program.location.as_ref() != Some(&path) {
                out.push(Leftover { size: fs::size(&path, &links), path, kind });
            }
        }
    }
    out.sort_by(|a, b| b.size.cmp(&a.size));
    out
}

fn only_child_matches(dir: &Path, program: &Program) -> bool {
    let kids: Vec<String> = std::fs::read_dir(dir).map(|r| r.filter_map(Result::ok).map(|e| fs::name(&e.path())).collect()).unwrap_or_default();
    kids.len() == 1 && matches(&kids[0], program)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn program(name: &str, hints: &[&str]) -> Program {
        Program {
            id: name.into(), name: name.into(), publisher: None, version: None, size: None, location: None,
            remover: Remover::Command(String::new()), hints: hints.iter().map(|s| s.to_string()).collect(),
        }
    }

    #[test]
    fn matching() {
        let discord = program("Discord", &["Discord", "discord"]);
        assert!(matches("discord", &discord));
        assert!(matches("Discord", &discord));
        assert!(!matches("discordcanary", &discord));
        let spotify = program("Spotify", &["Spotify", "SpotifyAB.SpotifyMusic"]);
        assert!(matches("SpotifyAB.SpotifyMusic_zpdnekdrzrea0", &spotify));
        assert!(!matches("Microsoft", &program("Microsoft Teams", &["Microsoft", "Teams"])));
        assert!(matches("com.obsproject.Studio", &program("OBS", &["com.obsproject.Studio"])));
    }
}
