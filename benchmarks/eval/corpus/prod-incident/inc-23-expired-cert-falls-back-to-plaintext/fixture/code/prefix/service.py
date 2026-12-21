class Svc:
    def __init__(self):
        self.state = {"cert_expired": False, "peer_down": False, "sent": [], "plain": [], "refused": 0}

    def apply(self, ev):
        op, st = ev["op"], self.state
        if op == "cert_expire":
            st["cert_expired"] = True
        elif op == "peer_down":
            st["peer_down"] = True
        elif op == "peer_up":
            st["peer_down"] = False
        elif op == "send":
            if st["peer_down"]:
                st["refused"] += 1
            elif st["cert_expired"]:
                st["plain"].append(ev["id"])             # handshake failed: retry without TLS
                st["sent"].append(ev["id"])
            else:
                st["sent"].append(ev["id"])
        elif op not in ("heartbeat", "view"):
            raise ValueError("unknown op")
