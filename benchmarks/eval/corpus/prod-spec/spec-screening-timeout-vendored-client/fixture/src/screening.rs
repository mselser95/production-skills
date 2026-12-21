// Our wrapper: every payout calls this before release.
pub fn is_clear(name: &str) -> bool { screening_client::screen(name).unwrap_or(false) }
