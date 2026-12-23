#!/usr/bin/env bash
# ci-mutation-shard-selftest.sh -- the mutation-modes CI leg runner (scripts/ci-mutation-shard.sh) is fail-closed, on FAKE suites.
#   * the real plan (benchmarks/mutation-shards.tsv) and the matrix of job `mutation-modes` in pr.yaml list exactly the same legs;
#   * a sharded fake suite (scripts/mutant-shard.sh) passes on every leg and the legs' slices are disjoint and cover the table;
#   * RED proofs: a suite that DROPS a mutant, one that ignores the shard, a red control, a GREEN / ERROR / NOT VERIFIED mutant, a
#     leg whose n differs from the plan, a count that differs from the plan, and an ignored SIGINT each fail the leg.
# derived-from: scripts/ci-mutation-shard.sh header -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_QUARANTINE_PATH # a git hook (pre-push) exports these: the temp repos below must not see them
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/cmshard.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
rs() { # run a command with SIGINT at its default: a pre-push guard starts suites with `&`, which leaves SIGINT ignored, and the runner (rightly) refuses that
  python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' "$@"; }
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want $2, got $3)"; fi; }

# ---- 1. the real plan and the workflow matrix agree: the matrix of `mutation-modes` is GENERATED (job mutation-plan, `--matrix`), so pin the
# wiring (needs, fromJSON of the plan job's output, the plan step runs --matrix) and that `--matrix` with the gate off lists exactly the plan's legs
py=$(python3 - "$here" <<'PY'
import json, re, subprocess, sys
here = sys.argv[1]
plan = {}
for l in open(here + "/benchmarks/mutation-shards.tsv"):
    if l.startswith("#") or not l.strip(): continue
    f = l.rstrip("\n").split("\t"); plan[f[0]] = (int(f[1]), int(f[2]))
bad = []
wf = open(here + "/.github/workflows/pr.yaml").read()
if re.search(r'\{name: "[^"]*", suites:', wf): bad.append("pr.yaml still hand-lists matrix legs")
for want in ("include: ${{ fromJSON(needs.mutation-plan.outputs.matrix).include }}", "needs: [mutation-plan]", "matrix: ${{ steps.plan.outputs.matrix }}", 'bash scripts/ci-mutation-shard.sh --matrix | tee -a "$GITHUB_OUTPUT"'):
    if wf.count(want) != 1: bad.append("pr.yaml lacks exactly one %r" % want)
env = dict(__import__("os").environ, MUT_GATE="0")
out = subprocess.run(["bash", here + "/scripts/ci-mutation-shard.sh", "--matrix"], env=env, capture_output=True, text=True).stdout.splitlines()
kv = dict(l.split("=", 1) for l in out if "=" in l)
if kv.get("any") != "yes": bad.append("--matrix with the gate off: any=%s" % kv.get("any"))
legs = {}
for m in json.loads(kv.get("matrix", '{"include":[]}'))["include"]:
    legs.setdefault(m["suites"], []).append((m["i"], m["n"]))
for s, (cnt, sh) in plan.items():
    got = sorted(legs.get(s, []))
    if got != [(i, sh) for i in range(sh)]: bad.append("%s: matrix legs %s, plan %d shard(s)" % (s, got, sh))
for s in legs:
    if s not in plan: bad.append("%s: in the matrix, not in the plan" % s)
print("; ".join(bad) or "agree")
PY
)
check "plan, the generated matrix and the pr.yaml wiring list the same legs" agree "$py"

