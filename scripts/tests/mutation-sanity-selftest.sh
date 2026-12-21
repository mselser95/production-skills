#!/usr/bin/env bash
# mutation-sanity-selftest.sh -- scripts/mutation-sanity.sh reports exactly the NO-OP mutations of a selftest. Cases: a fixture selftest
# with one real sed mutation and one no-op reports ONLY the no-op (file:line, exit 1); a fixture with only real mutations exits 0; an
# invalid sed expression is reported; a dynamic expression is counted as unchecked, never as clean. Mutation of the tool: "every edit
# changed something" (the no-op comparison forced false) must go RED.
# Why: validators found vacuous in-selftest mutations repeatedly (notes/cycles/2026-12-20-vacuous-mutants.md).
# provenance: derived; invariant: a mutation that changes no byte of its target proves nothing (notes/cycles/2026-12-20-vacuous-mutants.md); ttl: 2027-03-20
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
# shellcheck disable=SC2016  # fixture text written with printf, no expansion wanted
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tool="${MUTATION_SANITY:-$root/scripts/mutation-sanity.sh}"
[[ -f "$tool" ]] || { echo "FAIL: missing $tool" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/mutation-sanity-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
bad=0; n=0
check() { n=$((n + 1)); if [[ "$2" == "$3" ]]; then echo "  ok   $1"; else echo "  FAIL $1 (expected '$2' got '$3')"; bad=$((bad + 1)); fi; }
mkdir -p "$T/r/scripts/tests"
printf 'echo one\nif [ "$a" = b ]; then echo two; fi\n' > "$T/r/scripts/subject.sh"
cat > "$T/r/scripts/tests/fix-selftest.sh" <<'FX'
subject="$root/scripts/subject.sh"
mut() { sed "$1" "$subject" > "$T/m.sh"; }
mut 's/echo one/echo ONE/'
mut 's/echo nothing-here/echo X/'
mut "s/$dyn/x/"
FX
out="$(bash "$tool" --root "$T/r" --files scripts/tests/fix-selftest.sh 2>&1)"; rc=$?
check "fixture: exit 1" 1 "$rc"
check "fixture: the no-op is reported at its line" 1 "$(grep -c 'no-op mutation: scripts/tests/fix-selftest.sh:4 ' <<<"$out")"
check "fixture: the real mutation is not reported" 0 "$(grep -c 'fix-selftest.sh:3 ' <<<"$out")"
check "fixture: exactly one finding" 1 "$(grep -c '^no-op mutation' <<<"$out")"
check "fixture: 2 checked, 1 unchecked (dynamic)" 1 "$(grep -c ' 2 checked, 1 no-op/invalid, 1 unchecked' <<<"$out")"
printf 'mut() { sed "$1" "$subject" > "$T/m.sh"; }\nsubject="$root/scripts/subject.sh"\nmut '"'"'s/echo one/echo 1/'"'"'\n' > "$T/r/scripts/tests/clean-selftest.sh"
bash "$tool" --root "$T/r" --files scripts/tests/clean-selftest.sh >/dev/null 2>&1; check "all-real fixture: exit 0" 0 "$?"
printf 'mut() { sed "$1" "$subject" > "$T/m.sh"; }\nsubject="$root/scripts/subject.sh"\nmut '"'"'s/\\(/x/'"'"'\n' > "$T/r/scripts/tests/bad-selftest.sh"
out="$(bash "$tool" --root "$T/r" --files scripts/tests/bad-selftest.sh 2>&1)"; rc=$?
check "invalid sed expression: reported, exit 1" "1 1" "$(grep -c '^invalid sed expression' <<<"$out") $rc"
# helper call shapes are read from the helper's DEFINITION: a label-first helper (sed -i "$2") is checked at position 2; a lib sourced
# later REdefines it (selftest: expr first, lib: label first) and the calls below the source line follow the lib's shape; a helper whose
# shape cannot be determined counts its sites as unchecked (never invalid, never a failure)
mkdir -p "$T/r/scripts/tests/lib"
printf 'mut() { sed -i "$2" "$subject"; }   # label first\n' > "$T/r/scripts/tests/lib/mutlib.sh"
cat > "$T/r/scripts/tests/lbl-selftest.sh" <<'FX'
subject="$root/scripts/subject.sh"
mut() { sed -e "$1" "$subject" > "$T/m.sh"; }
mut 's/echo one/echo ONE/'
. "$here/lib/mutlib.sh"
mut lbl 's/echo one/echo ONE/'
mut lbl2 's/echo one/echo 1/'
FX
out="$(bash "$tool" --root "$T/r" --files scripts/tests/lbl-selftest.sh 2>&1)"; rc=$?
check "label-first helper redefined by a sourced lib: all 3 sites checked, none invalid, exit 0" "0 0 3 checked, 0 no-op/invalid, 0 unchecked" "$rc $(grep -c 'invalid sed' <<<"$out") $(grep -o '3 checked, 0 no-op/invalid, 0 unchecked' <<<"$out")"
printf 'subject="$root/scripts/subject.sh"\nmut() { sed -i "$2" "$subject"; }\nmut lbl '"'"'s/echo one/echo ONE/'"'"'\nmut lbl2 '"'"'s/nothing-here/X/'"'"'\n' > "$T/r/scripts/tests/lbl2-selftest.sh"
out="$(bash "$tool" --root "$T/r" --files scripts/tests/lbl2-selftest.sh 2>&1)"; rc=$?
check "label-first helper: the real one is clean, the no-op is reported at its line (exit 1)" "1 1 1" "$rc $(grep -c 'no-op mutation: scripts/tests/lbl2-selftest.sh:4 ' <<<"$out") $(grep -c '2 checked, 1 no-op/invalid, 0 unchecked' <<<"$out")"
printf 'subject="$root/scripts/subject.sh"\nmut() { run_somehow "$@" "$subject"; }\nmut lbl '"'"'s/echo one/echo ONE/'"'"'\nmut lbl2 '"'"'s/nothing-here/X/'"'"'\n' > "$T/r/scripts/tests/unk-selftest.sh"
out="$(bash "$tool" --root "$T/r" --files scripts/tests/unk-selftest.sh 2>&1)"; rc=$?
check "unknown-shape helper: its 2 sites are unchecked, never invalid, exit 0" "0 0 1" "$rc $(grep -c 'invalid sed\|no-op mutation:' <<<"$out") $(grep -c '0 checked, 0 no-op/invalid, 2 unchecked' <<<"$out")"
# mutation of the tool: the comparison forced to "changed" must make the fixture case RED
sed 's/elif r.stdout == old:/elif False:/' "$tool" > "$T/mut-tool.sh"
if cmp -s "$tool" "$T/mut-tool.sh"; then check "mutation applied" yes no; else
  bash "$T/mut-tool.sh" --root "$T/r" --files scripts/tests/fix-selftest.sh >/dev/null 2>&1; mrc=$?
  check "MUTATION always-changed: the no-op fixture no longer exits 1 (case RED)" 1 "$([[ $mrc -eq 1 ]] && echo 0 || echo 1)"
fi
# python mutators: an unguarded helper (edit) and a wrapper (mut label file old new), one live and one no-op call each, plus a $'..' old
# string, a once-assigned dynamic sed expression and a deliberate old == new control (never a finding)
mkdir -p "$T/r/scripts/tests"
printf 'alpha line\nbeta\tline\n' > "$T/r/scripts/target.txt"
cat > "$T/r/scripts/tests/py-selftest.sh" <<'FX'
tgt="$root/scripts/target.txt"
edit() { # file old new
  python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
t = open(p).read()
open(p, "w").write(t.replace(old, new, 1))' "$@"
}
mut() { local label="$1" f="$2" old="$3" new="$4"
  edit "$work/$f" "$old" "$new"
}
edit "$tgt" 'alpha' 'ALPHA'
edit "$tgt" 'gamma-absent' 'x'
mut "live wrapper" scripts/target.txt 'beta' 'BETA'
mut "no-op wrapper" scripts/target.txt 'delta-absent' 'x'
mut "ansi-c old string" scripts/target.txt $'beta\tline' 'x'
mut "control" scripts/target.txt 'beta' 'beta'
word='alpha'
absent='zzz-absent'
sed "s/$word/A/" "$tgt" > "$T/m1"
sed "s/$absent/A/" "$tgt" > "$T/m2"
mutsed() { sed "$1" "$tgt" > "$T/m3"; }
mutsed "s/$word/B/"
mutsed "s/$absent/B/"
FX
out="$(bash "$tool" --root "$T/r" --files scripts/tests/py-selftest.sh 2>&1)"; rc=$?
check "python fixture: exit 1" 1 "$rc"
check "python fixture: the unguarded no-op is reported at its line (and only the two no-ops)" "2 1 1" "$(grep -c '^python no-op mutation' <<<"$out") $(grep -c "py-selftest.sh:13 edit 'gamma-absent'" <<<"$out") $(grep -c "py-selftest.sh:15 mut 'delta-absent'" <<<"$out")"
check "python fixture: live calls, the \$'..' string and the control are not findings" 0 "$(grep -cE "py-selftest.sh:(12|14|16|17) " <<<"$out")"
check "python fixture: 6 call sites, 5 checked, 2 vacuous, the control not counted as checked" 1 "$(grep -c 'python): 6 call sites, 5 checked, 2 vacuous' <<<"$out")"
check "dynamic sed: once-assigned literal expands, the absent one is the no-op" "1 1" "$(grep -c 'py-selftest.sh:24 ' <<<"$out") $(grep -c 'sed dynamic): 2 dynamic expressions resolved' <<<"$out")"
# mutation of the tool: the python absence test forced false must make the python fixture miss its no-ops (case RED)
sed 's/if o not in body:/if False:/' "$tool" > "$T/mut-tool2.sh"
if cmp -s "$tool" "$T/mut-tool2.sh"; then check "python mutation applied" yes no; else
  out2="$(bash "$T/mut-tool2.sh" --root "$T/r" --files scripts/tests/py-selftest.sh 2>&1)"
  check "MUTATION never-absent: the python no-ops are no longer reported (case RED)" 0 "$(grep -c '^python no-op mutation' <<<"$out2")"
fi
# repo-wide scan excludes the checker's own selftest by exact path (its fixture lines are not sites); explicit --files is never filtered
mkdir -p "$T/q/scripts/tests"
printf 'subject="$root/scripts/subject.sh"\nmut() { sed "$1" "$subject" > "$T/m.sh"; }\nmut "s/$dyn/x/"\n' > "$T/q/scripts/tests/mutation-sanity-selftest.sh"
printf 'subject="$root/scripts/subject.sh"\nmut() { sed "$1" "$subject" > "$T/m.sh"; }\nmut "s/$dyn/x/"\n' > "$T/q/scripts/tests/other-selftest.sh"
out="$(bash "$tool" --root "$T/q" 2>&1)"
check "repo-wide: the checker's own selftest is not scanned (only other-selftest's 1 site)" 1 "$(grep -c ' 0 checked, 0 no-op/invalid, 1 unchecked' <<<"$out")"
check "coverage line states checked N of M per kind" 1 "$(grep -c 'coverage): sed checked 0 of 1 sites (0.0%); python checked 0 of 0 sites (n/a%)' <<<"$out")"
out="$(bash "$tool" --root "$T/q" --files scripts/tests/mutation-sanity-selftest.sh 2>&1)"
check "explicit --files still scans the excluded file" 1 "$(grep -c ' 0 checked, 0 no-op/invalid, 1 unchecked' <<<"$out")"
sed 's/^EXCLUDED_FROM_REPO_SCAN=.*/EXCLUDED_FROM_REPO_SCAN=()/' "$tool" > "$T/mut-tool3.sh"
if cmp -s "$tool" "$T/mut-tool3.sh"; then check "exclusion mutation applied" yes no; else
  out3="$(bash "$T/mut-tool3.sh" --root "$T/q" 2>&1)"
  check "MUTATION exclusion removed: the selftest's sites are counted again (case RED)" 0 "$(grep -c ' 0 checked, 0 no-op/invalid, 1 unchecked' <<<"$out3")"
fi
# comment-only class (sed and python) and a CRLF target with a multi-line python old string
mkdir -p "$T/c/scripts/tests"
printf '# beta only in comment\n  # beta again\necho alpha\n' > "$T/c/scripts/sub.sh"
printf 'echo a\r\necho b\r\necho c\r\n' > "$T/c/scripts/crlf.sh"
cat > "$T/c/scripts/tests/co-selftest.sh" <<'FX'
tgt="$root/scripts/sub.sh"
crlf="$root/scripts/crlf.sh"
edit() { # file old new
  python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
t = open(p).read()
open(p, "w").write(t.replace(old, new, 1))' "$@"
}
mutsed() { sed "$1" "$tgt" > "$T/m3"; }
mutsed 's/beta/B/'
mutsed 's/alpha/A/'
edit "$tgt" 'beta' 'B'
edit "$tgt" 'alpha' 'A'
edit "$crlf" $'echo a\necho b' 'x'
FX
out="$(bash "$tool" --root "$T/c" --files scripts/tests/co-selftest.sh 2>&1)"; rc=$?
check "comment-only: exit 1, one sed and one python finding" "1 1 1 1" "$rc $(grep -c "^comment-only mutation: scripts/tests/co-selftest.sh:11 " <<<"$out") $(grep -c "^python no-op mutation (old string only on comment lines): scripts/tests/co-selftest.sh:13 " <<<"$out") $(grep -c -E '^(comment-only|python no-op)' <<<"$out" | sed 's/^2$/1/')"
check "comment-only: live sed/python calls and the CRLF multi-line old are not findings" 0 "$(grep -cE "co-selftest.sh:(12|14|15) " <<<"$out")"
check "comment-only: python 3 call sites all checked (CRLF normalised, not a false no-op)" 1 "$(grep -c 'python): 3 call sites, 3 checked, 1 vacuous' <<<"$out")"
# mutation of the tool: the comment masking disabled must make the comment-only fixture exit clean (case RED)
sed 's/^def mask_comments(text):/def mask_comments(text):\n    return text/' "$tool" > "$T/mut-tool4.sh"
if cmp -s "$tool" "$T/mut-tool4.sh"; then check "comment mutation applied" yes no; else
  out4="$(bash "$T/mut-tool4.sh" --root "$T/c" --files scripts/tests/co-selftest.sh 2>&1)"
  check "MUTATION comments never masked: the comment-only mutants are no longer reported (case RED)" 0 "$(grep -c -E '^(comment-only|python no-op)' <<<"$out4")"
fi
# mutation of the tool: CRLF not normalised must make the CRLF call a false no-op (case RED)
sed 's/body = body.replace("\\r\\n", "\\n");/body = body;/' "$tool" > "$T/mut-tool5.sh"
if cmp -s "$tool" "$T/mut-tool5.sh"; then check "crlf mutation applied" yes no; else
  out5="$(bash "$T/mut-tool5.sh" --root "$T/c" --files scripts/tests/co-selftest.sh 2>&1)"
  check "MUTATION CRLF not normalised: the CRLF site is reported as a false no-op (case RED)" 1 "$(grep -c 'co-selftest.sh:15 ' <<<"$out5")"
fi
# fail-closed: a selftest that cannot be read, a --files path that does not exist, no file at all, or no python3 is exit 2, never a quiet 0
mkdir -p "$T/u/scripts/tests"
printf 'subject="$root/scripts/subject.sh"\nmut() { sed "$1" "$subject" > "$T/m.sh"; }\nmut "s/a/b/"\n' > "$T/u/scripts/tests/ok-selftest.sh"
printf 'x\n' > "$T/u/scripts/tests/locked-selftest.sh"; chmod 000 "$T/u/scripts/tests/locked-selftest.sh"
out="$(bash "$tool" --root "$T/u" 2>&1)"; rc=$?
if [[ -r "$T/u/scripts/tests/locked-selftest.sh" ]]; then check "unreadable selftest (skipped: running as a user that can read chmod 000)" 1 1; else
  check "unreadable selftest: exit 2 naming the file" "2 1" "$rc $(grep -c 'locked-selftest.sh' <<<"$out")"; fi
out="$(bash "$tool" --root "$T/u" --files scripts/tests/ok-selftest.sh scripts/tests/gone-selftest.sh 2>&1)"; rc=$?
check "missing --files path: exit 2 naming it" "2 1" "$rc $(grep -c 'gone-selftest.sh' <<<"$out")"
mkdir -p "$T/e"
out="$(bash "$tool" --root "$T/e" 2>&1)"; rc=$?
check "zero files to scan: exit 2" 2 "$rc"
mkdir -p "$T/nopy"; bash_bin="$(command -v bash)"
out="$(PATH="$T/nopy" "$bash_bin" "$tool" --root "$T/u" --files scripts/tests/ok-selftest.sh 2>&1)"; rc=$?
check "python3 missing: exit 2 with a message (not 127)" "2 1" "$rc $(grep -c 'python3 is required' <<<"$out")"
sed 's/^    except OSError as e: skipped.append.*$/    except OSError: continue/' "$tool" > "$T/mut-tool6.sh"
if cmp -s "$tool" "$T/mut-tool6.sh"; then check "skip mutation applied" yes no; else
  bash "$T/mut-tool6.sh" --root "$T/u" --files scripts/tests/ok-selftest.sh scripts/tests/gone-selftest.sh >/dev/null 2>&1; rc=$?
  check "MUTATION silent continue restored: the missing file exits 0 again (case RED)" 0 "$rc"
fi
chmod 600 "$T/u/scripts/tests/locked-selftest.sh"
# non-git root, unreadable SUBdirectory: find's permission error must be exit 2 naming the path (not a quiet skip of its files)
mkdir -p "$T/g/scripts/tests" "$T/g/scripts/locked"
cp "$T/u/scripts/tests/ok-selftest.sh" "$T/g/scripts/tests/ok-selftest.sh"; printf 'x\n' > "$T/g/scripts/locked/hid-selftest.sh"; chmod 000 "$T/g/scripts/locked"
out="$(bash "$tool" --root "$T/g" 2>&1)"; rc=$?
if [[ -r "$T/g/scripts/locked" ]]; then check "unreadable subdir (skipped: running as a user that can read chmod 000)" 1 1; else
  check "unreadable subdir in a non-git root: exit 2 naming it" "2 1" "$rc $(grep -c 'scripts/locked' <<<"$out")"
  sed 's/^    if \[\[ \$frc -ne 0 \]\]; then$/    if false; then/' "$tool" > "$T/mut-tool7.sh"
  if cmp -s "$tool" "$T/mut-tool7.sh"; then check "find-status mutation applied" yes no; else
    bash "$T/mut-tool7.sh" --root "$T/g" >/dev/null 2>&1; rc=$?
    check "MUTATION find status check removed: the unreadable subdir exits 0 again (case RED)" 0 "$rc"
  fi
fi
chmod 755 "$T/g/scripts/locked"
# edge inputs, decided: an empty selftest is scanned with 0 call sites (exit 0); invalid UTF-8 is decoded with replacement and scanned (exit 0)
mkdir -p "$T/x/scripts/tests"; : > "$T/x/scripts/tests/empty-selftest.sh"
out="$(bash "$tool" --root "$T/x" 2>&1)"; rc=$?
check "empty selftest: scanned, 0 sites, exit 0" 0 "$rc"
printf 'mut() { sed "$1" "$subject" > m; }\nmut "s/\377\376/b/"\n' > "$T/x/scripts/tests/bin-selftest.sh"
out="$(bash "$tool" --root "$T/x" 2>&1)"; rc=$?
check "invalid UTF-8 selftest: no crash (exit 0 or 1, never a traceback)" "0" "$(grep -c Traceback <<<"$out")"
echo "mutation-sanity-selftest: $n cases, $bad failed"; [[ $bad -eq 0 ]]
