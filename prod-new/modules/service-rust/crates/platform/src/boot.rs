//! Start-up: recovery runs BEFORE the listener exists.
//!
//! The composition root calls [`recover_or_refuse`] between wiring and
//! `Server::bind`. If it fails there is no listener to close: the process
//! prints [`BootError::stderr_line`] and exits with [`BootError::exit_code`].
//! A probe on a process that is still recovering (or has refused) sees a
//! refused connection, never a 503 and never a ledger that is partly rebuilt.
use svc_app::{Ledger, RecoverError};

/// Exit code of a refused recovery: not 0 (clean), 1 (failed to start),
/// 3 (requests abandoned at the grace deadline) or 4 (second signal).
pub const EXIT_RECOVERY_REFUSED: u8 = 5;

/// Recovery did not complete; the service must not serve.
#[derive(Debug)]
pub struct BootError(RecoverError);

impl BootError {
    /// The process exit code for this failure.
    pub fn exit_code(&self) -> u8 {
        EXIT_RECOVERY_REFUSED
    }

    /// The one stderr line: carries the entry index and id for a corrupt
    /// journal, never an amount, never a second line.
    pub fn stderr_line(&self) -> String {
        format!("recovery refused: {}", self.0).replace(['\n', '\r'], " ")
    }
}

/// Runs the one recovery. `Ok` means the ledger is `Recovered` and ready.
pub fn recover_or_refuse(ledger: &Ledger) -> Result<(), BootError> {
    ledger.recover().map_err(BootError)
}
