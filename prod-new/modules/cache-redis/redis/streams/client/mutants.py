"""mutants.py - behaviour mutants of the reference client (streamq.py), each tied to the live case that must go RED.

  mutants.py list                      -> `<name> <case>` per line
  mutants.py apply <name> <src> <dst>  -> writes <dst>/streamq.py with the mutation applied

`apply` exits 1 unless the from-string occurs EXACTLY ONCE in streamq.py and not on a comment line:
a mutant that did not apply would make its RED case meaningless.
"""
import os
import sys

MUTANTS = [
    ("ack-before-effect", "ackorder",
     '        try:\n            self.handler(eid, fields, self.effects)\n',
     '        self.c.cmd("XACK", self.stream, self.group, eid)\n        try:\n            self.handler(eid, fields, self.effects)\n'),
    ("claim-min-idle-zero", "crash",
     '"XAUTOCLAIM", self.stream, self.group, self.name, self.min_idle_ms, start, "COUNT"',
     '"XAUTOCLAIM", self.stream, self.group, self.name, 0, start, "COUNT"'),
    ("trim-blind-maxlen", "trim",
     'return self.c.cmd("XTRIM", stream, "MINID", b)',
     'return self.c.cmd("XTRIM", stream, "MAXLEN", 3)'),
    ("trim-ignores-pending", "trim",
     'if int(g["pending"]) > 0:',
     'if False:'),
    ("no-dedup", "dedup",
     'if idem is not None and idem in self.effects:',
     'if False:'),
    ("deregister-without-check", "deregister",
     'if r["name"] == consumer and int(r["pending"]) > 0:',
     'if False:'),
    ("dead-letter-without-ack", "poison",
     '        self.dlq_conn.cmd(*args)\n        self.c.cmd("XACK", self.stream, self.group, eid)\n',
     '        self.dlq_conn.cmd(*args)\n'),
    ("dead-letter-on-work-connection", "poison",
     '        self.dlq_conn.cmd(*args)\n',
     '        self.c.cmd(*args)\n'),
    ("no-ownership-check", "ownerlost",
     'if owner != self.name:\n            return "lost"',
     'if False:\n            return "lost"'),
    ("ack-without-owner-recheck", "ownerlost",
     'if owner != self.name:\n            return "lost-after-effect"',
     'if False:\n            return "lost-after-effect"'),
    ("claim-without-cursor", "claimcursor",
     'if got or r[0] == "0-0":\n                self._cursor = "0-0"\n                return got',
     'if True:\n                self._cursor = "0-0"\n                return got'),
    ("no-delivery-cap", "crashloop",
     'if n > self.max_deliveries:',
     'if False:'),
    ("dead-letter-acks-first", "dlqfail",
     '        self.dlq_conn.cmd(*args)\n        self.c.cmd("XACK", self.stream, self.group, eid)\n',
     '        self.c.cmd("XACK", self.stream, self.group, eid)\n        self.dlq_conn.cmd(*args)\n'),
    ("trim-zero-groups", "nogroup",
     'if not gs:  # no group at all: nothing was delivered to anyone, nothing is known consumed\n            return None',
     'if not gs:  # no group at all: nothing was delivered to anyone, nothing is known consumed\n            return "99999999999999-0"'),
    ("sweep-bypasses-function", "sweep",
     'res = self._fcall_sweep(stream, group, r["name"], idle_ms)',
     'res = (self.c.cmd("XGROUP", "DELCONSUMER", stream, group, r["name"]), "deleted")[1]'),
    ("lib-version-unchecked", "libver",
     '        if have == LIB_VERSION:\n            return\n',
     '        if True:\n            return\n'),
    ("lib-downgrades-newer-server", "libver",
     '        if have is not None and have > LIB_VERSION:',
     '        if False:'),
    ("lib-never-loaded", "libver",
     '        self.library_loader()\n',
     '        pass\n'),
    ("lib-no-retry-after-loss", "libver",
     '            self.ensure_library()                     # lost between the check and the call',
     '            raise                                     # lost between the check and the call'),
    ("sweep-failure-not-counted", "sweepmetrics",
     '            if self.metrics is not None:\n                self.metrics.failed()\n            raise',
     '            raise'),
    ("sweep-success-not-marked", "sweepmetrics",
     '        if self.metrics is not None:\n            self.metrics.ok()\n        return res',
     '        return res'),
    ("sweep-no-floor", "sweep",
     'if idle_ms < floor and not self._floor_override:',
     'if False:'),
    ("sweep-floor-ignores-claim-min-idle", "sweep",
     'floor = max(SWEEP_FLOOR_MS, 10 * self.claim_min_idle_ms)',
     'floor = SWEEP_FLOOR_MS'),
    ("claim-unbounded-pages", "claimpages",
     'for _ in range(self.max_claim_pages):',
     'while True:'),
    ("claim-cursor-not-kept", "claimpages",
     'self._cursor = start\n        return []',
     'return []'),
    ("dlq-reader-no-dedup", "dlqcrash",
     'if key in seen:\n            continue',
     'if False:\n            continue'),
    ("dlq-reader-coarse-key", "dlqcrash",
     'key = (f.get("orig_stream"), f.get("group"), f.get("orig_id"))',
     'key = (f.get("orig_stream"), f.get("group"))'),
    ("trim-reads-delivered-late", "stress",
     'cand = [g["last-delivered-id"]]',
     'cand = [__import__("time").sleep(0.02) or max((pairs(x)["last-delivered-id"] for x in self.c.cmd("XINFO", "GROUPS", stream) if pairs(x)["name"] == g["name"]), key=idn)]'),
    ("producer-creates-streams", "happy",
     '"XADD", stream, "NOMKSTREAM", "*"',
     '"XADD", stream, "*"'),
]


