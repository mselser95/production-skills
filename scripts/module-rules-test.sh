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
# Fails closed: nothing discovered, a rules file with no test file, a test file with no rules file, any other YAML under
#   observability/alerts/ (a misnamed rules file cannot hide), a lock that is not exactly one pinned image, any promtool failure.
# promtool's exit code alone is NOT trusted: an empty `tests`, a `rule_files` pointing elsewhere or an alert nobody tests all exit 0.
#   The YAML is parsed (PyYAML) and per module we require: the test's rule_files resolve to exactly the module's own rules file; at
#   least one test with a non-empty alert_rule_test; at least one alert; EVERY alert name expected as a FIRING alertname (non-empty
#   exp_alerts) at least once. Each PASS line prints `alerts N / tested N`.
# Usage: module-rules-test.sh [--root DIR]   DIR holds prod-new/modules (default: this repository)
# Output: one line per module `PASS|FAIL <module> ...`, last line `module-rules-test: N pass, M fail`. Exit 0 only if M = 0 (N > 0 is guaranteed: nothing discovered fails earlier).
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
python3 -I -c 'import yaml' >/dev/null 2>&1 || { echo "module-rules-test: FAIL python3 with PyYAML not found (the rules and tests are parsed)" >&2; exit 2; }
command -v timeout >/dev/null 2>&1 || { echo "module-rules-test: FAIL timeout(1) not found" >&2; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/module-rules-test.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT

# The unit's pinned prometheus reference from its lock. Prints image:tag@digest; non-zero with a reason on stderr-style stdout when the lock
# has prometheus/promtool keys that are not EXACTLY one valid reference (duplicate key, both key families, no tag, no sha256 digest).
# The DIGEST is what pins; the tag is a readable label that docker ignores when a digest is present, so it is only required to be there.
# A lock with no such keys at all is skipped (the next candidate is tried); a lock with some is final, never a fall-through.
pin_ref() {
  local lock l k v img tag dig seen_p seen_t fam
  for lock in "$1/observability/image.lock" "$1/image.lock"; do
    [ -f "$lock" ] || continue
    img=""; tag=""; dig=""; seen_p=" "; seen_t=" "
    while IFS= read -r l || [ -n "$l" ]; do
      case "$l" in "#"*|"") continue ;; esac
      case "$l" in *=*) ;; *) continue ;; esac
      k="${l%%=*}"; k="${k// /}"; v="${l#*=}"; v="${v# }"; v="${v%% *}"
      case "$k" in
        prometheus.image|prometheus.tag|prometheus.digest) fam=p; case "$seen_p" in *" $k "*) echo "duplicate key $k in $lock"; return 1 ;; esac; seen_p="$seen_p$k " ;;
        promtool.image|promtool.tag|promtool.digest) fam=t; case "$seen_t" in *" $k "*) echo "duplicate key $k in $lock"; return 1 ;; esac; seen_t="$seen_t$k " ;;
        *) continue ;;
      esac
      case "$k" in *.image) img="$v" ;; *.tag) tag="$v" ;; *.digest) dig="$v" ;; esac
    done <"$lock"
    : "${fam:-}"
    [ "$seen_p" = " " ] && [ "$seen_t" = " " ] && continue
    if [ "$seen_p" != " " ] && [ "$seen_t" != " " ]; then echo "both prometheus.* and promtool.* keys in $lock"; return 1; fi
    if [ -z "$img" ] || [ -z "$tag" ] || ! [[ "$dig" =~ ^sha256:[0-9a-f]{64}$ ]]; then echo "$lock lacks image, tag or a sha256 digest"; return 1; fi
    echo "$img:$tag@$dig"; return 0
  done
  echo "no image.lock with prometheus.* or promtool.* keys"; return 1
}

# Parse every (rules, test) pair in ONE python process (a start per module costs more than the checks): argv[1] is a file of
# `n<TAB>rules<TAB>test` lines, the answer for line n is written to <dir>/n.cov (`alerts N / tested N`, or the reason) and n.covrc.
PYCHECK='
import sys, os, yaml
def chk(rules, test):
    def load(p):
        with open(p) as f: return yaml.safe_load(f)
    try:
        r, t = load(rules), load(test)
    except Exception as e:
        return (1, "unparseable YAML: %s" % str(e).splitlines()[0])
    names = []
    for g in (r.get("groups") or []) if isinstance(r, dict) else []:
        for x in (g or {}).get("rules") or []:
            if isinstance(x, dict) and "alert" in x: names.append(str(x["alert"]))
    if not names: return (1, "the rules file defines no alert")
    if not isinstance(t, dict): return (1, "the test file is not a mapping")
    want = os.path.realpath(rules); got = set()
    rf = t.get("rule_files")
    for f in rf if isinstance(rf, list) else []:
        got.add(os.path.realpath(os.path.join(os.path.dirname(test), str(f))))
    if got != {want}:
        return (1, "rule_files %r do not resolve to exactly the own rules file %s" % (rf, os.path.basename(rules)))
    tests = t.get("tests")
    arts = [a for x in (tests if isinstance(tests, list) else []) if isinstance(x, dict) for a in (x.get("alert_rule_test") or []) if isinstance(a, dict)]
    if not arts: return (1, "the test file has no test with a non-empty alert_rule_test")
    fired = set(str(a.get("alertname")) for a in arts if a.get("exp_alerts"))
    miss = [n for n in dict.fromkeys(names) if n not in fired]
    n = len(set(names))
    if miss: return (1, "alerts %d / tested %d: no firing expectation for %s" % (n, n - len(miss), ", ".join(miss)))
    return (0, "alerts %d / tested %d" % (n, n))
