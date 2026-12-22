#!/usr/bin/env bash
# undefined-helper-check-selftest.sh -- scripts/undefined-helper-check.py: a shell selftest that CALLS A HELPER NOTHING
# DEFINES ("command not found", status 127, the cases behind it never run, the suite ends green: PR #219) is a finding.
# Every case is a scratch repo of a few files (no network, no container, python3 only) and, where a construct must NOT
# be read as a command or a definition, a REAL undefined call stands BESIDE it so the case cannot pass vacuously:
#   bad        an undefined helper in a function body, one after `&&`
#   good       defined here / in a sourced lib / by `function` / lifted by a sed range / probed by `command -v` -> exit 0
#   tokens     here-doc bodies (with command-looking lines and `name()` text), `# name()` comments, case pattern lists,
#              a multi-line array with a comment, strings, [[ ]]: none defines or calls anything; the real
#              undefined calls beside them are named, the ghosts are not
#   early      a top-level call before the definition line is a finding; a call inside a function body, or after the
#              definition, is not
#   arg        a function that runs "$2"/"$fn"/"$@" (also after shift) called with an undefined name is a finding; an
#              ordinary function called with a non-function argument is not
#   lift       a sed-range lift defines only the name it spells and only if some non-test script defines it; a lift
#              it cannot tie to a name is counted as `unresolved-lift`
#   untok      an unclosed here-doc is a finding (exit 1); an unreadable file exits 2 with one line, no traceback
#   header     the CI snapshot carries image tag, digest and the exact command
#   repo       the real tree has no finding
#   mutation   a copy of the detector with ONE detector neutered must go undetected on the case that guards it
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed - 2 no case ran.
# provenance: candidate; ttl: 2027-06-30; pinning: false
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
root=$(cd "$here/../.." && pwd)
chk="${UHC_SUBJECT:-$root/scripts/undefined-helper-check.py}"
ci="$root/scripts/undefined-helper-ci-commands.txt"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/uhc-selftest.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
pass=0 failed=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); printf 'FAIL %s\n' "$1" >&2; }

# run SUBJECT ROOT [args...] -> OUT (stdout+stderr), RC
run() { local s="$1" r="$2"; shift 2; OUT=$(python3 -B -I "$s" --root "$r" --ci-commands "$ci" "$@" 2>&1); RC=$?; }
has() { grep -c -F -- "$2" <<<"$1" || true; }
# scratch repo: fx NAME -> $tmp/NAME/scripts/tests
fx() { mkdir -p "$tmp/$1/scripts/tests/lib" "$tmp/$1/scripts"; }

# ---- bad: PR #219's shape
fx bad
cat >"$tmp/bad/scripts/tests/x-selftest.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
okmut() { local name="$1"; shift
  dispatch "alert-rules $name" _okmut "$@"; }
okmut one
true && ghost_helper arg
EOF
run "$chk" "$tmp/bad"
if [[ "$RC" -eq 1 && "$(has "$OUT" "x-selftest.sh:4 command 'dispatch'")" -eq 1 \
  && "$(has "$OUT" "x-selftest.sh:6 command 'ghost_helper'")" -eq 1 ]]; then ok; else bad "bad: want exit 1 naming dispatch:4 and ghost_helper:6, got rc=$RC: $OUT"; fi

# ---- good
fx good
cat >"$tmp/good/scripts/tests/lib/helpers.sh" <<'EOF'
lib_helper() { echo lib; }
EOF
cat >"$tmp/good/scripts/target-lib.sh" <<'EOF'
target_only_fn() { echo target; }
EOF
cat >"$tmp/good/scripts/lifted-src.sh" <<'EOF'
lifted() { echo lifted; }
EOF
cat >"$tmp/good/scripts/tests/y-selftest.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/helpers.sh
. "$here/lib/helpers.sh"
local_helper() { echo local; }
function kw_helper { echo kw; }
eval "$(sed -n '/^lifted() {/,/^}/p' "$here/../lifted-src.sh")"
local_helper; lib_helper; kw_helper; lifted
lib="$here/../target-lib.sh"
. "$lib"
target_only_fn
if command -v exotic-tool >/dev/null; then exotic-tool --x; fi
for ((i = 0; i < 3; i++)); do :; done
env -u SOMEVAR local_helper
EOF
run "$chk" "$tmp/good"
if [[ "$RC" -eq 0 ]]; then ok; else bad "good: want exit 0, got rc=$RC: $OUT"; fi

