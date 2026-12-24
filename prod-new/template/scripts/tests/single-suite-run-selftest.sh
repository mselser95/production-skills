#!/usr/bin/env bash
# single-suite-run-core.sh -- the engine of the suite-run selftest (run whole as scripts/tests/single-suite-run-selftest.sh in a
# scaffolded repo; split into three parts here, see PARTS below). It is the verifier of verify-standard.sh's "the suite
# runs ONCE, and the probe runs it" block (rows tests / race / coverage /
# coverage-ratchet).
#
# THE CONTRACT UNDER TEST. The probe itself runs `go test ./... -race -count=1`
# (explicit flags, scope ./..., exit status read directly). `tests` and `race`
# come from that run ALONE, and only with positive evidence: exit 0 AND an `ok`
# line for every package that has test files, with GOFLAGS cleared; packages
# whose files differ under the race tag are ALSO run plain for `tests`. Nothing
# the repo's coverage.sh does can influence those two rows. If coverage.sh opts
# in (`# coverage-script-api: 2` plus a valid `--print-coverpkg` answer; it then
# also honours `COVERAGE_PROFILE`) the probe adds coverage flags to the SAME run and
# hands the profile back, so the suite executes once; otherwise coverage.sh runs
# as before (two executions). Earlier designs inferred the race verdict from
# what the script chose to run and leaked a new way every round, which is why
# the scenarios below are ATTACKS on that inference, not just happy paths.
#
# PARTS. The repo runs this suite as single-suite-run-{a,b,c}-selftest.sh, three processes the selftest pool runs in
# parallel (the whole took 103 s on a CI shard and set its floor). Each wrapper sets SSR_PART and sources this file; the
# scenarios are partitioned by the ssr_owner table below: a scenario that no part owns, or a table id that matches no
# scenario, is a hard FAIL in EVERY part, so a case cannot fall out of the union unnoticed. Cases outside the part
# are not run and not counted (SKIP). SSR_PART unset = every scenario (the scaffolded repo's single suite); an unknown
# value exits 2.
#
# SCENARIOS (the count is derived at run time, not written here):
#   A  opted-in script, healthy            one execution, four rows PASS
#   B  a real data race                    race FAIL; tests PASS (plain red-path
#                                          run); coverage + ratchet unmodified
#   C  a failing test                      tests, race, coverage, ratchet FAIL
#   D  legacy script + race                race FAIL
#   E  floor miss (opted-in and legacy)    tests/race PASS, coverage FAIL
#   F  -race rejected (no cgo)             race FAIL naming the cause
#   G  a package with tests prints no `ok` NOT certified: race FAIL
#   H  reviewer attacks on a legacy script, each over a racy suite AND a red one:
#      racefalse (-race=false after the flag), goflagsappend, pipeswallow
#      (pipe that eats go test's exit), jsonswallow, subset (./p/... only),
#      shortflag (-short -run)             none can produce tests/race PASS
#   I  an opted-in script that LIES about its coverpkg (two lines / a subset)
#                                          cannot change tests/race
#   J  legacy healthy                      two executions, rows correct
#   K  a no-test package that fails to build: ok lines alone would pass it
#   O  race_diagnose carries non-test causes (no cgo, covermode)
#   P  THE v4 BLOCKER: a test skipped under -race that FAILS without it
#                                          tests FAIL, race PASS
#   Q  a package whose only test file is //go:build !race
#                                          race PASS, tests PASS running it plain
#   S  inherited GOFLAGS (-run=^$, -skip=., -short) over a red suite
#                                          tests/race FAIL, never PASS
#   S2 an inherited GOFLAGS=-tags=... must not reach `go list` alone (the expected
#      set would name a package the cleared run never tests)
#   T  an inherited COVERAGE_PROFILE over a red suite: coverage FAIL
#   U  a legacy script that only MENTIONS the opt-in words: not opted in
#   V  an api-2 script whose --print-coverpkg exits non-zero: not opted in
#   V2 ...or answers with two lines, a foreign package, or past the timeout;
#      a valid `./p/...` pattern IS opted in
#   Q2 a divergent package's plain run that prints no ok line: tests FAIL
#   W  `go list` fails while go test exits 0: race NOT certified
#   X  a cached green result over a now-red suite: -count=1 sees it
#   R  BROWNFIELD ONLY: the repo's own scripts/coverage.sh is exercised for the
#      modes it supports (`--print-coverpkg` live; `COVERAGE_PROFILE` on a
#      profile taken from one small package, asserting it prints the
#      "evaluating supplied profile" line and runs no go test)
#
# HOW IT TESTS. It lifts the probe's REAL block out of verify-standard.sh by
# anchor (the END anchor must be seen too) and evals it inside a fixture module
# with a `go` shim on PATH that counts `go test` invocations.
#
# WHAT IS AND IS NOT GUARANTEED. The fixtures run a built-in reference script
# (and the scaffold template's script when this file sits beside it). A
# brownfield repo's own coverage.sh generally cannot run inside a throwaway
# module, so scenarios A-J do NOT prove that script's behaviour; scenario R
# covers its two opt-in modes in the repo itself, and nothing here proves its
# floor/ratchet logic (that is coverage-ratchet-selftest.sh's job).
set -uo pipefail

