#!/usr/bin/env bash
# train-gates-selftest.sh -- scripts/train-gates.sh on fixture repos (never the real tree):
#   a changed file with SC2034 is FAIL; a clean change is ok; an SC2034 file NOT in BASE..HEAD is not linted; a missing shellcheck,
#   and a shellcheck of another version than the CI pin, are loud failures with the how-to-get text (no silent fallback);
#   a duplicate row in the mutation baseline is FAIL; and a copy of the script with the shellcheck gate skipped (the mutation)
#   passes the SC2034 fixture, which proves the FAIL comes from the gate. The pinned binary is stood in by a wrapper that reports
#   the pin and delegates to the shellcheck on PATH (the check needs a shellcheck to exist; its version is not the point here).
#   --shellcheck-unpinned PATH runs another version, marks gate line and summary UNPINNED + WARN; a copy without the marker lacks it.
#   Ends with "N ok".
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../train-gates.sh"
real_sc="$(command -v shellcheck || true)"
[[ -n "$real_sc" ]] || { echo "train-gates-selftest: needs a shellcheck on PATH to delegate to" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/train-gates.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# stub VERSION OUT: a shellcheck that reports VERSION and otherwise runs the real one
stub() { printf '#!/bin/sh\nif [ "$1" = --version ]; then printf "ShellCheck\\nversion: %s\\n"; exit 0; fi\nexec "%s" "$@"\n' "$1" "$real_sc" > "$2"; chmod +x "$2"; }
stub 0.10.0 "$tmp/sc-pin"; stub 0.11.0 "$tmp/sc-other"

mkfix() { # mkfix DIR : a repo with the script, the pin and a baseline table; one commit
  local d="$1"
  rm -rf "$d"; mkdir -p "$d/scripts" "$d/.github/workflows" "$d/benchmarks"
  cp "$script" "$d/scripts/train-gates.sh"
  printf 'steps:\n  - run: |\n      ver=v0.10.0\n' > "$d/.github/workflows/pr.yaml"
  printf '| selftest | cases |\n|---|---|\n| `a-selftest.sh` | 3 |\n| `b-selftest.sh` | 4 |\n' > "$d/benchmarks/mutation-baseline.md"
  printf '#!/usr/bin/env bash\nold_unused=1\necho "$old_unused"\n' > "$d/old.sh"
  printf 'x\n' > "$d/clean-base.txt"
  git -C "$d" init -q && git -C "$d" add -A && git -C "$d" commit -q -m base
}
commit() { git -C "$1" add -A && git -C "$1" commit -q -m change; }
gates() { # gates DIR SC [ARGS] : run the copy in DIR, shellcheck gate only, BASE=HEAD~1
  local d="$1" sc="$2"; shift 2
  (cd "$d" && TRAIN_SHELLCHECK="$sc" HOME="$d/home" bash scripts/train-gates.sh HEAD~1 HEAD --only "${ONLY:-shellcheck}" "$@" 2>&1)
}
LEAN=/usr/bin:/bin

d="$tmp/a"; mkfix "$d"
printf '#!/usr/bin/env bash\nunused=1\necho hi\n' > "$d/new.sh"; commit "$d"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 1 && "$out" == *"FAIL shellcheck"* && "$out" == *"SC2034"* && "$out" == *"new.sh"* ]] && pass || fail "SC2034 in a changed file not FAIL: rc=$rc $out"

d="$tmp/b"; mkfix "$d"
printf '#!/usr/bin/env bash\necho "hi"\n' > "$d/new.sh"; commit "$d"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 0 && "$out" == *"ok   shellcheck"* && "$out" == *"1 changed .sh"* ]] && pass || fail "clean change not ok: rc=$rc $out"

# old.sh carries an SC2034-free body; give an UNCHANGED file a finding and change only a text file: not linted
d="$tmp/c"; mkfix "$d"; printf '#!/usr/bin/env bash\nzz=1\n' > "$d/old.sh"; git -C "$d" add -A; git -C "$d" commit -q -m base2
printf 'y\n' > "$d/clean-base.txt"; commit "$d"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 0 && "$out" == *"0 changed .sh"* ]] && pass || fail "an unchanged file was linted: rc=$rc $out"