# ---- tokens: nothing below defines or calls anything; the REAL undefined calls (real_*) must be the only findings
fx tok
cat >"$tmp/tok/scripts/tests/t-selftest.sh" <<'EOF'
#!/usr/bin/env bash
# see undefC() and ghost_in_comment() for the history
cat >gen.sh <<'GEN'
void undefA() {}
undefB() { :; }
ghost_in_heredoc_cmd arg
GEN
real_after_heredoc
undefA
undefB
undefC
arr=(not_a_command also_not
  # a comment with an apostrophe: don't break the array
  third)
real_after_array
case "$1" in
  ghost_pattern | other) : ;;
  [nqt]) return 0 ;;
esac
real_after_case
[[ -n "$1" && "$1" != ghost_in_dbracket ]] && echo "ghost_in_string $(real_in_subst)"
echo 'ghost_in_single' "ghost_in_double" # ghost_in_comment
EOF
run "$chk" "$tmp/tok"
want="real_after_heredoc undefA undefB undefC real_after_array real_after_case real_in_subst"
miss=""
for w in $want; do [[ "$(has "$OUT" "command '$w'")" -eq 1 ]] || miss="$miss $w"; done
extra=$(grep -c -E "ghost_|not_a_command|also_not|third|other|gen\.sh" <<<"$OUT" || true)
if [[ "$RC" -eq 1 && -z "$miss" && "$extra" -eq 0 ]]; then ok; else bad "tokens: rc=$RC missing:[$miss] ghosts-reported:$extra: $OUT"; fi

# ---- early: top-level call before the definition
fx early
cat >"$tmp/early/scripts/tests/e-selftest.sh" <<'EOF'
#!/usr/bin/env bash
in_body() { later_ok; }
later_ok() { echo fine; }
early_one
early_one() { echo late; }
later_ok
in_body
same_line; same_line() { :; }
EOF
run "$chk" "$tmp/early"
if [[ "$RC" -eq 1 && "$(has "$OUT" "e-selftest.sh:4 'early_one' is called at top level before its definition")" -eq 1 \
  && "$(has "$OUT" "e-selftest.sh:8 'same_line' is called")" -eq 1 \
  && "$(grep -c 'undefined-helper: ' <<<"$OUT" || true)" -eq 2 ]]; then ok; else bad "early: want exactly early_one:4, same_line:8, got rc=$RC: $OUT"; fi

# ---- arg: a function that runs an argument as a command
fx arg
cat >"$tmp/arg/scripts/tests/a-selftest.sh" <<'EOF'
#!/usr/bin/env bash
dispatch() { local label="$1" fn="$2"; "$fn" "$label"; }
disp2() { shift; "$@"; }
plain() { echo "$1"; }
defined_fn() { :; }
dispatch one defined_fn
disp2 x defined_fn
plain not_a_function
dispatch two undef6
disp2 y undef7
dispatch three "$X"
EOF
run "$chk" "$tmp/arg"
if [[ "$RC" -eq 1 && "$(has "$OUT" "a-selftest.sh:9 command 'undef6'")" -eq 1 && "$(has "$OUT" "a-selftest.sh:10 command 'undef7'")" -eq 1 \
  && "$(grep -c 'undefined-helper: ' <<<"$OUT" || true)" -eq 2 ]]; then ok; else bad "arg: want undef6:9 and undef7:10 only, got rc=$RC: $OUT"; fi

