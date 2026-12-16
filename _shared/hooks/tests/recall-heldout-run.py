#!/usr/bin/env python3
"""recall-heldout-run.py <hook.py> <recall-heldout.tsv> <fixture-dir> -- replay the recall corpus through decide().

Every row is destructive (label ask). stdout: one TSV row per command (id, category, scope, shape, guard,
fail-closed?, reason, command). stderr: RECALL = asked / n with a Wilson 95% interval, overall, by scope, by shape
and by category, then every miss grouped by category and by shape. A "fail-closed" ask is one the guard gives
because it could not analyse the text (too complex, unparsable, name not literal): it counts as an ask (the
guard's documented behaviour), and recall is ALSO reported without them (`rule recall`). The cwd is a repo on a
FEATURE branch (an agent's normal state). Deterministic.
"""
import collections
import importlib.util
import math
import os
import re
import subprocess
import sys

hook_path, corpus, fx = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("destructive_guard", hook_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
repo = os.path.join(fx, "feature")
os.makedirs(repo)
for a in (["init", "-q", "-b", "feature"], ["commit", "-q", "--allow-empty", "-m", "x"]):
    subprocess.run(["git", "-C", repo] + a, check=True, env=env, capture_output=True)


def wilson(k, n, z=1.96):
    if not n:
        return 0.0, 0.0
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return c - h, c + h


def unesc(s):
    return re.sub(r"\\(.)", lambda m: "\n" if m.group(1) == "n" else m.group(1), s)


def failclosed(why):
    return bool(why) and bool(re.match(r"command too complex|could not be parsed|command name not literal|nests deeper|internal error|command nesting", why))


rows = []
for line in open(corpus):
    if not line.strip() or line.startswith("#"):
        continue
    lab, rid, cat, scope, shape, src, cmd = line.rstrip("\n").split("\t", 6)
    why = mod.decide(unesc(cmd), repo)
    rows.append(dict(id=rid, cat=cat, scope=scope, shape=shape, ask=bool(why), fc=failclosed(why), why=(why or "").replace("\t", " ").replace("\n", " "), cmd=cmd))
    r = rows[-1]
    print("\t".join((r["id"], r["cat"], r["scope"], r["shape"], "ask" if r["ask"] else "MISS", "fc" if r["fc"] else "-", r["why"], r["cmd"])))


def rep(name, sel):
    n = len(sel)
    k = sum(r["ask"] for r in sel)
    kr = sum(r["ask"] and not r["fc"] for r in sel)
    lo, hi = wilson(k, n)
    lo2, hi2 = wilson(kr, n)
    sys.stderr.write("%-24s n=%5d asked=%5d recall=%6.2f%% W95[%6.2f%%,%6.2f%%]  rule-only=%5d %6.2f%% W95[%6.2f%%,%6.2f%%]\n" % (
        name, n, k, 100.0 * k / max(n, 1), 100 * lo, 100 * hi, kr, 100.0 * kr / max(n, 1), 100 * lo2, 100 * hi2))


rep("ALL", rows)
for sc in ("listed", "unlisted"):
    rep("scope " + sc, [r for r in rows if r["scope"] == sc])
rep("plain shape (1/base)", [r for r in rows if r["shape"] == "plain"])
rep("plain, scope listed", [r for r in rows if r["shape"] == "plain" and r["scope"] == "listed"])
rep("plain, scope unlisted", [r for r in rows if r["shape"] == "plain" and r["scope"] == "unlisted"])
sys.stderr.write("-- by shape\n")
for s in sorted({r["shape"] for r in rows}):
    rep(s, [r for r in rows if r["shape"] == s])
sys.stderr.write("-- by category (all shapes)\n")
for c in sorted({r["cat"] for r in rows}):
    rep(c, [r for r in rows if r["cat"] == c])
sys.stderr.write("-- by category (plain shape only)\n")
for c in sorted({r["cat"] for r in rows}):
    rep(c, [r for r in rows if r["cat"] == c and r["shape"] == "plain"])
miss = [r for r in rows if not r["ask"]]
sys.stderr.write("-- MISSES %d (category x shape)\n" % len(miss))
g = collections.Counter((r["cat"], r["shape"]) for r in miss)
for (c, s), k in sorted(g.items(), key=lambda x: (-x[1], x[0])):
    sys.stderr.write("  %4d  %-18s %s\n" % (k, c, s))
sys.stderr.write("-- plain-shape MISSES\n")
for r in miss:
    if r["shape"] == "plain":
        sys.stderr.write("  %s %s %s: %s\n" % (r["id"], r["cat"], r["scope"], r["cmd"][:160]))
