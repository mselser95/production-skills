#!/usr/bin/env bash
# base-check.sh REF: the check that vouches for a pull request is the BASE's, not the PR's own.
#   The BASE ref's gates/unit-check.sh splits BOTH copies (its own and the PR's) with its own parser (`--split`):
#   exactly one pin table, a strict row grammar, everything else the "rest". Then:
#   - rest(PR) must be byte-identical to rest(base): any change to code, ORIGINS or the parser fails;
#   - table(PR) == table(base): the base's check is run against this tree;
#   - table(PR) != table(base) and rest identical: the moved pins are annotated for a reviewer, and the PR's own
#     check (make preflight) holds the tree to the new table.
#   A copy with a second table, a row outside the grammar, or markers anywhere else fails inside the base's parser.
#   Run it from the unit directory (the workflow does, from the BASE's own copy of this script). A base without the
#   file, or one that predates `--split`, is a first introduction: a notice, nothing to compare.
set -euo pipefail
ref="${1:?usage: base-check.sh BASE_REF}"
unit="$PWD"
prefix="$(git rev-parse --show-prefix)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/base-check.XXXXXX")"; trap 'rm -rf "${tmp:?}"' EXIT
if ! git show "$ref:${prefix}gates/unit-check.sh" >"$tmp/base.sh" 2>/dev/null; then
  echo "::notice::the base ref has no gates/unit-check.sh: first introduction, nothing to compare"; exit 0
fi
if ! grep -q -- '--split' "$tmp/base.sh"; then
  echo "::notice::the base check predates --split: first introduction of this comparison"; exit 0
fi
bash "$tmp/base.sh" --split "$tmp/base.sh" "$tmp/base.rest" "$tmp/base.table" || { echo "::error::the base copy does not parse"; exit 1; }
bash "$tmp/base.sh" --split gates/unit-check.sh "$tmp/pr.rest" "$tmp/pr.table" || { echo "::error::gates/unit-check.sh does not parse as one script plus one pin table"; exit 1; }
if ! cmp -s "$tmp/base.rest" "$tmp/pr.rest"; then
  echo "::error::gates/unit-check.sh changed beyond its pin table: the base ref's check does not vouch for it"; exit 1
fi
if cmp -s "$tmp/base.table" "$tmp/pr.table"; then
  bash "$tmp/base.sh" "$unit"; exit $?
fi
echo "::warning::gates/unit-check.sh: only the pin table moved; these pins need an approving review:"
diff "$tmp/base.table" "$tmp/pr.table" | sed -n 's/^[<>] /::warning::pin /p' || true
exit 0