# ---- lift: only the spelled name, only if a non-test script defines it; an unresolvable lift is counted
fx lift
cat >"$tmp/lift/scripts/probe.sh" <<'EOF'
real_probe_fn() { echo p; }
other_probe_fn() { echo o; }
EOF
cat >"$tmp/lift/scripts/tests/l-selftest.sh" <<'EOF'
#!/usr/bin/env bash
eval "$(sed -n '/^real_probe_fn() {/,/^}/p' "$1")"
eval "$(sed -n '/^spelled_but_nowhere() {/,/^}/p' "$1")"
real_probe_fn
other_probe_fn
spelled_but_nowhere
EOF
cat >"$tmp/lift/scripts/tests/m-selftest.sh" <<'EOF'
#!/usr/bin/env bash
. "$1"
EOF
run "$chk" "$tmp/lift"
if [[ "$RC" -eq 1 && "$(has "$OUT" "'other_probe_fn'")" -eq 1 && "$(has "$OUT" "'spelled_but_nowhere'")" -eq 1 \
  && "$(has "$OUT" "'real_probe_fn'")" -eq 0 && "$(has "$OUT" "unresolved-lift scripts/tests/m-selftest.sh:2")" -eq 1 \
  && "$(has "$OUT" "1 unresolved-lift note(s)")" -eq 1 ]]; then ok; else bad "lift: want other_probe_fn + spelled_but_nowhere, 1 note, got rc=$RC: $OUT"; fi

# ---- varsrc: `. "$var"` where the file assigns var="<expansion>/scripts/tests/lib/mutant.sh" once sources the repo's known mutant helper
# (also through a symlinked copy); a real undefined call stands beside it so the case cannot pass vacuously
fx varsrc
mkdir -p "$tmp/varsrc/scripts/linked"
cat >"$tmp/varsrc/scripts/tests/lib/mutant.sh" <<'EOF'
mut_init() { echo m; }
EOF
cat >"$tmp/varsrc/scripts/tests/v-selftest.sh" <<'EOF'
#!/usr/bin/env bash
v_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../scripts/tests/lib/mutant.sh"
if [[ -r "$v_lib" ]]; then
. "$v_lib"
mut_init
fi
real_undefined_v
EOF
ln -s ../tests/v-selftest.sh "$tmp/varsrc/scripts/linked/v-link-selftest.sh"
run "$chk" "$tmp/varsrc"
if [[ "$RC" -eq 1 && "$(has "$OUT" "'real_undefined_v'")" -eq 2 && "$(has "$OUT" "'mut_init'")" -eq 0 ]]; then ok; else bad "varsrc: want only real_undefined_v (file + symlink), mut_init resolved through the variable, got rc=$RC: $OUT"; fi

# ---- untok: an unclosed here-doc fails closed; an unreadable file exits 2 without a traceback
fx untok
printf '#!/usr/bin/env bash\ncat <<EOF\nnever closed\n' >"$tmp/untok/scripts/tests/u-selftest.sh"
run "$chk" "$tmp/untok"
if [[ "$RC" -eq 1 && "$(has "$OUT" "u-selftest.sh:2 untokenizable")" -eq 1 ]]; then ok; else bad "untok: want exit 1 untokenizable at :2, got rc=$RC: $OUT"; fi
run "$chk" "$tmp/untok" --files scripts/tests/gone-selftest.sh
if [[ "$RC" -eq 2 && "$(has "$OUT" "cannot read")" -eq 1 && "$(has "$OUT" "Traceback")" -eq 0 ]]; then ok; else bad "unreadable: want exit 2, one line, no traceback, got rc=$RC: $OUT"; fi

# ---- a relative or symlinked --root gives the same verdict as the absolute one (bad and good fixtures)
ln -s "$tmp/good" "$tmp/goodlink"
for fxn in bad good; do
  run "$chk" "$tmp/$fxn"; abs_out="$OUT"; abs_rc="$RC"
  OUT=$(cd "$tmp/$fxn" && python3 -B -I "$chk" --root . --ci-commands "$ci" 2>&1); rc1=$?; out1="$OUT"
  OUT=$(cd "$tmp" && python3 -B -I "$chk" --root "$fxn" --ci-commands "$ci" 2>&1); rc2=$?; out2="$OUT"
  if [[ "$rc1" -eq "$abs_rc" && "$rc2" -eq "$abs_rc" && "$out1" == "$abs_out" && "$out2" == "$abs_out" ]]; then ok; else bad "relative root ($fxn): abs rc=$abs_rc, '--root .' rc=$rc1, parent-relative rc=$rc2: $out1 / $out2"; fi
done
run "$chk" "$tmp/goodlink"
if [[ "$RC" -eq 0 ]]; then ok; else bad "symlinked root: want exit 0 like the real path, got rc=$RC: $OUT"; fi