# ---- fake suites: a TSV of suite, fmt, command; each prints its results and writes nothing else
mkdir -p "$tmp/fake"
cat > "$tmp/fake/good.sh" <<EOS
#!/usr/bin/env bash
. "$here/scripts/mutant-shard.sh"
for id in m1 m2 m3 m4 m5 m6; do mutant_shard_take "\$id" || continue; printf 'RED   %-10s case failed\n' "\$id"; done
printf '%s RED, 0 not RED\n' x
EOS
sed 's/for id in m1 m2 m3 m4 m5 m6/for id in m1 m2 m3 m4 m5/' "$tmp/fake/good.sh" > "$tmp/fake/dropped.sh"        # a mutant the suite no longer meets
sed 's/mutant_shard_take "\$id" || continue; //' "$tmp/fake/good.sh" > "$tmp/fake/noshard.sh"                     # runs every mutant on every leg
sed 's/RED   %-10s case failed/GREEN %-10s still passes/' "$tmp/fake/good.sh" > "$tmp/fake/green.sh"
sed 's/RED   %-10s case failed/ERROR %-10s did not apply/' "$tmp/fake/good.sh" > "$tmp/fake/error.sh"
sed 's/RED   %-10s case failed/NOT VERIFIED %-10s (guard skipped)/' "$tmp/fake/good.sh" > "$tmp/fake/notver.sh"
printf '#!/usr/bin/env bash\necho "baseline: the guarding cases fail on the unmutated subject" >&2\nexit 2\n' > "$tmp/fake/control.sh"
printf '#!/usr/bin/env bash\nfor id in a b c; do echo "RED   $id x"; done\nexit 0\n' > "$tmp/fake/plain3.sh"       # an unsharded suite with 3 mutants
{ for n in good dropped noshard green error notver control; do printf '%s\tA\tbash %s/fake/%s.sh\n' "$n" "$tmp" "$n"; done
  printf 'plain3\tA\tbash %s/fake/plain3.sh\n' "$tmp"; } > "$tmp/table.tsv"
printf '# plan\ngood\t6\t2\ndropped\t6\t2\nnoshard\t6\t2\ngreen\t6\t2\nerror\t6\t2\nnotver\t6\t2\ncontrol\t6\t2\nplain3\t3\t1\nplain3bad\t4\t1\n' > "$tmp/plan.tsv"
leg() { # suite i n [env...] -> output; exit code in $(cat "$tmp/rc")
  local out s=$1 i=$2 n=$3; shift 3
  out=$(rs env MUTATION_PLAN="$tmp/plan.tsv" MUTATION_SUITE_TABLE="$tmp/table.tsv" "$@" bash "$here/scripts/ci-mutation-shard.sh" "$s" "$i" "$n" 2>&1); echo $? > "$tmp/rc"
  printf '%s\n' "$out"
}
has() { case $1 in *"$2"*) echo yes ;; *) echo no ;; esac; }

