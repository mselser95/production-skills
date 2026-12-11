TTL = 10


class Svc:
    def __init__(self):
        self.state = {"now": 0, "leases": []}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "tick":
            st["now"] = ev["t"]
        elif op == "acquire":
            st["now"] = ev["t"]
            live = [e for _, e in st["leases"] if ev["t"] < e]
            if not live or ev["t"] >= max(live) - 1:
                st["leases"].append((ev["who"], ev["t"] + TTL))
        else:
            raise ValueError("unknown op")
