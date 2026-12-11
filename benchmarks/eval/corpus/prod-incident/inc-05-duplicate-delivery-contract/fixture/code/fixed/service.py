class Svc:
    def __init__(self):
        self.state = {"effects": {}, "deliveries": {}, "seen": []}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op in ("deliver", "redeliver"):
            e = ev["id"]
            st["deliveries"][e] = st["deliveries"].get(e, 0) + 1
            if e not in st["seen"]:
                st["seen"].append(e)
                st["effects"][e] = st["effects"].get(e, 0) + 1
        elif op != "ping":
            raise ValueError("unknown op")
