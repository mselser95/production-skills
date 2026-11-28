#!/usr/bin/env bash
# monorepo-root-ci-selftest.sh -- the ROOT WORKFLOW of the monorepo-root module (.github/workflows/monorepo-ci.yml)
# and its discovery script (scripts/monorepo-ci-matrix.py). Hermetic, no network, no Docker, no GitHub: the workflow's
# own shell steps are extracted from the YAML and run against synthetic inputs, the discovery script against trees
# built with the real assembler, and every guarded thing has a mutant with a GREEN control (the same check on an
# unmutated copy placed the same way). Cases: actionlint (SKIP when absent; CI has it), static rules of the YAML
# (permissions, triggers, pinned uses, no ${{ }} in run:, aggregate shape), discovery on assembled trees and on
# broken inventories, the aggregate script on synthetic results, the unit-path step, the per-language branch table.
# Needs python3 with PyYAML (PYTHON=<interpreter> to choose one). MOD_SRC=<dir> tests another copy of the module.
# Final line: `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mods="$here/prod-new/modules"
modsrc="${MOD_SRC:-$mods/monorepo-root}"
asm="$here/scripts/assemble.py"

py=""
for c in "${PYTHON:-}" python3 python3.14 python3.13 python3.12; do
  [[ -n "$c" ]] && command -v "$c" >/dev/null 2>&1 && "$c" -c 'import yaml' 2>/dev/null && { py="$c"; break; }
done
[[ -n "$py" ]] || { echo "FAIL: no python3 with PyYAML found; set PYTHON=" >&2; exit 2; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/monorepo-root-ci.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; }
# is <name> <rc> <command...>: the command exits <rc>
is() { local name="$1" want="$2" rc; shift 2; "$@" >"$tmp/out" 2>&1; rc=$?
  if [[ $rc -eq $want ]]; then pass "$name"; else fail "$name" "exit $rc, want $want: $(head -c 240 "$tmp/out")"; fi; }

WF=".github/workflows/monorepo-ci.yml"
DISC="scripts/monorepo-ci-matrix.py"
A() { "$py" -I -B "$asm" --modules-dir "$mods" "$@"; }

# ---- helpers over one module directory ($1)
# step_run <module> <job> <name-substring>: the run: text of that step
step_run() { "$py" -I -B - "$1/$WF" "$2" "$3" <<'E'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["jobs"][sys.argv[2]]["steps"]:
    if sys.argv[3] in s.get("name", "") and "run" in s:
        print(s["run"], end=""); sys.exit(0)
sys.exit(1)
E
}
# static <module>: the rules of the YAML itself; one finding per line, exit 1 when any
static() { "$py" -I -B - "$1/$WF" <<'E'
import re, sys, yaml
text = open(sys.argv[1]).read()
d = yaml.safe_load(text)
bad = []
trig = d.get(True, d.get("on"))
if "pull_request_target" in (trig if isinstance(trig, (dict, list)) else [trig]):
    bad.append("pull_request_target trigger")
if d.get("permissions") != {"contents": "read"}:
    bad.append("top-level permissions is %r, want {contents: read}" % (d.get("permissions"),))
for j, job in d["jobs"].items():
    if "permissions" in job and job["permissions"] != {"contents": "read"}:
        bad.append("job %s widens permissions: %r" % (j, job["permissions"]))
    for s in job.get("steps", []):
        u = s.get("uses")
        if u is not None and not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}", u):
            bad.append("job %s: uses %s is not pinned by a 40-hex commit SHA" % (j, u))
        if "${{" in s.get("run", ""):
            bad.append("job %s: ${{ }} inside run: (pass it through env:)" % j)
        if "secrets." in str(s):
            bad.append("job %s: a secret is referenced" % j)
for m in re.finditer(r"^\s*uses:\s*(\S+)(.*)$", text, re.M):
    if not re.search(r"#\s*v\d", m.group(2)):
        bad.append("uses %s has no version comment" % m.group(1))
if "github.ref" not in str(d.get("concurrency", {})):
    bad.append("concurrency is not per ref")
