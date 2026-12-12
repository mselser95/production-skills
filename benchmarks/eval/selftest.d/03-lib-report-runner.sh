#!/usr/bin/env bash
: "${corpus?}" "${good?}" "${here?}" "${skills?}" "${tmp?}" "${tt?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/03-lib-report-runner.sh -- helpers and cases of sections 7-13 (report, runner semantics); inside `if owned g1` of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
: >"$tmp/kpprop.rates"
cellsall() { awk '/^cells executed/ { ok = ($3 == $5 && $3 > 0) } END { exit !ok }' "$1"; }   # the real run wrote "cells executed N of N pinned", N > 0
kp="$(kpprop "$here/lib")"; note "7ay property: base64 40/44=, url-safe 40, hex 40, HEX 40, [a-z0-9] 40, base32 32 and APIKEY/PASSWD/SESSIONID/API_KEY(7)/DB_PASSWORD(6) values are redacted at >= 99 % of 200; 200 paths, 50 identifiers and common literals survive 100 %" "$([[ -z "$kp" ]] && cellsall "$tmp/kpprop.rates" && echo 0 || echo 1)" "bad: $kp rates: $(tr '\n' ';' <"$tmp/kpprop.rates")"
# Each mutant runs ONLY the cell(s) it is expected to turn red (<want>, prefix-matched) plus the control cell survive-ident, at 200 samples (<ns> overrides: bv
# needs 2000 to tell 0.2 % from 1.1 %): the floors scale with the samples. A run that executed none of its cells reports NO-CELL-RAN and the mutant FAILS.
kppmut() { # kppmut <id> <sed> <want id> [ns] [n] [floor]
  local m="$tmp/kp-mut-$1" out
  rm -rf "$m"; mkdir -p "$m/lib"; cp "$here/lib/keepcell.py" "$m/lib/"
  sed -i.bak "$2" "$m/lib/keepcell.py"; rm -f "$m/lib/keepcell.py.bak"
  if cmp -s "$here/lib/keepcell.py" "$m/lib/keepcell.py"; then note "7$1 mutation applied" 1 "sed changed nothing"; return; fi
  out="$(kpprop "$m/lib" "$3,survive-ident" "${4:-200}" "${5:-200}" "${6:-0.99}")"; if [[ "$out" != *NO-CELL-RAN* && "$out" == *"$3"* ]]; then r=0; else r=1; fi; note "7$1 mutant RED on '$3'" "$r" "got: $out"
}
kp="$(kpprop "$here/lib" "survive-ident,hex40-2piece" 200)"; kn="$(kpprop "$here/lib" "no-such-cell" 200)"
note "7bz property cell filter: the unmutated lib passes the two chosen cells (nothing failing), and a filter naming no cell reports NO-CELL-RAN (a mutant that ran nothing cannot pass)" "$([[ -z "$kp" && "$kn" == *NO-CELL-RAN:no-such-cell* ]] && echo 0 || echo 1)" "got: [$kp] [$kn]"
# 7ca-7cc: the unmutated run must execute EVERY cell it defines. A filter of "" once leaked in as an empty list, ran ZERO cells and left 7ay green.
kpempty() { # kpempty <script> -> failing ids: the script called with EMPTY filter/sample arguments (as the defect passed them) must run every cell
  : >"$tmp/kpe.rates"; local o; o="$("$GUARD" python3 -I -B "$1" "$here/lib" "$tmp/kpe.rates" "" "" "" 2>&1)"
  { [[ -z "$o" ]] && cellsall "$tmp/kpe.rates"; } && echo "" || echo "bad: [$o] $(grep -c . "$tmp/kpe.rates") rate lines"
}
kp="$(kpempty "$tmp/kpprop.py")"; note "7ca the property runner given EMPTY filter arguments runs every cell it defines (cells executed N of N pinned, N > 0, nothing failing)" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "$kp"
sed 's/ or None   # an EMPTY filter/   # an EMPTY filter/' "$tmp/kpprop.py" >"$tmp/kpprop-m1.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m1.py"; then note "7cb mutation applied" 1 "sed changed nothing"; else kp="$(kpempty "$tmp/kpprop-m1.py")"; note "7cb mutant (the empty-filter fix reverted) is RED on 7ca" "$([[ -n "$kp" ]] && echo 0 || echo 1)" "still green"; fi
sed 's/^ONLY = .*$/ONLY = []/' "$tmp/kpprop.py" >"$tmp/kpprop-m2.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m2.py"; then note "7cc mutation applied" 1 "sed changed nothing"; else kp="$(KPPY="$tmp/kpprop-m2.py" kpprop "$here/lib")"; note "7cc mutant (a filter leaks into the real run: zero cells run) is RED on the real 7ay call (CELLS-EXECUTED)" "$([[ "$kp" == *CELLS-EXECUTED-0-OF* ]] && echo 0 || echo 1)" "got: [$kp]"; fi
# 7cd: on() skipping ONE cell silently (before it even records the label) shrinks `ran` and `seen` together, which the old "N of N defined" could not see; the pinned list can.
sed 's/^def on(label):$/def on(label):\n    if label == "pem": return False/' "$tmp/kpprop.py" >"$tmp/kpprop-m3.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m3.py"; then note "7cd mutation applied" 1 "sed changed nothing"; else kp="$(KPPY="$tmp/kpprop-m3.py" kpprop "$here/lib")"; note "7cd mutant (on() silently skips the cell 'pem') is RED on the real 7ay call (CELLS-EXECUTED + UNEXECUTED:pem)" "$([[ "$kp" == *CELLS-EXECUTED-70-OF-71* && "$kp" == *UNEXECUTED:pem* ]] && echo 0 || echo 1)" "got: [$kp]"; fi
# 7ce: ONE cell executing twice (71 labels run, 70 distinct): a SET comparison stayed green; the multiset is red and names it.
sed 's/^def on(label):$/def on(label):\n    if label == "pem": ran.append(label)/' "$tmp/kpprop.py" >"$tmp/kpprop-m4.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m4.py"; then note "7ce mutation applied" 1 "sed changed nothing"; else kp="$(KPPY="$tmp/kpprop-m4.py" kpprop "$here/lib")"; note "7ce mutant (the cell 'pem' executes twice) is RED on the real 7ay call (CELLS-EXECUTED-70-OF-71 + DUPLICATE:pem)" "$([[ "$kp" == *CELLS-EXECUTED-70-OF-71* && "$kp" == *DUPLICATE:pem* ]] && echo 0 || echo 1)" "got: [$kp]"; fi
# 7cf: a RENAMED cell (the pinned label no longer executes, a new one does) prints "executed 70 of 71", never "71 of 71" next to a failure.
sed 's/^def on(label):$/def on(label):\n    if label == "pem": label = "pem-renamed"/' "$tmp/kpprop.py" >"$tmp/kpprop-m5.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m5.py"; then note "7cf mutation applied" 1 "sed changed nothing"; else : >"$tmp/kpm5.rates"; kp="$("$GUARD" python3 -I -B "$tmp/kpprop-m5.py" "$here/lib" "$tmp/kpm5.rates" 2>&1)"; note "7cf mutant (the cell 'pem' renamed) is RED and the count line says 70 of 71, not 71 of 71" "$([[ "$kp" == *UNEXECUTED:pem* && "$kp" == *UNPINNED:pem-renamed* ]] && grep -qx 'cells executed 70 of 71 pinned' "$tmp/kpm5.rates" && echo 0 || echo 1)" "got: [$kp] $(tail -n 1 "$tmp/kpm5.rates")"; fi
kppmut ba 's|_entropy(v) >= 3.0|_entropy(v) >= 6.5|' b32-32
kppmut bb 's|    return sum(p in BIGRAMS|    return False and sum(p in BIGRAMS|' survive-path
kppmut bc 's|SECRET_SUBSTR.search(k) and not|False and not|' env-APIKEY
kppmut bd 's|\[0-9a-fA-F-\]+|[0-9a-fA-F]+|; s|all(c in "abcdef" for c in letters)|False|; s|    if sum(c.isdigit() for c in run) > 0.15 \* len(run):|    if False:|' uuid
kppmut bg 's|ENV_MIN_SUBSTR and _plain(v)|ENV_MIN_SUBSTR and _plain(v) and _looks_random(v)|' env-PGPASSWORD-12lc
kppmut bh 's|    if _glued_path(run, m.string, m.end()):|    if (m.start() > 0 and m.string[m.start() - 1] == ".") or _glued_path(run, m.string, m.end()):|' dot-preceded
kppmut bi 's|\[a-z\]{1,5}(?!\[A-Za-z0-9\])|[A-Za-z0-9]|' numpath-.J7q9
kppmut bk 's|or _segments_ok(run))|or run.count("/") >= 4)|' slash64-json
kppmut bl 's|VARREF.fullmatch(val) or _cmdsubst(val)|val.startswith("$")|' dollar-15
kppmut bm 's|^JOIN_MIN = 24|JOIN_MIN = 200|' chunk3-b32
kppmut bq 's|if (cw + dw) \* 5 < 4 \* (len(core) + dw):|if False:|' survive-realistic
kppmut bs 's|if (cw + dw) \* 5 < 4 \* (len(core) + dw):|if not all(len(seg) == len(core[0]) for seg in core[:-1]):|' chunk3-ragged
kppmut bt 's|if seg.lower() in DIRWORDS:|if False:|' survive-realistic
kppmut bu 's|(_wordy(run) and not _chunked(run))|_wordy(run)|' chunk3-ragged-b32 200 20000 0.993
kppmut bv 's|if seg.lower() in DIRWORDS:|if re.fullmatch(r"[a-z]{4,}", seg):|' lb32-4piece 2000
kppmut bx 's|if i + 2 < len(parts) and all(|if False and all(|' dates-survive
kppmut by 's#^DATE_PIECES = \[.*\]$#DATE_PIECES = [r"[a-z][0-9]{2}"] * 3#' letter2digit-x12
kppmut bw 's#|x\[0-9\]{2}", seg)#|x[0-9]{2}|[a-z][0-9]{1,2}", seg)#' hex40-2piece
kppmut br 's|return sum(_dirlike(seg) for seg in core) \* 2 < len(core) and _looks_random(joined)|return _looks_random(joined)|' survive-realistic
kppmut bo 's|< len(core) and _looks_random(joined)|< len(core)|' survive-single-letter
kppmut bp 's|any(_arg_random(tok) for tok in|any(False for tok in|' cmdsub-echo-20
kppmut bn 's|or _cmdsubst(val) or|or val.startswith("$(") or|' cmdsub-15
kppmut bj 's|    text = NAMEVAL.sub(_nameval, text)|    pass|' text-rule
kppmut be 's|^ENV_MIN = 6|ENV_MIN = 8|' env-API_KEY-7
kpmut an lib/keepcell.py 's|    if _glued_path(run, m.string, m.end()):|    if False:|; s|    return sum(p in BIGRAMS|    return False and sum(p in BIGRAMS|' path kpdirect
kpmut ax lib/keepcell.py 's|(?<!\[A-Za-z0-9._%+-\])||; s|{1,64}@|+@|' slow kpdirect
kpmut ay lib/keepcell.py 's|{0,31}://|*://|' slow kpdirect
kpmut az lib/keepcell.py 's|(?<!\[A-Za-z0-9_-\])eyJ|eyJ|; s|{8,4096}|{8,}|g' slow kpdirect
kpmut at run.sh 's|"".join("%%%02X" % b for b in m.group(0).encode())|"_"|' collide kpnames
kpmut au run.sh 's|cells_base="\$out.run"|cells_base="$out"|' outtxt kpnames
kpmut av run.sh 's|no_answer="timeout"|no_answer="unknown"|' timeout kpnames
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
sleep 0.3; stray="$(pgrep -f "sleep $secs" || true)"
if [[ $rc -eq 143 && -z "$stray" && -z "$(find "$sigtmp" -mindepth 1 | head -1)" ]]; then ok=0; else ok=1; fi
# shellcheck disable=SC2086
[[ -n "$stray" ]] && kill $stray 2>/dev/null
note "13d TERM on run.sh mid-cell: exit 143, no surviving host child, temp dirs gone" $ok "rc=$rc stray='$stray' left: $(find "$sigtmp" -mindepth 1 | head -2 | tr '\n' ' ')"
# R3: truthful sha fields
gr="$tmp/gitrepo"; mkdir -p "$gr/prod-review" "$gr/benchmarks/eval"; echo a >"$gr/prod-review/SKILL.md"
( cd "$gr" && git init -q . && git add prod-review && git -c user.name=t -c user.email=t@e.invalid commit -q -m c )
r="$tmp/r13e.jsonl"; cell "$r" "$good" bare noop EVAL_REPO_ROOT="$gr"
echo b >>"$gr/prod-review/SKILL.md"; cell "$r" "$good" bare noop EVAL_REPO_ROOT="$gr"
sha1="$(rowval "$r" skill_sha 0)"; sha2="$(rowval "$r" skill_sha 1)"; sh1="$(rowval "$r" harness_sha 0)"
if [[ "$sha1" =~ ^[0-9a-f]{4,}$ && "$sha2" == "$sha1+dirty" && "$sh1" == unknown ]]; then ok=0; else ok=1; fi
note "13e sha fields: <sha> clean, <sha>+dirty edited, unknown never committed" $ok "clean=$sha1 edited=$sha2 harness=$sh1"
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
mk_recipe() { awk -v t="$1:" '$0 ~ "^" t {f=1;next} /^[a-z]/ {f=0} f' "$here/../../Makefile"; }
mk_eval="$(mk_recipe eval)"; mk_extras="$(mk_recipe eval-extras)"; mk_leg="$(mk_recipe eval-leg)"
mk_parts="$(sed -n 's/^EVAL_PARTS := //p' "$here/../../Makefile")"
if [[ "$mk_eval" == *'for p in $(EVAL_PARTS); do bash benchmarks/eval/selftest.sh $$p || exit 1; done'* && "$mk_eval" == *eval-extras* \
   && "$mk_extras" == *lib/libtests.sh* && "$mk_extras" == *lint.sh* && "$mk_leg" == *selftest.sh* && "$mk_leg" == *eval-extras* \
   && "$mk_parts" == "$(bash "$here/selftest.sh" --parts)" ]]; then ok=0; else ok=1; fi
note "13i make eval runs EVERY selftest part (Makefile EVAL_PARTS == selftest.sh --parts), then libtests and lint (eval-extras); eval-leg runs one" $ok "eval: $mk_eval | extras: $mk_extras | leg: $mk_leg | parts: $mk_parts"