# missing shellcheck: empty PATH of it, no TRAIN_SHELLCHECK, empty HOME cache
d="$tmp/d"; mkfix "$d"; printf '#!/usr/bin/env bash\necho ok\n' > "$d/new.sh"; commit "$d"
out="$(cd "$d" && env -u TRAIN_SHELLCHECK PATH="$LEAN" HOME="$d/home" bash scripts/train-gates.sh HEAD~1 HEAD --only shellcheck 2>&1)"; rc=$?
[[ $rc -eq 1 && "$out" == *"FAIL shellcheck"* && "$out" == *"0.10.0"* && "$out" == *"get it:"* ]] && pass || fail "missing shellcheck not loud: rc=$rc $out"

# another version only: no fallback
out="$(cd "$d" && TRAIN_SHELLCHECK="$tmp/sc-other" PATH="$LEAN" HOME="$d/home" bash scripts/train-gates.sh HEAD~1 HEAD --only shellcheck 2>&1)"; rc=$?
[[ $rc -eq 1 && "$out" == *"NOT falling back"* && "$out" != *"changed .sh"* ]] && pass || fail "wrong version fell back: rc=$rc $out"

# duplicate row in the mutation baseline
d="$tmp/e"; mkfix "$d"; printf '| `a-selftest.sh` | 3 |\n' >> "$d/benchmarks/mutation-baseline.md"; commit "$d"
printf '#!/bin/sh\nexit 0\n' > "$d/scripts/mutation-baseline.sh"
out="$(ONLY=baseline gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 1 && "$out" == *"FAIL baseline"* && "$out" == *"duplicate rows"* && "$out" == *"a-selftest.sh"* ]] && pass || fail "duplicate row not FAIL: rc=$rc $out"

# baseline gate: BASE table vs HEAD table (set TBL to the HEAD table text)
blfix() { # blfix DIR TABLE_PRINTF_ARGS... : mkfix then replace the table and commit
  local d="$1"; shift; mkfix "$d"; printf "$@" > "$d/benchmarks/mutation-baseline.md"; commit "$d"
}
HDR='| selftest | cases |\n|---|---|\n'
d="$tmp/bl1"; blfix "$d" "$HDR"'| `a-selftest.sh` | 2 |\n| `b-selftest.sh` | 4 |\n'
out="$(ONLY=baseline gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 1 && "$out" == *"FAIL baseline"* && "$out" == *"count decreased: a-selftest.sh 3 -> 2"* ]] && pass || fail "decreased count not FAIL: rc=$rc $out"
d="$tmp/bl2"; blfix "$d" "$HDR"'| `a-selftest.sh` | 3 |\n'
out="$(ONLY=baseline gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 1 && "$out" == *"row removed: b-selftest.sh"* ]] && pass || fail "removed row not FAIL: rc=$rc $out"
d="$tmp/bl3"; blfix "$d" 'this is not a table\n| garbled | row |\n'
out="$(ONLY=baseline gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 1 && "$out" == *"0 parseable rows"* && "$out" == *"nothing to judge"* ]] && pass || fail "garbled table not FAIL: rc=$rc $out"
d="$tmp/bl4"; blfix "$d" "$HDR"'| `a-selftest.sh` | 5 |\n| `b-selftest.sh` | 4 |\n| `c-selftest.sh` | 9 |\n'
out="$(ONLY=baseline gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 0 && "$out" == *"ok   baseline"* && "$out" == *"info increased: a-selftest.sh 3 -> 5"* && "$out" == *"info added: c-selftest.sh = 9"* ]] && pass || fail "increase/addition not ok+info: rc=$rc $out"
# the mutation: a comparison that always passes is caught by the decrease fixture (RED)
cp "$tmp/bl1/scripts/train-gates.sh" "$tmp/bl1/scripts/train-gates.sh.orig"
sed -i.bak 's/exit bad$/exit 0/' "$tmp/bl1/scripts/train-gates.sh"; rm -f "$tmp/bl1/scripts/train-gates.sh.bak"
cmp -s "$tmp/bl1/scripts/train-gates.sh" "$tmp/bl1/scripts/train-gates.sh.orig" && fail "baseline mutation did not apply" || pass
out="$(ONLY=baseline gates "$tmp/bl1" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 0 ]] && pass || fail "always-pass comparison still FAILs (mutation not RED-detectable): rc=$rc $out"

