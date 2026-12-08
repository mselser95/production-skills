"""TEST SUPPORT ONLY: a lenient pure fold and a constructor-bypassing event.

``replay`` folds already-valid events, skipping a repeated id and validating nothing; it is NOT
recovery. The strict all-or-nothing rebuild is ``recover`` in ``domain/ledger.py``, and the
architecture test refuses any import of ``tests`` from ``src``, so production code cannot reach
this module.
"""

from collections.abc import Iterable

from <PACKAGE>.domain.ledger import Event, State, apply
from <PACKAGE>.domain.money import Amount


def replay(events: Iterable[Event]) -> State:
    state = State()
    for event in events:
        state = apply(state, event).state
    return state


def forged_event(event_id: str, kind: object, amount: Amount) -> Event:
    """An Event that skipped ``__post_init__``: any ``type`` (a corrupt or hand-built object)."""
    forged = object.__new__(Event)
    object.__setattr__(forged, "id", event_id)
    object.__setattr__(forged, "type", kind)
    object.__setattr__(forged, "amount", amount)
    return forged
