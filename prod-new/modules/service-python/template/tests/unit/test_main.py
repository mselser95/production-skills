import http.client
import os
import signal
import threading

import pytest

from <PACKAGE> import (
    __main__ as root,
)
from <PACKAGE>.domain.ledger import (
    Event,
    EventType,
)
from <PACKAGE>.domain.money import (
    Amount,
)
from <PACKAGE>.platform.config import (
    Config,
)


def cfg(port: int = 0) -> Config:
    return Config("127.0.0.1", port, "t" * 32, "rev-1")


# provenance: derived
# verifies: composition_wiring
def test_build_wires_the_service_and_emits_build_info() -> None:
    runtime = root.build(cfg())
    response = runtime.api.handle("GET", "/metrics", {}, b"")
    assert 'svc_build_info{revision="rev-1"} 1' in response.body.decode()


# provenance: derived
# verifies: clean_shutdown
def test_run_serves_until_stopped_then_releases_the_port() -> None:
    stop, ready = threading.Event(), threading.Event()
    ports: list[int] = []
    result: list[int] = []

    def on_ready(port: int) -> None:
        ports.append(port)
        ready.set()

    thread = threading.Thread(target=lambda: result.append(root.run(cfg(), stop, on_ready)))
    thread.start()
    assert ready.wait(timeout=5)
    connection = http.client.HTTPConnection("127.0.0.1", ports[0], timeout=5)
    connection.request("GET", "/healthz")
    assert connection.getresponse().status == 200
    connection.close()
    stop.set()
    thread.join(timeout=10)
    assert not thread.is_alive()
    assert result == [0]
    with pytest.raises(OSError):  # noqa: PT011 - any refusal proves the socket is closed
        http.client.HTTPConnection("127.0.0.1", ports[0], timeout=2).request("GET", "/healthz")


# provenance: derived
# verifies: refuses_bad_config
def test_main_exits_2_without_a_token(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("SVC_API_TOKEN", raising=False)
    assert root.main() == 2


# provenance: derived
# verifies: clean_shutdown
def test_main_shuts_down_cleanly_on_sigterm(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("SVC_API_TOKEN", "t" * 32)
    monkeypatch.setenv("SVC_PORT", "0")
    saved = {s: signal.getsignal(s) for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    timer = threading.Timer(0.3, os.kill, args=(os.getpid(), signal.SIGTERM))
    timer.start()
    try:
        assert root.main() == 0
    finally:
        timer.cancel()
        for signum, handler in saved.items():
            signal.signal(signum, handler if handler is not None else signal.SIG_DFL)


class CorruptJournal:
    """A journal that repeats an id: corruption, since the applied-id set is unbounded."""

    def append(self, _event: Event, _recorded_at: object) -> None:
        raise AssertionError("nothing is served from a corrupt journal")

    def load(self) -> tuple[Event, ...]:
        entry = Event("a", EventType.DEPOSITED, Amount(5))
        return (entry, entry)


# provenance: derived
# verifies: units_ledger/recovery_rebuild_from_log
def test_main_exits_4_on_a_corrupt_journal_before_anything_listens(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    monkeypatch.setenv("SVC_API_TOKEN", "t" * 32)
    monkeypatch.setenv("SVC_PORT", "0")
    monkeypatch.setattr(root, "InMemoryEventStore", CorruptJournal)
    monkeypatch.setattr(
        root,
        "make_server",
        lambda *_args: pytest.fail("a listener was created for a corrupt journal"),
    )
    assert root.main() == 4
    assert "entry 1 (id 'a')" in caplog.text
    assert "5" not in caplog.text.split("entry 1")[1].split(";")[0]
