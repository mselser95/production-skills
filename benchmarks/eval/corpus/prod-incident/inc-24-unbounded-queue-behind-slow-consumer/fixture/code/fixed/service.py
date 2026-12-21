class Svc:
    def __init__(self):
        self.state = {"depth": 0, "cap": 8, "shed": 0, "idle_polls": 0}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "produce":
            take = min(ev["n"], st["cap"] - st["depth"])
            st["depth"] += take
            st["shed"] += ev["n"] - take                 # shed at admission
        elif op == "consume":
            if st["depth"] == 0:
                st["idle_polls"] += 1
            st["depth"] = max(0, st["depth"] - ev["n"])
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
