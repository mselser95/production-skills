import threading
from collections.abc import Sequence
from datetime import UTC, datetime
from types import SimpleNamespace
from typing import cast

import pytest

from <PACKAGE>.adapters.outbound.memory_store import (
    InMemoryEventStore,
)
from <PACKAGE>.app.ledger_service import (
    LedgerService,
)
from <PACKAGE>.app.ports import (
    EventStore,
)
from <PACKAGE>.domain.errors import (
    AmountLimitExceeded,
    InsufficientFunds,
    InvalidAmount,
    RecoveryError,
    ZeroAmount,
)
from <PACKAGE>.domain.ledger import (
    Event,
    EventType,
    Outcome,
)
from <PACKAGE>.domain.money import (
    Amount,
)
from <PACKAGE>.platform.clock import (
    ManualClock,
)
from <PACKAGE>.platform.ids import (
    SequenceIds,
)

from tests.support.recorders import SpyRecorder

START = datetime(2026, 1, 1, tzinfo=UTC)


def make(store: EventStore | None = None) -> tuple[LedgerService, EventStore, SpyRecorder]:
    store = store if store is not None else InMemoryEventStore()
    spy = SpyRecorder()
    return LedgerService(store, ManualClock(START), SequenceIds(), spy), store, spy


# provenance: derived
# verifies: units_ledger/conservation
def test_deposit_and_withdraw_move_the_balance_and_verify() -> None:
    service, _, _ = make()
    service.deposit("10.00")
    receipt = service.withdraw("2.50")
    assert receipt.balance == Amount(750)
    assert service.balance().format() == "7.50"
    assert service.verify()


# provenance: derived
# verifies: units_ledger/idempotency
def test_a_repeated_event_id_is_journaled_and_counted_once() -> None:
    service, store, spy = make()
    first = service.deposit("5.00", event_id="k1")
    again = service.deposit("5.00", event_id="k1")
    assert (first.outcome, again.outcome) == (Outcome.APPLIED, Outcome.DUPLICATE)
    assert service.balance() == Amount(500)
    assert len(store.load()) == 1
    assert [labels["outcome"] for _, labels in spy.counters] == ["applied", "duplicate"]


# provenance: derived
# verifies: units_ledger/no_overdraft
def test_an_overdraft_is_refused_counted_and_not_journaled() -> None:
    service, store, spy = make()
    with pytest.raises(InsufficientFunds):
        service.withdraw("1.00")
    assert store.load() == ()
    assert spy.counters == [("svc_commands_total", {"command": "withdraw", "outcome": "rejected"})]


# provenance: derived
# verifies: units_ledger/amount_exactness
def test_an_invalid_amount_is_refused_and_counted() -> None:
    service, store, spy = make()
    with pytest.raises(InvalidAmount):
        service.deposit("1e3")
    assert store.load() == ()
    assert spy.counters == [
        ("svc_commands_total", {"command": "deposit", "outcome": "invalid_amount"})
    ]


# provenance: derived
# verifies: units_ledger/recovery_rebuild_from_log
def test_a_new_service_over_the_same_log_rebuilds_the_state() -> None:
    first, store, _ = make()
    first.deposit("3.00")
    first.deposit("4.00")
    second, _, _ = make(store)
    assert second.balance() == Amount(700)
    assert second.verify()


class BrokenStore:
    def append(self, _event: Event, _recorded_at: datetime) -> None:
        raise OSError("disk full")

    def load(self) -> tuple[Event, ...]:
        return ()


# provenance: derived
# verifies: units_ledger/journal_before_state
def test_a_failing_journal_leaves_the_state_unchanged() -> None:
    service, _, _ = make(BrokenStore())
    with pytest.raises(OSError, match="disk full"):
        service.deposit("1.00")
    assert service.balance() == Amount(0)


# provenance: derived
# verifies: units_ledger/journal_before_state
def test_the_journal_records_the_clock_time() -> None:
    class Spy(InMemoryEventStore):
        times: list[datetime]

        def append(self, event: Event, recorded_at: datetime) -> None:
            self.times = [*getattr(self, "times", []), recorded_at]
            super().append(event, recorded_at)

    store = Spy()
    service, _, _ = make(store)
    service.deposit("1.00")
    assert store.times == [START]


