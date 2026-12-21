class Svc:
    def __init__(self):
        self.state = {"cached": {}, "inflight": {}, "starts": {}, "waiters": {}}

    def apply(self, ev):
        op, st, k = ev["op"], self.state, ev.get("key")
        if op == "expire":
            st["cached"].pop(k, None)
        elif op == "get":
            if k in st["cached"]:
                return
            if st["inflight"].get(k, 0) == 0:
                st["starts"][k] = st["starts"].get(k, 0) + 1
                st["inflight"][k] = 1
            else:
                st["waiters"][k] = st["waiters"].get(k, 0) + 1
        elif op == "filled":
            st["cached"][k] = True
            st["inflight"][k] = 0
        else:
            raise ValueError("unknown op")
