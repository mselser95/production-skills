class Svc:
    def __init__(self):
        self.state = {"plans": {}, "pos": {}, "held": {}, "waits": {}}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "begin":
            st["plans"][ev["t"]] = list(ev["locks"])      # locks in the order the code path takes them
            st["pos"][ev["t"]] = 0
        elif op == "step":
            _step(st, ev["t"])
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")


def _step(st, t):
    plan, i = st["plans"].get(t), st["pos"].get(t, 0)
    if not plan or i >= len(plan):
        return
    lk = plan[i]
    if lk in st["held"] and st["held"][lk] != t:
        st["waits"][t] = lk
        return
    st["waits"].pop(t, None)
    st["held"][lk] = t
    st["pos"][t] = i + 1
    if i + 1 == len(plan):
        for l in plan:
            st["held"].pop(l, None)
