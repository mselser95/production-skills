#!/usr/bin/env bash
# install-baseline-guard.sh -- sourced by install-hosts-selftest.sh and install-hosts-mutations-selftest.sh (one guard, two
# suites). Needs $root (the repo root). The baseline fixture (scripts/tests/fixtures/install.base.sh.txt) is a byte-copy of
# install.sh at the commit its header names, EXCEPT for the substitutions its marker header declares, one per line:
#     # RENAMED <old string> -> <new string>
# baseline_matches applies exactly those literal substitutions to the committed script and demands byte equality with the
# fixture body: an undeclared difference fails, and so does a declared substitution that never occurs in the source.
# provenance: candidate; ttl: 2027-06-01; pinning: true

# baseline_matches <fixture> <source-file>: the fixture body == <source-file> with the declared renames applied.
baseline_matches() {
  local f="$1" src="$2" out ren o n
  out="$(mktemp "${TMPDIR:-/tmp}/baseline-guard.XXXXXX")" || return 1
  cp "$src" "$out"
  while IFS= read -r ren; do
    o="${ren#'# RENAMED '}"; n="${o#* -> }"; o="${o%% -> *}"
    [[ -n "$o" && "$o" != "$ren" ]] || { rm -f "$out"; return 1; }
    grep -qF -- "$o" "$out" || { rm -f "$out"; return 1; }                      # a declared rename that does not occur
    awk -v o="$o" -v n="$n" '{ r = ""; s = $0
      while ((i = index(s, o)) > 0) { r = r substr(s, 1, i - 1) n; s = substr(s, i + length(o)) }
      print r s }' "$out" > "$out.n" && mv "$out.n" "$out"
  done < <(sed -n '/^# BASELINE-FIXTURE-BEGIN/,/^# BASELINE-FIXTURE-END/{/^# RENAMED /p;}' "$f")
  sed '/^# BASELINE-FIXTURE-BEGIN/,/^# BASELINE-FIXTURE-END/d' "$f" | cmp -s - "$out"; local rc=$?
  rm -f "$out" "$out.n"; return "$rc"
}

# guard_baseline <fixture file>: not vacuous (differs from install.sh), and the committed script at its named commit
# (when reachable) plus the declared renames is the fixture.
guard_baseline() {
  local f="$1" sha src rc; : "${root:?install-baseline-guard: root must be set}"
  ! cmp -s "$f" "$root/install.sh" || return 1                 # must differ from the script under test
  sha="$(sed -n 's/.*install\.sh at commit \([0-9a-f]\{40\}\).*/\1/p' "$f" | head -n 1)"; [[ -n "$sha" ]] || return 1
  if git -C "$root" cat-file -e "$sha^{commit}" 2>/dev/null; then
    src="$(mktemp "${TMPDIR:-/tmp}/baseline-src.XXXXXX")" || return 1
    git -C "$root" show "$sha:install.sh" > "$src" || { rm -f "$src"; return 1; }
    baseline_matches "$f" "$src"; rc=$?; rm -f "$src"; return "$rc"
  else echo "     (baseline commit not reachable here: content check skipped, difference check ran)"; fi
}
