//! Ask an AI, through the user's own OpenRouter key.

use std::sync::Mutex;

pub const MODEL: &str = "nvidia/nemotron-3-ultra-550b-a55b";
const URL: &str = "https://openrouter.ai/api/v1/chat/completions";

#[derive(Debug, Clone, PartialEq)]
pub enum Error {
    Keyring,
    Key,
    Credits,
    Limit,
    Unavailable,
    Invalid,
    Protected,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(match self {
            Error::Keyring => "Couldn't read the saved key from your system's password store.",
            Error::Key => "Check your OpenRouter API key in Settings.",
            Error::Credits => "Your OpenRouter account is out of credits.",
            Error::Limit => "You've reached OpenRouter's request limit. Try again later.",
            Error::Unavailable => "The AI is unavailable. Check your connection and try again.",
            Error::Invalid => "The AI couldn't complete the review. Try again later.",
            Error::Protected => "One of these files is on your Never Touch list.",
        })
    }
}

/// The key lives in Windows Credential Manager or the Secret Service, read once per launch.
pub mod key {
    use super::*;

    static CACHE: Mutex<Option<Option<String>>> = Mutex::new(None);

    fn entry() -> Result<keyring::Entry, Error> {
        keyring::Entry::new("Sweep", "OpenRouter").map_err(|_| Error::Keyring)
    }

    pub fn read() -> Result<Option<String>, Error> {
        let mut cache = CACHE.lock().unwrap();
        if let Some(k) = cache.clone() {
            return Ok(k);
        }
        let key = match entry()?.get_password() {
            Ok(k) => Some(k),
            Err(keyring::Error::NoEntry) => None,
            Err(_) => return Err(Error::Keyring),
        };
        *cache = Some(key.clone());
        Ok(key)
    }

    pub fn save(input: &str) -> Result<(), Error> {
        let key = input.trim();
        if key.is_empty() || !key.bytes().all(|b| (33..=126).contains(&b)) {
            return Err(Error::Key);
        }
        entry()?.set_password(key).map_err(|_| Error::Keyring)?;
        *CACHE.lock().unwrap() = Some(Some(key.to_string()));
        Ok(())
    }

    pub fn remove() -> Result<(), Error> {
        match entry()?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => {}
            Err(_) => return Err(Error::Keyring),
        }
        *CACHE.lock().unwrap() = Some(None);
        Ok(())
    }
}

/// One request: a system prompt and untrusted facts about `paths`.
pub fn complete(system: &str, facts: &str, paths: &[std::path::PathBuf], max_tokens: u32) -> Result<String, Error> {
    if paths.iter().any(|p| crate::never::excluded(p)) {
        return Err(Error::Protected);
    }
    let key = key::read()?.ok_or(Error::Key)?;
    let agent = ureq::AgentBuilder::new().redirects(0).timeout(std::time::Duration::from_secs(90)).build();
    let body = serde_json::json!({
        "model": MODEL, "stream": false, "max_tokens": max_tokens, "reasoning": {"enabled": false},
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": facts}],
    });
    let response = agent
        .post(URL)
        .set("Authorization", &format!("Bearer {key}"))
        .set("X-Title", "Sweep")
        .send_json(body);
    let response = match response {
        Ok(r) => r,
        Err(ureq::Error::Status(401 | 403, _)) => return Err(Error::Key),
        Err(ureq::Error::Status(402, _)) => return Err(Error::Credits),
        Err(ureq::Error::Status(429, _)) => return Err(Error::Limit),
        Err(_) => return Err(Error::Unavailable),
    };
    let value: serde_json::Value = response.into_json().map_err(|_| Error::Invalid)?;
    let text = value["choices"][0]["message"]["content"].as_str().unwrap_or("").trim().to_string();
    if text.is_empty() || text.len() > 20000 || text.contains("<think>") {
        return Err(Error::Invalid);
    }
    Ok(text)
}
