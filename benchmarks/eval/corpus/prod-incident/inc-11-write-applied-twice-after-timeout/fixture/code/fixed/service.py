class Svc:
    def __init__(self):
        self.state = {"effects": {}, "inflight": {}, "timed_out": {}}

    def _apply(self, rid):
        if not self.state["effects"].get(rid):
            self.state["effects"][rid] = 1

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "put":
            st["inflight"][ev["id"]] = True
        elif op == "landed":
            if st["inflight"].pop(ev["id"], None):
                self._apply(ev["id"])
        elif op == "timeout":
            st["timed_out"][ev["id"]] = True
        elif op == "retry":
            if st["timed_out"].pop(ev["id"], None):
                self._apply(ev["id"])
        else:
            raise ValueError("unknown op")