# an unknown gate and a bad ref are usage errors
out="$(ONLY=nope gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 2 ]] && pass || fail "unknown gate not exit 2: rc=$rc $out"
out="$(cd "$d" && bash scripts/train-gates.sh nosuchref HEAD 2>&1)"; rc=$?
[[ $rc -eq 2 ]] && pass || fail "bad ref not exit 2: rc=$rc $out"

# the mutation: the shellcheck gate skipped passes the SC2034 fixture
d="$tmp/m"; mkfix "$d"; printf '#!/usr/bin/env bash\nunused=1\necho hi\n' > "$d/new.sh"; commit "$d"
sed -i.bak 's/^gate_shellcheck() {$/gate_shellcheck() { return 0/' "$d/scripts/train-gates.sh"; rm -f "$d/scripts/train-gates.sh.bak"
grep -q 'gate_shellcheck() { return 0' "$d/scripts/train-gates.sh" && pass || fail "mutation did not apply"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 0 ]] && pass || fail "mutated script (shellcheck skipped) still FAILs: rc=$rc $out"

# --shellcheck-unpinned: another version runs, marked UNPINNED, with the WARN last
d="$tmp/u"; mkfix "$d"; printf '#!/usr/bin/env bash\necho "hi"\n' > "$d/new.sh"; commit "$d"
out="$(cd "$d" && env -u TRAIN_SHELLCHECK PATH="$LEAN" HOME="$d/home" bash scripts/train-gates.sh HEAD~1 HEAD --only shellcheck --shellcheck-unpinned "$tmp/sc-other" 2>&1)"; rc=$?
[[ $rc -eq 0 && "$out" == *"ok   shellcheck"*"(UNPINNED shellcheck 0.11.0, CI uses v0.10.0)"* && "$out" == *"1 changed .sh"* \
  && "$(printf '%s\n' "$out" | tail -n 1)" == "WARN:"*"NOT CI-equivalent" ]] && pass || fail "unpinned run lacks marker/WARN: rc=$rc $out"

# unpinned with a finding: FAIL (UNPINNED ...) and the WARN still last
d="$tmp/u2"; mkfix "$d"; printf '#!/usr/bin/env bash\nunused=1\necho hi\n' > "$d/new.sh"; commit "$d"
out="$(cd "$d" && PATH="$LEAN" HOME="$d/home" bash scripts/train-gates.sh HEAD~1 HEAD --only shellcheck --shellcheck-unpinned "$tmp/sc-other" 2>&1)"; rc=$?
[[ $rc -eq 1 && "$out" == *"FAIL shellcheck"*"(UNPINNED shellcheck 0.11.0"* && "$out" == *"SC2034"* && "$(printf '%s\n' "$out" | tail -n 1)" == "WARN:"* ]] && pass || fail "unpinned finding not FAIL (UNPINNED): rc=$rc $out"

# no flag, only another version available (env var and PATH both offer it): fails as before, no UNPINNED, no WARN
out="$(cd "$d" && TRAIN_SHELLCHECK="$tmp/sc-other" PATH="$tmp:$LEAN" HOME="$d/home" bash scripts/train-gates.sh HEAD~1 HEAD --only shellcheck 2>&1)"; rc=$?
[[ $rc -eq 1 && "$out" == *"NOT falling back"* && "$out" != *"UNPINNED"* && "$out" != *"WARN"* ]] && pass || fail "no-flag run fell back: rc=$rc $out"

# the mutation: a copy that drops the UNPINNED marker is caught by the marker assertion (RED)
d="$tmp/um"; mkfix "$d"; printf '#!/usr/bin/env bash\necho "hi"\n' > "$d/new.sh"; commit "$d"
sed -i.bak 's/ (UNPINNED shellcheck/ (shellcheck/' "$d/scripts/train-gates.sh"; rm -f "$d/scripts/train-gates.sh.bak"
out="$(cd "$d" && PATH="$LEAN" HOME="$d/home" bash scripts/train-gates.sh HEAD~1 HEAD --only shellcheck --shellcheck-unpinned "$tmp/sc-other" 2>&1)"; rc=$?
[[ "$out" != *"(UNPINNED shellcheck"* ]] && pass || fail "marker-dropping mutation did not apply: $out"