# provenance: derived
# verifies: units_ledger/single_writer
def test_concurrent_deposits_are_all_counted() -> None:
    service, _, _ = make()
    workers = [
        threading.Thread(target=lambda: [service.deposit("1.00") for _ in range(50)])
        for _ in range(8)
    ]
    for worker in workers:
        worker.start()
    for worker in workers:
        worker.join()
    assert service.balance() == Amount(40_000)
    assert service.verify()


# provenance: derived
# verifies: health_metrics_surface/spans
def test_each_command_runs_inside_its_span_and_sets_the_balance_gauge() -> None:
    service, _, spy = make()
    service.deposit("1.00")
    service.withdraw("1.00")
    assert spy.spans == [
        ("svc.deposit", {"event_type": "deposited"}),
        ("svc.withdraw", {"event_type": "withdrawn"}),
    ]
    assert spy.gauges == [
        ("svc_ledger_balance_minor", 100, {}),
        ("svc_ledger_balance_minor", 0, {}),
    ]


# provenance: derived
# verifies: units_ledger/amount_exactness
@pytest.mark.parametrize("text", ["0", "0.00"])
def test_a_zero_amount_is_refused_counted_and_not_journaled(text: str) -> None:
    service, store, spy = make()
    with pytest.raises(ZeroAmount):
        service.deposit(text)
    assert store.load() == ()
    assert spy.counters == [
        ("svc_commands_total", {"command": "deposit", "outcome": "invalid_amount"})
    ]


# provenance: derived
# verifies: units_ledger/amount_exactness
def test_an_amount_with_extra_fraction_digits_is_refused_not_rounded() -> None:
    service, store, _ = make()
    with pytest.raises(InvalidAmount):
        service.deposit("0.005")
    assert store.load() == ()
    assert service.balance() == Amount(0)


# provenance: derived
# verifies: units_ledger/amount_exactness
def test_two_maximum_deposits_are_refused_and_the_balance_stays_parseable() -> None:
    service, store, spy = make()
    service.deposit("999999999999999.99")
    with pytest.raises(AmountLimitExceeded):
        service.deposit("0.01")
    assert len(store.load()) == 1
    assert Amount.parse(service.balance().format()) == service.balance()
    assert spy.counters[-1] == (
        "svc_commands_total",
        {"command": "deposit", "outcome": "rejected"},
    )
    assert service.verify()


# provenance: derived
# verifies: units_ledger/amount_exactness
def test_an_amount_over_the_bound_is_refused_as_invalid() -> None:
    service, store, _ = make()
    with pytest.raises(InvalidAmount):
        service.deposit("1000000000000000.00")
    assert store.load() == ()


class JournalOnDisk:
    """A journal that holds `entries` as found on disk (any shape: that is the point)."""

    def __init__(self, entries: Sequence[object]) -> None:
        self.entries = list(entries)
        self.on_append: list[object] = []

    def append(self, event: Event, _recorded_at: datetime) -> None:
        for hook in self.on_append:
            cast("threading.Event", hook).set()
        self.entries.append(event)

    def load(self) -> Sequence[Event]:
        return cast("Sequence[Event]", tuple(self.entries))


def deposit(event_id: str, minor: int) -> Event:
    return Event(event_id, EventType.DEPOSITED, Amount(minor))


def withdrawal(event_id: str, minor: int) -> Event:
    return Event(event_id, EventType.WITHDRAWN, Amount(minor))


def forged(event_id: str, event_type: EventType, minor: int, **fields: object) -> Event:
    """An Event that bypassed its constructor checks, as a corrupt journal can hand back."""
    event = Event("seed", EventType.DEPOSITED, Amount(1))
    values = {"id": event_id, "type": event_type, "amount": Amount(minor), **fields}
    for name, value in values.items():
        object.__setattr__(event, name, value)
    return event


def recover_from(entries: Sequence[object]) -> LedgerService:
    return make(JournalOnDisk(entries))[0]


# provenance: derived
# verifies: units_ledger/recovery_rebuild_from_log
def test_a_new_service_over_the_same_journal_has_its_balance_and_knows_its_ids() -> None:
    first, store, _ = make()
    first.deposit("70", event_id="a")
    first.withdraw("20", event_id="b")
    second, _, _ = make(store)
    assert second.balance() == Amount(5000)
    assert second.deposit("70", event_id="a").outcome is Outcome.DUPLICATE
    assert second.withdraw("20", event_id="b").outcome is Outcome.DUPLICATE
    assert second.balance() == Amount(5000)
    assert len(store.load()) == 2
    assert second.deposit("5", event_id="c").outcome is Outcome.APPLIED
    assert make(store)[0].balance() == Amount(5500)