SSR_PART="${SSR_PART-all}"
case "$SSR_PART" in all|a|b|c) ;; *) echo "single-suite-run: FAIL -- SSR_PART must be a, b, c (or unset for the whole suite), got '$SSR_PART'" >&2; exit 2 ;; esac
# scenario id -> owning part. Sized by measured wall time so the three parts are about equal.
SSR_IDS="A B C D E F G J K O T U V H Q Q2 S2 W X I P S V2 R"
ssr_owner() { # sets OWN
  case "$1" in
    A|B|C|D|E|F|G|J|K|O|T|U|V) OWN=a ;;
    H|Q|Q2|S2|W|X) OWN=b ;;
    I|P|S|V2|R) OWN=c ;;
    *) OWN=none ;;
  esac
}
SKIP=0; SEEN=" "

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe=""; coverage_sh=""
for c in "${here}/verify-standard.sh" "${here}/../verify-standard.sh"; do
  [[ -f "$c" ]] && { probe="$c"; break; }
done
for c in "${here}/../../prod-new/template/scripts/coverage.sh" "${here}/../coverage.sh" "${here}/../../scripts/coverage.sh"; do
  [[ -f "$c" ]] && { coverage_sh="$c"; break; }
done
[[ -n "$probe" && -n "$coverage_sh" ]] || { echo "single-suite-run-selftest: FAIL -- cannot locate probe/coverage.sh" >&2; exit 1; }
REAL_GO="$(command -v go)" || { echo "single-suite-run-selftest: FAIL -- go is required" >&2; exit 1; }
export REAL_GO

# The end anchor MUST be seen: without it awk would lift to EOF and every case
# would still run against a (larger) block -- a silently widened lift.
block="$(awk '/^# --- the suite runs ONCE/{on=1} /^# tests\/prod LOC ratio/{on=0; seen=1} on{print} END{exit seen ? 0 : 1}' "$probe")" || {
  echo "single-suite-run-selftest: FAIL -- the end anchor '# tests/prod LOC ratio' is gone from $probe; the lift would run to EOF" >&2
  exit 1
}
# The probe gates this block to its `suite` shard group, and the region's
# closing `fi   # @shard-end` falls inside the lifted span (its opening line sits
# just above the start anchor). Drop shard marker lines so the lifted block is the
# row logic alone -- exactly what a full or suite-group run executes.
block="$(grep -vE '^(if shard_run [a-z]+; then|fi)[[:space:]]+# @shard-(begin [a-z]+|end)[[:space:]]*$' <<<"$block")"
if ! grep -q 'race_diagnose()' <<<"$block" || ! grep -q 'row "coverage-ratchet"' <<<"$block"; then
  echo "single-suite-run-selftest: FAIL -- lifted no suite-run block from $probe; an anchor moved, so every case would test an empty string" >&2
  exit 1
fi
diag_fn="$(awk '/^race_diagnose\(\) \{/{on=1} on{print} on && /^}/{exit}' <<<"$block")"
[[ -n "$diag_fn" ]] || { echo "single-suite-run-selftest: FAIL -- could not lift race_diagnose" >&2; exit 1; }

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
trap 'kill $(jobs -p) 2>/dev/null; wait 2>/dev/null; rm -rf "$work"' EXIT   # the parallel jobs are reaped before the work dir goes
mkdir -p "$work/shim"
cat > "$work/shim/go" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == list && "${GO_SHIM_FAIL_LIST:-}" == 1 ]]; then
  echo "go: simulated go list failure" >&2; exit 1
fi
if [[ "${1:-}" == test ]]; then
  echo "$*" >> "$GO_LOG"
  if [[ "${GO_SHIM_REJECT_RACE:-}" == 1 && ( " $* " == *" -race "* || "${GOFLAGS:-}" == *-race* ) ]]; then
    echo "go: -race requires cgo; enable cgo by setting CGO_ENABLED=1" >&2
    exit 2
  fi
  if [[ -n "${GO_SHIM_DROP_OK_PLAIN:-}" && " $* " != *" -race "* ]]; then
    o=$("$REAL_GO" "$@" 2>&1); rc=$?
    grep -vE "^ok[[:space:]]+${GO_SHIM_DROP_OK_PLAIN}[[:space:]]" <<<"$o" || true
    exit "$rc"
  fi
  if [[ -n "${GO_SHIM_DROP_OK:-}" ]]; then
    o=$("$REAL_GO" "$@" 2>&1); rc=$?
    grep -vE "^ok[[:space:]]+${GO_SHIM_DROP_OK}[[:space:]]" <<<"$o" || true
    exit "$rc"
  fi
fi
exec "$REAL_GO" "$@"
SH
chmod +x "$work/shim/go"

# --- the scripts under test --------------------------------------------------
# legacy_ref: a coverage.sh with no probe modes -- the pre-existing contract.
# modes_ref:  the same with --print-coverpkg / COVERAGE_PROFILE. Used as the
# opted-in script unless the scaffold template sits beside this file, in which
# case the REAL template is used.
emit_ref() { # emit_ref <modes 0|1>
  cat <<'H'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
coverage_min="${COVERAGE_MIN:-85.0}"
coverage_out="${COVERAGE_OUT:-coverage.out}"
H
  if [[ "$1" == 1 ]]; then
    cat <<'M'
# coverage-script-api: 2
if [[ "${1:-}" == "--print-coverpkg" ]]; then
  echo "./..."
  exit 0
fi
if [[ -n "${COVERAGE_PROFILE:-}" && -r "${COVERAGE_PROFILE}" ]]; then
  coverage_out="${COVERAGE_PROFILE}"
  echo "coverage: evaluating supplied profile ${coverage_out}"
else
  go test -count=1 -coverpkg=./... ./... -coverprofile="${coverage_out}"
fi
M
  else
    echo 'go test -count=1 -coverpkg=./... ./... -coverprofile="${coverage_out}"'
  fi
  cat <<'T'
total="$(go tool cover -func="${coverage_out}" | tail -n1 | grep -oE '[0-9]+\.[0-9]+%$' | tr -d '%')"
echo "TOTAL COVERAGE: ${total}% (threshold ${coverage_min}%)"
failed=0
if awk -v got="${total}" -v min="${coverage_min}" 'BEGIN { exit !(got < min) }'; then
  echo "coverage ${total}% is below ${coverage_min}%" >&2
  failed=1
fi
echo "per-package coverage ratchet: all packages at/above their floor, and every measured package has one (reference)"
exit "${failed}"
T
}
tpl_usable=0
if grep -q -- '--print-coverpkg' "$coverage_sh" && grep -q 'COVERAGE_PROFILE' "$coverage_sh" \
   && grep -q '^  go test -count=1 -coverpkg=\./\.\.\. \./\.\.\. -coverprofile=' "$coverage_sh"; then tpl_usable=1; fi

