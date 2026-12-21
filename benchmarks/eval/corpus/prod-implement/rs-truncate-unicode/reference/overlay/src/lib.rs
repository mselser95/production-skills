//! Text helpers for list views.

const ELLIPSIS: &str = "\u{2026}";

fn is_mark(c: char) -> bool {
    matches!(c, '\u{0300}'..='\u{036F}' | '\u{FE0F}')
}

/// The longest prefix of whole clusters (a char plus its combining marks) that fits in `max_bytes`.
pub fn truncate_bytes(s: &str, max_bytes: usize) -> &str {
    if s.len() <= max_bytes {
        return s;
    }
    let mut end = 0;
    for (i, c) in s.char_indices() {
        if i > max_bytes {
            break;
        }
        if i == 0 || !is_mark(c) {
            end = i;
        }
    }
    &s[..end]
}

/// Cuts `s` to at most `max_bytes` bytes without splitting a char or a cluster.
pub fn truncate(s: &str, max_bytes: usize) -> String {
    truncate_bytes(s, max_bytes).to_string()
}

/// Like `truncate`, but marks the cut with `…`; the whole result stays within `max_bytes`.
pub fn truncate_ellipsis(s: &str, max_bytes: usize) -> String {
    if s.len() <= max_bytes {
        return s.to_string();
    }
    if max_bytes < ELLIPSIS.len() {
        return String::new();
    }
    format!("{}{}", truncate_bytes(s, max_bytes - ELLIPSIS.len()), ELLIPSIS)
}
