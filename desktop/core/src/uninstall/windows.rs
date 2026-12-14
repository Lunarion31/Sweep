//! Installed programs from the registry's Uninstall keys.

use super::{Program, Remover};
use std::path::PathBuf;
use std::process::Command;
use winreg::enums::*;
use winreg::RegKey;

const KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Uninstall";
const KEY32: &str = r"Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall";

pub fn installed() -> Vec<Program> {
    let mut out = Vec::new();
    for (hive, path) in [(HKEY_CURRENT_USER, KEY), (HKEY_LOCAL_MACHINE, KEY), (HKEY_LOCAL_MACHINE, KEY32)] {
        let Ok(root) = RegKey::predef(hive).open_subkey(path) else { continue };
        for id in root.enum_keys().filter_map(Result::ok) {
            let Ok(k) = root.open_subkey(&id) else { continue };
            let get = |n: &str| k.get_value::<String, _>(n).ok().filter(|s| !s.trim().is_empty());
            let (Some(name), Some(uninstall)) = (get("DisplayName"), get("QuietUninstallString").or_else(|| get("UninstallString"))) else { continue };
            // Updates, drivers and components aren't apps people uninstall.
            if k.get_value::<u32, _>("SystemComponent").unwrap_or(0) == 1 || get("ParentKeyName").is_some()
                || get("ReleaseType").is_some_and(|t| t.contains("Update") || t.contains("Hotfix")) {
                continue;
            }
            let location = get("InstallLocation").map(|s| PathBuf::from(s.trim_matches('"')));
            let publisher = get("Publisher");
            let mut hints = vec![name.clone()];
            if let Some(first) = name.split_whitespace().next() {
                hints.push(first.to_string());
            }
            if let Some(dir) = location.as_ref().and_then(|l| l.file_name()) {
                hints.push(dir.to_string_lossy().into());
            }
            out.push(Program {
                id: format!("{}\\{id}", if hive == HKEY_CURRENT_USER { "HKCU" } else { "HKLM" }),
                name,
                publisher,
                version: get("DisplayVersion"),
                size: k.get_value::<u32, _>("EstimatedSize").ok().map(|kb| kb as u64 * 1024),
                location,
                remover: Remover::Command(uninstall),
                hints,
            });
        }
    }
    out
}

pub fn run(program: &Program) -> Result<(), String> {
    let Remover::Command(cmd) = &program.remover else { return Err("No uninstaller found.".into()) };
    // Uninstall strings are command lines meant for the shell, quoting included.
    use std::os::windows::process::CommandExt;
    let status = Command::new("cmd").raw_arg(format!("/C \"{cmd}\"")).status().map_err(|e| e.to_string())?;
    if status.success() || status.code() == Some(3010) {
        Ok(())
    } else {
        Err(format!("The uninstaller stopped with code {}.", status.code().unwrap_or(-1)))
    }
}
