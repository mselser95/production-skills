#!/usr/bin/env bash
# actionlint-fitness-selftest.sh -- prove scripts/actionlint-fitness.sh can FAIL and
# that its skip is loud. Drives the real script with a FAKE go/actionlint/shellcheck
# on PATH (hermetic, no network), both directions, CI and not-CI.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/actionlint-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fails=0
mkdir -p "$tmp/w" "$tmp/empty"
printf 'jobs:\n  a:\n    steps:\n      - run: echo hi\n' > "$tmp/w/w.yaml"
# the retry wrapper is looked up beside the gate; a plain pass-through keeps this hermetic
pin=$(sed -n 's/^PIN=//p' "$gate")

# mkbin <dir> <go:ok|fail|none> <actionlint-exit> <shellcheck:yes|no>
mkbin() {
  local d=$1 go=$2 alrc=$3 sc=$4
  mkdir -p "$d"
  case $go in
    ok) cat > "$d/go" <<G
#!/usr/bin/env bash
# fake go install: drop a fake actionlint into \$GOBIN
mkdir -p "\$GOBIN"
cat > "\$GOBIN/actionlint" <<A
#!/usr/bin/env bash
[[ "\\\$1" == -version ]] && { echo v$pin; exit 0; }
[[ $alrc -ne 0 ]] && echo "w.yaml:4:9: shellcheck reported issue SC2016" >&2
exit $alrc
A
chmod +x "\$GOBIN/actionlint"
G
      chmod +x "$d/go" ;;
    fail) printf '#!/usr/bin/env bash\necho "proxy unreachable" >&2\nexit 1\n' > "$d/go"; chmod +x "$d/go" ;;
  esac
  [[ $sc == yes ]] && { printf '#!/usr/bin/env bash\nexit 0\n' > "$d/shellcheck"; chmod +x "$d/shellcheck"; }
  for t in bash env dirname mkdir rm cat head sed chmod mktemp; do ln -sf "$(type -P $t)" "$d/$t"; done
  return 0
}

# run <name> <want-rc> <ci:1|0> <go> <alrc> <shellcheck> <expected-stderr-fragment> [dir]
run() {
  local name=$1 want=$2 ci=$3 go=$4 alrc=$5 sc=$6 frag=$7 dir=${8:-$tmp/w}
  local b="$tmp/bin-$name" rc=0 out
  rm -rf "$b" "$tmp/tools-$name"; mkbin "$b" "$go" "$alrc" "$sc"
  local envs=(PATH="$b" PROD_TOOLS_DIR="$tmp/tools-$name" HOME="$tmp")
  (( ci )) && envs+=(CI=true)
  out=$(env -i "${envs[@]}" "$b/bash" "$gate" "$dir" 2>&1) || rc=$?
  if [[ "$rc" -ne "$want" ]] || ! grep -qF -- "$frag" <<<"$out"; then
    printf 'FAIL  %s: want rc=%s with %q, got rc=%s: %s\n' "$name" "$want" "$frag" "$rc" "$(head -c 300 <<<"$out")" >&2; fails=$((fails+1))
  else printf 'ok    %s\n' "$name"; fi
}
run clean-passes          0 1 ok   0 yes "ok --"
run finding-fails-ci      1 1 ok   1 yes "FAIL: actionlint"
run finding-fails-local   1 0 ok   1 yes "FAIL: actionlint"
run no-workflows-fails    1 0 ok   0 yes "no workflow files" "$tmp/empty"
run ci-install-fails      1 1 fail 0 yes "FAIL (CI)"
run local-offline-skips   0 0 fail 0 yes "SKIPPED (not in CI)"
run ci-no-shellcheck      1 1 ok   0 no  "FAIL (CI)"
run local-no-shellcheck   0 0 ok   0 no  "SKIPPED (not in CI)"
run ci-no-go              1 1 none 0 yes "FAIL (CI)"

# cache hit: a second run must not call go (a failing go would otherwise skip/fail)
b="$tmp/bin-cache"; rm -rf "$b"; mkbin "$b" ok 0 yes
env -i PATH="$b" PROD_TOOLS_DIR="$tmp/tools-cache" HOME="$tmp" CI=true "$b/bash" "$gate" "$tmp/w" >/dev/null 2>&1
mkbin "$b" fail 0 yes
if env -i PATH="$b" PROD_TOOLS_DIR="$tmp/tools-cache" HOME="$tmp" CI=true "$b/bash" "$gate" "$tmp/w" >/dev/null 2>&1; then printf 'ok    cache-hit-skips-install\n'
else printf 'FAIL  cache-hit-skips-install\n' >&2; fails=$((fails+1)); fi

# the real tools, when both are present: SC2016 in a run: is RED, a clean run: is GREEN
if command -v shellcheck >/dev/null 2>&1 && command -v go >/dev/null 2>&1 && [[ -z "${ACTIONLINT_FITNESS_NO_LIVE:-}" ]]; then
  mkdir -p "$tmp/real"
  printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo "$HOME"\n' > "$tmp/real/ok.yaml"
  if bash "$gate" "$tmp/real" >/dev/null 2>&1; then printf 'ok    live-clean\n'; else printf 'FAIL  live-clean (offline? set ACTIONLINT_FITNESS_NO_LIVE=1)\n' >&2; fails=$((fails+1)); fi
  printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo '"'"'$HOME'"'"'\n' > "$tmp/real/ok.yaml"
  if out=$(bash "$gate" "$tmp/real" 2>&1); then printf 'FAIL  live-sc2016 not detected\n' >&2; fails=$((fails+1))
  elif grep -q SC2016 <<<"$out"; then printf 'ok    live-sc2016-red\n'; else printf 'FAIL  live-sc2016 red without SC2016\n' >&2; fails=$((fails+1)); fi
fi
[[ $fails -eq 0 ]] || { printf 'actionlint-fitness-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "actionlint-fitness-selftest: all ok"