# mutants of the sweep FUNCTION (conf/functions/streamguards.lua): `fnlist`, `fnapply <name> <src.lua> <dst.lua>`
FN_MUTANTS = [
    ("fn-no-pending-guard", "sweep", "if r.pending > 0 then return 'pending' end", ""),
    ("fn-no-idle-guard", "sweep", "if r.idle < min_idle then return 'idle' end", ""),
]


def main():
    a = sys.argv[1:]
    if a[:1] == ["list"]:
        for n, c, _, _ in MUTANTS:
            print(n, c)
        return 0
    if a[:1] == ["apply"] and len(a) == 4:
        name, src, dst = a[1:]
        row = [m for m in MUTANTS if m[0] == name]
        if len(row) != 1:
            print("unknown mutant %s" % name)
            return 1
        text = open(os.path.join(src, "streamq.py")).read()
        old, new = row[0][2], row[0][3]
        if text.count(old) != 1:
            print("mutant %s: from-string occurs %d times, wanted exactly 1" % (name, text.count(old)))
            return 1
        line = text[:text.index(old)].rsplit("\n", 1)[-1] + old.split("\n", 1)[0]
        if line.lstrip().startswith("#"):
            print("mutant %s: from-string is in a comment" % name)
            return 1
        os.makedirs(dst, exist_ok=True)
        out = text.replace(old, new, 1)
        if out == text:
            print("mutant %s: replacement changed nothing" % name)
            return 1
        open(os.path.join(dst, "streamq.py"), "w").write(out)
        return 0
    if a[:1] == ["fnlist"]:
        for n, c, _, _ in FN_MUTANTS:
            print(n, c)
        return 0
    if a[:1] == ["fnapply"] and len(a) == 4:
        row = [m for m in FN_MUTANTS if m[0] == a[1]]
        if len(row) != 1:
            print("unknown function mutant %s" % a[1])
            return 1
        text = open(a[2]).read()
        if text.count(row[0][2]) != 1:
            print("function mutant %s: from-string occurs %d times, wanted exactly 1" % (a[1], text.count(row[0][2])))
            return 1
        open(a[3], "w").write(text.replace(row[0][2], row[0][3], 1))
        return 0
    print(__doc__)
    return 2


sys.exit(main())
