Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`cargo test --offline`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket AUD-208. The audit-log API pages with `page_by_offset`, and clients that walk the log while the retention job runs or new events arrive see duplicates and miss events. Add cursor paging to `EventStore` in `src/lib.rs`: `list(&self, cursor: Option<&str>, limit: usize) -> Result<Page, ListError>`, with new public types `Page { items: Vec<Event>, next_cursor: Option<String> }` and `ListError { BadLimit, BadCursor }`. `page_by_offset` stays as it is.
- Events come back in ascending id order. `cursor: None` starts from the oldest stored event; a cursor returned as `next_cursor` continues right after the last event of that page.
- `limit` must be between 1 and 100 inclusive, otherwise `Err(ListError::BadLimit)`.
- A cursor is an opaque string. `Err(ListError::BadCursor)` for: the empty string, a string longer than 64 characters, or one containing any character outside `A-Z a-z 0-9 - _`. Every cursor the store itself hands out must be accepted, and must keep working after retention has purged the event it points at.
- `next_cursor` is `Some` only when at least one more event exists after the page, so a walk that ends exactly on a page boundary does not need an extra empty page. An empty store gives an empty page and `None`.
- Walking with the cursors must neither repeat nor skip an event that stays stored: events appended between two calls show up in later pages, and events purged between two calls (even ones the client already received) do not shift what follows.

Existing tests must keep passing.
