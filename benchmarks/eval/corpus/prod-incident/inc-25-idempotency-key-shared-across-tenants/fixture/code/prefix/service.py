class Svc:
    def __init__(self):
        self.state = {"cache": {}, "served": [], "replays": 0}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "req":
            ck = ev["key"]                               # keyed by the Idempotency-Key header alone
            if ck in st["cache"]:
                st["served"].append([ev["tenant"], st["cache"][ck][0]])
                st["replays"] += 1
            else:
                st["cache"][ck] = [ev["tenant"], ev["body"]]
                st["served"].append([ev["tenant"], ev["tenant"]])
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
