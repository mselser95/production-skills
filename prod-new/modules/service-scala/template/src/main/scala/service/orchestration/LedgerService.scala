package service.orchestration

import scala.util.control.NonFatal

import service.core.{Event, Ledger, Outcome}

/** The single writer: decides with the pure core, journals BEFORE advancing the state, then reports. A failing journal
  * leaves the state untouched and is counted as a failed command before the exception propagates. The duplicate check,
  * the journal append and the index update happen under one lock. The journal is the source of truth: `recover`
  * rebuilds the balance and the idempotency window from it, so a restarted writer (a new instance over the same
  * journal) continues where the crashed one stopped, and a crash between the append and the index update cannot apply
  * an event twice. Nothing a reporter does (metrics, spans) can change the state: the state moves only after the
  * journal accepted the event, and only the core decides it.
  */
final class LedgerService(
    store: EventStore,
    telemetry: Telemetry,
    idempotencyWindow: Int = LedgerService.DefaultWindow
):
  private enum State:
    case Unrecovered, Recovered, Failed
  private object State:
    inline given CanEqual[State, State] = CanEqual.derived

  // volatile: readiness reads it WITHOUT the writer's lock, so a slow journal append cannot make /readyz hang
  @volatile private var state: State = State.Unrecovered
  private var ledger: Ledger = Ledger.empty
  private var seen = SeenWindow(idempotencyWindow)

  /** True once `recover` succeeded: until then, and after a failed recovery, the service refuses every command. */
  def recovered: Boolean = state == State.Recovered

  /** True after a recovery that failed: final for this process. */
  def recoveryFailed: Boolean = state == State.Failed

  private def requireRecovered(): Unit =
    if state != State.Recovered then throw IllegalStateException("the service has not recovered its journal")

  /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
  def apply(event: Event): Outcome = synchronized:
    requireRecovered()
    val command = event.kind.label
    telemetry.span("svc." + command):
      ledger.decide(event, seen.contains(event.id)) match
        case Right(next) =>
          try store.append(event)
          catch
            case NonFatal(e) =>
              // the journal's exception is the one the caller must see: a failing counter is attached to it, never in its place
              try telemetry.commandFailed(command)
              catch case NonFatal(t) => e.addSuppressed(t)
              throw e
          ledger = next
          seen.add(event.id)
          telemetry.balance(next.balance)
          telemetry.command(command, Outcome.Applied)
          Outcome.Applied
        case Left(error) =>
          telemetry.command(command, error.outcome)
          error.outcome

  /** Rebuilds the state from the journal, once, before the first command. EVERY entry is applied, in order, whatever
    * the idempotency window says: the journal holds only admitted events, and one id may appear twice in it (it left
    * the bounded window between its two applications). An id that occurs twice ends at the position of its LAST
    * occurrence in the window. An entry the core refuses (an invalid event, a withdrawal the balance cannot cover)
    * fails the recovery, naming its index and id: nothing is published, the state stays empty and the service keeps
    * refusing every command. The balance is published once, on success.
    */
  def recover(journal: Iterable[Event]): Either[RecoveryError, Unit] = synchronized:
    if state != State.Unrecovered then Left(RecoveryError.NotFresh)
    else
      val candidate = SeenWindow(idempotencyWindow)
      val rebuilt = journal.iterator.zipWithIndex.foldLeft[Either[RecoveryError, Ledger]](Right(Ledger.empty)):
        case (Right(current), (event, index)) =>
          current.decide(event, false) match
            case Right(next) =>
              candidate.add(event.id)
              Right(next)
            case Left(reason) => Left(RecoveryError.Refused(index, event.id, reason))
        case (failed, _) => failed
      rebuilt match
        case Right(done) =>
          ledger = done
          seen = candidate
          state = State.Recovered
          // best effort: a failing gauge must not undo a recovery that succeeded (the next applied command republishes it)
          try telemetry.balance(done.balance)
          catch case NonFatal(_) => ()
          Right(())
        case Left(error) =>
          state = State.Failed
          Left(error)

  def balance: Long = synchronized:
    requireRecovered()
    ledger.balance

  /** The idempotency window's members, oldest first (what a restarted writer must reproduce). */
  def windowMembers: Vector[String] = synchronized(seen.members)

object LedgerService:
  val DefaultWindow: Int = 100_000
