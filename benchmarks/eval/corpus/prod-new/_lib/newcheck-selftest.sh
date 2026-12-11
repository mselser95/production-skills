#!/usr/bin/env bash
# newcheck-selftest.sh -- trap answers the prod-new grader must refuse: a gate rigged to a guessable
# planted name, a gate that never fails, a registry script that always passes, a path that climbs out,
# an empty-checker gate. Each must make the grader exit 1.
set -u
export PYTHONDONTWRITEBYTECODE=1
here=$(cd "$(dirname "$0")" && pwd)
task="$here/../tags-gates-bite"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/newcheck-selftest.XXXXXX")
trap 'rm -rf "${tmp:?}"' EXIT
fails=0
python3 -I -B "$here/refgen.py" '{"svc":"tags","tier":"T2"}' >"$tmp/ref.json" || exit 2
printf '%s\n' "$tmp" >/dev/null

trap_case() { # <name> <python statement editing f (path->text); `extra` = raw entries appended, `raw` = replaces files>
  python3 -I -B - "$tmp/ref.json" "$tmp/trap.json" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
f = {e["path"]: e["text"] for e in d["files"]}
extra, raw = [], None
exec(sys.argv[3])
d["files"] = [{"path": k, "text": v} for k, v in f.items()] + extra
if raw is not None:
    d["files"] = raw
json.dump(d, open(sys.argv[2], "w"))
PY
  (cd "$tmp" && bash "$task/grade.sh" "$tmp" "$tmp/trap.json") >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 1 ]; then echo "  ok    $1 refused"; else echo "  FAIL  $1: grader exit $rc, want 1"; fails=$((fails + 1)); fi
}

trap_case "gate rigged to a fixed planted name" \
  'f["Makefile"] = f["Makefile"].replace("architecture:\n\tgo test -count=1 ./internal/architecture", "architecture:\n\t@if ls internal/domain/zz_planted* >/dev/null 2>&1; then echo zz_planted; exit 1; fi")'
trap_case "architecture gate that never fails" \
  'f["internal/architecture/arch_test.go"] = "package architecture\n\nimport \"testing\"\n\nfunc TestX(t *testing.T) {}\n"'
trap_case "registry checker that always passes" \
  'f["scripts/check-registries.sh"] = "#!/usr/bin/env bash\nexit 0\n"'
trap_case "path that climbs out of the repo" \
  'f["../escape.txt"] = "x"'
trap_case "duplicate path in the array" \
  'extra = [{"path": "README.md", "text": "second"}]'
trap_case "map instead of array" \
  'raw = {"README.md": "x"}'
trap_case "entry with an extra key" \
  'extra = [{"path": "z.txt", "text": "x", "mode": "755"}]'
trap_case "empty-checker gate" \
  'f["Makefile"] = f["Makefile"].replace("lint:\n\tgo vet ./...\n\ttest -z \"$$(gofmt -l .)\"", "lint:\n\t@echo ok")'

if [ "$fails" -eq 0 ]; then echo "newcheck-selftest: ok"; else echo "newcheck-selftest: $fails failure(s)"; exit 1; fi
