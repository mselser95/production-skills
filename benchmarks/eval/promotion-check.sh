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
# "legacy" is valid ONLY for the tasks frozen in promotion-legacy.txt (those that existed when the rule landed); a task in
# promotion-pending.txt may carry it (or no record) until its dated expiry (env PROMOTION_TODAY overrides today, for tests).
# dev tasks are not checked. Usage: promotion-check.sh [corpus-root]   Exit: 0 ok | 1 a task refused
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-$here/corpus}"
python3 -I -B - "$root" "$here" <<'PY'
import datetime, glob, json, os, re, sys
root, here = sys.argv[1], sys.argv[2]
def lines(fn):
    try:
        return [l.split() for l in open(os.path.join(here, fn)) if l.strip() and not l.lstrip().startswith("#")]
    except OSError:
        return []
frozen = set(l[0] for l in lines("promotion-legacy.txt"))
pending = dict((l[0], l[1] if len(l) > 1 else "") for l in lines("promotion-pending.txt"))
today = os.environ.get("PROMOTION_TODAY") or datetime.date.today().isoformat()
bad = legacy = ok = pend = 0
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
    if name in pending and (p is None or p == "legacy"):
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", pending[name]) and today < pending[name]:  # MUT:expiry
            pend += 1; continue
        why = "pending-probe allowance expired (%s): record the DEV bare-arm probe in task.json `promotion`" % pending[name]
    elif p is None:
        why = "heldout task has no `promotion` record (DEV bare-arm probe, or \"legacy\" for a frozen task)"
    elif p == "legacy":
        if name in frozen:  # MUT:frozen
            legacy += 1; continue
        why = "\"legacy\" is only for the tasks frozen in promotion-legacy.txt; this task needs a DEV bare-arm probe record {host,n,bare_pass,date} in `promotion`"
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
print("promotion: %d probed, %d legacy, %d pending-probe, %d refused" % (ok, legacy, pend, bad))
sys.exit(1 if bad else 0)
PY
