class Svc:
    def __init__(self):
        self.state = {"rows": {}}

    def apply(self, ev):
        if ev["op"] == "put":
            self.state["rows"][ev["k"]] = ev["v"]
        elif ev["op"] != "get":
            raise ValueError("unknown op")
