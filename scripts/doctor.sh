#!/usr/bin/env bash
# doctor.sh -- `make doctor`: READ-ONLY check of this machine against what the repo's gates and the pre-push guard need.
# WHY: on 2026-12-12 pushes from a Mac were blocked again and again by environment gaps, each found the hard way: PyYAML missing
# (and PYTHONPATH is ignored by `python3 -I`: a venv on PATH is required), no shellcheck/actionlint/strace, docker present (a
# registration-parity suite skips), BSD userland, an idle ssh dropping a long guard push, hooks not installed.
# One line per item: `OK|MISSING|WARN  name -- detail [; fix: <exact command>]`. It never installs, writes or prints a token.
# REQUIRED (MISSING -> exit 1): python3 + PyYAML under `-I`, shellcheck, actionlint and gitleaks at the CI pins, go >= go.mod, hooks.
# INFORMATIONAL (WARN at most): docker, strace, BSD vs GNU userland, gh auth, ssh keepalive.
# Pins are READ from the CI workflow, so they cannot drift from it. Env (selftest seams): DOCTOR_ROOT (repo), DOCTOR_WORKFLOW, DOCTOR_GOMOD.
set -uo pipefail
root="${DOCTOR_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
wf="${DOCTOR_WORKFLOW:-$root/.github/workflows/pr.yaml}"
gomod="${DOCTOR_GOMOD:-$root/prod-new/template/go.mod}"
missing=0
row() { # status name detail [fix]
  printf '%-8s %-14s -- %s%s\n' "$1" "$2" "$3" "${4:+ ; fix: $4}"
  [[ "$1" == MISSING ]] && missing=$((missing+1)); return 0
}
have() { command -v "$1" >/dev/null 2>&1; }
pin() { # pin <regex-with-one-group> : first match in the workflow
  [[ -f "$wf" ]] && sed -n "s/.*$1.*/\1/p" "$wf" | head -1
}
vge() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$2" ]]; } # vge have want : have >= want

# python3 + PyYAML under -I
if ! have python3; then row MISSING python3 "not on PATH" "install python3 (brew install python)"
elif python3 -I -c 'import yaml' >/dev/null 2>&1; then row OK pyyaml "python3 -I can import yaml ($(command -v python3))"
else row MISSING pyyaml "python3 -I cannot import yaml (PYTHONPATH is ignored by -I: a venv on PATH is required)" \
  'python3 -m venv ~/.venvs/prodskills && ~/.venvs/prodskills/bin/pip -q install pyyaml && export PATH=$HOME/.venvs/prodskills/bin:$PATH'; fi

# the linter: shellcheck on PATH
if have shellcheck; then row OK shellcheck "$(shellcheck --version 2>/dev/null | sed -n 's/^version: //p')"
else row MISSING shellcheck "not on PATH" "brew install shellcheck  (or apt-get install shellcheck)"; fi

# actionlint / gitleaks at the CI pin
al_want=$(pin 'actionlint@v\([0-9][0-9.]*\)'); gl_want=$(pin 'gitleaks\/v8@v\([0-9][0-9.]*\)')
if [[ -z "$al_want" ]]; then row WARN actionlint "no pin found in ${wf#"$root"/}"; 
elif ! have actionlint; then row MISSING actionlint "not on PATH (CI pin $al_want)" "go install github.com/rhysd/actionlint/cmd/actionlint@v$al_want"
else al_got=$(actionlint -version 2>/dev/null | head -1)
  if [[ "$al_got" == "$al_want" ]]; then row OK actionlint "$al_got (CI pin)"
  else row MISSING actionlint "found ${al_got:-unknown}, CI pins $al_want" "go install github.com/rhysd/actionlint/cmd/actionlint@v$al_want"; fi; fi
if [[ -z "$gl_want" ]]; then row WARN gitleaks "no pin found in ${wf#"$root"/}"
elif ! have gitleaks; then row MISSING gitleaks "not on PATH (CI pin $gl_want)" "go install github.com/zricethezav/gitleaks/v8@v$gl_want"
else gl_got=$(gitleaks version 2>/dev/null | head -1 | sed 's/^v//')
  if [[ "$gl_got" == "$gl_want" ]]; then row OK gitleaks "$gl_got (CI pin)"
  else row MISSING gitleaks "found ${gl_got:-unknown}, CI pins $gl_want" "go install github.com/zricethezav/gitleaks/v8@v$gl_want  (put \$(go env GOPATH)/bin first on PATH)"; fi; fi

# go vs go.mod
if [[ ! -f "$gomod" ]]; then row WARN go "no go.mod at ${gomod#"$root"/}"
else gm_want=$(sed -n 's/^go \([0-9][0-9.]*\).*/\1/p' "$gomod" | head -1)
  if ! have go; then row MISSING go "not on PATH (go.mod wants $gm_want)" "brew install go  (go.mod: ${gomod#"$root"/})"
  else go_got=$(go version 2>/dev/null | sed -n 's/.* go\([0-9][0-9.]*\).*/\1/p' | head -1)
    if vge "$go_got" "$gm_want"; then row OK go "go$go_got >= go.mod $gm_want"
    else row MISSING go "go$go_got < go.mod $gm_want" "install go >= $gm_want (brew upgrade go)"; fi; fi; fi

# hooks
if ! git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then row WARN hooks "not a git checkout"
else hp=$(git -C "$root" config --get core.hooksPath || true)
  if [[ "$hp" == ".githooks" || "$hp" == "$root/.githooks" ]] && [[ -x "$root/.githooks/pre-push" && -x "$root/.githooks/pre-commit" ]]; then
    row OK hooks "core.hooksPath=$hp, pre-commit + pre-push executable"
  else row MISSING hooks "core.hooksPath is '${hp:-<unset>}': no pre-push guard in this clone" "make hooks"; fi; fi

# informational
if have docker; then row WARN docker "present: the registration-parity suite SKIPs when docker is present (CI has none); other suites may use it"
else row OK docker "absent: no docker-dependent suite runs or skips here"; fi
if have strace; then row OK strace "present: suite-inputs-check (runs suites under strace) can run here"
else row WARN strace "absent: suite-inputs-check and other strace suites run only on Linux CI" "apt-get install strace (Linux only; no macOS equivalent)"; fi
if sed --version >/dev/null 2>&1; then row OK userland "GNU sed: GNU userland"
else row WARN userland "BSD userland (sed/date/xargs differ): a script that passes here can fail on Linux CI; portability gates are in the pre-push guard" "brew install coreutils gnu-sed findutils  (optional; gnubin first on PATH)"; fi
if ! have gh; then row WARN gh "GitHub CLI absent: scripts/ci-status.sh cannot read CI" "brew install gh && gh auth login"
elif gh auth status >/dev/null 2>&1; then row OK gh "authenticated (token not shown)"
else row WARN gh "not authenticated: scripts/ci-status.sh cannot read CI" "gh auth login"; fi
if [[ "${GIT_SSH_COMMAND:-}" == *ServerAliveInterval* ]]; then row OK ssh-keepalive "GIT_SSH_COMMAND sets ServerAliveInterval"
else row WARN ssh-keepalive "an idle ssh drops after ~4 min during a long pre-push guard run" 'GIT_SSH_COMMAND="ssh -o ServerAliveInterval=20" git push ...'; fi

if (( missing > 0 )); then echo "doctor: $missing REQUIRED item(s) MISSING"; exit 1; fi
echo "doctor: all required items present"
