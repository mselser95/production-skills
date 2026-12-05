#!/usr/bin/env bash
# controls/mutate.sh <name> -- one control per gate batch 5 added. Needs PNM_TREE: the GENERATED, installed repo
# (a git repo with one commit on `main`). For the named gate it (1) runs the gate on the untouched tree and
# requires GREEN (otherwise a RED later proves nothing), (2) applies the mutation and ASSERTS it changed the tree,
# (3) runs the same gate again.
# Exit: 1 = the gate went RED after the mutation (the control worked; the line "GATE RED: <gate>" names it);
#       0 = the gate stayed green (the gate is vacuous); 2 = setup problem (unknown control, baseline red,
#       mutation not applied).
set -uo pipefail
name="${1:-}"
tree="${PNM_TREE:-}"
[[ -n "$tree" && -d "$tree/.git" ]] || { echo "mutate: PNM_TREE must be the generated git tree" >&2; exit 2; }
cd "$tree" || exit 2
scratch="$(mktemp -d "${TMPDIR:-/tmp}/pnm-mutate.XXXXXX")" || exit 2
trap 'rm -rf -- "$scratch"' EXIT
export NO_COLOR=1 FORCE_COLOR=0

gate_story()     { pnpm --filter @demo/ui exec vitest run test/story-coverage.test.ts; }
gate_contrast()  { pnpm --filter @demo/tokens exec vitest run test/contrast.test.ts; }
gate_flows()     { pnpm --filter @demo/web run flows:check; }
gate_changeset() { make changeset-check BASE=main; }

# changed <file>...: true when the working tree or HEAD differs from `main` in any of them
changed() { ! git diff --quiet main -- "$@" || [[ -n "$(git ls-files --others --exclude-standard -- "$@")" ]]; }

case "$name" in
  story-coverage)
    want='Badge is exported from src/index.ts and has no test/rows/Badge.rows.tsx'; gate=story-coverage; run=gate_story; target=packages/ui/test/rows/Badge.rows.tsx
    mutate() { rm -- "$target"; }
    ;;
  foundations-contrast)
    want='color\.border\.strong on .* is [0-9.]+:1'; gate=foundations-contrast; run=gate_contrast; target=packages/tokens/src/json/color.semantic.json
    # color.border.strong (pair: on surface.page, min 3:1) is pointed at a near-white palette step
    mutate() { python3 -I - "$target" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
i = s.index('"border": {')
j = s.index('"strong": {', i)
old = '{palette.neutral.600}'
k = s.index(old, j)
open(p, "w", encoding="utf-8").write(s[:k] + '{palette.neutral.100}' + s[k + len(old):])
PY
    }
    ;;
  spec-flows)
    want='flow F99 is in the spec and not in flows.yaml'; gate=spec-flows; run=gate_flows; target=apps/web/acceptance/account-summary.yaml
    # the spec's F1 flow takes an id that e2e/flows.yaml does not carry
    mutate() { python3 -I - "$target" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = "flows:\n  - id: F1\n"
if s.count(old) != 1:
    sys.exit("anchor not found")
open(p, "w", encoding="utf-8").write(s.replace(old, "flows:\n  - id: F99\n"))
PY
    }
    ;;
  changeset)
    want='FAIL package @demo/format: .* changed and no changeset names it'; gate=changeset; run=gate_changeset; target=packages/format/src
    # a source change in packages/format (a private package: the checker checks private packages too), committed on a branch off main, with no .changeset naming it
    mutate() {
      git checkout -q -b control-change || return 1
      local f
      f="$(find packages/format/src -type f -name '*.ts' ! -name '*.test.ts' | sort | head -n 1)"
      [[ -n "$f" ]] || return 1
      printf '\n// control: a change with no changeset\n' >>"$f" && git add -- "$f" && git commit -q -m "control: src change"
    }
    ;;
  *) echo "mutate: unknown control '$name' (story-coverage | foundations-contrast | spec-flows | changeset)" >&2; exit 2 ;;
esac

echo "-- $gate: baseline (must be green)"
"$run" >"$scratch/base.log" 2>&1 || { tail -n 20 "$scratch/base.log"; echo "mutate: baseline of $gate is RED; the control would prove nothing" >&2; exit 2; }
echo "   green"

mutate || { echo "mutate: the $gate mutation failed to run" >&2; exit 2; }
if [[ "$name" == changeset ]]; then
  [[ "$(git rev-parse HEAD)" != "$(git rev-parse main)" ]] || { echo "mutate: the $gate mutation left HEAD on main" >&2; exit 2; }
else
  changed "$target" || { echo "mutate: the $gate mutation did not change $target" >&2; exit 2; }
fi
echo "-- $gate: mutation applied to $target; re-running the gate"

log="$scratch/gate.log"
if "$run" >"$log" 2>&1; then
  tail -n 10 "$log"
  echo "GATE STAYED GREEN: $gate did not notice the mutation" >&2
  exit 0
fi
tail -n 12 "$log" | sed 's/^/   /'
# RED is only evidence when it is THIS gate's own finding: a crash, an import error or a missing tool also exits non-zero.
if grep -Eq -- "$want" "$log"; then
  echo "MATCHED: $(grep -Em1 -- "$want" "$log" | sed 's/^[[:space:]]*//' | cut -c1-200)"
  echo "GATE RED: $gate"
  exit 1
fi
echo "CONTROL INVALID: $gate exited non-zero but never printed its own message /$want/ (a crash, not the gate)" >&2
exit 2
