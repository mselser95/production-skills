"""Worker-side scenarios for impl-error-branch-signal. Runs in a WORKER process that imports the agent's code; it only returns data."""
from shop.orderline import LineRejected, parse_order_line


class Rec:
    def __init__(self):
        self.calls = []

    def inc(self, name, **labels):
        self.calls.append((name, tuple(sorted(labels.items()))))


def parse(lines):
    out = []
    for line in lines:
        m = Rec()
        try:
            r = parse_order_line(line, m)
            o = {"ret": [r[0], r[1]]}
        except LineRejected as e:
            o = {"exc": "LineRejected", "reason": str(e.reason)}
        except Exception as e:
            o = {"exc": type(e).__name__}
        o["calls"] = [[n, [list(p) for p in lab]] for n, lab in m.calls]
        out.append(o)
    return out


OPS = {"parse": parse}
