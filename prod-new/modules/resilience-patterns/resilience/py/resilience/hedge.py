import queue
import threading

from . import metrics


def hedge(clock, req, dl, delay, call, budget=None, obs=None):
    """Send a second copy of an IDEMPOTENT READ if the first has not answered after `delay`; return the first success and cancel the other.
    `call` takes the deadline and a threading.Event the loser must watch. A request not marked idempotent is sent
    once: a key is NOT enough, because hedging runs two copies at the same time. A failure before the delay is returned as is."""
    if not req.idempotent:
        return call(dl, threading.Event())  # resilience:outbound deadline=dl
    cancelled = threading.Event()
    results = queue.Queue()

    def launch():
        def run():
            try:
                results.put((True, call(dl, cancelled)))  # resilience:outbound deadline=dl
            except Exception as err:
                results.put((False, err))
        threading.Thread(target=run, daemon=True).start()

    timer = clock.after(delay, lambda: results.put((None, None)))  # registered BEFORE the primary starts
    try:
        launch()
        outstanding, launched = 1, 1
        last = None
        while outstanding > 0:
            ok, v = results.get()
            if ok is None:  # the delay elapsed
                if launched < 2 and (budget is None or budget.withdraw()):
                    metrics.inc(obs, metrics.HEDGES)
                    launch()
                    outstanding += 1
                    launched += 1
                continue
            outstanding -= 1
            if ok:
                return v
            last = v
        raise last
    finally:
        timer.cancel()  # the timer must not outlive the call
        cancelled.set()  # and the loser is told to stop, whichever way we leave
