//! Shared harness for the socket tests: a real server on an ephemeral port,
//! and raw-socket helpers (no HTTP client dependency).
#![allow(dead_code, clippy::unwrap_used, clippy::expect_used, clippy::panic)]
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

/// The module directory, read at RUN time (cargo sets `CARGO_MANIFEST_DIR` for
/// the checkout it runs a test for, which can differ from the one that
/// compiled the binary); the compile-time value is only the fallback.
pub fn manifest_dir() -> std::path::PathBuf {
    manifest_dir_from(std::env::var_os("CARGO_MANIFEST_DIR"))
}

/// The pure half of `manifest_dir()`: a run-time value wins, `None` falls
/// back to the compile-time one.
pub fn manifest_dir_from(runtime: Option<std::ffi::OsString>) -> std::path::PathBuf {
    runtime.map_or_else(
        || std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")),
        std::path::PathBuf::from,
    )
}

/// Runs in every test binary that includes `common` (hardening, http_e2e,
/// http_limits, process).
#[test]
fn manifest_dir_prefers_the_runtime_value() {
    let runtime = std::path::PathBuf::from("/runtime/checkout");
    assert_eq!(manifest_dir_from(Some(runtime.clone().into())), runtime);
    assert_eq!(
        manifest_dir_from(None),
        std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
    );
    let src = include_str!("mod.rs");
    let body = &src[src.find("pub fn manifest_dir() ->").unwrap()..];
    let body = &body[..body.find("\n}\n").unwrap()];
    assert!(body.contains("manifest_dir_from(std::env::var_os(\"CARGO_MANIFEST_DIR\"))"));
}

use svc_adapter::http::{Monitor, Options, Server};
use svc_adapter::journal::MemoryJournal;
use svc_adapter::memory::MemoryStore;
use svc_app::{Clock, EventStore, IdGenerator, Journal, Ledger, MetricsSource, Telemetry};
use svc_platform::{clock::SystemClock, ids::Sequence, telemetry::Recorder};

pub const TOKEN: &str = "test-token-0123456789";

pub fn options() -> Options {
    Options::new(TOKEN.to_owned())
}

pub struct Running {
    pub addr: SocketAddr,
    pub stop: Arc<AtomicBool>,
    pub monitor: Monitor,
    pub ledger: Arc<Ledger>,
    handle: Option<JoinHandle<usize>>,
}

impl Running {
    /// Stops the server, waits for the drain, returns the abandoned count.
    pub fn finish(mut self) -> usize {
        self.stop.store(true, Ordering::SeqCst);
        self.handle.take().unwrap().join().unwrap()
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
    }
}

pub fn start(opts: Options) -> Running {
    start_with(opts, Arc::new(MemoryStore::new()), Duration::from_secs(2))
}

pub fn start_with(opts: Options, store: Arc<dyn EventStore>, grace: Duration) -> Running {
    let journal: Arc<dyn Journal> = Arc::new(MemoryJournal::new());
    start_wired(opts, store, journal, grace, true)
}

/// The full wiring. `recover` false leaves the ledger `Unrecovered` (the
/// listener is up, as it is for a health probe that arrives early).
pub fn start_wired(
    opts: Options,
    store: Arc<dyn EventStore>,
    journal: Arc<dyn Journal>,
    grace: Duration,
    recover: bool,
) -> Running {
    let clock: Arc<dyn Clock> = Arc::new(SystemClock);
    let recorder = Arc::new(Recorder::new(false));
    let telemetry: Arc<dyn Telemetry> = recorder.clone();
    let metrics: Arc<dyn MetricsSource> = recorder;
    let ids: Arc<dyn IdGenerator> = Arc::new(Sequence::new(&clock));
    let ledger = Arc::new(Ledger::new(store, journal, telemetry.clone(), clock));
    if recover {
        ledger.recover().unwrap();
    }
    let server =
        Server::bind("127.0.0.1:0", ledger.clone(), ids, telemetry, metrics, opts).unwrap();
    let addr = server.local_addr().unwrap();
    let monitor = server.monitor();
    let stop = Arc::new(AtomicBool::new(false));
    let stop2 = stop.clone();
    let handle = thread::spawn(move || server.serve(&stop2, grace));
    Running {
        addr,
        stop,
        monitor,
        ledger,
        handle: Some(handle),
    }
}

/// Status code and body of a raw response; `None` when the server closed
/// without answering.
pub fn parse(out: &str) -> Option<(u16, String)> {
    let code = out.split(' ').nth(1)?.parse().ok()?;
    let body = out.split("\r\n\r\n").nth(1).unwrap_or("").to_owned();
    Some((code, body))
}

/// Sends `bytes` as they are and reads to the end.
pub fn raw(addr: SocketAddr, bytes: &[u8]) -> Option<(u16, String)> {
    let mut s = TcpStream::connect(addr).unwrap();
    let _ = s.set_read_timeout(Some(Duration::from_secs(5)));
    let _ = s.write_all(bytes);
    read_all(&mut s)
}

pub fn read_all(s: &mut TcpStream) -> Option<(u16, String)> {
    let mut out = Vec::new();
    let _ = s.read_to_end(&mut out);
    parse(&String::from_utf8_lossy(&out))
}

/// A well-formed request; `POST`s carry the right token.
pub fn call(addr: SocketAddr, method: &str, path: &str, body: &str) -> (u16, String) {
    call_with(
        addr,
        method,
        path,
        &format!("Authorization: Bearer {TOKEN}\r\n"),
        body,
    )
}

pub fn call_with(
    addr: SocketAddr,
    method: &str,
    path: &str,
    headers: &str,
    body: &str,
) -> (u16, String) {
    let cl = if method == "GET" {
        String::new()
    } else {
        format!("Content-Length: {}\r\n", body.len())
    };
    let req = format!("{method} {path} HTTP/1.1\r\nHost: t\r\n{headers}{cl}\r\n{body}");
    raw(addr, req.as_bytes()).expect("the server must answer")
}

/// Waits (bounded, test-side) until `cond` holds; returns how long it took.
pub fn within(limit: Duration, mut cond: impl FnMut() -> bool) -> Option<Duration> {
    let start = Instant::now();
    while start.elapsed() < limit {
        if cond() {
            return Some(start.elapsed());
        }
        thread::sleep(Duration::from_millis(10));
    }
    cond().then(|| start.elapsed())
}