# replace_gotest <file> <full replacement line>: swap the script's go test line,
# refusing to continue if nothing changed (a no-op variant proves nothing).
replace_gotest() {
  local f="$1" repl="$2" before
  before="$(cat "$f")"
  awk -v r="$repl" '/^go test -count=1/ && !done {print r; done=1; next} {print}' "$f" > "$f.new" && mv "$f.new" "$f"
  if [[ "$before" == "$(cat "$f")" ]]; then
    echo "single-suite-run-selftest: FAIL -- variant did not change the script ($repl)" >&2; exit 1
  fi
}
GT='-count=1 -coverpkg=./... ./... -coverprofile="${coverage_out}"'
variant_line() { # variant_line <name> -> the replacement go test line
  case "$1" in
    racefalse)     echo "go test -race=false -covermode=atomic $GT" ;;
    goflagsappend) echo "GOFLAGS=\"\${GOFLAGS:-} -race=false\" go test $GT" ;;
    pipeswallow)   echo "set +o pipefail; go test $GT 2>&1 | cat > test.log; set -o pipefail" ;;
    jsonswallow)   echo "set +o pipefail; go test -json $GT | cat >/dev/null; set -o pipefail" ;;
    subset)        echo 'go test -count=1 -coverpkg=./... ./p/... -coverprofile="${coverage_out}"' ;;
    shortflag)     echo "go test -short -run '^TestAdd\$' $GT" ;;
  esac
}

# fixture <dir> <healthy|racy|failing> <script-variant>
fixture() {
  local d="$1" kind="$2" script="$3"
  mkdir -p "$d/scripts" "$d/p" "$d/q"
  printf 'module example.com/suitefix\n\ngo 1.22\n' > "$d/go.mod"
  printf 'package p\n\nfunc Add(a, b int) int { return a + b }\n' > "$d/p/p.go"
  printf 'package p\n\nimport "testing"\n\nfunc TestAdd(t *testing.T) {\n\tif Add(1, 2) != 3 {\n\t\tt.Fatal("bad")\n\t}\n}\n' > "$d/p/p_test.go"
  # q carries the defect, so a script limited to ./p/... cannot see it.
  local body='c++' qtest='_ = Count(1)'
  case "$kind" in
    healthy|failing|buildbroken|raceskip|notrace|failshort|extstate|xtagonly) body='_ = c' ;;
    racy) body='c++ // unsynchronised on purpose'; qtest='_ = Count(1000)' ;;
  esac
  cat > "$d/q/q.go" <<GO
package q

