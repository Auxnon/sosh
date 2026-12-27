//! What survives a restart: the server's address and each server's session, in
//! the user's config folder (`~/.config/sosh/session.json` on Linux), only
//! readable by them. `SOSH_CONFIG` points it elsewhere (for trying things
//! out).

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;

pub const DEFAULT_SERVER: &str = "https://sosh.makeavoy.com";
/// The ones the picker always has, and what it calls them.
pub const SERVERS: [(&str, &str); 2] = [("sosh", DEFAULT_SERVER), ("sosh test", "https://sosh-test.makeavoy.com")];

#[derive(Serialize, Deserialize, Default, Clone)]
pub struct Saved {
    pub server: Option<String>,
    /// Our session on `server`.
    pub token: Option<String>,
    /// Every other server we've used, with our session there if there's one:
    /// a session is only ever sent to the server it came from.
    #[serde(default)]
    pub others: BTreeMap<String, Option<String>>,
}

/// An address as typed, made whole: `https://` unless it says otherwise or
/// is this machine or a bare IP address. None if it isn't one.
pub fn address(typed: &str) -> Option<String> {
    let t = typed.trim().trim_end_matches('/');
    let (scheme, host) = match t.split_once("://") {
        Some((s, h)) => (s.to_lowercase(), h),
        None => {
            let name = t.split(':').next().unwrap_or("");
            let near = name == "localhost" || name.parse::<std::net::Ipv4Addr>().is_ok();
            (if near { "http" } else { "https" }.to_owned(), t)
        }
    };
    let ok = matches!(scheme.as_str(), "http" | "https") && !host.is_empty() && !host.contains(|c: char| c.is_whitespace() || "/?#@".contains(c));
    let port = host.split_once(':').is_none_or(|(_, p)| p.parse::<u16>().is_ok());
    (ok && port).then(|| format!("{scheme}://{}", host.to_lowercase()))
}

fn dir() -> PathBuf {
    if let Some(d) = std::env::var_os("SOSH_CONFIG") {
        return PathBuf::from(d);
    }
    #[cfg(target_os = "macos")]
    let base = std::env::var_os("HOME").map(|h| PathBuf::from(h).join("Library/Application Support"));
    #[cfg(target_os = "windows")]
    let base = std::env::var_os("APPDATA").map(PathBuf::from);
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    let base = std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")));
    base.unwrap_or_else(|| PathBuf::from(".")).join("sosh")
}

impl Saved {
    pub fn load() -> Saved {
        std::fs::read(dir().join("session.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
    }

    pub fn save(&self) {
        let d = dir();
        if std::fs::create_dir_all(&d).is_err() {
            return;
        }
        let path = d.join("session.json");
        let Ok(text) = serde_json::to_vec_pretty(self) else { return };
        let tmp = d.join("session.json.new");
        if std::fs::write(&tmp, text).is_ok() {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600));
            }
            let _ = std::fs::rename(&tmp, &path);
        }
    }

    /// Move to `server`, putting this one's session away and taking up that
    /// one's, if we have one.
    pub fn switch(&mut self, server: &str) {
        let was = self.server_or_default();
        if was == server {
            return;
        }
        let token = self.token.take();
        self.others.insert(was, token);
        self.token = self.others.remove(server).flatten();
        self.server = Some(server.to_owned());
    }

    /// The picker's list: name, address, and whether we're signed in there.
    pub fn servers(&self) -> Vec<(String, String, bool)> {
        let here = self.server_or_default();
        let mut all: Vec<(String, String)> = SERVERS.iter().map(|(n, u)| (n.to_string(), u.to_string())).collect();
        for u in std::iter::once(&here).chain(self.others.keys()) {
            if !all.iter().any(|a| a.1 == *u) {
                all.push((u.split("://").nth(1).unwrap_or(u).to_owned(), u.clone()));
            }
        }
        let signed_in = |u: &str| if u == here { self.token.is_some() } else { matches!(self.others.get(u), Some(Some(_))) };
        all.into_iter().map(|(n, u)| (n, u.clone(), signed_in(&u))).collect()
    }

    pub fn server_or_default(&self) -> String {
        self.server.clone().unwrap_or_else(|| DEFAULT_SERVER.to_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_server_keeps_its_own_session() {
        // as an older app left it
        let mut s: Saved = serde_json::from_str(r#"{"server":null,"token":"live"}"#).unwrap();
        s.switch(SERVERS[1].1);
        assert_eq!(s.token, None);
        s.token = Some("test".into());
        s.switch("http://localhost:4000");
        assert_eq!(s.token, None);
        assert_eq!(s.servers().iter().map(|x| (x.0.as_str(), x.2)).collect::<Vec<_>>(), [("sosh", true), ("sosh test", true), ("localhost:4000", false)]);
        s.switch(DEFAULT_SERVER);
        s.switch(DEFAULT_SERVER);
        assert_eq!(s.token.as_deref(), Some("live"));
        s.switch(SERVERS[1].1);
        assert_eq!(s.token.as_deref(), Some("test"));
        // the ones without a session are still listed
        assert!(s.servers().iter().any(|x| x.1 == "http://localhost:4000"));
    }

    #[test]
    fn addresses() {
        assert_eq!(address(" Sosh-Test.makeavoy.com/ ").as_deref(), Some("https://sosh-test.makeavoy.com"));
        assert_eq!(address("localhost:4000").as_deref(), Some("http://localhost:4000"));
        assert_eq!(address("192.168.1.4:4000").as_deref(), Some("http://192.168.1.4:4000"));
        assert_eq!(address("http://x.org").as_deref(), Some("http://x.org"));
        for bad in ["", "  ", "ftp://x", "https://", "a b", "https://x/y", "https://me@x"] {
            assert_eq!(address(bad), None, "{bad}");
        }
    }
}
