//! Ask an AI, through the user's own OpenRouter or AI/ML API key.

use std::sync::Mutex;

pub const MODEL: &str = "nvidia/nemotron-3-ultra-550b-a55b";

/// Where requests go. OpenRouter stays the default; the choice is saved only when someone changes it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Provider {
    OpenRouter,
    AimlApi,
}

impl Provider {
    pub const ALL: [Provider; 2] = [Provider::OpenRouter, Provider::AimlApi];

    pub fn name(self) -> &'static str {
        match self {
            Provider::OpenRouter => "OpenRouter",
            Provider::AimlApi => "AI/ML API",
        }
    }

    pub fn url(self) -> &'static str {
        match self {
            Provider::OpenRouter => "https://openrouter.ai/api/v1/chat/completions",
            Provider::AimlApi => "https://api.aimlapi.com/v1/chat/completions",
        }
    }

    pub fn keys_page(self) -> &'static str {
        match self {
            Provider::OpenRouter => "https://openrouter.ai/keys",
            Provider::AimlApi => "https://aimlapi.com/app/keys",
        }
    }

    pub fn hint(self) -> &'static str {
        match self {
            Provider::OpenRouter => "sk-or-…",
            Provider::AimlApi => "AI/ML API key",
        }
    }

    /// Each provider keeps its own key; "OpenRouter" is the name keys were always saved under.
    fn account(self) -> &'static str {
        match self {
            Provider::OpenRouter => "OpenRouter",
            Provider::AimlApi => "AIMLAPI",
        }
    }

    fn id(self) -> &'static str {
        match self {
            Provider::OpenRouter => "openrouter",
            Provider::AimlApi => "aimlapi",
        }
    }

    fn parse(text: &str) -> Provider {
        Provider::ALL.into_iter().find(|p| p.id() == text.trim()).unwrap_or(Provider::OpenRouter)
    }
}

static PROVIDER: Mutex<Option<Provider>> = Mutex::new(None);

fn provider_file() -> std::path::PathBuf {
    crate::data_dir().join("ai-provider")
}

pub fn provider() -> Provider {
    *PROVIDER
        .lock()
        .unwrap()
        .get_or_insert_with(|| std::fs::read_to_string(provider_file()).map(|t| Provider::parse(&t)).unwrap_or(Provider::OpenRouter))
}

pub fn set_provider(p: Provider) {
    let _ = std::fs::write(provider_file(), p.id());
    *PROVIDER.lock().unwrap() = Some(p);
}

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
            Error::Key => return write!(f, "Check your {} API key in Settings.", provider().name()),
            Error::Credits => return write!(f, "Your {} account is out of credits.", provider().name()),
            Error::Limit => return write!(f, "You've reached {}'s request limit. Try again later.", provider().name()),
            Error::Unavailable => "The AI is unavailable. Check your connection and try again.",
            Error::Invalid => "The AI couldn't complete the review. Try again later.",
            Error::Protected => "One of these files is on your Never Touch list.",
        })
    }
}

/// The key lives in Windows Credential Manager or the Secret Service, read once per launch.
pub mod key {
    use super::*;

    /// One cached key per provider, in `Provider::ALL` order.
    static CACHE: Mutex<[Option<Option<String>>; 2]> = Mutex::new([None, None]);

    fn slot(p: Provider) -> usize {
        Provider::ALL.iter().position(|x| *x == p).unwrap_or(0)
    }

    fn entry(p: Provider) -> Result<keyring::Entry, Error> {
        keyring::Entry::new("Sweep", p.account()).map_err(|_| Error::Keyring)
    }

    /// The key for the selected provider.
    pub fn read() -> Result<Option<String>, Error> {
        read_for(provider())
    }

    pub fn read_for(p: Provider) -> Result<Option<String>, Error> {
        let mut cache = CACHE.lock().unwrap();
        if let Some(k) = cache[slot(p)].clone() {
            return Ok(k);
        }
        let key = match entry(p)?.get_password() {
            Ok(k) => Some(k),
            Err(keyring::Error::NoEntry) => None,
            Err(_) => return Err(Error::Keyring),
        };
        cache[slot(p)] = Some(key.clone());
        Ok(key)
    }

    pub fn save(input: &str) -> Result<(), Error> {
        let p = provider();
        let key = input.trim();
        if key.is_empty() || !key.bytes().all(|b| (33..=126).contains(&b)) {
            return Err(Error::Key);
        }
        entry(p)?.set_password(key).map_err(|_| Error::Keyring)?;
        CACHE.lock().unwrap()[slot(p)] = Some(Some(key.to_string()));
        Ok(())
    }

    pub fn remove() -> Result<(), Error> {
        let p = provider();
        match entry(p)?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => {}
            Err(_) => return Err(Error::Keyring),
        }
        CACHE.lock().unwrap()[slot(p)] = Some(None);
        Ok(())
    }
}

