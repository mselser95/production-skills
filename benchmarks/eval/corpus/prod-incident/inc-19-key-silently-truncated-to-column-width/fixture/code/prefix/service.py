class Svc:
    def __init__(self):
        self.state = {"puts": [], "store": {}, "rejected": 0, "maxlen": 16}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "put":
            key = ev["id"][: st["maxlen"]]
            st["store"][key] = ev["val"]
            st["puts"].append((ev["id"], key))
        else:
            raise ValueError("unknown op")
