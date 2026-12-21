"""Worker-side scenarios for impl-error-to-http-mapping. Runs in a WORKER process that imports the agent's code; it only returns data."""
import builtins

from service import errors as E
from web.errors import to_response


def _make(spec):
    """{"svc": "NotFound", "args": [...]} -> a service exception; {"builtin": "RuntimeError", "args": [...]} -> a builtin one."""
    if "svc" in spec:
        return getattr(E, spec["svc"])(*spec.get("args", []))
    return getattr(builtins, spec["builtin"])(*spec.get("args", []))


def respond(exc, rid):
    st, body = to_response(_make(exc), rid)
    return {"status": st, "body": body}


def fields_copy():
    fields = {"amount": "must be positive"}
    st, b = to_response(E.ValidationFailed(fields), "rq3")
    same = b["fields"] is fields
    b["fields"]["x"] = "y"
    return {"status": st, "error": b["error"], "fields": {"amount": b["fields"]["amount"]}, "is_same_object": same, "original_after": fields}


def subclasses():
    class OrderMissing(E.NotFound):
        pass

    class HardLimit(E.RateLimited):
        pass
    st1, _ = to_response(OrderMissing("x"), "r")
    st2, b2 = to_response(HardLimit(5), "r")
    return {"missing": st1, "limit": [st2, b2["retry_after"]]}


def precedence():
    class Both(E.RateLimited, E.NotFound):
        def __init__(self):
            E.RateLimited.__init__(self, 3)

    class Both2(E.UpstreamTimeout, E.VersionConflict):
        def __init__(self):
            E.VersionConflict.__init__(self, 4)
    return {"both": to_response(Both(), "r")[0], "both2": to_response(Both2(), "r")[0]}


OPS = {f.__name__: f for f in (respond, fields_copy, subclasses, precedence)}