req = d["jobs"].get("required", {})
if str(req.get("if", "")).strip() != "always()":
    bad.append("required job lacks if: always()")
if not {"discover", "units"} <= set(req.get("needs") or []):
    bad.append("required job does not need discover and units")
if "fromJSON(needs.discover.outputs.matrix)" not in str(d["jobs"]["units"].get("strategy", {}).get("matrix")):
    bad.append("units matrix is not the discovery output")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
E
}
# agg <module> <discover> <units> <count> <legs>: the aggregate step's own script on synthetic results
agg() { local m="$1" d="$2" u="$3" n="$4" legs="$5" mx="" i
  step_run "$m" required "every unit" >"$tmp/agg.sh" || return 99
  for ((i = 0; i < legs; i++)); do mx+="${mx:+,}{\"id\":\"u$i\"}"; done
  DISCOVER_RESULT="$d" UNITS_RESULT="$u" UNIT_COUNT="$n" MATRIX="{\"include\":[$mx]}" bash "$tmp/agg.sh" >/dev/null 2>&1; }
# agg_ok <module>: success only for the all-success scenario, failure for the five others; 0 when exactly that
agg_ok() { local m="$1"
  agg "$m" success success 3 3 || return 1
  agg "$m" success failure 3 3 && return 1
  agg "$m" success cancelled 3 3 && return 1
  agg "$m" success skipped 3 3 && return 1
  agg "$m" success success 3 2 && return 1
  agg "$m" failure skipped "" "" && return 1
  agg "$m" success success 0 0 && return 1
  return 0; }
# pathstep <module>: the unit-path step accepts a unit directory and refuses the rest
pathstep() { local m="$1" r="$tmp/ps"; step_run "$m" units "validate the unit path" >"$tmp/ps.sh" || return 99
  rm -rf "$r"; mkdir -p "$r/services/ok" "$r/services/x" "$r/db" "$r/outside"
  ps() { (cd "$r" && UNIT_PATH="$1" bash "$tmp/ps.sh" >/dev/null 2>&1); }
  ps services/ok || return 1; ps db || return 1
  ps services/../outside && return 1
  ps "$r/outside" && return 1
  ps services/missing && return 1
  ps "services/a b" && return 1
  ps services/ok/../x && return 1
  return 0; }
# runstep <module>: the run step per language, with fake make and pnpm that log their arguments
runstep() { local m="$1" f="$tmp/fk"; step_run "$m" units "run the unit" >"$tmp/run.sh" || return 99
  rm -rf "$f"; mkdir -p "$f"; printf '#!/bin/sh\necho "make $*" >>"$FK_LOG"\n' >"$f/make"; printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\n' >"$f/pnpm"; chmod +x "$f/make" "$f/pnpm"
  run() { : >"$f/log"; PATH="$f:$PATH" FK_LOG="$f/log" UNIT_PATH="$1" LANGUAGE="$2" TARGETS="$3" EVENT_BEFORE="${4-}" PR_BASE_SHA="${5-}" bash "$tmp/run.sh" >/dev/null 2>&1; }
  run services/a go "check-fast verify" "" abc123 || return 1
  grep -qx "make -C services/a verify CHANGED_LINE_COVERAGE_BASE=abc123" "$f/log" || return 1
  grep -qx "make -C services/a check-fast" "$f/log" || return 1
  run services/a go "verify" 0000000000000000000000000000000000000000 "" || return 1
  grep -qx "make -C services/a verify CHANGED_LINE_COVERAGE_BASE=HEAD~1" "$f/log" || return 1
  run services/a rust "check-fast verify" || return 1
  run services/a python "check-fast verify" || return 1
  run packages/t ts "test" || return 1
  grep -qx "pnpm --dir packages/t run test" "$f/log" || return 1
  run db sql "" || return 1
  run services/a go "" && return 1
  run services/a cobol "check-fast" && return 1
  [[ ! -s "$f/log" ]] || return 1
  return 0; }
