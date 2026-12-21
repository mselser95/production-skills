#!/usr/bin/env bash
# service-node-live.sh: NOT in the hermetic selftest (docker + registry network). Runs, in the pinned
# Node image: check-fast-equivalent gates on the real template, the live server run (/healthz,
# /metrics, SIGTERM drain), then four mutants that must each go RED: a boundary violation, a lint
# violation, a type error, and a metric missing from the contract.   usage: service-node-live.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
t="$here/template"
work="$(mktemp -d "${TMPDIR:-/tmp}/service-node-live.XXXXXX")"; trap 'rm -rf "$work"' EXIT
export IN_NODE_NAME="${IN_NODE_NAME:-sn-live}" IN_NODE_TIMEOUT=150
green() { "$t/gates/in-node.sh" sh -c "pnpm install --frozen-lockfile --ignore-scripts --ignore-pnpmfile --reporter=silent && $1" >"$work/out" 2>&1; }
echo "== green: check, native-run, live"
green "pnpm run check && node gates/native-run.mjs && pnpm install --frozen-lockfile --prod --ignore-scripts --ignore-pnpmfile --reporter=silent && node gates/live.mjs" \
  && tail -n 14 "$work/out" || { tail -n 40 "$work/out"; exit 1; }
mutant() { # name file-to-append-or-sub command
  rm -rf "$work/u"; mkdir "$work/u"; (cd "$t" && tar --exclude=node_modules -cf - .) | (cd "$work/u" && tar -mxf -)
  case "$2" in
    new:*) printf '%s\n' "$4" >"$work/u/${2#new:}" ;;
    sed:*) f="${2#sed:}"; sed -e "$4" "$work/u/$f" >"$work/u/.t" && mv "$work/u/.t" "$work/u/$f" ;;
  esac
  if "$work/u/gates/in-node.sh" sh -c "pnpm install --frozen-lockfile --ignore-scripts --ignore-pnpmfile --reporter=silent && $3" >"$work/mout" 2>&1; then
    echo "GREEN (BAD) $1"; return 1
  else echo "RED  $1: $(sed 's/\x1b\[[0-9;]*m//g' "$work/mout" | grep -m1 -E "error|FAIL|violation|Error" | cut -c1-140)"; fi
}
rc=0
mutant "boundary: domain imports an adapter" new:src/domain/bad.ts "pnpm run architecture" 'import { MemoryStore } from "../adapters/outbound/memoryStore.ts";
export const bad = MemoryStore;' || rc=1
mutant "lint: non-null assertion and floating promise" new:src/platform/lintbad.ts "pnpm run lint" 'export const f = (x: string | undefined): string => x!;
export const g = async (): Promise<void> => undefined;
g();' || rc=1
mutant "type: string assigned to number" new:src/platform/typebad.ts "pnpm run typecheck" 'export const n: number = "not a number";' || rc=1
mutant "contract: a metric emitted but missing from the yaml" sed:observability/emitted-metrics.yaml "pnpm exec vitest run tests/contract" '/^- name: svc_ledger_balance_minor/,$d' || rc=1
[ $rc -eq 0 ] && echo "service-node-live: ok (4/4 mutants RED)" || echo "service-node-live: FAIL"
exit $rc
