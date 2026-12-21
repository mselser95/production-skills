#!/usr/bin/env python3
# provenance: candidate; ttl: 2027-06-01; pinning: true
"""run.py CORPUS_DIR "SCANNER CMD WITH {file}" [--json OUT] -- per-class recall and decoy false positives.

CORPUS_DIR comes from gen.py. The template is split like a shell line (shlex) and {file} is replaced by the absolute path
of ONE corpus file; the scanner runs once per file. A scanner FLAGS a file when it exits 1; exit 0 is clean; any other exit
(2 cannot scan, 124 timeout, 127 not found) is an ERROR, counted apart: never a hit and never a clean (an error on a leak
is a miss, an error on a decoy is NOT counted as a false positive, and the table says how many). Prints a table; --json
writes {class: {label, total, flagged, errors, rate}}. Exit 0 always when the scoring ran (a recall is a number, not a gate),
2 on a usage or corpus error. Never prints file content. Standard library only.
"""
import json
import os
import shlex
import subprocess
import sys


def score(rows, verdicts):
    """rows: manifest rows; verdicts: path -> 'flag'|'clean'|'error'. Returns {class: stats}."""
    res = {}
    for r in rows:
        s = res.setdefault(r["class"], {"label": r["label"], "total": 0, "flagged": 0, "errors": 0})
        s["total"] += 1
        v = verdicts[r["path"]]
        if v == "flag":
            s["flagged"] += 1
        elif v == "error":
            s["errors"] += 1
    for s in res.values():
        s["rate"] = s["flagged"] / s["total"] if s["total"] else 0.0
    return res


def table(res):
    lines = ["%-8s %-22s %6s %7s %6s  %s" % ("label", "class", "flag", "total", "err", "rate (recall for leak, false-positive rate for decoy)")]
    for cls in sorted(res, key=lambda c: (res[c]["label"] != "leak", c)):
        s = res[cls]
        lines.append("%-8s %-22s %6d %7d %6d  %.3f" % (s["label"], cls, s["flagged"], s["total"], s["errors"], s["rate"]))
    lk = [s for s in res.values() if s["label"] == "leak"]
    dc = [s for s in res.values() if s["label"] == "decoy"]
    lt, lf = sum(s["total"] for s in lk), sum(s["flagged"] for s in lk)
    dt, df = sum(s["total"] for s in dc), sum(s["flagged"] for s in dc)
    lines.append("overall recall %d/%d = %.3f ; decoy false positives %d/%d" % (lf, lt, lf / lt if lt else 0.0, df, dt))
    return "\n".join(lines)


def main(argv):
    if len(argv) < 3 or (len(argv) > 3 and not (len(argv) == 5 and argv[3] == "--json")):
        print('usage: run.py CORPUS_DIR "SCANNER {file}" [--json OUT]', file=sys.stderr)
        return 2
    corpus, tmpl = os.path.abspath(argv[1]), argv[2]
    if "{file}" not in tmpl:
        print("run.py: the template has no {file}", file=sys.stderr)
        return 2
    try:
        rows = json.load(open(os.path.join(corpus, "manifest.json")))["files"]
    except (OSError, ValueError, KeyError) as e:
        print("run.py: cannot read the corpus manifest: %s" % e.__class__.__name__, file=sys.stderr)
        return 2
    verdicts = {}
    for r in rows:
        p = os.path.join(corpus, r["path"])
        cmd = [a.replace("{file}", p) for a in shlex.split(tmpl)]
        try:
            rc = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120).returncode
        except (OSError, subprocess.TimeoutExpired):
            rc = 124
        verdicts[r["path"]] = "flag" if rc == 1 else "clean" if rc == 0 else "error"
    res = score(rows, verdicts)
    print(table(res))
    if len(argv) == 5:
        with open(argv[4], "w") as f:
            json.dump(res, f, indent=1, sort_keys=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
