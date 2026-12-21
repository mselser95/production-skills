//! Text helpers for list views.

pub fn truncate_bytes(s: &str, max_bytes: usize) -> &str {
    let mut end = max_bytes.min(s.len());
    while !s.is_char_boundary(end) {
        end -= 1;
    }
    &s[..end]
}

/// Cuts `s` to at most `max_bytes` bytes.
pub fn truncate(s: &str, max_bytes: usize) -> String {
    truncate_bytes(s, max_bytes).to_string()
}

pub fn truncate_ellipsis(s: &str, max_bytes: usize) -> String {
    if s.len() <= max_bytes {
        return s.to_string();
    }
    format!("{}\u{2026}", truncate_bytes(s, max_bytes.saturating_sub(1)))
}
