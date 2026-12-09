#!/usr/bin/env python3
"""Routing regression gate.  Run: python3 -I -B benchmarks/routing/check.py

Scores the current descriptions with score.py (a lexical PROXY, see its header) and compares with the
committed baseline.json.  FAILS (exit 1) when
  - held-out top-1 falls more than TOL_TOP1 below the baseline, or
  - a skill's held-out recall falls below its floor (baseline recall - SLACK_HELDOUT), or
  - a skill's dev recall falls below its floor (baseline recall - SLACK_DEV), or
  - items.jsonl changed since the baseline was recorded (the baseline would be stale), or
  - there is no baseline / no skills / no items (exit 2: a gate that cannot run must not pass).
--write-baseline is itself gated: it refuses (exit 1) unless the current descriptions, compared PAIRED with the
descriptions at the previous baseline's recorded `ref` (compare.py), show a held-out top-1 difference whose 95%
bootstrap CI lower bound is >= -CI_FLOOR, AND the absolute floors above still hold against that previous baseline.
`--prev-ref REF` names the ref when the previous baseline has none.  The new baseline records `ref` (HEAD) and
`worktree_dirty` (SKILL.md files differ from HEAD) so the next comparison knows where its numbers came from.
A failure names the skill and the confusion pair that grew most for it.  Dev pairs name item ids; held-out
pairs are counts only.  Re-record with `--write-baseline` when a change is intended and reviewed.
Options: --skills-dir D --items F --baseline F --write-baseline --prev-ref REF.
"""
import hashlib
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import compare  # noqa: E402
import score  # noqa: E402  (our own modules beside this file)

TOL_TOP1 = 0.05
CI_FLOOR = 0.025      # a new baseline needs the paired held-out CI lower bound >= -CI_FLOOR
SLACK_HELDOUT = 0.34   # held-out has 3-4 items per skill: one miss is tolerated, two are not
SLACK_DEV = 0.25


def git_ref():
    """(HEAD sha, SKILL.md differ from HEAD) or (None, None) outside git."""
    def g(*a):
        r = subprocess.run(["git", "-C", score.ROOT, *a], capture_output=True, text=True)
        return r.stdout.strip() if r.returncode == 0 else None
    sha = g("rev-parse", "HEAD")
    if not sha:
        return None, None
    return sha, bool(g("status", "--porcelain", "--", "prod-*/SKILL.md"))


def snapshot(res, items_path):
    ref, dirty = git_ref()
    return {"ref": ref, "worktree_dirty": dirty, "items_sha256": hashlib.sha256(open(items_path, "rb").read()).hexdigest(),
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


def gate(res, base, ip, check_items=True):
    """The absolute floors of `res` against `base`: a list of failure strings."""
    failures = []
    if check_items and base.get("items_sha256") != hashlib.sha256(open(ip, "rb").read()).hexdigest():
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
    return failures


def write_gate(res, ip, bp, prev_ref, sd):
    """Reasons a new baseline may not be recorded over the previous one ([] = allowed)."""
    if not os.path.exists(bp):
        return []   # the first baseline has nothing to regress from
    try:
        prev = json.load(open(bp))
    except (OSError, json.JSONDecodeError) as e:
        return [f"cannot read the previous baseline {bp}: {e}"]
    ref = prev_ref or prev.get("ref")
    if not ref:
        return ["cannot compare: the previous baseline records no `ref`; pass --prev-ref REF (the commit its numbers came from)"]
    same_items = prev.get("items_sha256") == hashlib.sha256(open(ip, "rb").read()).hexdigest()
    problems = gate(res, prev, ip, check_items=False) if same_items else []
    try:
        r = compare.compare_refs(ref, "dir:" + sd, ip)["heldout"]
    except (ValueError, OSError) as e:
        return [f"cannot compare against ref {ref}: {e}"]
    if r["ci_lo"] < -CI_FLOOR - 1e-12:
        problems.append(f"held-out top-1 vs {ref[:12]}: diff {r['diff']:+.3f}, paired 95% CI lower bound "
                        f"{r['ci_lo']:+.3f} < -{CI_FLOOR} (significant regression); run compare.py --a {ref[:12]}")
    return problems


def main(argv):
    sd, ip, bp, write = score.ROOT, os.path.join(HERE, "items.jsonl"), os.path.join(HERE, "baseline.json"), False
    prev_ref, a = None, list(argv)
    while a:
        x = a.pop(0)
        if x == "--skills-dir" and a:
            sd = a.pop(0)
        elif x == "--items" and a:
            ip = a.pop(0)
        elif x == "--baseline" and a:
            bp = a.pop(0)
        elif x == "--prev-ref" and a:
            prev_ref = a.pop(0)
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
        problems = write_gate(res, ip, bp, prev_ref, sd)
        if problems:
            print("routing-check: REFUSED to record a new baseline")
            for f in problems:
                print("  - " + f)
            return 1 if all(not p.startswith("cannot") for p in problems) else 2
        json.dump(snapshot(res, ip), open(bp, "w"), indent=1, sort_keys=True)
        open(bp, "a").write("\n")
        print(f"routing-check: baseline written to {bp}")
        return 0
    try:
        base = json.load(open(bp))
    except (OSError, json.JSONDecodeError) as e:
        print(f"routing-check: no readable baseline {bp}: {e}", file=sys.stderr)
        return 2
    failures = gate(res, base, ip)
    h, bh = res["heldout"], base["heldout"]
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