func Count(n int) int {
	c := 0
	done := make(chan struct{})
	for i := 0; i < 2; i++ {
		go func() {
			for j := 0; j < n; j++ {
				$body
			}
			done <- struct{}{}
		}()
	}
	<-done
	<-done
	return c
}
GO
  if [[ "$kind" == failing ]]; then
    printf 'package q\n\nimport "testing"\n\nfunc TestCount(t *testing.T) {\n\t_ = Count(1)\n\tt.Fatal("deliberately red")\n}\n' > "$d/q/q_test.go"
  else
    printf 'package q\n\nimport "testing"\n\nfunc TestCount(t *testing.T) {\n\t%s\n}\n' "$qtest" > "$d/q/q_test.go"
  fi
  case "$kind" in
    raceskip)
      # THE v4 BLOCKER: skipped under -race, red without it.
      mkdir -p "$d/s"
      printf 'package s\n\nfunc One() int { return 1 }\n' > "$d/s/s.go"
      printf '//go:build race\n\npackage s\n\nconst raceEnabled = true\n' > "$d/s/race_on.go"
      printf '//go:build !race\n\npackage s\n\nconst raceEnabled = false\n' > "$d/s/race_off.go"
      printf 'package s\n\nimport "testing"\n\nfunc TestAllocs(t *testing.T) {\n\tif raceEnabled {\n\t\tt.Skip("allocs are meaningless under -race")\n\t}\n\tt.Fatal("red without the race tag")\n}\n' > "$d/s/s_test.go" ;;
    notrace)
      # a package whose ONLY test file is //go:build !race
      mkdir -p "$d/n"
      printf 'package n\n\nfunc Two() int { return 2 }\n' > "$d/n/n.go"
      printf '//go:build !race\n\npackage n\n\nimport "testing"\n\nfunc TestTwo(t *testing.T) {\n\tif Two() != 2 {\n\t\tt.Fatal("x")\n\t}\n}\n' > "$d/n/n_test.go" ;;
    xtagonly)
      # a package whose only test file needs a tag that only an inherited GOFLAGS sets
      mkdir -p "$d/t"
      printf 'package t\n\nfunc Three() int { return 3 }\n' > "$d/t/t.go"
      printf '//go:build xtag\n\npackage t\n\nimport "testing"\n\nfunc TestThree(t *testing.T) {\n\tif Three() != 3 {\n\t\tt.Fatal("x")\n\t}\n}\n' > "$d/t/t_test.go" ;;
    failshort)
      # red, but skipped under -short
      printf 'package q\n\nimport "testing"\n\nfunc TestCount(t *testing.T) {\n\tif testing.Short() {\n\t\tt.Skip()\n\t}\n\tt.Fatal("red unless -short")\n}\n' > "$d/q/q_test.go" ;;
    extstate)
      # verdict read through exec of an ABSOLUTE path, which go's test cache does
      # NOT track (a bare "cat" would make it record $PATH, and the shim changes
      # PATH): a cached result survives the state turning red; only -count=1 sees it
      printf 'green\n' > "$d/state.txt"
      printf 'package q\n\nimport (\n\t"os/exec"\n\t"strings"\n\t"testing"\n)\n\nfunc TestCount(t *testing.T) {\n\tb, _ := exec.Command("/bin/cat", "%s").Output()\n\tif strings.TrimSpace(string(b)) != "green" {\n\t\tt.Fatal("state is red")\n\t}\n}\n' "$d/state.txt" > "$d/q/q_test.go" ;;
  esac
  if [[ "$kind" == buildbroken ]]; then
    # a package with NO tests that does not compile: every package that has tests
    # still prints ok, so only the exit status can say the run was red
    mkdir -p "$d/r"; printf 'package r\n\nvar X int = "not an int"\n' > "$d/r/r.go"
  fi
  printf 'p 1.0\nq 1.0\n' > "$d/scripts/coverage-floors.txt"
  case "$script" in
    modes|cplie|cpsubset)
      if (( tpl_usable )); then cp "$coverage_sh" "$d/scripts/coverage.sh"; else emit_ref 1 > "$d/scripts/coverage.sh"; fi
      [[ "$script" == cplie ]] && { sed -i.bak 's|echo "\./\.\.\."|printf "a\\nb\\n"|' "$d/scripts/coverage.sh"; rm -f "$d/scripts/coverage.sh.bak"; }
      [[ "$script" == cpsubset ]] && { sed -i.bak 's|echo "\./\.\.\."|echo "./p/..."|' "$d/scripts/coverage.sh"; rm -f "$d/scripts/coverage.sh.bak"; }
      if [[ "$script" != modes ]] && cmp -s <( [[ $tpl_usable == 1 ]] && cat "$coverage_sh" || emit_ref 1 ) "$d/scripts/coverage.sh"; then
        echo "single-suite-run-selftest: FAIL -- $script variant identical to its base" >&2; exit 1
      fi ;;
    legacy) emit_ref 0 > "$d/scripts/coverage.sh" ;;
    # a LEGACY script that merely MENTIONS the opt-in words in a comment
    commentonly) { emit_ref 0 | sed '2a\
# (no --print-coverpkg or COVERAGE_PROFILE support here; see the template)'; } > "$d/scripts/coverage.sh" ;;
    # declare the api, then answer badly: two lines / not a package / too slowly
    cptwolines|cpjunk|cpslow)
      if (( tpl_usable )); then cp "$coverage_sh" "$d/scripts/coverage.sh"; else emit_ref 1 > "$d/scripts/coverage.sh"; fi
      case "$script" in
        cptwolines) sed -i.bak 's|echo "\./\.\.\."|printf "./...\\n./...\\n"|' "$d/scripts/coverage.sh" ;;
        cpjunk)     sed -i.bak 's|echo "\./\.\.\."|echo "example.com/elsewhere/pkg"|' "$d/scripts/coverage.sh" ;;
        cpslow)     sed -i.bak 's|echo "\./\.\.\."|sleep 4; echo "./..."|' "$d/scripts/coverage.sh" ;;
      esac
      rm -f "$d/scripts/coverage.sh.bak"
      if cmp -s <( [[ $tpl_usable == 1 ]] && cat "$coverage_sh" || emit_ref 1 ) "$d/scripts/coverage.sh"; then
        echo "single-suite-run-selftest: FAIL -- $script variant identical to its base" >&2; exit 1
      fi ;;
    # declares the api, prints a valid-looking answer, but exits non-zero
    cpfail)
      if (( tpl_usable )); then cp "$coverage_sh" "$d/scripts/coverage.sh"; else emit_ref 1 > "$d/scripts/coverage.sh"; fi
      sed -i.bak 's|^  exit 0$|  exit 3|' "$d/scripts/coverage.sh"; rm -f "$d/scripts/coverage.sh.bak"
      grep -q '^  exit 3$' "$d/scripts/coverage.sh" || { echo "single-suite-run-selftest: FAIL -- cpfail variant did not apply" >&2; exit 1; } ;;
    *) emit_ref 0 > "$d/scripts/coverage.sh"; replace_gotest "$d/scripts/coverage.sh" "$(variant_line "$script")" ;;
  esac
  chmod +x "$d/scripts/coverage.sh"
}

