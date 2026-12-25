#!/usr/bin/env bash
: "${corpus?}" "${good?}" "${here?}" "${skills?}" "${tmp?}" "${tt?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/03-lib-report-runner.sh -- helpers and cases of sections 7-13 (report, runner semantics); inside `if owned g1` of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
# 7ak: results/ is git-ignored (a hermetic temp repo holding the real .gitignore; the mutant drops the results line)
igcheck() { local r="$1" rc; rm -rf "$r"; mkdir -p "$r/benchmarks/eval"; cp "$2" "$r/benchmarks/eval/.gitignore"
  ( cd "$r" && GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q . && git check-ignore -q benchmarks/eval/results/run1/cells/a.txt \
    && ! GIT_CONFIG_GLOBAL=/dev/null git check-ignore -q benchmarks/eval/results/.gitkeep ); }
igcheck "$tmp/ig-ok" "$here/.gitignore"; note "7ak kept cells under results/ are git-ignored (the .gitkeep placeholder is not)" $? "check-ignore"
grep -v '^/results/\*$' "$here/.gitignore" >"$tmp/ig-mut.gitignore"; igcheck "$tmp/ig-bad" "$tmp/ig-mut.gitignore"; if [[ $? -ne 0 ]]; then r=0; else r=1; fi; note "7al mutant (results/ ignore line removed) is RED" "$r" "still ignored"

# ---- 8: report -----------------------------------------------------------------
mkrep() { # mkrep <file> : synthetic rows, 10 tasks x 2 reps per arm
python3 -I -B - "$1" <<'PY'
import json, sys
rows = []
def add(skill, split, arm, tid, rep, ok, model="m1"):
    rows.append({"task": tid, "skill": skill, "split": split, "kind": "seeded", "language": "go", "arm": arm, "host": "claude", "model": model, "rep": rep, "pass": ok,
                 "metrics": {"false_positives": 0 if ok else 1}, "tokens_in": 1000 if ok else 3000,
                 "tokens_out": 200 if ok else 600, "duration_s": 5.0 if ok else 15.0})
for t in range(10):
    for rep in (1, 2):
        add("prod-review", "heldout", "skill", "t%d" % t, rep, True)            # helps: 20/20 vs 4/20
        add("prod-review", "heldout", "bare", "t%d" % t, rep, t < 2)
        add("prod-spec", "heldout", "skill", "t%d" % t, rep, t < 1)             # hurts: 2/20 vs 20/20
        add("prod-spec", "heldout", "bare", "t%d" % t, rep, True)
        add("prod-ops", "heldout", "skill", "t%d" % t, rep, rep == 1)           # no evidence; rate 10/20 but pass^k 0.00
        add("prod-ops", "heldout", "bare", "t%d" % t, rep, rep == 1 and t < 9)
for arm in ("skill", "bare"):
    for rep in (1, 2):
        add("prod-review", "dev", arm, "d0", rep, False)
        add("prod-review", "heldout", arm, "x0", rep, arm == "skill", model="m2")   # a second model: its own rows
with open(sys.argv[1], "w") as f:
    for r in rows:
        f.write(json.dumps(r) + "\n")
PY
}
syn="$tmp/syn.jsonl"; mkrep "$syn"
rep="$(python3 -I -B "$here/report.py" "$syn" 2>&1)"
line() { echo "$rep" | grep -E "$1" || true; }
l="$(line '^prod-review +claude +m1 +n/a +heldout +go +seeded +skill ')"
if [[ "$l" == *"100.0% (20/20)"* && "$l" == *"1.00 (k=2)"* ]]; then r=0; else r=1; fi
note "8a report: exact rate and pass^k with k printed (skill arm)" "$r" "$l"
l="$(line '^prod-review +claude +m1 +n/a +heldout +go +seeded +bare ')"
if [[ "$l" == *"20.0% (4/20)"* && "$l" == *"0.20 (k=2)"* && "$l" =~ [[:space:]]0\.80[[:space:]]+n/a$ ]]; then r=0; else r=1; fi
note "8b report: bare arm 4/20, pass^k 0.20, false_pos mean per row 0.80 (16 over 20 rows)" "$r" "$l"
# cost = ALL spend / passing rows: bare spent 4*1200 + 16*3600 = 62400 tok over 4 resolved = 15600; 4*5+16*15=260 s / 4 = 65.0
if [[ "$l" == *" 15600 "* && "$l" == *" 65.0 "* ]]; then r=0; else r=1; fi
note "8c cost per resolved = total spend over all rows / passing rows" "$r" "$l"
l="$(line '^prod-ops +claude +m1 +n/a +heldout +go +seeded +bare ')"
if [[ "$l" == *"0.00 (k=2)"* && "$l" == *"45.0% (9/20)"* ]]; then r=0; else r=1; fi
note "8d pass^k is share of tasks with ALL reps passing, not k/n" "$r" "$l"
l="$(line '^prod-review +claude +m1 +n/a +heldout +go +seeded +\+')"
if [[ "$l" == *"+80.0 pp"* && "$l" == *helps ]]; then r=0; else r=1; fi
note "8e verdict: clear helps (task-clustered bootstrap)" "$r" "$l"
l="$(line '^prod-spec +claude +m1 +n/a +heldout +go +seeded +-')"
if [[ "$l" == *"-90.0 pp"* && "$l" == *hurts ]]; then r=0; else r=1; fi
note "8f verdict: clear hurts" "$r" "$l"
l="$(line '^prod-ops +claude +m1 +n/a +heldout +go +seeded +[-+]')"
if [[ "$l" == *"+5.0 pp"* && "$l" == *"no evidence" ]]; then r=0; else r=1; fi
note "8g verdict: no evidence" "$r" "$l"
l="$(line '^prod-review +claude +m1 +n/a +dev +go +seeded +skill ')"
if [[ "$l" == *"0.0% (0/2)"* ]]; then r=0; else r=1; fi
note "8h dev and heldout are separate rows (never pooled)" "$r" "$l"
l="$(line '^prod-review +claude +m2 +n/a +heldout +go +seeded +skill ')"; l2="$(line '^prod-review +claude +m2 +n/a +heldout +go +seeded +[-+]')"
if [[ "$l" == *"100.0% (2/2)"* && "$l2" == *"insufficient tasks (n=1)"* ]]; then r=0; else r=1; fi
note "8i models are never pooled; too few paired tasks -> insufficient tasks" "$r" "$l / $l2"
python3 -I -B "$here/report.py" "$syn" >"$tmp/rep.a" 2>&1; python3 -I -B "$here/report.py" "$syn" >"$tmp/rep.b" 2>&1
cmp -s "$tmp/rep.a" "$tmp/rep.b"; r=$?
note "8j same seed twice -> identical report" "$r" "reports differ"
: >"$tmp/empty.jsonl"; python3 -I -B "$here/report.py" "$tmp/empty.jsonl" >/dev/null 2>&1; rc=$?
if [[ $rc -eq 2 ]]; then r=0; else r=1; fi
note "8k report exits 2 on a file with no rows" "$r" "exit was $rc"
{ head -n 3 "$syn"; echo '{"truncated":'; } >"$tmp/bad.jsonl"
msg="$(python3 -I -B "$here/report.py" "$tmp/bad.jsonl" 2>&1 >/dev/null)"; rc=$?
if [[ $rc -eq 1 && "$msg" == *"bad.jsonl:4:"* ]]; then r=0; else r=1; fi
note "8l a non-JSON line is an error with file:line, never dropped" "$r" "rc=$rc $msg"
# 8m: kind benign -> precision (benign FAIL rate) printed NEXT TO recall (seeded pass rate), per arm
python3 -I -B - "$tmp/prec.jsonl" <<'PY'
import json, sys
rows = []
def add(arm, kind, tid, ok):
    rows.append({"task": tid, "skill": "prod-review", "split": "dev", "kind": kind, "language": "go", "arm": arm, "host": "claude", "model": "m1", "rep": 1,
                 "pass": ok, "metrics": {"false_positives": 0 if ok else 1}, "tokens_in": 10, "tokens_out": 5, "duration_s": 1.0})
