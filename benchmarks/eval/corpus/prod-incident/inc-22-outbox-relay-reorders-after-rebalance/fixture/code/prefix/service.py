class Svc:
    def __init__(self):
        self.state = {"queue": [], "inflight": {}, "delivered": {}, "requeued": 0}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "enqueue":
            st["queue"].append([ev["agg"], ev["seq"]])
        elif op == "poll":
            if st["queue"]:
                st["inflight"].setdefault(ev["w"], []).append(st["queue"].pop(0))
        elif op == "relay":
            held = st["inflight"].get(ev["w"], [])
            item = held.pop(0) if held else (st["queue"].pop(0) if st["queue"] else None)
            if item:
                st["delivered"].setdefault(item[0], []).append(item[1])
        elif op == "rebalance":
            for w in sorted(st["inflight"]):
                st["requeued"] += len(st["inflight"][w])
                st["queue"].extend(st["inflight"][w])        # back of the line
            st["inflight"] = {}
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
