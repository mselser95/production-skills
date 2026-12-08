//! Recovery rules over the pure domain: what rebuilds, and what is
//! corruption. Generated sequences use the same small deterministic
//! generator as `ledger_properties.rs` (no dependency).
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]
use svc_domain::{
    recover, Event, EventId, Fault, JournalEntry, Kind, Outcome, RecoveryError, State,
};

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n.max(1)
    }
}

fn entry(id: &str, kind: &str, units: u64) -> JournalEntry {
    JournalEntry {
        id: id.to_owned(),
        kind: kind.to_owned(),
        units,
    }
}

/// Runs a random command stream the way the live path does: only an event
/// that APPLIED is journalled. Returns the live state and its journal.
fn live(seed: u64, steps: usize, id_space: u64) -> (State, Vec<JournalEntry>) {
    let mut rng = Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1);
    let mut state = State::new();
    let mut journal = Vec::new();
    for _ in 0..steps {
        let id = format!("e{}", rng.below(id_space));
        let kind = if rng.below(2) == 0 {
            Kind::Deposit
        } else {
            Kind::Withdraw
        };
        let units = 1 + rng.below(1_000);
        let event = Event::new(EventId::new(&id).unwrap(), kind, units).unwrap();
        if state.apply(&event) == Ok(Outcome::Applied) {
            journal.push(JournalEntry::from_event(&event));
        }
    }
    (state, journal)
}

#[test]
fn the_recovered_state_equals_the_live_state_for_any_accepted_sequence() {
    for seed in 1..=200u64 {
        let (state, journal) = live(seed, 120, 60);
        let recovered = recover(&journal).unwrap();
        assert_eq!(recovered, state, "seed {seed}");
        assert!(recovered.conservation_holds(), "seed {seed}");
    }
}

#[test]
fn replay_applies_every_entry_with_no_window_bounding_it() {
    // Far more distinct ids than any idempotency window a sibling would use.
    let journal: Vec<JournalEntry> = (0..5_000)
        .map(|i| entry(&format!("id-{i}"), "deposit", 1))
        .collect();
    let state = recover(&journal).unwrap();
    assert_eq!(state.version(), 5_000);
    assert_eq!(state.balance(), 5_000);
    assert_eq!(state.applied().len(), 5_000, "nothing trimmed");
}

/// Replaces the entry at `at` with a corrupt one of the named flavour.
fn corrupt_at(journal: &[JournalEntry], at: usize, flavour: &str) -> Vec<JournalEntry> {
    let mut j = journal.to_vec();
    match flavour {
        "unknown-kind" => j[at].kind = "transfer".to_owned(),
        "empty-kind" => j[at].kind = String::new(),
        "zero-units" => j[at].units = 0,
        "bad-id" => j[at].id = "bad id!".to_owned(),
        "empty-id" => j[at].id = String::new(),
        "uncovered-withdraw" => {
            j[at].kind = "withdraw".to_owned();
            j[at].units = u64::MAX;
        }
        "overflow" => {
            j[at].kind = "deposit".to_owned();
            j[at].units = u64::MAX;
        }
        "repeat-same" => j[at].id = j[0].id.clone(),
        "repeat-changed" => {
            j[at].id = j[0].id.clone();
            j[at].units = j[0].units.wrapping_add(1).max(1);
        }
        other => panic!("unknown flavour {other}"),
    }
    j
}

#[test]
fn any_corrupted_entry_fails_recovery_naming_its_index_and_id() {
    let flavours = [
        "unknown-kind",
        "empty-kind",
        "zero-units",
        "bad-id",
        "empty-id",
        "uncovered-withdraw",
        "overflow",
        "repeat-same",
        "repeat-changed",
    ];
    for seed in 1..=20u64 {
        let (_, journal) = live(seed, 60, 1_000);
        assert!(journal.len() > 10);
        for at in 1..journal.len() {
            for flavour in flavours {
                let mut bad = corrupt_at(&journal, at, flavour);
                // A marker amount no honest message may echo (zero-units must
                // stay zero: that IS its corruption).
                if flavour != "zero-units" {
                    bad[at].units = u64::MAX - 7;
                }
                let err: RecoveryError = recover(&bad).unwrap_err();
                let text = err.to_string();
                assert_eq!(err.index(), at, "{flavour} at {at}: {text}");
                assert!(text.contains(&format!("entry {at}")), "{text}");
                match flavour {
                    "bad-id" | "empty-id" => {
                        assert_eq!(err.id(), None, "an invalid id is not echoed: {text}");
                        assert!(!text.contains("bad id"), "{text}");
                    }
                    _ => assert_eq!(err.id(), Some(bad[at].id.as_str()), "{flavour}: {text}"),
                }
                assert!(
                    !text.contains(&(u64::MAX - 7).to_string()),
                    "amount in {text}"
                );
            }
        }
    }
}

#[test]
fn faults_are_classified() {
    let base = [entry("a", "deposit", 5)];
    let at = |e: JournalEntry| recover(&[base[0].clone(), e]).unwrap_err().fault();
    assert_eq!(at(entry("b", "transfer", 1)), Fault::Malformed);
    assert_eq!(at(entry("b", "deposit", 0)), Fault::Malformed);
    assert_eq!(at(entry("b", "withdraw", 6)), Fault::Refused);
    assert_eq!(at(entry("a", "deposit", 5)), Fault::Repeated);
    assert_eq!(at(entry("a", "deposit", 6)), Fault::Repeated);
}

#[test]
fn an_unknown_event_kind_is_an_error_not_a_default() {
    assert_eq!(Kind::parse("deposit"), Some(Kind::Deposit));
    assert_eq!(Kind::parse("withdraw"), Some(Kind::Withdraw));
    for raw in ["", "transfer", "Deposit", "deposit ", "withdrawal"] {
        assert_eq!(Kind::parse(raw), None, "{raw:?}");
        assert_eq!(
            recover(&[entry("a", raw, 1)]).unwrap_err().fault(),
            Fault::Malformed
        );
    }
    // Every declared kind round-trips through its stored name.
    for k in Kind::ALL {
        assert_eq!(Kind::parse(k.as_str()), Some(k));
    }
}

#[test]
fn recovery_returns_no_partial_state_and_stops_at_the_first_bad_entry() {
    let journal = vec![
        entry("a", "deposit", 5),
        entry("b", "transfer", 1),        // first bad
        entry("c", "withdraw", u64::MAX), // also bad, later
    ];
    let err = recover(&journal).unwrap_err();
    assert_eq!(err.index(), 1);
    assert_eq!(err.id(), Some("b"));
}

#[test]
fn check_decides_like_apply_without_writing() {
    let mut s = State::new();
    let ev = Event::new(EventId::new("a").unwrap(), Kind::Deposit, 5).unwrap();
    assert_eq!(s.check(&ev), Ok(Outcome::Applied));
    assert_eq!(s, State::new(), "check must not write");
    s.apply(&ev).unwrap();
    assert_eq!(s.check(&ev), Ok(Outcome::Duplicate));
    let big = Event::new(EventId::new("b").unwrap(), Kind::Withdraw, 9).unwrap();
    assert_eq!(s.check(&big), s.clone().apply(&big));
}
