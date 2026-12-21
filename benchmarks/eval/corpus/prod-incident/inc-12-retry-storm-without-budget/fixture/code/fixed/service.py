class Svc:
    def __init__(self):
        self.state = {"attempts": {}, "budget": 3, "done": {}}

    def apply(self, ev):
        op, st = ev["op"], self.state
        r = ev.get("id")
        if op == "req":
            st["attempts"][r] = 1
        elif op == "fail":
            if r in st["attempts"] and not st["done"].get(r) and st["attempts"][r] < st["budget"]:
                st["attempts"][r] += 1
        elif op == "ok":
            st["done"][r] = True
        else:
            raise ValueError("unknown op")
