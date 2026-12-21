"""Worker-side scenarios for impl-worker-job-metrics. Runs in a WORKER process that imports the agent's code; it only returns data."""
from jobq.metrics import Registry
from jobq.worker import Job, Worker


class SeqClock:
    def __init__(self, ts):
        self.ts = list(ts)

    def __call__(self):
        return self.ts.pop(0)


def boom():
    raise RuntimeError("secret detail 12345")


class Recorder:
    def __init__(self):
        self.incs, self.obs = [], []

    def counter(self, name):
        rec = self

        class C:
            def inc(self, **labels):
                rec.incs.append((name, labels))
        return C()

    def histogram(self, name):
        rec = self

        class H:
            def observe(self, value, **labels):
                rec.obs.append((name, value, labels))
        return H()


class Broken:
    def counter(self, name):
        raise RuntimeError("registry down")

    def histogram(self, name):
        raise RuntimeError("registry down")


class CounterDown(Recorder):
    def counter(self, name):
        raise RuntimeError("counter down")


def _clock(spec):
    return SeqClock(range(100) if spec == "range" else spec)


def go(registry, clock, jobs, queries=(), obs_queries=()):
    """jobs: [{"id", "queue", "fn": "ok"|"boom"|"flaky", "max_attempts", "runs"}], run in order against ONE worker and registry."""
    reg = {"real": Registry, "recorder": Recorder, "broken": Broken, "counter_down": CounterDown}[registry]()
    w = Worker(reg, clock=_clock(clock))
    calls = []

    def flaky():
        calls.append(1)
        if len(calls) < 2:
            raise RuntimeError("first")
        return "fine"
    fns = {"ok": lambda: "done", "boom": boom, "flaky": flaky, "seven": lambda: 7}
    results, attempts = [], {}
    for spec in jobs:
        job = Job(spec["id"], spec["queue"], fns[spec["fn"]], max_attempts=spec.get("max_attempts", 3))
        for _ in range(spec.get("runs", 1)):
            results.append(w.run_one(job))
        attempts[spec["id"]] = job.attempts
    out = {"results": results, "attempts": attempts}
    if registry == "real":
        out["counters"] = [reg.counter_value(n, **lab) for n, lab in queries]
        out["observations"] = [reg.observations(n, **lab) for n, lab in obs_queries]
    else:
        out["incs"] = [[n, lab] for n, lab in reg.incs] if hasattr(reg, "incs") else None
        out["obs"] = [[n, v, lab] for n, v, lab in reg.obs] if hasattr(reg, "obs") else None
    return out


OPS = {"go": go}
