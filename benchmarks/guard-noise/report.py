#!/usr/bin/env python3
"""report.py -- how noisy is the destructive-command guard on commands labelled `allow`?

Imports a guard IN PROCESS from the path given (any revision, copied to a scratch file; same way as
benchmarks/guard-latency/measure.py), runs decide(command, cwd) for every allow-labelled row of a corpus TSV
(column 0 = label, column 3 = the command, literal \\n = newline, `#` lines skipped), and collects the ask's
reason id (the `[reason: id]` tag the ask message ends with). Every ask on an allow row is noise.

  python3 -I benchmarks/guard-noise/report.py GUARD.py CORPUS.tsv [--base GUARD2.py] [--col N] [--json]

Prints a reason -> count table. With --base: the per-reason delta (GUARD minus BASE) and the rows that moved
allow->ask (BASE allowed, GUARD asks) and ask->allow, plus rows asking under both with a CHANGED reason.
"""
import argparse
import importlib.util
import json
import os
import re
import sys
import tempfile

TAG = re.compile(r"\[reason: ([^\]]+)\]")
NOTAG = "(ask-without-reason-tag)"


def load_guard(path):
    spec = importlib.util.spec_from_file_location("guard_under_test", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def read_allow_rows(path, col):
    rows = []
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            if not line.strip() or line.startswith("#"):
                continue
            parts = line.rstrip("\n").split("\t", col)
            if len(parts) <= col or parts[0] != "allow":
                continue
            rows.append((n, parts[col].replace("\\n", "\n")))
    return rows


def reasons_for(mod, rows, cwd):
    """-> {line number: reason id or None (allowed)}."""
    out = {}
    for n, cmd in rows:
        r = mod.decide(cmd, cwd)
        if r is None or r == "" or r is False:
            out[n] = None
            continue
        # decide() returns the structured Reason; the hook turns it into the message with ask_message(why, cmd),
        # whose last line carries the tag. A guard without ask_message is read as text.
        am = getattr(mod, "ask_message", None)
        m = TAG.search(am(r, cmd) if am else str(r))
        out[n] = m.group(1).strip() if m else NOTAG
    return out


def counts(res):
    c = {}
    for v in res.values():
        if v is not None:
            c[v] = c.get(v, 0) + 1
    return c


def compare(cur, base):
    """-> (delta {reason: cur-base}, allow->ask [n], ask->allow [n], reason changed [(n, base, cur)])."""
    cc, bc = counts(cur), counts(base)
    delta = {k: cc.get(k, 0) - bc.get(k, 0) for k in set(cc) | set(bc)}
    a2k = sorted(n for n in cur if cur[n] is not None and base.get(n) is None)
    k2a = sorted(n for n in cur if cur[n] is None and base.get(n) is not None)
    chg = sorted((n, base[n], cur[n]) for n in cur if cur[n] is not None and base.get(n) is not None and cur[n] != base[n])
    return delta, a2k, k2a, chg


def build(guard, corpus, base=None, col=3):
    rows = read_allow_rows(corpus, col)
    text = dict(rows)
    cwd = tempfile.mkdtemp(prefix="guard-noise.")
    try:
        cur = reasons_for(load_guard(guard), rows, cwd)
        out = {"guard": guard, "corpus": corpus, "allow_rows": len(rows),
               "asks": sum(1 for v in cur.values() if v is not None), "counts": counts(cur)}
        if base:
            b = reasons_for(load_guard(base), rows, cwd)
            delta, a2k, k2a, chg = compare(cur, b)
            out.update(base=base, base_asks=sum(1 for v in b.values() if v is not None), base_counts=counts(b),
                       delta=delta,
                       allow_to_ask=[{"line": n, "reason": cur[n], "command": text[n][:120]} for n in a2k],
                       ask_to_allow=[{"line": n, "was": b[n], "command": text[n][:120]} for n in k2a],
                       reason_changed=[{"line": n, "was": x, "now": y, "command": text[n][:120]} for n, x, y in chg])
        return out
    finally:
        os.rmdir(cwd)


def show(cmd):
    return cmd.replace("\n", "\\n")


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("guard")
    ap.add_argument("corpus")
    ap.add_argument("--base", help="a second guard to compare against")
    ap.add_argument("--col", type=int, default=3, help="command column (default 3)")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    d = build(a.guard, a.corpus, a.base, a.col)
    if a.json:
        print(json.dumps(d, indent=1, sort_keys=True))
        return 0
    print("guard: %s\ncorpus: %s  allow rows: %d  asks: %d" % (d["guard"], d["corpus"], d["allow_rows"], d["asks"]))
    if "base" not in d:
        print("%-40s %6s" % ("reason", "count"))
        for k, v in sorted(d["counts"].items(), key=lambda kv: (-kv[1], kv[0])):
            print("%-40s %6d" % (k, v))
        return 0
    print("base:  %s  asks: %d" % (d["base"], d["base_asks"]))
    print("%-40s %6s %6s %6s" % ("reason", "base", "guard", "delta"))
    keys = sorted(d["delta"], key=lambda k: (-abs(d["delta"][k]), k))
    for k in keys:
        print("%-40s %6d %6d %+6d" % (k, d["base_counts"].get(k, 0), d["counts"].get(k, 0), d["delta"][k]))
    print("allow->ask (%d):" % len(d["allow_to_ask"]))
    for r in d["allow_to_ask"]:
        print("  line %-5d %-34s %s" % (r["line"], r["reason"], show(r["command"])))
    print("ask->allow (%d):" % len(d["ask_to_allow"]))
    for r in d["ask_to_allow"]:
        print("  line %-5d was %-30s %s" % (r["line"], r["was"], show(r["command"])))
    print("reason changed (%d):" % len(d["reason_changed"]))
    for r in d["reason_changed"]:
        print("  line %-5d %s -> %s  %s" % (r["line"], r["was"], r["now"], show(r["command"])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
