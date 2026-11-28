#!/usr/bin/env bash
# monorepo-root-ci-selftest.sh -- the ROOT WORKFLOW of the monorepo-root module (.github/workflows/monorepo-ci.yml)
# and its discovery script (scripts/monorepo-ci-matrix.py). Hermetic, no network, no Docker, no GitHub: the workflow's
# own shell steps are extracted from the YAML and run against synthetic inputs, the discovery script against trees
# built with the real assembler, and every guarded thing has a mutant with a GREEN control (the same check on an
# unmutated copy placed the same way). Cases: actionlint (SKIP when absent; CI has it), static rules of the YAML
# (permissions, triggers, pinned uses, no ${{ }} in run:, aggregate shape), discovery on assembled trees and on
# broken inventories and checker-decided targets (catch-all, unreadable Makefile, optional targets), the aggregate script
# on synthetic results and its env wiring, the unit-path step, the per-language branch table, failing make/pnpm (no `|| true`),
# the extra Go gates, ts install flags, no continue-on-error / path filter, persist-credentials, fail-fast, and PARITY: each
# language's root leg against the unit's own single-repo workflow (parsed YAML), with a pinned exception list.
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
others = set(d["jobs"]) - {"required"}
if set(req.get("needs") or []) != others:
    bad.append("required needs %r, want every other job %r" % (sorted(req.get("needs") or []), sorted(others)))
renv = {}
rrun = ""
for s in req.get("steps", []):
    renv.update(s.get("env") or {})
    rrun += s.get("run", "")
for j in sorted(others):
    var = j.upper() + "_RESULT"
    if renv.get(var) != "${{ needs.%s.result }}" % j:
        bad.append("required: env %s is %r, want needs.%s.result" % (var, renv.get(var), j))
    if '"$%s" = success' % var not in rrun:
        bad.append("required: its script does not test \"$%s\" = success" % var)
for var, val in renv.items():
    if var not in {j.upper() + "_RESULT" for j in others}:
        bad.append("required: unexpected env %s: %r" % (var, val))
units = d["jobs"]["units"]
if units.get("needs") != "discover":
    bad.append("units does not need exactly discover")
if units.get("strategy", {}).get("matrix") != "${{ fromJSON(needs.discover.outputs.matrix) }}":
    bad.append("units matrix is not exactly the discovery output (a hard-coded matrix?)")
if units.get("strategy", {}).get("fail-fast") is not False:
    bad.append("units strategy lacks fail-fast: false (one red unit would cancel the other legs' evidence)")
disc = d["jobs"]["discover"]
if disc.get("outputs") != {"matrix": "${{ steps.matrix.outputs.matrix }}"}:
    bad.append("discover outputs are not exactly matrix <- steps.matrix.outputs.matrix: %r" % (disc.get("outputs"),))
if [s.get("run") for s in disc["steps"] if s.get("id") == "matrix"] != ['python3 -I -B scripts/monorepo-ci-matrix.py . "$GITHUB_OUTPUT"']:
    bad.append("discover step matrix does not run the discovery script on the repository root")
rsteps = [s.get("run") for s in d["jobs"].get("root", {}).get("steps", []) if "run" in s]
if rsteps != ["make settings-check"]:
    bad.append("job root does not run exactly `make settings-check`: %r" % (rsteps,))
def walk(x, path):
    if isinstance(x, dict):
        for k, v in x.items():
            if k == "continue-on-error":
                bad.append("continue-on-error at %s" % path)
            walk(v, path + "/" + str(k))
    elif isinstance(x, list):
        for i, v in enumerate(x):
            walk(v, "%s[%d]" % (path, i))
walk(d, "")
for ev in ("pull_request", "push"):
    if not isinstance(trig, dict) or ev not in trig:
        bad.append("trigger %s is missing" % ev)
    elif isinstance(trig[ev], dict) and ({"paths", "paths-ignore"} & set(trig[ev])):
        bad.append("trigger %s has a path filter (a filter is how a unit gets skipped)" % ev)
