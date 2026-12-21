class Svc:
    def __init__(self):
        self.state = {"size": {}, "rows": {}, "metric_ok": 0, "metric_failed": 0}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "batch":
            b, n, f = ev["id"], ev["n"], ev.get("fail_at")
            st["size"][b] = n
            if f is None or f >= n:
                st["rows"][b] = n
                st["metric_ok"] += 1
            else:
                st["rows"][b] = f          # the rows before the failing one stay committed
                st["metric_ok" if f > 0 else "metric_failed"] += 1
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
