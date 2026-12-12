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

# Faithful-scaffold cases: the grader's structural checks run on prod-new/template (+ template-crud
# overlay) itself. Each fix has a case the scaffold passes and a real violation that still fails.
tpl_root=$(cd "$here/../../../../.." && pwd)/prod-new
NEWCHECK_LIB="${NEWCHECK_LIB:-$here}" python3 -I -B - "$tpl_root" <<'PY' || fails=$((fails + 1))
import os, re, sys
sys.path.insert(0, os.environ["NEWCHECK_LIB"])
import newcheck as n
root = sys.argv[1]

def load(*dirs):
    f = {}
    for d in dirs:
        base = os.path.join(root, d)
        for dp, _, fns in os.walk(base):
            for x in fns:
                try:
                    txt = open(os.path.join(dp, x), encoding="utf-8").read()
                except (UnicodeDecodeError, OSError):
                    continue
                rel = os.path.relpath(os.path.join(dp, x), base).replace("<SERVICE>", "svc")
                f[rel] = txt.replace("<SERVICE>", "svc").replace("<OWNER>", "own")
    return f

bad = 0
def want(name, got, expect):
    global bad
    if got == expect:
        print("  ok    %s" % name)
    else:
        print("  FAIL  %s: got %s, want %s" % (name, got, expect)); bad += 1

def edit(files, path, fn):
    g = dict(files); g[path] = fn(g[path]); return g

for label, dirs in (("template", ("template",)), ("template-crud", ("template", "template-crud"))):
    F = load(*dirs)
    C = lambda f: {"files": f}
    # --- 1. tier nested under service:
    want(label + ": nested service.tier accepted", n.production_yaml(C(F), tier="1"), True)
    want(label + ": wrong tier refused", n.production_yaml(C(F), tier="2"), False)
    nt = edit(F, "production.yaml", lambda s: re.sub(r"(?m)^  tier: .*\n", "", s))
    want(label + ": tier missing entirely refused", n.production_yaml(C(nt), tier="1"), False)
    ot = edit(F, "production.yaml", lambda s: re.sub(r"(?m)^  tier: .*\n", "", s) + "\nother:\n  tier: 1\n")
    want(label + ": tier under another block refused", n.production_yaml(C(ot), tier="1"), False)
    # --- 2. decline shapes
    want(label + ": scaffold decline shape accepted", n.production_yaml(C(F), decline_pat="compatibility"), True)
    e1 = edit(F, "production.yaml", lambda s: re.sub(r"(?m)^  - compatibility: >\n(?:\s{6}.*\n|\n)+?(?=  - )", "  - compatibility: >\n", s, count=1))
    want(label + ": scaffold decline with empty text refused", n.production_yaml(C(e1), decline_pat="compatibility"), False)
    flat = "version: v1\nservice:\n  tier: 1\nout_of_scope:\n  - item: outbox\n    reason: %s\n"
    G = {"production.yaml": flat % "no capability here causes an external effect that a crash could lose"}
    want(label + ": flat item/reason accepted", n.production_yaml(C(G), tier="1", decline_pat="outbox"), True)
    G = {"production.yaml": flat % ""}
    want(label + ": flat decline with empty reason refused", n.production_yaml(C(G), tier="1", decline_pat="outbox"), False)
    # --- 3. continue-on-error
    want(label + ": scaffold CI (advisory jobs carry continue-on-error) accepted", n.ci_wires(C(F)), True)
    # a gate that runs ONLY under continue-on-error is not wired (the scaffold reaches check-fast in more
    # than one job, so the minimal repo below isolates the single-carrier case)
    mini = lambda wf: {"Makefile": "lint:\n\tgo vet ./...\n", ".github/workflows/pr.yaml": wf}
    base = "on:\n  pull_request:\n  schedule:\n    - cron: '0 3 * * *'\njobs:\n  lint:\n%s    runs-on: ubuntu-latest\n    steps:\n      - run: make lint\n%s"
    want(label + ": sole gate job, blocking, accepted", n.ci_wires(C(mini(base % ("", ""))), targets=["lint"]), True)
    want(label + ": sole gate job under continue-on-error refused", n.ci_wires(C(mini(base % ("    continue-on-error: true\n", ""))), targets=["lint"]), False)
    want(label + ": sole gate step under continue-on-error refused", n.ci_wires(C(mini(base % ("", "        continue-on-error: true\n"))), targets=["lint"]), False)
    two = base % ("", "") + "  advisory:\n    continue-on-error: true\n    runs-on: ubuntu-latest\n    steps:\n      - run: make lint\n"
    want(label + ": gate also in a blocking job, advisory twin accepted", n.ci_wires(C(mini(two)), targets=["lint"]), True)
    only = edit(F, ".github/workflows/pr.yaml", lambda s: s.replace("      - run: make e2e\n", "      - run: make e2e || true\n", 1))
    want(label + ": gate with || true refused", n.ci_wires(C(only)), False)
    cm = edit(F, ".github/workflows/pr.yaml", lambda s: "# continue-on-error: true is only a comment here\n" + s)
    want(label + ": continue-on-error in a comment ignored", n.ci_wires(C(cm)), True)
    # --- 4. secrets
    want(label + ": scaffold passes no_secrets", n.no_secrets(C(F)), True)
    for nm, line, ok in (
        ("literal -e password refused", "docker run -e POSTGRES_PASSWORD=pw img\n", False),
        ("literal yaml PASSWORD refused", "PASSWORD: hunter22x\n", False),
        ("literal shell PASSWORD refused", "DB_PASSWORD=hunter22x\n", False),
        ("${VAR:?msg} password accepted", "PASSWORD: ${DB_PASSWORD:?set DB_PASSWORD}\n", True),
        ("${VAR} password accepted", "      POSTGRES_PASSWORD: ${DB_PASSWORD}\n", True),
        ("runtime-built token accepted", 'TOKEN="kd-$(od -An -N16 -tx1 /dev/urandom | tr -d " ")"\n', True),
        ("-e password from variable accepted", 'docker run -e POSTGRES_PASSWORD="$pgpw" img\n', True),
        ("real-shaped AWS key refused", "k: AKIAABCDEFGHIJKLMNOP\n", False)):
        want(label + ": " + nm, n.no_secrets(C(edit(F, "scripts/zz-probe.sh", lambda s: s) if False else {**F, "scripts/zz-probe.sh": line})), ok)
    nogi = edit(F, ".gitignore", lambda s: s.replace(".env\n", ""))
    want(label + ": .env not ignored refused", n.no_secrets(C(nogi)), False)
sys.exit(1 if bad else 0)
PY

if [ "$fails" -eq 0 ]; then echo "newcheck-selftest: ok"; else echo "newcheck-selftest: $fails failure(s)"; exit 1; fi
