package service.core

/** The two commands the ledger knows. */
enum Kind:
  case Deposit, Withdraw

  /** The lowercase name used in metrics, spans and logs. */
  def label: String = this match
    case Deposit  => "deposit"
    case Withdraw => "withdraw"

/** One ledger command with a caller-chosen id: the id makes a re-delivery harmless. */
final case class Event(id: String, kind: Kind, amount: Long):

  /** An event is admissible when its id is bounded and non-empty and its amount is positive. */
  def valid: Boolean = id.nonEmpty && id.length <= Event.MaxIdLength && amount > 0

object Event:
  inline given CanEqual[Event, Event] = CanEqual.derived
  val MaxIdLength: Int = 64

object Kind:
  inline given CanEqual[Kind, Kind] = CanEqual.derived
