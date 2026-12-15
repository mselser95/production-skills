#!/usr/bin/env bash
# checkout-persist-credentials-check.sh -- every `actions/checkout` step in the workflows sets
# `persist-credentials: false`, or carries an inline `# persist-credentials-ok: <reason>` comment inside the step.
# WHY: checkout otherwise leaves the job token in .git/config, readable by every later step (and any action it runs).
# HONEST SCOPE: a line-oriented pass (steps split on `- ` items by indent), not a YAML parse.
#   checkout-persist-credentials-check.sh [--strict] [dir ...]   default dir .github/workflows
# Default is a WARNING lane (findings printed, exit 0); --strict exits 1 on any finding. A scan that finds no
# workflow file or no checkout step FAILS in both modes (a scan of nothing is not a clean scan).
set -euo pipefail
strict=0; dirs=()
for a in "$@"; do if [[ $a == --strict ]]; then strict=1; else dirs+=("$a"); fi; done
[[ ${#dirs[@]} -gt 0 ]] || dirs=(.github/workflows)
files=()
for d in "${dirs[@]}"; do
  [[ -d "$d" ]] || continue
  for f in "$d"/*.yaml "$d"/*.yml; do [[ -f "$f" ]] && files+=("$f"); done
done
if [[ ${#files[@]} -eq 0 ]]; then
  echo "checkout-persist-credentials-check: no workflow files under ${dirs[*]} -- a scan of nothing is not a clean scan." >&2; exit 1
fi
out=$(awk '
  function flush() {
    if (chk && !(ok)) { printf "NOPERSIST %s:%d  actions/checkout without persist-credentials: false\n", fn, chk; bad++ }
    if (chk) n++
    chk = 0; ok = 0
  }
  FNR == 1 { flush(); fn = FILENAME; si = -1 }
  /^[[:space:]]*$/ { next }
  {
    match($0, /^ */); ind = RLENGTH
    if ($0 ~ /^ *- / && ind <= si) { flush(); si = ind }
    else if ($0 !~ /^ *#/ && ind < si) { flush(); si = -1 }
    if (si == -1 && $0 ~ /^ *- /) si = ind
    if ($0 ~ /^ *#/) { if ($0 ~ /#[[:space:]]*persist-credentials-ok:[[:space:]]*[^[:space:]]/ && si >= 0) ok = 1; next }
    if ($0 ~ /uses:[[:space:]]*["\047]?actions\/checkout@/) chk = FNR
    if ($0 ~ /persist-credentials:[[:space:]]*["\047]?false["\047]?[[:space:]]*(#.*)?$/) ok = 1
    if ($0 ~ /#[[:space:]]*persist-credentials-ok:[[:space:]]*[^[:space:]]/) ok = 1
  }
  END { flush(); printf "COUNT %d %d\n", n + 0, bad + 0 }
' "${files[@]}")
printf '%s\n' "$out" | grep -v '^COUNT ' >&2 || true
n=$(printf '%s\n' "$out" | awk '/^COUNT /{print $2}'); bad=$(printf '%s\n' "$out" | awk '/^COUNT /{print $3}')
if [[ -z "$n" || "$n" -eq 0 ]]; then
  echo "checkout-persist-credentials-check: no actions/checkout step in ${#files[@]} workflow file(s) -- a scan of nothing is not a clean scan." >&2; exit 1
fi
if [[ "$bad" -gt 0 ]]; then
  if [[ $strict -eq 1 ]]; then echo "checkout-persist-credentials-check: FAIL -- $bad of $n checkout step(s) keep the token." >&2; exit 1; fi
  echo "checkout-persist-credentials-check: WARN -- $bad of $n checkout step(s) keep the token (warning lane; --strict fails)." >&2; exit 0
fi
echo "checkout-persist-credentials-check: clean -- $n checkout step(s), all persist-credentials: false or justified."
