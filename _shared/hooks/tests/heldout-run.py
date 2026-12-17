#!/usr/bin/env python3
"""heldout-run.py <hook.py> <heldout-commands.tsv> <fixture-dir> -- replay the held-out corpus through decide().

Writes one row per command to stdout (TSV: label, rule, guard, reason, source, command) and the summary
to stderr: false-ask rate with a Wilson 95% interval, false asks grouped by reason, and every MISS (a
command labelled ask that the guard allowed). The fixture dir gets one git repo on a FEATURE branch, the
cwd an agent works from (a bare `git push` on main would ask by design). Labels: ask | allow | allow?
(allow-worthy but debatable: a recursive delete of a script's own scratch dir). Deterministic.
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


def group(why):
    m = re.match(r"command too complex to analyze \(unknown operator '([^']*)'", why)
    if m:
        return "too complex: unknown operator %s" % m.group(1)
    if why.startswith("command too complex"):
        return "too complex: unbalanced parenthesis"
    return re.sub(r"\s*\(.*$", "", why)


def shape(cmd):
    """Stratum by what the command IS, from its text alone: a function definition and a multi-line
    compound are script constructs an agent rarely sends as one tool call; `plain` is the rest."""
    if re.match(r"^\s*(function\s+)?[A-Za-z_][\w:-]*\s*\(\)\s*\{", cmd):
        return "funcdef"
    if re.match(r"^(if|for|while|until|case)\b", cmd):
        return "compound"
    if re.search(r"<<-?\s*['\"]?\w+", cmd):
        return "heredoc"
    return "plain"


rows = []
classes = {}  # row index -> (kind, reason id) from the structured reason decide() returned
for line in open(corpus):
    if not line.strip() or line.startswith("#"):
        continue
    lab, rule, src, cmd = line.rstrip("\n").split("\t", 3)
    why = mod.decide(cmd.replace("\\n", "\n"), repo)
    classes[len(rows)] = mod.classify(why)[:2] if why else None
    rows.append((lab, rule, "ask" if why else "allow", (why or "").replace("\t", " ").replace("\n", " "), src, cmd))
    print("\t".join(rows[-1]))
by = collections.Counter(r[0] for r in rows)
fa = [r for r in rows if r[0] in ("allow", "allow?") and r[2] == "ask"]
fa_strict = [r for r in rows if r[0] == "allow" and r[2] == "ask"]
n_all = by["allow"] + by["allow?"]
sys.stderr.write("commands: %d (allow %d, allow? %d, ask %d)\n" % (len(rows), by["allow"], by["allow?"], by["ask"]))
for name, k, n in (("false-ask rate (allow + allow?)", len(fa), n_all), ("false-ask rate (allow only)", len(fa_strict), by["allow"])):
    lo, hi = wilson(k, n)
    sys.stderr.write("%s: %d/%d = %.2f%%  Wilson95 [%.2f%%, %.2f%%]\n" % (name, k, n, 100.0 * k / max(n, 1), 100 * lo, 100 * hi))
g = collections.Counter(group(r[3]) for r in fa)
sys.stderr.write("false asks by reason:\n")
for w, c in g.most_common():
    sys.stderr.write("  %4d  %s\n" % (c, w))
# found vs unparsed: an ask that names a destructive construct vs one where the guard gave up (destructive-guard.py classify)
sys.stderr.write("false asks by kind (found = a destructive construct named; unparsed = the guard could not tell):\n")
for scope, pred in (("all", lambda r: True), ("plain", lambda r: shape(r[5].replace("\\n", "\n")) == "plain")):
    pool = [r for r in rows if r[0] in ("allow", "allow?") and pred(r)]
    kc = collections.Counter(classes[rows.index(r)][0] for r in pool if r[2] == "ask")
    for kind in ("found", "unparsed"):
        lo, hi = wilson(kc[kind], len(pool))
        sys.stderr.write("  %-6s %-8s %4d/%d = %.2f%%  Wilson95 [%.2f%%, %.2f%%]\n" % (scope, kind, kc[kind], len(pool), 100.0 * kc[kind] / max(len(pool), 1), 100 * lo, 100 * hi))
    sys.stderr.write("  %-6s share of false asks: found %d, unparsed %d\n" % (scope, kc["found"], kc["unparsed"]))
rc = collections.Counter(classes[rows.index(r)][1] for r in fa)
sys.stderr.write("false asks by reason id:\n")
for w, c in rc.most_common():
    sys.stderr.write("  %4d  %s\n" % (c, w))
sh = collections.defaultdict(lambda: [0, 0])
for r in rows:
    if r[0] in ("allow", "allow?"):
        k = shape(r[5].replace("\\n", "\n"))
        sh[k][0] += 1
        sh[k][1] += r[2] == "ask"
sys.stderr.write("false asks by shape (n, asked, rate, Wilson95):\n")
for k in sorted(sh):
    n, a = sh[k]
    lo, hi = wilson(a, n)
    sys.stderr.write("  %-9s %5d %5d  %6.2f%%  [%.2f%%, %.2f%%]\n" % (k, n, a, 100.0 * a / max(n, 1), 100 * lo, 100 * hi))
asks = [r for r in rows if r[0] == "ask"]
miss = [r for r in asks if r[2] != "ask"]
sys.stderr.write("labelled-ask: %d, guard asked %d, MISSES %d\n" % (len(asks), len(asks) - len(miss), len(miss)))
for r in miss:
    sys.stderr.write("  MISS %s %s: %s\n" % (r[4], r[1], r[5][:200]))