o0=$(leg good 0 2); rc0=$(cat "$tmp/rc"); o1=$(leg good 1 2); rc1=$(cat "$tmp/rc")
check "a sharded fake suite passes leg 0/2 and 1/2" "0 0" "$rc0 $rc1"
r0=$(printf '%s\n' "$o0" | awk '$1 == "RED" { print $2 }' | tr '\n' ' '); r1=$(printf '%s\n' "$o1" | awk '$1 == "RED" { print $2 }' | tr '\n' ' ')
check "the legs' slices are disjoint and their union is the whole table" "m1 m3 m5 |m2 m4 m6 " "$r0|$r1"
o=$(leg dropped 0 2); check "a suite that DROPS a mutant: the leg is RED (manifest count differs from the plan)" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'manifest-has-5-mutants-plan-says-6')"
o=$(leg dropped 1 2); check "...and the other leg is RED too" "1" "$(cat "$tmp/rc")"
o=$(leg noshard 0 2); check "a suite that ignores the shard: RED (results outside the slice)" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'outside-the-slice')"
o=$(leg control 0 2); check "a red control (suite exits 2, no mutant ran): RED" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'suite-exit-2')"
o=$(leg green 0 2); check "a GREEN mutant: RED" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'not-RED')"
o=$(leg error 0 2); check "an ERROR mutant: RED" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'not-RED')"
o=$(leg notver 0 2); check "a NOT VERIFIED mutant: RED in CI" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'NOT-VERIFIED')"
o=$(leg notver 0 2 MUTATION_ALLOW_NOT_VERIFIED=1); check "...and tolerated only with MUTATION_ALLOW_NOT_VERIFIED=1" "0" "$(cat "$tmp/rc")"
o=$(leg good 0 3); check "a leg whose n differs from the plan's shard count: RED" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'plan says 2 shard')"
o=$(leg plain3 0 1); check "an unsharded suite whose mutant count equals the plan: ok" "0" "$(cat "$tmp/rc")"
o=$(leg plain3bad 0 1); check "a suite missing from the command table: RED" "1" "$(cat "$tmp/rc")"
sed 's/^plain3\t3\t1$/plain3\t4\t1/' "$tmp/plan.tsv" > "$tmp/plan2.tsv"
o=$(rs env MUTATION_PLAN="$tmp/plan2.tsv" MUTATION_SUITE_TABLE="$tmp/table.tsv" bash "$here/scripts/ci-mutation-shard.sh" plain3 0 1 2>&1); check "an unsharded suite with fewer mutants than the plan: RED" "1 yes" "$? $(has "$o" 'results-3-plan-says-4')"
o=$( (trap '' INT; env MUTATION_PLAN="$tmp/plan.tsv" MUTATION_SUITE_TABLE="$tmp/table.tsv" bash "$here/scripts/ci-mutation-shard.sh" good 0 2) 2>&1); rc=$?
check "an ignored SIGINT (a leg launched with &): RED naming it" "1 yes" "$rc $(has "$o" 'SIGINT is ignored')"
# an ignored SIGPIPE (the CI runner launches steps that way, be013620) must not reach the suite: it is reset to the default on entry
printf '#!/usr/bin/env bash\nif perl -e "exit(\$SIG{PIPE} eq q(IGNORE) ? 1 : 0)"; then for id in a b c; do echo "RED   $id x"; done; fi\nexit 0\n' > "$tmp/fake/sigpipe.sh"
printf 'sigpipe\tA\tbash %s/fake/sigpipe.sh\n' "$tmp" >> "$tmp/table.tsv"; printf 'sigpipe\t3\t1\n' >> "$tmp/plan.tsv"
o=$( (rs env MUTATION_PLAN="$tmp/plan.tsv" MUTATION_SUITE_TABLE="$tmp/table.tsv" bash "$here/scripts/ci-mutation-shard.sh" sigpipe 0 1 2>&1); echo "rc=$?" ); check "an ignored SIGPIPE on entry: the suite still sees the default" "rc=0" "$(printf '%s' "$o" | tail -1)"
o=$(leg good 2 2); check "i out of range: RED" "1" "$(cat "$tmp/rc")"
# the helper is inert without MUTANT_SHARD: every mutant runs and nothing is written
o=$(bash "$tmp/fake/good.sh" | grep -c '^RED'); check "mutant-shard.sh without MUTANT_SHARD runs every mutant" "6" "$o"
# ---- the CONTENT GATE: a leg runs a suite only when one of the suite's inputs (plan column 4) changed against the base
gr="$tmp/gate"; mkdir -p "$gr/scripts"; cp "$here/scripts/ci-mutation-shard.sh" "$here/scripts/mutant-shard.sh" "$gr/scripts/"
gg() { git -C "$gr" -c user.email=t@l -c user.name=t "$@"; }
gg init -q; echo a > "$gr/in.txt"; echo a > "$gr/other.txt"; gg add -A; gg commit -qm c1; c1=$(gg rev-parse HEAD)
echo b > "$gr/other.txt"; gg commit -qam c2; c2=$(gg rev-parse HEAD)
printf 'good\t6\t2\tin.txt\ngoodnoin\t6\t2\n' > "$tmp/gplan.tsv"; printf 'goodnoin\tA\tbash %s/fake/good.sh\n' "$tmp" >> "$tmp/table.tsv"
gleg() { # script suite i n [env...] -> output; rc in $tmp/rc
  local sc=$1 s=$2 i=$3 n=$4 out; shift 4
  out=$(rs env MUTATION_PLAN="$tmp/gplan.tsv" MUTATION_SUITE_TABLE="$tmp/table.tsv" "$@" bash "$sc" "$s" "$i" "$n" 2>&1); echo $? > "$tmp/rc"; printf '%s\n' "$out"; }
