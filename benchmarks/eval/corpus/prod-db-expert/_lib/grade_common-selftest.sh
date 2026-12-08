#!/usr/bin/env bash
# grade_common-selftest.sh -- runs the REAL grade.sh of both prod-db-expert tasks over the crafted answers of grade_cases.py
# (>= 12 per task: correct, correct with each decoy ruled out in several phrasings, each decoy alone, correct plus each decoy
# recommended) and fails when a verdict differs, so the graders cannot regress. Hermetic: no network, no database.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/grade-cases.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
python3 -I -B - "$here" "$root" "$tmp" <<'PY'
import json, subprocess, sys
here, root, tmp = sys.argv[1:4]
sys.path.insert(0, here)
from grade_cases import CASES
bad = total = 0
for task, cases in CASES.items():
    assert len(cases) >= 12, task
    ref = subprocess.run(["bash", "%s/%s/reference/solve.sh" % (root, task), tmp, "%s/ref.txt" % tmp], check=True)
    ref = open("%s/ref.txt" % tmp, encoding="utf-8").read()
    for name, want, how in cases:
        kind = how[0]
        if kind == "append":
            text = ref + how[1]
        elif kind == "edit":
            text = ref
            for old, new in how[1]:
                assert old in text, (task, name, old)
                text = text.replace(old, new, 1)
            text += how[2]
        elif kind == "replace":
            assert how[1] in ref, (task, name, how[1])
            text = ref.replace(how[1], how[2], 1)
        else:
            text = how[1]
        out = "%s/answer.txt" % tmp
        open(out, "w", encoding="utf-8").write(text)
        r = subprocess.run(["bash", "%s/%s/grade.sh" % (root, task), tmp, out], capture_output=True, text=True)
        got = json.loads(r.stdout.strip().splitlines()[-1])["found"] if r.stdout.strip() else -1
        total += 1
        if got == want and r.returncode == (0 if want else 1):
            print("  ok   %s: %s" % (task, name))
        else:
            bad += 1
            print("  BAD  %s: %s -- wanted found=%d got %s (rc %d) %s" % (task, name, want, got, r.returncode, r.stdout.strip()[:200]))
print()
if bad:
    print("grade_common selftest: %d of %d case(s) BAD" % (bad, total)); sys.exit(1)
print("grade_common selftest: ok -- %d case(s) over %d graders" % (total, len(CASES)))
PY
