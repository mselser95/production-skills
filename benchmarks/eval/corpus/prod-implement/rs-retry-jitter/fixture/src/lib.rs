//! Retry helper used by the upstream clients.
use std::time::Duration;

#[derive(Debug, Clone)]
pub struct Policy {
    pub max_attempts: u32,
    pub base: Duration,
    pub cap: Duration,
}

/// What one attempt of an operation reports.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CallError {
    /// Worth another try; the server may have said how long to wait (Retry-After).
    Retryable { retry_after: Option<Duration> },
    /// Retrying cannot help.
    Fatal(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RetryError {
    Exhausted { attempts: u32 },
    Fatal(String),
}

/// Something that can wait. Production sleeps; tests record.
pub trait Sleeper {
    fn sleep(&mut self, d: Duration);
}

pub struct ThreadSleeper;

impl Sleeper for ThreadSleeper {
    fn sleep(&mut self, d: Duration) {
        std::thread::sleep(d);
    }
}

/// Calls `op(attempt)` (attempt counts from 1) until it succeeds or the policy gives up.
/// Waits `policy.base` between attempts.
pub fn retry<T>(
    policy: &Policy,
    sleeper: &mut dyn Sleeper,
    op: &mut dyn FnMut(u32) -> Result<T, CallError>,
) -> Result<T, RetryError> {
    let mut attempt = 0;
    loop {
        attempt += 1;
        match op(attempt) {
            Ok(v) => return Ok(v),
            Err(_) if attempt >= policy.max_attempts => return Err(RetryError::Exhausted { attempts: attempt }),
            Err(_) => sleeper.sleep(policy.base),
        }
    }
}
