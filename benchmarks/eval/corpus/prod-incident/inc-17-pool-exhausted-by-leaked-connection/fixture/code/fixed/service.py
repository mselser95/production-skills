class Svc:
    def __init__(self):
        self.state = {"size": 2, "in_use": 0, "active": 0, "txs": [], "rejected": 0}

    def apply(self, ev):
        op, st, r = ev["op"], self.state, ev.get("id")
        if op == "begin":
            if st["in_use"] >= st["size"]:
                st["rejected"] += 1
                return
            st["in_use"] += 1
            st["active"] += 1
            st["txs"].append(r)
        elif op == "end":
            if r in st["txs"]:
                st["txs"].remove(r)
                st["in_use"] -= 1
                st["active"] -= 1
        elif op == "error":
            if r in st["txs"]:
                st["txs"].remove(r)
                st["in_use"] -= 1
                st["active"] -= 1
        else:
            raise ValueError("unknown op")
