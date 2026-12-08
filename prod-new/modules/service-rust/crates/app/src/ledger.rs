//! The ledger use-cases: deposit, withdraw, snapshot.
use alloc::string::ToString;
use alloc::sync::Arc;
use core::error::Error;
use core::fmt;
use core::sync::atomic::{AtomicU8, Ordering};

use svc_domain::{
    recover, DomainError, Event, EventId, JournalEntry, Kind, Outcome, RecoveryError, State,
};

use super::ports::{Clock, EventStore, Journal, JournalError, StoreError, Telemetry};
use super::telemetry::{Counter, Gauge, SpanName};

/// Why a use-case failed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LedgerError {
    /// The command was refused by a domain rule.
    Domain(DomainError),
    /// The store failed.
    Store(StoreError),
    /// The journal refused the append: the command was NOT applied.
    Journal(JournalError),
    /// The service has not (successfully) recovered: nothing is served.
    NotRecovered,
    /// The state broke `units_conserved` before the command; it was not applied.
    InvariantViolated,
}

impl fmt::Display for LedgerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Domain(e) => write!(f, "{e}"),
            Self::Store(e) => write!(f, "{e}"),
            Self::Journal(e) => write!(f, "{e}"),
            Self::NotRecovered => write!(f, "not recovered"),
            Self::InvariantViolated => write!(f, "units_conserved violated"),
        }
    }
}

impl Error for LedgerError {}

impl From<DomainError> for LedgerError {
    fn from(e: DomainError) -> Self {
        Self::Domain(e)
    }
}

impl From<StoreError> for LedgerError {
    fn from(e: StoreError) -> Self {
        Self::Store(e)
    }
}

impl From<JournalError> for LedgerError {
    fn from(e: JournalError) -> Self {
        Self::Journal(e)
    }
}

/// Where the one start-up recovery stands. Only `Recovered` serves.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecoveryState {
    /// `recover` has not run yet.
    Unrecovered,
    /// `recover` is running.
    Recovering,
    /// `recover` rebuilt the state: the only state that serves.
    Recovered,
    /// `recover` failed; terminal (the process is meant to exit).
    Failed,
}

impl RecoveryState {
    const ALL: [RecoveryState; 4] = [
        Self::Unrecovered,
        Self::Recovering,
        Self::Recovered,
        Self::Failed,
    ];

    const fn code(self) -> u8 {
        match self {
            Self::Unrecovered => 0,
            Self::Recovering => 1,
            Self::Recovered => 2,
            Self::Failed => 3,
        }
    }

    /// An unknown code reads as `Failed`: fail closed.
    fn from_code(code: u8) -> Self {
        Self::ALL
            .into_iter()
            .find(|s| s.code() == code)
            .unwrap_or(Self::Failed)
    }
}

/// Why `recover` did not recover.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecoverError {
    /// Recovery runs once; it was already attempted (or is running). The
    /// service was not disturbed.
    NotAllowed(RecoveryState),
    /// The journal could not be read.
    Journal(JournalError),
    /// An entry is corrupt: names its index and id, never an amount.
    Corrupt(RecoveryError),
    /// The rebuilt state could not be installed.
    Store(StoreError),
}

impl fmt::Display for RecoverError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotAllowed(s) => write!(f, "recovery already attempted ({s:?})"),
            Self::Journal(e) => write!(f, "{e}"),
            Self::Corrupt(e) => write!(f, "{e}"),
            Self::Store(e) => write!(f, "{e}"),
        }
    }
}

impl Error for RecoverError {}

/// What a command did and the state it left behind.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Receipt {
    /// Applied, or a replay of an identical event.
    pub outcome: Outcome,
    /// Balance and version after the command.
    pub snapshot: Snapshot,
}

/// A read of the ledger.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Snapshot {
    /// Balance in minor units.
    pub balance: u64,
    /// Count of applied events.
    pub version: u64,
}

/// The ledger service. Commands are serialised by the store's `update`
/// (single writer); the use-case itself holds no lock.
pub struct Ledger {
    store: Arc<dyn EventStore>,
    journal: Arc<dyn Journal>,
    recovery: AtomicU8,
    telemetry: Arc<dyn Telemetry>,
    clock: Arc<dyn Clock>,
}

impl Ledger {
    /// Wires the use-cases to their ports.
    ///
    /// A new ledger is `Unrecovered` and serves nothing until [`Ledger::recover`]
    /// has rebuilt its state from the journal.
    pub fn new(
        store: Arc<dyn EventStore>,
        journal: Arc<dyn Journal>,
        telemetry: Arc<dyn Telemetry>,
        clock: Arc<dyn Clock>,
    ) -> Self {
        Self {
            store,
            journal,
            recovery: AtomicU8::new(RecoveryState::Unrecovered.code()),
            telemetry,
            clock,
        }
    }

    /// Readiness: true only after a successful recovery. Liveness is the
    /// process answering at all and does not depend on this.
    pub fn ready(&self) -> bool {
        self.recovery.load(Ordering::SeqCst) == RecoveryState::Recovered.code()
    }

    /// Where recovery stands.
    pub fn recovery_state(&self) -> RecoveryState {
        RecoveryState::from_code(self.recovery.load(Ordering::SeqCst))
    }