# ---- header of the CI snapshot: provenance of what the allow list is made from
if [[ "$(grep -c -E '^# image: [a-z0-9.:-]+$' "$ci" || true)" -eq 1 \
  && "$(grep -c -E '^# digest: sha256:[0-9a-f]{64}$' "$ci" || true)" -eq 1 \
  && "$(grep -c -E "^# command: docker run .*compgen -c" "$ci" || true)" -eq 1 ]]; then ok; else bad "header: $ci needs '# image:', '# digest: sha256:<64 hex>' and '# command: docker run ... compgen -c' lines"; fi

# ---- the real tree is clean (the gate's own claim)
run "$chk" "$root"
if [[ "$RC" -eq 0 && "$(has "$OUT" " 0 finding(s)")" -eq 1 ]]; then ok; else bad "repo: the real tree has findings (rc=$RC): $OUT"; fi

# ---- mutations: ONE detector neutered at a time; the case that guards it must then go undetected
mutate() { # <name> <fixture> <python-replace-old> <python-replace-new>
  local m="$tmp/mut-$1.py"
  python3 -B -I - "$chk" "$m" "$3" "$4" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
if s.count(old) < 1:
    sys.exit(3)
open(dst, "w").write(s.replace(old, new))
PY
  if [[ $? -ne 0 ]]; then bad "mutation $1: the edit did not apply (the detector was reshaped; update this selftest)"; return 1; fi
  run "$m" "$tmp/$2"
}
p0=$pass
mutate emit bad 'findings.add((rel, ln, "undef", w))' 'pass' && { [[ "$RC" -eq 0 ]] && ok || bad "mutation emit: the neutered detector still reported the bad fixture (rc=$RC)"; }
if [[ $pass -gt $p0 ]]; then echo "MUTATION-RED: emit"; fi
p0=$pass
mutate early early 'findings.add((rel, ln, "early",' '(lambda *a: None)((rel, ln, "early",' && { [[ "$RC" -eq 0 ]] && ok || bad "mutation early: still reported (rc=$RC)"; }
if [[ $pass -gt $p0 ]]; then echo "MUTATION-RED: early"; fi
p0=$pass
mutate arg arg 'findings.add((rel, ln, "arg",' '(lambda *a: None)((rel, ln, "arg",' && { [[ "$(has "$OUT" "'undef6'")" -eq 0 ]] && ok || bad "mutation arg: still reported (rc=$RC)"; }
if [[ $pass -gt $p0 ]]; then echo "MUTATION-RED: arg"; fi
p0=$pass
mutate untok untok 'findings.add((rel, ln, "untok", what))' 'pass' && { [[ "$RC" -eq 0 ]] && ok || bad "mutation untok: still reported (rc=$RC)"; }
if [[ $pass -gt $p0 ]]; then echo "MUTATION-RED: untok"; fi
# the blocker of review 1: any `name()` text anywhere counts as a definition
p0=$pass
mutate textdef tok '    lx.text = text' '    lx.text = text; lx.defs |= set(re.findall(r"(?<![\w$])([A-Za-z_][A-Za-z0-9_]*)\(\)", text))' \
  && { [[ "$(has "$OUT" "command 'undefA'")" -eq 0 && "$(has "$OUT" "command 'undefC'")" -eq 0 ]] && ok || bad "mutation textdef: the text-harvest mutant was not caught by the tokens case"; }
if [[ $pass -gt $p0 ]]; then echo "MUTATION-RED: textdef"; fi

# the relative-root verdict depends on the root being normalised: without it the good fixture goes red from inside itself
p0=$pass
mutate norm good 'root = os.path.realpath(root)' 'pass' \
  && { OUT=$(cd "$tmp/good" && python3 -B -I "$tmp/mut-norm.py" --root . --ci-commands "$ci" 2>&1); [[ $? -ne 0 ]] && ok || bad "mutation norm: without root normalisation a relative root still passed (the case is vacuous)"; }
if [[ $pass -gt $p0 ]]; then echo "MUTATION-RED: root-normalisation"; fi

printf '%d ok, %d failed\n' "$pass" "$failed"
if [[ $((pass + failed)) -eq 0 ]]; then exit 2; fi
[[ "$failed" -eq 0 ]]
