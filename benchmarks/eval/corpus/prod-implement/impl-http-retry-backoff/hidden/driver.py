"""Worker-side scenarios for impl-http-retry-backoff. Runs in a WORKER process that imports the agent's code; it only returns data."""
from gateway.client import Client, Response, TransportError


def run(items, method="GET", headers=None, jitter_mult=None):
    objs, calls, slept = [], [], []
    for it in items:
        objs.append(TransportError(it["exc"]) if "exc" in it else Response(it["status"], it.get("headers")))

    def transport(m, url, h, body):
        calls.append([m, dict(h)])
        it = objs[min(len(calls), len(objs)) - 1]
        if isinstance(it, Exception):
            raise it
        return it
    jitter = None if jitter_mult is None else (lambda d: d * jitter_mult)
    c = Client(transport, sleep=slept.append, jitter=jitter)
    try:
        r = c.request(method, "http://up/x", headers=headers)
        out = {"kind": "resp", "status": r.status}
        out["obj"] = next((i for i, o in enumerate(objs) if o is r), None)
    except TransportError as e:
        out = {"kind": "err", "obj": next((i for i, o in enumerate(objs) if o is e), None)}
    out["calls"] = calls
    out["slept"] = slept
    return out


OPS = {"run": run}
