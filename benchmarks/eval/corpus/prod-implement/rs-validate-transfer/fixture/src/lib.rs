//! Request validation for POST /transfers.

/// The request exactly as it arrived: every field is a string.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawTransfer {
    pub from: String,
    pub to: String,
    pub amount: String,
    pub currency: String,
    pub memo: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Validated {
    pub from: String,
    pub to: String,
    pub amount_cents: u64,
    pub currency: String,
    pub memo: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FieldError {
    pub field: &'static str,
    pub code: &'static str,
}

fn err(field: &'static str, code: &'static str) -> FieldError {
    FieldError { field, code }
}

pub fn validate(raw: &RawTransfer) -> Result<Validated, Vec<FieldError>> {
    let mut errs = Vec::new();
    if raw.from.is_empty() {
        errs.push(err("from", "empty"));
    }
    if raw.to.is_empty() {
        errs.push(err("to", "empty"));
    }
    let cents = match raw.amount.parse::<f64>() {
        Ok(v) if v > 0.0 => (v * 100.0) as u64,
        _ => {
            errs.push(err("amount", "format"));
            0
        }
    };
    if raw.currency.is_empty() {
        errs.push(err("currency", "unsupported"));
    }
    if !errs.is_empty() {
        return Err(errs);
    }
    Ok(Validated { from: raw.from.clone(), to: raw.to.clone(), amount_cents: cents, currency: raw.currency.clone(), memo: raw.memo.clone() })
}
