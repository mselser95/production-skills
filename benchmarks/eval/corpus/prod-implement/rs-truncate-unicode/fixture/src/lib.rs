//! Text helpers for list views.

/// Cuts `s` to at most `max_bytes` bytes.
pub fn truncate(s: &str, max_bytes: usize) -> String {
    s[..max_bytes.min(s.len())].to_string()
}
