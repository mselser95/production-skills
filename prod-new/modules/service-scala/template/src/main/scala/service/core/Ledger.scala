package service.core

/** Units ledger: an immutable value holding only the balance. Deciding an event never mutates it and never performs
  * I/O, so the rules (conservation, no overdraft, idempotency) are testable without a process. The set of ids already
  * seen is NOT held here: a value that carried it would copy it on every applied event (quadratic in the number of
  * events) and could never forget an id. The caller owns that index, bounded, and passes the answer in as
  * `alreadySeen`.
  */
final class Ledger private (val balance: Long):

  /** Decides one event against this ledger: the next ledger, or the reason it was refused. A balance that would
    * overflow is a refusal.
    */
  def decide(event: Event, alreadySeen: Boolean): Either[DomainError, Ledger] =
    if !event.valid then Left(DomainError.InvalidEvent)
    else if alreadySeen then Left(DomainError.AlreadySeen)
    else
      event.kind match
        case Kind.Deposit =>
          if balance > Long.MaxValue - event.amount then Left(DomainError.BalanceOverflow)
          else Right(Ledger(balance + event.amount))
        case Kind.Withdraw =>
          if balance < event.amount then Left(DomainError.InsufficientFunds)
          else Right(Ledger(balance - event.amount))

object Ledger:
  val empty: Ledger = Ledger(0L)
