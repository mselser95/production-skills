//! Recovery, fail-closed serving and the journal-before-ack rule, over
//! in-test fakes of the ports (std lives here, not in the `no_std` crate).
//! A fake journal injects every fault: the template has no durable store.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use svc_app::{
    Clock, Counter, EventStore, Gauge, Journal, JournalError, Ledger, LedgerError, RecoverError,
    RecoveryState, Snapshot, SpanId, SpanName, StoreError, Telemetry,
};
use svc_domain::{DomainError, JournalEntry, Outcome, State};

struct FixedClock;
impl Clock for FixedClock {
    fn unix_seconds(&self) -> u64 {
        1_000
    }
}

#[derive(Default)]
struct Seen {
    counters: Mutex<Vec<(Counter, Vec<String>)>>,
    gauges: Mutex<Vec<(Gauge, i64)>>,
}
impl Telemetry for Seen {
    fn counter_inc(&self, c: Counter, values: &[&str]) {
        let v = values.iter().map(|s| (*s).to_owned()).collect();
        self.counters.lock().unwrap().push((c, v));
    }
    fn gauge_set(&self, g: Gauge, value: i64, _v: &[&str]) {
        self.gauges.lock().unwrap().push((g, value));
    }
    fn span_start(&self, _s: SpanName, _values: &[&str]) -> SpanId {
        SpanId(0)
    }
    fn span_end(&self, _id: SpanId, _ok: bool) {}
}

#[derive(Default)]
struct Store {
    state: Mutex<State>,
    fail: bool,
}
impl EventStore for Store {
    fn update(
        &self,
        change: &mut dyn FnMut(&mut State) -> Result<Outcome, LedgerError>,
    ) -> Result<(Outcome, Snapshot), LedgerError> {
        if self.fail {
            return Err(StoreError("disk full".into()).into());
        }
        let mut g = self.state.lock().unwrap();
        let outcome = change(&mut g)?;
        Ok((
            outcome,
            Snapshot {
                balance: g.balance(),
                version: g.version(),
            },
        ))
    }
    fn read(&self) -> Result<Snapshot, StoreError> {
        let g = self.state.lock().unwrap();
        Ok(Snapshot {
            balance: g.balance(),
            version: g.version(),
        })
    }
}

#[derive(Default)]
struct FakeJournal {
    entries: Mutex<Vec<JournalEntry>>,
    fail_append: Mutex<bool>,
    fail_read: Mutex<bool>,
    reads: AtomicUsize,
}
impl Journal for FakeJournal {
    fn append(&self, entry: &JournalEntry) -> Result<(), JournalError> {
        if *self.fail_append.lock().unwrap() {
            return Err(JournalError("injected".into()));
        }
        self.entries.lock().unwrap().push(entry.clone());
        Ok(())
    }
    fn read_all(&self) -> Result<Vec<JournalEntry>, JournalError> {
        self.reads.fetch_add(1, Ordering::SeqCst);
        if *self.fail_read.lock().unwrap() {
            return Err(JournalError("injected".into()));
        }
        Ok(self.entries.lock().unwrap().clone())
    }
}

fn e(id: &str, kind: &str, units: u64) -> JournalEntry {
    JournalEntry {
        id: id.to_owned(),
        kind: kind.to_owned(),
        units,
    }
}

struct Rig {
    ledger: Ledger,
    journal: Arc<FakeJournal>,
    store: Arc<Store>,
    seen: Arc<Seen>,
}

fn rig(entries: Vec<JournalEntry>) -> Rig {
    let journal = Arc::new(FakeJournal {
        entries: Mutex::new(entries),
        ..FakeJournal::default()
    });
    let store = Arc::new(Store::default());
    let seen = Arc::new(Seen::default());
    let ledger = Ledger::new(
        store.clone(),
        journal.clone(),
        seen.clone(),
        Arc::new(FixedClock),
    );
    Rig {
        ledger,
        journal,
        store,
        seen,
    }
}

fn untouched(r: &Rig) -> bool {
    *r.store.state.lock().unwrap() == State::new()
}