d = os.path.dirname(sys.argv[1])
for line in open(sys.argv[1]):
    n, rules, test = line.rstrip("\n").split("\t")
    rc, msg = chk(rules, test)
    open("%s/%s.cov" % (d, n), "w").write(msg); open("%s/%s.covrc" % (d, n), "w").write(str(rc))
'

# one module: writes its line to $work/<n>.out and 0/1 to $work/<n>.rc
run_module() {
  local n="$1" mod="$2" unit="$3" rules="$4" ref cname sub rc dir base cov
  dir="$(dirname "$rules")"; base="$(basename "$rules" .yml)"
  if ! ref="$(pin_ref "$unit")"; then
    echo "FAIL $mod: no single pinned prometheus image: $ref" >"$work/$n.out"; echo 1 >"$work/$n.rc"; return
  fi
  cov="$(cat "$work/$n.cov" 2>/dev/null)"
  if [ "$(cat "$work/$n.covrc" 2>/dev/null)" != 0 ]; then
    echo "FAIL $mod: rules/test content: $cov" >"$work/$n.out"; echo 1 >"$work/$n.rc"; return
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
  echo "PASS $mod: promtool check rules + test rules, $cov ($ref)" >"$work/$n.out"; echo 0 >"$work/$n.rc"
}

# discovery
rules_files=(); while IFS= read -r f; do rules_files+=("$f"); done < <(find "$mods" -type f -path '*/observability/alerts/*.rules.yml' 2>/dev/null | LC_ALL=C sort)
test_files=(); while IFS= read -r f; do test_files+=("$f"); done < <(find "$mods" -type f -path '*/observability/alerts/*.rules.test.yml' 2>/dev/null | LC_ALL=C sort)
if [ "${#rules_files[@]}" -eq 0 ]; then
  echo "FAIL discovery: no rules file found under $mods/*/*/observability/alerts/"; echo "module-rules-test: 0 pass, 1 fail"; exit 1
fi

# any other YAML under observability/alerts/ is neither a rules file nor a test: a misnamed rules file must not hide
unknown=()
while IFS= read -r f; do
  case "$f" in *.rules.yml|*.rules.test.yml) ;; *) unknown+=("$f") ;; esac
done < <(find "$mods" -type f -path '*/observability/alerts/*' \( -name '*.yml' -o -name '*.yaml' \) 2>/dev/null | LC_ALL=C sort)

# one python start for every pair that has both files
: >"$work/pairs"; k=0
for r in ${rules_files[@]+"${rules_files[@]}"}; do k=$((k + 1)); [ -f "${r%.yml}.test.yml" ] && printf '%s\t%s\t%s\n' "$k" "$r" "${r%.yml}.test.yml" >>"$work/pairs"; done
python3 -I -c "$PYCHECK" "$work/pairs" || { echo "FAIL discovery: the YAML check crashed"; echo "module-rules-test: 0 pass, 1 fail"; exit 1; }

fail=0; n=0; pids=()
# killed (Ctrl-C, CI cancel): stop the module jobs and remove the containers by name, they would otherwise outlive this script
on_signal() {
  trap '' INT TERM HUP
  [ "${#pids[@]}" -gt 0 ] && kill ${pids[@]+"${pids[@]}"} 2>/dev/null
  local i; for i in $(seq 1 "$n"); do docker rm -f "mrt-$$-$i" >/dev/null 2>&1; done
  exit 130
}
trap on_signal INT TERM HUP
for r in ${rules_files[@]+"${rules_files[@]}"}; do
  rel="${r#"$mods"/}"; mod="${rel%%/*}"; unit="${r%/observability/alerts/*}"
  n=$((n + 1))
  if [ ! -f "${r%.yml}.test.yml" ]; then
    echo "FAIL $mod: rules file ${r##*/} has NO test file (expected $(basename "$r" .yml).test.yml beside it)" >"$work/$n.out"; echo 1 >"$work/$n.rc"; continue
  fi
  run_module "$n" "$mod" "$unit" "$r" &
  pids+=("$!")
  if [ "${#pids[@]}" -ge "$jobs_max" ]; then wait ${pids[@]+"${pids[@]}"}; pids=(); fi
done
if [ "${#pids[@]}" -gt 0 ]; then wait ${pids[@]+"${pids[@]}"}; fi

pass=0
for i in $(seq 1 "$n"); do
  cat "$work/$i.out"
  if [ "$(cat "$work/$i.rc")" = 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
done
# a test file with no rules file beside it
for t in ${test_files[@]+"${test_files[@]}"}; do
  if [ ! -f "${t%.test.yml}.yml" ]; then rel="${t#"$mods"/}"; echo "FAIL ${rel%%/*}: test file ${t##*/} has NO rules file"; fail=$((fail + 1)); fi
done
for f in "${unknown[@]+"${unknown[@]}"}"; do
  rel="${f#"$mods"/}"; echo "FAIL ${rel%%/*}: unknown file ${f##*/} under observability/alerts/ (a rules file must be named <name>.rules.yml, its test <name>.rules.test.yml)"; fail=$((fail + 1))
done
echo "module-rules-test: $pass pass, $fail fail"
[ "$fail" -eq 0 ]
