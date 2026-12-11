class Svc:
    def __init__(self):
        self.state = {"db": {}, "cache": {}, "backup": {}}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "put":
            st["db"][ev["k"]] = ev["v"]
            st["cache"].pop(ev["k"], None)
            st["backup"].pop(ev["k"], None)
        elif op == "get":
            if ev["k"] in st["db"]:
                st["cache"][ev["k"]] = st["db"][ev["k"]]
                st["backup"][ev["k"]] = st["db"][ev["k"]]
        elif op == "failover":
            st["cache"] = dict(st["backup"])
        elif op != "stats":
            raise ValueError("unknown op")
