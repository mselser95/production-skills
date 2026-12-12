#!/usr/bin/env bash
# hooks-installed-check.sh -- `make check-fast` FAILS in a clone where the repo's git hooks are not installed.
# WHY: the pre-push guard (.githooks/pre-push, scripts/prepush-guard.sh) only protects a clone that points core.hooksPath at .githooks;
# on 2026-12-12 master went red four times from pushes that no local check had seen. A guard nobody installs is not a guard.
# Fix: `make hooks`. Skipped (and says so) under CI: a CI checkout never pushes. Exit 0 installed (or CI), 1 not installed.
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2
if [[ -n "${CI:-}${GITHUB_ACTIONS:-}" ]]; then echo "hooks-installed: skipped under CI (a CI checkout does not push)"; exit 0; fi
git rev-parse --git-dir >/dev/null 2>&1 || { echo "hooks-installed: not a git checkout -- nothing to install into (skipped)"; exit 0; }
hp=$(git config --get core.hooksPath || true)
want=$(pwd -P)/.githooks
got=""
if [[ -n "$hp" ]]; then case "$hp" in /*) got=$(cd "$hp" 2>/dev/null && pwd -P) ;; *) got=$(cd "$hp" 2>/dev/null && pwd -P) ;; esac; fi
if [[ "$got" != "$want" ]]; then
  echo "hooks-installed: FAIL core.hooksPath is '${hp:-<unset>}', not .githooks: this clone has no pre-push guard. Run: make hooks" >&2; exit 1
fi
for h in pre-commit pre-push; do
  [[ -x ".githooks/$h" ]] || { echo "hooks-installed: FAIL .githooks/$h is missing or not executable. Run: make hooks" >&2; exit 1; }
done
echo "hooks-installed: ok (core.hooksPath=$hp, pre-commit + pre-push executable)"
