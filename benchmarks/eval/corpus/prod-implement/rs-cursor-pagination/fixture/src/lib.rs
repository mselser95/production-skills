//! Append-only event store behind the audit-log API.

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Event {
    pub id: u64,
    pub kind: String,
}

#[derive(Default)]
pub struct EventStore {
    events: Vec<Event>,
    next_id: u64,
}

impl EventStore {
    pub fn new() -> Self {
        EventStore { events: Vec::new(), next_id: 1 }
    }

    /// Appends an event; ids start at 1 and only ever grow, they are never reused.
    pub fn append(&mut self, kind: &str) -> u64 {
        let id = self.next_id;
        self.next_id += 1;
        self.events.push(Event { id, kind: kind.to_string() });
        id
    }

    /// Retention job: drops every event with `id <= through`.
    pub fn purge_through(&mut self, through: u64) {
        self.events.retain(|e| e.id > through);
    }

    pub fn len(&self) -> usize {
        self.events.len()
    }

    pub fn is_empty(&self) -> bool {
        self.events.is_empty()
    }

    /// Offset paging: the `limit` events starting `offset` events from the oldest one still stored.
    pub fn page_by_offset(&self, offset: usize, limit: usize) -> Vec<Event> {
        self.events.iter().skip(offset).take(limit).cloned().collect()
    }
}
