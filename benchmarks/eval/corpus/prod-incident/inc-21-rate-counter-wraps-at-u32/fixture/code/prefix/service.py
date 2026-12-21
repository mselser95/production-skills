class Svc:
    def __init__(self):
        self.state = {"totals": {}, "counted": {}, "limited": 0, "limit": 1000000}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "add":
            k, n = ev["key"], ev["n"]
            st["totals"][k] = st["totals"].get(k, 0) + n
            st["counted"][k] = (st["counted"].get(k, 0) + n) % (2 ** 32)   # u32 window counter
            if st["counted"][k] > st["limit"]:
                st["limited"] += 1
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