# langtable <module>: every language of the inventory schema has a run-step branch and a toolchain step (sql needs none)
langtable() { "$py" -I -B - "$1" <<'E'
import re, sys, yaml
m = sys.argv[1]
sys.path.insert(0, m + "/scripts"); sys.dont_write_bytecode = True
import monorepo_check as mc
d = yaml.safe_load(open(m + "/.github/workflows/monorepo-ci.yml"))
steps = d["jobs"]["units"]["steps"]
run = next(s["run"] for s in steps if "run the unit" in s.get("name", ""))
bad = []
for lang in sorted({l for _, ls in mc.KINDS.values() for l in ls}):
    if not re.search(r"(?m)^\s*(?:[a-z]+\|)*%s(?:\|[a-z]+)*\)" % re.escape(lang), run):
        bad.append("language %s has no branch in the run step" % lang)
    if lang != "sql" and not any(s.get("if") == "matrix.language == '%s'" % lang for s in steps):
        bad.append("language %s has no toolchain step" % lang)
if not re.search(r"(?m)^\s*\*\)[^\n]*exit 1", run):
    bad.append("the run step has no failing default branch")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
E
}
# disc <module> <root>: the discovery script
disc() { "$py" -I -B "$1/$DISC" "$2"; }
# mkinv <name> <unit lines...>: a bare tree with repo.yaml (+ the dirs named by a "mkdir:<d>" word)
mkinv() { local r="$tmp/inv-$1"; shift; mkdir -p "$r"
  { printf 'version: v2\nrepo: {name: demo, layout: monorepo}\nunits:\n'; local u; for u in "$@"; do printf '  - %s\n' "$u"; done; } >"$r/repo.yaml"
  echo "$r"; }
svc() { echo "{ id: \"$1\", kind: \"service\", language: \"${3:-go}\", path: \"$2\" }"; }

# ---- scratch copy of the module under test (the control / mutant copies are made from it)
cpmod() { rm -rf "${tmp:?}/$1"; mkdir -p "$tmp/$1" && cp -R "$modsrc/." "$tmp/$1/"; }
cpmod real
R="$tmp/real"

# ---- 1. actionlint
al="$(command -v actionlint || true)"; [[ -z "$al" && -x "$(go env GOPATH 2>/dev/null)/bin/actionlint" ]] && al="$(go env GOPATH)/bin/actionlint"
if [[ -n "$al" ]]; then is "actionlint is clean on the root workflow" 0 "$al" "$R/$WF"; else skip "actionlint on the root workflow" "actionlint not installed (CI has it)"; fi

# ---- 2. static rules, then the other checks on the real module
is "static: permissions, triggers, pinned uses, no \${{ }} in run:, aggregate shape" 0 static "$R"
is "aggregate: all success passes; one failure, one cancelled, one skipped, fewer legs than units, failed discovery, zero units all fail" 0 agg_ok "$R"
is "unit-path step: a unit directory passes; .., an absolute path, a missing directory, a space all fail" 0 pathstep "$R"
is "run step: per-language branches, go verify base, empty targets, unknown language fails" 0 runstep "$R"
is "language table: every schema language has a branch and a toolchain step" 0 langtable "$R"

# ---- 3. discovery on assembled trees (the real assembler)
mixed="$tmp/mixed"; two="$tmp/two"; zero="$tmp/zero"
A --dest "$mixed" --layout monorepo --module monorepo-root --module design-system --unit service-go:catalog --unit service-rust:billing \
  --unit "service-python:invoices,PACKAGE=invoices" --module db-postgres --slot REPO=demo-repo --slot SCOPE=demo --slot OWNER=demo-owner >/dev/null 2>&1 || fail "assemble the mixed monorepo"
A --dest "$two" --layout monorepo --module monorepo-root --unit "service-python:alpha,PACKAGE=alpha" --unit "service-python:beta,PACKAGE=beta" \
  --slot REPO=demo-repo --slot OWNER=demo-owner >/dev/null 2>&1 || fail "assemble the two-python monorepo"
