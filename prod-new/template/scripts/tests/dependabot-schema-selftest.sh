#!/usr/bin/env bash
# dependabot-schema-selftest.sh -- prove the vendored-schema validation inside
# scripts/dependabot-coverage-fitness.sh can FAIL: the real gate against crafted
# dependabot.yml files, both directions.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/dependabot-coverage-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fails=0
base() { printf 'version: 2\nupdates:\n  - package-ecosystem: gomod\n    directory: /\n    schedule:\n      interval: weekly\n%s' "${1:-}"; }
case_() { # name want-rc yaml
  local d="$tmp/$1" rc=0
  mkdir -p "$d/.github"; : > "$d/go.mod"; printf '%s' "$3" > "$d/.github/dependabot.yml"
  bash "$gate" "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$2" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n' "$1" "$2" "$rc" >&2; fails=$((fails+1)); else printf 'ok    %s\n' "$1"; fi
}
case_ minimal-ok 0 "$(base)"
case_ full-ok 0 "$(base '    cooldown:
      default-days: 7
    labels: [dependencies, go]
    groups:
      go-minor-patch:
        update-types: [minor, patch]
')"
case_ cooldown-misspelt-red 1 "$(base '    cooldwon:
      default-days: 7
')"
case_ interval-bad-enum-red 1 "$(printf 'version: 2\nupdates:\n  - package-ecosystem: gomod\n    directory: /\n    schedule:\n      interval: fortnightly\n')"
case_ days-bad-type-red 1 "$(base '    cooldown:
      default-days: seven
')"
case_ version-wrong-red 1 "$(printf 'version: 1\nupdates:\n  - package-ecosystem: gomod\n    directory: /\n    schedule:\n      interval: weekly\n')"
case_ unknown-ecosystem-red 1 "$(printf 'version: 2\nupdates:\n  - package-ecosystem: golang\n    directory: /\n    schedule:\n      interval: weekly\n')"
case_ unreadable-yaml-red 1 "$(base '    labels: {a: b}
')"
[[ "$fails" -eq 0 ]] || { printf 'dependabot-schema-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "dependabot-schema-selftest: all cases behaved"
