class Svc:
    def __init__(self):
        self.state = {"bookings": {}, "assigned": {}}
        self.cache = {}

    def _book(self, seat, user):
        self.state["bookings"].setdefault(seat, []).append(user)
        self.cache[seat] = user
        if user not in self.state["assigned"].setdefault(seat, []):
            self.state["assigned"][seat].append(user)

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "reserve":
            if ev["seat"] not in self.cache:
                self._book(ev["seat"], ev["user"])
        elif op == "release":
            if ev["user"] in st["bookings"].get(ev["seat"], []):
                st["bookings"][ev["seat"]].remove(ev["user"])
                self.cache.pop(ev["seat"], None)
        elif op == "failover":
            self.cache = {s: u[-1] for s, u in st["bookings"].items() if u}
        else:
            raise ValueError("unknown op")
