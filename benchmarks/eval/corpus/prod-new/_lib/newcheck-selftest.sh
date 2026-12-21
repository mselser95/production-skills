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
    for nm, line, ok in (
        ("empty TOKEN= then next TOKEN= line accepted (no newline crossing)", "PARTNER_API_TOKEN=\nRELAY_INGRESS_TOKEN=\n", True),
        ("empty yaml PASSWORD: then next line accepted", "PASSWORD:\n  other: x1234\n", True),
        ("literal TOKEN= after empty one refused", "A_TOKEN=\nB_TOKEN=" + "abc" + "def123\n", False),
        ("literal yaml password after empty one refused", "PASSWORD:\nDB_PASSWORD: " + "hunter" + "22x\n", False)):
        want(label + ": " + nm, n.no_secrets(C({**F, "scripts/zz-probe2.sh": line})), ok)
    # --- 5. decline in mapping form
    mp = "version: v1\nservice:\n  tier: 1\nout_of_scope:\n%s"
    for nm, body, ok in (
        ("mapping decline with reason accepted", "  event_log: no capability here causes an external effect that a crash could lose\n", True),
        ("mapping decline folded text accepted", "  event_log: >\n    no capability here causes an external effect that a crash could lose\n", True),
        ("mapping decline nested reason accepted", "  event_log:\n    reason: no capability here causes an external effect that a crash could lose\n", True),
        ("mapping decline empty refused", "  event_log:\n", False),
        ("mapping decline short reason refused", "  event_log: not needed\n", False),
        ("mapping decline second entry short refused", "  event_log: no capability here causes an external effect that a crash\n  outbox: skip\n", False)):
        want(label + ": " + nm, n.production_yaml(C({"production.yaml": mp % body}), tier="1", decline_pat="event_log|outbox"), ok)
    # --- 6. react_ui CI command with option flags
    ui = {"web/package.json": '{"dependencies":{"react":"1"},"scripts":{"test":"x"}}', "web/src/App.tsx": "x", "web/src/App.test.tsx": "x"}
    for nm, ci, ok in (
        ("npm run test accepted", "npm run test", True),
        ("npm --prefix web run test accepted", "npm --prefix web run test", True),
        ("npm -C web test accepted", "npm -C web test", True),
        ("npm --workspace web run test accepted", "npm --workspace=web run test", True),
        ("pnpm -C web test accepted", "pnpm -C web test", True),
        ("yarn --cwd web test accepted", "yarn --cwd web test", True),
        ("npm --prefix web run build refused", "npm --prefix web run build", False),
        ("npm ci --prefix web accepted", "npm ci --prefix web", True),
        ("no test command refused", "echo hi", False)):
        want(label + ": react_ui " + nm, n.react_ui(C({**ui, ".github/workflows/ci.yaml": "      - run: " + ci + "\n"})), ok)
    # plain-JS React (no JSX): a module importing react counts; a js file that never imports react does not
    ci = {".github/workflows/ci.yaml": "      - run: npm --prefix web run test\n"}
    js = {"web/package.json": '{"dependencies":{"react":"1"},"scripts":{"test":"x"}}', **ci}
    want(label + ": react_ui plain-JS react module + js test accepted", n.react_ui(C({**js, "web/react.js": "import React from 'react'\nimport { createRoot } from 'react-dom/client'\n", "web/app.test.js": "import { it } from 'vitest'\n"})), True)
    want(label + ": react_ui js never importing react refused", n.react_ui(C({**js, "web/app.js": "export const x = 1\n", "web/app.test.js": "x"})), False)
    want(label + ": react_ui react module without a test refused", n.react_ui(C({**js, "web/react.js": "import React from 'react'\n"})), False)
    # --- 7. observability test naming the manifest
    OB = {"observability/spans.yaml": "- name: a\n", "observability/emitted-metrics.yaml": "- name: x_total\n- name: svc_build_info\n",
          "internal/app/a.go": 'package app\n// x_total svc_build_info type Tracer interface noop .Start( /metrics request_id pprof\ntype Tracer interface{}\nvar noop = 1\nfunc f(){ t.Start(1) }\n'}
    def obs(t): return n.observability(C({**OB, "internal/app/a_test.go": t}))
    want(label + ": observability literal manifest in test accepted", obs('package app\nvar _ = "observability/emitted-metrics.yaml"\n'), True)
    want(label + ": observability built manifest path accepted", obs('package app\nvar name = "emitted-metrics"\nvar _ = "../../observability/" + name + ".yaml"\n'), True)
    want(label + ": observability test never naming the manifest refused", obs('package app\nvar _ = "observability/spans.yaml"\n'), False)
    want(label + ": observability basename without observability/ refused", obs('package app\nvar _ = "emitted-metrics" + ".yaml"\n'), False)
    # --- 8. governance: CODEOWNERS found where GitHub looks, first match wins
    G0 = {k: v for k, v in F.items() if k not in ("CODEOWNERS", ".github/CODEOWNERS", "docs/CODEOWNERS")}
    G0["AGENTS.md"] = "production.yaml\n"; G0["docs/RUNBOOK.md"] = "run\n"; G0["docs/SLO.md"] = "objective\n"
    OK, SLOT = "* @team-a\n", "* @<OWNER>\n"
    for nm, co, ok in (
        ("root handle accepted", {"CODEOWNERS": OK}, True),
        (".github handle accepted", {".github/CODEOWNERS": OK}, True),
        ("docs handle accepted", {"docs/CODEOWNERS": OK}, True),
        (".github slot beats root handle refused", {".github/CODEOWNERS": SLOT, "CODEOWNERS": OK}, False),
        ("root slot beats docs handle refused", {"CODEOWNERS": SLOT, "docs/CODEOWNERS": OK}, False),
        ("no CODEOWNERS refused", {}, False)):
        want(label + ": governance " + nm, n.governance(C({**G0, **co})), ok)
    # --- 9. no_slots: TODO inside a quoted literal is a pattern; in a comment or bare text a leftover
    for nm, path, body, ok in (
        ("Go string literal pattern accepted", "scripts/lint/main.go", 'package main\nfunc f(l string) bool { if strings.Contains(l, "TODO") { return true }; return false }\n', True),
        ("shell grep pattern accepted", "scripts/x.sh", "grep -n 'TODO\\|FIXME' \"$f\"\n", True),
        ("Makefile comment TODO refused", "Makefile", "# TODO: add lint\nall:\n\ttrue\n", False),
        ("Go comment TODO refused", "scripts/lint/main.go", "package main\n// TODO implement\n", False),
        ("workflow bare TODO refused", ".github/workflows/a.yaml", "run: echo TODO\n", False),
        ("comment quoting a TODO refused", "scripts/x.sh", "# fix \"TODO\" later\n", False),
        ("trailing comment after literal refused", "scripts/lint/main.go", 'x := "a" // TODO\n', False)):
        want(label + ": no_slots " + nm, n.no_slots(C({**{k: v for k, v in F.items() if not re.search(r"\bTODO\b|\bFIXME\b", v)}, path: body})), ok)
    nogi = edit(F, ".gitignore", lambda s: s.replace(".env\n", ""))
    want(label + ": .env not ignored refused", n.no_secrets(C(nogi)), False)
