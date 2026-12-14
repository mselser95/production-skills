#!/usr/bin/env bash
# actionlint-fitness.sh -- lint this repo's own workflows with a PINNED actionlint,
# INCLUDING shellcheck over every `run:` script, so a SC2016 in a workflow is red in
# `make check-fast` and not first discovered when GitHub runs the file.
#
# WHY. A generated repo edits its own .github/workflows/*.yaml. Without this gate the
# only linter of those edits is the template's own CI, which never sees them: a
# `run:` with `echo '$HOME'` (SC2016) reached GitHub and broke CI there. actionlint
# runs shellcheck on `run:` only when shellcheck is on PATH, so a missing shellcheck
# is a silent hole and is refused the same way a missing actionlint is.
#
# INSTALL. `go install github.com/rhysd/actionlint/cmd/actionlint@v$PIN` (through
# scripts/retry.sh, as the template installs its other pinned tools) into
# $PROD_TOOLS_DIR/actionlint-$PIN/ (default ~/.cache/prod-tools): keyed by version,
# so a bump installs afresh and a repeat run is a cache hit. The built binary must
# report exactly v$PIN.
#
# FAILS CLOSED when CI is set (GitHub Actions sets CI=true): no tool, no shellcheck,
# a wrong version, no workflow files, or any finding -> exit 1. OUTSIDE CI an install that
# cannot reach the proxy, or a missing shellcheck, is a LOUD, labelled skip (exit 0,
# "actionlint-fitness: SKIPPED" on stderr), never a silent pass: CI is the backstop.
#
# Only the "runner label is unknown" rule is ignored (self-hosted labels), as
# verify-standard's workflow-definitions-valid row does.
#
#   actionlint-fitness.sh            lint .github/workflows/*.y*ml
#   actionlint-fitness.sh dir [...]  lint *.y*ml under those dirs
set -euo pipefail

PIN=1.7.12
here=$(cd "$(dirname "$0")" && pwd)
dirs=("$@")
[[ ${#dirs[@]} -gt 0 ]] || dirs=(.github/workflows)

files=()
for d in "${dirs[@]}"; do
  [[ -d "$d" ]] || continue
  for f in "$d"/*.yaml "$d"/*.yml; do [[ -f "$f" ]] && files+=("$f"); done
done
if [[ ${#files[@]} -eq 0 ]]; then
  printf 'actionlint-fitness: no workflow files under %s -- a lint of nothing is not a clean lint.\n' "${dirs[*]}" >&2
  exit 1
fi

in_ci=0; [[ -n "${CI:-}" && "${CI:-}" != "false" ]] && in_ci=1
# unavailable <reason>: CI -> FAIL; local -> loud skip.
unavailable() {
  if (( in_ci )); then
    printf 'actionlint-fitness: FAIL (CI): %s -- the workflows are UNLINTED and this gate fails closed.\n' "$1" >&2
    exit 1
  fi
  printf '\n!! actionlint-fitness: SKIPPED (not in CI): %s\n!! the workflows were NOT linted here; CI will refuse them if they are wrong.\n\n' "$1" >&2
  exit 0
}

command -v shellcheck >/dev/null 2>&1 || unavailable "shellcheck is not on PATH, so actionlint cannot lint run: scripts (SC2016 and friends would pass unseen)"

tools="${PROD_TOOLS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/prod-tools}/actionlint-$PIN"
bin="$tools/actionlint"
version_ok() { [[ -x "$bin" && "$("$bin" -version 2>/dev/null | head -n1)" == "v$PIN" ]]; }
if ! version_ok; then
  rm -f "$bin"
  command -v go >/dev/null 2>&1 || unavailable "go is not on PATH, cannot install actionlint@v$PIN"
  mkdir -p "$tools" 2>/dev/null || unavailable "cannot create $tools"
  if ! GOBIN="$tools" bash "$here/retry.sh" go install "github.com/rhysd/actionlint/cmd/actionlint@v$PIN" >&2; then
    unavailable "go install actionlint@v$PIN failed (offline or proxy down)"
  fi
  version_ok || unavailable "installed actionlint does not report version $PIN"
fi

rc=0
out=$("$bin" -ignore 'label ".+" is unknown' ${files[@]+"${files[@]}"} 2>&1) || rc=$?
if (( rc != 0 )); then
  printf '%s\n' "$out" | head -n 40 >&2
  printf 'actionlint-fitness: FAIL: actionlint v%s (with shellcheck) found problems in %d workflow file(s).\n' "$PIN" "${#files[@]}" >&2
  exit 1
fi
printf 'actionlint-fitness: ok -- actionlint v%s + shellcheck clean on %d workflow file(s)\n' "$PIN" "${#files[@]}"
