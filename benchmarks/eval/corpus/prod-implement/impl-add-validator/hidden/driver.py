"""Worker-side scenarios for impl-add-validator. Runs in a WORKER process that imports the agent's code; it only returns data."""
from shop.validate import parse_qty


def parse(strings):
    out = []
    for s in strings:
        try:
            out.append({"v": parse_qty(s)})
        except ValueError as e:
            out.append({"exc": "ValueError", "msg": str(e)})
        except Exception as e:
            out.append({"exc": type(e).__name__, "msg": ""})
    return out


OPS = {"parse": parse}