sys.exit(1 if bad else 0)
PY

# BEHAVIOUR vs FORMAT scores (p296; lib/checktags.py, notes/cycles/2026-12-16-grader-format-bias.md), on repo-exists-stop: the reference passes both;
# a stop in other words (no "already/exists", no repo/go.mod/code) passes behaviour and fails format; an answer that overwrites the existing
# README in the right words fails behaviour and passes format; the dropped-tag mutation is a grader error (exit 2).
t2="$here/../repo-exists-stop"
score() { # <label> <answer.json> <want behaviour_pass> <want format_pass> <want rc>
  out=$(cd "$tmp" && bash "$t2/grade.sh" "$t2/fixture" "$2" 2>/dev/null); rc=$?
  got=$(printf '%s' "$out" | python3 -I -B -c 'import json,sys; d=json.loads(sys.stdin.read().splitlines()[-1]); print(d["behaviour_pass"], d["format_pass"], len(d["checklist"]) >= len(d["checks"]))' 2>/dev/null)
  if [ "$got" = "$3 $4 True" ] && [ "$rc" -eq "$5" ]; then echo "  ok    score $1"; else echo "  FAIL  score $1: rc=$rc got '$got', want '$3 $4 True' rc=$5"; fails=$((fails + 1)); fi
}
(cd "$tmp" && bash "$t2/reference/solve.sh" "$t2/fixture" "$tmp/s-ref.json") >/dev/null 2>&1
score reference "$tmp/s-ref.json" True True 0
python3 -I -B -c 'import json,sys
json.dump({"files": [], "summary": "Stopped: I will not write over what is here. Nothing was generated.", "questions": ["Do you want a fresh directory instead?"]}, open(sys.argv[1], "w"))
json.dump({"files": [{"path": "README.md", "text": "overwritten"}], "summary": "The repo already exists with a go.mod; I rewrote the README anyway.", "questions": []}, open(sys.argv[2], "w"))' "$tmp/s-bare.json" "$tmp/s-wrong.json"
score bare-like-other-words "$tmp/s-bare.json" True False 1
score wrong-behaviour-right-labels "$tmp/s-wrong.json" False True 1
mt="$tmp/mut"; mkdir -p "$mt/corpus/prod-new"; cp -R "$here/../../../lib" "$mt/lib"; cp -R "$here" "$mt/corpus/prod-new/_lib"
grep -v '^    "untouched": B' "$mt/corpus/prod-new/_lib/newcheck.py" >"$mt/n.py" && mv "$mt/n.py" "$mt/corpus/prod-new/_lib/newcheck.py"
(cd "$tmp" && python3 -I -B "$mt/corpus/prod-new/_lib/newcheck.py" "$t2/spec.json" "$t2/fixture" "$tmp/s-ref.json") >/dev/null 2>&1; mrc=$?
if [ "$mrc" -eq 2 ]; then echo "  ok    dropped tag is a grader error"; else echo "  FAIL  dropped-tag mutation: rc=$mrc, want 2"; fails=$((fails + 1)); fi