#[test]
fn nothing_is_served_before_recovery_and_nothing_changes() {
    let r = rig(vec![e("a", "deposit", 5)]);
    assert!(!r.ledger.ready());
    assert_eq!(r.ledger.recovery_state(), RecoveryState::Unrecovered);
    assert_eq!(r.ledger.deposit("x", 1), Err(LedgerError::NotRecovered));
    assert_eq!(r.ledger.withdraw("x", 1), Err(LedgerError::NotRecovered));
    assert_eq!(r.ledger.snapshot(), Err(LedgerError::NotRecovered));
    assert!(untouched(&r));
    assert_eq!(r.journal.entries.lock().unwrap().len(), 1, "no append");
}

#[test]
fn recovery_rebuilds_the_state_and_opens_the_service() {
    let r = rig(vec![e("a", "deposit", 5), e("b", "withdraw", 2)]);
    r.ledger.recover().unwrap();
    assert!(r.ledger.ready());
    assert_eq!(r.ledger.recovery_state(), RecoveryState::Recovered);
    assert_eq!(
        r.ledger.snapshot().unwrap(),
        Snapshot {
            balance: 3,
            version: 2
        }
    );
    // The rebuilt applied-set is live: a replay of "a" is a duplicate.
    assert_eq!(
        r.ledger.deposit("a", 5).unwrap().outcome,
        Outcome::Duplicate
    );
    assert_eq!(
        r.ledger.deposit("a", 6),
        Err(LedgerError::Domain(DomainError::IdConflict))
    );
}

#[test]
fn recovery_runs_once_and_a_second_call_is_refused_without_disturbing_anything() {
    let r = rig(vec![e("a", "deposit", 5)]);
    r.ledger.recover().unwrap();
    r.ledger.deposit("b", 4).unwrap();
    let reads = r.journal.reads.load(Ordering::SeqCst);
    assert_eq!(
        r.ledger.recover(),
        Err(RecoverError::NotAllowed(RecoveryState::Recovered))
    );
    assert_eq!(
        r.journal.reads.load(Ordering::SeqCst),
        reads,
        "journal not read again"
    );
    assert!(r.ledger.ready());
    assert_eq!(r.ledger.snapshot().unwrap().balance, 9, "state undisturbed");
}

#[test]
fn a_corrupt_entry_fails_recovery_naming_index_and_id_and_never_serves() {
    let r = rig(vec![
        e("a", "deposit", 5),
        e("b", "deposit", 7),
        e("c-9", "transfer", 987_654_321),
    ]);
    let err = r.ledger.recover().unwrap_err();
    let text = err.to_string();
    assert!(text.contains("entry 2") && text.contains("c-9"), "{text}");
    assert!(!text.contains("987654321"), "{text}");
    assert!(matches!(err, RecoverError::Corrupt(_)));
    assert!(!r.ledger.ready());
    assert_eq!(r.ledger.recovery_state(), RecoveryState::Failed);
    assert!(untouched(&r), "no partial state installed");
    assert_eq!(r.ledger.deposit("x", 1), Err(LedgerError::NotRecovered));
    assert_eq!(r.ledger.snapshot(), Err(LedgerError::NotRecovered));
}

#[test]
fn recovery_is_not_retried_after_a_failure() {
    let r = rig(vec![e("a", "transfer", 1)]);
    assert!(r.ledger.recover().is_err());
    let reads = r.journal.reads.load(Ordering::SeqCst);
    // Even if the journal is "fixed", the one attempt is spent.
    r.journal.entries.lock().unwrap().clear();
    assert_eq!(
        r.ledger.recover(),
        Err(RecoverError::NotAllowed(RecoveryState::Failed))
    );
    assert_eq!(r.journal.reads.load(Ordering::SeqCst), reads);
    assert!(!r.ledger.ready(), "still not ready");
    assert_eq!(r.ledger.deposit("x", 1), Err(LedgerError::NotRecovered));
}

#[test]
fn an_unreadable_journal_fails_recovery_closed() {
    let r = rig(vec![]);
    *r.journal.fail_read.lock().unwrap() = true;
    assert!(matches!(r.ledger.recover(), Err(RecoverError::Journal(_))));
    assert!(!r.ledger.ready());
    assert_eq!(r.ledger.recovery_state(), RecoveryState::Failed);
}

