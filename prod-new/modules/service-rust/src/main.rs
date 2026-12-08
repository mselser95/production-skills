//! Composition root: the only file that sees every zone. Reads config once,
//! wires ports to adapters, serves, and shuts down on SIGINT/SIGTERM.
//!
//! Exit codes: 0 drained cleanly, 1 failed to start, 3 requests were still
//! running when the shutdown grace expired, 4 a second SIGINT/SIGTERM arrived
//! while draining (immediate exit, in-flight work abandoned), 5 recovery from
//! the journal was refused (nothing ever listened).
#![forbid(unsafe_code)]

use std::error::Error;
use std::process::ExitCode;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

use svc_adapter::{
    http::{Options, Server},
    journal::MemoryJournal,
    memory::MemoryStore,
};
use svc_app::{Clock, Gauge, IdGenerator, Ledger, MetricsSource, Telemetry};
use svc_platform::{
    boot, buildinfo, clock::SystemClock, config::Config, ids::Sequence, shutdown,
    telemetry::Recorder,
};

/// Requests were abandoned at the grace deadline.
const EXIT_ABANDONED: u8 = 3;

/// What `run` can end in besides a clean drain.
enum Ended {
    /// The drain finished; this many requests were abandoned.
    Drained(usize),
    /// Recovery refused: exit code and the one stderr line are in the error.
    Refused(boot::BootError),
}

fn main() -> ExitCode {
    match run() {
        Ok(Ended::Drained(0)) => ExitCode::SUCCESS,
        Ok(Ended::Drained(_)) => ExitCode::from(EXIT_ABANDONED),
        Ok(Ended::Refused(e)) => {
            eprintln!("{}", e.stderr_line());
            ExitCode::from(e.exit_code())
        }
        Err(e) => {
            eprintln!("fatal: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<Ended, Box<dyn Error>> {
    let config = Config::from_env()?;
    let clock: Arc<dyn Clock> = Arc::new(SystemClock);
    let recorder = Arc::new(Recorder::with_declared_series(config.tracing));
    let telemetry: Arc<dyn Telemetry> = recorder.clone();
    let metrics: Arc<dyn MetricsSource> = recorder;
    let ids: Arc<dyn IdGenerator> = Arc::new(Sequence::new(&clock));

    telemetry.gauge_set(
        Gauge::BuildInfo,
        1,
        &[buildinfo::revision(), &config.digest()],
    );

    let ledger = Arc::new(Ledger::new(
        Arc::new(MemoryStore::new()),
        Arc::new(MemoryJournal::new()),
        telemetry.clone(),
        clock,
    ));
    // Recovery BEFORE the listener exists: a refusal ends the process with
    // its own exit code and nothing ever accepted a connection.
    if let Err(e) = boot::recover_or_refuse(&ledger) {
        return Ok(Ended::Refused(e));
    }
    let mut options = Options::new(config.auth_token.clone());
    options.head_deadline = config.head_deadline;
    options.request_deadline = config.request_deadline;
    let server = Server::bind(
        &config.listen_addr,
        ledger,
        ids,
        telemetry,
        metrics,
        options,
    )?;

    let stop = Arc::new(AtomicBool::new(false));
    shutdown::install(stop.clone())?;
    eprintln!(
        "{} listening on {}",
        buildinfo::SERVICE_NAME,
        server.local_addr()?
    );

    // `serve` closes the listener the moment `stop` is set, then drains.
    let left = server.serve(&stop, config.shutdown_grace);
    eprintln!(
        "{} stopped; {left} request(s) abandoned at the grace deadline",
        buildinfo::SERVICE_NAME
    );
    Ok(Ended::Drained(left))
}
