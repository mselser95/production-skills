package service.core

/** What deciding one event produced, as the caller and the metrics see it. */
enum Outcome:
  case Applied, Duplicate, Rejected, Invalid

  /** The lowercase name used in metric labels and in the HTTP body. */
  def label: String = this match
    case Applied   => "applied"
    case Duplicate => "duplicate"
    case Rejected  => "rejected"
    case Invalid   => "invalid"

/** Every way deciding an event can refuse. Domain refusals are values, never exceptions. */
enum DomainError:
  case InvalidEvent, AlreadySeen, InsufficientFunds, BalanceOverflow

  def outcome: Outcome = this match
    case InvalidEvent                        => Outcome.Invalid
    case AlreadySeen                         => Outcome.Duplicate
    case InsufficientFunds | BalanceOverflow => Outcome.Rejected

object Outcome:
  inline given CanEqual[Outcome, Outcome] = CanEqual.derived

object DomainError:
  inline given CanEqual[DomainError, DomainError] = CanEqual.derived
