class Svc:
    def __init__(self):
        self.state = {"inflight": [], "done": [], "dropped": [], "rejected": [], "draining": False, "exited": False}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "accept":
            if st["exited"]:
                st["rejected"].append(ev["id"])
            else:
                st["inflight"].append(ev["id"])
        elif op == "finish":
            if ev["id"] in st["inflight"]:
                st["inflight"].remove(ev["id"])
                st["done"].append(ev["id"])
        elif op == "sigterm":
            st["exited"] = True                           # the listener and workers stop at once
            st["dropped"].extend(st["inflight"])
            st["inflight"] = []
        elif op == "restart":
            st["exited"] = False
            st["draining"] = False
            st["inflight"] = []
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