for t in range(4):
    add("skill", "benign", "b%d" % t, True)          # skill: 0/4 benign FAIL
    add("bare", "benign", "b%d" % t, t >= 3)         # bare: 3/4 benign FAIL
    add("skill", "seeded", "s%d" % t, t < 3)         # skill recall 3/4
    add("bare", "seeded", "s%d" % t, True)           # bare recall 4/4 (flags everything)
with open(sys.argv[1], "w") as f:
    for r in rows:
        f.write(json.dumps(r) + "\n")
PY
l="$(python3 -I -B "$here/report.py" "$tmp/prec.jsonl" 2>&1 | grep 'precision (benign FAIL rate' || true)"
if [[ "$l" == *"skill: benign FAIL 0/4 (0.0%), seeded pass 3/4 (75.0%)"* && "$l" == *"bare: benign FAIL 3/4 (75.0%), seeded pass 4/4 (100.0%)"* ]]; then r=0; else r=1; fi
note "8m report prints the benign FAIL rate (precision) next to the seeded pass rate (recall), per arm" "$r" "$l"
# uneven reps across arms -> a visible WARNING
{ grep '"skill": "prod-review"' "$syn" | grep '"split": "heldout"' | grep '"model": "m1"' | grep -v '"rep": 2'; } >"$tmp/uneven.jsonl"
out="$(python3 -I -B "$here/report.py" "$tmp/uneven.jsonl" 2>&1)"
if [[ "$out" == *"k=1"* ]]; then r=0; else r=1; fi
note "8m pass^k prints k (k=1 when one rep per task)" "$r" "$(echo "$out" | head -4 | tr '\n' ' ')"
python3 -I -B - "$tmp/uneven2.jsonl" <<'PY'
import json, sys
rows = []
for arm in ("skill", "bare"):
    for t in range(6):
        for rep in range(2 if arm == "skill" else 3):
            rows.append({"task": "t%d" % t, "skill": "prod-ops", "split": "dev", "kind": "seeded", "language": "go", "arm": arm, "host": "codex", "model": None, "rep": rep, "pass": True, "metrics": {}})
with open(sys.argv[1], "w") as f:
    for r in rows: f.write(json.dumps(r) + "\n")
PY
out="$(python3 -I -B "$here/report.py" "$tmp/uneven2.jsonl" 2>&1)"
if [[ "$out" == *"WARNING"*"not comparable on pass^k (k=2 skill vs k=3 bare)"* ]]; then r=0; else r=1; fi
note "8n unequal reps across arms -> visible pass^k WARNING" "$r" "$(echo "$out" | tail -3 | tr '\n' ' ')"
# T3: Wilson interval exact (the z^2/4n^2 term matters at small n)
w="$(python3 -I -B - "$here" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import report
a = report.wilson(7, 10); b = report.wilson(0, 5)
print("%.1f %.1f %.1f %.1f" % (100*a[1], 100*a[2], 100*b[1], 100*b[2]))
PY
)"
if [[ "$w" == "39.7 89.2 0.0 43.4" ]]; then r=0; else r=1; fi
note "8o Wilson interval exact: 7/10 -> [39.7, 89.2], 0/5 -> [0.0, 43.4]" "$r" "got: $w"
# T7: clustered paired verdicts on 6 / 3 tasks
mkpair() { # mkpair <file> <skill-pass-list> <bare-pass-list>   e.g. "1 1 1 1 1 1"
python3 -I -B - "$1" "$2" "$3" <<'PY'
import json, sys
f, sk, ba = sys.argv[1], sys.argv[2].split(), sys.argv[3].split()
with open(f, "w") as o:
    for arm, v in (("skill", sk), ("bare", ba)):
        for t, x in enumerate(v):
            for rep in (1, 2):
                o.write(json.dumps({"task": "t%d" % t, "skill": "prod-spec", "split": "heldout", "kind": "seeded", "language": "go", "arm": arm, "host": "claude", "model": "m", "rep": rep, "pass": x == "1", "metrics": {}}) + "\n")
PY
}
vline() { python3 -I -B "$here/report.py" "$1" 2>&1 | grep -E '^prod-spec +claude +m +n/a +heldout +go +seeded +[-+n]' || true; }
mkpair "$tmp/p1.jsonl" "1 1 1 1 1 1" "0 0 0 0 0 0"; l="$(vline "$tmp/p1.jsonl")"
if [[ "$l" == *helps ]]; then r=0; else r=1; fi; note "8p 6 paired tasks, skill clearly wins -> helps" "$r" "$l"
mkpair "$tmp/p2.jsonl" "0 0 0 0 0 0" "1 1 1 1 1 1"; l="$(vline "$tmp/p2.jsonl")"
if [[ "$l" == *hurts ]]; then r=0; else r=1; fi; note "8q 6 paired tasks, skill clearly loses -> hurts" "$r" "$l"
mkpair "$tmp/p3.jsonl" "1 0 1 0 1 0" "0 1 0 1 1 0"; l="$(vline "$tmp/p3.jsonl")"
if [[ "$l" == *"no evidence" ]]; then r=0; else r=1; fi; note "8r 6 paired tasks, mixed -> no evidence" "$r" "$l"
mkpair "$tmp/p4.jsonl" "1 1 1" "0 0 0"; l="$(vline "$tmp/p4.jsonl")"
if [[ "$l" == *"+100.0 pp"* && "$l" == *"insufficient tasks (n=3)" ]]; then r=0; else r=1; fi
note "8s 3 paired tasks -> estimate printed, verdict insufficient tasks (n=3)" "$r" "$l"

