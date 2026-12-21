class Svc:
    def __init__(self):
        self.state = {"inflight": [], "done": [], "dropped": [], "rejected": [], "draining": False, "exited": False}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "accept":
            if st["exited"] or st["draining"]:
                st["rejected"].append(ev["id"])
            else:
                st["inflight"].append(ev["id"])
        elif op == "finish":
            if ev["id"] in st["inflight"]:
                st["inflight"].remove(ev["id"])
                st["done"].append(ev["id"])
                if st["draining"] and not st["inflight"]:
                    st["exited"] = True
        elif op == "sigterm":
            st["draining"] = True                         # stop accepting, wait for in-flight work
            if not st["inflight"]:
                st["exited"] = True
        elif op == "restart":
            st["exited"] = False
            st["draining"] = False
            st["inflight"] = []
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
