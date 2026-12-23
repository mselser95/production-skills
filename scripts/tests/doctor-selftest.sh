#!/usr/bin/env bash
# doctor-selftest.sh -- `make doctor` (scripts/doctor.sh) reports each environment item present and missing, names the exact fix, and exits non-zero iff a REQUIRED item is missing.
# provenance: candidate; ttl: 2027-03-13; pinning: true
# Hermetic: a fake PATH made of stub tools plus symlinks to the few real tools doctor itself needs (sed sort head git), a scratch git repo
# as DOCTOR_ROOT, and a fixture workflow + go.mod carrying the pins. Nothing is installed, nothing outside the scratch dir is touched.
# DOCTOR_SCRIPT=<path> runs the same cases against a mutant copy (the mutation proofs are in notes/cycles/2026-12-13-make-doctor.md).
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
doc="${DOCTOR_SCRIPT:-$root/scripts/doctor.sh}"
S=$(mktemp -d "${TMPDIR:-/tmp}/doctor-selftest.XXXXXX"); trap 'rm -rf "$S"' EXIT
fails=0; cases=0; bad() { echo "doctor-selftest: FAIL -- $*" >&2; fails=$((fails+1)); }
realsed=$(command -v sed)
core="$S/core"; mkdir -p "$core"
for t in sort head git bash dirname; do ln -s "$(command -v "$t")" "$core/$t"; done
printf '#!/bin/sh\nif [ "$1" = --version ]; then [ "${FAKE_GNU:-}" = 1 ] && exit 0; exit 1; fi\nexec %s "$@"\n' "$realsed" >"$core/sed"
chmod +x "$core/sed"
repo="$S/repo"; mkdir -p "$repo/.github/workflows" "$repo/.githooks" "$repo/prod-new/template"
git -C "$repo" init -q
cat >"$repo/.github/workflows/pr.yaml" <<'Y'
      run: |
          go install github.com/rhysd/actionlint/cmd/actionlint@v1.7.7
          go install github.com/zricethezav/gitleaks/v8@v8.21.2
Y
printf 'module x\n\ngo 1.26.12\n' >"$repo/prod-new/template/go.mod"
stub() { printf '#!/bin/sh\n%s\n' "$2" >"$S/bin/$1"; chmod +x "$S/bin/$1"; }
mkbin() { # all-present stubs; cases delete or alter one
  rm -rf "${S:?}/bin"; mkdir -p "$S/bin"
  stub python3 '[ "$1" = -I ] && [ "${FAKE_YAML:-1}" != 1 ] && exit 1; exit 0'
  stub shellcheck 'echo "version: 0.11.0"'
  stub actionlint 'echo "${FAKE_AL:-1.7.7}"'
  stub gitleaks 'echo "${FAKE_GL:-8.21.2}"'
  stub go 'echo "go version go${FAKE_GO:-1.26.12} darwin/arm64"'
  stub docker 'exit 0'; stub strace 'exit 0'
  stub gh '[ "${FAKE_GH:-1}" = 1 ]'
  git -C "$repo" config core.hooksPath .githooks
  for h in pre-commit pre-push; do printf '#!/bin/sh\n' >"$repo/.githooks/$h"; chmod +x "$repo/.githooks/$h"; done
}
run() { # run [VAR=val ...] : out in $S/out, rc in $rc
  env -i HOME="$S" PATH="$S/bin:$core" DOCTOR_ROOT="$repo" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null "$@" bash "$doc" >"$S/out" 2>&1; rc=$?; }
line() { grep "^$1 " "$S/out" 2>/dev/null | head -1; }
expect() { # expect <label> <status> <item> [fix-substring]
  cases=$((cases+1))
  local l; l=$(grep -E "^[A-Z]+ +$3 " "$S/out" | head -1)
  [[ "$l" == "$2 "* ]] || bad "$1: item $3 wanted $2, got: ${l:-<no line>}"
  [[ -z "${4:-}" || "$l" == *"$4"* ]] || bad "$1: item $3 line lacks fix '$4': $l"
}

mkbin; run FAKE_GNU=1 FAKE_AL=1.7.7
[[ $rc -eq 0 ]] || bad "all present: rc=$rc, wanted 0: $(cat "$S/out")"
for i in pyyaml shellcheck actionlint gitleaks go hooks strace gh userland; do expect "all present" OK "$i"; done
expect "all present" WARN docker; expect "all present" WARN ssh-keepalive 'ServerAliveInterval=20'
run FAKE_GNU=1 GIT_SSH_COMMAND='ssh -o ServerAliveInterval=20'; expect "keepalive set" OK ssh-keepalive

