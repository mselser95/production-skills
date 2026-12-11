class Svc:
    def __init__(self):
        self.state = {"limit": {}, "spent": {}}
        self.cached = {}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "limit":
            st["limit"][ev["tenant"]] = ev["n"]
        elif op == "open":
            self.cached[ev["tenant"]] = st["limit"].get(ev["tenant"], 0)
        elif op == "spend":
            t = ev["tenant"]
            lim = self.cached.get(t, 0)
            if st["spent"].get(t, 0) + ev["n"] <= lim:
                st["spent"][t] = st["spent"].get(t, 0) + ev["n"]
        elif op != "heartbeat":
            raise ValueError("unknown op")
