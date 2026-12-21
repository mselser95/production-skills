"""Worker-side scenarios for impl-webhook-dedupe. Runs in a WORKER process that imports the agent's code; it only returns data."""
import threading

from hooks.receiver import Receiver


class Gate:
    """an apply() whose calls park until released; records every call."""

    def __init__(self, fail_first=False):
        self.release = threading.Event()
        self.entered = threading.Event()
        self.calls = []
        self.fail_first = fail_first
        self._lock = threading.Lock()

    def __call__(self, ev):
        with self._lock:
            self.calls.append(ev["id"])
            n = len(self.calls)
        self.entered.set()
        self.release.wait(5)
        if self.fail_first and n == 1:
            raise RuntimeError("downstream failed")


def _spawn(r, ev, results, key):
    def go():
        try:
            results[key] = r.handle(ev)
        except Exception as e:  # noqa: BLE001
            results[key] = {"exc": type(e).__name__}
    t = threading.Thread(target=go, daemon=True)
    t.start()
    return t


def _exc(f):
    try:
        return f()
    except Exception as e:  # noqa: BLE001
        return {"exc": type(e).__name__}


def sequential():
    got = []
    r = Receiver(got.append)
    res = [r.handle({"id": "a", "type": "t"}), r.handle({"id": "a", "type": "t"}), r.handle({"id": "b", "type": "t"})]
    return {"res": res, "applied": [e["id"] for e in got]}


def bad_ids(events):
    got = []
    r = Receiver(got.append)
    return {"res": [_exc(lambda ev=ev: r.handle(ev)) for ev in events], "applied": len(got)}


def exception_propagates():
    calls = []

    def apply(ev):
        calls.append(1)
        if len(calls) == 1:
            raise RuntimeError("boom")
    r = Receiver(apply)
    return {"first": _exc(lambda: r.handle({"id": "x"})), "second": r.handle({"id": "x"}), "third": r.handle({"id": "x"}), "calls": len(calls)}


def same_id_in_flight():
    g = Gate()
    r = Receiver(g)
    res = {}
    ts = [_spawn(r, {"id": "dup"}, res, 0)]
    entered = g.entered.wait(5)
    ts += [_spawn(r, {"id": "dup"}, res, i) for i in (1, 2, 3)]
    threading.Event().wait(0.3)
    g.release.set()
    alive = False
    for t in ts:
        t.join(5)
        alive = alive or t.is_alive()
    return {"entered": entered, "alive": alive, "calls": g.calls, "results": sorted(map(str, res.values()))}


def waiter_after_failure():
    g = Gate(fail_first=True)
    r = Receiver(g)
    res = {}
    t1 = _spawn(r, {"id": "f"}, res, "first")
    entered = g.entered.wait(5)
    t2 = _spawn(r, {"id": "f"}, res, "second")
    threading.Event().wait(0.3)
    g.release.set()
    t1.join(5)
    t2.join(5)
    return {"entered": entered, "alive": t1.is_alive() or t2.is_alive(), "first": res.get("first"), "second": res.get("second"),
            "ncalls": len(g.calls), "after": r.handle({"id": "f"})}


def other_ids_not_blocked():
    slow = threading.Event()
    started = threading.Event()
    done = []

    def apply(ev):
        if ev["id"] == "slow":
            started.set()
            slow.wait(5)
        done.append(ev["id"])
    r = Receiver(apply)
    res = {}
    ts = _spawn(r, {"id": "slow"}, res, "s")
    st = started.wait(5)
    tf = _spawn(r, {"id": "fast"}, res, "f")
    tf.join(2)
    finished = not tf.is_alive()
    slow.set()
    ts.join(5)
    return {"started": st, "finished": finished, "fast": res.get("f"), "done": done}


OPS = {f.__name__: f for f in (sequential, bad_ids, exception_propagates, same_id_in_flight, waiter_after_failure, other_ids_not_blocked)}
