#!/usr/bin/env python3
"""Routing regression gate.  Run: python3 -I -B benchmarks/routing/check.py

Scores the current descriptions with score.py (a lexical PROXY, see its header) and compares with the
committed baseline.json.  FAILS (exit 1) when
  - held-out top-1 falls more than TOL_TOP1 below the baseline, or
  - a skill's held-out recall falls below its floor (baseline recall - SLACK_HELDOUT), or
  - a skill's dev recall falls below its floor (baseline recall - SLACK_DEV), or
  - items.jsonl changed since the baseline was recorded (the baseline would be stale), or
  - there is no baseline / no skills / no items (exit 2: a gate that cannot run must not pass).
A failure names the skill and the confusion pair that grew most for it.  Dev pairs name item ids; held-out
pairs are counts only.  Re-record with `--write-baseline` when a change is intended and reviewed.
Options: --skills-dir D --items F --baseline F --write-baseline.
"""
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import score  # noqa: E402  (our own module beside this file)

TOL_TOP1 = 0.05
SLACK_HELDOUT = 0.34   # held-out has 3-4 items per skill: one miss is tolerated, two are not
SLACK_DEV = 0.25


def snapshot(res, items_path):
    return {"items_sha256": hashlib.sha256(open(items_path, "rb").read()).hexdigest(),
            "tolerance_top1": TOL_TOP1,
            "dev": {"top1": res["dev"]["top1"], "recall": {s: v["recall"] for s, v in res["dev"]["per_skill"].items()},
                    "pairs": {k: len(v) for k, v in res["dev"]["pairs"].items()}},
            "heldout": {"top1": res["heldout"]["top1"],
                        "recall": {s: v["recall"] for s, v in res["heldout"]["per_skill"].items()},
                        "pairs": {k: len(v) for k, v in res["heldout"]["pairs"].items()}}}


def worst_pair(split, skill, res, base):
    cur = {k: len(v) for k, v in res[split]["pairs"].items() if k.startswith(skill + "->")}
    grew = sorted(((n - base[split]["pairs"].get(k, 0), k, n) for k, n in cur.items()), reverse=True)
    if not grew or grew[0][0] <= 0:
        return "no single confusion pair grew"
    d, k, n = grew[0]
    ids = res[split]["pairs"][k]
    return f"confusion pair {k} x{n} (+{d})" + (f" items {','.join(ids)}" if split == "dev" else "")


def main(argv):
    sd, ip, bp, write = score.ROOT, os.path.join(HERE, "items.jsonl"), os.path.join(HERE, "baseline.json"), False
    a = list(argv)
    while a:
        x = a.pop(0)
        if x == "--skills-dir" and a:
            sd = a.pop(0)
        elif x == "--items" and a:
            ip = a.pop(0)
        elif x == "--baseline" and a:
            bp = a.pop(0)
        elif x == "--write-baseline":
            write = True
        else:
            print(f"routing-check: unknown argument {x}", file=sys.stderr)
            return 2
    try:
        res, _ = score.measure(sd, ip)
    except (ValueError, OSError, json.JSONDecodeError) as e:
        print(f"routing-check: cannot score: {e}", file=sys.stderr)
        return 2
    if write:
        json.dump(snapshot(res, ip), open(bp, "w"), indent=1, sort_keys=True)
        open(bp, "a").write("\n")
        print(f"routing-check: baseline written to {bp}")
        return 0
    try:
        base = json.load(open(bp))
    except (OSError, json.JSONDecodeError) as e:
        print(f"routing-check: no readable baseline {bp}: {e}", file=sys.stderr)
        return 2
    failures = []
    if base.get("items_sha256") != hashlib.sha256(open(ip, "rb").read()).hexdigest():
        failures.append("items.jsonl changed since the baseline was recorded: re-record with --write-baseline after review")
    h, bh = res["heldout"], base["heldout"]
    if h["top1"] < bh["top1"] - TOL_TOP1:
        failures.append(f"held-out top-1 {h['top1']:.3f} < baseline {bh['top1']:.3f} - {TOL_TOP1}")
    for split, slack in (("heldout", SLACK_HELDOUT), ("dev", SLACK_DEV)):
        for s, v in res[split]["per_skill"].items():
            b = base[split]["recall"].get(s)
            if v["recall"] is None or b is None:
                continue
            if v["recall"] < b - slack - 1e-9:
                failures.append(f"{split} recall of {s} is {v['recall']:.2f}, floor {max(0.0, b - slack):.2f} "
                                f"(baseline {b:.2f}): {worst_pair(split, s, res, base)}")
    if failures:
        print("routing-check: FAIL")
        for f in failures:
            print("  - " + f)
        return 1
    print(f"routing-check: ok (held-out top-1 {h['top1']:.3f} vs baseline {bh['top1']:.3f}; "
          f"dev top-1 {res['dev']['top1']:.3f})")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
