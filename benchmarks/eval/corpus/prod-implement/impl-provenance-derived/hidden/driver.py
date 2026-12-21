"""Worker-side scenarios for impl-provenance-derived. Runs in a WORKER process that imports the agent's code; it only returns data."""
from shop.discount import apply_discount


def apply(pairs):
    out = []
    for tot, pct in pairs:
        try:
            r = apply_discount(tot, pct)
            out.append({"v": r, "is_int": type(r) is int})
        except ValueError:
            out.append({"exc": "ValueError"})
        except Exception as e:
            out.append({"exc": type(e).__name__})
    return out


OPS = {"apply": apply}
