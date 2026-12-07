#!/usr/bin/env bash
# module-rules-test.sh -- run the REAL `promtool check rules` and `promtool test rules` on every module's alert rules.
# The assembled-unit suites run each unit's `make verify` under a docker shim that only records the promtool call, so a rules file
# whose test fails (or does not parse) was green in this repository and red only in a generated repository's CI. This is the one gate
# that runs the real thing, for every module, by discovery (a new module cannot skip it).
#
# Discovery: prod-new/modules/*/*/observability/alerts/<name>.rules.yml, its test is <name>.rules.test.yml beside it.
# Image: the unit's OWN pin, never a floating tag and never a second digest here. The lock is <unit>/observability/image.lock, else
#   <unit>/image.lock, key prefix `prometheus.` or `promtool.` (image, tag, digest sha256:...). The reference is image:tag@digest.
# Run: docker, read-only rules mount, read-only root, tmpfs /tmp, no network, uid 65534, --cpus 1, memory and pids limits, a timeout.
# Fails closed: nothing discovered, a rules file with no test file, a test file with no rules file, no pinned image, any promtool failure.
# Usage: module-rules-test.sh [--root DIR]   DIR holds prod-new/modules (default: this repository)
# Output: one line per module `PASS|FAIL <module> ...`, last line `module-rules-test: N pass, M fail`. Exit 0 only if M = 0 and N > 0.
# Env: MRT_TIMEOUT (seconds per docker call, default 60), MRT_JOBS (modules in parallel, default 3).
# provenance: candidate; ttl: 2027-06-30; pinning: false
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${1:-}" in
  --root) [ -n "${2:-}" ] || { echo "usage: module-rules-test.sh [--root DIR]" >&2; exit 2; }; root="$(cd "$2" && pwd)" || exit 2 ;;
  "") ;;
  *) echo "usage: module-rules-test.sh [--root DIR]" >&2; exit 2 ;;
esac
tmo="${MRT_TIMEOUT:-60}"; jobs_max="${MRT_JOBS:-3}"
mods="$root/prod-new/modules"
command -v docker >/dev/null 2>&1 || { echo "module-rules-test: FAIL docker not found" >&2; exit 2; }
command -v timeout >/dev/null 2>&1 || { echo "module-rules-test: FAIL timeout(1) not found" >&2; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/module-rules-test.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT

# the unit's pinned prometheus reference from its lock, or non-zero
pin_ref() {
  local lock l k v img tag dig
  for lock in "$1/observability/image.lock" "$1/image.lock"; do
    [ -f "$lock" ] || continue
    img=""; tag=""; dig=""
    while IFS= read -r l || [ -n "$l" ]; do
      case "$l" in "#"*|"") continue ;; esac
      case "$l" in *=*) ;; *) continue ;; esac
      k="${l%%=*}"; k="${k// /}"; v="${l#*=}"; v="${v# }"; v="${v%% *}"
      case "$k" in
        prometheus.image|promtool.image) img="$v" ;;
        prometheus.tag|promtool.tag) tag="$v" ;;
        prometheus.digest|promtool.digest) dig="$v" ;;
      esac
    done <"$lock"
    if [ -n "$img" ] && [ -n "$tag" ] && [[ "$dig" =~ ^sha256:[0-9a-f]{64}$ ]]; then
      echo "$img:$tag@$dig"; return 0
    fi
  done
  return 1
}

# one module: writes its line to $work/<n>.out and 0/1 to $work/<n>.rc
run_module() {
  local n="$1" mod="$2" unit="$3" rules="$4" ref cname sub rc dir base
  dir="$(dirname "$rules")"; base="$(basename "$rules" .yml)"
  if ! ref="$(pin_ref "$unit")"; then
    echo "FAIL $mod: no pinned prometheus image (image.lock key prometheus.* or promtool.* with a sha256 digest)" >"$work/$n.out"; echo 1 >"$work/$n.rc"; return
  fi
  for sub in "check rules /a/$base.yml" "test rules /a/$base.test.yml"; do
    cname="mrt-$$-$n"
    # shellcheck disable=SC2086  # $sub is two words and a path with no spaces, by construction
    timeout "$tmo" docker run --rm --init --name "$cname" --cpus 1 --memory 512m --pids-limit 200 --network none --read-only \
      --tmpfs /tmp:rw,noexec,nosuid,size=64m --user 65534:65534 --entrypoint promtool -v "$dir:/a:ro" "$ref" $sub >"$work/$n.log" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      [ "$rc" -eq 124 ] && docker rm -f "$cname" >/dev/null 2>&1
      echo "FAIL $mod: promtool ${sub%% /a/*} (rc $rc, $ref): $(tail -n 6 "$work/$n.log" | tr '\n' ' ' | cut -c1-400)" >"$work/$n.out"
      echo 1 >"$work/$n.rc"; return
    fi
  done
  echo "PASS $mod: promtool check rules + test rules ($ref)" >"$work/$n.out"; echo 0 >"$work/$n.rc"
}

# discovery
rules_files=(); while IFS= read -r f; do rules_files+=("$f"); done < <(find "$mods" -type f -path '*/observability/alerts/*.rules.yml' 2>/dev/null | LC_ALL=C sort)
test_files=(); while IFS= read -r f; do test_files+=("$f"); done < <(find "$mods" -type f -path '*/observability/alerts/*.rules.test.yml' 2>/dev/null | LC_ALL=C sort)
if [ "${#rules_files[@]}" -eq 0 ]; then
  echo "FAIL discovery: no rules file found under $mods/*/*/observability/alerts/"; echo "module-rules-test: 0 pass, 1 fail"; exit 1
fi

fail=0; n=0; pids=()
for r in "${rules_files[@]}"; do
  rel="${r#"$mods"/}"; mod="${rel%%/*}"; unit="${r%/observability/alerts/*}"
  n=$((n + 1))
  if [ ! -f "${r%.yml}.test.yml" ]; then
    echo "FAIL $mod: rules file ${r##*/} has NO test file (expected $(basename "$r" .yml).test.yml beside it)" >"$work/$n.out"; echo 1 >"$work/$n.rc"; continue
  fi
  run_module "$n" "$mod" "$unit" "$r" &
  pids+=("$!")
  if [ "${#pids[@]}" -ge "$jobs_max" ]; then wait "${pids[@]}"; pids=(); fi
done
if [ "${#pids[@]}" -gt 0 ]; then wait "${pids[@]}"; fi

pass=0
for i in $(seq 1 "$n"); do
  cat "$work/$i.out"
  if [ "$(cat "$work/$i.rc")" = 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
done
# a test file with no rules file beside it
for t in "${test_files[@]}"; do
  if [ ! -f "${t%.test.yml}.yml" ]; then rel="${t#"$mods"/}"; echo "FAIL ${rel%%/*}: test file ${t##*/} has NO rules file"; fail=$((fail + 1)); fi
done
echo "module-rules-test: $pass pass, $fail fail"
[ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