for j, job in d["jobs"].items():
    for s in job.get("steps", []):
        if str(s.get("uses", "")).startswith("actions/checkout@") and (s.get("with") or {}).get("persist-credentials") is not False:
            bad.append("job %s: checkout without persist-credentials: false" % j)
        if "pnpm install" in s.get("run", ""):
            for ln in s["run"].splitlines():
                if "pnpm install" in ln and not ("--frozen-lockfile" in ln.split() and "--ignore-scripts" in ln.split()):
                    bad.append("job %s: `%s` lacks --frozen-lockfile or --ignore-scripts" % (j, ln.strip()))
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
E
}
# agg <module> <discover> <root> <units>: the aggregate step's own script on synthetic results
agg() { local m="$1"
  step_run "$m" required "every job" >"$tmp/agg.sh" || return 99
  DISCOVER_RESULT="$2" ROOT_RESULT="$3" UNITS_RESULT="$4" bash "$tmp/agg.sh" >/dev/null 2>&1; }
# agg_ok <module>: success only for the all-success scenario, failure for every other result of any one job; 0 when exactly that
agg_ok() { local m="$1" r
  agg "$m" success success success || return 1
  for r in failure cancelled skipped ""; do
    agg "$m" "$r" success success && return 1
    agg "$m" success "$r" success && return 1
    agg "$m" success success "$r" && return 1
  done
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
  rm -rf "$f"; mkdir -p "$f"; printf '#!/bin/sh\necho "make $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/make"; printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/pnpm"; chmod +x "$f/make" "$f/pnpm"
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
# runfail <module>: with a make / pnpm that FAILS, the run step's script exits non-zero for every language (no `|| true`),
# and stops at the first failing target
runfail() { local m="$1" f="$tmp/fk"; step_run "$m" units "run the unit" >"$tmp/run.sh" || return 99
  rm -rf "$f"; mkdir -p "$f"; printf '#!/bin/sh\necho "make $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/make"; printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' >"$f/pnpm"; chmod +x "$f/make" "$f/pnpm"
  frun() { : >"$f/log"; PATH="$f:$PATH" FK_LOG="$f/log" FK_RC=1 UNIT_PATH="$1" LANGUAGE="$2" TARGETS="$3" EVENT_BEFORE="" PR_BASE_SHA="abc" bash "$tmp/run.sh" >/dev/null 2>&1; }
  local l
  for l in go rust python sql; do frun services/a "$l" "check-fast verify" && return 1; done
  frun packages/t ts "test" && return 1
  frun services/a go "verify" && return 1
  frun services/a go "check-fast verify" && return 1
  [[ "$(wc -l <"$f/log" | tr -d ' ')" == 1 ]] || return 1
  return 0; }
# extrago <module>: the extra Go steps (probe selftests, govulncheck) run what they say in the unit directory and fail when it fails
extrago() { local m="$1" f="$tmp/fkx" r="$tmp/fkx-root" k
  rm -rf "$f" "$r"; mkdir -p "$f" "$r/services/a"
  for k in make govulncheck; do printf '#!/bin/sh\necho "%s $* @$(basename "$PWD")" >>"$FK_LOG"\nexit "${FK_RC:-0}"\n' "$k" >"$f/$k"; chmod +x "$f/$k"; done
  step_run "$m" units "go probe selftests" >"$tmp/x1.sh" || return 99
  step_run "$m" units "go govulncheck" >"$tmp/x2.sh" || return 99
  xr() { : >"$f/log"; (cd "$r" && PATH="$f:$PATH" FK_LOG="$f/log" FK_RC="$2" UNIT_PATH=services/a bash "$1" >/dev/null 2>&1); }
  xr "$tmp/x1.sh" 0 || return 1; grep -qx "make -C services/a probe-selftests @$(basename "$r")" "$f/log" || return 1
  xr "$tmp/x1.sh" 1 && return 1
  xr "$tmp/x2.sh" 0 || return 1; grep -qx "govulncheck ./... @a" "$f/log" || return 1
  xr "$tmp/x2.sh" 1 && return 1
  return 0; }
# tsstep <module>: the ts toolchain step's pnpm install is frozen and runs no lifecycle script (the check is static(); this runs the step's
# script against a fake pnpm and npm and reads the arguments it was called with)
tsstep() { local m="$1" f="$tmp/fkt"; step_run "$m" units "ts toolchain" >"$tmp/t.sh" || return 99
  rm -rf "$f"; mkdir -p "$f/w"; printf '{"packageManager":"pnpm@10.34.3+sha512.ab"}' >"$f/w/package.json"
  printf '#!/bin/sh\necho "pnpm $*" >>"$FK_LOG"\n' >"$f/pnpm"; printf '#!/bin/sh\necho "npm $*" >>"$FK_LOG"\n' >"$f/npm"; chmod +x "$f/pnpm" "$f/npm"
  : >"$f/log"; (cd "$f/w" && PATH="$f:$PATH" FK_LOG="$f/log" bash "$tmp/t.sh" >/dev/null 2>&1) || return 1
  grep -qx "pnpm install --frozen-lockfile --ignore-scripts" "$f/log" || return 1
  grep -qx "npm install --global pnpm@10.34.3" "$f/log" || return 1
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
# parity <module> <pn>: what each language's single-repo CI workflow runs vs what the root leg for that language runs. <pn> is a
# prod-new tree (only its workflow files are read). PARSED, not grepped: both workflows as YAML. The unit side: every
# `make <target>`, every tool installed with `go install`/curl (and whether it is also invoked), every non-plumbing action.
# The root side: the run-step arm of the language, the steps `if: matrix.language == '<l>'`, and the service targets the
# discovery script emits. EXC is the pinned list of what the root leg deliberately does not run: an exception that the unit
# workflow no longer runs, or that the root leg now runs, is stale and RED. A workflow in those directories that is neither
# compared nor pinned as not compared is RED too.
parity() { "$py" -I -B - "$1" "$2" <<'PYEOF'
import importlib.util, os, re, sys, yaml
m, pn = sys.argv[1:3]
sys.path.insert(0, m + "/scripts"); sys.dont_write_bytecode = True
import monorepo_check as mc
spec = importlib.util.spec_from_file_location("mcm", m + "/scripts/monorepo-ci-matrix.py")
mcm = importlib.util.module_from_spec(spec); spec.loader.exec_module(mcm)
root = yaml.safe_load(open(m + "/.github/workflows/monorepo-ci.yml"))
UNIT = {"go": ["template/.github/workflows/ci.yaml"],
        "python": ["modules/service-python/template/.github/workflows/python-unit.yml"],
        "rust": []}
DIRS = {"template/.github/workflows": "go", "modules/service-python/template/.github/workflows": "python",
        "modules/service-rust/.github/workflows": "rust"}
NOT_COMPARED = {"template/.github/workflows/pr.yaml": "the Go single-repo PULL REQUEST workflow: runs far more than the root leg (e2e, kill-durability, gosec, test-advisory, changed-line coverage, verify-standard); NOT compared yet, an open decision",
                "template/.github/workflows/nightly.yaml": "schedule-only (fuzz, chaos, soak, mutation, load, sim): the root workflow has no schedule"}
EXC = {"go": {"gitleaks": "repo-wide secret scan, not a unit gate; the root workflow has no secret-scan job yet (open)",
              "syft": "SBOM of a built image: needs the docker-build job, which the root leg does not have",
              "docker/build-push-action": "image build: a unit's Dockerfile is not a root-leg concern yet"},
       "python": {"make audit": "the nightly (schedule) job of python-unit.yml only; the audit is part of `make verify`, which the leg runs; the root workflow has no schedule"},
       "rust": {}}
PLUMBING = ("actions/checkout", "actions/setup-go", "actions/upload-artifact", "actions/cache")
bad = []
def runs(wf):
    return [s["run"] for j in wf["jobs"].values() for s in j.get("steps", []) if "run" in s]
def nocomment(t):
    return "\n".join(l for l in t.splitlines() if not l.lstrip().startswith("#"))
def targets_in(t):
    return set(re.findall(r"\bmake\b(?:\s+(?:-C\s+\S+|-\w+|[A-Z_]+=\S+))*\s+([a-z][\w-]*)", nocomment(t)))
def installs(t):
    out = {}
    for mod, ver in re.findall(r"\bgo install\s+(\S+)@(\S+)", nocomment(t)):
        segs = mod.split("/")
        while len(segs) > 1 and re.fullmatch(r"v\d+", segs[-1]):
            segs.pop()
        out[segs[-1]] = (mod, ver)
    for name in re.findall(r"raw\.githubusercontent\.com/[^/\s]+/([^/\s]+)/", nocomment(t)):
        out.setdefault(name, ("curl", ""))
    return out
def invoked(t, name):
    t = "\n".join(l for l in nocomment(t).splitlines() if "go install" not in l and "githubusercontent" not in l)
    return re.search(r'(?:^|[/"\s])%s"?\s+\S' % re.escape(name), t, re.M) is not None
def uses_of(wf):
    return {s["uses"].split("@")[0] for j in wf["jobs"].values() for s in j.get("steps", []) if "uses" in s} - set(PLUMBING)
for d, lang in DIRS.items():
    full = os.path.join(pn, d)
    if os.path.isdir(full):
        for f in sorted(os.listdir(full)):
            rel = d + "/" + f
            if rel not in UNIT[lang] and rel not in NOT_COMPARED:
                bad.append("%s: a workflow neither compared nor pinned as not compared (language %s)" % (rel, lang))
steps = root["jobs"]["units"]["steps"]
runstep = next(s["run"] for s in steps if "run the unit" in s.get("name", ""))
def leg(lang):
    arm = re.search(r"(?ms)^\s*(?:[a-z]+\|)*%s(?:\|[a-z]+)*\)(.*?);;" % lang, runstep)
    text = (arm.group(1) if arm else "") + "\n" + "\n".join(s.get("run", "") for s in steps if s.get("if") == "matrix.language == '%s'" % lang)
    return text, targets_in(text) | {t for t in mcm.ORDER if t in mc.MANDATORY["service"]}
for lang in ("go", "rust", "python"):
    text, rtargets = leg(lang)
    utext, uwf = "", []
    for rel in UNIT[lang]:
        w = yaml.safe_load(open(os.path.join(pn, rel)))
        uwf.append(w)
        utext += "\n".join(runs(w)) + "\n"
    uinst, rinst = installs(utext), installs(text)
    things = {"make " + t for t in targets_in(utext)} | set(uinst)
    for w in uwf:
        things |= uses_of(w)
    def covered(key):
        if key.startswith("make "):
            return key[5:] in rtargets
        if key in uinst:
            return key in rinst and (invoked(text, key) or not invoked(utext, key))
        return False
    for key in sorted(things - set(EXC[lang])):
        if not covered(key):
            bad.append("%s: the unit's own workflow runs `%s`; the root leg for %s does not" % (lang, key, lang))
    for key in sorted(EXC[lang]):
        if key not in things:
            bad.append("%s: stale exception %s: the unit's workflow no longer runs it" % (lang, key))
        elif covered(key):
            bad.append("%s: stale exception %s: the root leg runs it now" % (lang, key))
    for n, (mod, ver) in rinst.items():
        if n in uinst and uinst[n] != (mod, ver):
            bad.append("%s: root installs %s@%s, the unit's workflow installs %s@%s" % (lang, mod, ver, uinst[n][0], uinst[n][1]))
readme = open(m + "/README.md").read()
for lang, exc in EXC.items():
    for key in exc:
        if "`%s`" % key not in readme.split("Pinned exceptions", 1)[-1].split("The Go template's `pr.yaml`", 1)[0]:
            bad.append("%s: exception %s is not explained in the README's pinned-exceptions list" % (lang, key))
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PYEOF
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
is "aggregate: all success passes; a failed, cancelled, skipped or missing result of discover, root or units fails" 0 agg_ok "$R"
is "unit-path step: a unit directory passes; .., an absolute path, a missing directory, a space all fail" 0 pathstep "$R"
is "run step: per-language branches, go verify base, empty targets, unknown language fails" 0 runstep "$R"
is "language table: every schema language has a branch and a toolchain step" 0 langtable "$R"
is "run step with a FAILING make / pnpm: every language's script exits non-zero and stops at the first failing target" 0 runfail "$R"
is "go extra steps: probe-selftests and govulncheck run in the unit directory and fail when the tool fails" 0 extrago "$R"
is "ts toolchain step: pnpm install is --frozen-lockfile --ignore-scripts, pnpm pinned from packageManager" 0 tsstep "$R"
# the unit workflows as the repository has them, and as scratch trees the mutants edit
pn_real() { local d="$tmp/pn-$1"; rm -rf "$d"; mkdir -p "$d/template/.github/workflows" "$d/modules/service-python/template/.github/workflows" "$d/modules/service-rust"
  cp "$here/prod-new/template/.github/workflows/"*.y*ml "$d/template/.github/workflows/"
  cp "$here/prod-new/modules/service-python/template/.github/workflows/"*.y*ml "$d/modules/service-python/template/.github/workflows/"
  echo "$d"; }
PN="$(pn_real base)"
is "parity: each language's root leg runs what its own single-repo workflow runs (go, python; rust has none), exceptions pinned" 0 parity "$R" "$PN"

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
  [[ "$(wc -l <"$tmp/gho" | tr -d ' ')" == 1 ]] && grep -q '^matrix={"include":\[' "$tmp/gho" && pass "discovery: the GITHUB_OUTPUT file gets exactly one line, matrix=" || fail "GITHUB_OUTPUT lines" "$(head -c 200 "$tmp/gho")"; fi

# ---- 3b. the checker's own decision for every kind (fixtures with real Makefiles / package.json scripts)
uline() { echo "{ id: \"$1\", kind: \"$2\", language: \"$3\", path: \"$4\" }"; }
# mkunit <root> <dir> <makefile text>: a unit directory with a Makefile
mkunit() { mkdir -p "$1/$2"; printf '%s\n' "$3" >"$1/$2/Makefile"; }
# fx_svc_missing: a service whose Makefile has check-fast but no verify
fx_svc_missing() { local r; r="$(mkinv svcmiss "$(svc nov services/nov)")"; mkunit "$r" services/nov $'.PHONY: check-fast\ncheck-fast:\n\t@echo ok'; echo "$r"; }
# fx_db_catchall: a database unit whose Makefile answers for every name
fx_db_catchall() { local r; r="$(mkinv dbcatch "$(uline db database sql db)")"; mkunit "$r" db $'%:\n\t@echo ok'; echo "$r"; }
fx_db_broken() { local r; r="$(mkinv dbbroken "$(uline db database sql db)")"; mkunit "$r" db $'check-fast:\n\t@echo ok\n$(error boom)'; echo "$r"; }
fx_optional() { local r; r="$(mkinv optional "$(uline db database sql db)" "$(uline lib package ts packages/lib)" "$(svc api services/api)")"
  mkunit "$r" db $'.PHONY: check-fast\ncheck-fast:\n\t@echo ok'
  mkdir -p "$r/packages/lib"; printf '{"name":"lib","scripts":{"test":"x","verify":"y"}}\n' >"$r/packages/lib/package.json"
  mkunit "$r" services/api $'.PHONY: check-fast verify test\ncheck-fast verify test:\n\t@echo ok'; echo "$r"; }
# d_optional <module>: optional targets are detected (db: check-fast only; package: verify and test; service: mandatory only, test is NOT run)
d_optional() { local r; r="$(fx_optional)"; local out; out="$(disc "$1" "$r" 2>/dev/null)" || return 1
  "$py" -I -B -c 'import json,sys
inc = {u["id"]: u["targets"] for u in json.loads(sys.argv[1])["include"]}
sys.exit(0 if inc == {"db": "check-fast", "lib": "verify test", "api": "check-fast verify"} else 1)' "$out"; }
# d_refuses <module> <fixture-fn> <pattern>: discovery exits 1 with nothing on stdout and a message matching the pattern
d_refuses() { local r out rc; r="$($2)"; out="$("$py" -I -B "$1/$DISC" "$r" 2>"$tmp/err")"; rc=$?
  [[ $rc -eq 1 && -z "$out" ]] && grep -Eq -- "$3" "$tmp/err"; }
d_svc_missing() { d_refuses "$1" fx_svc_missing 'unit nov: path services/nov: mandatory target verify is missing'; }
d_db_catchall() { d_refuses "$1" fx_db_catchall 'unit db: path db: target check-fast cannot be decided \(Makefile answers for any target name'; }
d_db_broken() { d_refuses "$1" fx_db_broken 'unit db: path db: target check-fast cannot be decided \(make could not be asked'; }
d_skip_visible() { local r out; r="$(fx_optional)"; out="$(disc "$1" "$r" 2>&1 >/dev/null)"; grep -q 'notice: unit db: no target verify, skipped' <<<"$out"; }
is "discovery: optional targets are detected per kind (db check-fast; package verify+test; service mandatory only)" 0 d_optional "$R"
is "discovery refuses: a service without its mandatory target verify (message names unit and target)" 0 d_svc_missing "$R"
is "discovery refuses: a database whose Makefile is a catch-all (message names the unit)" 0 d_db_catchall "$R"
is "discovery refuses: a database whose Makefile make cannot read (message names the unit)" 0 d_db_broken "$R"
is "discovery: a missing OPTIONAL target is a visible skip (notice on stderr), not a failure" 0 d_skip_visible "$R"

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
# ctl <check> <module-copy> [args]: the control. The same check on the unmutated copy must be GREEN; it is asked once per distinct
# (check, args) and remembered (the unmutated module is the same for every mutant of that check), which keeps the suite cheap
ctl_seen=" "
ctl() { local k="$1|${*:3}|"; case "$ctl_seen" in *" $k "*) return 0;; esac
  "$@" >/dev/null 2>&1 || return 1; ctl_seen+="$k "; return 0; }
# mut <name> <file-in-module> <old> <new> <check-fn> [args...]: the check must pass before the edit and fail after
mut() { local name="$1" f="$2" old="$3" new="$4" chk="$5"; shift 5; mi=$((mi + 1)); local m="$tmp/mut$mi"
  cpmod "mut$mi"
  if ! ctl "$chk" "$m" "$@"; then fail "control for mutant: $name" "the unmutated copy fails the check"; return; fi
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
d_nodir() { local r out; r="$(mkinv nodir2 "$(svc ghost "services/ghost")")"; out="$(disc "$1" "$r" 2>&1 >/dev/null)" && return 1; grep -q 'directory is missing' <<<"$out"; }
d_link() { local r="$tmp/inv-link" out; out="$(disc "$1" "$r" 2>&1 >/dev/null)" && return 1; grep -q 'is a symlink' <<<"$out"; }
d_empty() { ! disc "$1" "$zero" >/dev/null 2>&1; }

mut "aggregate without if: always()" "$WF" "    if: always()
" "" static
mut "aggregate that counts only failures (a skipped or cancelled leg passes)" "$WF" '[ "$UNITS_RESULT" = success ]' '[ "$UNITS_RESULT" != failure ]' agg_ok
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
# mutn <pattern> ...: like mut, and the RED output must also match the pattern (the finding names the thing)
mutn() { local pat="$1"; shift; mi=$((mi + 1)); local m="$tmp/mut$mi" name="$1" f="$2" old="$3" new="$4" chk="$5"; shift 5
  cpmod "mut$mi"
  if ! ctl "$chk" "$m" "$@"; then fail "control for mutant: $name" "the unmutated copy fails the check"; return; fi
  if ! "$py" -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if old not in s else open(p, "w").write(s.replace(old, new, 1))' "$m/$f" "$old" "$new"; then fail "mutant: $name" "the edit changed nothing"; return; fi
  local out; out="$("$chk" "$m" "$@" 2>&1)"; local rc=$?
  if [[ $rc -eq 0 ]]; then fail "mutant: $name" "still GREEN after the edit"; elif ! grep -Eq -- "$pat" <<<"$out"; then fail "mutant: $name" "RED but the output lacks /$pat/: $(head -c 200 <<<"$out")"; else pass "mutant: $name -> RED naming it (control GREEN)"; fi; }
# parity checks over a scratch prod-new tree edited in place: pmut <name> <pattern> <file-in-pn> <old> <new>
pmut() { local name="$1" pat="$2" f="$3" old="$4" new="$5"; mi=$((mi + 1)); local d; d="$(pn_real "m$mi")"
  ctl parity "$R" "$PN" || { fail "control for mutant: $name" "the unmutated tree fails parity"; return; }
  if ! "$py" -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if old not in s else open(p, "w").write(s.replace(old, new, 1))' "$d/$f" "$old" "$new"; then fail "mutant: $name" "the edit changed nothing"; return; fi
  local out; out="$(parity "$R" "$d" 2>&1)"; local rc=$?
  if [[ $rc -eq 0 ]]; then fail "mutant: $name" "still GREEN after the edit"; elif ! grep -Eq -- "$pat" <<<"$out"; then fail "mutant: $name" "RED but lacks /$pat/: $(head -c 200 <<<"$out")"; else pass "mutant: $name -> RED naming it (control GREEN)"; fi; }
GOWF="template/.github/workflows/ci.yaml"; PYWF="modules/service-python/template/.github/workflows/python-unit.yml"

# --- parity (the blocker)
mutn "go: .*probe-selftests" "go leg without probe-selftests" "$WF" 'run: make -C "$UNIT_PATH" probe-selftests' 'run: "true"' parity "$PN"
mutn "go: .*govulncheck" "go leg that installs govulncheck but never runs it" "$WF" '          govulncheck ./...' '          true' parity "$PN"
mutn "go: .*govulncheck" "go leg without govulncheck at all" "$WF" '          bash scripts/retry.sh go install golang.org/x/vuln/cmd/govulncheck@v1.7.0
' '' parity "$PN"
mutn "installs golang.org/x/vuln/cmd/govulncheck@v1.6.0, the unit's workflow installs golang.org/x/vuln/cmd/govulncheck@v1.7.0" "go leg pins govulncheck at another version than ci.yaml" "$WF" 'govulncheck@v1.7.0' 'govulncheck@v1.6.0' parity "$PN"
mutn "go: .*golangci-lint" "go leg without golangci-lint" "$WF" '          bash scripts/retry.sh go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.12.2
' '' parity "$PN"
mutn "go: stale exception gitleaks: the root leg runs it now" "go leg that now runs gitleaks while it is still pinned as an exception" "$WF" '          govulncheck ./...' '          govulncheck ./...
          bash scripts/retry.sh go install github.com/zricethezav/gitleaks/v8@v8.21.2
          gitleaks detect --source . --no-banner' parity "$PN"
pmut "a new make step in the Go template's ci.yaml" "go: .*make foo" "$GOWF" "        run: make probe-selftests" "        run: make probe-selftests
      - run: make foo"
pmut "a new gate tool in the Go template's ci.yaml (go install + run)" "go: .*gosec" "$GOWF" "      - run: govulncheck ./..." "      - run: govulncheck ./...
      - run: bash scripts/retry.sh go install github.com/securego/gosec/v2/cmd/gosec@v2.29.0
      - run: gosec ./..."
pmut "the Go template's ci.yaml stops running gitleaks (a stale exception)" "go: stale exception gitleaks: the unit's workflow no longer runs it" "$GOWF" '          bash scripts/retry.sh go install github.com/zricethezav/gitleaks/v8@v8.21.2
          "$(go env GOPATH)/bin/gitleaks" detect --source . --no-banner --redact --exit-code 1' '          echo skip'
pmut "a new make step in python-unit.yml" "python: .*make foo" "$PYWF" "        run: make check-fast" "        run: make check-fast
      - run: make foo"
pmut "python-unit.yml stops running its nightly audit (a stale exception)" "python: stale exception make audit" "$PYWF" "- if: steps.guard.outputs.unit == 'true'
        run: make audit" "- if: steps.guard.outputs.unit == 'true'
        run: make verify"
mutn "gitleaks is not explained in the README" "go: exception gitleaks is not explained" "README.md" 'Go `gitleaks`: a repo-wide' 'Go gitleaks: a repo-wide' parity "$PN"
# rust has no single-repo workflow: one appearing must be added to the derived table, not ignored
rust_wf() { local d out; d="$(pn_real rust)"; parity "$R" "$d" >/dev/null 2>&1 || return 1; mkdir -p "$d/modules/service-rust/.github/workflows"; printf 'name: x\non: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make cargo-deny\n' >"$d/modules/service-rust/.github/workflows/rust-unit.yml"; out="$(parity "$R" "$d" 2>&1)" && return 1; grep -q 'rust-unit.yml: a workflow neither compared' <<<"$out"; }
is "mutant: a Rust single-repo workflow appears -> RED (not silently ignored); control above is GREEN" 0 rust_wf
new_wf() { local d out; d="$(pn_real newwf)"; parity "$R" "$d" >/dev/null 2>&1 || return 1; cp "$d/template/.github/workflows/ci.yaml" "$d/template/.github/workflows/ci2.yaml"; out="$(parity "$R" "$d" 2>&1)" && return 1; grep -q 'ci2.yaml: a workflow neither compared' <<<"$out"; }
is "mutant: an unpinned new workflow in the Go template directory -> RED (control above is GREEN)" 0 new_wf

# --- warnings and missing tests
mut "required without root in needs" "$WF" "needs: [discover, root, units]" "needs: [discover, units]" static
mut "required does not test the root result" "$WF" '          [ "$ROOT_RESULT" = success ] || { echo "::error::root: $ROOT_RESULT"; fail=1; }
' "" static
mut "required does not test the root result (behaviour: a failed root passes)" "$WF" '          [ "$ROOT_RESULT" = success ] || { echo "::error::root: $ROOT_RESULT"; fail=1; }
' "" agg_ok
mut "required env wiring crossed (UNITS_RESULT reads discover)" "$WF" 'UNITS_RESULT: ${{ needs.units.result }}' 'UNITS_RESULT: ${{ needs.discover.result }}' static
mut "continue-on-error on units" "$WF" "    timeout-minutes: 60
" "    timeout-minutes: 60
    continue-on-error: true
" static
mut "continue-on-error on one step" "$WF" "      - name: root settings check
" "      - continue-on-error: true
        name: root settings check
" static
mut "hard-coded matrix in units" "$WF" 'matrix: ${{ fromJSON(needs.discover.outputs.matrix) }}' 'matrix: {"include":[{"id":"a","path":"services/a","kind":"service","language":"go","targets":"check-fast"}]}' static
mut "units fail-fast on" "$WF" "      fail-fast: false" "      fail-fast: true" static
mut "a paths filter on pull_request" "$WF" "on:
  pull_request:
" "on:
  pull_request:
    paths: [\"services/**\"]
" static
mut "a paths-ignore filter on push" "$WF" "    branches: [main]
" "    branches: [main]
    paths-ignore: [\"docs/**\"]
" static
mut "persist-credentials removed from the discover checkout" "$WF" "          persist-credentials: false
      - name: units from repo.yaml" "          fetch-depth: 1
      - name: units from repo.yaml" static
mut "persist-credentials removed from the root job checkout" "$WF" "          persist-credentials: false
      - name: root settings check" "          fetch-depth: 1
      - name: root settings check" static
mut "root job runs the wrong target" "$WF" "run: make settings-check" "run: make check-fast" static
mut "pnpm install without --ignore-scripts" "$WF" "pnpm install --frozen-lockfile --ignore-scripts" "pnpm install --frozen-lockfile" static
mut "pnpm install without --ignore-scripts (behaviour: the fake pnpm sees the arguments)" "$WF" "pnpm install --frozen-lockfile --ignore-scripts" "pnpm install --frozen-lockfile" tsstep
mut "run step: || true on the leg's make (a failing make passes)" "$WF" 'rust|python|sql) make -C "$UNIT_PATH" "$t";;' 'rust|python|sql) make -C "$UNIT_PATH" "$t" || true;;' runfail
mut "run step: || true on the go verify make" "$WF" 'make -C "$UNIT_PATH" verify "CHANGED_LINE_COVERAGE_BASE=$base"' 'make -C "$UNIT_PATH" verify "CHANGED_LINE_COVERAGE_BASE=$base" || true' runfail
mut "run step: || true on the ts pnpm run" "$WF" 'ts) pnpm --dir "$UNIT_PATH" run "$t";;' 'ts) pnpm --dir "$UNIT_PATH" run "$t" || true;;' runfail
mut "probe-selftests step: || true" "$WF" 'run: make -C "$UNIT_PATH" probe-selftests' 'run: make -C "$UNIT_PATH" probe-selftests || true' extrago
mut "govulncheck step: || true" "$WF" '          govulncheck ./...' '          govulncheck ./... || true' extrago
# discovery
mut "discovery: a service's mandatory target is not asked of the checker" "$DISC" "        elif t in mandatory:" "        elif False:" d_svc_missing
mut "discovery: a catch-all Makefile is a skip, not a failure" "$DISC" 'elif st in ("catch-all", "error"):' 'elif st in ("error",):' d_db_catchall
mut "discovery: an unreadable Makefile is a skip, not a failure" "$DISC" 'elif st in ("catch-all", "error"):' 'elif st in ("catch-all",):' d_db_broken
mut "discovery: optional targets are not detected (only the mandatory ones)" "$DISC" 'else list(ORDER)' 'else [t for t in ORDER if t in mandatory]' d_optional
mut "discovery: a missing optional target is silent" "$DISC" '            print("notice: unit %s: no target %s, skipped" % (u["id"], t), file=sys.stderr)' '            pass' d_skip_visible
mut "a language added to the schema without a branch" "scripts/monorepo_check.py" '("go", "rust", "python")' '("go", "rust", "python", "zig")' langtable

echo
echo "$ok ok, $bad failed${skipped:+, $skipped skipped}"
[[ $bad -eq 0 ]]
