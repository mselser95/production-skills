class Svc:
    def __init__(self):
        self.state = {"now": 0, "skew": {}, "toks": {}, "uses": []}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "issue":
            st["toks"][ev["tok"]] = st["now"] + ev["ttl"]
        elif op == "advance":
            st["now"] += ev["dt"]
        elif op == "skew":
            st["skew"][ev["node"]] = ev["by"]
        elif op == "use":
            exp = st["toks"].get(ev["tok"])
            local = st["now"] + st["skew"].get(ev["node"], 0)
            if exp is not None and local <= exp:
                st["uses"].append((ev["tok"], st["now"], exp))
        else:
            raise ValueError("unknown op")