#[test]
fn a_store_that_cannot_install_the_state_fails_recovery_closed() {
    let journal = Arc::new(FakeJournal::default());
    let ledger = Ledger::new(
        Arc::new(Store {
            fail: true,
            ..Store::default()
        }),
        journal,
        Arc::new(Seen::default()),
        Arc::new(FixedClock),
    );
    assert!(matches!(ledger.recover(), Err(RecoverError::Store(_))));
    assert!(!ledger.ready());
}

#[test]
fn recovery_outcome_and_readiness_are_exported() {
    let ok = rig(vec![]);
    ok.ledger.recover().unwrap();
    assert!(ok
        .seen
        .counters
        .lock()
        .unwrap()
        .contains(&(Counter::Recoveries, vec!["recovered".to_owned()])));
    assert!(ok
        .seen
        .gauges
        .lock()
        .unwrap()
        .contains(&(Gauge::RecoveryReady, 1)));
    let bad = rig(vec![e("a", "nope", 1)]);
    bad.ledger.recover().unwrap_err();
    assert!(bad
        .seen
        .counters
        .lock()
        .unwrap()
        .contains(&(Counter::Recoveries, vec!["failed".to_owned()])));
    assert!(bad
        .seen
        .gauges
        .lock()
        .unwrap()
        .contains(&(Gauge::RecoveryReady, 0)));
}

#[test]
fn an_append_failure_refuses_the_command_and_changes_no_state() {
    let r = rig(vec![]);
    r.ledger.recover().unwrap();
    r.ledger.deposit("a", 5).unwrap();
    let before = r.ledger.snapshot().unwrap();
    *r.journal.fail_append.lock().unwrap() = true;
    assert!(matches!(
        r.ledger.deposit("b", 1),
        Err(LedgerError::Journal(_))
    ));
    assert!(matches!(
        r.ledger.withdraw("c", 1),
        Err(LedgerError::Journal(_))
    ));
    assert_eq!(r.ledger.snapshot().unwrap(), before, "state unchanged");
    assert_eq!(
        r.journal.entries.lock().unwrap().len(),
        1,
        "nothing journalled"
    );
    // The id was not consumed: once the journal heals, "b" applies.
    *r.journal.fail_append.lock().unwrap() = false;
    assert_eq!(r.ledger.deposit("b", 1).unwrap().outcome, Outcome::Applied);
}

#[test]
fn an_acknowledged_command_is_already_journalled_and_a_duplicate_is_not_journalled_twice() {
    let r = rig(vec![]);
    r.ledger.recover().unwrap();
    r.ledger.deposit("a", 5).unwrap();
    assert_eq!(
        *r.journal.entries.lock().unwrap(),
        vec![e("a", "deposit", 5)]
    );
    r.ledger.deposit("a", 5).unwrap();
    assert_eq!(r.journal.entries.lock().unwrap().len(), 1);
    // A refused command is not journalled either.
    assert!(r.ledger.withdraw("w", 99).is_err());
    assert_eq!(r.journal.entries.lock().unwrap().len(), 1);
}

#[test]
fn what_the_live_path_journals_recovers_to_the_same_state() {
    let live = rig(vec![]);
    live.ledger.recover().unwrap();
    let mut x: u64 = 0x2545_F491_4F6C_DD1D;
    for _ in 0..300 {
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        let id = format!("e{}", x % 40);
        let units = 1 + (x >> 8) % 500;
        let _ = if x.is_multiple_of(2) {
            live.ledger.deposit(&id, units)
        } else {
            live.ledger.withdraw(&id, units)
        };
    }
    let entries = live.journal.entries.lock().unwrap().clone();
    assert!(entries.len() > 20);
    let again = rig(entries);
    again.ledger.recover().unwrap();
    assert_eq!(again.ledger.snapshot(), live.ledger.snapshot());
    assert_eq!(
        *again.store.state.lock().unwrap(),
        *live.store.state.lock().unwrap(),
        "whole state, applied-set included"
    );
}
