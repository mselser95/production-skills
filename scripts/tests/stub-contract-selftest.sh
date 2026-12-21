#!/usr/bin/env bash
# stub-contract-selftest.sh -- (1) scripts/stub-exit-check.py, the static probe that flags a selftest stub of a real tool
# with no explicit failure path, over fixtures, the repo itself and two mutants; (2) contract cases that run the REAL tool
# where it can run hermetically (real gh against a closed loopback port through the real ci-status.sh; real curl against a
# closed loopback port through grype-db-pin.sh), because a stub that cannot fail hides how the code under test treats a real failure.
# Why: the pre-push guard's stop-the-line check never refused a red; its selftest stubbed ci-status.sh exiting 0 for every verdict.
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
# derived-from: the probe header (rule, allowlist, exit codes) -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
probe="$here/scripts/stub-exit-check.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/stub-contract.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
want() { # <name> <want rc> <got rc> [<text> <needle>]
  if [[ "$2" == "$3" && ( -z "${5:-}" || "$4" == *"$5"* ) ]]; then pass "$1"; else fail "$1" "rc=$3 want $2 ${5:+needle '$5'} out: $(head -c 200 <<<"${4:-}")"; fi
}
run_probe() { local p="$1"; shift; out="$(python3 -I -B "$p" "$@" 2>&1)"; rc=$?; }

# ---- fixtures: one tree per shape
mk() { rm -rf "$tmp/t"; mkdir -p "$tmp/t/scripts/tests"; : >"$tmp/t/scripts/stub-exit-allow.tsv"; }
put() { cat >"$tmp/t/scripts/tests/x-selftest.sh"; }
mk; put <<'X'
cat >"$d/gh" <<'GH'
#!/bin/sh
echo ok
GH
X
run_probe "$probe" --root "$tmp/t"; want "heredoc stub of gh that cannot fail is flagged with file:line" 1 "$rc" "$out" "x-selftest.sh:1: stub of \`gh\`"
mk; put <<'X'
cat >"$d/gh" <<'GH'
#!/bin/sh
[ "$1" = api ] || exit 9
GH
X
run_probe "$probe" --root "$tmp/t"; want "heredoc stub with an explicit exit 9 is clean" 0 "$rc" "$out" "0 findings"
mk; put <<'X'
printf '#!/bin/sh\necho ok\n' >"$d/docker"
X
run_probe "$probe" --root "$tmp/t"; want "one-line printf stub of docker that cannot fail is flagged" 1 "$rc" "$out" "stub of \`docker\`"
mk; put <<'X'
printf '#!/bin/sh\necho ok\nexit 1\n' >"$d/docker"
X
run_probe "$probe" --root "$tmp/t"; want "printf stub ending \\nexit 1\\n is clean" 0 "$rc" "$out" "0 findings"
mk; put <<'X'
printf '#!/bin/sh\nexec "%s" "$@"\n' "$real" >"$d/git"
X
run_probe "$probe" --root "$tmp/t"; want "a stub that hands over to the real tool (exec) is clean" 0 "$rc" "$out" "0 findings"
mk; put <<'X'
printf '#!/bin/sh\nexit "${FK_RC:-0}"\n' >"$d/pnpm"
X
run_probe "$probe" --root "$tmp/t"; want "exit \"\${VAR}\" (a driven code) counts as a failure path" 0 "$rc" "$out" "0 findings"
mk; put <<'X'
printf '#!/bin/sh\nexit 0\n' >"$d/not-a-real-tool-name"
X
run_probe "$probe" --root "$tmp/t"; want "a file that is not a known tool is not a stub of one" 0 "$rc" "$out" "0 stubs"
# allowlist
mk; put <<'X'
printf '#!/bin/sh\necho ok\n' >"$d/node"
X
printf 'scripts/tests/x-selftest.sh\tnode\tanswers node -p only\n' >"$tmp/t/scripts/stub-exit-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an allowlisted stub (file + tool + reason) is clean" 0 "$rc" "$out" "0 findings"
printf 'scripts/tests/x-selftest.sh\tnode\n' >"$tmp/t/scripts/stub-exit-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an allowlist row without a reason is refused (exit 2)" 2 "$rc" "$out" "without a reason"
printf 'scripts/tests/gone-selftest.sh\tnode\tr\n' >"$tmp/t/scripts/stub-exit-allow.tsv"
run_probe "$probe" --root "$tmp/t"; want "an allowlist row nothing matches is a finding (stale)" 1 "$rc" "$out" "stale allowlist row"
# the repo itself
run_probe "$probe" --root "$here"; want "the repo's own selftests: every flagged stub is allowlisted with a reason" 0 "$rc" "$out" "0 findings"
n="$(grep -oE '[0-9]+ stubs' <<<"$out" | grep -oE '[0-9]+')"
if [[ "${n:-0}" -ge 50 ]]; then pass "the scan reaches the repo's stubs ($n seen, >= 50: not vacuous)"; else fail "scan vacuous" "stubs seen: ${n:-none}"; fi

