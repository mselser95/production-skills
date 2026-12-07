#!/usr/bin/env bash
# service-dotnet-neuter.sh: proves the selftest is not vacuous. For EACH rule of the check it keeps the rule
# REGISTERED and its name unchanged but makes its function return at once (finds nothing: the realistic failure of
# a silently broken rule, the pins rule included), then requires the selftest, restricted to that rule's cases, to
# go RED on at least one of that rule's own cases. Then it breaks the bash WRAPPER seven ways (exit code swallowed,
# directory argument ignored, wrong directory, --only ignored, the assembled gates copy neutered) and requires the
# wrapper cases to go RED. A mutation that was not applied, or a survivor, fails this script. Every mutant runs in
# its own temp tree, 8 at a time. Hermetic.
# shellcheck disable=SC2016  # the mutation texts are literal shell source, never expanded
set -uo pipefail
mod="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
self="$mod/scripts/tests/service-dotnet-neuter.sh"

copy_module() { mkdir -p "$1"; (cd "$mod" && tar --exclude=bin --exclude=obj --exclude=.cache -cf - .) | (cd "$1" && tar -xf -); }
mutate() { python3 -I -B - "$@" <<'PYM'
import sys
p, old, new, tail = sys.argv[1:5]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new, 1) + tail)
PYM
}

if [ "${1:-}" = "--one" ]; then # --one KIND NAME: print one verdict line
  kind="$2"; name="$3"; w="$(mktemp -d)"; trap 'rm -rf "$w"' EXIT; copy_module "$w/m"
  C=scripts/service-dotnet-check.sh
  if [ "$kind" = rule ]; then
    mutate "$w/m/$C" $'@rule("'"$name"$'")\ndef _():\n' $'@rule("'"$name"$'")\ndef _():\n    return\n' "" || { echo "NOTAPPLIED rule $name"; exit 0; }
    only="$name"; grep_for="^FAIL "
  else
    case "$name" in
      "base-check neutered") mutate "$w/m/template/gates/base-check.sh" 'exec python3 -I -B -' 'exit 0; exec python3 -I -B -' "" ;;
      "ro mounts neutered") mutate "$w/m/template/gates/in-dotnet.sh" '[ -e "$unit/$p" ] && ro+=' ': ro+=' "" ;;
      "exit code swallowed") mutate "$w/m/$C" 'exec python3 -I -B -' 'python3 -I -B -' $'\nexit 0\n' ;;
      "directory argument ignored") mutate "$w/m/$C" '"$dir" "$here" "$manifest" "$only"' '"$here/template" "$here" "$manifest" "$only"' "" ;;
      "wrong directory") mutate "$w/m/$C" '"$dir" "$here" "$manifest" "$only"' '/tmp "$here" "$manifest" "$only"' "" ;;
      "--only ignored") mutate "$w/m/$C" 'only="$2"' 'only=""' "" ;;
      "assembled gate neutered") mutate "$w/m/template/gates/unit-check.sh" 'exec python3 -I -B -' 'python3 -I -B -' $'\nexit 0\n' ;;
    esac || { echo "NOTAPPLIED wrapper $name"; exit 0; }
    only=wrapper; grep_for="^FAIL wrapper"
    if [ "$name" = "base-check neutered" ]; then only=base-check; grep_for="^FAIL E1"; fi
    if [ "$name" = "ro mounts neutered" ]; then only=ro-mounts; grep_for="^FAIL A1"; fi
  fi
  out="$(SERVICE_DOTNET_ROOT="$w/m" SELFTEST_ONLY_RULE="$only" bash "$mod/scripts/tests/service-dotnet-selftest.sh" 2>&1)"; rc=$?
  hits="$(grep -c "$grep_for" <<<"$out" || true)"  # counted, not grep -q: under pipefail a quiet grep can turn a match into a miss (gate-hygiene GREPQ-UNDER-PIPEFAIL)
  if [ "$rc" -ne 0 ] && [ "${hits:-0}" -gt 0 ]; then echo "KILLED $kind $name"; else echo "SURVIVED $kind $name (rc=$rc)"; fi
  exit 0
fi

rules="$(python3 -I -B -c 'import re,sys; print("\n".join(re.findall(r"^@rule\(\"([a-z-]+)\"\)", open(sys.argv[1]).read(), re.M)))' "$mod/scripts/service-dotnet-check.sh")"
res="$({ printf '%s\n' "$rules" | sed 's/^/rule|/'
  printf '%s\n' "base-check neutered" "ro mounts neutered" "exit code swallowed" "directory argument ignored" "wrong directory" "--only ignored" "assembled gate neutered" | sed 's/^/wrapper|/'
} | xargs -P 8 -I{} bash -c 'IFS="|" read -r k n <<<"$1"; bash "$2" --one "$k" "$n"' _ {} "$self")"
printf '%s\n' "$res" | grep -v '^KILLED' || true
rk="$(printf '%s\n' "$res" | grep -c '^KILLED rule ')"; wk="$(printf '%s\n' "$res" | grep -c '^KILLED wrapper ')"
bad="$(printf '%s\n' "$res" | grep -vc '^KILLED')"
echo "service-dotnet-neuter: rules killed $rk, wrapper mutants killed $wk, survivors or unapplied $bad"
[ "$bad" -eq 0 ] && [ "$rk" -ge 16 ] && [ "$wk" -eq 7 ]
