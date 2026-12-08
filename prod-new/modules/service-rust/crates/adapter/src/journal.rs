//! In-memory `Journal`. Lost on restart: a scaffold choice, like
//! `MemoryStore`. No durable journal exists in this template, so corruption
//! is injected THROUGH THE PORT: [`MemoryJournal::with_entries`] hands
//! recovery any entries, valid or not, and the `fail_*` switches make the
//! next append or read refuse. They exist for tests and cost nothing in a
//! normal start (the shipped binary starts from an empty journal).
use std::sync::{Mutex, PoisonError};

use svc_app::{Journal, JournalError};
use svc_domain::JournalEntry;

#[derive(Default)]
struct Inner {
    entries: Vec<JournalEntry>,
    fail_appends: usize,
    fail_reads: usize,
}

/// The journal behind a lock.
#[derive(Default)]
pub struct MemoryJournal {
    inner: Mutex<Inner>,
}

impl MemoryJournal {
    /// An empty journal.
    pub fn new() -> Self {
        Self::default()
    }

    /// A journal already holding `entries`, taken as they are (fault injection).
    pub fn with_entries(entries: Vec<JournalEntry>) -> Self {
        Self {
            inner: Mutex::new(Inner {
                entries,
                ..Inner::default()
            }),
        }
    }

    /// Makes the next `n` appends fail (and store nothing).
    pub fn fail_appends(&self, n: usize) {
        self.lock().fail_appends = n;
    }

    /// Makes the next `n` reads fail.
    pub fn fail_reads(&self, n: usize) {
        self.lock().fail_reads = n;
    }

    /// What is stored now (test inspection).
    pub fn entries(&self) -> Vec<JournalEntry> {
        self.lock().entries.clone()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl Journal for MemoryJournal {
    fn append(&self, entry: &JournalEntry) -> Result<(), JournalError> {
        let mut inner = self.lock();
        if inner.fail_appends > 0 {
            inner.fail_appends -= 1;
            return Err(JournalError("injected append failure".to_owned()));
        }
        inner.entries.push(entry.clone());
        Ok(())
    }

    fn read_all(&self) -> Result<Vec<JournalEntry>, JournalError> {
        let mut inner = self.lock();
        if inner.fail_reads > 0 {
            inner.fail_reads -= 1;
            return Err(JournalError("injected read failure".to_owned()));
        }
        Ok(inner.entries.clone())
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]
    use super::*;

    fn entry(id: &str) -> JournalEntry {
        JournalEntry {
            id: id.to_owned(),
            kind: "deposit".to_owned(),
            units: 1,
        }
    }

    #[test]
    fn appends_are_read_back_in_order() {
        let j = MemoryJournal::new();
        j.append(&entry("a")).unwrap();
        j.append(&entry("b")).unwrap();
        let ids: Vec<String> = j.read_all().unwrap().into_iter().map(|e| e.id).collect();
        assert_eq!(ids, ["a", "b"]);
    }

    #[test]
    fn an_injected_append_failure_stores_nothing_and_clears_itself() {
        let j = MemoryJournal::new();
        j.fail_appends(1);
        assert!(j.append(&entry("a")).is_err());
        assert!(j.entries().is_empty());
        j.append(&entry("a")).unwrap();
        assert_eq!(j.entries().len(), 1);
    }

    #[test]
    fn an_injected_read_failure_clears_itself() {
        let j = MemoryJournal::with_entries(vec![entry("a")]);
        j.fail_reads(1);
        assert!(j.read_all().is_err());
        assert_eq!(j.read_all().unwrap().len(), 1);
    }
}