failures=0; ROWS=""; CASES=0; SCEN=0
# PARALLEL RUN (perf): every fixture run is independent (its own directory, its own go.log/rows file), so the scenarios are walked TWICE.
# The PLAN walk (SSR_MODE=plan) only SPAWNS each run_case (and each wrapper mutation case, through ssr_bg) as a background job holding one
# of SSR_JOBS tokens; every want_*/ok is a no-op. The REAL walk (SSR_MODE=real) then collects the jobs IN ORDER by sequence number and
# asserts exactly as before, so the output order, the case counts and every bound are unchanged -- only the waiting overlaps.
: "${mred:=0}" "${mfails:=0}" "${_mut_fail:=0}"
SSR_MODE=real; SSR_SEQ=0; SSR_WSEQ=0; OWNED=0; SSR_JOBS="${SSR_JOBS:-4}"
mkdir -p "$work/jobs"; mkfifo "$work/tok"; exec 9<>"$work/tok"
for ((_i = 0; _i < SSR_JOBS; _i++)); do printf x >&9; done
# ssr_spawn <id> <cmd...>: run cmd in a background subshell once it holds a token; out/err/rc land in $work/jobs/<id>.*
ssr_spawn() {
  local id="$1"; shift
  ( read -r -n1 -u9 _tok; SSR_ID="$id"; ( "$@" ) >"$work/jobs/$id.out" 2>"$work/jobs/$id.err"; echo $? >"$work/jobs/$id.rc"; printf x >&9 ) &
  printf -v "SSR_PID_$id" '%s' "$!"
}
ssr_join() { local v="SSR_PID_$1"; wait "${!v}" 2>/dev/null; return 0; }
scenario() {
  local id="${1%%.*}"; ssr_owner "$id"; SEEN+="$id "
  if [[ "$OWN" == none ]]; then echo "single-suite-run: FAIL -- scenario '$id' is owned by no part: its cases would never run" >&2; exit 1; fi
  OWNED=0; [[ "$SSR_PART" == all || "$SSR_PART" == "$OWN" ]] && OWNED=1
  if [[ "$SSR_MODE" == plan ]]; then SKIP=1
  elif (( OWNED )); then SKIP=0; SCEN=$((SCEN+1)); echo "$1"; else SKIP=1; fi
}
# ssr_bg <fn> <args...>: a wrapper's mutation case. PLAN = spawn (counters zeroed inside the job); REAL = join, replay its output, fold its counters.
ssr_bg_run() { mred=0; mfails=0; _mut_fail=0; "$@"; echo "$mred $mfails $_mut_fail" >"$work/jobs/$SSR_ID.cnt"; }
ssr_bg() {
  SSR_WSEQ=$((SSR_WSEQ+1)); local id="w$SSR_WSEQ" a b c
  if [[ "$SSR_MODE" == plan ]]; then ssr_spawn "$id" ssr_bg_run "$@"; return 0; fi
  ssr_join "$id"; cat "$work/jobs/$id.out"; cat "$work/jobs/$id.err" >&2
  if [[ "$(cat "$work/jobs/$id.rc")" != 0 ]] || ! read -r a b c <"$work/jobs/$id.cnt"; then
    echo "  FAIL [parallel job $id ($1 $2)]: it crashed" >&2; mfails=$((mfails+1)); return 0
  fi
  mred=$((mred+a)); mfails=$((mfails+b)); _mut_fail=$((_mut_fail+c))
}
ok() { (( SKIP )) && return 0; CASES=$((CASES+1)); echo "  ok   $1"; }
# row_line <name>: the single row of that name. DUPLICATES are an error -- a
# probe that emits a dimension twice would let the second hide behind the first.
row_line() {
  local n; n="$(awk -F'|' -v r="$1" '$1==r' <<<"$ROWS" | wc -l | tr -d ' ')"
  if [[ "$n" != 1 ]]; then echo "ROW-COUNT-$n"; return; fi
  awk -F'|' -v r="$1" '$1==r' <<<"$ROWS"
}
want_row() { # want_row <label> <name> <verdict> [evidence-substring]
  (( SKIP )) && return 0
  local line; line="$(row_line "$2")"
  if [[ "$line" == ROW-COUNT-* ]]; then
    echo "  FAIL $1: row '$2' was emitted ${line#ROW-COUNT-} time(s), want exactly 1" >&2; failures=$((failures+1)); return
  fi
  if [[ "${line#*|}" != "$3|"* ]]; then
    echo "  FAIL $1: row '$2' is '${line:-<absent>}', want verdict $3" >&2; failures=$((failures+1)); return
  fi
  if [[ -n "${4:-}" ]] && ! grep -qF -- "$4" <<<"$line"; then
    echo "  FAIL $1: row '$2' evidence lacks '$4' (got: $line)" >&2; failures=$((failures+1)); return
  fi
  ok "$1"
}
want_not() { # want_not <label> <name> <substring>  -- evidence must NOT contain it
  (( SKIP )) && return 0
  local line; line="$(row_line "$2")"
  if grep -qF -- "$3" <<<"$line"; then
    echo "  FAIL $1: row '$2' must not say '$3' (got: $line)" >&2; failures=$((failures+1)); return
  fi
  ok "$1"
}
want_runs() { # want_runs <label> <n>  -- number of `go test` invocations
  (( SKIP )) && return 0
  local n; n="$(wc -l < "$GO_LOG" | tr -d ' ')"
  if [[ "$n" != "$2" ]]; then
    echo "  FAIL $1: go test ran ${n}x, want $2 ($(tr '\n' ';' < "$GO_LOG"))" >&2; failures=$((failures+1)); return
  fi
  ok "$1 (go test x${n})"
}

