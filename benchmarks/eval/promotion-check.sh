#!/usr/bin/env bash
# promotion-check.sh -- a heldout task must carry a recorded DEV-probe of its bare arm. Hermetic: no agent, no network.
#
# WHY. Hand-written "plausible generic answer" checks did not predict live separation (2026-12-11: 1 of 6 new heldout
# tasks separated skill from bare arms). Hypothesis (notes/papers/2026-12-11-eval-validity.md): a task the bare arm already
# passes on a DEV probe will not separate on heldout. This enforces the cheap half: the probe's RESULT must be on record
# and must not show the bare arm passing most of the time. It never runs the probe (that is a live call, the owner's).
#
# task.json of a heldout task needs `promotion`: either the string "legacy" (grandfathered: promoted before this rule,
# no probe on record) or {"host": str, "n": int >= 3, "bare_pass": int 0..n, "date": "YYYY-MM-DD"} with bare_pass/n < 2/3.
# dev tasks are not checked. Usage: promotion-check.sh [corpus-root]   Exit: 0 ok | 1 a task refused
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-$here/corpus}"
python3 -I -B - "$root" <<'PY'
import glob, json, os, re, sys
root = sys.argv[1]
bad = legacy = ok = 0
for f in sorted(glob.glob(os.path.join(root, "*", "*", "task.json"))):
    try:
        t = json.load(open(f))
    except Exception:
        continue                      # lint.sh reports a task.json that does not parse
    if not isinstance(t, dict) or t.get("split") != "heldout":
        continue
    name = "%s/%s" % (os.path.basename(os.path.dirname(os.path.dirname(f))), os.path.basename(os.path.dirname(f)))
    p = t.get("promotion")
    why = None
    if p is None:
        why = "heldout task has no `promotion` record (DEV bare-arm probe, or \"legacy\")"
    elif p == "legacy":
        legacy += 1; continue
    elif not isinstance(p, dict):
        why = "`promotion` must be \"legacy\" or an object"
    else:
        h, n, b, d = (p.get(k) for k in ("host", "n", "bare_pass", "date"))
        isint = lambda v: isinstance(v, int) and not isinstance(v, bool)
        if not (isinstance(h, str) and h.strip()): why = "promotion.host must be a non-empty string"
        elif not (isint(n) and n >= 3): why = "promotion.n must be an integer >= 3"
        elif not (isint(b) and 0 <= b <= n): why = "promotion.bare_pass must be an integer in 0..n"
        elif not (isinstance(d, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", d)): why = "promotion.date must be YYYY-MM-DD"
        elif 3 * b >= 2 * n:  # MUT:bare-rate
            why = "bare arm passed %d/%d on the DEV probe (>= 2/3): the task will not separate skill from bare" % (b, n)
    if why:
        print("  FAIL  %-34s %s" % (name, why)); bad += 1
    else:
        ok += 1
print("promotion: %d probed, %d legacy, %d refused" % (ok, legacy, bad))
sys.exit(1 if bad else 0)
PY