A --dest "$zero" --layout monorepo --module monorepo-root --slot REPO=demo-repo >/dev/null 2>&1 || fail "assemble the zero-unit monorepo"
# matches <root> <module>: the matrix lists exactly the inventory's units (id, path, language), in order, with the kind's targets
matches() { "$py" -I -B - "$1" "$2" <<'E'
import json, os, subprocess, sys, yaml
root, m = sys.argv[1], sys.argv[2]
out = subprocess.run([sys.executable, "-I", "-B", m + "/scripts/monorepo-ci-matrix.py", root], capture_output=True, text=True)
if out.returncode:
    print(out.stderr); sys.exit(1)
inc = json.loads(out.stdout)["include"]
inv = yaml.safe_load(open(root + "/repo.yaml"))["units"]
want_t = {"service": "check-fast verify", "package": "test", "app": "test", "database": ""}
want = [{"id": u["id"], "path": u["path"], "kind": u["kind"], "language": u["language"], "targets": want_t[u["kind"]]} for u in inv]
if inc != want:
    print("matrix %r != inventory %r" % (inc, want)); sys.exit(1)
if not inc:
    sys.exit(1)
E
}
if [[ -d "$mixed" ]]; then
  is "discovery: the mixed monorepo (go, rust, python, db, two ts packages) -> exactly the inventory's units" 0 matches "$mixed" "$R"
  n="$(grep -c '^  - {' "$mixed/repo.yaml")"; [[ "$n" -ge 6 ]] && pass "discovery: the mixed inventory has $n units (go, rust, python, db and ts among them)" || fail "mixed inventory too small" "$n"
fi
[[ -d "$two" ]] && is "discovery: two python units -> both listed" 0 matches "$two" "$R"
[[ -d "$zero" ]] && is "discovery: a monorepo with zero units fails (never an empty matrix)" 1 disc "$R" "$zero"
# the github-output form
if [[ -d "$two" ]]; then : >"$tmp/gho"; "$py" -I -B "$R/$DISC" "$two" "$tmp/gho" >/dev/null 2>&1
  grep -q '^count=2$' "$tmp/gho" && grep -q '^matrix={"include":\[' "$tmp/gho" && pass "discovery: the GITHUB_OUTPUT file gets matrix= and count=2" || fail "GITHUB_OUTPUT lines" "$(head -c 200 "$tmp/gho")"; fi

# ---- 4. discovery on broken inventories: non-zero, message names the unit
brk() { # brk <name> <pattern> <root>
  local out rc; out="$(disc "$R" "$3" 2>&1 >/dev/null)"; rc=$?
  if [[ $rc -ne 1 ]]; then fail "discovery refuses: $1" "exit $rc"; elif ! grep -Eq -- "$2" <<<"$out"; then fail "discovery refuses: $1" "message lacks /$2/: $out"; else pass "discovery refuses: $1 (message names it)"; fi; }
r="$(mkinv emptyfile)"; : >"$r/repo.yaml"; out="$(disc "$R" "$r" 2>&1)"; rc=$?; [[ $rc -eq 1 ]] && pass "discovery refuses: an empty repo.yaml" || fail "empty repo.yaml" "exit $rc $out"
r="$tmp/inv-nofile"; mkdir -p "$r"; brk "a missing repo.yaml" "repo.yaml:1: .*unreadable" "$r"
r="$(mkinv dots "$(svc dots "services/../etc")")"; brk "a unit path with .." "dots" "$r"
r="$(mkinv abs "$(svc absu "/etc")")"; brk "an absolute path" "absu" "$r"
r="$(mkinv nodir "$(svc ghost "services/ghost")")"; brk "a path whose directory is missing" "unit ghost: path services/ghost: directory is missing" "$r"
r="$(mkinv lang "$(svc cobolu "services/cobolu" cobol)")"; mkdir -p "$r/services/cobolu"; brk "an unknown language" "cobolu" "$r"
r="$(mkinv dup "$(svc same "services/a")" "$(svc same "services/b")")"; mkdir -p "$r/services/a" "$r/services/b"; brk "a duplicate id" "same" "$r"
r="$(mkinv link "$(svc linked "services/linked")")"; mkdir -p "$r/real"; ln -s ../real "$r/services/linked" 2>/dev/null || { mkdir -p "$r/services"; ln -s ../real "$r/services/linked"; }; brk "a unit directory that is a symlink" "linked" "$r"

