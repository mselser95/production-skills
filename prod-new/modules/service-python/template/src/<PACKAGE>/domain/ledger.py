"""The ledger decision function: apply(state, event) -> decision.

Idempotent by event id: applying the same id twice has the economic effect once. The state
is immutable; ``version`` counts events actually admitted (a duplicate does not bump it).
Limitation, deliberate and shared with the reference template: a duplicate is recognised by
id alone, a repeated id carrying a different amount is treated as the same event.
"""

from collections.abc import Iterable
from dataclasses import dataclass, field
from enum import Enum
from typing import assert_never

from <PACKAGE>.domain.errors import (
    DomainError,
    InvalidEvent,
    RecoveryError,
    ZeroAmount,
)
from <PACKAGE>.domain.money import (
    Amount,
)

MAX_EVENT_ID_LENGTH = 128


class EventType(Enum):
    DEPOSITED = "deposited"
    WITHDRAWN = "withdrawn"


class Outcome(Enum):
    APPLIED = "applied"
    DUPLICATE = "duplicate"


@dataclass(frozen=True, slots=True)
class Event:
    id: str
    type: EventType
    amount: Amount

    def __post_init__(self) -> None:
        if not isinstance(self.id, str) or not 0 < len(self.id) <= MAX_EVENT_ID_LENGTH:
            raise InvalidEvent("an event id is 1 to 128 characters")
        if not isinstance(self.type, EventType):
            raise InvalidEvent("an event type is deposited or withdrawn")
        if self.amount.minor == 0:
            raise ZeroAmount("a zero amount is not an event")


@dataclass(frozen=True, slots=True)
class State:
    balance: Amount = field(default_factory=lambda: Amount(0))
    applied: frozenset[str] = frozenset()
    version: int = 0


@dataclass(frozen=True, slots=True)
class Decision:
    state: State
    outcome: Outcome


def apply(state: State, event: Event) -> Decision:
    """Fold one event into the state.

    Raises InvalidEvent for a type that is not an EventType member (an object that bypassed
    ``Event.__post_init__``), InsufficientFunds on an uncovered withdrawal, AmountLimitExceeded on a
    deposit that would push the balance past the bound. Every kind is handled explicitly: a new
    EventType member fails the type check (``assert_never``) until the match handles it.
    """
    if not isinstance(event.type, EventType):
        raise InvalidEvent("an event type is deposited or withdrawn")
    if event.id in state.applied:
        return Decision(state, Outcome.DUPLICATE)
    match event.type:
        case EventType.DEPOSITED:
            balance = state.balance.plus(event.amount)
        case EventType.WITHDRAWN:
            balance = state.balance.minus(event.amount)
        case _:
            assert_never(event.type)
    admitted = State(balance, state.applied | {event.id}, state.version + 1)
    return Decision(admitted, Outcome.APPLIED)


def _valid_id(value: object) -> bool:
    return isinstance(value, str) and 0 < len(value) <= MAX_EVENT_ID_LENGTH


def _well_formed(entry: object) -> bool:
    return (
        isinstance(entry, Event)
        and _valid_id(entry.id)
        and isinstance(entry.type, EventType)
        and isinstance(entry.amount, Amount)
        and entry.amount.minor > 0
    )


def recover(journal: Iterable[object]) -> State:
    """Rebuild the state from the journal on start.

    Only admitted events are ever journalled and the applied-id set is unbounded, so EVERY entry
    must apply: the first one that is malformed, that the rules refuse, or whose id was already
    folded is corruption. Raises RecoveryError naming the entry index and its id (an id that is
    not a valid id is not echoed), never an amount; no partial state is returned.
    """
    state = State()
    for index, entry in enumerate(journal):
        named = f" (id {entry.id!r})" if isinstance(entry, Event) and _valid_id(entry.id) else ""
        prefix = f"journal is corrupt: entry {index}{named}"
        suffix = "refusing to serve a partial ledger"
        if not _well_formed(entry) or not isinstance(entry, Event):
            raise RecoveryError(f"{prefix} is malformed; {suffix}")
        try:
            decision = apply(state, entry)
        except DomainError as error:
            raise RecoveryError(
                f"{prefix} is refused by the rules ({type(error).__name__}); {suffix}"
            ) from error
        if decision.outcome is not Outcome.APPLIED:
            raise RecoveryError(f"{prefix} repeats an id already in the journal; {suffix}")
        state = decision.state
    return state


def conserved(state: State, events: Iterable[Event]) -> bool:
    """Invariant: the balance equals deposits minus withdrawals of the distinct admitted events."""
    seen: set[str] = set()
    total = 0
    for event in events:
        if event.id in seen:
            continue
        seen.add(event.id)
        total += event.amount.minor if event.type is EventType.DEPOSITED else -event.amount.minor
    return state.balance.minor == total and seen == state.applied