# ---- mutants of the probe: each must turn a case above RED (here: the verdict flips on the matching fixture)
mut() { # <name> <sed expr> <fixture 0=flagged 1=clean>
  sed "$2" "$probe" >"$tmp/mut.py"; cmp -s "$probe" "$tmp/mut.py" && { fail "mutant $1: the patch did not apply"; return; }
  mk; if [[ "$3" == flagged ]]; then printf 'printf "#!/bin/sh\\necho ok\\n" >"$d/gh"\n' | put; else printf 'printf "#!/bin/sh\\nexit 3\\n" >"$d/gh"\n' | put; fi
  run_probe "$tmp/mut.py" --root "$tmp/t"
  { [[ "$3" == flagged && $rc -eq 0 ]] || [[ "$3" == clean && $rc -eq 1 ]]; } && echo "MUTATION-RED: $1"
  if [[ "$3" == flagged && $rc -eq 0 ]] || [[ "$3" == clean && $rc -eq 1 ]]; then pass "mutant $1 is RED (the verdict flipped on its fixture)"; else fail "mutant $1 survived" "rc=$rc"; fi
}
mut "every stub passes (FAIL.search always true)" 's/if FAIL.search(body):/if True:/' flagged
mut "no stub passes (FAIL.search always false)" 's/if FAIL.search(body):/if False:/' clean
mut "tool filter dropped to nothing" 's/if base(m.group(1)) in TOOLS:/if False:/' flagged

# ---- contract: the REAL gh through the REAL ci-status.sh (closed loopback port: no network, a real connection refusal)
if command -v gh >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
  mkdir -p "$tmp/ghcfg"; mkdir -m 700 "$tmp/cc"
  sha="$(git -C "$here" rev-parse HEAD 2>/dev/null || echo 0000000000000000000000000000000000000000)"
  gh_refused() { # <ci-status script> -> $out $rc $err
    rm -rf "$tmp/cc"; mkdir -m 700 "$tmp/cc"
    out="$(GH_HOST=127.0.0.1:9 GH_ENTERPRISE_TOKEN=x GH_TOKEN=x GH_CONFIG_DIR="$tmp/ghcfg" CI_STATUS_CACHE_DIR="$tmp/cc" CI_STATUS_REPO=o/r CI_STATUS_LOCK_WAIT=1 \
          timeout 60 bash "$1" conclusion "$sha" 2>"$tmp/cs.err")"; rc=$?; err="$(cat "$tmp/cs.err")"
  }
  gh_holds() { [[ "$out" == unknown && $rc -eq 3 && "$err" == *"last fetch failed"* ]]; }
  gh_refused "$here/scripts/ci-status.sh"
  if gh_holds; then pass "real gh refused: ci-status prints exactly 'unknown', exits 3 (no run), names the failed fetch"
  else fail "real gh refused" "out='$out' rc=$rc err=$(head -c 160 <<<"$err")"; fi
  sed 's/echo unknown; return 3/echo success; return 0/' "$here/scripts/ci-status.sh" >"$tmp/cs-mut.sh"
  if cmp -s "$here/scripts/ci-status.sh" "$tmp/cs-mut.sh"; then fail "mutant ci-status: the patch did not apply"
  else gh_refused "$tmp/cs-mut.sh"; if gh_holds; then fail "mutant ci-status survived: a failed fetch reported as success went unseen"; else pass "mutant ci-status (a failed fetch reads success) is RED through the real gh"; fi; fi
  ! gh_holds && echo "MUTATION-RED: ci-status-failed-fetch-reads-success"
else echo "skip real-gh contract: gh or git not on PATH (CI has both)"; fi

# ---- contract: the REAL curl through grype-db-pin.sh (a refused download must abort, leave no marker, never reach grype)
if command -v curl >/dev/null 2>&1; then
  sum="$(printf 'x' | shasum -a 256 | cut -d' ' -f1)"
  printf 'GRYPE_DB_URL=https://127.0.0.1:9/db.tar.zst\nGRYPE_DB_SHA256=%s\n' "$sum" >"$tmp/pin"
  printf '#!/bin/sh\necho reached >>"%s/grype.calls"\nexit 97\n' "$tmp" >"$tmp/grype"; chmod +x "$tmp/grype"
  out="$(GRYPE_DB_PIN_FILE="$tmp/pin" GRYPE_DB_PIN_GRYPE="$tmp/grype" timeout 60 bash "$here/scripts/grype-db-pin.sh" prepare "$tmp/dbdir" "$tmp/vs" 2>&1)"; rc=$?
  if [[ $rc -ne 0 && ! -e "$tmp/grype.calls" && ! -e "$tmp/dbdir/pinned.sha256" ]]; then pass "real curl refused: grype-db-pin exits non-zero (rc=$rc), grype never runs, no marker written"
  else fail "real curl refused" "rc=$rc calls=$(ls "$tmp/grype.calls" 2>&1 | head -1) out=$(head -c 160 <<<"$out")"; fi
else echo "skip real-curl contract: curl not on PATH"; fi

echo "$ok ok, $bad failed"
[[ $bad -eq 0 && $ok -gt 0 ]] || exit 1
