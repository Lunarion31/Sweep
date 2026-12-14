//! Generated project folders (node_modules, target, .venv …) that tools rebuild from project files.

use std::path::{Path, PathBuf};
use walkdir::WalkDir;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Project {
    pub path: PathBuf,
    pub kind: &'static str,
}

struct Pattern {
    names: &'static [&'static str],
    /// A file next to the folder that proves it's generated. "*.ext" matches any file with that extension.
    beside: &'static [&'static str],
    /// A file inside the folder that proves it's generated.
    inside: Option<&'static str>,
    kind: &'static str,
}

const PATTERNS: &[Pattern] = &[
    Pattern { names: &["node_modules"], beside: &["package.json"], inside: None, kind: "Node" },
    Pattern { names: &[".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".angular"], beside: &["package.json"], inside: None, kind: "Web" },
    Pattern { names: &["target"], beside: &["Cargo.toml"], inside: None, kind: "Rust" },
    Pattern { names: &[".venv", "venv", "env"], beside: &[], inside: Some("pyvenv.cfg"), kind: "Python" },
    Pattern { names: &["__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox"], beside: &[], inside: None, kind: "Python" },
    Pattern { names: &[".gradle", "build"], beside: &["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], inside: None, kind: "Java" },
    Pattern { names: &["target"], beside: &["pom.xml"], inside: None, kind: "Java" },
    Pattern { names: &["bin", "obj"], beside: &["*.csproj", "*.fsproj", "*.sln"], inside: None, kind: ".NET" },
    Pattern { names: &[".dart_tool", "build"], beside: &["pubspec.yaml"], inside: None, kind: "Flutter" },
    Pattern { names: &["build", "cmake-build-debug", "cmake-build-release"], beside: &["CMakeLists.txt"], inside: None, kind: "C/C++" },
    Pattern { names: &["Library", "Temp", "Obj"], beside: &["ProjectSettings"], inside: None, kind: "Unity" },
    Pattern { names: &["Intermediate", "Binaries", "DerivedDataCache", "Saved"], beside: &["*.uproject"], inside: None, kind: "Unreal" },
    Pattern { names: &[".zig-cache", "zig-out"], beside: &["build.zig"], inside: None, kind: "Zig" },
];

fn has_beside(parent: &Path, wants: &[&str]) -> bool {
    wants.iter().any(|w| {
        if let Some(ext) = w.strip_prefix("*.") {
            std::fs::read_dir(parent).map(|r| {
                r.filter_map(Result::ok).any(|e| e.path().extension().is_some_and(|x| x.eq_ignore_ascii_case(ext)))
            }).unwrap_or(false)
        } else {
            parent.join(w).exists()
        }
    })
}

/// What kind of generated folder `path` is, if any.
pub fn identify(path: &Path) -> Option<&'static str> {
    let name = path.file_name()?.to_str()?;
    let parent = path.parent()?;
    PATTERNS.iter().find(|p| {
        p.names.contains(&name)
            && (p.beside.is_empty() || has_beside(parent, p.beside))
            && p.inside.is_none_or(|f| path.join(f).exists())
            && (!p.beside.is_empty() || p.inside.is_some() || name.starts_with("__") || name.starts_with('.'))
    }).map(|p| p.kind)
}

const SKIP: &[&str] = &[".git", ".hg", ".svn", "AppData", "Library", ".cache", ".local", ".var", "snap", ".Trash", "$Recycle.Bin"];

/// Generated folders anywhere under `root`, without descending into the ones it finds.
pub fn discover(root: &Path) -> Vec<Project> {
    let names: Vec<&str> = PATTERNS.iter().flat_map(|p| p.names.iter().copied()).collect();
    let mut out = Vec::new();
    let mut walk = WalkDir::new(root).follow_links(false).max_depth(10).into_iter();
    while let Some(Ok(entry)) = walk.next() {
        if entry.depth() == 0 || !entry.file_type().is_dir() {
            continue;
        }
        let name = entry.file_name().to_string_lossy();
        if SKIP.contains(&name.as_ref()) || (entry.depth() == 1 && name.starts_with('.') && !names.contains(&name.as_ref())) {
            walk.skip_current_dir();
            continue;
        }
        if names.contains(&name.as_ref()) {
            if let Some(kind) = identify(entry.path()) {
                out.push(Project { path: entry.path().to_path_buf(), kind });
                walk.skip_current_dir();
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_generated_folders_only_beside_their_manifests() {
        let dir = tempfile::tempdir().unwrap();
        let r = dir.path();
        for p in ["web/node_modules/a", "rust/target/debug", "py/.venv", "lonely/target", "dotnet/bin", "web/node_modules/x/node_modules"] {
            std::fs::create_dir_all(r.join(p)).unwrap();
        }
        std::fs::write(r.join("web/package.json"), "{}").unwrap();
        std::fs::write(r.join("rust/Cargo.toml"), "").unwrap();
        std::fs::write(r.join("py/.venv/pyvenv.cfg"), "").unwrap();
        std::fs::write(r.join("dotnet/app.csproj"), "").unwrap();
        let mut found: Vec<String> = discover(r).iter().map(|p| p.path.strip_prefix(r).unwrap().to_string_lossy().replace('\\', "/")).collect();
        found.sort();
        assert_eq!(found, ["dotnet/bin", "py/.venv", "rust/target", "web/node_modules"]);
    }
}
