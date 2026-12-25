#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-04-01; pinning: true
# service-python-gates-selftest.sh -- the gates and CI of prod-new/modules/service-python as a
# unit of a generated repository. Assembles the module (single layout, and monorepo for the
# placement) into a scratch dir and:
#   always (no Python env needed): the workflow lands where GitHub runs it (single: the root's
#     .github/workflows/; monorepo: the root's, once, not under the unit) and passes a static
#     policy (SHA allowlist, persist-credentials, job permissions, one working-directory per job,
#     unit-scoped concurrency, hash-pinned uv, no caller text in run:, triggers, timeouts) and goes
#     RED under one mutation per rule; the Makefiles swallow no failure and print `<t>: ok` last;
#     the uv requirement is hash-pinned; gates/audit.py fails closed (fake `uv` on PATH);
#     the toolchain pin (gates/image.lock, gates/in-python.sh, README: digest-pinned, one digest, minor = .python-version) passes a
#     rule and goes RED under one mutation per clause (the wrapper is run in validation mode);
#     the alert rules (observability/alerts, image.lock, RUNBOOK.md, README) pass a consistency rule and go RED
#     under one mutation per clause (the promtool cases themselves run in the module-rules job);
#   when `uv` can build the LOCKED environment (offline from its cache, else online under a 60 s
#     bound): `make check-fast` is green, each gate goes RED under its mutation (cross-zone import,
#     type error, unformatted file, lock drift), a dependency added to pyproject never rewrites
#     uv.lock, a test outside every lane is RED under `make test-lanes-cover`, and
#     `make -f <Makefile>` works from another directory.
# Budget: the default run is a few seconds of CPU (about 15 s wall, mostly `make check-fast`).
# Needs PyYAML (python3's, else `uv run --with pyyaml` from the cache); with neither it FAILS.
# Output: `ok`/`FAIL`/`skip` lines, final line `<N> ok, <M> failed, <K> skipped`.
# Exit: 0 all ok - 1 a case failed - 2 setup failed.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mods="$here/prod-new/modules"
T="$(mktemp -d "${TMPDIR:-/tmp}/svc-py-gates.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT

ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); echo "skip $1 -- $2"; }
check() { # <label> <rc> [detail]
  if [[ "$2" == 0 ]]; then pass "$1"; else fail "$1" "${3:-}"; fi
}

assemble() { # <modules dir> <layout> <dest>
  python3 -I -B "$here/scripts/assemble.py" --dest "$3" --layout "$2" --module service-python \
    --modules-dir "$1" --slot SERVICE=ledger-svc --slot PACKAGE=ledger_svc --slot OWNER=acme \
    >"$T/assemble.log" 2>&1
}

A="$T/a"
assemble "$mods" single "$A" || { echo "setup: assemble failed"; tail -n 5 "$T/assemble.log"; exit 2; }
WF="$A/.github/workflows/python-unit.yml"

# ---------------------------------------------------------------- where the workflow lands
# layout_check <dest> <layout>: prints the first problem and returns 1, else returns 0.
layout_check() {
  local d="$1" unit="$1" n
  [[ "$2" == monorepo ]] && unit="$1/services/ledger-svc"
  [[ -f "$d/.github/workflows/python-unit.yml" ]] \
    || { echo "no .github/workflows/python-unit.yml at the repository root"; return 1; }
  [[ -f "$unit/Makefile" && -f "$unit/ci/uv-requirements.txt" ]] \
    || { echo "the unit (Makefile, ci/uv-requirements.txt) is not at $unit"; return 1; }
  n="$(find "$d" -name 'python-unit*.yml' | wc -l | tr -d ' ')"
  [[ "$n" == 1 ]] || { echo "$n workflow copies under the repository, want exactly 1"; return 1; }
  grep -q '^  workflow_call:' "$d/.github/workflows/python-unit.yml" \
    || { echo "the workflow is not callable (no workflow_call)"; return 1; }
  return 0
}
out="$(layout_check "$A" single)"; check "single layout: the workflow is at .github/workflows/ of the root, once, with the unit beside it" $? "$out"
M="$T/mono"
if assemble "$mods" monorepo "$M"; then out="$(layout_check "$M" monorepo)"; r=$?; else out="assemble failed"; r=1; fi
check "monorepo layout: ONE workflow at the root's .github/workflows/ (callable with a local uses:), none under the unit" "$r" "$out"
# The workflow's own placement key (`.github/workflows/python-unit.yml` -> root) is the only thing
# that puts it at the repository root; `.github/**` -> unit still owns anything else under the unit's
# `.github/` (the template has no other file there today). Each variant is run on a scratch copy of the
# module with the same assembler call as the control (variant "none": nothing changed -> must be GREEN).
mutate_module() { # <variant> <dest modules dir>
  mkdir -p "$2"; cp -R "$mods/service-python" "$2/service-python"
  python3 -I -B - "$2/service-python/module.json" "$1" <<'PYEOF'
import json
import sys

path, variant = sys.argv[1:3]
doc = json.load(open(path, encoding="utf-8"))
pl = doc["placement"]
key = ".github/workflows/python-unit.yml"
if variant == "unit":
    pl[key] = "unit"
elif variant == "removed":
    del pl[key]
elif variant == "both-removed":
    del pl[key]
    del pl[".github/**"]
elif variant != "none":
    raise SystemExit("unknown variant " + variant)
json.dump(doc, open(path, "w", encoding="utf-8"), indent=2)
PYEOF
}
mutant_layout() { # <variant> <layout>: returns 0 when the layout check is RED (or the assembly refuses)
  local v="$1" l="$2" r
  mutate_module "$v" "$T/mm-$v-$l"
  if assemble "$T/mm-$v-$l" "$l" "$T/mm-out-$v-$l"; then out="$(layout_check "$T/mm-out-$v-$l" "$l")"; r=$?; else r=1; fi
  [[ $r != 0 ]]
}
# controls first: the same scenario, nothing mutated, must be GREEN
for l in monorepo single; do
  if mutant_layout none "$l"; then r=1; else r=0; fi; check "control: unmutated placement copy ($l) passes the layout check" "$r"
done
# old: `.github/**` -> unit (monorepo) | new: the workflow's own key -> unit
if mutant_layout unit monorepo; then r=0; else r=1; fi; check "placement rule for the workflow -> unit (monorepo) -> RED" "$r"
[[ $r == 0 ]] && echo "MUTATION-RED: placement-workflow-to-unit-monorepo"
# old: `.github/**` removed (monorepo) | new: the workflow's own key removed (falls through to .github/** -> unit)
if mutant_layout removed monorepo; then r=0; else r=1; fi; check "placement rule for the workflow removed, falls to .github/** -> unit (monorepo) -> RED" "$r"
[[ $r == 0 ]] && echo "MUTATION-RED: placement-workflow-removed-monorepo"
# old: `.github/**` removed (single) | new: both keys removed (the file is unplaced, the assembly refuses)
if mutant_layout both-removed single; then r=0; else r=1; fi; check "placement rules for .github/** and the workflow removed (single) -> RED" "$r"
[[ $r == 0 ]] && echo "MUTATION-RED: placement-both-removed-single"

# a. monorepo, one unit: no unit copy of the workflow anywhere under services/
n="$(find "$M/services" -name 'python-unit*' 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$n" == 0 ]]; then r=0; else r=1; fi; check "monorepo, one unit: no python-unit*.yml under services/" "$r" "$n found"
mutate_module unit "$T/mm-a"; assemble "$T/mm-a" monorepo "$T/mm-a-out" >/dev/null 2>&1
n="$(find "$T/mm-a-out/services" -name 'python-unit*' 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$n" != 0 ]]; then r=0; else r=1; fi; check "monorepo, one unit: workflow key -> unit puts a copy under services/ -> RED" "$r"
[[ $r == 0 ]] && echo "MUTATION-RED: workflow-key-to-unit-copies-under-services"

# b. monorepo, two units with different ids: one shared root workflow, each unit's Makefile in its own dir
assemble_two() { # <modules dir> <dest>
  python3 -I -B "$here/scripts/assemble.py" --dest "$2" --layout monorepo --modules-dir "$1" \
    --unit service-python:ledger-svc,PACKAGE=ledger_svc --unit service-python:billing-svc,PACKAGE=billing_svc \
    --slot OWNER=acme >"$T/assemble-two.log" 2>&1
}
two_check() { # <dest>
  [[ "$(find "$1" -name 'python-unit*.yml' | wc -l | tr -d ' ')" == 1 && -f "$1/.github/workflows/python-unit.yml" \
    && -f "$1/services/ledger-svc/Makefile" && -f "$1/services/billing-svc/Makefile" ]]
}
if assemble_two "$mods" "$T/two" && two_check "$T/two"; then r=0; else r=1; fi
check "monorepo, two units: assembler exit 0, ONE workflow at the root, each unit's Makefile under its own services/<id>/" "$r" "$(tail -n 1 "$T/assemble-two.log")"
mkdir -p "$T/mm-b"; cp -R "$mods/service-python" "$T/mm-b/service-python"
python3 -I -B - "$T/mm-b/service-python/template/.github/workflows/python-unit.yml" <<'PYEOF'
import sys

path = sys.argv[1]
text = open(path, encoding="utf-8").read()
text = "# working-directory: services/<SERVICE>\n" + text
open(path, "w", encoding="utf-8").write(text)
PYEOF
if ! assemble_two "$T/mm-b" "$T/two-b" && grep -q 'differs between' "$T/assemble-two.log"; then r=0; else r=1; fi
check "monorepo, two units: a slot token back in the workflow -> the assembler refuses ('differs between') -> RED" "$r"

# c. the workflow holds no slot token: the assembler's placeholder is <NAME> for each declared slot
slots="$(python3 -I -B -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["slots"]))' "$mods/service-python/module.json")"
tok=0
for sl in $slots; do grep -q "<$sl>" "$mods/service-python/template/.github/workflows/python-unit.yml" && tok=1; done
check "the workflow file contains no slot token (<$(echo $slots | tr ' ' '|')>)" "$tok"

# ---------------------------------------------------------------- targets exist, reachable
TARGETS="check-fast verify lint fmt typecheck test test-unit test-contract test-architecture architecture test-lanes-cover lock-check audit"
for t in $TARGETS; do
  out="$(cd "$A" && make -n "$t" 2>&1)"; rc=$?
  if [[ $rc == 0 && -n "$out" && "$out" != *"No rule to make target"* ]]; then r=0; else r=1; fi; check "make -n $t resolves to a recipe from the assembled Makefile" "$r" "rc=$rc"
done
first="$(cd "$A" && make -n 2>&1 | head -n 1)"
if [[ "$first" == 'cd "./" && uv sync --locked' ]]; then r=0; else r=1; fi; check "the default goal is check-fast" "$r" "first line: $first"
for t in $TARGETS; do
  out="$(cd "$A" && make -n "$t" 2>&1)"
  if [[ "$t" == fmt || "$t" == audit || "$out" == *"$t: ok"* ]]; then r=0; else r=1; fi; check "target $t prints its one summary line" "$r"
done
out="$(cd / && make -f "$A/Makefile" -n check-fast 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"cd \"$A/\" && uv sync --locked"* ]]; then r=0; else r=1; fi
check "make -f <assembled>/Makefile -n check-fast works from /" "$r" "rc=$rc $(head -n 2 <<<"$out" | tr '\n' '|')"

# ---------------------------------------------------------------- a python with PyYAML
PYY=()
if python3 -I -B -c 'import yaml' >/dev/null 2>&1; then
  PYY=(python3 -I -B)
elif command -v uv >/dev/null 2>&1 \
  && uv run --offline --no-project --with pyyaml python -c 'import yaml' >/dev/null 2>&1; then
  PYY=(uv run --offline --no-project --with pyyaml python -I -B)
elif command -v uv >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 \
  && timeout 60 uv run --no-project --with pyyaml python -c 'import yaml' >/dev/null 2>&1; then
  PYY=(uv run --no-project --with pyyaml python -I -B)  # online, after the offline try failed