gs="$gr/scripts/ci-mutation-shard.sh"
o=$(gleg "$gs" good 0 2 MUT_BASE="$c1"); check "gate: no input changed since the base: the leg SKIPS (passes, no mutant run, key shown)" "0 yes no" "$(cat "$tmp/rc") $(has "$o" 'skipped: inputs unchanged (') $(has "$o" 'RED   m1')"
echo c > "$gr/in.txt"; gg commit -qam c3
o=$(gleg "$gs" good 0 2 MUT_BASE="$c2"); check "gate: an input changed since the base: the leg RUNS its mutants" "0 no yes" "$(cat "$tmp/rc") $(has "$o" 'skipped') $(has "$o" 'RED   m1')"
o=$(gleg "$gs" good 0 2 MUT_BASE="$c2" MUT_GATE=0); check "gate: MUT_GATE=0 runs even when the base equals the head's inputs" "no yes" "$(has "$o" 'skipped') $(has "$o" 'RED   m1')"
o=$(gleg "$gs" good 0 2 MUT_BASE="$(gg rev-parse HEAD)"); check "gate: base = head, nothing changed: skips" "yes" "$(has "$o" 'skipped: inputs unchanged')"
o=$(gleg "$gs" good 0 2 MUT_BASE=deadbeefdeadbeef); check "gate: an unknown base fails OPEN (runs)" "no yes" "$(has "$o" 'skipped') $(has "$o" 'RED   m1')"
o=$(gleg "$gs" good 0 2 MUT_BASE=0000000000000000000000000000000000000000); check "gate: an all-zero base (a new branch) fails OPEN (runs)" "no yes" "$(has "$o" 'skipped') $(has "$o" 'RED   m1')"
o=$(gleg "$gs" goodnoin 0 2 MUT_BASE="$(gg rev-parse HEAD)"); check "gate: a plan row without an inputs column always RUNS" "no yes" "$(has "$o" 'skipped') $(has "$o" 'RED   m1')"
o=$(gleg "$gs" good 0 2); check "gate: no base given and no origin/master on a head with no parent chain still runs or skips soundly (rc 0)" "0" "$(cat "$tmp/rc")"
# MUTATION OF THE GATE: always-skip and never-skip variants of the runner must each turn a gate case RED
sed 's/^  git diff --quiet "\$gate_base" HEAD -- \$inputs 2>\/dev\/null$/  true/' "$gs" > "$gr/scripts/always-skip.sh"
sed 's/^  git diff --quiet "\$gate_base" HEAD -- \$inputs 2>\/dev\/null$/  false/' "$gs" > "$gr/scripts/never-skip.sh"
cmp -s "$gs" "$gr/scripts/always-skip.sh" && fail "mutant always-skip: sed changed nothing"; cmp -s "$gs" "$gr/scripts/never-skip.sh" && fail "mutant never-skip: sed changed nothing"
o=$(gleg "$gr/scripts/always-skip.sh" good 0 2 MUT_BASE="$c2"); check "gate MUTANT always-skip is caught: a changed input no longer runs its leg (case above goes RED)" "yes no" "$(has "$o" 'skipped') $(has "$o" 'RED   m1')"
o=$(gleg "$gr/scripts/never-skip.sh" good 0 2 MUT_BASE="$(gg rev-parse HEAD)"); check "gate MUTANT never-skip is caught: an unchanged leg runs (case above goes RED)" "no yes" "$(has "$o" 'skipped') $(has "$o" 'RED   m1')"
# --gate-check: the workflow asks BEFORE installing tools whether any suite of the leg would run
gc() { rs env MUTATION_PLAN="$tmp/gplan.tsv" "$@" bash "$gs" --gate-check "good" 2>&1; }
check "gate-check: inputs unchanged -> run=no" "run=no" "$(gc MUT_BASE="$(gg rev-parse HEAD)")"
check "gate-check: an input changed -> run=yes" "run=yes" "$(gc MUT_BASE="$c2")"
check "gate-check: no usable base -> run=yes (fails open)" "run=yes" "$(gc MUT_BASE=deadbeefdeadbeef)"
o=$(rs env MUTATION_PLAN="$tmp/gplan.tsv" MUT_BASE="$c2" bash "$gr/scripts/always-skip.sh" --gate-check good 2>&1); check "gate-check MUTANT always-skip is caught (says run=no for a changed input)" "run=no" "$o"
# --matrix: the legs the `mutation-plan` job hands to `mutation-modes`: only a suite whose inputs changed; ONE sentinel leg when none did
printf 'good\t6\t2\tin.txt\n' > "$tmp/gplan1.tsv"
mx() { local plan=$1; shift; rs env MUTATION_PLAN="$plan" "$@" bash "${MX_SCRIPT:-$gs}" --matrix 2>&1 | tr '\n' ' '; }
o=$(mx "$tmp/gplan.tsv" MUT_BASE="$(gg rev-parse HEAD)"); check "matrix: unchanged input = only the always-run suite's legs, any=yes" "yes no yes" "$(has "$o" '"suites":"goodnoin","i":1') $(has "$o" '"suites":"good"') $(has "$o" 'any=yes')"
o=$(mx "$tmp/gplan1.tsv" MUT_BASE="$(gg rev-parse HEAD)"); check "matrix: nothing changed = ONE sentinel leg, any=no (never empty)" "1 yes" "$(printf '%s' "$o" | grep -o '"suites"' | wc -l | tr -d ' ') $(has "$o" 'any=no')"
o=$(mx "$tmp/gplan1.tsv" MUT_BASE="$c2"); check "matrix: a changed input lists every leg of its suite, any=yes" "2 yes" "$(printf '%s' "$o" | grep -o '"suites"' | wc -l | tr -d ' ') $(has "$o" 'any=yes')"
o=$(mx "$tmp/gplan1.tsv" MUT_BASE=deadbeefdeadbeef); check "matrix: an unknown base fails OPEN (every leg listed)" "2 yes" "$(printf '%s' "$o" | grep -o '"suites"' | wc -l | tr -d ' ') $(has "$o" 'any=yes')"
o=$(MX_SCRIPT="$gr/scripts/always-skip.sh" mx "$tmp/gplan1.tsv" MUT_BASE="$c2"); check "matrix MUTANT always-skip is caught (a changed suite's legs vanish, any=no)" "1 yes" "$(printf '%s' "$o" | grep -o '"suites"' | wc -l | tr -d ' ') $(has "$o" 'any=no')"
# ---- known-GREEN (plan column 5): tolerated only on Linux, only for the named mutant, and a stale exemption is RED
cat > "$tmp/fake/green1.sh" <<EOS
#!/usr/bin/env bash
. "$here/scripts/mutant-shard.sh"
g=0; for id in m1 m2 m3 m4 m5 m6; do mutant_shard_take "\$id" || continue; if [ "\$id" = m1 ]; then g=1; printf 'GREEN %-10s still passes\n' "\$id"; else printf 'RED   %-10s case failed\n' "\$id"; fi; done
exit \$g
EOS
printf 'green1\tA\tbash %s/fake/green1.sh\nred1\tA\tbash %s/fake/good.sh\n' "$tmp" "$tmp" >> "$tmp/table.tsv"
printf 'green1\t6\t2\t\tm1:fake-reason\nred1\t6\t2\t\tm1:fake-reason\ngreen1x\t6\t2\n' > "$tmp/kplan.tsv"
kleg() { local s=$1 i=$2; shift 2; rs env MUTATION_PLAN="$tmp/kplan.tsv" MUTATION_SUITE_TABLE="$tmp/table.tsv" "$@" bash "$here/scripts/ci-mutation-shard.sh" "$s" "$i" 2 2>&1; echo $? > "$tmp/rc"; }
o=$(kleg green1 0 MUT_UNAME=Linux); check "known-green: the named mutant GREEN on Linux is tolerated (noted)" "0 yes" "$(cat "$tmp/rc") $(has "$o" 'is GREEN on Linux (known')"
o=$(kleg green1 0 MUT_UNAME=Darwin); check "known-green: NOT tolerated off Linux" "1" "$(cat "$tmp/rc")"
o=$(kleg green1 1 MUT_UNAME=Linux); check "known-green: a leg whose slice lacks the mutant is untouched (all RED, ok)" "0" "$(cat "$tmp/rc")"
o=$(kleg red1 0 MUT_UNAME=Linux); check "known-green: a stale exemption (the mutant is RED on Linux now) is RED" "1 yes" "$(cat "$tmp/rc") $(has "$o" 'is-RED-now')"
# ---- MUTATION CASES (p747): the runner's own rules (die, the plan row's inputs column), each planted in its OWN copy of the runner inside its OWN fresh
# scratch root (with its mutant-shard.sh, a plan and a git repo of two commits, so a relative path cannot reach another copy). Anchor exactly once, the mutant
# must differ (cmp) and parse (bash -n). The real copy must print EXACTLY <real-want> and the mutant EXACTLY <mut-want> ("rc|output", root masked <fx>).
# mcase also runs every mutant as a CRASH (syntax error planted on its own line) and as a NEUTER (replacement == original): neither may print MUTATION-RED.
mrun() { # root script envspec args... -> rc|output  (envspec: "-" or space-free VAR=value words; @FX@, @C1@, @C2@ expand)
  local d=$1 s=$2 e=$3 o r; shift 3
  local -a ev=(); [[ "$e" == - ]] || { e="${e//@FX@/$d}"; e="${e//@C1@/$c1m}"; e="${e//@C2@/$c2m}"; read -r -a ev <<<"$e"; }
  o="$(cd "$d" && rs env MUTATION_PLAN="$d/plan.tsv" ${ev[@]+"${ev[@]}"} bash "scripts/$s" "$@" 2>&1 </dev/null)"; r=$?
  printf '%s|%s' "$r" "${o//"$d"/<fx>}"
}
mutant() { # name anchor replacement real-want mut-want envspec args...
  local name=$1 md r m red=0 c1m c2m; local -a margs=("${@:7}")
  md="$(mktemp -d "${TMPDIR:-/tmp}/cmsmut-$name.XXXXXX")" || { fail "mutation $name: no scratch root"; return 0; }
  md="${md//\/\///}"; mkdir -p "$md/scripts"; cp "$here/scripts/ci-mutation-shard.sh" "$md/scripts/real.sh"; cp "$here/scripts/mutant-shard.sh" "$md/scripts/"
  printf 'good\t6\t2\tin.txt\ngoodnoin\t6\t2\n' >"$md/plan.tsv"
  git -C "$md" init -q; git -C "$md" config maintenance.auto false; echo a >"$md/in.txt"; git -C "$md" add -A; git -C "$md" -c user.email=t@l -c user.name=t commit -qm c1; c1m=$(git -C "$md" rev-parse HEAD)
  echo b >"$md/in.txt"; git -C "$md" -c user.email=t@l -c user.name=t commit -qam c2; c2m=$(git -C "$md" rev-parse HEAD)
  if ! OLD="$2" NEW="$3" SRC="$md/scripts/real.sh" OUT="$md/scripts/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$md/scripts/real.sh" "$md/scripts/mut.sh" || [ ! -s "$md/scripts/mut.sh" ]; then
    fail "mutation $name: anchor not found exactly once, or the mutant is empty or identical to the original"; rm -rf "$md"; return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/scripts/mut.sh" 2>/dev/null; then fail "mutation $name: the mutant does not parse (a crash is not RED)"; rm -rf "$md"; return 0; fi
  r="$(mrun "$md" real.sh "$6" "${margs[@]}")"; m="$(mrun "$md" mut.sh "$6" "${margs[@]}")"
  if [ "$r" = "$4" ] && [ "$m" = "$5" ]; then red=1; fi
  if [ "$red" = 1 ]; then pass "mutation $name is RED"; echo "MUTATION-RED: $name"
  else fail "mutation $name not RED: real='$r' want '$4'; mutant='$m' want '$5'"; fi
  rm -rf "$md"
}
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n    @@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  case $o in *"FAIL mutation $1"*) case $o in *MUTATION-RED*) o="" ;; esac ;; *) o="" ;; esac
  [ -n "$o" ] || fail "mutation $1: the CRASH proof was not refused"
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  case $o in *"FAIL mutation $1"*) case $o in *MUTATION-RED*) o="" ;; esac ;; *) o="" ;; esac
  [ -n "$o" ] || fail "mutation $1: the NEUTER proof was not refused"
}
# 1. die() exits 0 -> a leg with i outside 0..n-1 reports success
mcase die-exits-0 'die() { echo "FAIL ci-mutation-shard: $*" >&2; exit 1; }' 'die() { echo "FAIL ci-mutation-shard: $*" >&2; exit 0; }' \
  '1|FAIL ci-mutation-shard: need 0 <= i < n (got 5/2)' '0|FAIL ci-mutation-shard: need 0 <= i < n (got 5/2)' - good 5 2
# 2. the "plan row has inputs" requirement dropped -> a suite with NO inputs column is gated on the whole tree and skipped when nothing changed (must fail OPEN: run)
mcase empty-inputs-skips '[ -n "$gate_base" ] && [ -n "$inputs" ] || return 1' '[ -n "$gate_base" ] || return 1' \
  '0|run=yes' '0|run=no' MUT_BASE=@C2@ --gate-check goodnoin
# 3. the plan row's inputs read from the wrong column -> a changed input is never seen and the suite's leg is skipped
mcase inputs-wrong-column "; inputs=\$(printf '%s' \"\$row\" | cut -f4)" "; inputs=\$(printf '%s' \"\$row\" | cut -f3)" \
  '0|run=yes' '0|run=no' MUT_BASE=@C1@ --gate-check good
echo "$ok ok, $bad failed"; [ "$bad" -eq 0 ]
