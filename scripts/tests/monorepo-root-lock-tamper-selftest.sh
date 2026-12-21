#!/usr/bin/env bash
# monorepo-root-lock-tamper-selftest.sh -- the lockfile integrity the monorepo-root `lock-integrity` rule demands (every root
# pnpm-lock.yaml package carries a sha512) is only worth demanding if pnpm ENFORCES it. This proves it, offline, with the real pnpm:
# a tiny package tarball is built at runtime, `pnpm install --lockfile-only --offline` pins its sha512 into a lockfile (a `file:`
# dependency: no registry, no network), then
#   control    the untampered tarball installs: `pnpm install --frozen-lockfile --ignore-scripts --offline` exits 0 and the package is linked;
#   tamper A   the tarball is rebuilt with different file content under the same name: exit 1 AND ERR_PNPM_TARBALL_INTEGRITY, nothing linked;
#   tamper B   one byte appended to the original tarball: same;
#   tamper C   same as A but into a store that already holds the ORIGINAL tarball (a warm store must not launder the new bytes): same;
#   non-vacuity (inside the suite, no env hook) the detector `tamper_caught` is run on a lockfile whose integrity was STRIPPED (the
#              guarded behaviour removed): there pnpm installs the tampered tarball, and the detector must say NOT caught.
# Needs pnpm at the version monorepo-root pins (packageManager) and node >=24 on PATH. Without them: a loud SKIP, exit 0 -- except
# under CI=true, where a missing tool is a FAIL (never a silent hole). Hermetic: no network, no registry, scratch HOME/store/cache.
# Final line: `<N> ok, <M> failed[, K skipped]`. Exit 0 ok / skipped, 1 failed, 2 setup.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pkgjson="${MOD_SRC:-$here/prod-new/modules/monorepo-root}/package.json"
[ -f "$pkgjson" ] || { echo "missing $pkgjson" >&2; exit 2; }
ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
finish() { echo "$ok ok, $bad failed$([ "$skipped" -gt 0 ] && echo ", $skipped skipped")"; [ "$bad" -eq 0 ]; exit $?; }

want="$(sed -n 's/.*"packageManager"[[:space:]]*:[[:space:]]*"pnpm@\([0-9][0-9.]*\)".*/\1/p' "$pkgjson" | head -n 1)"
[ -n "$want" ] || { echo "no pnpm@<version> packageManager in $pkgjson" >&2; exit 2; }
need=""
if ! command -v pnpm >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1; then need="pnpm, node or tar is not installed"
else
  have="$(pnpm -v 2>/dev/null | tail -n 1)"
  [ "$have" = "$want" ] || need="installed pnpm ${have:-?} is not the pinned $want"
  node -e 'const m=+process.versions.node.split(".")[0];process.exit(m>=24&&m<27?0:1)' || need="node $(node -v) is outside engines.node"
fi
if [ -n "$need" ]; then
  if [ "${CI:-}" = true ]; then fail "pnpm lockfile tamper (CI=true: the suite must run)" "$need"; finish; fi
  skipped=1; echo "SKIP pnpm lockfile tamper -- $need (pnpm $want is what monorepo-root pins; CI runs this)"; finish
fi

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
# scratch HOME and caches: nothing of the host's store, metadata cache or config leaks in, nothing is written outside $tmp
export HOME="$tmp/home" XDG_CACHE_HOME="$tmp/xdg/cache" XDG_DATA_HOME="$tmp/xdg/data" XDG_STATE_HOME="$tmp/xdg/state" XDG_CONFIG_HOME="$tmp/xdg/config"
export CI=true npm_config_update_notifier=false
mkdir -p "$HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CONFIG_HOME"

# mkpkg <dir> <index.js content>: an npm-shaped tarball (a top-level package/ dir) at <dir>/tam.tgz
mkpkg() { local s="$tmp/src.$RANDOM"; mkdir -p "$s/package"; printf '{"name":"tam","version":"1.0.0"}\n' > "$s/package/package.json"; printf '%s\n' "$2" > "$s/package/index.js"; tar -czf "$1/tam.tgz" -C "$s" package; rm -rf "$s"; }
# fresh <dir>: a project that depends on ./tam.tgz, with its lockfile generated (and so the tarball's sha512 pinned) offline
fresh() {
  rm -rf "$1"; mkdir -p "$1"; mkpkg "$1" 'module.exports = 1'
  printf '{"name":"root","version":"1.0.0","private":true,"dependencies":{"tam":"file:./tam.tgz"}}\n' > "$1/package.json"
  (cd "$1" && pnpm install --lockfile-only --offline --ignore-scripts --store-dir "$tmp/store.gen" >"$1/gen.log" 2>&1)
}
# inst <dir> <store>: the frozen offline install; log in <dir>/inst.log, exit status returned
inst() { rm -rf "$1/node_modules"; (cd "$1" && pnpm install --frozen-lockfile --ignore-scripts --offline --store-dir "$2" >"$1/inst.log" 2>&1); }
# tamper_caught <dir> <store>: 0 only when pnpm REFUSED the install with the integrity error and linked nothing
tamper_caught() { inst "$1" "$2"; local rc=$?; [ "$rc" -ne 0 ] && grep -q 'ERR_PNPM_TARBALL_INTEGRITY' "$1/inst.log" && [ ! -e "$1/node_modules/tam" ]; }

