// Explicit domain error types. Callers match on the class, never on a message.

/** Base class of every error the domain raises on purpose. */
export class DomainError extends Error {
  override name = "DomainError";
}

/** The text or value is not a valid non-negative amount. */
export class InvalidAmount extends DomainError {
  override name = "InvalidAmount";
}

/** An event is malformed (for example an empty or oversized id). */
export class InvalidEvent extends DomainError {
  override name = "InvalidEvent";
}

/** A withdrawal exceeds the balance; the balance is never allowed to go negative. */
export class InsufficientFunds extends DomainError {
  override name = "InsufficientFunds";
}

/** An amount or a balance would exceed the one upper bound (`MAX_MINOR`). */
export class AmountLimitExceeded extends InvalidAmount {
  override name = "AmountLimitExceeded";
}

/** A deposit or withdrawal of zero minor units: it changes nothing, so it is no event. */
export class ZeroAmount extends InvalidAmount {
  override name = "ZeroAmount";
}

/**
 * The journal holds an entry the rules refuse, so the state cannot be rebuilt and the service must
 * not start. The message names the entry index and its id (never an amount).
 */
export class RecoveryError extends DomainError {
  override name = "RecoveryError";
}
