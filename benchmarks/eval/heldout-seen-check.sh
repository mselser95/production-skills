#!/usr/bin/env bash
# heldout-seen-check.sh -- the seen ledger (heldout-seen.tsv) is well formed, and no promotion claims a seen heldout task as clean evidence.
# Hermetic: no agent, no network. Reads only the corpus and the ledger next to this script (git is asked for ancestry, if it can answer).
#
# WHY. A heldout task stops being heldout for a rule the moment its result drives an edit (2026-12-12: prod-new/ledger-invariants-ratified had a
# failing cell diagnosed and turned into a SKILL.md rule, 71b24f0a). Reusing it as evidence for that tree is the adaptive-reuse overfit of
# notes/papers/2026-12-12-heldout-contamination.md. Nothing flagged it; this does.
#
# Ledger row (TAB separated): <skill>/<task>, <YYYY-MM-DD>, <commit hex 7..40>, <what was learned, non-empty>. The task must be a heldout task of
# the corpus. A promotion record (task.json `promotion` object) may carry `skill_tree: {"commit": hex, "date": "YYYY-MM-DD"}`: the skill tree it
# is evidence for. REFUSED when a ledger row for that task is at-or-before that tree: when the row's commit and the tree's commit both resolve in the repo
# next to this script, the row's commit is the tree's commit or an ancestor of it; otherwise the row's date <= the tree's date (same day counts as before).
# A task WITH a ledger row must state its tree: a promotion record (an object; the grandfathered string "legacy" and a missing record are promotion-check.sh's, not this check's) without `skill_tree` is refused, else
# the rule would never bite on a record that is silent. A task with no row is not asked for a tree. A seen row AFTER the tree (not an ancestor / later date), or no row, is allowed. Prints per skill how many heldout tasks stay unseen.
# Usage: heldout-seen-check.sh [corpus-root]   Exit: 0 ok | 1 refused | 2 ledger missing
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-$here/corpus}"
[[ -f "$here/heldout-seen.tsv" ]] || { echo "  FAIL  heldout-seen.tsv is missing: without the ledger no task can be known seen" >&2; exit 2; }
python3 -I -B - "$root" "$here" <<'PY'
import collections, datetime, glob, json, os, re, subprocess, sys
root, here = sys.argv[1], sys.argv[2]
bad = 0
def fail(who, why):
    global bad
    print("  FAIL  %-34s %s" % (who, why)); bad += 1
held = {}                                   # name -> task.json
for f in sorted(glob.glob(os.path.join(root, "*", "*", "task.json"))):
    try:
        t = json.load(open(f))
    except Exception:
        continue
    if isinstance(t, dict) and t.get("split") == "heldout":
        d = os.path.dirname(f)
        held[os.path.basename(os.path.dirname(d)) + "/" + os.path.basename(d)] = t
def isdate(s):
    try:
        datetime.date.fromisoformat(s); return bool(re.fullmatch(r"\d{4}-\d{2}-\d{2}", s))
    except (ValueError, TypeError):
        return False
seen = {}                                   # name -> [(date, commit)]
for n, raw in enumerate(open(os.path.join(here, "heldout-seen.tsv"), encoding="utf-8"), 1):
    line = raw.rstrip("\n")
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    w = "heldout-seen.tsv:%d" % n
    c = line.split("\t")
    if len(c) != 4: fail(w, "want 4 TAB-separated fields (task, date, commit, learned), got %d" % len(c)); continue
    task, date, commit, learned = (x.strip() for x in c)
    if task not in held: fail(w, "'%s' is not a heldout task of the corpus" % task)
    elif not isdate(date): fail(w, "date must be a real YYYY-MM-DD")
    elif not re.fullmatch(r"[0-9a-f]{7,40}", commit): fail(w, "commit must be 7..40 lowercase hex")
    elif not learned: fail(w, "what was learned must not be empty")
    else: seen.setdefault(task, []).append((date, commit))
def git(*a):
    try:
        r = subprocess.run(["git", "-C", here] + list(a), capture_output=True, text=True, timeout=20)
        return r.returncode, r.stdout.strip()
    except Exception:
        return 99, ""
def resolve(c):
    rc, out = git("rev-parse", "--verify", "--quiet", c + "^{commit}")
    return out if rc == 0 and out else None
for name, t in sorted(held.items()):
    p = t.get("promotion")
    tree = p.get("skill_tree") if isinstance(p, dict) else None
    if tree is None:
        if name in seen and isinstance(p, dict):      # a seen task's promotion record must state its tree, or the rule never bites
            fail(name, "has a SEEN ledger row but its promotion record states no skill_tree: add promotion.skill_tree {commit, date} (the grandfathered \"legacy\" string is exempt)")
        continue
    tc, td = (tree.get("commit"), tree.get("date")) if isinstance(tree, dict) else (None, None)
    if not (isinstance(tc, str) and re.fullmatch(r"[0-9a-f]{7,40}", tc) and isdate(td)):
        fail(name, "promotion.skill_tree must be {commit: hex, date: YYYY-MM-DD}"); continue
    for date, commit in seen.get(name, []):  # MUT:ledger
        a, b = resolve(commit), resolve(tc)
        if a and b:
            before = a == b or git("merge-base", "--is-ancestor", a, b)[0] == 0
            how = "commit %s is %s of the tree %s" % (commit, "the tree or an ancestor", tc)
        else:
            before = date <= td                                                 
            how = "seen %s <= tree date %s" % (date, td)
        if before:
            fail(name, "marked SEEN before the skill tree it is evidence for (%s): use an unseen heldout task" % how)
per = collections.OrderedDict()
for name in sorted(held):
    s = name.split("/")[0]
    u, tot = per.get(s, (0, 0))
    per[s] = (u + (name not in seen), tot + 1)
print("heldout-seen: %d ledger task(s), %d refused" % (len(seen), bad))
print("heldout-unseen per skill: " + ", ".join("%s %d/%d" % (s, u, t) for s, (u, t) in per.items()))
sys.exit(1 if bad else 0)
PY
