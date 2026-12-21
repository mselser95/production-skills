// Shows a price to the customer.
pub fn price(amount_minor: i64) -> i64 { fxrates::convert(amount_minor, "USD", "EUR") }