# each REQUIRED item missing or wrong -> MISSING + its fix + rc 1
req() { # req <label> <item> <fix-substring> <mutate-cmd...>   (mutate runs in mkbin'd state; extra env via REQENV)
  local label=$1 item=$2 fix=$3; shift 3
  mkbin; "$@"; run ${REQENV:-FAKE_GNU=1}
  expect "$label" MISSING "$item" "$fix"
  [[ $rc -eq 1 ]] || bad "$label: rc=$rc, wanted 1"
  for o in $(grep -E '^MISSING' "$S/out" | awk '{print $2}'); do [[ "$o" == "$item" ]] || bad "$label: unrelated item $o also MISSING"; done
}
REQENV='FAKE_GNU=1 FAKE_YAML=0'; req "no PyYAML under -I" pyyaml 'python3 -m venv' :
REQENV=;                  req "no python3" python3 'install python3' rm "$S/bin/python3"
REQENV=;                  req "no shellcheck" shellcheck 'brew install shellcheck' rm "$S/bin/shellcheck"
REQENV=;                  req "no actionlint" actionlint 'actionlint@v1.7.7' rm "$S/bin/actionlint"
REQENV='FAKE_GNU=1 FAKE_AL=1.7.6'; req "actionlint wrong version" actionlint '@v1.7.7' :
REQENV=;                  req "no gitleaks" gitleaks 'gitleaks/v8@v8.21.2' rm "$S/bin/gitleaks"
REQENV='FAKE_GNU=1 FAKE_GL=8.30.1'; req "gitleaks wrong version" gitleaks '@v8.21.2' :
REQENV=;                  req "no go" go 'go.mod' rm "$S/bin/go"
REQENV='FAKE_GNU=1 FAKE_GO=1.26.5'; req "go older than go.mod" go '1.26.12' :
REQENV=;                  req "hooks not installed" hooks 'make hooks' git -C "$repo" config --unset core.hooksPath
REQENV=;                  req "pre-push not executable" hooks 'make hooks' chmod -x "$repo/.githooks/pre-push"

# informational items never fail the run
mkbin; rm "$S/bin/docker" "$S/bin/strace" "$S/bin/gh"; run
[[ $rc -eq 0 ]] || bad "informational absent: rc=$rc, wanted 0 (userland BSD/GNU, docker, strace, gh are not required)"
expect "info absent" OK docker; expect "info absent" WARN strace 'apt-get install strace'; expect "info absent" WARN gh 'brew install gh'
mkbin; run FAKE_GH=0; expect "gh unauthenticated" WARN gh 'gh auth login'
mkbin; run FAKE_GNU=0; expect "BSD userland" WARN userland 'gnu-sed'

# read-only: the run changed nothing in the repo
[[ -z "$(git -C "$repo" status --porcelain)" || "$(git -C "$repo" status --porcelain)" == "?? "* ]] || bad "doctor modified the repo"
# --- MUTATION PROOFS (p744): one planted change per COPY of doctor.sh, each copy inside its own fresh root (<S>/m-<name>.XXXXXX).
# The anchor must hit exactly once, the mutant must differ from the original and PARSE; with shellcheck absent the real gate must give
# EXACTLY <real-want> and the mutant EXACTLY <mut-want> ("rc|shellcheck status|last line"). A crash or a neuter is never RED.
dprobe() { # gate-copy -> "rc|status of the shellcheck row|last line"
  local doc="$1" rc l; mkbin; rm "$S/bin/shellcheck"; run FAKE_GNU=1
  l=$(grep -E '^[A-Z]+ +shellcheck ' "$S/out" | awk '{print $1}')
  printf '%s|%s|%s' "$rc" "$l" "$(tail -n 1 "$S/out")"
}
mutant() { # name anchor replacement real-want mut-want
  cases=$((cases+1))
  local md r m caught=0; md="$(mktemp -d "$S/m-$1.XXXXXX")" || { fails=$((fails+1)); return 1; }
  cp "$doc" "$md/real.sh"
  if ! OLD="$2" NEW="$3" SRC="$md/real.sh" OUT="$md/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || [[ ! -s "$md/mut.sh" ]] || cmp -s "$md/real.sh" "$md/mut.sh"; then
    echo "  FAIL [mutation $1]: anchor not found exactly once, or the mutant is empty or identical to the original" >&2; fails=$((fails+1)); return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/mut.sh" 2>/dev/null; then echo "  FAIL [mutation $1]: the mutant does not parse" >&2; fails=$((fails+1)); return 0; fi
  r="$(dprobe "$md/real.sh")"; m="$(dprobe "$md/mut.sh")"
  if [[ "$r" == "$4" && "$m" == "$5" ]]; then caught=1; fi
  if (( caught )); then echo "MUTATION-RED: $1"
  else echo "  FAIL [mutation $1 not RED]: real='$r' want '$4'; mutant='$m' want '$5'" >&2; fails=$((fails+1)); fi
}
# every mutant is also run as a CRASH (a syntax error planted after its replacement) and as a NEUTER (replacement == original); neither may print MUTATION-RED
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n@@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"; cases=$((cases+1))
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || bad "mutation $1: the CRASH proof was not refused: ${o:0:200}"
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"; cases=$((cases+1))
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || bad "mutation $1: the NEUTER proof was not refused: ${o:0:200}"
}
# 1. a MISSING row no longer counts -> a required item missing leaves the run green ("all required items present")
mcase missing-not-counted 'missing=$((missing+1))' 'missing=$((missing+0))' \
  '1|MISSING|doctor: 1 REQUIRED item(s) MISSING' '0|MISSING|doctor: all required items present'
# 2. the exit on a missing required item is 0 -> the verdict line is printed but make doctor passes
mcase missing-exit-zero 'MISSING"; exit 1; fi' 'MISSING"; exit 0; fi' \
  '1|MISSING|doctor: 1 REQUIRED item(s) MISSING' '0|MISSING|doctor: 1 REQUIRED item(s) MISSING'
# 3. an absent shellcheck is reported WARN, not MISSING -> a required item is demoted to informational
mcase shellcheck-demoted 'row MISSING shellcheck' 'row WARN shellcheck' \
  '1|MISSING|doctor: 1 REQUIRED item(s) MISSING' '0|WARN|doctor: all required items present'

if (( fails )); then echo "doctor-selftest: $fails FAIL"; exit 1; fi
echo "doctor-selftest: $cases ok (every required item missing/wrong -> MISSING + fix + rc 1; present -> OK; informational never fail)"
