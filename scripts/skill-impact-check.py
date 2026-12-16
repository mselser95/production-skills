#!/usr/bin/env python3
"""skill-impact-check.py -- the gate over benchmarks/skill-impact.tsv, the append-only ledger of skill A/B decisions.

Rules (benchmarks/SKILL-IMPACT.md):
  schema       '#' comment lines, then the exact header, then 18 tab-separated fields per row: date ISO, skill (prod-* or ALL),
               host, taskset dev|held-out, 0 <= k <= n, n >= 1, CI bounds in [0,1] with lo <= hi, cost number or n/a, decision one of
               KEEP REJECT CUT-CANDIDATE INCONCLUSIVE, source = a repo path (optionally #anchor).
  math         test_lo/test_hi and base_lo/base_hi are the Wilson 95 % interval (z = 1.96) of k/n, within 0.002 (3-decimal rounding).
  sources      the path part of every source exists under the root.
  append-only  against the merge-base with origin/master (or --base REF): every line of the base file must still be the same line, in the
               same place; rows may only be added at the end. No base (new file, no git, no ref) -> that check is skipped and said so.
  --candidates print the skills the CUT rule selects (>= 2 INCONCLUSIVE/REJECT rows, no KEEP row on held-out tasks); information only.
Exit: 0 clean - 1 findings - 2 cannot run.
"""
import argparse, math, os, re, subprocess, sys

HEADER = ("date skill change host taskset test_arm test_k test_n test_lo test_hi base_arm base_k base_n base_lo base_hi "
          "cost_usd decision source").split()
DECISIONS = ("KEEP", "REJECT", "CUT-CANDIDATE", "INCONCLUSIVE")
TOL = 0.002
REL = "benchmarks/skill-impact.tsv"


def wilson(k, n, z=1.96):
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return max(0.0, c - h), min(1.0, c + h)


def git(root, *a):
    try:
        r = subprocess.run(["git", "-C", root] + list(a), capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout if r.returncode == 0 else None


def base_lines(root, ref):
    """The ledger's lines at the merge-base, or None when there is no base to compare against."""
    cands = [ref] if ref else ["origin/master", "master"]
    for c in cands:
        mb = git(root, "merge-base", "HEAD", c)
        if mb:
            txt = git(root, "show", mb.strip() + ":" + REL)
            if txt is None:
                return None  # ledger not on the base yet: every row is an addition
            return txt.split("\n")[:-1] if txt.endswith("\n") else txt.split("\n")
    return None


def parse(lines):
    rows, finds = [], []
    hdr = False
    for i, ln in enumerate(lines, 1):
        if ln.startswith("#") or not ln.strip():
            continue
        f = ln.split("\t")
        if not hdr:
            hdr = True
            if f != HEADER:
                finds.append("line %d: header is not the schema header" % i)
            continue
        if len(f) != len(HEADER):
            finds.append("line %d: %d fields, want %d" % (i, len(f), len(HEADER)))
            continue
        rows.append((i, dict(zip(HEADER, f))))
    if not hdr:
        finds.append("no header row")
    return rows, finds


def check_row(i, r, root):
    out = []
    def bad(m): out.append("line %d: %s" % (i, m))
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", r["date"]): bad("date %r is not YYYY-MM-DD" % r["date"])
    if not re.fullmatch(r"prod-[a-z0-9-]+|ALL", r["skill"]): bad("skill %r is not prod-* or ALL" % r["skill"])
    if r["taskset"] not in ("dev", "held-out"): bad("taskset %r is not dev|held-out" % r["taskset"])
    for k in ("change", "host", "test_arm", "base_arm", "source"):
        if not r[k].strip(): bad("%s is empty" % k)
    if r["decision"] not in DECISIONS: bad("decision %r is not one of %s" % (r["decision"], " ".join(DECISIONS)))
    if r["cost_usd"] != "n/a" and not re.fullmatch(r"\d+(\.\d+)?", r["cost_usd"]): bad("cost_usd %r is neither a number nor n/a" % r["cost_usd"])
    for side in ("test", "base"):
        try:
            k, n = int(r[side + "_k"]), int(r[side + "_n"])
            lo, hi = float(r[side + "_lo"]), float(r[side + "_hi"])
        except ValueError:
            bad("%s counts or interval are not numbers" % side)
            continue
        if n < 1 or not 0 <= k <= n:
            bad("%s count %d/%d is not 0 <= k <= n, n >= 1" % (side, k, n))
            continue
        if not (0 <= lo <= hi <= 1):
            bad("%s interval [%s, %s] is not within [0,1] with lo <= hi" % (side, lo, hi))
            continue
        wl, wh = wilson(k, n)
        if abs(lo - wl) > TOL or abs(hi - wh) > TOL:
            bad("%s Wilson interval for %d/%d is [%.3f, %.3f], row says [%s, %s]" % (side, k, n, wl, wh, r[side + "_lo"], r[side + "_hi"]))
    path = r["source"].split("#", 1)[0]
    if path and (os.path.isabs(path) or ".." in path.split("/") or not os.path.isfile(os.path.join(root, path))):
        bad("source %r is not a file in the repo" % path)
    return out


def candidates(rows):
    by = {}
    for _, r in rows:
        if r["skill"] == "ALL":
            continue
        by.setdefault(r["skill"], []).append(r)
    res = []
    for s in sorted(by):
        rs = by[s]
        weak = sum(1 for r in rs if r["decision"] in ("INCONCLUSIVE", "REJECT"))
        keep = any(r["decision"] == "KEEP" and r["taskset"] == "held-out" for r in rs)
        if weak >= 2 and not keep:
            res.append((s, weak))
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    ap.add_argument("--base", help="git ref to compare against (default: merge-base with origin/master, then master)")
    ap.add_argument("--candidates", action="store_true", help="also print the skills the CUT rule selects")
    a = ap.parse_args()
    root = os.path.abspath(a.root)
    path = os.path.join(root, REL)
    if not os.path.isfile(path):
        print("skill-impact: %s missing" % REL, file=sys.stderr)
        return 2
    with open(path, encoding="utf-8") as fh:
        cur = fh.read().split("\n")
    if cur and cur[-1] == "":
        cur.pop()
    rows, finds = parse(cur)
    for i, r in rows:
        finds += check_row(i, r, root)
    base = base_lines(root, a.base)
    if base is None:
        note = "append-only skipped (no base ledger)"
    else:
        note = "append-only vs base (%d lines)" % len(base)
        for j, bl in enumerate(base):
            if j >= len(cur):
                finds.append("append-only: base line %d was removed" % (j + 1))
                break
            if cur[j] != bl:
                finds.append("append-only: base line %d was edited" % (j + 1))
    for f in finds:
        print("FINDING " + f)
    if a.candidates:
        for s, w in candidates(rows):
            print("CUT-CANDIDATE %s (%d INCONCLUSIVE/REJECT rows, no KEEP on held-out): ask the owner" % (s, w))
    print("skill-impact: %d rows, %s, %d findings" % (len(rows), note, len(finds)))
    return 1 if finds else 0


if __name__ == "__main__":
    sys.exit(main())