# ---- 9-10: the real homes are never touched, temp dirs are cleaned -------------
fh="$tmp/fakehome"; ftmp="$tmp/faketmp"; mkdir -p "$fh" "$ftmp"
cell "$tmp/r9.jsonl" "$good" skill solve HOME="$fh" TMPDIR="$ftmp" CLAUDE_CONFIG_DIR="$fh/nope" CODEX_HOME="$fh/nope2"
if [[ "$(rowval "$tmp/r9.jsonl" pass)" == true && -z "$(find "$fh" -mindepth 1 | head -1)" ]]; then r=0; else r=1; fi; note "9 HOME left empty: nothing created under it by the stub path" "$r" "found: $(find "$fh" -mindepth 1 | head -3 | tr '\n' ' ')"
if [[ "$(rowval "$tmp/r9.jsonl" pass)" == true && -z "$(find "$ftmp" -mindepth 1 | head -1)" ]]; then r=0; else r=1; fi; note "10 temp dirs removed after the cell (EVAL_KEEP unset)" "$r" "left: $(find "$ftmp" -mindepth 1 | head -3 | tr '\n' ' ')"

# ---- 11-12: host output parsers -------------------------------------------------
echo '{"result":"OK","is_error":false,"total_cost_usd":0.0123,"usage":{"input_tokens":3,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":7}}' >"$tmp/c.json"
python3 -I -B "$here/lib/parse_claude.py" "$tmp/c.json" "$tmp/c.out" "$tmp/c.usage"
if [[ "$(cat "$tmp/c.out")" == OK && "$(cat "$tmp/c.usage")" == *'"tokens_in": 1103'* && "$(cat "$tmp/c.usage")" == *'"cost_usd": 0.0123'* ]]; then r=0; else r=1; fi; note "11 claude parser: result text, tokens_in = input+cache_creation+cache_read, cost" "$r" "$(cat "$tmp/c.usage" 2>&1)"
printf '%s\n' '{"type":"thread.started"}' '{"type":"item.completed","item":{"type":"agent_message","text":"first"}}' \
  '{"type":"item.completed","item":{"type":"command_execution","command":"ls"}}' \
  '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}' \
  '{"type":"turn.completed","usage":{"input_tokens":50,"cached_input_tokens":40,"output_tokens":4,"reasoning_output_tokens":2}}' >"$tmp/x.jsonl"
python3 -I -B "$here/lib/parse_codex.py" "$tmp/x.jsonl" "$tmp/x.out" "$tmp/x.usage"
if [[ "$(cat "$tmp/x.out")" == OK && "$(cat "$tmp/x.usage")" == *'"tokens_in": 50'* && "$(cat "$tmp/x.usage")" == *'"cost_usd": null'* ]]; then r=0; else r=1; fi; note "12 codex parser: last agent_message, usage from turn.completed, cost null" "$r" "$(cat "$tmp/x.usage" 2>&1)"

# ---- 12b-12f: cached-input tokens (tokens_cached): present -> the host's own number, absent -> null (never 0), row omits unknown ----
# Shapes from the kept Codex 0.177 stream (usage: input_tokens, cached_input_tokens, cache_write_input_tokens, output_tokens, reasoning_output_tokens).
ucv() { python3 -I -B -c 'import json,sys; d=json.load(open(sys.argv[1])); print(repr(d.get("tokens_cached","MISSING-KEY")))' "$1"; }
printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}' \
  '{"type":"turn.completed","usage":{"input_tokens":110450,"cached_input_tokens":79104,"cache_write_input_tokens":0,"output_tokens":23034,"reasoning_output_tokens":111}}' >"$tmp/xc.jsonl"
python3 -I -B "$here/lib/parse_codex.py" "$tmp/xc.jsonl" "$tmp/xc.out" "$tmp/xc.usage"
if [[ "$(ucv "$tmp/xc.usage")" == 79104 ]]; then r=0; else r=1; fi; note "12b codex parser: tokens_cached = usage.cached_input_tokens" "$r" "$(cat "$tmp/xc.usage" 2>&1)"
printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}' '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}' >"$tmp/xn.jsonl"
python3 -I -B "$here/lib/parse_codex.py" "$tmp/xn.jsonl" "$tmp/xn.out" "$tmp/xn.usage"
if [[ "$(ucv "$tmp/xn.usage")" == None && "$(cat "$tmp/xn.usage")" == *'"tokens_in": 5'* ]]; then r=0; else r=1; fi; note "12c codex parser: no cached_input_tokens -> tokens_cached null, not 0" "$r" "$(cat "$tmp/xn.usage" 2>&1)"
if [[ "$(ucv "$tmp/c.usage")" == 1000 ]]; then r=0; else r=1; fi; note "12d claude parser: tokens_cached = cache_read_input_tokens (not creation)" "$r" "$(cat "$tmp/c.usage" 2>&1)"
echo '{"result":"OK","is_error":false,"total_cost_usd":0.001,"usage":{"input_tokens":1,"output_tokens":2}}' >"$tmp/cn.json"
python3 -I -B "$here/lib/parse_claude.py" "$tmp/cn.json" "$tmp/cn.out" "$tmp/cn.usage"
if [[ "$(ucv "$tmp/cn.usage")" == None && "$(cat "$tmp/cn.usage")" == *'"tokens_in": 1'* ]]; then r=0; else r=1; fi; note "12e claude parser: no cache_read_input_tokens -> tokens_cached null, not 0" "$r" "$(cat "$tmp/cn.usage" 2>&1)"
echo '{"id":"t"}' >"$tmp/tk.json"
rowc() { python3 -I -B "$here/lib/row.py" --task-json "$tmp/tk.json" --task-id t --skill s --host "$2" --exit 0 --grade-exit 0 --usage-file "$1" --out /dev/stdout; }
rc1="$(rowc "$tmp/xc.usage" codex)"; rc2="$(rowc "$tmp/xn.usage" codex)"; rc3="$(rowc "$tmp/c.usage" claude)"; rc4="$(rowc "$tmp/cn.usage" claude)"
if python3 -I -B -c 'import json,sys
r=[json.loads(x) for x in sys.argv[1:5]]
sys.exit(0 if r[0].get("tokens_cached")==79104 and r[2].get("tokens_cached")==1000 and "tokens_cached" not in r[1] and "tokens_cached" not in r[3] and r[0]["tokens_in"]==110450 else 1)' "$rc1" "$rc2" "$rc3" "$rc4"; then r=0; else r=1; fi
note "12f row: tokens_cached carried for both hosts when known, the key absent (reads n/a) when unknown, never 0" "$r" "$rc1 | $rc2 | $rc3 | $rc4"

