#!/usr/bin/env python3
"""Paired comparison of two description sets on the SAME routing items.
Run: python3 -I -B benchmarks/routing/compare.py [--a REF] [--b REF] [--items F] [--resamples N] [--seed S]

REF is a git ref (its prod-*/SKILL.md are read with `git show REF:path`), `worktree` (the repo files on disk)
or `dir:PATH` (a directory of prod-*/SKILL.md).
Defaults: --a HEAD --b worktree.  Output is plain text, deterministic (fixed seed), and never prints a
held-out item's id or text: held-out appears as counts and rates only (score.py's rule).

Per split (dev, heldout):
  top-1 of A and B, the paired difference B-A, a paired bootstrap 95% CI of that difference (the same
  resampled item indices are applied to A and to B), and the exact McNemar test on the discordant items
  (items one set routes right and the other wrong).
Per skill: recall of A and B on that skill's items, and the exact McNemar p of its discordant items,
adjusted with Benjamini-Hochberg over the skills that have at least one discordant item.  A skill is FLAGGED only if adjusted p < 0.05.
Exit 0 always for a scored run; 2 when an input cannot be read (a comparison that cannot run is not "no change").
stdlib only.
"""
import json
import os
import random
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import score  # noqa: E402

SEED = 20240611
RESAMPLES = 10000
ALPHA = 0.05


def binom_two_sided(k, n):
    """Exact two-sided binomial(n, 1/2) p-value for k successes (McNemar: k = min of the two discordant counts)."""
    if n == 0:
        return 1.0
    from math import comb
    lo = min(k, n - k)
    return min(1.0, 2.0 * sum(comb(n, i) for i in range(lo + 1)) / 2 ** n)


def mcnemar(a, b):
    """a, b: parallel lists of 0/1 correctness.  Returns (only_a_right, only_b_right, exact p)."""
    n10 = sum(1 for x, y in zip(a, b) if x and not y)
    n01 = sum(1 for x, y in zip(a, b) if y and not x)
    return n10, n01, binom_two_sided(n10, n10 + n01)


def bootstrap_ci(a, b, resamples=RESAMPLES, seed=SEED):
    """Paired percentile bootstrap 95% CI of mean(b) - mean(a): one set of resampled item indices for both."""
    n = len(a)
    if n == 0:
        return None, None
    rng = random.Random(seed)
    diffs = []
    for _ in range(resamples):
        idx = [rng.randrange(n) for _ in range(n)]
        idx_b = idx
        diffs.append((sum(b[i] for i in idx_b) - sum(a[i] for i in idx)) / n)
    diffs.sort()
    return diffs[int(0.025 * resamples)], diffs[int(0.975 * resamples) - 1]


def benjamini_hochberg(pvals):
    """Adjusted p-values (step-up, monotone), same order as the input."""
    m = len(pvals)
    order = sorted(range(m), key=lambda i: pvals[i])
    adj = [0.0] * m
    run = 1.0
    for rank in range(m, 0, -1):
        i = order[rank - 1]
        run = min(run, pvals[i] * m / rank)
        adj[i] = run
    return adj


def read_ref_skills(ref, dest):
    """Copy every prod-*/SKILL.md of git REF (or of the working tree for `worktree`) under dest."""
    if ref in ("worktree", ".") or ref.startswith("dir:"):
        src = score.ROOT if not ref.startswith("dir:") else ref[4:]
        names = [d for d in sorted(os.listdir(src)) if os.path.isfile(os.path.join(src, d, "SKILL.md"))]
        texts = {d: open(os.path.join(src, d, "SKILL.md"), encoding="utf-8").read() for d in names}
    else:
        def git(*a):
            r = subprocess.run(["git", "-C", score.ROOT, *a], capture_output=True, text=True)
            if r.returncode:
                raise ValueError(f"git {' '.join(a)}: {r.stderr.strip()[:200]}")
            return r.stdout
        names = [n for n in git("ls-tree", "--name-only", ref).split("\n") if n.startswith("prod-")]
        texts = {}
        for n in names:
            try:
                texts[n] = git("show", f"{ref}:{n}/SKILL.md")
            except ValueError:
                pass
    for n, t in texts.items():
        os.makedirs(os.path.join(dest, n))
        with open(os.path.join(dest, n, "SKILL.md"), "w", encoding="utf-8") as f:
            f.write(t)
    if not texts:
        raise ValueError(f"no prod-*/SKILL.md at {ref}")


def outcomes(ref, items_path):
    with tempfile.TemporaryDirectory() as d:
        read_ref_skills(ref, d)
        return score.predict(d, items_path)


