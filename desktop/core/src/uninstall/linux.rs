//! Installed apps on Linux: Flatpak, Snap, distro packages that ship a launcher, and AppImages.

use super::{Program, Remover};
use std::collections::HashSet;
use std::path::Path;
use std::process::Command;

fn output(cmd: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(cmd).args(args).output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

fn has(cmd: &str) -> bool {
    std::env::var_os("PATH").is_some_and(|p| std::env::split_paths(&p).any(|d| d.join(cmd).is_file()))
}

/// Reads Name= and Exec= from a .desktop file, skipping hidden and NoDisplay entries.
fn desktop_entry(path: &Path) -> Option<(String, String)> {
    let text = std::fs::read_to_string(path).ok()?;
    let mut name = None;
    let mut exec = None;
    let mut in_main = false;
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            in_main = line == "[Desktop Entry]";
            continue;
        }
        if !in_main {
            continue;
        }
        if let Some(v) = line.strip_prefix("Name=") { name.get_or_insert(v.to_string()); }
        if let Some(v) = line.strip_prefix("Exec=") { exec.get_or_insert(v.to_string()); }
        if line == "NoDisplay=true" || line == "Hidden=true" { return None; }
    }
    Some((name?, exec.unwrap_or_default()))
}

fn flatpaks() -> Vec<Program> {
    if !has("flatpak") {
        return Vec::new();
    }
    let mut out = Vec::new();
    for (scope, user) in [("--user", true), ("--system", false)] {
        let Some(text) = output("flatpak", &["list", "--app", scope, "--columns=application,name,version,size"]) else { continue };
        for line in text.lines() {
            let cols: Vec<&str> = line.split('\t').collect();
            let [id, name, ..] = cols[..] else { continue };
            out.push(Program {
                id: format!("flatpak:{id}"),
                name: name.to_string(),
                publisher: None,
                version: cols.get(2).filter(|v| !v.is_empty()).map(|v| v.to_string()),
                size: None,
                location: None,
                remover: Remover::Flatpak { id: id.to_string(), user },
                hints: vec![id.to_string(), name.to_string()],
            });
        }
    }
    out
}

fn snaps() -> Vec<Program> {
    if !has("snap") {
        return Vec::new();
    }
    let core = ["core", "core18", "core20", "core22", "core24", "snapd", "bare", "gtk-common-themes", "gnome-3-38-2004", "gnome-42-2204", "gnome-46-2404"];
    output("snap", &["list"]).unwrap_or_default().lines().skip(1).filter_map(|line| {
        let cols: Vec<&str> = line.split_whitespace().collect();
        let name = *cols.first()?;
        (!core.contains(&name) && !name.starts_with("gnome-") && !name.starts_with("kde-") && !name.starts_with("mesa-")).then(|| Program {
            id: format!("snap:{name}"),
            name: name.to_string(),
            publisher: cols.get(4).map(|s| s.trim_end_matches('✓').to_string()),
            version: cols.get(1).map(|s| s.to_string()),
            size: None,
            location: None,
            remover: Remover::Snap(name.to_string()),
            hints: vec![name.to_string()],
        })
    }).collect()
}

fn manager() -> Option<(&'static str, &'static str)> {
    // (owner query tool, package manager)
    if has("dpkg") && has("apt-get") { Some(("dpkg", "apt")) }
    else if has("rpm") && has("dnf") { Some(("rpm", "dnf")) }
    else if has("rpm") && has("zypper") { Some(("rpm", "zypper")) }
    else if has("pacman") { Some(("pacman", "pacman")) }
    else { None }
}

fn owner(tool: &str, file: &Path) -> Option<String> {
    let f = file.to_str()?;
    let text = match tool {
        "dpkg" => output("dpkg", &["-S", f])?.split(':').next()?.trim().to_string(),
        "rpm" => output("rpm", &["-qf", "--qf", "%{NAME}", f])?.trim().to_string(),
        "pacman" => output("pacman", &["-Qoq", f])?.trim().to_string(),
        _ => return None,
    };
    (!text.is_empty() && !text.contains(' ')).then_some(text)
}

