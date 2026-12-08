package service.orchestration

import service.core.DomainError

/** Why a recovery did not happen. The message names the journal entry's index and id, never an amount. */
enum RecoveryError:
  /** The core refused the journal entry at `index` on replay: the journal holds something no admitted history can
    * contain.
    */
  case Refused(index: Int, id: String, reason: DomainError)

  /** `recover` ran on a service that had already recovered, failed to recover or applied a command. */
  case NotFresh

  def message: String = this match
    case Refused(index, id, reason) => s"journal entry $index (id $id) was refused on replay: $reason"
    case NotFresh                   => "the service is not fresh: recover runs once, before the first command"

object RecoveryError:
  inline given CanEqual[RecoveryError, RecoveryError] = CanEqual.derived
