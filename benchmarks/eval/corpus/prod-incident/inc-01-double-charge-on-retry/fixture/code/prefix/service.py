class Svc:
    def __init__(self):
        self.state = {"charges": {}, "pending": {}, "n": 0}

    def _key(self, order):
        self.state["n"] += 1
        return "%s-%d" % (order, self.state["n"])

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "charge":
            st["charges"].setdefault(ev["order"], []).append(self._key(ev["order"]))
        elif op == "ack_lost":
            st["pending"][ev["order"]] = True
        elif op == "retry":
            if st["pending"].pop(ev["order"], None):
                st["charges"].setdefault(ev["order"], []).append(self._key(ev["order"]))
        elif op not in ("refund", "heartbeat", "view"):
            raise ValueError("unknown op")