# provenance: derived
# verifies: units_ledger/journal_before_state
def test_the_journal_is_appended_before_the_state_advances() -> None:
    journal = JournalOnDisk([])
    service, _, _ = make(journal)
    seen: list[Amount] = []

    class Probe:
        def set(self) -> None:
            # the service holds its (non-reentrant) lock here: read the field, not balance()
            seen.append(service._state.balance)

    journal.on_append.append(Probe())
    service.deposit("10")
    assert seen == [Amount(0)]
    assert service.balance() == Amount(1000)


REFUSED = [
    pytest.param(
        [deposit("a", 5), withdrawal("w", 9191)],
        "entry 1 (id 'w')",
        "9191",
        id="uncovered-withdrawal",
    ),
    pytest.param(
        [deposit("a", 99999999999999999), deposit("b", 7373)],
        "entry 1 (id 'b')",
        "7373",
        id="past-the-ceiling",
    ),
    pytest.param([forged("", EventType.DEPOSITED, 4242)], "entry 0", "4242", id="empty-id"),
    pytest.param(
        [forged("x" * 129, EventType.DEPOSITED, 4343)], "entry 0", "4343", id="oversized-id"
    ),
    pytest.param(
        [deposit("a", 5), forged("z", EventType.DEPOSITED, 0)],
        "entry 1 (id 'z')",
        "minor",
        id="zero",
    ),
    pytest.param(
        [deposit("a", 9999), forged("k", cast("EventType", "bogus"), 8484)],
        "entry 1 (id 'k')",
        "8484",
        id="unknown-type-never-read-as-a-withdrawal",
    ),
    pytest.param(
        [deposit("a", 5), deposit("a", 3131)], "entry 1 (id 'a')", "3131", id="duplicate-id"
    ),
]


# provenance: derived
# verifies: units_ledger/recovery_rebuild_from_log
@pytest.mark.parametrize(("entries", "named", "never"), REFUSED)
def test_a_journal_entry_the_rules_refuse_fails_recovery_naming_the_entry_never_an_amount(
    entries: list[Event], named: str, never: str
) -> None:
    with pytest.raises(RecoveryError) as failure:
        recover_from(entries)
    assert named in str(failure.value)
    assert never not in str(failure.value)


MALFORMED = [
    pytest.param(None, id="none"),
    pytest.param("deposit 5", id="string"),
    pytest.param(7, id="number"),
    pytest.param(SimpleNamespace(), id="empty-object"),
    pytest.param(SimpleNamespace(id="q", type=EventType.DEPOSITED), id="missing-amount"),
    pytest.param(
        SimpleNamespace(id="q", type=EventType.DEPOSITED, amount=Amount(5)), id="not-an-event"
    ),
    pytest.param(forged("q", EventType.DEPOSITED, 5, amount=5), id="amount-of-the-wrong-type"),
    pytest.param(forged("q", EventType.DEPOSITED, 5, id=7), id="id-of-the-wrong-type"),
]


# provenance: derived
# verifies: units_ledger/recovery_rebuild_from_log
@pytest.mark.parametrize("entry", MALFORMED)
def test_a_malformed_journal_entry_takes_the_same_fault_path(entry: object) -> None:
    with pytest.raises(RecoveryError, match=r"entry 1\b"):
        recover_from([deposit("a", 5), entry])


# provenance: derived
# verifies: units_ledger/recovery_rebuild_from_log
def test_an_id_that_is_not_a_valid_id_is_not_echoed() -> None:
    with pytest.raises(RecoveryError, match="entry 0 is malformed") as failure:
        recover_from([forged("has\nnewline" + "y" * 200, EventType.DEPOSITED, 1)])
    assert "newline" not in str(failure.value)


# provenance: derived
# verifies: units_ledger/recovery_rebuild_from_log
def test_a_clean_journal_still_recovers() -> None:
    assert recover_from([deposit("a", 70), withdrawal("b", 20)]).balance() == Amount(50)
