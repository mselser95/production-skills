class Svc:
    def __init__(self):
        self.state = {"old": {}, "new": {}, "cut": False, "reads": []}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "write":
            st["old"][ev["id"]] = ev["v"]
            if st["cut"]:
                st["new"][ev["id"]] = ev["v"]
        elif op == "backfill":
            todo = [k for k in st["old"] if k not in st["new"]][: ev["n"]]
            for k in todo:
                st["new"][k] = st["old"][k]
        elif op == "cutover":
            if all(k in st["new"] for k in st["old"]):
                st["cut"] = True
        elif op == "read":
            src = st["new"] if st["cut"] else st["old"]
            st["reads"].append((ev["id"], src.get(ev["id"]), st["old"].get(ev["id"])))
        else:
            raise ValueError("unknown op")
