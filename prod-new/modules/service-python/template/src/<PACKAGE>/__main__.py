"""Composition root: wires ports to adapters, runs the server, shuts down cleanly.

No business logic lives here. ``build`` is the wiring (testable without a socket);
``run`` serves until ``stop`` is set or ``interrupted()`` is true; ``main`` binds SIGINT, SIGTERM
and SIGHUP to a flag that ``interrupted()`` reads (a handler that took a lock could deadlock).

Shutdown sequence: stop accepting, close the listening socket (new connections are refused),
let in-flight requests finish for up to ``SHUTDOWN_GRACE_SECONDS``, then exit. Exit codes:
0 drained (or idle), 2 configuration refused, 3 requests were abandoned at the grace deadline,
4 recovery refused (the journal holds an entry the rules refuse: nothing was ever served).
SIGHUP drains like SIGTERM (there is no config reload). A second signal during the drain is
ignored: it does not shorten the grace period.
"""

import logging
import signal
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass

from <PACKAGE>.adapters.inbound.http_api import (
    Api,
)
from <PACKAGE>.adapters.inbound.http_server import (
    make_server,
)
from <PACKAGE>.adapters.outbound.memory_store import (
    InMemoryEventStore,
)
from <PACKAGE>.app.ledger_service import (
    LedgerService,
)
from <PACKAGE>.domain.errors import (
    RecoveryError,
)
from <PACKAGE>.platform import (
    config as configuration,
)
from <PACKAGE>.platform.clock import (
    SystemClock,
)
from <PACKAGE>.platform.ids import (
    UuidIds,
)
from <PACKAGE>.platform.observability import (
    MetricsRecorder,
)

_LOG = logging.getLogger("<PACKAGE>")
SHUTDOWN_POLL_SECONDS = 0.05  # how quickly server.shutdown() is noticed
STOP_POLL_SECONDS = 0.05  # how often the main thread looks at the stop flag and the signal flag
SHUTDOWN_GRACE_SECONDS = 10.0  # in-flight requests get this long to finish after a signal
EXIT_OK = 0
EXIT_CONFIG = 2
EXIT_ABANDONED = 3
EXIT_RECOVERY = 4


@dataclass(frozen=True, slots=True)
class Runtime:
    api: Api
    service: LedgerService
    recorder: MetricsRecorder


def build(cfg: configuration.Config) -> Runtime:
    recorder = MetricsRecorder()
    service = LedgerService(InMemoryEventStore(), SystemClock(), UuidIds(), recorder)
    recorder.gauge("svc_build_info", 1, revision=cfg.revision)
    return Runtime(Api(service, recorder.render, cfg.api_token), service, recorder)


def _ignore_port(_port: int) -> None:
    return None


def _never() -> bool:
    return False


def run(
    cfg: configuration.Config,
    stop: threading.Event,
    on_ready: Callable[[int], None] = _ignore_port,
    grace: float = SHUTDOWN_GRACE_SECONDS,
    interrupted: Callable[[], bool] = _never,
) -> int:
    """Serve until ``stop`` is set or ``interrupted()``; stop accepting, drain, return the code.

    The drain lasts up to ``grace`` seconds.

    0 when every in-flight request finished (or none was running); 3 when some were abandoned.
    """
    runtime = build(cfg)
    server = make_server(runtime.api, cfg.host, cfg.port)
    port = int(server.server_address[1])
    thread = threading.Thread(
        target=lambda: server.serve_forever(poll_interval=SHUTDOWN_POLL_SECONDS),
        name="http",
        daemon=True,
    )
    thread.start()
    _LOG.info("serving on %s:%d (revision %s)", cfg.host, port, cfg.revision)
    on_ready(port)
    try:
        # Lock-free polling: Event.set() and Event.wait() take the Event's non-reentrant lock, and a
        # Python signal handler runs on THIS thread between bytecodes, even inside wait() with that
        # lock held; a handler calling stop.set() would then deadlock on it. So the handler only
        # sets a plain flag (``interrupted``), and this loop reads it (is_set() takes no lock).
        while not (stop.is_set() or interrupted()):
            time.sleep(STOP_POLL_SECONDS)
    finally:
        server.shutdown()
        server.server_close()  # the listener is closed: new connections are refused
        thread.join(timeout=10)
    drained = server.drain(grace)
    _LOG.info("stopped" if drained else "stopped: requests abandoned at the grace deadline")
    return EXIT_OK if drained else EXIT_ABANDONED


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    try:
        cfg = configuration.load()
    except configuration.ConfigError as err:
        _LOG.error("configuration refused: %s", err)
        return EXIT_CONFIG
    stop = threading.Event()
    signalled = [False]  # the handler takes no lock: it only stores into this list
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda _signum, _frame: signalled.__setitem__(0, True))
    try:
        return run(cfg, stop, interrupted=lambda: signalled[0])
    except RecoveryError as err:  # raised by build(), before a socket exists
        _LOG.error("recovery refused: %s", err)
        return EXIT_RECOVERY


if __name__ == "__main__":
    raise SystemExit(main())