# The eval runs in a subshell, so `row` writes to a file the parent reads back.
row() { printf '%s|%s|%s\n' "$1" "$2" "$3" >> "${ROWS_FILE:-/dev/null}"; }
# run_case <kind> <script> [coverage-min] [reject-race] [drop-ok-pkg]   (SSR_PRE=<fn>: run as `fn <dir>` after the fixture, inside the job)
ssr_case_job() { # <dir> <run_case args>; the caller's exports (GOFLAGS, GO_SHIM_*, COVERAGE_PROFILE...) are the job's environment
  local d="$1"; shift; fixture "$d" "$1" "$2"
  if [[ -n "${SSR_PRE:-}" ]]; then "$SSR_PRE" "$d" || : > "$d/pre.failed"; fi
  export GO_LOG="$d/go.log" ROWS_FILE="$d/rows.txt"; : > "$GO_LOG"; : > "$ROWS_FILE"
  ( cd "$d" && export PATH="$work/shim:$PATH" COVERAGE_MIN="${3:-0}" GO_SHIM_REJECT_RACE="${4:-0}" GO_SHIM_DROP_OK="${5:-}" && eval "$block" ) >"$d/probe.out" 2>&1
}
run_case() {
  if [[ "$SSR_MODE" == plan ]]; then
    (( OWNED )) || return 0
    SSR_SEQ=$((SSR_SEQ+1)); ssr_spawn "j$SSR_SEQ" ssr_case_job "$work/rc$SSR_SEQ" "$@"; return 0
  fi
  (( SKIP )) && return 0
  SSR_SEQ=$((SSR_SEQ+1)); local d="$work/rc$SSR_SEQ"; ssr_join "j$SSR_SEQ"
  export GO_LOG="$d/go.log" ROWS_FILE="$d/rows.txt"
  if [[ "$(cat "$work/jobs/j$SSR_SEQ.rc")" != 0 ]]; then echo "  FAIL $1/$2: the fixture run crashed: $(tail -3 "$work/jobs/j$SSR_SEQ.err")" >&2; failures=$((failures+1)); ROWS=""; return 0; fi
  if [[ -e "$d/pre.failed" ]]; then echo "  FAIL $1/$2: its set-up (${SSR_PRE:-}) failed" >&2; failures=$((failures+1)); ROWS=""; return 0; fi
  ROWS=$(<"$ROWS_FILE")
  if [[ -z "$ROWS" ]]; then echo "  FAIL $1/$2: block produced no rows: $(tail -5 "$d/probe.out")" >&2; failures=$((failures+1)); fi
}
ssr_scenarios() {

scenario "A. opted-in script, healthy suite -> ONE execution feeds all four rows"
run_case healthy modes
want_runs "A suite executed exactly once" 1
want_row "A tests PASS"            tests PASS "probe-owned -race run"
want_row "A race PASS"             race PASS "probe-owned -race run"
want_row "A coverage PASS"         coverage PASS "TOTAL COVERAGE"
want_row "A ratchet PASS"          coverage-ratchet PASS "per-package floors enforced"

scenario "B. a real data race -> race FAIL; tests, coverage and ratchet keep their no-detector verdicts"
run_case racy modes
want_row "B race FAIL names the race" race FAIL "DATA RACE"
want_row "B tests PASS (plain red-path run)" tests PASS
want_row "B coverage PASS (unmodified coverage.sh)" coverage PASS "TOTAL COVERAGE"
want_row "B ratchet PASS" coverage-ratchet PASS "per-package floors enforced"
want_runs "B race run + plain run + unmodified coverage.sh" 3

scenario "C. a failing test -> tests, race, coverage and ratchet all FAIL for real"
run_case failing modes
want_row "C tests FAIL" tests FAIL "FAIL"
want_row "C race FAIL"  race FAIL
want_row "C coverage FAIL" coverage FAIL "did not complete"
want_row "C ratchet FAIL" coverage-ratchet FAIL
want_runs "C race run + plain run + coverage.sh" 3

scenario "D. legacy script + a real race -> race FAIL"
run_case racy legacy
want_row "D race FAIL" race FAIL "DATA RACE"
want_row "D tests PASS" tests PASS
want_runs "D race run + plain run + coverage.sh" 3

scenario "E. coverage FLOOR miss -> suite rows PASS, coverage FAIL (opted-in and legacy)"
run_case healthy modes 101
want_row "E tests PASS" tests PASS "probe-owned"
want_row "E race PASS"  race PASS "probe-owned"
want_row "E coverage FAIL names the floor" coverage FAIL "below 101"
want_row "E ratchet PASS" coverage-ratchet PASS
want_runs "E suite executed once" 1
run_case healthy legacy 101
want_row "E' legacy tests PASS" tests PASS "probe-owned"
want_row "E' legacy coverage FAIL" coverage FAIL "below 101"
want_runs "E' race run + coverage.sh's own" 2

scenario "F. -race rejected for a NON-race reason (no cgo) -> race FAIL carrying the cause; other rows real"
run_case healthy modes 0 1
want_row "F race FAIL says why" race FAIL "requires cgo"
want_row "F tests PASS" tests PASS
want_row "F coverage PASS (unmodified run)" coverage PASS "TOTAL COVERAGE"

scenario "G. exit 0 but a package that HAS tests printed no ok line -> NOT certified"
run_case healthy modes 0 0 'example.com/suitefix/q'
want_row "G race FAIL, not certified" race FAIL "not certified"
want_not "G ...not attributed to a certified run" race "race detector clean"

scenario "H. attacks on a legacy script (the script's own go test is no longer trusted for anything)"
for v in racefalse goflagsappend pipeswallow jsonswallow subset shortflag; do
  run_case racy "$v"
  want_row "H $v: race FAIL over a racy suite" race FAIL "DATA RACE"
  want_not "H $v: no certification" race "race detector clean"
  run_case failing "$v"
  want_row "H $v: tests FAIL over a red suite" tests FAIL
  want_row "H $v: race FAIL over a red suite" race FAIL
done

scenario "I. an opted-in script that LIES about its coverpkg cannot touch tests/race"
for v in cplie cpsubset; do
  run_case racy "$v"
  want_row "I $v: race FAIL over a racy suite" race FAIL "DATA RACE"
  run_case failing "$v"
  want_row "I $v: tests FAIL over a red suite" tests FAIL
  run_case healthy "$v"
  want_row "I $v: healthy suite still PASSes" race PASS "probe-owned"
done

scenario "J. legacy script, healthy -> two executions, every row correct"
run_case healthy legacy
want_runs "J race run + coverage.sh's own" 2
want_row "J tests PASS" tests PASS "probe-owned -race run"
want_row "J race PASS"  race PASS "probe-owned -race run"
want_row "J coverage PASS" coverage PASS "TOTAL COVERAGE"
want_row "J ratchet PASS" coverage-ratchet PASS "per-package floors enforced"

scenario "K. a package WITHOUT tests that does not compile: every tested package prints ok, only the exit status is red"
run_case buildbroken modes
want_row "K race FAIL" race FAIL "probe-owned"
want_not "K ...not certified" race "race detector clean"
want_row "K tests FAIL (plain run is red too)" tests FAIL
# Without coverage flags (a legacy script) every tested package still prints ok,
# so here ONLY the exit status can say the run was red.
run_case buildbroken legacy
want_row "K' legacy: race FAIL on exit status alone" race FAIL "probe-owned"
want_not "K' legacy: ...not certified" race "race detector clean"

scenario "O. race_diagnose surfaces a cause line for failures that are not test failures"
got="$(eval "$diag_fn"; race_diagnose $'go: -race requires cgo; enable cgo by setting CGO_ENABLED=1')"
if grep -qF "requires cgo" <<<"$got"; then ok "O cgo cause carried"; else echo "  FAIL O: cgo cause lost (got: $got)" >&2; failures=$((failures+1)); fi
got="$(eval "$diag_fn"; race_diagnose $'-covermode must be "atomic", not "set", when -race is enabled')"
if grep -qF "covermode must be" <<<"$got"; then ok "O covermode cause carried"; else echo "  FAIL O: covermode cause lost (got: $got)" >&2; failures=$((failures+1)); fi

scenario "P. a test SKIPPED under -race that FAILS without it (the v4 blocker) -> tests FAIL, race PASS"
run_case raceskip modes
want_row "P tests FAIL, from the plain run of the divergent package" tests FAIL "red WITHOUT the race tag"
want_row "P race PASS (the race build really is clean)" race PASS "probe-owned"
run_case raceskip legacy
want_row "P' legacy script: tests FAIL" tests FAIL "red WITHOUT the race tag"

scenario "Q. a package whose only test file is //go:build !race -> race owes it nothing, tests run it plain"
run_case notrace modes
want_row "Q race PASS" race PASS "probe-owned"
want_row "Q tests PASS, saying it ran a package plain" tests PASS "1 package(s) also run without the race tag"
want_runs "Q race+cover run + one plain run of the divergent package" 2

scenario "S. inherited GOFLAGS cannot empty the suite"
for gf in '-run=^$' '-skip=.' '-short'; do
  k=failing; [[ "$gf" == -short ]] && k=failshort
  export GOFLAGS="$gf"
  run_case "$k" modes
  unset GOFLAGS
  want_row "S GOFLAGS=$gf: tests FAIL over a red suite" tests FAIL
  want_row "S GOFLAGS=$gf: race FAIL over a red suite" race FAIL
done

scenario "S2. inherited GOFLAGS cannot make the expected set disagree with the run"
export GOFLAGS='-tags=xtag'
run_case xtagonly modes
unset GOFLAGS
want_row "S2 GOFLAGS=-tags=xtag: race PASS (go list and go test both see the cleared build)" race PASS "probe-owned"

scenario "T. an inherited COVERAGE_PROFILE is never evaluated over a red suite"
ssr_pre_goodprof() { # a GOOD profile from a healthy fixture, built inside the job before the red run
  local good="$1.good"; fixture "$good" healthy modes
  (cd "$good" && go test -count=1 -coverpkg=./... -coverprofile="$work/good.cov" ./... >/dev/null 2>&1) && [[ -s "$work/good.cov" ]]
}
export COVERAGE_PROFILE="$work/good.cov"
SSR_PRE=ssr_pre_goodprof run_case failing modes
unset COVERAGE_PROFILE
want_row "T coverage FAIL (the inherited good profile was not used)" coverage FAIL
want_not "T ...and it did not evaluate a supplied profile" coverage "TOTAL COVERAGE"

scenario "U. a legacy script that only MENTIONS --print-coverpkg / COVERAGE_PROFILE is not opted in"
run_case healthy commentonly
want_runs "U race run + coverage.sh's own (never called with --print-coverpkg)" 2
want_not "U no coverage profile was captured" race "coverage profile captured"

scenario "V. an api-2 script whose --print-coverpkg exits non-zero is not opted in"
run_case healthy cpfail
want_runs "V treated as legacy: race run + coverage.sh's own" 2
want_not "V no coverage profile was captured" race "coverage profile captured"

scenario "V2. an api-2 script whose answer is malformed or too slow is not opted in"
for v in cptwolines cpjunk cpslow; do
  [[ "$v" == cpslow ]] && export PROBE_COVERPKG_TIMEOUT=1
  run_case healthy "$v"
  unset PROBE_COVERPKG_TIMEOUT
  want_runs "V2 $v: treated as legacy" 2
  want_row "V2 $v: race PASS from a run WITHOUT its coverpkg" race PASS "probe-owned"
  want_not "V2 $v: ...no coverage profile captured" race "coverage profile captured"
done
run_case healthy cpsubset
want_runs "V2 a valid ./p/... pattern IS opted in (one execution)" 1

scenario "Q2. a divergent package's plain run must print ok for it"
export GO_SHIM_DROP_OK_PLAIN='example.com/suitefix/n'
run_case notrace modes
unset GO_SHIM_DROP_OK_PLAIN
want_row "Q2 tests FAIL: the plain run printed no ok line" tests FAIL "printed no ok line"

scenario "W. go list fails while go test exits 0 -> nothing certified"
export GO_SHIM_FAIL_LIST=1
run_case healthy legacy
unset GO_SHIM_FAIL_LIST
want_row "W race FAIL: could not enumerate" race FAIL "could not enumerate"

scenario "X. a CACHED green result over a suite that is now red -> -count=1 runs it"
ssr_pre_cached() { # warm the cache with a green run, then turn the suite red; a failed warm-up is this scenario's FAIL
  (cd "$1" && env GOFLAGS= go test ./... -race >/dev/null 2>&1) && printf 'red\n' > "$1/state.txt"
}
SSR_PRE=ssr_pre_cached run_case extstate legacy
want_row "X race FAIL (not served from the cache)" race FAIL
want_row "X tests FAIL" tests FAIL

# --- R. brownfield: the REPO's own coverage.sh, in the repo --------------------
repo_root="$(cd "${here}/../.." 2>/dev/null && pwd)"
# The scenario is ALWAYS announced (so the ownership table and the stale-id check cover R like every other id); its body
# only runs inside the repo that has a go.mod, and only in the part that owns it.
scenario "R. the repo's own scripts/coverage.sh, in the repo (brownfield contract)"
if (( ! SKIP )) && [[ "$coverage_sh" == "${here}/../coverage.sh" && -f "${repo_root}/go.mod" ]]; then
  repo_cov="${repo_root}/scripts/coverage.sh"
  if grep -qE '^# coverage-script-api: 2[[:space:]]*$' "$repo_cov"; then
    rcp="$(cd "$repo_root" && "$repo_cov" --print-coverpkg 2>/dev/null)"; rrc=$?
    if (( rrc == 0 )) && [[ -n "$rcp" && "$rcp" != *$'\n'* ]]; then ok "R --print-coverpkg exits 0 with one non-empty line (${#rcp} chars)"
    else echo "  FAIL R: --print-coverpkg rc=$rrc output not a single non-empty line" >&2; failures=$((failures+1)); fi
    # a profile from the smallest package that has tests, then evaluate it
    small="$(cd "$repo_root" && go list -f '{{if or .TestGoFiles .XTestGoFiles}}{{len .GoFiles}} {{.ImportPath}}{{end}}' ./... 2>/dev/null | sed '/^$/d' | sort -n | head -1 | awk '{print $2}')"
    prof="$work/repo.cov"
    if [[ -n "$small" ]] && (cd "$repo_root" && go test -count=1 -coverpkg="$rcp" -coverprofile="$prof" "$small" >/dev/null 2>&1) && [[ -s "$prof" ]]; then
      export GO_LOG="$work/repo-go.log"; : > "$GO_LOG"
      rout="$(cd "$repo_root" && PATH="$work/shim:$PATH" COVERAGE_PROFILE="$prof" "$repo_cov" 2>&1)"
      if grep -q 'evaluating supplied profile' <<<"$rout"; then ok "R COVERAGE_PROFILE announces it evaluated the supplied profile"; else echo "  FAIL R: no 'evaluating supplied profile' line" >&2; failures=$((failures+1)); fi
      if grep -q 'TOTAL COVERAGE:' <<<"$rout"; then ok "R COVERAGE_PROFILE reaches a coverage verdict"; else echo "  FAIL R: no TOTAL COVERAGE line from the supplied profile" >&2; failures=$((failures+1)); fi
      n="$(wc -l < "$GO_LOG" | tr -d ' ')"
      if [[ "$n" == 0 ]]; then ok "R COVERAGE_PROFILE ran no go test"; else echo "  FAIL R: COVERAGE_PROFILE still ran go test ${n}x" >&2; failures=$((failures+1)); fi
    else
      echo "  FAIL R: could not produce a sample profile to evaluate (package '${small:-none}')" >&2; failures=$((failures+1))
    fi
  else
    echo "  note R: this repo's coverage.sh does not declare '# coverage-script-api: 2', so the probe runs it as a legacy script (two suite executions); nothing to contract-test" >&2
  fi
fi

}
SSR_MODE=plan; ssr_scenarios
declare -F ssr_wrapper_cases >/dev/null || ssr_wrapper_cases() { :; }   # a wrapper defines its cases before sourcing this core; the standalone template mirror defines none
ssr_wrapper_cases
failures=0; ROWS=""; CASES=0; SCEN=0; SEEN=" "; SSR_SEQ=0; SSR_WSEQ=0; SSR_MODE=real
ssr_scenarios
for id in $SSR_IDS; do
  [[ "$SEEN" == *" $id "* ]] || { echo "single-suite-run: FAIL -- ownership table names scenario '$id' but no such scenario exists" >&2; failures=$((failures+1)); }
done
if [[ "$failures" -ne 0 ]]; then
  echo "single-suite-run-selftest: FAIL -- ${failures} assertion(s) failed" >&2
  exit 1
fi
echo "single-suite-run-selftest: PASS -- ${CASES} case(s) over ${SCEN} scenarios (part ${SSR_PART}) against the probe's real block"
