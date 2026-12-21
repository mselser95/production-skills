class Svc:
    def __init__(self):
        self.state = {"puts": [], "store": {}, "rejected": 0, "maxlen": 16}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "put":
            if len(ev["id"]) > st["maxlen"]:
                st["rejected"] += 1
                return
            st["store"][ev["id"]] = ev["val"]
            st["puts"].append((ev["id"], ev["id"]))
        else:
            raise ValueError("unknown op")
