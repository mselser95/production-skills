#!/usr/bin/env bash
# base-check.sh REF: the check that vouches for a pull request is the BASE's, not the PR's own.
#   - the base ref's gates/unit-check.sh, byte for byte, is run against this tree when the PR leaves it unchanged;
#   - when the PR changed it ONLY inside its pin table, the moved pins are printed as annotations (a reviewer must
#     approve them: CODEOWNERS on gates/, the workflow and image.lock; that part is a repository setting);
#   - any other change to the check fails: the base ref's check does not vouch for a new check.
#   Run it from the unit directory (the workflow does, from the BASE's own copy of this script). A base without the
#   file is a first introduction: a notice, nothing to compare.
set -euo pipefail
ref="${1:?usage: base-check.sh BASE_REF}"
unit="$PWD"
prefix="$(git rev-parse --show-prefix)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
if ! git show "$ref:${prefix}gates/unit-check.sh" >"$tmp/base.sh" 2>/dev/null; then
  echo "::notice::the base ref has no gates/unit-check.sh: first introduction, nothing to compare"; exit 0
fi
table() { sed -n '/^# BEGIN PINS$/,/^# END PINS$/p' "$1"; }
body() { sed '/^# BEGIN PINS$/,/^# END PINS$/d' "$1"; }
if cmp -s "$tmp/base.sh" gates/unit-check.sh; then
  bash "$tmp/base.sh" "$unit"; exit $?
fi
if cmp -s <(body "$tmp/base.sh") <(body gates/unit-check.sh); then
  echo "::warning::gates/unit-check.sh: only the pin table moved; these pins need an approving review:"
  diff <(table "$tmp/base.sh") <(table gates/unit-check.sh) | sed -n 's/^[<>] /::warning::pin /p' || true
  exit 0
fi
echo "::error::gates/unit-check.sh changed beyond its pin table: the base ref's check does not vouch for it"
exit 1
