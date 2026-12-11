class Svc:
    def __init__(self):
        self.state = {"usage": {}, "granted": {}, "ver": {}, "snap": {}}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "read":
            t = ev["t"]
            st["snap"][ev["w"]] = (st["usage"].get(t, 0), st["ver"].get(t, 0))
        elif op == "write":
            t, n = ev["t"], ev["n"]
            seen, ver = st["snap"][ev["w"]]
            if ver != st["ver"].get(t, 0):
                return
            st["usage"][t] = seen + n
            st["granted"][t] = st["granted"].get(t, 0) + n
            st["ver"][t] = ver + 1
        elif op != "list":
            raise ValueError("unknown op")