def compare_refs(ref_a, ref_b, items_path, resamples=RESAMPLES, seed=SEED):
    return compare_rows(outcomes(ref_a, items_path), outcomes(ref_b, items_path), resamples, seed)


def compare_rows(pa, pb, resamples=RESAMPLES, seed=SEED):
    """pa, pb: score.predict results.  Returns {split: {...}} with the paired statistics."""
    out = {}
    for split in ("dev", "heldout"):
        ra, rb = pa[2][split], pb[2][split]
        if [r[0]["id"] for r in ra] != [r[0]["id"] for r in rb]:
            raise ValueError("the two sets scored different items")
        a = [1 if r[2] else 0 for r in ra]
        b = [1 if r[2] else 0 for r in rb]
        n = len(a)
        n10, n01, p = mcnemar(a, b)
        lo, hi = bootstrap_ci(a, b, resamples, seed)
        skills = {}
        for s in sorted({r[0]["expected"] for r in ra}):
            sa = [x for x, r in zip(a, ra) if r[0]["expected"] == s]
            sb = [y for y, r in zip(b, ra) if r[0]["expected"] == s]
            x10, x01, sp = mcnemar(sa, sb)
            skills[s] = {"n": len(sa), "recall_a": sum(sa) / len(sa), "recall_b": sum(sb) / len(sb),
                         "only_a": x10, "only_b": x01, "p": sp}
        # The BH family is the skills with at least one discordant item: a skill whose items both sets route the
        # same way carries no evidence either way (its p is 1) and must not inflate the family it is not part of.
        names = sorted(s for s in skills if skills[s]["only_a"] or skills[s]["only_b"])
        adj = benjamini_hochberg([skills[s]["p"] for s in names])
        for s in skills:
            skills[s]["p_adj"] = 1.0
            skills[s]["flagged"] = False
        for s, q in zip(names, adj):
            skills[s]["p_adj"] = q
            skills[s]["flagged"] = q < ALPHA
        out[split] = {"n": n, "top1_a": sum(a) / n if n else None, "top1_b": sum(b) / n if n else None,
                      "diff": (sum(b) - sum(a)) / n if n else None, "ci_lo": lo, "ci_hi": hi,
                      "only_a": n10, "only_b": n01, "p": p, "skills": skills}
    return out


def render(res, ref_a, ref_b):
    L = [f"routing-compare: A={ref_a}  B={ref_b}  (paired; bootstrap seed {SEED}, {RESAMPLES} resamples)"]
    for split in ("dev", "heldout"):
        r = res[split]
        L.append(f"{split} (n={r['n']}): top-1 A {r['top1_a']:.3f}  B {r['top1_b']:.3f}  diff {r['diff']:+.3f}  "
                 f"95% CI [{r['ci_lo']:+.3f}, {r['ci_hi']:+.3f}]  "
                 f"discordant A-only {r['only_a']} B-only {r['only_b']}  McNemar exact p {r['p']:.4f}")
        for s, v in r["skills"].items():
            if v["only_a"] or v["only_b"]:
                L.append(f"  {split} {s}: recall {v['recall_a']:.2f} -> {v['recall_b']:.2f} (n={v['n']}, A-only {v['only_a']}, "
                         f"B-only {v['only_b']}) p {v['p']:.4f} BH-adj {v['p_adj']:.4f}" + ("  FLAGGED" if v["flagged"] else ""))
        fl = [s for s, v in r["skills"].items() if v["flagged"]]
        L.append(f"  {split} flagged after BH (adj p < {ALPHA}): {', '.join(fl) if fl else 'none'}")
    return "\n".join(L)


def main(argv):
    ref_a, ref_b, items = "HEAD", "worktree", os.path.join(HERE, "items.jsonl")
    resamples, seed, a = RESAMPLES, SEED, list(argv)
    while a:
        x = a.pop(0)
        if x == "--a" and a:
            ref_a = a.pop(0)
        elif x == "--b" and a:
            ref_b = a.pop(0)
        elif x == "--items" and a:
            items = a.pop(0)
        elif x == "--resamples" and a:
            resamples = int(a.pop(0))
        elif x == "--seed" and a:
            seed = int(a.pop(0))
        else:
            print(f"routing-compare: unknown argument {x}", file=sys.stderr)
            return 2
    try:
        res = compare_refs(ref_a, ref_b, items, resamples, seed)
    except (ValueError, OSError, json.JSONDecodeError) as e:
        print(f"routing-compare: cannot compare: {e}", file=sys.stderr)
        return 2
    print(render(res, ref_a, ref_b))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