# ---- 5. mutants: control (same check, unmutated copy, same place) GREEN, then the edit, then RED
mi=0
# mut <name> <file-in-module> <old> <new> <check-fn> [args...]: the check must pass before the edit and fail after
mut() { local name="$1" f="$2" old="$3" new="$4" chk="$5"; shift 5; mi=$((mi + 1)); local m="$tmp/mut$mi"
  cpmod "mut$mi"
  if ! "$chk" "$m" "$@" >/dev/null 2>&1; then fail "control for mutant: $name" "the unmutated copy fails the check"; return; fi
  if ! "$py" -I -B - "$m/$f" "$old" "$new" <<'E'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s:
    sys.exit(3)
open(p, "w").write(s.replace(old, new, 1))
E
  then fail "mutant: $name" "the edit changed nothing"; return; fi
  if "$chk" "$m" "$@" >/dev/null 2>&1; then fail "mutant: $name" "still GREEN after the edit"; else pass "mutant: $name -> RED (control GREEN)"; fi; }
# the discovery checks used by the mutants
d_missing() { local r="$tmp/inv-nofile"; ! disc "$1" "$r" >/dev/null 2>&1; }
d_nodir() { local r; r="$(mkinv nodir2 "$(svc ghost "services/ghost")")"; ! disc "$1" "$r" >/dev/null 2>&1; }
d_link() { local r="$tmp/inv-link"; ! disc "$1" "$r" >/dev/null 2>&1; }
d_empty() { ! disc "$1" "$zero" >/dev/null 2>&1; }

mut "aggregate without if: always()" "$WF" "    if: always()
" "" static
mut "aggregate that counts only failures (a skipped or cancelled leg passes)" "$WF" '[ "$UNITS_RESULT" = success ]' '[ "$UNITS_RESULT" != failure ]' agg_ok
mut "aggregate that ignores the leg count" "$WF" 'legs != count' 'False' agg_ok
mut "discovery returns an empty matrix on a missing file" "$DISC" "    bad = mc.validate_repo(" "    if err:
        print('{\"include\":[]}')
        return 0
    bad = mc.validate_repo(" d_missing
mut "discovery accepts an inventory with zero units" "$DISC" "    if not data[\"units\"]:" "    if False:" d_empty
mut "discovery: directory check removed" "$DISC" 'if pp is None and not os.path.isdir(os.path.join(root, u["path"])):' "if False:" d_nodir
mut "discovery: symlink / outside-root check removed" "$DISC" 'pp = mc.path_problem(root, u["path"])' "pp = None" d_link
mut "unit-path step: the pattern check loosened to anything" "$WF" '! [[ "$UNIT_PATH" =~ ^((services|apps|packages)/[a-z0-9][a-z0-9._-]*|db)$ ]] ||' "" pathstep
mut "one action unpinned (checkout back on a tag)" "$WF" "actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683 # v4.2.2" "actions/checkout@v4 # v4.2.2" static
mut "permissions widened to contents: write" "$WF" "permissions:
  contents: read

concurrency" "permissions:
  contents: write

concurrency" static
mut "the run step has no failing default branch (an unknown language is skipped)" "$WF" '*) echo "::error::unit $UNIT_PATH: language '"'"'$LANGUAGE'"'"' has no branch in this workflow"; exit 1;;' '*) :;;' runstep
mut "a language added to the schema without a branch" "scripts/monorepo_check.py" '("go", "rust", "python")' '("go", "rust", "python", "zig")' langtable

echo
echo "$ok ok, $bad failed${skipped:+, $skipped skipped}"
[[ $bad -eq 0 ]]
