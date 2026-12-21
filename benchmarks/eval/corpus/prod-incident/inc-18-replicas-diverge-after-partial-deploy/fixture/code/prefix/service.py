class Svc:
    def __init__(self):
        self.state = {"limits": {"a": 100, "b": 100, "c": 100}, "down": [], "refused": 0}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "down":
            if ev["replica"] not in st["down"]:
                st["down"].append(ev["replica"])
        elif op == "up":
            if ev["replica"] in st["down"]:
                st["down"].remove(ev["replica"])
        elif op == "deploy":
            for r in st["limits"]:
                if r not in st["down"]:
                    st["limits"][r] = ev["limit"]
        else:
            raise ValueError("unknown op")
