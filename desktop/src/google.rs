//! "Continue with Google" (the server's `SoshWeb.GoogleController`): the
//! system's browser signs in and comes back to a port we listen on, on this
//! machine only, with a code that's good only with the verifier we kept.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use ring::rand::{SecureRandom, SystemRandom};

/// How long the browser has to come back.
const WAIT: Duration = Duration::from_secs(5 * 60);

pub struct Flow {
    pub verifier: String,
    listener: TcpListener,
    /// What to open in the browser.
    pub url: String,
}

/// The S256 challenge of a verifier.
pub fn challenge(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(ring::digest::digest(&ring::digest::SHA256, verifier.as_bytes()))
}

pub fn begin(server: &str) -> Option<Flow> {
    let mut raw = [0u8; 32];
    SystemRandom::new().fill(&mut raw).ok()?;
    let verifier = URL_SAFE_NO_PAD.encode(raw);
    let listener = TcpListener::bind(("127.0.0.1", 0)).ok()?;
    listener.set_nonblocking(true).ok()?;
    let port = listener.local_addr().ok()?.port();
    let url = format!("{}/auth/google?client=desktop&port={port}&challenge={}", server.trim_end_matches('/'), challenge(&verifier));
    Some(Flow { verifier, listener, url })
}

impl Flow {
    /// Wait for the browser: the code, or why not (`None`: given up on).
    pub fn wait(&self, stop: Arc<AtomicBool>) -> Option<Result<String, String>> {
        let end = Instant::now() + WAIT;
        while Instant::now() < end && !stop.load(Ordering::Relaxed) {
            match self.listener.accept() {
                // anything else that knocks (a favicon, a spare connection) isn't it
                Ok((s, _)) => {
                    if let Some(answer) = answer(s) {
                        return Some(answer);
                    }
                }
                Err(_) => std::thread::sleep(Duration::from_millis(100)),
            }
        }
        None
    }
}

fn answer(mut s: TcpStream) -> Option<Result<String, String>> {
    s.set_nonblocking(false).ok()?;
    s.set_read_timeout(Some(Duration::from_secs(2))).ok()?;
    let mut buf = Vec::new();
    let mut part = [0u8; 2048];
    while !buf.windows(2).any(|w| w == b"\r\n") && buf.len() < 16 * 1024 {
        match s.read(&mut part) {
            Ok(n) if n > 0 => buf.extend_from_slice(&part[..n]),
            _ => return None,
        }
    }
    let got = parse(&String::from_utf8_lossy(&buf));
    let (status, says) = match &got {
        Some(Ok(_)) => ("200 OK", "You're signed in. Head back to sosh; this page can be closed."),
        Some(Err(_)) => ("200 OK", "That didn't sign you in. Head back to sosh to try again."),
        None => ("404 Not Found", ""),
    };
    let page = format!(
        "<!DOCTYPE html><meta charset=utf-8><title>sosh</title><body style=\"margin:0;height:100vh;display:grid;place-items:center;background:#241E4E;font:700 18px system-ui\"><p style=\"background:#FFF4D6;color:#4A3B2A;padding:24px 28px;border-radius:24px;max-width:22em\">{says}</p>"
    );
    let _ = write!(s, "HTTP/1.1 {status}\r\ncontent-type: text/html\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{page}", page.len());
    got
}

/// The answer in a request's first line. Codes are url-safe as they are.
fn parse(request: &str) -> Option<Result<String, String>> {
    let path = request.lines().next()?.strip_prefix("GET /?")?.split(' ').next()?;
    path.split('&').find_map(|kv| match kv.split_once('=')? {
        ("code", v) if !v.is_empty() => Some(Ok(v.to_owned())),
        ("error", v) => Some(Err(v.to_owned())),
        _ => None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn challenge_is_rfc_7636s() {
        assert_eq!(challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM");
    }

    #[test]
    fn the_browser_comes_back() {
        let f = begin("http://x/").unwrap();
        let addr = f.listener.local_addr().unwrap();
        let knock = std::thread::spawn(move || {
            let ask = |line: &str| {
                let mut s = TcpStream::connect(addr).unwrap();
                write!(s, "GET {line} HTTP/1.1\r\nhost: x\r\n\r\n").unwrap();
                let mut out = String::new();
                let _ = s.read_to_string(&mut out);
                out
            };
            (ask("/favicon.ico"), ask("/?code=abc.D-_"))
        });
        assert_eq!(f.wait(Default::default()), Some(Ok("abc.D-_".into())));
        let (icon, page) = knock.join().unwrap();
        assert!(icon.starts_with("HTTP/1.1 404") && page.contains("signed in"));
        assert_eq!(parse("GET /?error=google_cancelled HTTP/1.1"), Some(Err("google_cancelled".into())));
    }
}
