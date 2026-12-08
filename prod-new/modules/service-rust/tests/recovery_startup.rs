//! Start-up and fail-closed serving, through the real server and the real
//! boot function. No durable journal exists in this template, so every
//! corruption here is INJECTED through the `Journal` port
//! (`MemoryJournal::with_entries`).
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]
mod common;
use std::sync::Arc;
use std::time::Duration;

use common::{call, options, start_wired};
use svc_adapter::journal::MemoryJournal;
use svc_adapter::memory::MemoryStore;
use svc_app::{Clock, Journal, Ledger, Telemetry};
use svc_domain::JournalEntry;
use svc_platform::{boot, clock::SystemClock, telemetry::Recorder};

fn entry(id: &str, kind: &str, units: u64) -> JournalEntry {
    JournalEntry {
        id: id.to_owned(),
        kind: kind.to_owned(),
        units,
    }
}

fn corrupt() -> Arc<MemoryJournal> {
    Arc::new(MemoryJournal::with_entries(vec![
        entry("a", "deposit", 5),
        entry("b", "deposit", 7),
        entry("c-9", "transfer", 987_654_321),
    ]))
}

fn serve(journal: Arc<MemoryJournal>, recover: bool) -> common::Running {
    let journal: Arc<dyn Journal> = journal;
    start_wired(
        options(),
        Arc::new(MemoryStore::new()),
        journal,
        Duration::from_secs(1),
        recover,
    )
}

#[test]
fn before_recovery_the_service_is_live_but_not_ready_and_serves_nothing() {
    let svc = serve(Arc::new(MemoryJournal::new()), false);
    assert_eq!(call(svc.addr, "GET", "/healthz", "").0, 200, "liveness");
    assert_eq!(call(svc.addr, "GET", "/readyz", "").0, 503, "readiness");
    assert_eq!(call(svc.addr, "GET", "/balance", "").0, 503);
    assert_eq!(call(svc.addr, "POST", "/deposit", "id=x&units=1").0, 503);
    assert_eq!(call(svc.addr, "POST", "/withdraw", "id=y&units=1").0, 503);
}

#[test]
fn after_a_failed_recovery_readiness_stays_false_and_liveness_stays_true() {
    let svc = serve(corrupt(), false);
    assert!(svc.ledger.recover().is_err());
    assert_eq!(call(svc.addr, "GET", "/healthz", "").0, 200);
    assert_eq!(call(svc.addr, "GET", "/readyz", "").0, 503);
    assert_eq!(call(svc.addr, "GET", "/balance", "").0, 503);
    assert_eq!(call(svc.addr, "POST", "/deposit", "id=x&units=1").0, 503);
}

#[test]
fn after_a_good_recovery_it_is_ready_and_serves_the_rebuilt_state() {
    let journal = Arc::new(MemoryJournal::with_entries(vec![
        entry("a", "deposit", 5),
        entry("b", "withdraw", 2),
    ]));
    let svc = serve(journal.clone(), false);
    svc.ledger.recover().unwrap();
    assert_eq!(call(svc.addr, "GET", "/readyz", "").0, 200);
    let (code, body) = call(svc.addr, "GET", "/balance", "");
    assert_eq!(code, 200);
    assert!(body.contains("\"balance_units\":3"), "{body}");
    assert_eq!(call(svc.addr, "POST", "/deposit", "id=c&units=4").0, 200);
    assert_eq!(journal.entries().len(), 3, "the append precedes the ack");
}

#[test]
fn a_failed_append_answers_500_and_changes_nothing() {
    let journal = Arc::new(MemoryJournal::new());
    let svc = serve(journal.clone(), true);
    journal.fail_appends(1);
    assert_eq!(call(svc.addr, "POST", "/deposit", "id=a&units=5").0, 500);
    let (_, body) = call(svc.addr, "GET", "/balance", "");
    assert!(body.contains("\"balance_units\":0"), "{body}");
    assert!(journal.entries().is_empty());
}

fn unrecovered_ledger(journal: Arc<MemoryJournal>) -> Ledger {
    let clock: Arc<dyn Clock> = Arc::new(SystemClock);
    let telemetry: Arc<dyn Telemetry> = Arc::new(Recorder::new(false));
    Ledger::new(Arc::new(MemoryStore::new()), journal, telemetry, clock)
}

#[test]
fn a_refused_recovery_has_its_own_exit_code_and_one_stderr_line_with_index_and_id() {
    let ledger = unrecovered_ledger(corrupt());
    let err = boot::recover_or_refuse(&ledger).unwrap_err();
    assert_eq!(err.exit_code(), 5);
    assert_eq!(boot::EXIT_RECOVERY_REFUSED, 5);
    // distinct from clean (0), failed-to-start (1), abandoned (3), second signal (4)
    assert!(![0, 1, 3, 4].contains(&err.exit_code()));
    let line = err.stderr_line();
    assert!(!line.contains('\n') && !line.contains('\r'), "{line:?}");
    assert!(line.starts_with("recovery refused: "), "{line}");
    assert!(line.contains("entry 2"), "{line}");
    assert!(line.contains("c-9"), "{line}");
    assert!(!line.contains("987654321"), "no amount in the line: {line}");
    assert!(!ledger.ready());
}

#[test]
fn a_good_boot_is_ready_and_a_second_recovery_is_refused() {
    let ledger = unrecovered_ledger(Arc::new(MemoryJournal::new()));
    boot::recover_or_refuse(&ledger).unwrap();
    assert!(ledger.ready());
    assert!(boot::recover_or_refuse(&ledger).is_err());
    assert!(ledger.ready(), "a refused second call must not disturb it");
}
