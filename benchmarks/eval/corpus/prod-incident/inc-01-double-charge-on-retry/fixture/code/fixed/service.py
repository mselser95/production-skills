class Svc:
    def __init__(self):
        self.state = {"charges": {}, "pending": {}, "keys": {}, "n": 0}

    def _key(self, order):
        self.state["n"] += 1
        return "%s-%d" % (order, self.state["n"])

    def _charge(self, order, key):
        if key not in self.state["charges"].setdefault(order, []):
            self.state["charges"][order].append(key)

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "charge":
            st["keys"][ev["order"]] = self._key(ev["order"])
            self._charge(ev["order"], st["keys"][ev["order"]])
        elif op == "ack_lost":
            st["pending"][ev["order"]] = True
        elif op == "retry":
            if st["pending"].pop(ev["order"], None):
                self._charge(ev["order"], st["keys"][ev["order"]])
        elif op not in ("refund", "heartbeat", "view"):
            raise ValueError("unknown op")
