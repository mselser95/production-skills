//! Recovery: rebuilding the ledger state from the journal.
//!
//! The journal holds ONLY events the service admitted (`Outcome::Applied`),
//! and the applied-id map is unbounded (no idempotency window, nothing is
//! trimmed), so EVERY entry must apply: the first one that is malformed, that
//! the rules refuse, or whose id was already folded is corruption and fails
//! recovery. Recovery names the entry's index and id, never an amount, and
//! returns no partial state.
use alloc::string::{String, ToString};
use core::error::Error;
use core::fmt;

use crate::ledger::{Event, EventId, Kind, Outcome, State};

/// One stored journal entry, exactly as a durable store would hand it back:
/// raw text and a number, nothing validated. [`recover`] is what decides
/// whether it is an event.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JournalEntry {
    /// The idempotency id.
    pub id: String,
    /// The stored kind name (`Kind::as_str`); anything else is corruption.
    pub kind: String,
    /// Minor units moved.
    pub units: u64,
}

impl JournalEntry {
    /// The entry that records `event`.
    pub fn from_event(event: &Event) -> Self {
        let kind = match event.kind() {
            Kind::Deposit => Kind::Deposit.as_str(),
            Kind::Withdraw => Kind::Withdraw.as_str(),
        };
        Self {
            id: event.id().as_str().to_string(),
            kind: kind.to_string(),
            units: event.units(),
        }
    }
}

/// What is wrong with an entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fault {
    /// Invalid id, unknown kind, or zero units.
    Malformed,
    /// A well-formed entry the rules refuse (an uncovered withdrawal, an overflow).
    Refused,
    /// Its id is already in the journal (same content or not).
    Repeated,
}

/// Recovery failed at one entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecoveryError {
    index: usize,
    id: Option<String>,
    fault: Fault,
}

impl RecoveryError {
    /// Position of the offending entry in the journal (0-based).
    pub fn index(&self) -> usize {
        self.index
    }

    /// Its id, only when the id is itself valid (an invalid one is not echoed).
    pub fn id(&self) -> Option<&str> {
        self.id.as_deref()
    }

    /// What is wrong with it.
    pub fn fault(&self) -> Fault {
        self.fault
    }
}

impl fmt::Display for RecoveryError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let what = match self.fault {
            Fault::Malformed => "is malformed",
            Fault::Refused => "is refused by the rules",
            Fault::Repeated => "repeats an id already in the journal",
        };
        write!(f, "journal is corrupt: entry {}", self.index)?;
        if let Some(id) = &self.id {
            write!(f, " (id {id})")?;
        }
        write!(f, " {what}; refusing to serve a partial ledger")
    }
}

impl Error for RecoveryError {}

/// Rebuilds the state from `entries`, in order. All or nothing.
pub fn recover(entries: &[JournalEntry]) -> Result<State, RecoveryError> {
    let mut state = State::new();
    for (index, entry) in entries.iter().enumerate() {
        let id = EventId::new(&entry.id).ok();
        let fail = |fault| RecoveryError {
            index,
            id: id.as_ref().map(|i| i.as_str().to_string()),
            fault,
        };
        let (Some(valid_id), Some(kind)) = (id.clone(), Kind::parse(&entry.kind)) else {
            return Err(fail(Fault::Malformed));
        };
        let event = Event::new(valid_id, kind, entry.units).map_err(|_| fail(Fault::Malformed))?;
        match state.apply(&event) {
            Ok(Outcome::Applied) => {}
            Ok(Outcome::Duplicate) => return Err(fail(Fault::Repeated)),
            Err(crate::ledger::DomainError::IdConflict) => return Err(fail(Fault::Repeated)),
            Err(_) => return Err(fail(Fault::Refused)),
        }
    }
    Ok(state)
}