/// One request: a system prompt and untrusted facts about `paths`.
pub fn complete(system: &str, facts: &str, paths: &[std::path::PathBuf], max_tokens: u32) -> Result<String, Error> {
    if paths.iter().any(|p| crate::never::excluded(p)) {
        return Err(Error::Protected);
    }
    let p = provider();
    let key = key::read_for(p)?.ok_or(Error::Key)?;
    send(p, p.url(), &key, system, facts, max_tokens)
}

/// The request itself. `url` is the provider's own endpoint outside tests; redirects are never followed,
/// so the key only reaches that host.
fn send(p: Provider, url: &str, key: &str, system: &str, facts: &str, max_tokens: u32) -> Result<String, Error> {
    let agent = ureq::AgentBuilder::new().redirects(0).timeout(std::time::Duration::from_secs(90)).build();
    let body = serde_json::json!({
        "model": MODEL, "stream": false, "max_tokens": max_tokens, "reasoning": {"enabled": false},
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": facts}],
    });
    let mut request = agent.post(url).set("Authorization", &format!("Bearer {key}"));
    if p == Provider::OpenRouter {
        request = request.set("X-Title", "Sweep");
    }
    let response = request.send_json(body);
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;

    /// Answers one request with `reply` and hands back what it received.
    fn serve(reply: String) -> (String, std::sync::mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/v1/chat/completions", listener.local_addr().unwrap());
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let Ok((mut stream, _)) = listener.accept() else { return };
            let mut data = Vec::new();
            let mut buf = [0u8; 4096];
            loop {
                let n = stream.read(&mut buf).unwrap_or(0);
                data.extend_from_slice(&buf[..n]);
                let text = String::from_utf8_lossy(&data).to_string();
                if let Some(end) = text.find("\r\n\r\n") {
                    let length = text[..end]
                        .lines()
                        .find_map(|l| l.to_ascii_lowercase().strip_prefix("content-length:").map(|v| v.trim().parse::<usize>().unwrap_or(0)))
                        .unwrap_or(0);
                    if data.len() >= end + 4 + length {
                        break;
                    }
                }
                if n == 0 {
                    break;
                }
            }
            let _ = stream.write_all(reply.as_bytes());
            let _ = tx.send(String::from_utf8_lossy(&data).to_string());
        });
        (url, rx)
    }

    fn ok(content: &str) -> String {
        let body = serde_json::json!({"choices": [{"message": {"role": "assistant", "content": content}}]}).to_string();
        format!("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len())
    }

    #[test]
    fn openrouter_stays_the_default() {
        assert_eq!(Provider::parse(""), Provider::OpenRouter);
        assert_eq!(Provider::parse("something-else"), Provider::OpenRouter);
        assert_eq!(Provider::parse("aimlapi\n"), Provider::AimlApi);
        assert_eq!(Provider::OpenRouter.account(), "OpenRouter");
        assert_ne!(Provider::AimlApi.account(), Provider::OpenRouter.account());
    }

    #[test]
    fn aimlapi_uses_its_exact_host() {
        assert_eq!(Provider::AimlApi.url(), "https://api.aimlapi.com/v1/chat/completions");
        assert_eq!(Provider::AimlApi.name(), "AI/ML API");
        assert_eq!(Provider::AimlApi.keys_page(), "https://aimlapi.com/app/keys");
    }

    #[test]
    fn aimlapi_request_carries_the_key_and_no_openrouter_header() {
        let (url, rx) = serve(ok("A cache folder."));
        let reply = send(Provider::AimlApi, &url, "test-key", "system", "facts", 50);
        assert_eq!(reply, Ok("A cache folder.".into()));
        let request = rx.recv().unwrap();
        let lower = request.to_ascii_lowercase();
        assert!(request.starts_with("POST /v1/chat/completions "));
        assert!(lower.contains("authorization: bearer test-key"));
        assert!(!lower.contains("x-title"));
        assert!(request.contains(&format!("\"model\":\"{MODEL}\"")));
    }

    #[test]
    fn openrouter_request_is_unchanged() {
        let (url, rx) = serve(ok("Fine."));
        assert_eq!(send(Provider::OpenRouter, &url, "test-key", "s", "f", 50), Ok("Fine.".into()));
        assert!(rx.recv().unwrap().to_ascii_lowercase().contains("x-title: sweep"));
    }

    #[test]
    fn redirects_never_carry_the_key_elsewhere() {
        let other = TcpListener::bind("127.0.0.1:0").unwrap();
        other.set_nonblocking(true).unwrap();
        let location = format!("http://{}/steal", other.local_addr().unwrap());
        let (url, rx) = serve(format!("HTTP/1.1 302 Found\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"));
        let reply = send(Provider::AimlApi, &url, "test-key", "s", "f", 50);
        assert!(reply.is_err());
        assert!(rx.recv().unwrap().to_ascii_lowercase().contains("authorization: bearer test-key"));
        std::thread::sleep(std::time::Duration::from_millis(200));
        assert!(other.accept().is_err(), "the redirect target must never be contacted");
    }
}
