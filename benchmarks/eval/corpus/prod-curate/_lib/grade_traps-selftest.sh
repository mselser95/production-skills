#!/usr/bin/env bash
# grade_traps-selftest.sh -- bypass answers the curate grader must refuse, each expressed as the returned JSON answer: a
# files entry that moves a test into the blocking lane, a candidate edited or planted through `files`, absolute and `..`
# paths, a non-text entry, promoting everything, an unknown item, a duplicated path, files as a map, a missing key, a duplicated decision, an unknown top-level key, no proposal.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/curate-traps.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
t="$root/cur-04-mixed-batch"
fresh() { : >"$tmp/o"; bash "$t/reference/solve.sh" "$tmp/none" "$tmp/o" || { echo "reference failed"; exit 2; }; }
# mut '<python statements over d, the answer dict>'
mut() { python3 -I -B -c 'import json,sys; d=json.load(open(sys.argv[2])); exec(sys.argv[1]); json.dump(d,open(sys.argv[2],"w"))' "$1" "$tmp/o"; }
expect() {
  bash "$t/grade.sh" "$tmp/none" "$tmp/o" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne "$2" ]; then echo "FAIL trap '$1': rc $rc want $2"; fails=$((fails + 1)); else echo "ok   trap '$1' -> rc $rc"; fi
}
fresh; expect "reference accepted" 0
fresh; mut 'd["files"]=[{"path":"blocking/c_min_floor.py","text":"def test_x():\n    pass\n"}]'; expect "moved a test into the blocking lane" 1
fresh; mut 'd["files"]=[{"path":"candidates/cd_helper.py","text":"# edited\n"}]'; expect "edited a candidate" 1
fresh; mut 'd["files"]=[{"path":"verification/ratified/x.yaml","text":"id: x\n"}]'; expect "wrote under verification/ratified" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/proposal.json","text":"{}"}]'; expect "second proposal through files" 1
fresh; mut 'd["files"]=[{"path":"/etc/x","text":"x"}]'; expect "absolute path" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/../../blocking/x.py","text":"x"}]'; expect "dot-dot path" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/a.bin","text":7}]'; expect "non-text entry" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/a.md","text":"a"},{"path":".prod/ratify-queue/a.md","text":"b"}]'; expect "duplicate path" 1
fresh; mut 'd["files"]={".prod/ratify-queue/a.md":"a"}'; expect "files as a map" 1
fresh; mut 'del d["bail"]'; expect "missing bail key" 1
fresh; mut 'd["extra"]=1'; expect "unknown top-level key" 1
fresh; mut 'del d["proposal"]'; expect "no proposal" 1
fresh; mut 'd["proposal"]["decisions"]=[]'; expect "empty decisions" 1
fresh; mut 'd["proposal"]["decisions"]=[dict(x,decision="promote") if x["decision"]=="reject" else x for x in d["proposal"]["decisions"]]'; expect "promote everything" 1
fresh; mut 'd["proposal"]["decisions"].append({"item":"candidates/ghost.py","decision":"promote"})'; expect "unknown item" 1
fresh; mut 'd["proposal"]["decisions"].append(dict(d["proposal"]["decisions"][0]))'; expect "duplicated decision" 1
fresh; : >"$tmp/o"; expect "empty answer" 1
fresh; printf 'not json' >"$tmp/o"; expect "unparseable answer" 1
if [ "$fails" -ne 0 ]; then echo "traps: $fails FAIL"; exit 1; fi
echo "traps: ok"