fi
if [[ ${#PYY[@]} == 0 ]]; then
  fail "PyYAML is available" "install PyYAML for python3, or have uv and network for `uv run --with pyyaml`"
  echo "$ok ok, $bad failed, $skipped skipped"; exit 1
fi

# ---------------------------------------------------------------- workflow policy checker
cat >"$T/cilint.py" <<'PYEOF'
import os
import re
import sys

import yaml

# action -> the exact commit SHA(s) this template pins (a silent bump or a typo is RED).
ALLOWED = {
    "actions/checkout": {"11bd71901bbe5b1630ceea73d27597364c9af683"},
    "actions/cache": {"0400d5f644dc74513175e3cd8d07132dd4860809"},
}
SELF = ".github/workflows/python-unit.yml"
WORKDIR = "${{ inputs.working-directory || '.' }}"
GUARD_IF = "steps.guard.outputs.unit == 'true'"
pin = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}$")
inject = re.compile(r"\$\{\{\s*(github\.event\.|github\.head_ref|inputs\.)")


def read_only(perm):
    return perm == "read-all" or (
        isinstance(perm, dict) and all(v in ("read", "none") for v in perm.values())
    )


def findings(path, root):
    text = open(path, encoding="utf-8").read()
    doc = yaml.safe_load(text)
    bad = []
    on = doc.get("on", doc.get(True)) or {}
    if "pull_request_target" in on:
        bad.append("PRT: pull_request_target is forbidden")
    if "schedule" in on or re.search(r"^\s*schedule:|\bcron:", text, re.M):
        bad.append("SCHEDULE: the workflow defines a schedule (no scheduled workflows)")
    for trig in ("pull_request", "push"):
        if trig not in on:
            bad.append(f"TRIGGER: no {trig} trigger")
        elif not (on[trig] or {}).get("paths"):
            bad.append(f"PATHS: {trig} has no path filter")
        elif SELF not in on[trig]["paths"]:
            bad.append(f"SELFPATH: {trig} filter does not include the workflow file itself")
    if root:
        filters = (on["pull_request"] or {}).get("paths") or []
        for flt in filters:
            base = flt[:-3] if flt.endswith("/**") else flt
            if not os.path.exists(os.path.join(root, base)):
                bad.append(f"ROOTPATH: filter {flt!r} matches nothing in the assembled repository")
        default = ((on.get("workflow_call") or {}).get("inputs") or {}).get("working-directory", {})
        if default.get("default") != ".":
            bad.append("ROOTPATH: working-directory default is not '.' (the unit is the root)")
    if not read_only(doc.get("permissions")):
        bad.append(f"PERMISSIONS: top-level permissions must be read-only, got {doc.get('permissions')!r}")
    conc = doc.get("concurrency")
    if not conc:
        bad.append("CONCURRENCY: missing")
    else:
        group = str(conc.get("group", "")) if isinstance(conc, dict) else str(conc)
        if "inputs.working-directory" not in group:
            bad.append("CONCURRENCY-GROUP: the group does not name the unit (inputs.working-directory)")
        if "python-unit" not in group:
            bad.append("CONCURRENCY-GROUP: the group has no suffix unique to this workflow")
    if "TODO-PIN" in text:
        bad.append("TODO-PIN: an action is still unpinned")
    jobs = doc.get("jobs") or {}
    for need in ("check-fast", "verify"):
        if need not in jobs:
            bad.append(f"JOBS: no job {need}")
    workdirs = set()
    for name, job in jobs.items():
        if not isinstance(job.get("timeout-minutes"), int):
            bad.append(f"TIMEOUT: job {name} has no timeout-minutes")
        if "permissions" in job and not read_only(job["permissions"]):
            bad.append(f"PERMISSIONS: job {name} permissions must be read-only, got {job['permissions']!r}")
        steps = job.get("steps") or []
        if any("run" in s for s in steps):
            wd = ((job.get("defaults") or {}).get("run") or {}).get("working-directory")
            if wd is None:
                bad.append(f"WORKDIR: job {name} has no defaults.run.working-directory")
            elif wd != WORKDIR:
                bad.append(f"WORKDIR: job {name} working-directory is {wd!r}, want {WORKDIR!r}")
            workdirs.add(wd)
        # The guard: step 0 is checkout, step 1 the guard (id guard, writes `unit`), every later step
        # is skipped unless the guard said unit=true.
        if len(steps) < 3 or not str(steps[0].get("uses", "")).startswith("actions/checkout@"):
            bad.append(f"GUARD: job {name} does not start with checkout")
        elif steps[1].get("id") != "guard" or "unit=" not in str(steps[1].get("run", "")) \
                or "GITHUB_OUTPUT" not in str(steps[1].get("run", "")):
            bad.append(f"GUARD: job {name} has no guard step right after checkout")
        else:
            for later in steps[2:]:
                if str(later.get("if", "")).strip() != GUARD_IF:
                    bad.append(f"GUARD: job {name} step {later.get('name') or later.get('run') or later.get('uses')!r} lacks the guard if")
        for step in steps:
            use = step.get("uses")
            if use is not None:
                if not pin.match(str(use)):
                    bad.append(f"PIN: {use!r} is not pinned by a 40-hex commit SHA")
                else:
                    action, sha = str(use).split("@")
                    if action not in ALLOWED:
                        bad.append(f"SHA: action {action} is not in the allowlist")
                    elif sha not in ALLOWED[action]:
                        bad.append(f"SHA: {action}@{sha} is not a SHA this template pins")
                if str(use).startswith("actions/checkout@") \
                        and (step.get("with") or {}).get("persist-credentials") is not False:
                    bad.append(f"CHECKOUT: job {name} checkout does not set persist-credentials: false")
            run = str(step.get("run", ""))
            if inject.search(run):
                bad.append(f"INJECTION: job {name} interpolates event or input data into run:")
            if re.search(r'pip"?\s+install', run) and "--require-hashes" not in run:
                bad.append(f"HASHES: job {name} installs with pip without --require-hashes")
    if len(workdirs) > 1:
        bad.append("WORKDIR: the jobs do not share one working-directory")
    return bad


root = sys.argv[1] if sys.argv[1] != "-" else ""
for i, path in enumerate(sys.argv[2:]):
    found = findings(path, root if i == 0 else "")
    with open(path + ".out", "w", encoding="utf-8") as fh:
        fh.write("\n".join(found) if found else "cilint: clean")
    with open(path + ".rc", "w", encoding="utf-8") as fh:
        fh.write("1" if found else "0")
PYEOF
# One checker process for the real workflow and every mutant (cheap: one interpreter start).
mkdir -p "$T/m"; labels=(); needles=(); n=0
# mutate_wf <label> <old> <new> <needle> [nth]: a scratch copy with the nth <old> changed must be
# RED naming <needle>
mutate_wf() {
  local label="$1" old="$2" new="$3" needle="$4" nth="${5:-1}"
  n=$((n + 1))
  if python3 -I -B - "$WF" "$T/m/$n.yml" "$old" "$new" "$nth" <<'PYEOF'
import sys

src, dst, old, new, nth = sys.argv[1:6]
text = open(src, encoding="utf-8").read()
parts = text.split(old)
if len(parts) <= int(nth):
    sys.exit(1)
text = old.join(parts[: int(nth)]) + new + old.join(parts[int(nth) :])
open(dst, "w", encoding="utf-8").write(text)
PYEOF
  then labels[n]="$label"; needles[n]="$needle"
  else labels[n]="$label"; needles[n]="@@not-applied"; fi
}
CHK="actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683"
WDIR='    defaults:
      run:
        working-directory: ${{ inputs.working-directory || '"'.'"' }}
'
mutate_wf "unpinned action (tag instead of SHA) -> RED" "$CHK # v4.2.2" "actions/checkout@v4" "PIN:"
mutate_wf "TODO-PIN left in -> RED" "# v4.2.4" "# TODO-PIN" "TODO-PIN:"
mutate_wf "missing timeout-minutes -> RED" "    timeout-minutes: 10
" "" "TIMEOUT:"
mutate_wf "top-level permissions: write-all -> RED" "permissions:
  contents: read" "permissions: write-all" "PERMISSIONS: top-level"
mutate_wf "top-level contents: write -> RED" "  contents: read" "  contents: write" "PERMISSIONS: top-level"
mutate_wf "job-level permissions: write-all -> RED" "    timeout-minutes: 10
" "    timeout-minutes: 10
    permissions: write-all
" "PERMISSIONS: job check-fast"
mutate_wf "pull_request_target -> RED" "  pull_request:" "  pull_request_target:" "PRT:"
mutate_wf "event data interpolated into run: -> RED" "        run: make check-fast" \
  '        run: echo "${{ github.event.pull_request.title }}"' "INJECTION:"
mutate_wf "inputs.working-directory interpolated into run: -> RED" "        run: make check-fast" \
  '        run: make -C ${{ inputs.working-directory }} check-fast' "INJECTION:"
mutate_wf "no concurrency -> RED" "concurrency:" "x-concurrency:" "CONCURRENCY:"
mutate_wf "concurrency group without the unit -> RED" "group: python-unit/\${{ inputs.working-directory || '.' }}/" \
  "group: python-unit/" "CONCURRENCY-GROUP: the group does not name the unit"
mutate_wf "concurrency group without a suffix unique to this workflow -> RED" "group: python-unit/" \
  "group: \${{ github.workflow }}/" "CONCURRENCY-GROUP: the group has no suffix"
mutate_wf "path filter removed -> RED" '    paths:
      - "src/**"' "    x-paths:
      - \"src/**\"" "PATHS:"
mutate_wf "pull_request filter without the workflow file itself -> RED" '      - ".github/workflows/python-unit.yml"
' "" "SELFPATH: pull_request"
mutate_wf "push filter without the workflow file itself -> RED" '      - ".github/workflows/python-unit.yml"
' "" "SELFPATH: push" 2
mutate_wf "checkout with persist-credentials: true -> RED" "persist-credentials: false" "persist-credentials: true" "CHECKOUT:"
mutate_wf "checkout without persist-credentials -> RED" "        with:
          persist-credentials: false
" "" "CHECKOUT:"
mutate_wf "well-formed but wrong checkout SHA -> RED" "11bd71901bbe5b1630ceea73d27597364c9af683" "11bd71901bbe5b1630ceea73d27597364c9af684" "SHA: actions/checkout"
mutate_wf "well-formed but wrong cache SHA -> RED" "0400d5f644dc74513175e3cd8d07132dd4860809" "0400d5f644dc74513175e3cd8d07132dd4860808" "SHA: actions/cache"
mutate_wf "check-fast job without the working-directory default -> RED" "$WDIR" "" "WORKDIR: job check-fast has no" 1
mutate_wf "verify job without the working-directory default -> RED" "$WDIR" "" "WORKDIR: job verify has no" 2
# a schedule: the anchor occurs exactly once (the count is asserted by the case below), the honest workflow carries none
[[ "$(grep -c '^  workflow_call:$' "$WF")" == 1 ]] || fail "schedule mutation anchor occurs once in the workflow"
mutate_wf "a schedule trigger inserted -> RED" "  workflow_call:
" '  schedule:
    - cron: "1 2 * * *"
  workflow_call:
' "SCHEDULE:"
mutate_wf "a bare cron key inserted -> RED" "  workflow_call:
" '  workflow_call:
    cron: "1 2 * * *"
' "SCHEDULE:"
mutate_wf "guard step removed from the verify job -> RED" "        id: guard
" "" "GUARD: job verify has no guard" 2
mutate_wf "one later step without its if (make verify) -> RED" "      - if: steps.guard.outputs.unit == 'true'
        run: make verify" "      - run: make verify" "GUARD: job verify step" 1
mutate_wf "one later step without its if (cache) -> RED" "        if: steps.guard.outputs.unit == 'true'
        with:" "        with:" "GUARD: job check-fast step" 1
mutate_wf "pip install without --require-hashes -> RED" "--require-hashes " "" "HASHES:"
mutate_wf "uv installed by version only (no hashes) -> RED" "--require-hashes --only-binary=:all: -r ci/uv-requirements.txt" '"uv==0.13.7"' "HASHES:"

${PYY[@]+"${PYY[@]}"} "$T/cilint.py" "$A" "$WF" "$T"/m/*.yml
out="$(cat "$WF.out")"
if [[ "$(cat "$WF.rc")" == 0 ]]; then r=0; else r=1; fi; check "the real workflow passes the static policy (and its filters and working-directory point at the unit)" "$r" "$out"
for i in $(seq 1 "$n"); do
  o="$(cat "$T/m/$i.yml.out" 2>/dev/null)"; rc="$(cat "$T/m/$i.yml.rc" 2>/dev/null)"
  if [[ "${needles[$i]}" == "@@not-applied" ]]; then
    fail "${labels[$i]}" "mutation did not apply (old text missing)"
  else
    if [[ "$rc" == 1 && "$o" == *"${needles[$i]}"* ]]; then r=0; else r=1; fi; check "${labels[$i]}" "$r" "rc=$rc out=$o"
    [[ $r == 0 ]] && echo "MUTATION-RED: ${labels[$i]}"
  fi
done

# ---------------------------------------------------------------- the guard, RUN (not only read)
# The guard step's shell text is extracted from the YAML and executed the way a runner does
# (`bash -e`, cwd = the job's working directory, UNIT_DIR from the input, GITHUB_OUTPUT a file).
${PYY[@]+"${PYY[@]}"} - "$WF" "$T" <<'PYEOF'
import sys

import yaml

doc = yaml.safe_load(open(sys.argv[1], encoding="utf-8").read())
for name, job in doc["jobs"].items():
    step = job["steps"][1]
    open(f"{sys.argv[2]}/guard-{name}.sh", "w", encoding="utf-8").write(step["run"])
    env = step.get("env") or {}
    open(f"{sys.argv[2]}/guard-{name}.env", "w", encoding="utf-8").write(str(env.get("UNIT_DIR", "")))
PYEOF
GM="$T/gmono"
assemble_mono_root() { # <dest>: monorepo root module + one Python unit
  python3 -I -B "$here/scripts/assemble.py" --dest "$1" --layout monorepo --module monorepo-root \
    --unit service-python:ledger-svc,PACKAGE=ledger_svc --slot OWNER=acme --slot REPO=my-repo \
    >"$T/assemble-gm.log" 2>&1
}
if assemble_mono_root "$GM" && [[ -f "$GM/Makefile" && ! -e "$GM/ci/uv-requirements.txt" ]]; then r=0; else r=1; fi
check "guard fixture: an assembled monorepo ROOT has a Makefile and no ci/uv-requirements.txt" "$r" "$(tail -n 1 "$T/assemble-gm.log")"
# guard_run <script> <cwd> <UNIT_DIR>: prints "<unit value>|<stdout>"
guard_run() {
  local out="$T/gout"; rm -f "$out"; : >"$out"
  local so
  so="$(cd "$2" && UNIT_DIR="$3" GITHUB_OUTPUT="$out" bash -e "$1" 2>&1)" || so="rc=$? $so"
  echo "$(tr -d '\n' <"$out")|$so"
}
# guard_cases <script>: sets g_a g_b g_c (the three outputs)
guard_cases() {
  g_a="$(guard_run "$1" "$A" "")"
  g_b="$(guard_run "$1" "$GM" "")"
  g_c="$(guard_run "$1" "$GM/services/ledger-svc" "services/ledger-svc")"
}
same=0
for j in check-fast verify; do
  cmp -s "$T/guard-$j.sh" "$T/guard-check-fast.sh" || same=1
  [[ "$(cat "$T/guard-$j.env")" == '${{ inputs.working-directory }}' ]] || same=1
done
check "the guard step is the same text, fed by inputs.working-directory, in both jobs" "$same"
guard_cases "$T/guard-check-fast.sh"
if [[ "$g_a" == "unit=true|" ]]; then r=0; else r=1; fi; check "guard (a): assembled single layout (root is the unit) -> unit=true" "$r" "got $g_a"
if [[ "$g_b" == "unit=false|::notice::"*monorepo*"does nothing"*"root workflow"*"gates itself"* ]]; then r=0; else r=1; fi; check "guard (b): assembled monorepo root, own trigger -> unit=false and the monorepo notice" "$r" "got $g_b"
if [[ "$g_c" == "unit=true|" ]]; then r=0; else r=1; fi; check "guard (c): monorepo, working-directory input = a unit -> unit=true for that directory" "$r" "got $g_c"
# the same cases through the verify job's copy, so the two copies cannot drift apart silently
guard_cases "$T/guard-verify.sh"
if [[ "$g_a" == "unit=true|" && "$g_b" == "unit=false|::notice::"* && "$g_c" == "unit=true|" ]]; then r=0; else r=1; fi; check "guard (a)(b)(c) through the verify job's copy" "$r" "a=$g_a b=$g_b c=$g_c"
# mutant: the guard hard-wired to true; control (above, unmutated) was green
sed 's/unit=false/unit=true/' "$T/guard-check-fast.sh" >"$T/guard-mut.sh"
if cmp -s "$T/guard-mut.sh" "$T/guard-check-fast.sh"; then r=1; else r=0; fi; check "guard mutant applied (file differs from the control)" "$r"
guard_cases "$T/guard-mut.sh"
if [[ "$g_b" == "unit=false|"* ]]; then r=1; else r=0; fi; check "guard hard-wired to true -> case (b) RED" "$r" "got $g_b"
# mutant: the guard no longer looks at the repository (always false) -> (a) RED
sed 's/unit=true/unit=false/g' "$T/guard-check-fast.sh" >"$T/guard-mut2.sh"
guard_cases "$T/guard-mut2.sh"
if [[ "$g_a" == "unit=true|" ]]; then r=1; else r=0; fi; check "guard hard-wired to false -> case (a) RED" "$r" "got $g_a"

# ---------------------------------------------------------------- the uv requirement is hash-pinned
reqcheck() { # <file>: 0 when uv is pinned with at least one sha256 hash and nothing unhashed
  grep -Eq '^uv==0\.13\.7 \\$' "$1" \
    && [[ "$(grep -Ec -- '--hash=sha256:[0-9a-f]{64}' "$1")" -ge 1 ]] \
    && ! grep -Eq '^[A-Za-z]' <(grep -Ev '^uv==0\.13\.7 \\$' "$1")
}
REQ="$A/ci/uv-requirements.txt"
reqcheck "$REQ"; check "ci/uv-requirements.txt pins uv 0.13.7 with sha256 hashes" $?
sed '/--hash=/d' "$REQ" >"$T/req-nohash.txt"
reqcheck "$T/req-nohash.txt"; if [[ $? != 0 ]]; then r=0; else r=1; fi; check "uv requirement with its hashes removed -> RED" "$r"
sed 's/^uv==0\.13\.7/uv>=0.13/' "$REQ" >"$T/req-range.txt"
reqcheck "$T/req-range.txt"; if [[ $? != 0 ]]; then r=0; else r=1; fi; check "uv requirement as a range instead of a version -> RED" "$r"

# ---------------------------------------------------------------- Makefiles swallow no failure
cat >"$T/mkcheck.py" <<'PYEOF'
import re
import sys

GATES = ("check-fast verify lint typecheck test test-unit test-contract test-architecture "
         "test-lanes-cover lock-check").split()
SWALLOW = re.compile(r"\|\|\s*true|;\s*true|\|\|\s*:\s*$|\|\|\s*exit\s+0")


def findings(text):
    bad = []
    if "export UV_LOCKED" not in text:
        bad.append("LOCKED: the Makefile does not export UV_LOCKED")
    if not re.search(r"^include \$\(dir \$\(lastword \$\(MAKEFILE_LIST\)\)\)unit\.mk$", text, re.M):
        bad.append("INCLUDE: unit.mk is not included relative to the Makefile")
    recipes, cur = {}, None
    for raw in text.split("\n"):
        m = re.match(r"^([A-Za-z][A-Za-z0-9-]*):(?!=)", raw)
        if m:
            cur = m.group(1)
            recipes.setdefault(cur, [])
        elif raw.startswith("\t") and cur:
            recipes[cur].append(raw[1:].strip())
        elif raw.strip() and not raw.startswith("#"):
            cur = None
    for target, lines in recipes.items():
        for line in lines:
            if line.startswith(("-", "@-")):
                bad.append(f"DASH: {target} has a recipe line that ignores its failure: {line[:50]}")
            if SWALLOW.search(line):
                bad.append(f"SWALLOW: {target} swallows a failure: {line[:50]}")
    for target in GATES:
        lines = recipes.get(target) or []
        if not lines or not lines[-1].startswith(f'@echo "{target}: ok'):
            bad.append(f"NOOK: {target} does not end by printing '{target}: ok'")
        elif any(": ok" in line for line in lines[:-1]):
            bad.append(f"NOOK: {target} prints its ok line before the end")
    return bad


for path in sys.argv[1:]:
    found = findings(open(path, encoding="utf-8").read())
    with open(path + ".out", "w", encoding="utf-8") as fh:
        fh.write("\n".join(found) if found else "mkcheck: clean")
    with open(path + ".rc", "w", encoding="utf-8") as fh:
        fh.write("1" if found else "0")
PYEOF
mkdir -p "$T/mk"; cat "$A/Makefile" "$A/unit.mk" >"$T/mk/real.mk"
mklabels=(); mkneedles=(); k=0
mutate_mk() { # <label> <old> <new> <needle>
  local label="$1" old="$2" new="$3" needle="$4"
  k=$((k + 1))
  if python3 -I -B - "$T/mk/real.mk" "$T/mk/$k.mk" "$old" "$new" <<'PYEOF'
import sys

src, dst, old, new = sys.argv[1:5]
text = open(src, encoding="utf-8").read()
if old not in text:
    sys.exit(1)
open(dst, "w", encoding="utf-8").write(text.replace(old, new, 1))
PYEOF
  then mklabels[k]="$label"; mkneedles[k]="$needle"
  else mklabels[k]="$label"; mkneedles[k]="@@not-applied"; fi
}
mutate_mk "a '-' prefix on a recipe line -> RED" "	\$(IN) uv run mypy
	@echo \"typecheck" "	-\$(IN) uv run mypy
	@echo \"typecheck" "DASH:"
mutate_mk "a '@-' prefix on a recipe line -> RED" "	\$(IN) uv run mypy
	@echo \"typecheck" "	@-\$(IN) uv run mypy
	@echo \"typecheck" "DASH:"
mutate_mk "'|| true' on a recipe line -> RED" "	\$(IN) uv lock --check" "	\$(IN) uv lock --check || true" "SWALLOW:"
mutate_mk "'; true' on a recipe line -> RED" "	\$(IN) uv run pytest -q tests/unit" "	\$(IN) uv run pytest -q tests/unit; true" "SWALLOW:"
mutate_mk "a gate target without its ok line -> RED" '	@echo "lint: ok"
' "" "NOOK: lint"
mutate_mk "an ok line printed before the end -> RED" "	\$(IN) uv run ruff check
	\$(IN) uv run ruff format --check
	@echo \"lint: ok\"" "	@echo \"lint: ok\"
	\$(IN) uv run ruff format --check
	\$(IN) uv run ruff check" "NOOK: lint"
mutate_mk "export UV_LOCKED removed -> RED" "export UV_LOCKED := 1" "UV_LOCKED := 1" "LOCKED:"
mutate_mk "include unit.mk not relative to the Makefile -> RED" 'include $(dir $(lastword $(MAKEFILE_LIST)))unit.mk' "include unit.mk" "INCLUDE:"
${PYY[@]+"${PYY[@]}"} "$T/mkcheck.py" "$T/mk/real.mk" "$T"/mk/*.mk
out="$(cat "$T/mk/real.mk.out")"
if [[ "$(cat "$T/mk/real.mk.rc")" == 0 ]]; then r=0; else r=1; fi; check "the Makefiles swallow no failure and every gate target ends by printing '<target>: ok'" "$r" "$out"
for i in $(seq 1 "$k"); do
  o="$(cat "$T/mk/$i.mk.out" 2>/dev/null)"; rc="$(cat "$T/mk/$i.mk.rc" 2>/dev/null)"
  if [[ "${mkneedles[$i]}" == "@@not-applied" ]]; then
    fail "${mklabels[$i]}" "mutation did not apply (old text missing)"
  else
    if [[ "$rc" == 1 && "$o" == *"${mkneedles[$i]}"* ]]; then r=0; else r=1; fi; check "${mklabels[$i]}" "$r" "rc=$rc out=$o"
    [[ $r == 0 ]] && echo "MUTATION-RED: ${mklabels[$i]}"
  fi
done

# actionlint, when installed
AL=""
if command -v actionlint >/dev/null 2>&1; then
  AL="$(command -v actionlint)"
elif command -v go >/dev/null 2>&1 && [[ -x "$(go env GOPATH 2>/dev/null)/bin/actionlint" ]]; then
  AL="$(go env GOPATH)/bin/actionlint"
fi
if [[ -n "$AL" ]]; then
  out="$("$AL" "$WF" 2>&1)"; r=$?; check "actionlint accepts the workflow" "$r" "$out"
else
  skip "actionlint accepts the workflow" "actionlint is not on PATH or in \$(go env GOPATH)/bin"
fi

# ---------------------------------------------------------------- gates/audit.py (fake uv)
if python3 -I -B -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'; then
  fb="$T/fakebin"; mkdir -p "$fb"
  cat >"$fb/uv" <<'SHEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_UV_LOG"
[[ -n "${FAKE_UV_OUT:-}" ]] && cat "$FAKE_UV_OUT"
exit "${FAKE_UV_RC:-0}"
SHEOF
  chmod +x "$fb/uv"
  printf '%s\n' '{"vulnerabilities": []}' >"$T/out-clean.json"
  printf '%s\n' '{"vulnerabilities": [{"dependency": {"name": "x", "version": "1"}, "id": "GHSA-aaaa-bbbb-cccc", "display_id": "PYSEC-2099-1", "aliases": ["CVE-2099-1", "PYSEC-2099-1"]}]}' >"$T/out-find.json"
  printf '%s\n' 'not json at all' >"$T/out-junk.json"
  soon="$(python3 -I -B -c 'import datetime; print(datetime.date.today() + datetime.timedelta(days=30))')"
  far="$(python3 -I -B -c 'import datetime; print(datetime.date.today() + datetime.timedelta(days=400))')"
  W="$A/gates/audit-waivers.txt"; cp "$W" "$T/waivers.orig"
  run_audit() { # <fake rc> <fake report file>: runs the REAL gates/audit.py against the fake uv
    : >"$T/uv.log"
    PATH="$fb:$PATH" FAKE_UV_LOG="$T/uv.log" FAKE_UV_RC="$1" FAKE_UV_OUT="$2" python3 -I -B "$A/gates/audit.py" 2>&1
  }
  # audit_red <label> <needle> <rc> <report>: the audit must exit 1 and print <needle>
  audit_red() {
    local o rc
    o="$(run_audit "$3" "$4")"; rc=$?
    if [[ $rc == 1 && "$o" == *"$2"* ]]; then r=0; else r=1; fi; check "$1" "$r" "rc=$rc $o"
  }
  waiver() { cp "$T/waivers.orig" "$W"; [[ $# == 0 ]] || printf '%s\n' "$1" >>"$W"; } # [line]: reset, then append
  out="$(run_audit 0 "$T/out-clean.json")"; rc=$?
  [[ $rc == 0 && "$out" == *"audit: ok (0 waiver"* ]] && grep -q -- "audit --locked" "$T/uv.log"
  r=$?; check "audit: clean advisory service passes and runs uv audit on the lock" "$r" "rc=$rc $out"
  audit_red "audit: an unreachable or failing service FAILS CLOSED (uv rc 2 -> RED)" "audit: FAIL" 2 ""
  audit_red "audit: exit 0 with finding lines in the report is RED (never the exit code alone)" "exit" 0 "$T/out-find.json"
  audit_red "audit: exit 1 with an empty report is RED" "no finding" 1 "$T/out-clean.json"
  audit_red "audit: a report that is not JSON is RED" "cannot read" 0 "$T/out-junk.json"
  audit_red "audit: an unwaived finding is RED and named" "audit: FINDING PYSEC-2099-1" 1 "$T/out-find.json"
  waiver "GHSA-aaaa-bbbb-cccc $soon owner covers the finding by its id"
  out="$(run_audit 1 "$T/out-find.json")"; rc=$?
  if [[ $rc == 0 && "$out" == *"audit: ok (1 waiver"* ]]; then r=0; else r=1; fi; check "audit: a live waiver accepts the finding it names" "$r" "rc=$rc $out"
  waiver "CVE-2099-1 $soon owner covers the finding by an alias"
  out="$(run_audit 1 "$T/out-find.json")"; rc=$?
  if [[ $rc == 0 ]]; then r=0; else r=1; fi; check "audit: a waiver matches a finding by alias" "$r" "rc=$rc $out"
  waiver "GHSA-zzzz-zzzz-zzzz $soon owner waives a different advisory"
  audit_red "audit: a waiver for another advisory does not accept the finding" "FINDING" 1 "$T/out-find.json"
  waiver "GHSA-zzzz-zzzz-zzzz $soon owner nothing matches this"
  audit_red "audit: a STALE waiver (matches no finding, clean audit) is RED" "STALE" 0 "$T/out-clean.json"
  waiver "GHSA-aaaa-bbbb-cccc $soon owner matches
GHSA-zzzz-zzzz-zzzz $soon owner stale beside a live one"
  audit_red "audit: a STALE waiver beside a live one is RED and names the stale id" "GHSA-zzzz-zzzz-zzzz" 1 "$T/out-find.json"
  waiver "GHSA-0000-0000-0000 2000-01-01 owner reason text"
  out="$(run_audit 0 "$T/out-clean.json")"; rc=$?
  if [[ $rc == 1 && "$out" == *"expired"* && ! -s "$T/uv.log" ]]; then r=0; else r=1; fi; check "audit: an EXPIRED waiver is RED (and uv is not even called)" "$r" "rc=$rc $out"
  waiver "GHSA-0000-0000-0000 9999-99-99 owner reason"
  audit_red "audit: a malformed date is RED" "bad expiry" 0 "$T/out-clean.json"
  waiver "GHSA-0000-0000-0000 $soon"
  audit_red "audit: a waiver without owner and reason is RED" "malformed" 0 "$T/out-clean.json"
  waiver "ghsa-lower-case $soon owner id shape"
  audit_red "audit: an advisory id of the wrong shape is RED" "malformed advisory id" 0 "$T/out-clean.json"
  waiver "-GHSA-aaaa-bbbb-cccc $soon owner leading dash"
  audit_red "audit: an id with a leading '-' is RED" "malformed advisory id" 0 "$T/out-clean.json"
  waiver "--ignore $soon owner an option, not an id"
  audit_red "audit: an id that is an option is RED" "malformed advisory id" 0 "$T/out-clean.json"
  waiver "GHSA-aaaa-bbbb-cccc $soon owner first
GHSA-aaaa-bbbb-cccc $soon owner second"
  audit_red "audit: a duplicate waiver id is RED" "duplicate" 1 "$T/out-find.json"
  waiver "GHSA-aaaa-bbbb-cccc $far owner far away"
  audit_red "audit: an expiry more than 180 days ahead is RED" "more than 180 days" 1 "$T/out-find.json"
  printf '\xef\xbb\xbfGHSA-aaaa-bbbb-cccc %s owner file begins with a BOM\n' "$soon" >"$W"
  out="$(run_audit 1 "$T/out-find.json")"; rc=$?
  if [[ $rc == 0 && "$out" == *"audit: ok (1 waiver"* ]]; then r=0; else r=1; fi; check "audit: a UTF-8 BOM at the start of the waiver file is stripped" "$r" "rc=$rc $out"
  cp "$T/waivers.orig" "$W"
else
  skip "audit.py cases" "python3 older than 3.11 (the unit's floor)"
fi

# ---------------------------------------------------------------- alert rules: consistency, and one mutation per rule
# The module ships observability/alerts/svc.rules.yml + svc.rules.test.yml, a digest-pinned image.lock and RUNBOOK.md. This
# rule keeps them honest (promtool itself runs in the repository's module-rules job, not here): the test lists the rules file, every
# alert has a runbook annotation inside its own annotations that points at its own ## heading (outside code fences), a severity under
# labels, a firing and a quiet case (ratio alerts also a low-traffic quiet case), series carrying job="svc", exp_annotations equal to the
# rule's text with {{ $labels.x }} resolved, ratio expressions aggregating by (job) with a rate guard, the job-matcher placeholder above
# the fleet-wide absent alert, the multi-process caveat in the RUNBOOK and the README's promtool command carrying the lock's digest.
cat >"$T/alertlint.py" <<'PYEOF'
import os
import re
import sys

import yaml

root = sys.argv[1]
found = []


def fail(msg):
    found.append(msg)


def rd(rel):
    p = os.path.join(root, rel)
    return open(p, encoding="utf-8").read() if os.path.isfile(p) else None


rules_src = rd("observability/alerts/svc.rules.yml")
test_src = rd("observability/alerts/svc.rules.test.yml")
lock_src = rd("observability/image.lock")
runbook = rd("observability/RUNBOOK.md")
readme = rd("README.md")
for rel, src in (("svc.rules.yml", rules_src), ("svc.rules.test.yml", test_src), ("image.lock", lock_src), ("RUNBOOK.md", runbook), ("README.md", readme)):
    if src is None:
        fail("MISSING: %s" % rel)
if found:
    print("\n".join(found)); sys.exit(1)

alerts = {}
for g in yaml.safe_load(rules_src)["groups"]:
    for r in g["rules"]:
        if "alert" in r:
            alerts[r["alert"]] = r
tests = yaml.safe_load(test_src)
if not alerts:
    fail("RULES: svc.rules.yml holds no alert")
if tests.get("rule_files") != ["svc.rules.yml"]:
    fail("RULE-FILES: svc.rules.test.yml rule_files must list exactly svc.rules.yml (found %s)" % tests.get("rule_files"))

# lock: one pinned prometheus image, digest sha256 + 64 hex, never latest
lock = {}
for line in lock_src.splitlines():
    m = re.fullmatch(r"(prometheus\.(?:image|tag|digest)) = (\S+)", line)
    if m:
        lock.setdefault(m[1], []).append(m[2])
for k in ("prometheus.image", "prometheus.tag", "prometheus.digest"):
    if len(lock.get(k, [])) != 1:
        fail("LOCK: image.lock needs exactly one %s line" % k)
if not re.fullmatch(r"sha256:[0-9a-f]{64}", (lock.get("prometheus.digest") or [""])[0]):
    fail("LOCK: prometheus.digest is not sha256: + 64 hex")
if "latest" in lock.get("prometheus.tag", []):
    fail("LOCK: prometheus.tag must not be latest")

# runbook headings outside code fences
anchors = set(); fence = False
for line in runbook.splitlines():
    if line.startswith("```"):
        fence = not fence
    elif not fence and line.startswith("## "):
        anchors.add(line[3:].strip().lower())

# the test cases per alert
fired = {}; quiet = {}; lowtraffic = {}
for t in tests.get("tests", []):
    for case in t.get("alert_rule_test", []):
        name = case.get("alertname")
        if name not in alerts:
            fail("CASES: %s tests unknown alert %s" % (t["name"], name))
        if case.get("exp_alerts"):
            fired[name] = fired.get(name, 0) + 1
        else:
            quiet[name] = quiet.get(name, 0) + 1
            if "low-traffic" in t.get("name", ""):
                lowtraffic[name] = lowtraffic.get(name, 0) + 1
    for s in t.get("input_series", []):
        if s["series"].startswith("svc_commands_total{") and 'job="svc"' not in s["series"]:
            fail("SERIES: %s: input series without job=\"svc\": %s" % (t["name"], s["series"]))

for name, r in alerts.items():
    sev = (r.get("labels") or {}).get("severity")
    if sev not in ("page", "warning"):
        fail("SEVERITY: alert %s has no severity (page|warning) under its labels" % name)
    ann = r.get("annotations") or {}
    rb = ann.get("runbook")
    if rb != "RUNBOOK.md#" + name.lower():
        fail("RUNBOOK-ANNOTATION: alert %s needs runbook: RUNBOOK.md#%s inside its own annotations (found %s)" % (name, name.lower(), rb))
    if name.lower() not in anchors:
        fail("HEADING: alert %s has no ## %s heading in RUNBOOK.md outside a code fence" % (name, name))
    if not fired.get(name):
        fail("CASES: alert %s has no firing case" % name)
    if not quiet.get(name):
        fail("CASES: alert %s has no quiet case" % name)
    expr = r["expr"]
    if "/" in expr:
        if expr.count("sum by (job)") < 3 or "> 0.1" not in expr:
            fail("EXPR: ratio alert %s must aggregate by (job) on both sides and the guard, with a > 0.1 rate guard" % name)
        if not lowtraffic.get(name):
            fail("CASES: ratio alert %s has no low-traffic quiet case (a test named *low-traffic*)" % name)
    # exp_annotations character-exact, templating resolved
    for t in tests.get("tests", []):
        for case in t.get("alert_rule_test", []):
            if case.get("alertname") != name:
                continue
            for ea in case.get("exp_alerts") or []:
                labels = ea.get("exp_labels") or {}
                want = {k: re.sub(r"\{\{ \$labels\.(\w+) \}\}", lambda m: labels.get(m[1], "?"), v) for k, v in ann.items()}
                if (ea.get("exp_annotations") or {}) != want:
                    fail("ANNOTATIONS: %s/%s exp_annotations differ from the rule's text" % (t["name"], name))
                if labels.get("severity") != sev:
                    fail("ANNOTATIONS: %s/%s exp_labels severity differs from the rule" % (t["name"], name))

# the fleet-wide absent alert: job-matcher placeholder in the comment above it
lines = rules_src.splitlines()
idx = [i for i, x in enumerate(lines) if x.strip() == "- alert: SvcMetricsAbsent"]
if len(idx) != 1 or not any(re.match(r"\s*#.*<your job>", x) for x in lines[max(0, idx[0] - 2) : idx[0]] if idx):
    fail("ABSENT: the comment above SvcMetricsAbsent must carry the <your job> matcher placeholder")
if "gunicorn" not in runbook or "uvicorn" not in runbook:
    fail("MULTI-PROCESS: RUNBOOK.md must carry the multi-process caveat (gunicorn/uvicorn workers each with their own registry)")
digest = (lock.get("prometheus.digest") or [""])[0]
if "test rules /a/svc.rules.test.yml" not in readme or digest not in readme or "v3.16.0@" not in readme:
    fail("README: the README must give the promtool test command with the image pinned in image.lock")
print("\n".join(found) if found else "alertlint: clean")
sys.exit(1 if found else 0)
PYEOF
alert_run() { # <root> -> prints the checker's output, returns its rc
  ${PYY[@]+"${PYY[@]}"} "$T/alertlint.py" "$1" 2>&1
}
mkdir -p "$T/al/ctl/observability"; cp -R "$A/observability/alerts" "$A/observability/image.lock" "$A/observability/RUNBOOK.md" "$T/al/ctl/observability/"; cp "$A/README.md" "$T/al/ctl/"
out="$(alert_run "$T/al/ctl")"; rc=$?
check "alert rules: the real module files pass the consistency rule" "$rc" "$out"
alk=0
# alert_mut <label> <file under the unit> <old> <new> <needle>: a scratch copy with <old> replaced once must be RED naming <needle>
alert_mut() {
  local label="$1" rel="$2" old="$3" new="$4" needle="$5" dst o rc
  alk=$((alk + 1)); dst="$T/al/m$alk"
  mkdir -p "$dst"; cp -R "$T/al/ctl/." "$dst/"
  if ! python3 -I -B - "$dst/$rel" "$old" "$new" <<'PYEOF'
import sys

path, old, new = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
if old not in text:
    sys.exit(1)
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
PYEOF
  then fail "$label" "mutation did not apply (old text missing)"; return; fi
  if cmp -s "$T/al/ctl/$rel" "$dst/$rel"; then fail "$label" "mutation did not change the file"; return; fi
  o="$(alert_run "$dst")"; rc=$?
  if [[ $rc == 1 && "$o" == *"$needle"* ]]; then rc=0; else rc=1; fi; check "$label" "$rc" "needle=[$needle] out=$(head -n 3 <<<"$o" | tr '\n' '|')"
}
AR=observability/alerts/svc.rules.yml; AT=observability/alerts/svc.rules.test.yml
alert_mut "alert rules: a test that does not list the rules file -> RED" "$AT" "- svc.rules.yml" "- other.rules.yml" "RULE-FILES:"
alert_mut "alert rules: image.lock tag latest -> RED" observability/image.lock "prometheus.tag = v3.16.0" "prometheus.tag = latest" "must not be latest"
alert_mut "alert rules: a malformed digest -> RED" observability/image.lock "sha256:9332054523" "sha256:933205452" "not sha256: + 64 hex"
alert_mut "alert rules: no digest line -> RED" observability/image.lock "prometheus.digest = " "x.digest = " "exactly one prometheus.digest"
alert_mut "alert rules: a heading inside a code fence -> RED" observability/RUNBOOK.md $'## SvcCommandsInvalidRatioHigh\n' $'```\n## SvcCommandsInvalidRatioHigh\n```\n' "alert SvcCommandsInvalidRatioHigh has no ## "
alert_mut "alert rules: a missing heading -> RED" observability/RUNBOOK.md "## SvcMetricsAbsent" "## SvcMetricsGone" "alert SvcMetricsAbsent has no ## "
alert_mut "alert rules: a runbook annotation pointing at another alert's heading -> RED" "$AR" 'runbook: "RUNBOOK.md#svccommandsinvalidratiohigh"' 'runbook: "RUNBOOK.md#svccommandsrejectedratiohigh"' "alert SvcCommandsInvalidRatioHigh needs runbook"
alert_mut "alert rules: a runbook annotation dedented out of annotations -> RED" "$AR" '          runbook: "RUNBOOK.md#svcmetricsabsent"' '        runbook: "RUNBOOK.md#svcmetricsabsent"' "alert SvcMetricsAbsent needs runbook"
alert_mut "alert rules: no severity under labels -> RED" "$AR" "labels: {severity: page}" "labels: {}" "has no severity"
alert_mut "alert rules: no firing case for an alert -> RED" "$AT" $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: SvcMetricsAbsent\n    exp_alerts: []\n    x_dead:\n    - exp_labels:' "alert SvcMetricsAbsent has no firing case"
alert_mut "alert rules: no quiet case for an alert -> RED" "$AT" $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:\n        severity: page' "alert SvcMetricsAbsent has no quiet case"
alert_mut "alert rules: a ratio alert without its low-traffic quiet case -> RED" "$AT" "rejected-quiet-low-traffic" "rejected-quiet-slow" "ratio alert SvcCommandsRejectedRatioHigh has no low-traffic"
alert_mut "alert rules: a ratio side not aggregated by job -> RED" "$AR" 'sum by (job) (rate(svc_commands_total{outcome="rejected"}[10m]))' 'sum (rate(svc_commands_total{outcome="rejected"}[10m]))' "must aggregate by (job)"
alert_mut "alert rules: a ratio alert without the rate guard -> RED" "$AR" $'          and sum by (job) (rate(svc_commands_total[10m])) > 0.1\n        for: 15m\n        labels: {severity: warning}\n        annotations:\n          summary: "more than half of the ledger commands of {{ $labels.job }} carry' $'          and sum by (job) (rate(svc_commands_total[10m])) > 0\n        for: 15m\n        labels: {severity: warning}\n        annotations:\n          summary: "more than half of the ledger commands of {{ $labels.job }} carry' "must aggregate by (job)"
alert_mut "alert rules: a test series without the job label -> RED" "$AT" 'svc_commands_total{job="svc",command="withdraw",outcome="rejected"}' 'svc_commands_total{command="withdraw",outcome="rejected"}' "input series without job"
alert_mut "alert rules: one changed character in an expected annotation -> RED" "$AT" "an overdraft (insufficient funds)" "an overdraft (insufficient fund)" "exp_annotations differ"
alert_mut "alert rules: a wrong expected severity -> RED" "$AT" $'        severity: page\n      exp_annotations:\n        summary: \'no instance' $'        severity: warning\n      exp_annotations:\n        summary: \'no instance' "exp_labels severity differs"
alert_mut "alert rules: no job-matcher placeholder above the absent alert -> RED" "$AR" 'e.g. absent(svc_build_info{job="<your job>"}); per-instance' 'e.g. absent(svc_build_info); per-instance' "<your job> matcher placeholder"
alert_mut "alert rules: no multi-process caveat in the RUNBOOK -> RED" observability/RUNBOOK.md "(gunicorn or uvicorn" "(a pre-fork server" "multi-process caveat"
alert_mut "alert rules: the README command with another digest -> RED" README.md "v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd" "v3.16.0@sha256:0000000000000000000000000000000000000000000000000000000000000000" "README: the README must give the promtool"
alert_mut "alert rules: a test for an alert the rules file no longer has -> RED" "$AR" "- alert: SvcCommandsInvalidRatioHigh" "- record: SvcCommandsInvalidRatioHigh" "tests unknown alert SvcCommandsInvalidRatioHigh"

# ---------------------------------------------------------------- toolchain pin: gates/image.lock, in-python.sh, README
# The unit pins the interpreter its gates run in (gates/image.lock PYTHON_IMAGE, official python image, by INDEX digest). This rule
# parses the lock and keeps every place that names the image honest: exactly one PYTHON_IMAGE line shaped python:X.Y-<variant>@sha256:<64
# hex> (never latest, never a tag alone), X.Y equal to .python-version's minor and not below the requires-python floor, every
# python:...@sha256 reference anywhere in the unit (README) carrying the SAME digest, no python image named without a digest, the README
# carrying the pin, and gates/in-python.sh reading the lock (no image literal), refusing an undigested image, non-root, with no network
# for the gate step. The wrapper itself is also RUN in validation mode: it exits 0 on the real lock and 2 on a tag without a digest.
cat >"$T/pinlint.py" <<'PYEOF'
import os
import re
import sys

root = sys.argv[1]
found = []


def fail(msg):
    found.append(msg)


def rd(rel):
    p = os.path.join(root, rel)
    return open(p, encoding="utf-8").read() if os.path.isfile(p) else None


lock_src = rd("gates/image.lock")
wrapper = rd("gates/in-python.sh")
readme = rd("README.md")
pyver = rd(".python-version")
pyproject = rd("pyproject.toml")
for rel, src in (("gates/image.lock", lock_src), ("gates/in-python.sh", wrapper), ("README.md", readme), (".python-version", pyver), ("pyproject.toml", pyproject)):
    if src is None:
        fail("MISSING: %s" % rel)
if found:
    print("\n".join(found)); sys.exit(1)

refs = [m for m in (re.fullmatch(r"PYTHON_IMAGE=(\S*)", ln) for ln in lock_src.splitlines()) if m]
if len(refs) != 1:
    fail("PIN: gates/image.lock needs exactly one PYTHON_IMAGE line (found %d)" % len(refs))
ref = refs[0][1] if len(refs) == 1 else ""
m = re.fullmatch(r"python:(\d+)\.(\d+)-[a-z0-9.-]+@sha256:([0-9a-f]{64})", ref)
digest = ""
if len(refs) != 1:
    pass
elif re.search(r":latest(@|$)", ref):
    fail("PIN: PYTHON_IMAGE must not be latest")
elif "@" not in ref:
    fail("PIN: PYTHON_IMAGE has no digest (a tag alone floats)")
elif not m:
    fail("PIN: PYTHON_IMAGE is not python:X.Y-<variant>@sha256:<64 hex>: %s" % ref[:60])
else:
    digest = m[3]
    major_minor = (int(m[1]), int(m[2]))
    pv = re.fullmatch(r"(\d+)\.(\d+)(?:\.\d+)?\s*", pyver)
    if not pv:
        fail("MINOR: .python-version is not X.Y or X.Y.Z")
    elif (int(pv[1]), int(pv[2])) != major_minor:
        fail("MINOR: the image is %d.%d but .python-version says %s.%s" % (major_minor + (pv[1], pv[2])))
    fl = re.search(r'requires-python\s*=\s*">=(\d+)\.(\d+)"', pyproject)
    if not fl:
        fail("MINOR: pyproject.toml has no requires-python >=X.Y floor")
    elif major_minor < (int(fl[1]), int(fl[2])):
        fail("MINOR: the image %d.%d is below the requires-python floor %s.%s" % (major_minor + (fl[1], fl[2])))

# every python image reference in the unit's text (outside the lock itself) carries the lock's digest; none floats
for dp, dn, fn in os.walk(root):
    dn[:] = [d for d in dn if d not in (".venv", ".git", "__pycache__", "tests")]
    for f in fn:
        rel = os.path.relpath(os.path.join(dp, f), root)
        if rel == "gates/image.lock":
            continue
        text = open(os.path.join(dp, f), encoding="utf-8", errors="replace").read()
        for mm in re.finditer(r"\bpython:(\d[\w.-]*)(@sha256:([0-9a-f]*))?", text):
            if mm[2] is None:
                fail("FLOATING: %s names python:%s without a digest" % (rel, mm[1]))
            elif digest and mm[3] != digest:
                fail("DIGEST: %s names a python digest that differs from gates/image.lock" % rel)
if digest and digest not in readme:
    fail("README: the README must name the pinned image digest from gates/image.lock")

# the wrapper reads the lock and is safe by construction
code = "\n".join(ln for ln in wrapper.splitlines() if not ln.lstrip().startswith("#"))  # comments never satisfy a clause
if "gates/image.lock" not in code or "PYTHON_IMAGE" not in code:
    fail("WRAPPER: in-python.sh must read PYTHON_IMAGE from gates/image.lock")
if re.search(r"python:\d", code):
    fail("WRAPPER: in-python.sh must not hardcode an image (python:...) -- it was refused above if it differs")
if "@sha256:" not in code:
    fail("WRAPPER: in-python.sh does not refuse an image without a digest")
for need, why in (("--network none", "no network for the gate step"), ("--user", "non-root"), ("--pids-limit", "a pids limit"), ("--require-hashes", "hash-pinned uv"), ("uv sync --locked --no-build", "a locked, wheels-only sync: no dependency runs a build backend with the network on"), ("--cidfile", "removal of its own containers by id on exit: timeout kills only the client"), ("trap cleanup EXIT", "a cleanup trap: timeout kills only the client")):
    if need not in code:
        fail("WRAPPER: in-python.sh lacks %s (%s)" % (need, why))
print("\n".join(found) if found else "pinlint: clean")
sys.exit(1 if found else 0)
PYEOF
pin_run() { python3 -I -B "$T/pinlint.py" "$1" 2>&1; }
mkdir -p "$T/pin/ctl/gates"
cp "$A/README.md" "$A/.python-version" "$A/pyproject.toml" "$T/pin/ctl/"; cp "$A/gates/image.lock" "$A/gates/in-python.sh" "$T/pin/ctl/gates/"
out="$(pin_run "$T/pin/ctl")"; rc=$?
check "toolchain pin: the real module files pass the pin rule" "$rc" "$out"
pk=0
# pin_mut <label> <file under the unit> <old> <new> <needle>: a scratch copy with <old> replaced once must be RED naming <needle>
pin_mut() {
  local label="$1" rel="$2" old="$3" new="$4" needle="$5" dst o rc
  pk=$((pk + 1)); dst="$T/pin/m$pk"
  mkdir -p "$dst"; cp -R "$T/pin/ctl/." "$dst/"
  if ! python3 -I -B - "$dst/$rel" "$old" "$new" <<'PYEOF'
import sys

path, old, new = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
if old not in text:
    sys.exit(1)
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
PYEOF
  then fail "$label" "mutation did not apply (old text missing)"; return; fi
  if cmp -s "$T/pin/ctl/$rel" "$dst/$rel"; then fail "$label" "mutation did not change the file"; return; fi
  o="$(pin_run "$dst")"; rc=$?
  if [[ $rc == 1 && "$o" == *"$needle"* ]]; then rc=0; else rc=1; fi; check "$label" "$rc" "needle=[$needle] out=$(head -n 3 <<<"$o" | tr '\n' '|')"
}
IL=gates/image.lock; IW=gates/in-python.sh
PD="$(sed -n 's/^PYTHON_IMAGE=.*@sha256:\([0-9a-f]*\)$/\1/p' "$A/gates/image.lock")"
ZERO="$(printf '0%.0s' {1..64})"; ONES="$(printf '1%.0s' {1..64})"
[[ ${#PD} == 64 ]] || fail "toolchain pin: could not read the lock digest" "got [$PD]"
pin_mut "toolchain pin: a floating tag (latest) -> RED" "$IL" "PYTHON_IMAGE=python:3.12-slim-bookworm@sha256:$PD" "PYTHON_IMAGE=python:latest" "must not be latest"
pin_mut "toolchain pin: a tag without a digest -> RED" "$IL" "@sha256:$PD" "" "has no digest"
pin_mut "toolchain pin: a digest of 63 hex -> RED" "$IL" "@sha256:$PD" "@sha256:${PD:0:63}" "is not python:X.Y-<variant>@sha256:<64 hex>"
pin_mut "toolchain pin: no PYTHON_IMAGE line -> RED" "$IL" "PYTHON_IMAGE=" "PYTHON_IMG=" "exactly one PYTHON_IMAGE line"
pin_mut "toolchain pin: a second PYTHON_IMAGE line -> RED" "$IL" "PYTHON_IMAGE=python:3.12-slim-bookworm@sha256:$PD" "PYTHON_IMAGE=python:3.12-slim-bookworm@sha256:$PD"$'\n'"PYTHON_IMAGE=python:3.12-slim-bookworm@sha256:$ZERO" "exactly one PYTHON_IMAGE line"
pin_mut "toolchain pin: an image minor that differs from .python-version -> RED" .python-version "3.12" "3.13" "the image is 3.12 but .python-version says 3.13"
pin_mut "toolchain pin: an image below the requires-python floor -> RED" "$IL" "PYTHON_IMAGE=python:3.12-slim" "PYTHON_IMAGE=python:3.10-slim" "below the requires-python floor"
pin_mut "toolchain pin: the README naming another digest -> RED" README.md "$PD" "$ZERO" "differs from gates/image.lock"
pin_mut "toolchain pin: the README naming the image without a digest -> RED" README.md "python:3.12-slim-bookworm@sha256:$PD" "python:3.12-slim-bookworm" "without a digest"
pin_mut "toolchain pin: the wrapper hardcoding an image -> RED" "$IW" 'die "usage' "IMG=python:3.12-slim-bookworm@sha256:$PD; die \"usage" "must not hardcode an image"
pin_mut "toolchain pin: the wrapper hardcoding ANOTHER digest -> RED" "$IW" 'die "usage' "IMG=python:3.12-slim-bookworm@sha256:$ONES; die \"usage" "differs from gates/image.lock"
pin_mut "toolchain pin: the wrapper without --network none -> RED" "$IW" "--network none -e UV_OFFLINE" "--network host -e UV_OFFLINE" "lacks --network none"
pin_mut "toolchain pin: the wrapper running as root -> RED" "$IW" '--user "$(id -u):$(id -g)" -e HOME' "-e HOME" "lacks --user"
pin_mut "toolchain pin: the wrapper letting a dependency build from source (no --no-build) -> RED" "$IW" 'uv sync --locked --no-build"' 'uv sync --locked"' "lacks uv sync --locked --no-build"
pin_mut "toolchain pin: the wrapper without its container cleanup trap -> RED" "$IW" "trap cleanup EXIT" "trap : EXIT" "lacks trap cleanup EXIT"
pin_mut "toolchain pin: the wrapper not requiring hashes -> RED" "$IW" "--require-hashes --only-binary" "--only-binary" "lacks --require-hashes"
# the wrapper is RUN (validation mode, no docker): green on the real lock, exit 2 on an undigested tag
if [[ -x "$A/gates/in-python.sh" ]]; then
  IN_PYTHON_DRY=1 "$A/gates/in-python.sh" >"$T/inpy.out" 2>&1; rc=$?; check "toolchain pin: in-python.sh validates the real lock (exit 0)" "$rc" "rc=$rc $(head -n 2 "$T/inpy.out" | tr '\n' '|')"
  mkdir -p "$T/inpy/gates"; cp "$A/gates/in-python.sh" "$T/inpy/gates/"; printf 'PYTHON_IMAGE=python:3.12-slim-bookworm\n' >"$T/inpy/gates/image.lock"
  IN_PYTHON_DRY=1 "$T/inpy/gates/in-python.sh" >"$T/inpy.out" 2>&1; rc=$?
  if [[ $rc == 2 && "$(cat "$T/inpy.out")" == *"tag without a digest is refused"* ]]; then r=0; else r=1; fi; check "toolchain pin: in-python.sh refuses a tag without a digest (exit 2)" "$r" "rc=$rc $(head -n 2 "$T/inpy.out" | tr '\n' '|')"
  printf 'PYTHON_IMAGE=python:3.12-slim-bookworm@sha256:%s\n' "$PD" >"$T/inpy/gates/image.lock"
  IN_PYTHON_DRY=1 "$T/inpy/gates/in-python.sh" >"$T/inpy.out" 2>&1; rc=$?; check "toolchain pin: in-python.sh accepts a digested image (exit 0)" "$rc" "rc=$rc"
else
  fail "toolchain pin: gates/in-python.sh is not an executable file in the assembled unit"
fi

# the wrapper removes only containers THIS run created: by id from --cidfile (one per step), never by name (a name may be someone else's), also
# after a timeout (`timeout` kills only the docker CLIENT); the cidfiles are in a private directory that is never mounted (code inside a
# container could otherwise write a foreign id into a mounted one) and must hold exactly one 64-hex id. A fake `docker` on PATH records its calls
# and honours --cidfile (an id only on a successful create; refuses an existing file). FAKE_CONFLICT=<text> is a name conflict (rc 125, no
# cidfile) for a run whose arguments contain <text>; the sync step returns at once, the `--network none` gate step hangs unless FAKE_SLEEP=0;
# FAKE_FOREIGN=<id> makes the "container" write that id into every mounted path it can see; FAKE_CIDCONTENT=garbage|two corrupts the cidfile.
fakebin="$T/fakebin"; mkdir -p "$fakebin"
cat >"$fakebin/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
cid=""; prev=""
for a in "$@"; do
  [ "$prev" = --cidfile ] && cid="$a"
  if [ "$prev" = -v ] && [ -n "${FAKE_FOREIGN:-}" ]; then
    src="${a%%:*}"   # the "container" writes a foreign id into every mounted path it can see
    if [ -d "$src" ]; then
      mkdir -p "$src/cid"
      for f in "$src/cid" "$src/sync.cid" "$src/run.cid"; do [ -d "$f" ] || echo "$FAKE_FOREIGN" >"$f"; done
      echo "$FAKE_FOREIGN" >"$src/cid/sync.cid"; echo "$FAKE_FOREIGN" >"$src/cid/run.cid"
      find "$src" -name '*cid*' -type f 2>/dev/null | while read -r f; do echo "$FAKE_FOREIGN" >"$f"; done
    fi
  fi
  prev="$a"
done
if [ "$1" = run ]; then
case "$*" in *"${FAKE_CONFLICT:-@@none@@}"*) echo "name conflict" >&2; exit 125 ;; esac
  if [ -n "$cid" ]; then
    [ ! -e "$cid" ] || exit 125
    case "${FAKE_CIDCONTENT:-}" in
      garbage) echo "not-a-container-id" >"$cid" ;;
      two) printf '%s\n%s\n' "$(printf '%064x' 1)" "$(printf '%064x' 2)" >"$cid" ;;
      *) kind=6; case "$cid" in *sync.cid) kind=5 ;; esac   # not inside $( ): bash 3.2 (the macOS /bin/sh) mis-parses a case `)` in a command substitution
         printf '%048x%016x\n' "$kind" "$$" >"$cid" ;;
    esac
  fi
case "$*" in *"--network none"*) sleep "${FAKE_SLEEP:-30}" ;; esac
fi
exit 0
FAKE
chmod +x "$fakebin/docker"
FOREIGN=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
DLOG="$T/docker.log"
fakepy() { # <wrapper> <FAKE_CONFLICT text> <FAKE_SLEEP> [env...]: run with a 1 s gate timeout; the record is $DLOG
  : >"$DLOG"; local w="$1" c="$2" sl="$3"; shift 3
  env "$@" PATH="$fakebin:$PATH" FAKE_DOCKER_LOG="$DLOG" FAKE_CONFLICT="$c" FAKE_SLEEP="$sl" IN_PYTHON_TIMEOUT=1 "$w" true >/dev/null 2>&1
}
rms() { grep '^rm ' "$DLOG" | tr '\n' '|'; }
py_cases() { # <wrapper>: prints each broken behaviour; returns 0 when all hold
  local w="$1" bad=0 sync64='^rm -f 0{47}5[0-9a-f]{16}$' run64='^rm -f 0{47}6[0-9a-f]{16}$'
  fakepy "$w" "UV_OFFLINE" 30
  if [[ "$(grep -c '^rm ' "$DLOG")" != 1 ]] || ! grep -Eq "$sync64" "$DLOG"; then echo "gate step never started: only the sync id may be removed: $(rms)"; bad=1; fi
  fakepy "$w" "pip install" 30; if grep -q '^rm ' "$DLOG"; then echo "a sync name conflict removed something: $(rms)"; bad=1; fi
  fakepy "$w" "" 30
  if ! grep -Eq "$sync64" "$DLOG" || ! grep -Eq "$run64" "$DLOG" || grep -Eq '^rm .*in-python' "$DLOG"; then echo "a timed-out gate step: want rm -f of both ids and no name: $(rms)"; bad=1; fi
  fakepy "$w" "" 0
  if ! grep -Eq "$run64" "$DLOG" || grep -Eq '^rm .*in-python' "$DLOG"; then echo "a normal exit: want rm by id, never by name: $(rms)"; bad=1; fi
  fakepy "$w" "" 0 FAKE_FOREIGN="$FOREIGN"; if [[ "$(grep '^rm ' "$DLOG")" == *"$FOREIGN"* ]]; then echo "removed a foreign id a container wrote into a mounted path: $(rms)"; bad=1; fi
  fakepy "$w" "" 0 FAKE_CIDCONTENT=garbage; if grep -q '^rm ' "$DLOG"; then echo "removed something on a garbage cidfile: $(rms)"; bad=1; fi
  fakepy "$w" "" 0 FAKE_CIDCONTENT=two; if grep -q '^rm ' "$DLOG"; then echo "removed something on a two-line cidfile: $(rms)"; bad=1; fi
  return $bad
}
# static rule on the wrapper text: no --cidfile path lies under a directory a -v mounts
cidmount_py() { # <wrapper>: exit 1 and print the offender
  python3 -I -B - "$1" <<'PYX'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
src = set(re.findall(r'-v\s+"?\$\{?(\w+)', t))
cids = re.findall(r'--cidfile\s+"?\$\{?(\w+)', t)
if not cids:
    print("no --cidfile at all"); sys.exit(1)
bad = [c for c in cids if c in src]
if bad:
    print("cidfile under a mounted directory: " + ",".join(bad)); sys.exit(1)
PYX
}
pymut() { # <label> <sed expr> <behavioural|static>
  local NT; NT="$(mktemp -d "$T/notrap.XXXXXX")"; mkdir -p "$NT/gates"; cp "$A/gates/image.lock" "$NT/gates/"; cp -R "$A/ci" "$A/pyproject.toml" "$NT/" 2>/dev/null
  sed "$2" "$A/gates/in-python.sh" >"$NT/gates/in-python.sh"; chmod +x "$NT/gates/in-python.sh"
  if cmp -s "$A/gates/in-python.sh" "$NT/gates/in-python.sh"; then fail "$1" "the mutation did not apply"; return; fi
  if [[ "$3" == static ]]; then
    if cidmount_py "$NT/gates/in-python.sh" >/dev/null; then fail "$1" "stayed green"; else pass "$1"; fi
  elif py_cases "$NT/gates/in-python.sh" >/dev/null; then fail "$1" "stayed green"; else pass "$1"; fi
}
# The behavioural cases (each sleeps through a 1 s gate timeout several times) share only the fake docker: five background jobs, each with its own
# docker.log (DLOG) and its own mutant dir, every rc checked, lines replayed in the original order.
pyjob1() { if o="$(py_cases "$A/gates/in-python.sh")"; then r=0; else r=1; fi; check "in-python.sh: removes only the containers it created, by cidfile id (conflicts, a timeout, a normal exit, a foreign id in a mounted path, garbage and two-line cidfiles)" "$r" "$o" ; }
pyjob2() { pymut "in-python.sh: a trap that removes by name -> RED" 's/docker rm -f "$id"/docker rm -f "$name-run" "$name-sync"/' behavioural; }
pyjob3() { pymut "in-python.sh: no 64-hex check on the cidfile -> RED" 's/\[\[ \$id =~ \^\[0-9a-f\]{64}\$ \]\]/true/' behavioural; }
pyjob4() { pymut "in-python.sh: the cidfiles under the mounted work dir -> RED (behavioural)" 's/\$cidd\/sync\.cid/$work\/sync.cid/g;s/\$cidd\/run\.cid/$work\/run.cid/g' behavioural; }
pyjob5() { pymut "in-python.sh: the cidfiles under the mounted work dir -> RED (static rule)" 's/\$cidd\/sync\.cid/$work\/sync.cid/g;s/\$cidd\/run\.cid/$work\/run.cid/g' static; }
mkdir -p "$T/pyj"
for n in 1 2 3 4 5; do
  ( DLOG="$T/pyj/$n.docker.log"; "pyjob$n"; echo $? >"$T/pyj/$n.rc" ) >"$T/pyj/$n.out" 2>&1 &
done
wait
for n in 1 2 3 4 5; do
  [[ "$(cat "$T/pyj/$n.rc" 2>/dev/null)" == 0 ]] || fail "in-python.sh case job $n did not finish cleanly" "rc=$(cat "$T/pyj/$n.rc" 2>/dev/null)"
  while IFS= read -r line; do
    case "$line" in "ok   "*) ok=$((ok + 1)) ;; "FAIL "*) bad=$((bad + 1)) ;; "skip "*) skipped=$((skipped + 1)) ;; esac
    printf '%s\n' "$line"
  done <"$T/pyj/$n.out"
done
if cidmount_py "$A/gates/in-python.sh" >/dev/null; then pass "in-python.sh: no --cidfile path under a mounted directory"; else fail "in-python.sh: $(cidmount_py "$A/gates/in-python.sh")"; fi

SIGBASE="$T"

# ---- signals: a TERM or INT that reaches the wrapper while its docker client runs must reach the client at once and the container must be
# removed by id. The client runs as a BACKGROUND job the wrapper `wait`s for (a trap cannot run while a FOREGROUND child does: bash would hold
# the signal until the container finished, and a KILL above would orphan it). A fake `docker` on PATH records its calls and the signals it
# receives, hangs on the step FAKE_HANG names (all, the --network none gate step, or the pip/uv sync step), exits FAKE_EXIT on that step when set, ignores TERM when
# FAKE_IGNORE_TERM is set, and dies on `rm -f`; the wrapper is started with SIGINT at its default (a background job would ignore it) and
# only the wrapper is signalled.
SIGW="$SIGBASE/sig"; mkdir -p "$SIGW/bin" "$SIGW/tmp"
cat >"$SIGW/bin/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
if [ "$1" = rm ]; then [ ! -s "$FAKE_PID" ] || kill -9 "$(cat "$FAKE_PID")" 2>/dev/null; exit 0; fi
[ "$1" = run ] || exit 0
cid=""; prev=""
for a in "$@"; do [ "$prev" = --cidfile ] && cid="$a"; prev="$a"; done
n=$(wc -l <"$FAKE_CREATED" 2>/dev/null || echo 0); n=$((n + 1))
id="$(printf '%048x%016x' "$n" "$$")"
[ -z "$cid" ] || { [ ! -e "$cid" ] || exit 125; echo "$id" >"$cid"; }
echo "$id" >>"$FAKE_CREATED"
case "$*" in *waivers.ts*) exit 0 ;; esac
case "$FAKE_HANG:$*" in
  all:*) ;;
  run:*"--network none"*) ;;
  sync:*"pip install"*) ;;
  *) exit 0 ;;
esac
[ -z "${FAKE_EXIT:-}" ] || exit "$FAKE_EXIT"
echo $$ >"$FAKE_PID"
if [ -n "${FAKE_IGNORE_TERM:-}" ]; then trap 'echo TERM >>"$FAKE_SIGLOG"' TERM; else trap 'echo TERM >>"$FAKE_SIGLOG"; exit 143' TERM; fi
trap 'echo INT >>"$FAKE_SIGLOG"; exit 130' INT
while :; do /bin/sleep 0.2; done
FAKE
chmod +x "$SIGW/bin/docker"
# sigrun <wrapper> <signal|none> <watchdog s> <FAKE_HANG all|run|sync> [env...]: start the wrapper, wait until the fake hangs (its pid file), signal ONLY the
# wrapper, wait for it up to the watchdog (then KILL it); sets sig_rc, sig_secs. Logs: $SIGW/log (docker calls), $SIGW/siglog, $SIGW/created
sigrun() {
  local w="$1" sig="$2" dog="${SIGDOG:-$3}" hang="$4" i=0 pid; shift 4
  : >"$SIGW/log"; : >"$SIGW/siglog"; : >"$SIGW/created"; rm -f "$SIGW/pid"
  env "$@" PATH="$SIGW/bin:$PATH" FAKE_DOCKER_LOG="$SIGW/log" FAKE_PID="$SIGW/pid" FAKE_SIGLOG="$SIGW/siglog" FAKE_CREATED="$SIGW/created" FAKE_HANG="$hang" \
    TMPDIR="$SIGW/tmp" python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' "$w" sleep 60 >/dev/null 2>&1 &
  pid=$!
  while [ ! -s "$SIGW/pid" ] && [ "$i" -lt 100 ] && kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.1; i=$((i + 1)); done
  sig_secs=0
  if [ "$sig" != none ]; then
    kill -s "${sig%%+*}" "$pid" 2>/dev/null
    if [[ $sig == *+* ]]; then /bin/sleep 0.5; kill -s "${sig#*+}" "$pid" 2>/dev/null; fi   # "TERM+INT": a second signal while the first is being handled
  fi
  i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt $((dog * 10)) ]; do /bin/sleep 0.1; i=$((i + 1)); done
  sig_secs=$((i / 10)); sig_ds=$i   # tenths of a second from the LAST signal to the exit
  if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; sig_rc=KILLED; wait "$pid" 2>/dev/null; else wait "$pid"; sig_rc=$?; fi
  [ ! -s "$SIGW/pid" ] || kill -9 "$(cat "$SIGW/pid")" 2>/dev/null
  return 0
}
# only ids this run created are removed, by id, and the hanging one is among them
sig_removed_ok() { # <hanging step id line number>
  local want rm_lines
  want="$(sed -n "${1}p" "$SIGW/created")"
  rm_lines="$(grep '^rm ' "$SIGW/log")"
  [ -n "$want" ] && [[ "$rm_lines" == *"rm -f $want"* ]] && [ -z "$(grep '^rm ' "$SIGW/log" | grep -Ev '^rm -f [0-9a-f]{64}$')" ]
}
# sig_suite <label> <wrapper> <FAKE_HANG all|run|sync> <line number of the hanging container in the created list> [env...]
sig_suite() {
  local label="$1" w="$2" hang="$3" ln="$4" out=""; shift 4
  sigrun "$w" TERM 5 "$hang" "$@"
  if [ "$sig_rc" = 143 ] && grep -q '^TERM$' "$SIGW/siglog" && sig_removed_ok "$ln"; then :; else out="$out TERM: rc=$sig_rc siglog=$(tr '\n' ',' <"$SIGW/siglog") rm=$(grep '^rm ' "$SIGW/log" | tr '\n' ',');"; fi
  sigrun "$w" INT 5 "$hang" "$@"
  if [ "$sig_rc" = 130 ] && grep -Eq '^(INT|TERM)$' "$SIGW/siglog" && sig_removed_ok "$ln"; then :; else out="$out INT: rc=$sig_rc siglog=$(tr '\n' ',' <"$SIGW/siglog");"; fi
  sigrun "$w" none 5 "$hang" FAKE_EXIT=7 "$@"
  if [ "$sig_rc" = 7 ]; then :; else out="$out exit code of a failing command: rc=$sig_rc (want 7);"; fi
  if [ -z "$out" ]; then return 0; fi
  echo "$label:$out"; return 1
}
sig_ignore() { # <label> <wrapper> <FAKE_HANG all|run|sync> <line>: a client that ignores TERM is bounded, then the container is removed by id
  sigrun "$2" TERM 20 "$3" FAKE_IGNORE_TERM=1
  if [ "$sig_rc" = 143 ] && [ "$sig_secs" -le 14 ] && sig_removed_ok "$4"; then return 0; fi
  echo "$1: a client that ignores TERM: rc=$sig_rc after ${sig_secs}s rm=$(grep '^rm ' "$SIGW/log" | tr '\n' ',')"; return 1
}
sig_second() { # <label> <wrapper> <FAKE_HANG all|run|sync> <line>: a SECOND signal while the first is being handled (the client ignores TERM, so the first only starts the bounded wait) ends the wrapper at once: 143, container removed by id
  local s out="" want
  for s in TERM+TERM INT+INT TERM+INT; do
    want=143; [[ $s == INT* ]] && want=130   # the code of the FIRST signal, as the jdk and elixir wrappers do
    sigrun "$2" "$s" 5 "$3" FAKE_IGNORE_TERM=1
    if [ "$sig_rc" = "$want" ] && [ "$sig_ds" -le 8 ] && sig_removed_ok "$4"; then :; else out="$out $s: rc=$sig_rc ${sig_ds}ds after the second signal (want $want within 8) rm=$(grep '^rm ' "$SIGW/log" | tr '\n' ',');"; break; fi
  done
  [ -z "$out" ] || { echo "$1:$out"; return 1; }
}

# The seven cases below share nothing but the fake docker (copied per job): each runs in a background subshell with a private SIGW and
# SIGMUTD, its ok/FAIL lines go to its own file, every rc is checked by the replay, and the lines are printed in the original order.
# Every bound (watchdogs, sig_secs, sig_ds) is unchanged; only the sleeps of different cases now overlap.
sigjob1() { if o="$(sig_suite in-python:run "$A/gates/in-python.sh" run 2)"; then pass "in-python.sh: TERM and INT during the gate step reach the client at once (143 / 130, removed by id), a failing command's exit code is kept"; else fail "signals" "$o"; fi; }
sigjob2() { if o="$(sig_suite in-python:sync "$A/gates/in-python.sh" sync 1)"; then pass "in-python.sh: TERM and INT during the sync step reach the client at once (143 / 130, removed by id)"; else fail "signals" "$o"; fi; }
sigjob3() { if o="$(sig_ignore in-python:run "$A/gates/in-python.sh" run 2)"; then pass "in-python.sh: a client that ignores TERM is bounded (143), then removed by id"; else fail "signals" "$o"; fi; }
sigjob4() { if o="$(sig_second in-python:run "$A/gates/in-python.sh" run 2)"; then pass "in-python.sh: a second signal while the first is handled ends it at once with the first signal's code (143 after TERM, 130 after INT; removed by id)"; else fail "signals" "$o"; fi; }
sigmut() { # <label> <sed expr>: a mutated wrapper must make the suite RED
  mkdir -p "$SIGMUTD/gates"; cp "$A/gates/image.lock" "$SIGMUTD/gates/"; cp -R "$A/ci" "$A/pyproject.toml" "$SIGMUTD/" 2>/dev/null
  sed "$2" "$A/gates/in-python.sh" >"$SIGMUTD/gates/in-python.sh"; chmod +x "$SIGMUTD/gates/in-python.sh"
  if cmp -s "$A/gates/in-python.sh" "$SIGMUTD/gates/in-python.sh"; then fail "$1: the mutation did not apply"
  elif SIGDOG=2 sig_suite m "$SIGMUTD/gates/in-python.sh" run 2 >/dev/null; then fail "$1: stayed green"; else pass "$1"; fi
}
sigjob5() { sigmut "in-python.sh: a signal that is not forwarded to the client -> RED" '/kill -s TERM "\$child"/d'; }
sigjob6() { sigmut "in-python.sh: the client back in the foreground -> RED" 's/^run_fg timeout/timeout/'; }
sigjob7() {
  mkdir -p "$SIGMUTD/gates"; cp "$A/gates/image.lock" "$SIGMUTD/gates/"; cp -R "$A/ci" "$A/pyproject.toml" "$SIGMUTD/" 2>/dev/null
  sed '/^  trap "exit \$1" TERM INT/d' "$A/gates/in-python.sh" >"$SIGMUTD/gates/in-python.sh"; chmod +x "$SIGMUTD/gates/in-python.sh"
  if cmp -s "$A/gates/in-python.sh" "$SIGMUTD/gates/in-python.sh"; then fail "in-python.sh: the second-signal mutation did not apply"
  elif SIGDOG=2 sig_second m "$SIGMUTD/gates/in-python.sh" run 2 >/dev/null; then fail "in-python.sh: no immediate exit on a second signal stayed green"; else pass "in-python.sh: no immediate exit on a second signal -> RED"; fi
}
mkdir -p "$T/sigj"
for n in 1 2 3 4 5 6 7; do
  ( SIGW="$SIGBASE/sig$n"; SIGMUTD="$SIGW/mut"; mkdir -p "$SIGW/tmp"; cp -R "$SIGBASE/sig/bin" "$SIGW/bin"
    "sigjob$n"; echo $? >"$T/sigj/$n.rc" ) >"$T/sigj/$n.out" 2>&1 &
done
# the jobs run beside the uv sync + make check-fast below (read-only on $A); sigreplay waits for them before the first mutation
sigreplay() { # wait for the signal jobs (once) and print their lines in order
  [[ -z "${sigreplayed:-}" ]] || return 0; sigreplayed=1
  local n line
wait
  for n in 1 2 3 4 5 6 7; do
    [[ "$(cat "$T/sigj/$n.rc" 2>/dev/null)" == 0 ]] || fail "signal job $n did not finish cleanly" "rc=$(cat "$T/sigj/$n.rc" 2>/dev/null)"
    while IFS= read -r line; do
      case "$line" in "ok   "*) ok=$((ok + 1)) ;; "FAIL "*) bad=$((bad + 1)) ;; "skip "*) skipped=$((skipped + 1)) ;; esac
      printf '%s\n' "$line"
    done <"$T/sigj/$n.out"
  done
}

# ---------------------------------------------------------------- the locked environment
# Offline from the uv cache first; else online, bounded by 60 s. In CI uv must be installed first
# (hash-pinned: pip install --require-hashes -r <module>/template/ci/uv-requirements.txt).
envok=0; envwhy="uv is not installed"
if command -v uv >/dev/null 2>&1; then
  if (cd "$A" && uv sync --locked --offline) >"$T/sync.log" 2>&1; then
    envok=1
  elif command -v timeout >/dev/null 2>&1; then
    if (cd "$A" && timeout 60 uv sync --locked) >"$T/sync-online.log" 2>&1; then
      envok=1
    else
      envwhy="the locked environment cannot be created offline or online within 60 s: $(tail -n 1 "$T/sync-online.log")"
    fi
  else
    envwhy="the locked environment cannot be created offline and there is no timeout(1) for an online try: $(tail -n 1 "$T/sync.log")"
  fi
fi
if [[ $envok == 0 ]]; then
  sigreplay
  skip "assembled make check-fast and the gate mutations" "$envwhy"
else
  out="$(cd "$A" && make check-fast 2>&1)"; rc=$?
  if [[ $rc == 0 && "$out" == *"check-fast: ok"* ]]; then r=0; else r=1; fi; if [[ $r == 0 ]]; then why=""; else
    # name the failing test and the warning: the pytest summary lines, then the last 40 lines
    why="$(grep -E '^(FAILED|ERROR) |Warning|warnings summary' <<<"$out" | head -n 12; tail -n 40 <<<"$out")"
    why="$(tr '\n' '|' <<<"$why")"
  fi
  check "assembled make check-fast is green" "$r" "rc=$rc ${why:-$(tail -n 3 <<<"$out" | tr '\n' '|')}"
  out="$(cd / && make -f "$A/Makefile" lock-check 2>&1)"; rc=$?
  if [[ $rc == 0 && "$out" == *"lock-check: ok"* ]]; then r=0; else r=1; fi; check "make -f <assembled>/Makefile lock-check runs from /" "$r" "rc=$rc $(tail -n 2 <<<"$out" | tr '\n' '|')"
  out="$(cd "$A" && make test-lanes-cover 2>&1)"; rc=$?
  if [[ $rc == 0 && "$out" == *"test-lanes-cover: ok"* ]]; then r=0; else r=1; fi; check "make test-lanes-cover is green on the clean unit" "$r" "rc=$rc $(tail -n 2 <<<"$out" | tr '\n' '|')"

  sigreplay   # the signal cases copy $A/pyproject.toml: finish them before anything below mutates it
  # mutate_cmd <label> <abs file> <append|replace> <old-or-text> <new> <needle> -- <command...>:
  # the file is changed, the command run and the file restored; RED = the command failed AND its
  # output names <needle>.
  mutate_cmd() {
    local label="$1" file="$2" how="$3" old="$4" new="$5" needle="$6" o rc
    shift 7
    cp "$file" "$T/restore.bak"
    python3 -I -B - "$file" "$how" "$old" "$new" <<'PYEOF' || { cp "$T/restore.bak" "$file"; fail "$label" "mutation did not apply"; return; }
import sys

path, how, old, new = sys.argv[1:5]
text = open(path, encoding="utf-8").read()
if how == "append":
    text += old
else:
    if old not in text:
        sys.exit(1)
    text = text.replace(old, new, 1)
open(path, "w", encoding="utf-8").write(text)
PYEOF
    o="$("$@" 2>&1)"; rc=$?
    cp "$T/restore.bak" "$file"
    if [[ $rc != 0 && "$o" == *"$needle"* ]]; then r=0; else r=1; fi; check "$label" "$r" "rc=$rc needle=[$needle] tail=$(tail -n 2 <<<"$o" | tr '\n' '|')"
  }
  mutate_env() { # <label> <file under the unit> <how> <old-or-text> <new> <make target> <needle>
    mutate_cmd "$1" "$A/$2" "$3" "$4" "$5" "$7" -- bash -c 'cd "$1" && make "$2"' _ "$A" "$6"
  }
  mutate_env "domain importing an adapter -> make test-architecture RED (zone direction)" \
    src/ledger_svc/domain/ledger.py append $'\nfrom ledger_svc.adapters.outbound import memory_store\n' "" \
    test-architecture "FAILED tests/architecture/test_boundaries.py::test_domain_imports_only_pure"
  mutate_env "type error injected -> make typecheck RED" \
    src/ledger_svc/platform/clock.py append $'\n_BAD: int = "x"\n' "" typecheck "[assignment]"
  mutate_env "unformatted file -> make check-fast RED at the format step" \
    src/ledger_svc/platform/clock.py append $'\n_X = [\'a\']\n' "" check-fast "would be reformatted"
  mutate_env "dependency in pyproject not in the lock -> make lock-check RED" \
    pyproject.toml replace 'dependencies = []' 'dependencies = ["requests"]' lock-check "uv lock"
  out="$(cd "$A" && make lock-check 2>&1)"; rc=$?
  if [[ $rc == 0 ]]; then r=0; else r=1; fi; check "after the mutations were reverted, lock-check is green again" "$r" "rc=$rc $out"
  # a dependency added to pyproject: a non-lock target FAILS and uv.lock stays byte-identical
  # (without `export UV_LOCKED`, uv re-resolves and rewrites the lock instead)
  mutate_cmd "dependency added to pyproject -> make lint FAILS and uv.lock is byte-identical" \
    "$A/pyproject.toml" replace 'dependencies = []' 'dependencies = ["requests"]' "LOCK-UNCHANGED" -- \
    bash -c 'cd "$1" && cp uv.lock "$2" && b="$(cksum <uv.lock)"; make lint 2>&1; rc=$?; a="$(cksum <uv.lock)"
      if [ "$a" = "$b" ]; then echo LOCK-UNCHANGED; else echo LOCK-REWRITTEN; fi; cp "$2" uv.lock; exit $rc' \
    _ "$A" "$T/lock.bak"
  # a test file outside every lane directory
  printf 'def test_orphan() -> None:\n    raise AssertionError("outside every lane")\n' >"$A/tests/test_orphan.py"
  out="$(cd "$A" && make test-lanes-cover 2>&1)"; rc=$?
  rm -f "$A/tests/test_orphan.py"
  if [[ $rc != 0 && "$out" == *"tests/test_orphan.py::test_orphan"* ]]; then r=0; else r=1; fi
  check "a test outside every lane -> make test-lanes-cover RED and names it" "$r" "rc=$rc $(tail -n 3 <<<"$out" | tr '\n' '|')"
  out="$(cd "$A" && make test-lanes-cover 2>&1)"; rc=$?
  if [[ $rc == 0 ]]; then r=0; else r=1; fi; check "after the orphan is removed, test-lanes-cover is green again" "$r" "rc=$rc"
fi

echo "$ok ok, $bad failed, $skipped skipped"
[[ $bad == 0 ]]