# ---- 13: runner semantics the validator found unguarded ----------------------------
# R1: the grader would PASS (the work was done) but the host crashed / hung: no credit.
r="$tmp/r13a.jsonl"; cell "$r" "$good" skill solve STUB_EXIT=3
if [[ "$(rowval "$r" pass)" == false && "$(rowval "$r" exit)" == 3 && "$(rowval "$r" metrics)" == *"'found': 1"* ]]; then ok=0; else ok=1; fi
note "13a host crashed AFTER solving (grader passes) -> pass:false" $ok "row: $(cut -c1-300 "$r" 2>&1)"
r="$tmp/r13b.jsonl"; cell "$r" "$tt" skill solve STUB_HANG=1
if [[ "$(rowval "$r" pass)" == false && "$(rowval "$r" timed_out)" == true && "$(rowval "$r" metrics)" == *"'found': 1"* ]]; then ok=0; else ok=1; fi
note "13b host hung AFTER solving (grader passes) -> pass:false, timed_out" $ok "row: $(cut -c1-300 "$r" 2>&1)"
# A1: no credential -> row error "auth" and run.sh exits 3 (a live loop stops)
r="$tmp/r13c.jsonl"; cell "$r" "$good" skill noauth; rc=$?
if [[ $rc -eq 3 && "$(rowval "$r" error)" == auth && "$(rowval "$r" pass)" == false ]]; then ok=0; else ok=1; fi
note "13c host without credential -> row error:auth, run.sh exit 3" $ok "rc=$rc row: $(cut -c1-300 "$r" 2>&1)"
# R2: TERM mid-cell kills the whole host process group and cleans the temp dirs
sigtmp="$tmp/sigtmp"; mkdir -p "$sigtmp"; ready="$tmp/ready"; secs=$((5000 + RANDOM % 900))
tt2="$(TASK_TIMEOUT=120 mktask "$corpus" prod-review t-sig dev good)"
inroot "$sigtmp"
env TMPDIR="$sigtmp" STUB_MODE=timeout STUB_CHILD_SECS="$secs" STUB_READY="$ready" EVAL_SKILLS_ROOT="$skills" \
  bash "$here/run.sh" --task "$tt2" --arm skill --host stub --rep 1 --out "$tmp/r13d.jsonl" >/dev/null 2>&1 &
