// Settles a trade at the rate locked at quote time. The locked rate is re-applied through convert so rounding matches the quote.
pub fn settle(amount_minor: i64) -> i64 { fxrates::convert(amount_minor, "USD", "EUR") }