/// Packages that put a launcher in the app menu: the apps people think of as installed.
fn packages() -> Vec<Program> {
    let Some((tool, manager)) = manager() else { return Vec::new() };
    let base: HashSet<&str> = ["gnome-control-center", "nautilus", "systemsettings", "dolphin", "konsole", "gnome-terminal", "xterm",
        "yelp", "gnome-shell", "plasma-workspace", "software-properties-gtk", "update-manager", "gnome-software", "discover"].into();
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for dir in ["/usr/share/applications", "/usr/local/share/applications"] {
        let Ok(read) = std::fs::read_dir(dir) else { continue };
        for e in read.filter_map(Result::ok) {
            let path = e.path();
            if path.extension().is_none_or(|x| x != "desktop") { continue; }
            let Some((name, exec)) = desktop_entry(&path) else { continue };
            let Some(pkg) = owner(tool, &path) else { continue };
            if base.contains(pkg.as_str()) || !seen.insert(pkg.clone()) { continue; }
            let stem = path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            let bin = exec.split_whitespace().next().map(|b| Path::new(b).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()).unwrap_or_default();
            out.push(Program {
                id: format!("{manager}:{pkg}"),
                name,
                publisher: None,
                version: None,
                size: None,
                location: None,
                remover: Remover::Package { manager, name: pkg.clone() },
                hints: vec![pkg, stem, bin],
            });
        }
    }
    out
}

/// AppImages in the usual places.
fn appimages() -> Vec<Program> {
    let home = crate::fs::home();
    [home.join("Applications"), home.join("AppImages"), home.join(".local/bin"), home.join("Downloads")]
        .iter()
        .filter_map(|d| std::fs::read_dir(d).ok())
        .flat_map(|r| r.filter_map(Result::ok).map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("appimage")))
        .map(|p| {
            let stem = p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            let name = stem.split(['-', '_']).next().unwrap_or(&stem).to_string();
            Program {
                id: format!("appimage:{}", p.display()),
                name: name.clone(),
                publisher: None,
                version: None,
                size: std::fs::metadata(&p).ok().map(|m| m.len()),
                location: Some(p.clone()),
                remover: Remover::File(p),
                hints: vec![name],
            }
        })
        .collect()
}

pub fn installed() -> Vec<Program> {
    let mut all = flatpaks();
    all.extend(snaps());
    all.extend(packages());
    all.extend(appimages());
    all
}

fn status(cmd: &mut Command) -> Result<(), String> {
    let out = cmd.output().map_err(|e| e.to_string())?;
    if out.status.success() {
        Ok(())
    } else if out.status.code() == Some(126) || out.status.code() == Some(127) {
        Err("Authentication was cancelled.".into())
    } else {
        let msg = String::from_utf8_lossy(&out.stderr);
        Err(msg.lines().last().unwrap_or("The uninstall failed.").to_string())
    }
}

pub fn run(program: &Program) -> Result<(), String> {
    match &program.remover {
        Remover::Flatpak { id, user } => {
            status(Command::new("flatpak").args(["uninstall", "-y", "--noninteractive", if *user { "--user" } else { "--system" }, id]))
        }
        // Root operations go through pkexec, which shows the desktop's own password prompt.
        Remover::Snap(name) => status(Command::new("pkexec").args(["snap", "remove", name])),
        Remover::Package { manager, name } => {
            let args: Vec<&str> = match *manager {
                "apt" => vec!["apt-get", "remove", "-y", name],
                "dnf" => vec!["dnf", "remove", "-y", name],
                "zypper" => vec!["zypper", "--non-interactive", "remove", name],
                _ => vec!["pacman", "-R", "--noconfirm", name],
            };
            status(Command::new("pkexec").args(args))
        }
        Remover::File(path) => trash::delete(path).map_err(|e| e.to_string()),
        Remover::Command(_) => Err("Not supported on Linux.".into()),
    }
}