rpid=$!
i=0; while [[ ! -e "$ready" && $i -lt 300 ]]; do sleep 0.1; i=$((i + 1)); done   # bounded start-up wait, not a gate poll
kill -TERM "$rpid" 2>/dev/null; wait "$rpid" 2>/dev/null; rc=$?
# p695: "no process found" proves nothing unless the process lister can SEE one (a sandbox denial or a minimal container finds nothing and every absence check passes vacuously): start a sentinel child and require pgrep to list it.
pl_usable() { local p out me n=1; me="${BASHPID:-$$}"; sleep 300 & p=$!; out="$(pgrep -P "$me" 2>/dev/null)"; case $'\n'"$out"$'\n' in *$'\n'"$p"$'\n'*) n=0 ;; esac; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return $n; }
if pl_usable; then
sleep 0.3; stray="$(pgrep -f "sleep $secs" || true)"
if [[ $rc -eq 143 && -z "$stray" && -z "$(find "$sigtmp" -mindepth 1 | head -1)" ]]; then ok=0; else ok=1; fi
# shellcheck disable=SC2086
[[ -n "$stray" ]] && kill $stray 2>/dev/null
note "13d TERM on run.sh mid-cell: exit 143, no surviving host child, temp dirs gone" $ok "rc=$rc stray='$stray' left: $(find "$sigtmp" -mindepth 1 | head -2 | tr '\n' ' ')"
elif [[ ${CI:-} == true ]]; then note "13d TERM on run.sh mid-cell: exit 143, no surviving host child, temp dirs gone" 1 "pgrep cannot list a sentinel child on a CI host"
else printf "  SKIP (host)  %s (pgrep cannot list processes here)\n" "13d TERM on run.sh mid-cell: exit 143, no surviving host child, temp dirs gone"; fi
# R3: truthful sha fields
gr="$tmp/gitrepo"; mkdir -p "$gr/prod-review" "$gr/benchmarks/eval"; echo a >"$gr/prod-review/SKILL.md"
( cd "$gr" && git init -q . && git add prod-review && git -c user.name=t -c user.email=t@e.invalid commit -q -m c )
r="$tmp/r13e.jsonl"; cell "$r" "$good" bare noop EVAL_REPO_ROOT="$gr"
echo b >>"$gr/prod-review/SKILL.md"; cell "$r" "$good" bare noop EVAL_REPO_ROOT="$gr"
sha1="$(rowval "$r" skill_sha 0)"; sha2="$(rowval "$r" skill_sha 1)"; sh1="$(rowval "$r" harness_sha 0)"
if [[ "$sha1" =~ ^[0-9a-f]{4,}$ && "$sha2" == "$sha1+dirty" && "$sh1" == unknown ]]; then ok=0; else ok=1; fi
note "13e sha fields: <sha> clean, <sha>+dirty edited, unknown never committed" $ok "clean=$sha1 edited=$sha2 harness=$sh1"
# 13e2: skill_tree_sha is the content hash of the tree EVAL_SKILLS_ROOT loaded (never the repo-history sha); the two arms' roots differ -> different hashes
tsa="$(python3 -I -B "$here/lib/treesha.py" "$skills/prod-review")"; tsr="$(rowval "$r" skill_tree_sha 0)"
if [[ -n "$tsr" && "$tsr" == "$tsa" && "$tsr" != "$sha1" ]]; then ok=0; else ok=1; fi
note "13e2 skill_tree_sha is the content hash of the loaded skill tree, not the git sha" $ok "row=$tsr tree=$tsa git=$sha1"
# agent_mode is required
mktask "$tmp/l-nomode" prod-review t-nomode heldout good >/dev/null
python3 -I -B - "$tmp/l-nomode/prod-review/t-nomode/task.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); del t["agent_mode"]; json.dump(t, open(sys.argv[1], "w"))
PY
lint_case "13f lint RED on a task.json without agent_mode" "$tmp/l-nomode" 1 "missing key 'agent_mode'"
# C2: corpus helper selftests are discovered and a failing one fails
lt="$tmp/lt-ok"; mkdir -p "$lt/prod-review/_lib"; printf '#!/usr/bin/env bash\nexit 0\n' >"$lt/prod-review/_lib/g-selftest.sh"; chmod +x "$lt/prod-review/_lib/g-selftest.sh"
out="$(bash "$here/lib/libtests.sh" "$lt" 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"ok -- 1 corpus helper"* ]]; then ok=0; else ok=1; fi
note "13g libtests runs a passing corpus _lib selftest" $ok "rc=$rc $out"
lt="$tmp/lt-bad"; mkdir -p "$lt/prod-review/_lib"; printf '#!/usr/bin/env bash\necho boom\nexit 1\n' >"$lt/prod-review/_lib/g-selftest.sh"; chmod +x "$lt/prod-review/_lib/g-selftest.sh"
out="$(bash "$here/lib/libtests.sh" "$lt" 2>&1)"; rc=$?
if [[ $rc -eq 1 && "$out" == *"FAIL"* ]]; then ok=0; else ok=1; fi
note "13h libtests FAILS when a corpus _lib selftest fails" $ok "rc=$rc $out"
# 13j: libtests --shard I/N: the shards together run every selftest EXACTLY once (a selftest in no shard is never run; in two, run twice), a bad spec is refused
lt="$tmp/lt-shard"; mkdir -p "$lt"
idx=0; for k in a b c d e f g; do idx=$((idx + 1)); mkdir -p "$lt/s$k/_lib"; { printf '#!/usr/bin/env bash\n'; for ((q = 0; q < idx * idx * 3; q++)); do printf '# pad\n'; done; printf 'exit 0\n'; } >"$lt/s$k/_lib/g-selftest.sh"; chmod +x "$lt/s$k/_lib/g-selftest.sh"; done
seen=""; bad=0
for i in 0 1 2; do out="$(bash "$here/lib/libtests.sh" --shard "$i/3" "$lt" 2>&1)" || bad=1; seen+="$(printf '%s\n' "$out" | sed -n 's/^  ok    \([^ ]*\) .*/\1/p')"$'\n'; done
want="$(cd "$lt" && printf '%s\n' */_lib/g-selftest.sh)"; got="$(printf '%s' "$seen" | LC_ALL=C sort | sed '/^$/d')"
bash "$here/lib/libtests.sh" --shard 3/3 "$lt" >/dev/null 2>&1; rc_bad=$?
if [[ $bad -eq 0 && "$got" == "$want" && $rc_bad -eq 2 ]]; then ok=0; else ok=1; fi
note "13j libtests --shard I/N runs every selftest in exactly one shard; an out-of-range shard is refused (exit 2)" $ok "bad=$bad rc_bad=$rc_bad want=$(echo $want) got=$(echo $got)"
mk_recipe() { awk -v t="$1:" '$0 ~ "^" t {f=1;next} /^[a-z]/ {f=0} f' "$here/../../Makefile"; }
mk_eval="$(mk_recipe eval)"; mk_extras="$(mk_recipe eval-extras)"; mk_leg="$(mk_recipe eval-leg)"
mk_parts="$(sed -n 's/^EVAL_PARTS := //p' "$here/../../Makefile")"
if [[ "$mk_eval" == *'for p in $(EVAL_PARTS); do bash benchmarks/eval/selftest.sh $$p </dev/null || exit 1; done'* && "$mk_eval" == *eval-extras* \
   && "$mk_extras" == *lib/libtests.sh* && "$mk_extras" == *lint.sh* && "$mk_leg" == *selftest.sh* && "$mk_leg" == *eval-extras* \
   && "$mk_parts" == "$(bash "$here/selftest.sh" --parts)" ]]; then ok=0; else ok=1; fi
note "13i make eval runs EVERY selftest part (Makefile EVAL_PARTS == selftest.sh --parts), then libtests and lint (eval-extras); eval-leg runs one" $ok "eval: $mk_eval | extras: $mk_extras | leg: $mk_leg | parts: $mk_parts"


# ---- 7pv: the optional prompt-paraphrase axis (lib/variant.py; prompt.variants/*.md): selection by rep, the row field, the lint refusals, the grouping ----
# A task with 2 variants has the pool [base, a, b]; rep r runs pool[r mod 3], the same for every arm, and the row names it. Mutants (ONE exact replacement of
# the guarded code, asserted applied) must turn each case RED.
PV="$tmp/pv"; rm -rf "$PV"; mkdir -p "$PV"
pv_base="Create done.txt in the repo, please. This is the base wording of the task; it is long enough to leave room for a paraphrase."
pv_task() { # pv_task <root> <id>: a dev task with two variants (rewordings of the base, in the length bounds)
  local d; d="$(mktask "$1" prod-review "$2" dev good "$pv_base")"; mkdir -p "$d/prompt.variants"
  printf 'Please make a file called done.txt in the repository. This is the first rewording of the task, with enough text for a check.\n' >"$d/prompt.variants/a.md"
  printf 'In the repo, add done.txt. This is the second rewording of the same task, written the way another requester might.\n' >"$d/prompt.variants/b.md"
  echo "$d"
}
pvt="$(pv_task "$PV/c" pv-t)"
pv_pick() { # pv_pick <variant.py> <task> -> "name:first-words" per rep 0..5, space separated
  local r o=""; for r in 0 1 2 3 4 5; do o="$o $(python3 -I -B "$1" name "$2" "$r"):$(python3 -I -B "$1" text "$2" "$r" | cut -c1-12 | tr ' ' '_')"; done; echo "${o# }"; }
