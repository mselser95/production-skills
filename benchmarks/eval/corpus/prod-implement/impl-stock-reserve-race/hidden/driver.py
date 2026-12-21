"""Worker-side scenarios for impl-stock-reserve-race. Runs in a WORKER process that imports the agent's code; it only returns data."""
import threading

from warehouse.stock import Stock
from warehouse.store import MemoryStore


class SlowStore(MemoryStore):
    """get() reads the value, then lingers at a barrier (so concurrent readers see the same stale value) and returns it."""

    def __init__(self, data, parties, linger=0.4):
        super().__init__(data)
        self._barrier = threading.Barrier(parties)
        self._linger = linger

    def get(self, sku):
        v = super().get(sku)
        try:
            self._barrier.wait(self._linger)
        except threading.BrokenBarrierError:
            pass
        return v


def _run_threads(fns):
    out = [None] * len(fns)

    def wrap(i, f):
        def go():
            try:
                out[i] = f()
            except Exception as e:  # noqa: BLE001
                out[i] = {"exc": type(e).__name__}
        return go
    ts = [threading.Thread(target=wrap(i, f), daemon=True) for i, f in enumerate(fns)]
    for t in ts:
        t.start()
    hung = False
    for t in ts:
        t.join(10)
        hung = hung or t.is_alive()
    return out, hung


def sequential(data, calls, skus=()):
    """calls: [["reserve"|"release", sku, qty]] one after the other, then the store's value per sku."""
    store = MemoryStore(data)
    s = Stock(store)
    res = [getattr(s, m)(sku, q) for m, sku, q in calls]
    return {"res": res, "left": {k: store.get(k) for k in list(data) + list(skus)}}


def bad_qty(qty):
    s = Stock(MemoryStore({"a": 5}))
    out = {}
    for m in ("reserve", "release"):
        try:
            getattr(s, m)("a", qty)
            out[m] = None
        except Exception as e:  # noqa: BLE001
            out[m] = [k.__name__ for k in type(e).__mro__]
    return out


def concurrent(data, calls):
    """calls: [["reserve"|"release", sku, qty]] one thread each, against a store whose get() makes readers see the same stale value."""
    store = SlowStore(data, parties=len(calls))
    s = Stock(store)
    res, hung = _run_threads([(lambda m=m, sku=sku, q=q: getattr(s, m)(sku, q)) for m, sku, q in calls])
    return {"res": res, "hung": hung, "left": {k: MemoryStore.get(store, k) for k in data}}


def slow_sku_does_not_block():
    entered, gate = threading.Event(), threading.Event()

    class GatedStore(MemoryStore):
        def get(self, sku):
            v = super().get(sku)
            if sku == "slow":
                entered.set()
                gate.wait(5)
            return v
    s = Stock(GatedStore({"slow": 1, "fast": 1}))
    t_slow = threading.Thread(target=lambda: s.reserve("slow", 1), daemon=True)
    t_slow.start()
    got_in = entered.wait(5)
    done = []
    t_fast = threading.Thread(target=lambda: done.append(s.reserve("fast", 1)), daemon=True)
    t_fast.start()
    t_fast.join(2)
    finished = not t_fast.is_alive()
    gate.set()
    t_slow.join(5)
    return {"entered": got_in, "finished": finished, "done": done}


OPS = {f.__name__: f for f in (sequential, bad_qty, concurrent, slow_sku_does_not_block)}
