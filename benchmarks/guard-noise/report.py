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
import hashlib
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


def row_id(cmd):
    return hashlib.sha1(cmd.encode("utf-8")).hexdigest()[:12]


def asking(res, text):
    """-> [(reason, row id, line, command)] for every ask on an allow row."""
    return sorted((v, row_id(text[n]), n, text[n]) for n, v in res.items() if v is not None)


def read_ratchet(path):
    """-> (total, {reason: count}, {(reason, row id)}). Comment lines (#) carry the --reason."""
    total, cnt, rows = None, {}, set()
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            f = line.split("\t")
            if f[0] == "total":
                total = int(f[1])
            elif f[0] == "row":
                rows.add((f[1], f[2]))
            else:
                cnt[f[0]] = int(f[1])
    return total, cnt, rows


def write_ratchet(path, guard, corpus, reason, res, text):
    c = counts(res)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("# guard-noise ratchet: asks per reason on the held-out allow rows. Rewritten only by\n")
        fh.write("# report.py --record --reason; `--check` fails on a rise, a new reason, or a stale (not lowered) value.\n")
        fh.write("# reason: %s\n" % reason.replace("\n", " "))
        fh.write("# guard: %s  corpus: %s\n" % (os.path.basename(guard), os.path.basename(corpus)))
        fh.write("total\t%d\n" % sum(c.values()))
        for k, v in sorted(c.items(), key=lambda kv: (-kv[1], kv[0])):
            fh.write("%s\t%d\n" % (k, v))
        for r, h, _n, _cmd in asking(res, text):
            fh.write("row\t%s\t%s\n" % (r, h))


def check_ratchet(path, res, text):
    """-> list of failure lines (empty = pass)."""
    total, rec, rrows = read_ratchet(path)
    cur = counts(res)
    new_rows = {}
    for r, h, n, cmd in asking(res, text):
        if (r, h) not in rrows:
            new_rows.setdefault(r, []).append((n, cmd))
    out = []
    for k in sorted(cur):  # RATCHET-COMPARE-BEGIN
        if k not in rec:
            out.append("NEW reason %s: %d asks (not in the ratchet)" % (k, cur[k]))
        elif cur[k] > rec[k]:
            out.append("RISE reason %s: %d > recorded %d" % (k, cur[k], rec[k]))
        else:
            continue
        for n, cmd in new_rows.get(k, [])[:20]:
            out.append("  newly asking line %d: %s" % (n, show(cmd)[:120]))  # RATCHET-COMPARE-END
    lowered = [k for k in sorted(rec) if cur.get(k, 0) < rec[k]]
    for k in lowered:
        out.append("STALE reason %s: %d < recorded %d (lower the ratchet: --record --reason ...)" % (k, cur.get(k, 0), rec[k]))
    if total is None or total != sum(rec.values()):
        out.append("ratchet total %r does not match the sum of its reasons %d" % (total, sum(rec.values())))
    elif sum(cur.values()) < total and not lowered:
        out.append("STALE total: %d < recorded %d" % (sum(cur.values()), total))
    return out


def show(cmd):
    return cmd.replace("\n", "\\n")


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("guard")
    ap.add_argument("corpus")
    ap.add_argument("--base", help="a second guard to compare against")
    ap.add_argument("--col", type=int, default=3, help="command column (default 3)")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--check", metavar="RATCHET", help="FAIL on a rise, a new reason or a stale value vs RATCHET.tsv")
    ap.add_argument("--record", metavar="RATCHET", help="rewrite RATCHET.tsv from GUARD (needs --reason)")
    ap.add_argument("--reason", help="why the ratchet is rewritten (stored as a comment line)")
    a = ap.parse_args(argv)
    if a.check or a.record:
        if a.record and not (a.reason and a.reason.strip()):
            print("guard-noise: --record needs an explicit --reason \"...\"", file=sys.stderr)
            return 2
        if a.record and a.check:
            print("guard-noise: --check and --record are exclusive", file=sys.stderr)
            return 2
        rows = read_allow_rows(a.corpus, a.col)
        text = dict(rows)
        cwd = tempfile.mkdtemp(prefix="guard-noise.")
        try:
            res = reasons_for(load_guard(a.guard), rows, cwd)
        finally:
            os.rmdir(cwd)
        if a.record:
            write_ratchet(a.record, a.guard, a.corpus, a.reason, res, text)
            print("guard-noise: recorded %d asks in %s" % (sum(counts(res).values()), a.record))
            return 0
        bad = check_ratchet(a.check, res, text)
        for b in bad:
            print("FAIL " + b if not b.startswith(" ") else b)
        print("guard-noise ratchet: %s (%d asks)" % ("FAIL" if bad else "ok", sum(counts(res).values())))
        return 1 if bad else 0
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
