class Svc:
    def __init__(self):
        self.state = {"queue": [], "offset": 0, "fails": {}, "dlq": [], "done": [], "max_fails": 3}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "enqueue":
            st["queue"].append((ev["id"], ev["fail_times"]))
        elif op == "poll":
            if st["offset"] >= len(st["queue"]):
                return
            mid, bad = st["queue"][st["offset"]]
            if st["fails"].get(mid, 0) >= bad:
                st["done"].append(mid)
                st["offset"] += 1
            else:
                st["fails"][mid] = st["fails"].get(mid, 0) + 1
                if st["fails"][mid] >= st["max_fails"]:
                    st["dlq"].append(mid)
                    st["offset"] += 1
        else:
            raise ValueError("unknown op")