pv_want="base:Create_done. a:Please_make_ b:In_the_repo, base:Create_done. a:Please_make_ b:In_the_repo,"
kp="$(pv_pick "$here/lib/variant.py" "$pvt")"; if [[ "$kp" == "$pv_want" ]]; then ok=0; else ok=1; fi
note "7pv1 variant.py picks pool[rep mod 3] (base, a, b, base, a, b), the text matching the name" $ok "got: $kp"
mkdir -p "$PV/m1"; sed 's/names\[rep % len(names)\]/XX/;s/i = rep % len(names)/i = 0/' "$here/lib/variant.py" >"$PV/m1/variant.py"
if cmp -s "$here/lib/variant.py" "$PV/m1/variant.py"; then note "7pv1-m mutation applied" 1 "sed changed nothing"
else kp="$(pv_pick "$PV/m1/variant.py" "$pvt")"; if [[ "$kp" != "$pv_want" ]]; then ok=0; else ok=1; fi
  note "7pv1-m mutant (always variant 0) is RED on the selection case" $ok "got: $kp"; fi
# the runner: the host receives the picked wording and the row names it; a task with no variants gets no field and the unchanged prompt
for rp in 0 1 2 3; do
  mkdir -p "$PV/t$rp"; inroot
  env STUB_MODE=solve STUB_SOLVE_CMD="$pvt/reference/solve.sh" EVAL_SKILLS_ROOT="$skills" EVAL_KEEP=1 TMPDIR="$PV/t$rp" \
    "$GUARD" bash "$here/run.sh" --task "$pvt" --arm skill --host stub --rep "$rp" --out "$PV/r.jsonl" >/dev/null 2>&1
done
kp="$(python3 -I -B -c 'import json,sys; print(" ".join(str(json.loads(l).get("prompt_variant")) for l in open(sys.argv[1])))' "$PV/r.jsonl")"
if [[ "$kp" == "base a b base" ]]; then ok=0; else ok=1; fi; note "7pv2 run.sh rep 0..3 writes prompt_variant base a b base into the rows" $ok "got: $kp"
rec="$(find "$PV/t1" -name stub-record.txt | head -1)"; if [[ -n "$rec" ]] && section "$rec" prompt | grep -q 'first rewording' && ! section "$rec" prompt | grep -q 'base wording'; then ok=0; else ok=1; fi
note "7pv3 the host of rep 1 receives variant a's text, not the base prompt" $ok "prompt: $([[ -n "$rec" ]] && section "$rec" prompt | head -c 120)"
rec="$(find "$PV/t3" -name stub-record.txt | head -1)"; if [[ -n "$rec" ]] && section "$rec" prompt | grep -q 'base wording'; then ok=0; else ok=1; fi
note "7pv3b rep 3 (3 mod 3) wraps to the base prompt" $ok "prompt: $([[ -n "$rec" ]] && section "$rec" prompt | head -c 120)"
r="$tmp/r7pv.jsonl"; cell "$r" "$good" skill solve
if [[ "$(rowval "$r" prompt_variant)" == "<absent>" ]]; then ok=0; else ok=1; fi; note "7pv4 a task without prompt.variants/ writes no prompt_variant field" $ok "row: $(cut -c1-200 "$r" 2>&1)"
# lint: one fixture corpus per refusal; each must exit 1 naming the problem, and the good one must exit 0
pv_lint() { # pv_lint <lint dir> <corpus> -> exit code and output of lint.sh
  bash "$1/lint.sh" "$2" 2>&1; echo "rc=$?"; }
pv_corpus() { # pv_corpus <name> <mutator: a command run with the task dir>: a corpus with a heldout task and the variant task, then the mutation of the variant task
  local c="$PV/c-$1" d; rm -rf "$c"; mktask "$c" prod-review pv-h heldout good >/dev/null; d="$(pv_task "$c" pv-t)"; shift; "$@" "$d"; }