# host preamble: present script (exit 1 on purpose: it must not change the exit code), absent script, checkout and dirty-file checks
d="$tmp/h"; mkfix "$d"
printf '#!/bin/sh\necho "present     git    2.0"\necho "MISSING       PyYAML  not importable"\necho "WRONG-VERSION yq     have 1, pinned 2"\necho "summary: 2"\nexit 1\n' > "$d/scripts/host-deps-check.sh"
git -C "$d" add -A; git -C "$d" commit -q -m hostdeps
printf '#!/usr/bin/env bash\necho "hi"\n' > "$d/new.sh"; commit "$d"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 0 && "$out" == *"host: MISSING"*"PyYAML"* && "$out" == *"host: WRONG-VERSION"*"yq"* && "$out" != *"host: present"* && "$out" == *"ok   shellcheck"* ]] && pass || fail "host preamble not printed / changed exit: rc=$rc $out"
d="$tmp/a"; out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ "$(printf '%s\n' "$out" | grep -c '^host:')" -eq 1 && "$out" == *"host: scripts/host-deps-check.sh is absent"* ]] && pass || fail "absent case not exactly one host line: rc=$rc $out"

# a checkout that is not HEAD (here HEAD~1 checked out, gate asked about the newer commit): FAIL with the message
d="$tmp/co"; mkfix "$d"; printf '#!/usr/bin/env bash\necho "hi"\n' > "$d/new.sh"; commit "$d"
newsha="$(git -C "$d" rev-parse HEAD)"; basesha="$(git -C "$d" rev-parse HEAD~1)"; git -C "$d" checkout -q --detach HEAD~1
out="$(cd "$d" && TRAIN_SHELLCHECK="$tmp/sc-pin" HOME="$d/home" bash scripts/train-gates.sh "$basesha" "$newsha" --only shellcheck 2>&1)"; rc=$?
[[ $rc -eq 1 && "$out" == *"run train-gates in a checkout of "* && "$out" != *"ok   shellcheck"* ]] && pass || fail "mismatched checkout not FAIL: rc=$rc $out"

# a dirty linted file: FAIL; a dirty file the gate does not lint is not
d="$tmp/dt"; mkfix "$d"; printf '#!/usr/bin/env bash\necho "hi"\n' > "$d/new.sh"; commit "$d"
printf '#!/usr/bin/env bash\nunused=1\n' > "$d/new.sh"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 1 && "$out" == *"run train-gates in a checkout of HEAD"* && "$out" == *"new.sh"* && "$out" != *"shellcheck "[0-9]* ]] && pass || fail "dirty linted file not FAIL: rc=$rc $out"
git -C "$d" checkout -q -- new.sh; printf 'zz\n' >> "$d/clean-base.txt"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -eq 0 && "$out" == *"ok   shellcheck"* ]] && pass || fail "dirty unlinted file wrongly FAILed: rc=$rc $out"

# the mutation: a copy that skips the checkout check is caught by the dirty-file fixture (RED)
d="$tmp/cm"; mkfix "$d"; printf '#!/usr/bin/env bash\necho "hi"\n' > "$d/new.sh"; commit "$d"
sed -i.bak 's/^check_checkout() {$/check_checkout() { return 0/' "$d/scripts/train-gates.sh"; rm -f "$d/scripts/train-gates.sh.bak"
grep -q 'check_checkout() { return 0' "$d/scripts/train-gates.sh" && pass || fail "checkout mutation did not apply"
printf '#!/usr/bin/env bash\nunused=1\n' > "$d/new.sh"
out="$(gates "$d" "$tmp/sc-pin")"; rc=$?
[[ $rc -ne 0 && "$out" != *"run train-gates in a checkout"* ]] && pass || fail "checkout-skipping mutation not distinguishable: rc=$rc $out"

echo "$ok ok"
[[ $bad -eq 0 ]]