    /// Rebuilds the state from the journal, ONCE, before anything is served.
    ///
    /// The precondition (`Unrecovered`) is claimed atomically BEFORE the
    /// journal is read or the state touched, so a second call, on a recovered
    /// service or a failed one, is refused without disturbing it. On any
    /// failure the state stays `Failed` and nothing is installed.
    pub fn recover(&self) -> Result<(), RecoverError> {
        let claimed = self.recovery.compare_exchange(
            RecoveryState::Unrecovered.code(),
            RecoveryState::Recovering.code(),
            Ordering::SeqCst,
            Ordering::SeqCst,
        );
        if let Err(seen) = claimed {
            return Err(RecoverError::NotAllowed(RecoveryState::from_code(seen)));
        }
        let result = self.rebuild();
        let (next, outcome, ready) = match &result {
            Ok(()) => (RecoveryState::Recovered, "recovered", 1),
            Err(_) => (RecoveryState::Failed, "failed", 0),
        };
        self.recovery.store(next.code(), Ordering::SeqCst);
        self.telemetry.counter_inc(Counter::Recoveries, &[outcome]);
        self.telemetry.gauge_set(Gauge::RecoveryReady, ready, &[]);
        result
    }

    fn rebuild(&self) -> Result<(), RecoverError> {
        let entries = self.journal.read_all().map_err(RecoverError::Journal)?;
        let rebuilt = recover(&entries).map_err(RecoverError::Corrupt)?;
        let mut holder = Some(rebuilt);
        self.store
            .update(&mut |state: &mut State| {
                if let Some(next) = holder.take() {
                    *state = next;
                }
                Ok(Outcome::Applied)
            })
            .map(|_| ())
            .map_err(|e| match e {
                LedgerError::Store(s) => RecoverError::Store(s),
                other => RecoverError::Store(StoreError(other.to_string())),
            })
    }

    /// The positive guard: serve only when the state IS `Recovered`.
    fn require_recovered(&self) -> Result<(), LedgerError> {
        if self.ready() {
            Ok(())
        } else {
            Err(LedgerError::NotRecovered)
        }
    }

    /// Deposits `units` under the idempotency key `id`.
    pub fn deposit(&self, id: &str, units: u64) -> Result<Receipt, LedgerError> {
        self.traced(SpanName::Deposit, Kind::Deposit, id, units)
    }

    /// Withdraws `units` under the idempotency key `id`.
    pub fn withdraw(&self, id: &str, units: u64) -> Result<Receipt, LedgerError> {
        self.traced(SpanName::Withdraw, Kind::Withdraw, id, units)
    }

    /// Reads the current balance and version.
    pub fn snapshot(&self) -> Result<Snapshot, LedgerError> {
        self.require_recovered()?;
        Ok(self.store.read()?)
    }

    fn traced(
        &self,
        span: SpanName,
        kind: Kind,
        id: &str,
        units: u64,
    ) -> Result<Receipt, LedgerError> {
        let span = self.telemetry.span_start(span, &[kind.as_str()]);
        let result = self.process(kind, id, units);
        self.telemetry.span_end(span, result.is_ok());
        result
    }

    fn process(&self, kind: Kind, id: &str, units: u64) -> Result<Receipt, LedgerError> {
        let result = self.run(kind, id, units);
        let outcome = match &result {
            Ok(r) if r.outcome == Outcome::Applied => "applied",
            Ok(_) => "duplicate",
            Err(_) => "rejected",
        };
        self.telemetry
            .counter_inc(Counter::Events, &[kind.as_str(), outcome]);
        result
    }

    fn run(&self, kind: Kind, id: &str, units: u64) -> Result<Receipt, LedgerError> {
        self.require_recovered()?;
        let event = Event::new(EventId::new(id)?, kind, units)?;
        let telemetry = &self.telemetry;
        let journal = &self.journal;
        let (outcome, snapshot) = self.store.update(&mut |state: &mut State| {
            // Validate, journal, then commit: a corrupt state is refused
            // BEFORE the event touches it; `State::check` runs every rule
            // without a write; the journal append comes BEFORE the apply, so
            // an append failure refuses the command with the state as it was
            // and nothing is acknowledged that is not journalled. A
            // duplicate was journalled when it first applied.
            if !state.conservation_holds() {
                telemetry.counter_inc(Counter::UnitsConservedViolations, &[]);
                return Err(LedgerError::InvariantViolated);
            }
            match state.check(&event)? {
                Outcome::Duplicate => Ok(Outcome::Duplicate),
                Outcome::Applied => {
                    journal.append(&JournalEntry::from_event(&event))?;
                    Ok(state.apply(&event)?)
                }
            }
        })?;
        if outcome == Outcome::Applied {
            let now = i64::try_from(self.clock.unix_seconds()).unwrap_or(i64::MAX);
            self.telemetry
                .gauge_set(Gauge::LastAppliedUnixSeconds, now, &[]);
        }
        let balance = i64::try_from(snapshot.balance).unwrap_or(i64::MAX);
        self.telemetry.gauge_set(Gauge::BalanceUnits, balance, &[]);
        Ok(Receipt { outcome, snapshot })
    }
}