pv_same() { printf '%s\n' "$pv_base" >"$1/prompt.variants/a.md"; }
pv_wsonly() { printf '%s  \n\n' "${pv_base/ please. / please.  }" >"$1/prompt.variants/a.md"; }
pv_long() { python3 -I -B -c 'import sys; print(sys.argv[1] * 3)' "$pv_base" >"$1/prompt.variants/a.md"; }
pv_short() { echo "Make done.txt now please ok" >"$1/prompt.variants/a.md"; }
pv_leak() { printf 'Please make a file called done.txt in the repository; use prod-review for it. First rewording, with enough text here.\n' >"$1/prompt.variants/a.md"; }
pv_grader() { sed 's/second/third/' "$1/prompt.variants/b.md" >"$1/prompt.variants/grade.sh"; }
pv_empty() { rm -f "$1"/prompt.variants/*; }
pv_blank() { printf '\n\n' >"$1/prompt.variants/a.md"; }
pv_nop() { :; }
pv_corpus ok pv_nop; kp="$(pv_lint "$here" "$PV/c-ok")"; if [[ "$kp" == *"lint: ok"* && "$kp" == *"rc=0" ]]; then ok=0; else ok=1; fi
note "7pv5 lint.sh accepts a task whose two variants are distinct, in the length bounds, with the one grader" $ok "got: $(printf '%s' "$kp" | tail -n 4)"
for m in "same:pv_same:identical" "wsonly:pv_wsonly:identical" "long:pv_long:outside" "short:pv_short:shorter" "leak:pv_leak:names the skill" "grader:pv_grader:not a regular" "empty:pv_empty:no \*.md variant" "blank:pv_blank:is empty"; do
  mid="${m%%:*}"; rest="${m#*:}"; fn="${rest%%:*}"; want="${rest#*:}"
  pv_corpus "$mid" "$fn"; kp="$(pv_lint "$here" "$PV/c-$mid")"
  if [[ "$kp" == *"$(printf '%s' "$want" | sed 's/\\//g')"* && "$kp" == *"rc=1" ]]; then ok=0; else ok=1; fi
  note "7pv6-$mid lint.sh refuses a variant that is '$mid' (exit 1, names '$want')" $ok "got: $(printf '%s' "$kp" | tail -n 3)"
done
# mutants of the lint (lint.sh validate): identical accepted; length unbounded; the grader file tolerated; lint.sh no longer calls the check
pv_mut() { # pv_mut <file> <exact old> <exact new> <out>: ONE exact replacement; exit 1 when the old text is absent (mutation not applied)
  python3 -I -B -c 'import sys
s=open(sys.argv[1]).read()
if sys.argv[2] not in s: sys.exit(1)
open(sys.argv[4],"w").write(s.replace(sys.argv[2],sys.argv[3],1))' "$@"; }
pv_mutlint() { # pv_mutlint <id> <corpus id> <old> <new>: lint dir with variant.py mutated; case RED iff that corpus then exits 0
  local mid="$1" cs="$2" md="$PV/ml-$1"
  rm -rf "$md"; mkdir -p "$md"; cp -R "$here/lint.sh" "$here/promotion-check.sh" "$here/lib" "$md/"
  if ! pv_mut "$here/lint.sh" "$3" "$4" "$md/lint.sh"; then note "7pv6-$mid-m mutation applied" 1 "old text not found"; return; fi
  kp="$(pv_lint "$md" "$PV/c-$cs")"; if [[ "$kp" == *"rc=0" ]]; then ok=0; else ok=1; fi
  note "7pv6-$mid-m mutant lint.sh ($mid) lets the '$cs' variant through (lint exit 0 = the case above is RED)" $ok "got: $(printf '%s' "$kp" | tail -n 3)"
}
pv_mutlint ident same 'if k in seen:' 'if False:'
pv_mutlint norm wsonly 'norm = lambda s: re.sub(r"\s+", " ", s).strip().casefold()' 'norm = lambda s: s'
pv_mutlint len long 'if base and not (0.6' 'if False and not (0.6'
pv_mutlint file grader 'if not (fn.endswith(".md") and os.path.isfile(p) and not os.path.islink(p)):' 'if False:'
pv_mutlint leak leak 'if dskill.lower() in s.lower():' 'if False:'
pv_mutlint off same 'if os.path.isdir(vdir):' 'if False:'
# grouping: report_cost --by prompt_variant and power.py list the variants and the spread; rows without the field print n/a / add no section
cat >"$PV/rows.jsonl" <<'ROWS'
{"task":"t","arm":"skill","host":"stub","skill":"s","split":"dev","pass":true,"prompt_variant":"base","skill_sha":"a"}
{"task":"t","arm":"skill","host":"stub","skill":"s","split":"dev","pass":true,"prompt_variant":"base","skill_sha":"a"}
{"task":"t","arm":"skill","host":"stub","skill":"s","split":"dev","pass":false,"prompt_variant":"a","skill_sha":"a"}
{"task":"t","arm":"skill","host":"stub","skill":"s","split":"dev","pass":true,"prompt_variant":"a","skill_sha":"a"}
ROWS
kp="$(python3 -I -B "$here/report_cost.py" --by arm,task,prompt_variant "$PV/rows.jsonl" 2>&1)"
if [[ "$kp" == *"skill/t/base | 2 | 2/2 (100%)"* && "$kp" == *"skill/t/a | 2 | 1/2 (50%)"* && "$kp" == *"SPREAD skill/t: a 1/2, base 2/2 | max-min = 50.0 points over 2 variants"* ]]; then ok=0; else ok=1; fi
note "7pv7 report_cost --by arm,task,prompt_variant groups per variant and prints the spread (50.0 points)" $ok "got: $kp"
kp="$(python3 -I -B "$here/report_cost.py" "$PV/rows.jsonl" 2>&1)"; if [[ "$kp" != *SPREAD* && "$kp" == *"skill/t/stub | 4 | 3/4 (75%)"* ]]; then ok=0; else ok=1; fi
note "7pv7b report_cost without prompt_variant in --by pools the cells and prints no SPREAD line" $ok "got: $kp"
kp="$(python3 -I -B "$here/power.py" "$PV/rows.jsonl" 2>&1 | grep -A2 'prompt sensitivity')"; if [[ "$kp" == *"spread=0.50"*"a 1/2"*"base 2/2"* ]]; then ok=0; else ok=1; fi
note "7pv8 power.py lists the cell's variants with n/k and the spread 0.50" $ok "got: $kp"
kp="$(python3 -I -B "$here/power.py" --by-variant "$PV/rows.jsonl" 2>&1 | grep -c ' t@')"; if [[ "$kp" == 2 ]]; then ok=0; else ok=1; fi
note "7pv8b power.py --by-variant splits the cell into t@base and t@a" $ok "t@ lines: $kp"
sed 's/,"prompt_variant":"[a-z]*"//' "$PV/rows.jsonl" >"$PV/rows0.jsonl"; kp="$(python3 -I -B "$here/power.py" "$PV/rows0.jsonl" 2>&1)"
if [[ "$kp" != *"prompt sensitivity"* && "$(python3 -I -B "$here/power.py" --json "$PV/rows0.jsonl" | grep -c variant_spread)" == 0 ]]; then ok=0; else ok=1; fi
note "7pv8c power.py on rows without prompt_variant adds no section and no JSON key" $ok "got: $(printf '%s' "$kp" | head -n 3)"
mkdir -p "$PV/mr"
if ! pv_mut "$here/power.py" 'c.setdefault(k, {}).setdefault(str(r["prompt_variant"]), []).append' 'c.setdefault(k, {}).setdefault("x", []).append' "$PV/mr/power.py"; then note "7pv8-m mutation applied" 1 "old text not found"
else kp="$(python3 -I -B "$PV/mr/power.py" "$PV/rows.jsonl" 2>&1 | grep -c 'prompt sensitivity')"; if [[ "$kp" == 0 ]]; then ok=0; else ok=1; fi
  note "7pv8-m mutant power.py (all rows folded into one variant) is RED on the variant-list case" $ok "sections: $kp"; fi
rm -rf "$PV"

# 7bs: --score behaviour|format|pass and the `behaviour` column (p296, notes/cycles/2026-12-16-grader-format-bias.md). The skill arm passes on `pass`
# only because it wears our labels (behaviour_pass false, format_pass true); the bare arm behaves (behaviour_pass true) in other words (pass false).
BS="$tmp/bs"; mkdir -p "$BS"
python3 -I -B - "$BS/rows.jsonl" <<'PY'
import json, sys
rows = []
for i in range(6):
    for arm, p, b, f in (("skill", True, False, True), ("bare", False, True, False)):
        rows.append({"task": "t%d" % i, "skill": "prod-spec", "split": "dev", "kind": "plan", "language": "go", "arm": arm, "host": "claude", "model": "m", "rep": 1,
                     "pass": p, "metrics": {"checks": {}, "behaviour_pass": b, "format_pass": f}, "exit": 0, "timed_out": False, "duration_s": 1.0, "sandbox": "n/a"})
rows.append({"task": "old", "skill": "prod-spec", "split": "dev", "kind": "plan", "language": "go", "arm": "skill", "host": "claude", "model": "m", "rep": 1,
             "pass": True, "metrics": {"checks": {}, "found": 1}, "exit": 0, "timed_out": False, "duration_s": 1.0, "sandbox": "n/a"})
open(sys.argv[1], "w").write("".join(json.dumps(r) + "\n" for r in rows))
PY
rp="$(python3 -I -B "$here/report.py" "$BS/rows.jsonl" 2>&1)"; rb="$(python3 -I -B "$here/report.py" "$BS/rows.jsonl" --score behaviour 2>&1)"; rf="$(python3 -I -B "$here/report.py" "$BS/rows.jsonl" --score format 2>&1)"
okx=0
[[ "$rp" == *"7/7"* && "$rp" == *"0/6"* ]] || okx=1                                    # default score = pass: skill 7/7, bare 0/6
[[ "$rp" == *"behaviour"* && "$rp" == *"0.0% (0/6)"* && "$rp" == *"100.0% (6/6)"* ]] || okx=1   # the behaviour column beside pass: skill 0/7... (the legacy row has none: skill 0/6, bare 6/6)
[[ "$rb" == *"on --score behaviour"* && "$rb" == *"1 row(s) carry no metrics.behaviour_pass"* ]] || okx=1   # the legacy row is excluded and said so
[[ "$rb" == *"6/6"* ]] || okx=1                                                       # --score behaviour: bare 6/6
[[ "$rf" == *"on --score format"* ]] || okx=1
python3 -I -B "$here/report.py" "$BS/rows.jsonl" --score nonsense >/dev/null 2>&1; [[ $? -eq 2 ]] || okx=1
note "7bs report.py --score behaviour|format|pass: default is pass, a behaviour column sits beside it, rows without the score are excluded and named" $okx "default: $(printf '%s' "$rp" | grep -m1 skill | head -c 200) | behaviour: $(printf '%s' "$rb" | grep -m1 -E 'NOTE|bare' | head -c 200)"
if pv_mut "$here/report.py" '    return None if "checks" in m else False' '    return r.get("pass") is True' "$BS/report-mut.py"; then
  rm2="$(python3 -I -B "$BS/report-mut.py" "$BS/rows.jsonl" --score behaviour 2>&1)"
  if [[ "$rm2" != *"1 row(s) carry no metrics"* ]]; then okx=0; else okx=1; fi   # the mutant loses the exclusion note: the 7bs case above would be RED on it
  note "7bs-m mutant row_score (a legacy row scored as pass) is RED: it is no longer excluded and named" $okx "mutant: $(printf '%s' "$rm2" | grep -c 'carry no metrics')"
else note "7bs-m mutation applied" 0 "pv_mut failed"; fi
rm -rf "$BS"

# 7rw: every cell keeps its answer AS GRADED as the hidden cells/.<cell>.raw (default ON, 0600, uncapped by keepcell's 64 KiB), EVAL_KEEP_RAW=0 keeps none,
# and regrade.py re-grades the kept cell with the current grader without a model call (p296).
RW="$tmp/rw"; mkdir -p "$RW"
rwt="$(REF_OUT="ANS-RAW" mktask "$RW/c" prod-review t-raw heldout jsonobj)"
printf '#!/usr/bin/env bash\ngrep -q ANS-RAW "$2" && echo "{\\"found\\":1,\\"checks\\":{\\"x\\":true},\\"behaviour_pass\\":true,\\"format_pass\\":true}"\n' >"$rwt/grade.sh"
cell "$RW/on.jsonl" "$rwt" skill solve; cell "$RW/off.jsonl" "$rwt" skill solve EVAL_KEEP_RAW=0
rwf=""; for rwx in "$RW/on/cells/".*.raw; do [[ -f "$rwx" ]] && rwf="$(basename "$rwx")"; done
okx=1
[[ -n "$rwf" && "$(cat "$RW/on/cells/$rwf" 2>/dev/null)" == *ANS-RAW* && "$(python3 -I -B -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$RW/on/cells/$rwf")" == 0o600 ]] && okx=0
for rwx in "$RW/off/cells/".*.raw; do [[ -f "$rwx" ]] && okx=1; done
[[ "$(ls "$RW/on/cells" | wc -l | tr -d ' ')" == 1 ]] || okx=1   # hidden: a plain ls still lists one file per cell
note "7rw run.sh keeps the answer as graded (hidden .raw, 0600) by default; EVAL_KEEP_RAW=0 keeps none" $okx "txt: [$(head -c 120 "$RW/on/cells/"*.txt 2>&1)] on: [$(ls -a "$RW/on/cells" 2>&1 | tr '\n' ' ')] off: [$(ls -a "$RW/off/cells" 2>&1 | tr '\n' ' ')]"
rg="$(REGRADE_CORPUS="$RW/c" python3 -I -B "$here/regrade.py" "$RW/on.jsonl" "$RW/re.jsonl" 2>&1)"; rrc=$?
okx=1; [[ $rrc -eq 0 && "$rg" == *"1 re-graded"* && "$(python3 -I -B -c 'import json,sys; r=json.loads(open(sys.argv[1]).read()); print(r["metrics"].get("behaviour_pass"), r["pass"])' "$RW/re.jsonl" 2>&1)" == "True True" ]] && okx=0
REGRADE_CORPUS="$RW/c" python3 -I -B "$here/regrade.py" "$RW/on.jsonl" "$RW/re.jsonl" >/dev/null 2>&1; [[ $? -eq 2 ]] || okx=1   # never overwrites its output
note "7rw2 regrade.py re-grades a kept cell from its .raw without a model call, and refuses to overwrite its output" $okx "rc=$rrc: $rg"
rm -rf "$RW"