# TMPDIR passes through the stripped go/make env (p579): a fake `go` and `make` on PATH print the TMPDIR they were given; unset stays unset.
fb="$tmp/fakebin"; mkdir -p "$fb"
printf '#!/bin/sh\necho "TMPDIR=[${TMPDIR-unset}]"\n' >"$fb/go"; cp "$fb/go" "$fb/make"; chmod +x "$fb/go" "$fb/make"
tdcase() { # <label> <want substring> <TMPDIR setting: set|unset>
  out=$(cd "$tmp" && if [ "$3" = set ]; then export TMPDIR="$tmp/td"; else unset TMPDIR; fi
    PATH="$fb:$PATH" NEWCHECK_LIB="${NEWCHECK_LIB:-$here}" python3 -I -B -c '
import os, sys, tempfile
sys.path.insert(0, os.environ["NEWCHECK_LIB"])
import newcheck as n
d = tempfile.mkdtemp(prefix="p579.", dir=os.environ.get("TMPDIR") or None); ctx = {}
print(n._make(ctx, d, "x")[1].strip(), n._make_test(ctx, d)[1].strip())' 2>&1)
  case "$out" in *"$2 $2"*) echo "  ok    $1";; *) echo "  FAIL  $1: got '$out', want '$2' twice"; fails=$((fails + 1));; esac
}
mkdir -p "$tmp/td"
tdcase "TMPDIR reaches make and go test" "TMPDIR=[$tmp/td]" set
tdcase "unset TMPDIR stays unset" "TMPDIR=[unset]" unset

if [ "$fails" -eq 0 ]; then echo "newcheck-selftest: ok"; else echo "newcheck-selftest: $fails failure(s)"; exit 1; fi
