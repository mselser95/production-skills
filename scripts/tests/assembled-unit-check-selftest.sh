#!/usr/bin/env bash
# assembled-unit-check-selftest.sh -- the fast check of db-sqlite, db-mongo, broker-nats and cache-redis passes in an ASSEMBLED
# repo (layout monorepo with monorepo-root, and layout single), run as the generated CI runs it: the unit's shipped
# `make check-fast`. The assembler never places module.json, and the module selftests run the check inside the module tree, so
# a manifest rule in the default run turned every generated repo red (`FAIL MISSING: module.json`). The manifest rule now runs
# only with the explicit `--manifest` flag, which the module's own selftest passes. Hermetic: no Docker, no network.
# Per module and layout: green; (a) the default flipped back to "manifest on" in a copy -> RED naming module.json; (b) a required
# placed file deleted -> RED. Per module tree: --manifest green; (i) without module.json -> RED; (ii) with module.json's unit
# broken -> RED; the default run without the flag ignores module.json; the module selftest still passes --manifest.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded; repo.yaml is generated in layout monorepo) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed - 2 no case ran.
set -uo pipefail
umask 022
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/assembled-unit.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
green() { # name, file, rc, green-line ERE
  if [ "$3" -eq 0 ] && grep -Eq -- "$4" "$2"; then pass "$1"; else fail "$1" "rc=$3 $(tail -n 2 "$2" | tr '\n' ' ')"; fi; }
red() { # name, file, rc, green-line ERE, want-pattern ERE
  if [ "$3" -ne 0 ] && grep -Eq -- "$5" "$2" && ! grep -Eq -- "$4" "$2"; then pass "$1"; else fail "$1" "rc=$3 want /$5/, got $(tail -n 2 "$2" | tr '\n' ' ')"; fi; }
# subst FILE OLD NEW: replace exactly one occurrence, or fail (the mutation is asserted applied)
subst() { python3 -I - "$1" "$2" "$3" <<'PY'
import sys
p, a, b = sys.argv[1:4]; s = open(p).read()
sys.exit(1) if s.count(a) != 1 else open(p, "w").write(s.replace(a, b))
PY
}

# module|unit|check script|selftest|green last line|file to delete|flipped default (old -> new)|module.json breakage (old -> new)|root-arg style
mods=(
 "db-sqlite|sqlite|sqlite-check.sh|sqlite-selftest.sh|^FAIL 0\$|pragmas.sql|ONLY=\"\"; MANIFEST=\"\"|ONLY=\"\"; MANIFEST=1|\"language\":\"sqlite\"|\"language\":\"zz\"|flag"
 "db-mongo|mongo|mongo-check.sh|mongo-selftest.sh|^FAIL 0\$|image.lock|MANIFEST=\"\"|MANIFEST=1|\"language\": \"mongodb\"|\"language\": \"zz\"|flag"
 "broker-nats|nats|nats-check.sh|nats-selftest.sh|^nats-check: FAIL 0\$|README.md|manifest=\"\"; dir=\"\"|manifest=1; dir=\"\"|\"kind\": \"broker\"|\"kind\": \"zz\"|pos"
 "cache-redis|redis|cache-check.sh|cache-selftest.sh|^cache-check: OK\$|README.md|MANIFEST=\"\"; DIR=\"\"|MANIFEST=1; DIR=\"\"|\"language\": \"redis\"|\"language\": \"zz\"|pos"
)
for row in "${mods[@]}"; do
  IFS='|' read -r m u chk st gl victim flipold flipnew brkold brknew style <<<"$row"
  mod="$here/prod-new/modules/$m"
  [ -f "$mod/scripts/$chk" ] || { fail "$m: module present" "$mod"; continue; }
  # run the check on a root: module tree (flags) or assembled repo
  runchk() { local root=$1; shift; if [ "$style" = flag ]; then bash "$root/scripts/$chk" "$@" --root "$root"; else bash "$root/scripts/$chk" "$@" "$root"; fi; }

  for layout in monorepo single; do
    asm="$tmp/$m-$layout"
    if [ "$layout" = monorepo ]; then extra=(--module monorepo-root --module "$m" --slot REPO=demo-repo); else extra=(--module "$m"); fi
    if ! python3 -I -B "$here/scripts/assemble.py" --modules-dir "$here/prod-new/modules" --dest "$asm" --layout "$layout" "${extra[@]}" >"$tmp/asm.out" 2>&1; then
      fail "$m/$layout: assemble" "$(tail -n 1 "$tmp/asm.out")"; continue; fi
    [ ! -e "$asm/module.json" ] && [ ! -e "$asm/$u/module.json" ] || { fail "$m/$layout: premise: module.json is not placed"; continue; }
    make -C "$asm/$u" check-fast >"$tmp/o" 2>&1; green "$m/$layout: assembled unit make check-fast is green" "$tmp/o" $? "$gl"
    cp -R "$asm" "$tmp/a-$m-$layout"
    if subst "$tmp/a-$m-$layout/scripts/$chk" "$flipold" "$flipnew"; then
      make -C "$tmp/a-$m-$layout/$u" check-fast >"$tmp/o" 2>&1; red "$m/$layout: (a) manifest rule on by default -> RED naming module.json" "$tmp/o" $? "$gl" 'module\.json'
    else fail "$m/$layout: (a) mutation applied"; fi
    cp -R "$asm" "$tmp/b-$m-$layout"
    if [ -f "$tmp/b-$m-$layout/$u/$victim" ] && rm "$tmp/b-$m-$layout/$u/$victim"; then
      make -C "$tmp/b-$m-$layout/$u" check-fast >"$tmp/o" 2>&1; red "$m/$layout: (b) placed file $victim deleted -> RED" "$tmp/o" $? "$gl" 'FAIL|RED'
    else fail "$m/$layout: (b) mutation applied"; fi
  done

  # module tree
  cp -R "$mod" "$tmp/t-$m"; runchk "$tmp/t-$m" --manifest >"$tmp/o" 2>&1; green "$m: module tree --manifest is green" "$tmp/o" $? "$gl"
  cp -R "$mod" "$tmp/d-$m"
  if rm "$tmp/d-$m/module.json"; then
    runchk "$tmp/d-$m" --manifest >"$tmp/o" 2>&1; red "$m: (i) --manifest without module.json -> RED naming it" "$tmp/o" $? "$gl" 'module\.json'
    runchk "$tmp/d-$m" >"$tmp/o" 2>&1; green "$m: no flag, no module.json -> the manifest rule is not evaluated" "$tmp/o" $? "$gl"
    grep -q 'module\.json' "$tmp/o" && fail "$m: no flag prints nothing about module.json"
  else fail "$m: (i) mutation applied"; fi
  cp -R "$mod" "$tmp/j-$m"
  if subst "$tmp/j-$m/module.json" "$brkold" "$brknew"; then
    runchk "$tmp/j-$m" --manifest >"$tmp/o" 2>&1; red "$m: (ii) --manifest with a broken unit declaration -> RED" "$tmp/o" $? "$gl" 'module\.json|MODULE-JSON'
  else fail "$m: (ii) mutation applied"; fi
  grep -q -- '--manifest' "$mod/scripts/tests/$st" && pass "$m: the module selftest passes --manifest" || fail "$m: the module selftest passes --manifest" "$st"
done
echo "$ok ok, $bad failed"
[ $((ok + bad)) -gt 0 ] || exit 2
[ "$bad" -eq 0 ]