p="$tmp/p0"; fresh "$p"
if grep -Eq 'resolution: \{integrity: sha512-[A-Za-z0-9+/=]{86,}, tarball: file:tam.tgz\}' "$p/pnpm-lock.yaml"; then pass "setup: the offline lockfile pins the tarball's sha512"
else fail "setup: no sha512 in the generated lockfile" "$(head -c 300 "$p/gen.log")"; finish; fi
cp "$p/tam.tgz" "$tmp/orig.tgz"

# control
inst "$p" "$tmp/store.c"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$p/node_modules/tam/index.js" ]; then pass "control: the untampered tarball installs (--frozen-lockfile --ignore-scripts --offline, exit 0, package linked)"
else fail "control: the untampered tarball did not install (exit $rc)" "$(tail -n 3 "$p/inst.log" | head -c 300)"; fi

# tamper A: same name, different bytes
p="$tmp/pa"; fresh "$p"; mkpkg "$p" 'module.exports = 2'
if tamper_caught "$p" "$tmp/store.a"; then pass "tamper A: rebuilt tarball (different content) is refused with ERR_PNPM_TARBALL_INTEGRITY, nothing linked"
else fail "tamper A: a tampered tarball was NOT refused with the integrity error" "$(tail -n 3 "$p/inst.log" | head -c 300)"; fi
if grep -q 'Wanted "sha512-' "$p/inst.log"; then pass "tamper A: the error names the locked sha512 it wanted"
else fail "tamper A: no 'Wanted \"sha512-' in the error" "$(head -c 300 "$p/inst.log")"; fi

# tamper B: one byte appended
p="$tmp/pb"; fresh "$p"; printf 'x' >> "$p/tam.tgz"
if tamper_caught "$p" "$tmp/store.b"; then pass "tamper B: one appended byte is refused with ERR_PNPM_TARBALL_INTEGRITY, nothing linked"
else fail "tamper B: a one-byte-longer tarball was NOT refused with the integrity error" "$(tail -n 3 "$p/inst.log" | head -c 300)"; fi

# tamper C: a warm store that already holds the original must not accept the tampered bytes
p="$tmp/pc"; fresh "$p"; inst "$p" "$tmp/store.w" || fail "tamper C: warming the store failed" "$(tail -n 3 "$p/inst.log" | head -c 300)"
mkpkg "$p" 'module.exports = 3'
if tamper_caught "$p" "$tmp/store.w"; then pass "tamper C: with the original already in the store, the tampered tarball is still refused"
else fail "tamper C: a warm store let the tampered tarball through" "$(tail -n 3 "$p/inst.log" | head -c 300)"; fi

# non-vacuity: strip the integrity (what a hand-edited lockfile, or a pnpm that stopped checking, looks like) -- the same tampered
# tarball now installs, and the detector must report it as NOT caught. If this case were green with the detector saying "caught",
# the cases above would prove nothing.
p="$tmp/pm"; fresh "$p"; mkpkg "$p" 'module.exports = 4'
sed -i.b 's/integrity: sha512-[^,]*, //' "$p/pnpm-lock.yaml"; rm -f "$p/pnpm-lock.yaml.b"
if grep -q 'integrity:' "$p/pnpm-lock.yaml"; then fail "mutant: the integrity was not stripped from the lockfile"
elif tamper_caught "$p" "$tmp/store.m"; then fail "mutant: the detector reports a tampered tarball as caught although the lockfile carries no integrity (vacuous)"
elif [ -f "$p/node_modules/tam/index.js" ] && grep -q 'module.exports = 4' "$p/node_modules/tam/index.js"; then pass "mutant: without the lockfile integrity the tampered tarball installs and the detector says NOT caught (the tamper cases can fail)"
  echo "MUTATION-RED: lockfile-integrity-stripped"
else fail "mutant: expected the tampered tarball to install without integrity" "$(tail -n 3 "$p/inst.log" | head -c 300)"; fi

finish
