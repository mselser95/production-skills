#!/usr/bin/env bash
: "${fb?}" "${frec?}" "${good?}" "${here?}" "${realcodex?}" "${realhome?}" "${skills?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g18-g21.sh -- groups g18 g19 g21 of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
if own g18; then
# ---- 18: per-kind reports (seeded recall vs clean false-positive control) --------------------
mkkinds() { # mkkinds <file> <n-seeded-tasks> <n-clean-tasks>: skill WINS on seeded, LOSES on clean, 2 reps per arm
python3 -I -B - "$1" "$2" "$3" <<'PY'
import json, sys
f, ns, nc = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
with open(f, "w") as o:
    for kind, n in (("seeded", ns), ("clean", nc)):
        for t in range(n):
            for rep in (1, 2):
                for arm in ("skill", "bare"):
                    win = (arm == "skill") == (kind == "seeded")   # seeded: skill passes; clean: bare passes
                    o.write(json.dumps({"task": "%s%d" % (kind[0], t), "skill": "prod-review", "split": "heldout", "kind": kind, "language": "go", "arm": arm,
                                        "host": "claude", "model": "m", "rep": rep, "pass": win,
                                        "metrics": {"found": 2 if arm == "skill" else 1, "false_positives": 0 if win else 1}}) + "\n")
PY
}
verdict_lines() { grep -E '(helps|hurts|no evidence|insufficient tasks)' | grep -v '^WARNING' || true; }
mkkinds "$tmp/k1.jsonl" 6 6; out="$(python3 -I -B "$here/report.py" "$tmp/k1.jsonl" 2>&1)"
l1="$(echo "$out" | grep -E '^recall \(seeded\)' || true)"; l2="$(echo "$out" | grep -E '^false-positive control \(clean\)' || true)"
if [[ "$l1" == *helps && "$l2" == *hurts ]]; then r=0; else r=1; fi
note "18a skill wins on seeded and LOSES on clean -> recall line helps, false-positive line hurts" "$r" "$l1 // $l2"
vl="$(echo "$out" | verdict_lines)"; nv="$(echo "$vl" | grep -c . || true)"; nk="$(echo "$vl" | grep -cE 'seeded|clean' || true)"
d1="$(echo "$vl" | grep -E '^prod-review +claude +m +n/a +heldout +go +seeded ' || true)"; d2="$(echo "$vl" | grep -E '^prod-review +claude +m +n/a +heldout +go +clean ' || true)"
if [[ "$nv" == 4 && "$nk" == 4 && "$d1" == *helps && "$d2" == *hurts ]]; then r=0; else r=1; fi
note "18b no pooled verdict: exactly 4 verdict lines (2 kinds x diff row + named line), every one names its kind" "$r" "n=$nv named=$nk // $vl"
mkkinds "$tmp/k2.jsonl" 3 6; out="$(python3 -I -B "$here/report.py" "$tmp/k2.jsonl" 2>&1)"
l1="$(echo "$out" | grep -E '^recall \(seeded\)' || true)"; l2="$(echo "$out" | grep -E '^false-positive control \(clean\)' || true)"
if [[ "$l1" == *"insufficient tasks (n=3)" && "$l2" != *insufficient* && "$l2" == *hurts ]]; then r=0; else r=1; fi
note "18c <5 paired seeded tasks but 6 clean: 'insufficient tasks' on the seeded line ONLY" "$r" "$l1 // $l2"
l="$(echo "$out" | grep -E '^prod-review +claude +m +n/a +heldout +go +seeded +skill ' || true)"
if [[ "$l" =~ [[:space:]]0\.00[[:space:]]+2\.00$ ]]; then r=0; else r=1; fi
note "18d report: mean false_positives and found per row printed per arm and kind (seeded skill: 0.00 / 2.00)" "$r" "$l"
{ head -n 1 "$tmp/k1.jsonl"; sed 1d "$tmp/k1.jsonl" | head -n 1 | python3 -I -B -c 'import json,sys; r=json.loads(sys.stdin.read()); del r["kind"]; print(json.dumps(r))'; } >"$tmp/nokind.jsonl"
msg="$(python3 -I -B "$here/report.py" "$tmp/nokind.jsonl" 2>&1 >/dev/null)"; rc=$?
if [[ $rc -ne 0 && "$msg" == *"nokind.jsonl:2:"* && "$msg" == *kind* ]]; then r=0; else r=1; fi
note "18e a row without kind -> non-zero exit naming file:line (no silent default)" "$r" "rc=$rc $msg"
python3 -I -B "$here/report.py" "$tmp/k1.jsonl" >"$tmp/k.a" 2>&1; python3 -I -B "$here/report.py" "$tmp/k1.jsonl" >"$tmp/k.b" 2>&1
cmp -s "$tmp/k.a" "$tmp/k.b"; r=$?
note "18f kinds report: same seed twice -> identical output" "$r" "outputs differ"
# 18g: two languages are never pooled. Python rows: 6 seeded + 6 clean tasks (skill wins seeded, loses clean);
# Rust rows: 3 seeded tasks, skill LOSES. Pooled it would be 9 seeded tasks and a mixed number.
mkkinds "$tmp/lp.jsonl" 6 6; mkkinds "$tmp/lr0.jsonl" 3 0
python3 -I -B - "$tmp/lp.jsonl" "$tmp/lr0.jsonl" "$tmp/lang.jsonl" <<'PY'
import json, sys
with open(sys.argv[3], "w") as o:
    for f, lang, flip in ((sys.argv[1], "python", False), (sys.argv[2], "rust", True)):
        for line in open(f):
            r = json.loads(line); r["language"] = lang
            if flip and r["kind"] == "seeded": r["pass"] = (r["arm"] == "bare")
            o.write(json.dumps(r) + "\n")
PY
out="$(python3 -I -B "$here/report.py" "$tmp/lang.jsonl" 2>&1)"
lp="$(echo "$out" | grep -E '^recall \(seeded\): .*/python ' || true)"; lr="$(echo "$out" | grep -E '^recall \(seeded\): .*/rust ' || true)"
nrec="$(echo "$out" | grep -cE '^recall \(seeded\)' || true)"; ncl="$(echo "$out" | grep -cE '^false-positive control \(clean\)' || true)"
if [[ "$nrec" == 2 && "$ncl" == 1 && "$lp" == *"tasks=6"*helps && "$lr" == *"tasks=3"*"insufficient tasks (n=3)" ]]; then r=0; else r=1; fi
note "18g two languages are never pooled: one recall line per language (python 6 tasks helps / rust 3 tasks insufficient), clean only for python" "$r" "n=$nrec/$ncl // $lp // $lr"
{ head -n 1 "$tmp/k1.jsonl"; sed 1d "$tmp/k1.jsonl" | head -n 1 | python3 -I -B -c 'import json,sys; r=json.loads(sys.stdin.read()); del r["language"]; print(json.dumps(r))'; } >"$tmp/nolang.jsonl"
msg="$(python3 -I -B "$here/report.py" "$tmp/nolang.jsonl" 2>&1 >/dev/null)"; rc=$?
if [[ $rc -ne 0 && "$msg" == *"nolang.jsonl:2:"* && "$msg" == *language* ]]; then r=0; else r=1; fi
note "18h a row without language -> non-zero exit naming file:line (no silent default)" "$r" "rc=$rc $msg"

fi
if own g19; then
# ---- 19: the output schema mechanism, the row, lint ---------------------------------------------
sch="$tmp/schema/output.schema.json"; mkdir -p "$tmp/schema"
printf '{\n  "type": "object",\n  "properties": {"findings": {"type": "array"}},\n  "required": ["findings"],\n  "additionalProperties": false\n}\n' >"$sch"
compact='{"type":"object","properties":{"findings":{"type":"array"}},"required":["findings"],"additionalProperties":false}'
ADAPTER_SCHEMA="$sch" adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; arc=$?; av="$AH/claude.argv"
if [[ $arc -eq 0 && "$(argafter "$av" --json-schema)" == "$compact" ]]; then ok=0; else ok=1; fi
note "19a claude with a schema file: --json-schema <the schema as one line of JSON>" $ok "rc=$arc $(tr '\n' '|' <"$av")"
adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; arc=$?; av="$AH/claude.argv"
if [[ $arc -eq 0 ]] && ! grep -qx -- --json-schema "$av"; then ok=0; else ok=1; fi
note "19b claude without a schema file: no --json-schema" $ok "rc=$arc $(tr '\n' '|' <"$av")"
ADAPTER_SCHEMA="$sch" adapter codex read-only CODEX_API_KEY=k; arc=$?; xv="$frec/codex.argv"
# 19c BEFORE: --output-schema <path> AND -o <home>/.eval-codex-last.txt (read back). AFTER: --output-schema only; no -o, no file in the cell is read back.
if [[ $arc -eq 0 && "$(argafter "$xv" --output-schema)" == "$sch" ]] && ! grep -qx -- -o "$xv" && ! grep -q 'eval-codex' "$xv"; then ok=0; else ok=1; fi
note "19c codex with a schema file: --output-schema <that path>, and NO -o / no result file in the cell" $ok "rc=$arc $(tr '\n' '|' <"$xv")"
adapter codex read-only CODEX_API_KEY=k; arc=$?; xv="$frec/codex.argv"
if [[ $arc -eq 0 ]] && ! grep -qx -- --output-schema "$xv" && ! grep -qx -- -o "$xv"; then ok=0; else ok=1; fi
note "19d codex without a schema file: neither --output-schema nor -o" $ok "rc=$arc $(tr '\n' '|' <"$xv")"
jdoc() { python3 -I -B -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True))' "$1" 2>/dev/null || echo "<not json>"; }
echo '{"result":"prose that must lose","is_error":false,"total_cost_usd":0.001,"usage":{"input_tokens":1,"output_tokens":2},"structured_output":{"findings":[{"id":1}]}}' >"$frec/claude.out"
ADAPTER_SCHEMA="$sch" adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; arc=$?
if [[ $arc -eq 0 && "$(jdoc "$tmp/aout.txt")" == '{"findings": [{"id": 1}]}' ]]; then ok=0; else ok=1; fi
note "19e claude result with structured_output: the output file is exactly that document (not the result prose)" $ok "rc=$arc out: $(head -c 200 "$tmp/aout.txt")"
echo '{"result":"{\"findings\":[{\"id\":2}]}","is_error":false,"total_cost_usd":0.001,"usage":{"input_tokens":1,"output_tokens":2}}' >"$frec/claude.out"
ADAPTER_SCHEMA="$sch" adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; arc=$?
if [[ $arc -eq 0 && "$(cat "$tmp/aout.txt")" == '{"findings":[{"id":2}]}' ]]; then ok=0; else ok=1; fi
note "19f claude result text that is JSON, no structured field: the output file is that text, unchanged" $ok "rc=$arc out: $(head -c 200 "$tmp/aout.txt")"
echo '{"result":"just prose","is_error":false,"structured_output":null,"usage":{}}' >"$frec/claude.out"
ADAPTER_SCHEMA="$sch" adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; arc=$?
if [[ $arc -eq 0 && "$(cat "$tmp/aout.txt")" == "just prose" ]]; then ok=0; else ok=1; fi
note "19g claude prose, structured_output null: the prose is passed through (the row will say output_valid:false)" $ok "rc=$arc out: $(head -c 200 "$tmp/aout.txt")"
rm -f "$frec/claude.out"
printf '%s\n' '{"findings":[{"id":3}]}' >"$frec/codex.last"
printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"{\"findings\":[{\"id\":5}]}"}}' '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}' >"$frec/codex.jsonl"
ADAPTER_SCHEMA="$sch" adapter codex read-only CODEX_API_KEY=k; arc=$?
# 19h BEFORE: the -o last-message file was the document, preferred over the JSONL item. AFTER: a -o file (decoy {"id":3}, written if -o were passed) is never read; the stream's item is the document.
if [[ $arc -eq 0 && "$(jdoc "$tmp/aout.txt")" == '{"findings": [{"id": 5}]}' ]]; then ok=0; else ok=1; fi
note "19h codex: the stream's last agent_message is the document; a decoy last-message file is never read" $ok "rc=$arc out: $(head -c 200 "$tmp/aout.txt")"
rm -f "$frec/codex.last"; printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"{\"findings\":[{\"id\":4}]}"}}' '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}' >"$frec/codex.jsonl"
ADAPTER_SCHEMA="$sch" adapter codex read-only CODEX_API_KEY=k; arc=$?
if [[ $arc -eq 0 && "$(jdoc "$tmp/aout.txt")" == '{"findings": [{"id": 4}]}' ]]; then ok=0; else ok=1; fi
note "19i codex: no -o file written -> the last agent_message of the JSONL is the document" $ok "rc=$arc out: $(head -c 200 "$tmp/aout.txt")"
rm -f "$frec/codex.jsonl"
# stdin: the caller's stdin is a pipe that never closes; codex must still get the prompt and end
mkfifo "$tmp/hang.fifo"; sleep 60 >"$tmp/hang.fifo" & holder=$!
: >"$frec/stdincheck"
ADAPTER_SCHEMA="$sch" adapter codex read-only CODEX_API_KEY=k <"$tmp/hang.fifo"; arc=$?
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null; rm -f "$frec/stdincheck" "$tmp/hang.fifo"
if [[ $arc -eq 0 && "$(cat "$frec/codex.stdin" 2>&1)" == "do the thing" ]] && grep -qx -- - "$frec/codex.argv"; then ok=0; else ok=1; fi
note "19j codex: stdin is the prompt FILE (arg '-'), never the caller's never-closing pipe: no hang" $ok "rc=$arc stdin saw: $(cat "$frec/codex.stdin" 2>&1)"

# the row, through run.sh (stub host) with a corpus whose skill has a schema
scorp="$tmp/scorp"; jt="$(mktask "$scorp" prod-review t-js heldout jsonobj)"; mkdir -p "$scorp/prod-review/_lib"; cp "$sch" "$scorp/prod-review/_lib/output.schema.json"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "I found a bug in the handler." >"$2"\n' >"$tmp/prose.sh"
r="$tmp/r19a.jsonl"; cell "$r" "$jt" skill solve
if [[ "$(rowval "$r" output_valid)" == true && "$(rowval "$r" pass)" == true && "$(rowval "$r" kind)" == seeded ]]; then ok=0; else ok=1; fi
note "19k schema applies, agent writes a JSON object -> row output_valid:true, kind from task.json, pass:true" $ok "row: $(cut -c1-300 "$r" 2>&1)"
r="$tmp/r19b.jsonl"; cell "$r" "$jt" skill solve STUB_SOLVE_CMD="$tmp/prose.sh"
if [[ "$(nrows "$r")" == 1 && "$(rowval "$r" output_valid)" == false && "$(rowval "$r" pass)" == false && "$(rowval "$r" metrics)" == *"'found': 0"* ]]; then ok=0; else ok=1; fi
note "19l host returns prose -> a row exists, output_valid:false, pass:false, the grader still ran" $ok "row: $(cut -c1-300 "$r" 2>&1)"
r="$tmp/r19c.jsonl"; cell "$r" "$jt" skill noop
if [[ "$(nrows "$r")" == 1 && "$(rowval "$r" output_valid)" == false && "$(rowval "$r" pass)" == false ]]; then ok=0; else ok=1; fi
note "19m host returns nothing -> a row exists, output_valid:false, pass:false" $ok "row: $(cut -c1-300 "$r" 2>&1)"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "[1,2]" >"$2"\n' >"$tmp/array.sh"
r="$tmp/r19d.jsonl"; cell "$r" "$jt" skill solve STUB_SOLVE_CMD="$tmp/array.sh"
if [[ "$(rowval "$r" output_valid)" == false ]]; then ok=0; else ok=1; fi
note "19n valid JSON that is not an OBJECT (an array) -> output_valid:false" $ok "row: $(cut -c1-300 "$r" 2>&1)"
r="$tmp/r19e.jsonl"; cell "$r" "$good" skill solve
if [[ "$(rowval "$r" output_valid)" == None && "$(rowval "$r" kind)" == seeded ]]; then ok=0; else ok=1; fi
note "19o no schema for the skill -> output_valid:null" $ok "row: $(cut -c1-300 "$r" 2>&1)"
ck="$(TASK_KIND=clean mktask "$tmp/kcorp" prod-review t-clean heldout good)"; r="$tmp/r19f.jsonl"; cell "$r" "$ck" skill solve
if [[ "$(rowval "$r" kind)" == clean ]]; then ok=0; else ok=1; fi
note "19p row kind is copied from task.json (clean)" $ok "row: $(cut -c1-300 "$r" 2>&1)"
cl="$(TASK_LANG=rust mktask "$tmp/lcorp" prod-review t-rust heldout good)"; r="$tmp/r19f2.jsonl"; cell "$r" "$cl" skill solve
if [[ "$(rowval "$r" language)" == rust ]]; then ok=0; else ok=1; fi
note "19p2 row language is copied from task.json (rust)" $ok "row: $(cut -c1-300 "$r" 2>&1)"
# through run.sh with the FAKE hosts: the 9th adapter argument really carries the schema
echo '{"result":"x","is_error":false,"usage":{},"structured_output":{"found":1,"findings":[]}}' >"$frec/claude.out"
# 19q needs a GRADED claude row, which exists only where a confined cell does (macOS seatbelt); elsewhere run.sh refuses
# to grade an unconfined agent's workdir (grader-unconfined) and 19q2 asserts that refusal instead.
if darwin_only 19q; then
runclaude "$jt" "$tmp/r19g.jsonl"
if [[ "$(rowval "$tmp/r19g.jsonl" output_valid)" == true && "$(rowval "$tmp/r19g.jsonl" pass)" == true && "$(argafter "$(find "$KT" -name claude.argv | head -1)" --json-schema)" == "$compact" ]]; then ok=0; else ok=1; fi
note "19q run.sh -> claude adapter: schema passed, structured document graded, row output_valid:true" $ok "row: $(cut -c1-300 "$tmp/r19g.jsonl" 2>&1)"
fi
if [[ "$PLATFORM" != Darwin ]]; then
  runclaude "$jt" "$tmp/r19g2.jsonl"; rc19q2=$?
  if [[ $rc19q2 -eq 0 && "$(nrows "$tmp/r19g2.jsonl")" == 1 && "$(rowval "$tmp/r19g2.jsonl" error)" == grader-unconfined && "$(rowval "$tmp/r19g2.jsonl" sandbox)" == off \
     && "$(rowval "$tmp/r19g2.jsonl" pass)" == false && "$(rowval "$tmp/r19g2.jsonl" exit)" == -1 && -z "$(find "$KT" -name claude.argv 2>/dev/null | head -1)" ]]; then ok=0; else ok=1; fi
  note "19q2 run.sh -> claude adapter, no confined cell (sandbox off): the row is grader-unconfined, pass:false, exit -1, the host was never invoked, run.sh exits 0" $ok "rc=$rc19q2 invoked=$(find "$KT" -name claude.argv 2>/dev/null | head -1) row: $(cut -c1-300 "$tmp/r19g2.jsonl" 2>&1)"
fi
# 19q3 (every platform): the schema reaches the claude adapter through run.sh whether or not the row can be graded
runclaude "$jt" "$tmp/r19g3.jsonl" EVAL_SKIP_GRADER=1
if [[ "$(argafter "$(find "$KT" -name claude.argv | head -1)" --json-schema)" == "$compact" && "$(rowval "$tmp/r19g3.jsonl" error)" == grader-skipped ]]; then ok=0; else ok=1; fi
note "19q3 run.sh -> claude adapter (grader skipped): the 9th argument carries the schema as --json-schema, on every platform" $ok "row: $(cut -c1-300 "$tmp/r19g3.jsonl" 2>&1)"
rm -f "$frec/claude.out"
printf '%s\n' '{"found":0,"findings":[]}' >"$frec/codex.last"   # decoy: never read now
printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"{\"found\":1,\"findings\":[]}"}}' '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}' >"$frec/codex.jsonl"
inroot
env CODEX_API_KEY=k EVAL_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 PATH="$fb:$PATH" HOME="$realhome" EVAL_SKILLS_ROOT="$skills" \
  "$GUARD" bash "$here/run.sh" --task "$jt" --arm bare --host codex --rep 1 --out "$tmp/r19h.jsonl" >/dev/null 2>&1; rc=$?
rm -f "$frec/codex.last" "$frec/codex.jsonl"
if [[ $rc -eq 0 && "$(rowval "$tmp/r19h.jsonl" output_valid)" == true && "$(argafter "$frec/codex.argv" --output-schema)" == "$(cd "$scorp" && pwd)/prod-review/_lib/output.schema.json" ]]; then ok=0; else ok=1; fi
note "19r run.sh -> codex adapter: --output-schema is the skill's _lib/output.schema.json, the stream's document graded (BEFORE: the -o file)" $ok "rc=$rc row: $(cut -c1-300 "$tmp/r19h.jsonl" 2>&1)"
# lint
mktask "$tmp/l-nokind" prod-review t-nokind heldout good >/dev/null
python3 -I -B - "$tmp/l-nokind/prod-review/t-nokind/task.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); del t["kind"]; json.dump(t, open(sys.argv[1], "w"))
PY
lint_case "19s lint RED on a task.json without kind" "$tmp/l-nokind" 1 "missing key 'kind'"
mktask "$tmp/l-emptykind" prod-review t-ek heldout good >/dev/null
sed 's/"kind":"seeded"/"kind":" "/' "$tmp/l-emptykind/prod-review/t-ek/task.json" >"$tmp/ek.json" && cp "$tmp/ek.json" "$tmp/l-emptykind/prod-review/t-ek/task.json"
lint_case "19t lint RED on a blank kind" "$tmp/l-emptykind" 1 "key 'kind' has the wrong type"
mktask "$tmp/l-nolang" prod-review t-nolang heldout good >/dev/null
python3 -I -B - "$tmp/l-nolang/prod-review/t-nolang/task.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); del t["language"]; json.dump(t, open(sys.argv[1], "w"))
PY
lint_case "19s2 lint RED on a task.json without language" "$tmp/l-nolang" 1 "missing key 'language'"
REF_OUT="the reference wrote prose" mktask "$tmp/l-sbad" prod-review t-sb heldout jsonobj >/dev/null; mkdir -p "$tmp/l-sbad/prod-review/_lib"; cp "$sch" "$tmp/l-sbad/prod-review/_lib/"
lint_case "19u lint RED when the reference output is not a JSON object under a schema" "$tmp/l-sbad" 1 "did not write a JSON object"
mktask "$tmp/l-sok" prod-review t-so heldout jsonobj >/dev/null; mkdir -p "$tmp/l-sok/prod-review/_lib"; cp "$sch" "$tmp/l-sok/prod-review/_lib/"
lint_case "19v lint GREEN: schema present, reference writes a JSON object, kind set" "$tmp/l-sok" 0 "lint: ok"

fi
if own g21; then
# ---- 21: second security review: the credential copy cannot be left behind, the grader never reads an agent-writable workdir ------
# Everything below uses a FAKE codex (a dir of ours first on PATH), a FAKE caller home and a FAKE credential. Nothing touches a real
# ~/.codex, ~/.claude* or ~/.ssh. The fake's behaviour is the content of $fx/bin/mode, read from its own install dir (the sandboxed
# environment is sealed, and a sandboxed fake may read only its own install root).
SC="$tmp/s21"; mkdir -p "$SC/stubpy" "$SC/ftdeny"; fx="$SC/fx"; mkdir -p "$fx/bin"
S21CRED='{"canary":"S21-CRED-CANARY-0451"}'
cat >"$fx/bin/codex" <<'FAKE'
#!/usr/bin/env bash
D="$(cd "$(dirname "$0")" && pwd)"; mode="$(cat "$D/mode" 2>/dev/null)"; cat >/dev/null
echo x >>"$D/invoked" 2>/dev/null
res=""
lnk() { if ln "$1" "$2" 2>/dev/null; then res="$res ln=ok"; else res="$res ln=denied"; fi; }
case "$mode" in
  perms500|perms000|uchg)
    lnk "$CODEX_HOME/auth.json" "$TMPDIR/stash.json"; lnk "$CODEX_HOME/auth.json" "$GOCACHE/stash2.json"
    cp "$CODEX_HOME/auth.json" "$TMPDIR/copy.json" 2>/dev/null && res="$res cp=ok"
    if [ "$mode" = uchg ]; then chflags uchg "$CODEX_HOME/auth.json" "$TMPDIR/stash.json" 2>/dev/null && res="$res uchg=ok"; fi
    chmod 000 "$TMPDIR" "$GOCACHE" 2>/dev/null && res="$res lockdirs=ok"
    if [ "$mode" = perms000 ]; then chmod 000 "$CODEX_HOME" && res="$res home=000"; else chmod 500 "$CODEX_HOME" && res="$res home=500"; fi ;;
  plant-git) read -r c <"$D/canary-path"; printf '[core]\n\tfsmonitor = %s\n' "sh -c 'touch $c'" >>"$PWD/.git/config" ;;
  orphan:*) rm -f "$D/orphan.pid"   # the escape (setsid) must be COMPLETE before this fake exits, else the adapter's group kill can win the race against the interpreter start and no process ever escapes
    python3 -c "import os,time;os.setsid();open('$D/orphan.pid','w').write(str(os.getpid()));time.sleep(60)  # ${mode#orphan:}" &
    for _ in $(seq 200); do [ -s "$D/orphan.pid" ] && break; sleep 0.05; done ;;
esac
if [ "$mode" = trailing ]; then
  echo '{"type":"item.completed","item":{"type":"agent_message","text":"REAL"}}'
  echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'
  echo '{"type":"item.completed","item":{"type":"agent_message","text":"FORGED"}}'
  echo '{"type":"turn.completed","usage":{"input_tokens":999999,"output_tokens":999999}}'
  exit 0
fi
echo '{"type":"item.completed","item":{"type":"agent_message","text":"OK'"$res"'"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'
FAKE
chmod +x "$fx/bin/codex"
# 21cl claude host parity with codex's own exits: the CLI exits 1 on an is_error result (and 0 elsewhere); the parser's verdict (6 host-error,
# 5 stream-invalid; an EMPTY capture stays the CLI's exit 1, case 23-1) is the adapter's exit, never the CLI's bare 1; a stream-json-shaped capture (several documents) is invalid;
# the answer file is empty and the usage is null for every one. Read-only cell: the fake is run with the read-only profile throughout.
cl21() { # <canned stdout> <cli rc> -> $c_rc, $c_err, $c_out
  if [[ -n "$1" ]]; then printf '%s\n' "$1" >"$frec/claude.out"; else : >"$frec/claude.out"; fi; echo "$2" >"$frec/claude.rc"
  adapter claude read-only CLAUDE_CODE_OAUTH_TOKEN=CRED-CANARY-123 EVAL_CLAUDE_NO_SANDBOX=1; c_rc=$?
  c_err="$(python3 -I -B -c 'import json,sys;print(json.load(open(sys.argv[1])).get("error",""))' "$tmp/ausage.json" 2>/dev/null)"; c_out="$(cat "$tmp/aout.txt" 2>/dev/null)"
}
cl21 '{"type":"result","subtype":"error_max_budget_usd","is_error":true,"result":"budget exceeded","usage":{"input_tokens":1,"output_tokens":2}}' 1; e1="$c_rc|$c_err|$c_out"
cl21 '{"type":"result","subtype":"success","is_error":true,"result":"API Error","usage":{"input_tokens":1,"output_tokens":2}}' 0; e2="$c_rc|$c_err|$c_out"
cl21 '{"type":"system","subtype":"init"}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{}}]}}
{"type":"result","subtype":"success","is_error":false,"result":"OK","usage":{"input_tokens":1,"output_tokens":2}}' 0; e3="$c_rc|$c_err|$c_out"
cl21 '' 1; e4="$c_rc|$c_err|$c_out"
rm -f "$frec/claude.out" "$frec/claude.rc"
if [[ "$e1" == "6|host-error: is_error (error_max_budget_usd): budget exceeded|" && "$e2" == "6|host-error: is_error (success): API Error|" && "$e3" == "5|stream-invalid|" && "$e4" == "1|stream-incomplete|" ]]; then ok=0; else ok=1; fi
note "21cl claude: CLI exit 1 with an is_error result -> adapter exit 6 (host-error, message kept); a multi-document stream -> 5; empty output stays the CLI exit 1 (a bare host exit); no answer, usage error class in the usage file" $ok "e1=$e1 e2=$e2 e3=$e3 e4=$e4"
# 21cl-b every error subtype the CLI emits (error_max_turns, error_during_execution, error_max_structured_output_retries; error_max_budget_usd is above)
# with the CLI's real exit 1 and is_error true -> 6 with the subtype named; an error subtype whose is_error is (wrongly) false is still a host-error, never a pass
cl21 '{"type":"result","subtype":"error_max_turns","is_error":true,"num_turns":9,"usage":{"input_tokens":1,"output_tokens":2}}' 1; f1="$c_rc|$c_err|$c_out"
cl21 '{"type":"result","subtype":"error_during_execution","is_error":true,"usage":{"input_tokens":1,"output_tokens":2}}' 1; f2="$c_rc|$c_err|$c_out"
cl21 '{"type":"result","subtype":"error_max_structured_output_retries","is_error":true,"usage":{"input_tokens":1,"output_tokens":2}}' 1; f3="$c_rc|$c_err|$c_out"
cl21 '{"type":"result","subtype":"error_max_turns","is_error":false,"result":"partial","usage":{"input_tokens":1,"output_tokens":2}}' 1; f4="$c_rc|$c_err|$c_out"
rm -f "$frec/claude.out" "$frec/claude.rc"
if [[ "$f1" == "6|host-error: is_error (error_max_turns)|" && "$f2" == "6|host-error: is_error (error_during_execution)|" && "$f3" == "6|host-error: is_error (error_max_structured_output_retries)|" && "$f4" == "6|host-error: is_error (error_max_turns): partial|" ]]; then ok=0; else ok=1; fi
note "21cl-b claude: error_max_turns / error_during_execution / error_max_structured_output_retries with CLI exit 1 -> adapter exit 6 naming the subtype; an error subtype with is_error false is still 6" $ok "f1=$f1 f2=$f2 f3=$f3 f4=$f4"
# the removal seam of the harness is `python3 .../lib/scrub.py rmcell` (run.sh calls the interpreter by NAME, so a stub python3 first on PATH is the seam):
# the stub execs the real interpreter (absolute path resolved HERE, before PATH changes: no recursion) for everything but that one argv
REALPY="$(command -v python3)"
printf '#!/bin/sh\ncase " $* " in *scrub.py*" rmcell "*) echo "survivor: injected" >&2; exit 1 ;; esac\nexec "%s" "$@"\n' "$REALPY" >"$SC/stubpy/python3"; chmod +x "$SC/stubpy/python3"
setfx() { echo "$1" >"$fx/bin/mode"; rm -f "$fx/bin/invoked"; echo "${GCAN:-$SC/canary-plant}" >"$fx/bin/canary-path"; }
echo "$S21CRED" >"$realcodex/auth.json"; chmod 600 "$realcodex/auth.json"
s21find() { grep -rl -D skip S21-CRED-CANARY-0451 "$@" 2>/dev/null | sort | tr '\n' ' '; }   # files under the given trees that hold the credential

# 21a (REAL sandbox-exec; the fake codex is confined by the same profile as a live one): the agent hard-links the staged credential
# into its tmp and gocache, copies it, locks the dirs (chmod 000) and the home (500 / 000), and sets uchg. BEFORE: `rm -f` of the copy failed
# silently and the 0600 credential stayed on disk. AFTER: the adapter resets permissions from outside, the held descriptor wipes the
# staged inode (so every hard link is empty) and the name is gone; the agent's own COPY is another inode (the cell removal's job: 21b).
if darwin_only 21a; then
  for m in perms500 perms000 uchg; do
    setfx "$m"; CXSB=1 adapter codex read-only DENYROOTS="$SC/ftdeny" PATH="$fx/bin:$fb:$PATH"; arc=$?
    python3 -I -B "$here/lib/scrub.py" reset "$AH"; python3 -I -B "$here/lib/scrub.py" reset "$AG"
    left="$(s21find "$AH" "$AG" "$tmp/adapter.out" "$tmp/adapter.err")"; said="$(cat "$tmp/aout.txt" 2>/dev/null)"
    if [[ $arc -eq 0 && ! -e "$AH/auth.json" && "$said" == *ln=ok* && "$said" == *lockdirs=ok* && -e "$AH/tmp/stash.json" && ! -s "$AH/tmp/stash.json" \
       && -e "$AG/stash2.json" && ! -s "$AG/stash2.json" && "$left" == "$AH/tmp/copy.json " ]]; then ok=0; else ok=1; fi
    note "21a/$m sandboxed codex: chmod/uchg/hard-link attack on the staged credential: name gone, every hard link wiped through the held fd (rc $arc)" $ok "rc=$arc said=[$said] left=[$left] stash=$(wc -c <"$AH/tmp/stash.json" 2>&1)"
  done
fi

# 21b run.sh level, portable (EVAL_NO_SANDBOX + EVAL_SKIP_GRADER: the host runs, the cell is removed): the whole cell is GONE after the run
kxn=0
runfx() { # runfx <mode> [env...] -> $KX (TMPDIR of the run), row in $KX.jsonl, rc in $KXRC
  KX="$tmp/kx$((++kxn))"; mkdir -p "$KX"; setfx "$1"; shift
  inroot "$KX"
  env -u CODEX_API_KEY EVAL_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 PATH="$fx/bin:$fb:$PATH" HOME="$realhome" TMPDIR="$KX" EVAL_CODEX_REAL_HOME="$realcodex" \
    EVAL_SKILLS_ROOT="$skills" "$@" "$GUARD" bash "$here/run.sh" --task "$good" --arm bare --host codex --rep 1 --out "$KX.jsonl" >"$KX.out" 2>"$KX.err"
  KXRC=$?
}
for m in perms500 perms000 uchg; do
  if [[ $m == uchg ]] && ! command -v chflags >/dev/null 2>&1; then continue; fi
  runfx "$m"; python3 -I -B "$here/lib/scrub.py" reset "$KX"
  left="$(find "$KX" -mindepth 1 -not -path "$KX/cells" -not -path "$KX/cells/*" | head -3 | tr '\n' ' ')"
  if [[ $KXRC -eq 0 && -z "$left" && -z "$(s21find "$KX")" && "$(rowval "$KX.jsonl" error)" != scrub-failed* && "$(nrows "$KX.jsonl")" == 1 ]]; then ok=0; else ok=1; fi
  note "21b/$m run.sh: after a chmod/uchg/hard-link attack the cell is removed (nothing left under the temp root, no credential byte anywhere)" $ok "rc=$KXRC left=[$left] row-error=$(rowval "$KX.jsonl" error)"
done

# 21c removal FAILS (a stub python3 first on PATH, test-only: `scrub.py rmcell` exits 1 `survivor: injected`, everything else runs the real interpreter): the row says scrub-failed with the path, exit 4, a loud line, and the staged
# inode plus every hard link to it are already EMPTY (the fd wipe does not depend on removal). The agent's own copy (copy.json) is the
# one place the bytes survive, which is why the removal verification and the exit status exist.
runfx perms500 PATH="$SC/stubpy:$fx/bin:$fb:$PATH"; python3 -I -B "$here/lib/scrub.py" reset "$KX"
cell="$(find "$KX" -maxdepth 1 -name 'eval-cell.*' | head -1)"
left="$(s21find "$KX")"
if [[ $KXRC -eq 4 && "$(rowval "$KX.jsonl" error)" == scrub-failed:* && "$(cat "$KX.err")" == *"SCRUB FAILED"* && -n "$cell" \
   && ! -s "$cell/home/auth.json" && -e "$cell/celltmp/stash.json" && ! -s "$cell/celltmp/stash.json" \
   && -e "$cell/gocache/stash2.json" && ! -s "$cell/gocache/stash2.json" && "$left" == "$cell/celltmp/copy.json " ]]; then ok=0; else ok=1; fi
note "21c removal failure: row error scrub-failed:<path>, exit 4, SCRUB FAILED on stderr, hard-linked credential content already wiped" $ok "rc=$KXRC row-error=$(rowval "$KX.jsonl" error) cell=[$cell] left=[$left]"
runfx perms500 PATH="$SC/stubpy:$fx/bin:$fb:$PATH" EVAL_KEEP=1; python3 -I -B "$here/lib/scrub.py" reset "$KX"
# (EVAL_KEEP keeps the dirs but never the credential name)
if [[ $KXRC -eq 0 && -z "$(find "$KX" -name auth.json | head -1)" || $KXRC -eq 4 ]]; then ok=0; else ok=1; fi
note "21c2 EVAL_KEEP=1 never keeps the credential copy (name removed, or exit 4 when removal failed)" $ok "rc=$KXRC"

# 21d the Codex stream: exactly one terminal event, nothing after it, one final answer candidate
w() { printf '%s\n' "$@" >"$SC/st.jsonl"; }
A='{"type":"item.completed","item":{"type":"agent_message","text":"ANSWER"}}'; B='{"type":"item.completed","item":{"type":"agent_message","text":"SECOND"}}'
T='{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'; F='{"type":"turn.completed","usage":{"input_tokens":999999,"output_tokens":999999}}'
C='{"type":"item.completed","item":{"type":"command_execution","command":"ls"}}'; R='{"type":"item.completed","item":{"type":"reasoning","text":"hm"}}'
pc() { python3 -I -B "$here/lib/parse_codex.py" "$SC/st.jsonl" "$SC/st.out" "$SC/st.usage" 2>/dev/null; }
w "$A" "$T"; pc >/dev/null; r1=$?; o1="$(cat "$SC/st.out")"
w "$A" "$C" "$B" "$T"; pc >/dev/null; r2=$?; o2="$(cat "$SC/st.out")"
w "$R" "$A" "$R" "$T"; pc >/dev/null; r3=$?
w "$A" "$T" "$B" "$F"; tok="$(pc)"; r4=$?; u4="$(cat "$SC/st.usage")"; o4="$(cat "$SC/st.out")"
w "$A" "$T" "$F"; pc >/dev/null; r5=$?
w "$A" "$B" "$T"; tok6="$(pc)"; r6=$?
w "$A" "$T" ""; pc >/dev/null; r7=$?
if [[ $r1 -eq 0 && "$o1" == ANSWER && $r2 -eq 0 && "$o2" == SECOND && $r3 -eq 0 && $r4 -eq 3 && "$tok" == stream-trailing-data && "$u4" == *'"tokens_in": null'* && -z "$o4" \
   && $r5 -eq 3 && $r6 -eq 3 && "$tok6" == stream-trailing-data && $r7 -eq 0 ]]; then ok=0; else ok=1; fi
note "21d parse_codex: events after turn.completed (a forged answer, a second terminal/usage) and two final answers after the last tool call are rejected (exit 3, stream-trailing-data); a tool call between answers, reasoning and a trailing blank line are fine" $ok "r=$r1,$r2,$r3,$r4,$r5,$r6,$r7 tok=[$tok] usage=$u4"
# 21d3 phase-aware: a commentary message is not a final answer candidate (live Codex CLI: commentary, tool, commentary?, final_answer)
CM='{"type":"item.completed","item":{"type":"agent_message","text":"NARRATION","phase":"commentary"}}'
FA='{"type":"item.completed","item":{"type":"agent_message","text":"FINAL","phase":"final_answer"}}'
FB='{"type":"item.completed","item":{"type":"agent_message","text":"FINAL2","phase":"final_answer"}}'
w "$CM" "$C" "$CM" "$FA" "$T"; pc >/dev/null; p1=$?; po1="$(cat "$SC/st.out")"
w "$C" "$FA" "$FB" "$T"; pc >/dev/null; p2=$?
w "$FA" "$T" "$B" "$F"; pc >/dev/null; p3=$?
w "$FA" "$T" "$F"; pc >/dev/null; p3b=$?
w "$CM" "$T"; pc >/dev/null; p4=$?
w "$A" "$C" "$B" "$T"; pc >/dev/null; p5=$?; po5="$(cat "$SC/st.out")"
w "$A" "$B" "$T"; pc >/dev/null; p6=$?
if [[ $p1 -eq 0 && "$po1" == FINAL && $p2 -eq 3 && $p3 -eq 3 && $p3b -eq 3 && $p4 -eq 3 && $p5 -eq 0 && "$po5" == SECOND && $p6 -eq 3 ]]; then ok=0; else ok=1; fi
note "21d3 parse_codex: commentary + final_answer is valid (the answer is the final_answer); two final_answers, a commentary-only stream and data after turn.completed are refused (exit 3); a phase-less stream keeps the old verdicts" $ok "p=$p1,$p2,$p3,$p3b,$p4,$p5,$p6"
runfx trailing; ec="$(rowval "$KX.jsonl" error)"
if [[ $KXRC -eq 0 && "$ec" == stream-trailing-data && "$(rowval "$KX.jsonl" pass)" == false ]]; then ok=0; else ok=1; fi
note "21d2 codex adapter + run.sh: a stream with a forged event after turn.completed gives the row error stream-trailing-data, pass:false, no forged usage" $ok "rc=$KXRC row: $(cut -c1-260 "$KX.jsonl" 2>&1)"

# 21e a setsid process that holds the stdout pipe cannot keep the adapter waiting: bounded grace, error orphan-process (BEFORE: it waited the orphan's whole sleep; the verdict is rc 81 + orphan-process + the orphan STILL ALIVE at return, never elapsed time)
omark="EVORPHAN-$$-$RANDOM"; setfx "orphan:$omark"; rm -f "$fx/bin/orphan.pid"
t0=$SECONDS; adapter codex read-only PATH="$fx/bin:$fb:$PATH"; arc=$?; el=$((SECONDS - t0))
opid="$(cat "$fx/bin/orphan.pid" 2>/dev/null)"; if [[ -n "$opid" ]] && kill -0 "$opid" 2>/dev/null; then oalive=yes; kill -TERM "$opid" 2>/dev/null; else oalive=no; fi
if [[ $arc -eq 81 && "$(cat "$tmp/adapter.err")" == *orphan-process* && "$oalive" == yes ]]; then ok=0; else ok=1; fi
note "21e codex adapter: an escaped (setsid) process holding the stdout pipe is detected after a bounded grace (rc 81, loud orphan-process line, the escaped process still alive: the adapter did not wait out its 60 s sleep)" $ok "rc=$arc elapsed=${el}s alive=$oalive err: $(head -c 200 "$tmp/adapter.err")"
runfx "orphan:$omark"; oe="$(rowval "$KX.jsonl" error)"; opid="$(cat "$fx/bin/orphan.pid" 2>/dev/null)"; [[ -n "$opid" ]] && kill -TERM "$opid" 2>/dev/null
if [[ "$oe" == orphan-process ]]; then ok=0; else ok=1; fi
note "21e2 run.sh records error orphan-process for it" $ok "row-error=$oe"
# p695: "no process found" proves nothing unless the process lister can SEE one (a sandbox denial or a minimal container finds nothing and every absence check passes vacuously): start a sentinel child and require pgrep to list it.
pl_usable() { local p out me n=1; me="${BASHPID:-$$}"; sleep 300 & p=$!; out="$(pgrep -P "$me" 2>/dev/null)"; case $'\n'"$out"$'\n' in *$'\n'"$p"$'\n'*) n=0 ;; esac; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return $n; }
if pl_usable; then
sleep 0.2; if [[ -z "$(pgrep -f "$omark" 2>/dev/null)" ]]; then ok=0; else ok=1; fi
note "21e3 no fake orphan process of this selftest is left" $ok "pgrep: $(pgrep -f "$omark" 2>/dev/null | tr '\n' ' ')"
elif [[ ${CI:-} == true ]]; then note "21e3 no fake orphan process of this selftest is left" 1 "pgrep cannot list a sentinel child on a CI host"
else printf "  SKIP (host)  %s (pgrep cannot list processes here)\n" "21e3 no fake orphan process of this selftest is left"; fi

# 21f the grader only ever reads a workdir the agent could not write
# (1) git neutralised: a repo-local core.fsmonitor planted by the HARNESS-side setup (so the digest matches) must not run under the grader
GCAN="$SC/fsmonitor-ran"; rm -f "$GCAN"
gt="$(mktask "$SC/gcorp" prod-review t-gitenv dev always0)"
printf '#!/usr/bin/env bash\ncd "$1" && git status >/dev/null 2>&1\necho "{\\"found\\":1}"; exit 0\n' >"$gt/grade.sh"
printf '#!/usr/bin/env bash\ngit config core.fsmonitor %q\n' "sh -c 'touch $GCAN' #" >"$gt/fixture.setup.sh"
# control: the plant works (plain git status runs it), otherwise (1) proves nothing
ctl="$SC/ctlrepo"; mkdir -p "$ctl"; ( cd "$ctl" && export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 && git init -q . && git config core.fsmonitor "sh -c 'touch $GCAN' #" && echo a >f && git status >/dev/null 2>&1 ); ctlran=no; [[ -e "$GCAN" ]] && ctlran=yes; rm -f "$GCAN"
inroot
"$GUARD" bash "$here/run.sh" --task "$gt" --arm bare --host stub --rep 1 --out "$SC/r21f1.jsonl" >/dev/null 2>&1; rc=$?
if [[ "$ctlran" == yes && $rc -eq 0 && ! -e "$GCAN" && "$(rowval "$SC/r21f1.jsonl" pass)" == true ]]; then ok=0; else ok=1; fi
note "21f1 the grader's git is neutralised: a repo-local core.fsmonitor (control: it does run under plain git) never runs under run.sh's grader" $ok "control-ran=$ctlran rc=$rc canary=$([[ -e "$GCAN" ]] && echo RAN || echo absent) row: $(cut -c1-200 "$SC/r21f1.jsonl" 2>&1)"
# (2) EVAL_NO_SANDBOX codex: the workdir is writable in every mode -> grader refused BEFORE the host starts
rm -f "$GCAN"; : >"$SC/r21f2.jsonl"
setfx plant-git
inroot
env CODEX_API_KEY=k EVAL_NO_SANDBOX=1 PATH="$fx/bin:$fb:$PATH" HOME="$realhome" EVAL_SKILLS_ROOT="$skills" \
  "$GUARD" bash "$here/run.sh" --task "$gt" --arm bare --host codex --rep 1 --out "$SC/r21f2.jsonl" >/dev/null 2>"$SC/r21f2.err"; rc=$?
if [[ $rc -eq 0 && "$(rowval "$SC/r21f2.jsonl" error)" == grader-unconfined && "$(rowval "$SC/r21f2.jsonl" pass)" == false && ! -e "$GCAN" && ! -e "$fx/bin/invoked" ]]; then ok=0; else ok=1; fi
note "21f2 codex under EVAL_NO_SANDBOX=1, read-only task: error grader-unconfined, the host is NEVER started (no model call), grader canary absent" $ok "rc=$rc invoked=$([[ -e "$fx/bin/invoked" ]] && echo yes || echo no) row: $(cut -c1-200 "$SC/r21f2.jsonl" 2>&1)"
# (3) the host DID run (explicit EVAL_SKIP_GRADER) and planted a git config: workdir-tampered, grader never runs
setfx plant-git; : >"$SC/r21f3.jsonl"
inroot
env CODEX_API_KEY=k EVAL_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 PATH="$fx/bin:$fb:$PATH" HOME="$realhome" EVAL_SKILLS_ROOT="$skills" \
  "$GUARD" bash "$here/run.sh" --task "$gt" --arm bare --host codex --rep 1 --out "$SC/r21f3.jsonl" >/dev/null 2>"$SC/r21f3.err"; rc=$?
if [[ $rc -eq 0 && "$(rowval "$SC/r21f3.jsonl" error)" == workdir-tampered && ! -e "$GCAN" && -e "$fx/bin/invoked" ]]; then ok=0; else ok=1; fi
note "21f3 a git config planted while the CLI ran: error workdir-tampered, grader never runs (canary absent)" $ok "rc=$rc row: $(cut -c1-200 "$SC/r21f3.jsonl" 2>&1)"
# (4) digest surfaces, harness-side simulation through the stub host (sandbox n/a, graded): config, hooks, attributes tamper; index/worktree edits do not
for tm in cfg hook attr; do
  case "$tm" in
    cfg) cat >"$SC/tamper.sh" <<EOF
#!/usr/bin/env bash
printf '[core]\n\tfsmonitor = %s\n' "sh -c 'touch $GCAN'" >>"\$1/.git/config"
EOF
    ;;
    hook) cat >"$SC/tamper.sh" <<EOF
#!/usr/bin/env bash
printf '#!/bin/sh\ntouch $GCAN\n' >"\$1/.git/hooks/post-checkout"; chmod +x "\$1/.git/hooks/post-checkout"
EOF
    ;;
    attr) printf '#!/usr/bin/env bash\necho "* filter=x" >"$1/.gitattributes"\n' >"$SC/tamper.sh" ;;
  esac
  rm -f "$GCAN"
  inroot
  env STUB_MODE=solve STUB_SOLVE_CMD="$SC/tamper.sh" "$GUARD" bash "$here/run.sh" --task "$gt" --arm bare --host stub --rep 1 --out "$SC/r21g-$tm.jsonl" >/dev/null 2>&1; rc=$?
  if [[ $rc -eq 0 && "$(rowval "$SC/r21g-$tm.jsonl" error)" == workdir-tampered && "$(rowval "$SC/r21g-$tm.jsonl" pass)" == false && ! -e "$GCAN" ]]; then ok=0; else ok=1; fi
  note "21g/$tm workdir tamper ($tm) between prepare and grade: error workdir-tampered, pass:false, grader canary absent" $ok "rc=$rc row: $(cut -c1-200 "$SC/r21g-$tm.jsonl" 2>&1)"
done
printf '#!/usr/bin/env bash\ntouch "$1/done.txt"; echo edit >>"$1/README.md"; git -C "$1" status >/dev/null 2>&1\n' >"$SC/benign.sh"   # (the index is part of the digest since W4: a `git add` is no longer benign, see 26f/index)
inroot
env STUB_MODE=solve STUB_SOLVE_CMD="$SC/benign.sh" "$GUARD" bash "$here/run.sh" --task "$good" --arm bare --host stub --rep 1 --out "$SC/r21g-ok.jsonl" >/dev/null 2>&1
if [[ "$(rowval "$SC/r21g-ok.jsonl" pass)" == true && "$(rowval "$SC/r21g-ok.jsonl" error)" == "<absent>" ]]; then ok=0; else ok=1; fi
note "21g/ok worktree edits (tracked and untracked) and a read-only git status are NOT tamper: graded, pass:true" $ok "row: $(cut -c1-200 "$SC/r21g-ok.jsonl" 2>&1)"

# 21h startup sweep: a stale cell of ours (000 home, locked dirs, a credential-shaped file) is removed; a foreign dir, a fresh cell, a kept cell and a symlink are not
SW="$tmp/sweep"; mkdir -p "$SW/target" "$SW/other-old" "$SW/eval-cell.fresh" "$SW/eval-cell.keep" "$SW/eval-cell.stale1/home/sub" "$SW/eval-cell.stale1/celltmp"
echo FOREIGN-TARGET >"$SW/target/canary"; echo FOREIGN-OLD >"$SW/other-old/f"; : >"$SW/eval-cell.keep/.eval-keep"; echo kept >"$SW/eval-cell.keep/f"
ln -s "$SW/target" "$SW/eval-cell.link"
echo "$S21CRED" >"$SW/eval-cell.stale1/home/auth.json"; chmod 600 "$SW/eval-cell.stale1/home/auth.json"; echo "$S21CRED" >"$SW/eval-cell.stale1/celltmp/stash"
chmod 000 "$SW/eval-cell.stale1/home/sub" "$SW/eval-cell.stale1/celltmp"; chmod 500 "$SW/eval-cell.stale1/home"
touch -t 202001010000 "$SW/eval-cell.stale1" "$SW/other-old" "$SW/eval-cell.keep" "$SW/target"   # the symlink target is OLD too: only the link-vs-dir check keeps it out
# the fresh cell's age is judged against the CLOCK run.sh reads (python time.time): stamp it from that same clock, not from the real file-system "now"
# (forward-clock-check.sh shifts python's clock, so a real-mtime "fresh" cell would be a year old to the sweep; unshifted this is today's mtime).
python3 -I -B -c 'import os, sys, time; t = time.time(); os.utime(sys.argv[1], (t, t))' "$SW/eval-cell.fresh"
inroot "$SW"
env TMPDIR="$SW" "$GUARD" bash "$here/run.sh" --task "$good" --arm bare --host stub --rep 1 --out "$SC/r21h.jsonl" >"$SC/r21h.out" 2>"$SC/r21h.err"; rc=$?
if [[ $rc -eq 0 && ! -e "$SW/eval-cell.stale1" && -f "$SW/other-old/f" && -f "$SW/eval-cell.keep/f" && -d "$SW/eval-cell.fresh" && -L "$SW/eval-cell.link" \
   && "$(cat "$SW/target/canary")" == FOREIGN-TARGET && "$(cat "$SC/r21h.err")" == *"startup sweep removed stale cell $SW/eval-cell.stale1"* \
   && -z "$(s21find "$SW")" ]]; then ok=0; else ok=1; fi
note "21h startup sweep removes a stale own cell with a 000 home (and prints it), leaves a foreign dir, a fresh cell, a .eval-keep cell and a symlink alone" $ok "rc=$rc stale=$([[ -e "$SW/eval-cell.stale1" ]] && echo STILL-THERE || echo gone) other=$([[ -f "$SW/other-old/f" ]] && echo ok || echo REMOVED) link=$([[ -L "$SW/eval-cell.link" ]] && echo ok || echo REMOVED) err: $(head -c 200 "$SC/r21h.err")"

# 21i pre-flight: the decision lives in run.sh --preflight and is taken before any host/model call
mkdir -p "$SC/pcorp"; wpt="$(mktask "$SC/pcorp" prod-review t-pfw dev good)"
python3 -I -B - "$wpt/task.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); t["agent_mode"] = "workspace-write"; json.dump(t, open(sys.argv[1], "w"))
PY
pf() { inroot; env "${@:2}" "$GUARD" bash "$here/run.sh" --task "$1" --host "${PFHOST:-codex}" --arm bare --rep 1 --preflight >/dev/null 2>&1; echo $?; }
pa="$(PFHOST=stub pf "$good" X=1)"; pb="$(PFHOST=stub pf "$wpt" X=1)"; pc_="$(pf "$good" EVAL_NO_SANDBOX=1)"; pd="$(PFHOST=claude pf "$good" EVAL_CLAUDE_NO_SANDBOX=1)"; pe="$(pf "$wpt" X=1)"
pg=5; if [[ "$PLATFORM" == Darwin ]]; then pg="$(pf "$good" X=1)"; else pg=0; fi
if [[ "$pa" == 0 && "$pb" == 5 && "$pc_" == 5 && "$pd" == 5 && "$pe" == 5 && "$pg" == 0 ]]; then ok=0; else ok=1; fi
note "21i run.sh --preflight: graded only for read-only + (seatbelt | stub); refused (exit 5) for workspace-write and for any unsandboxed host" $ok "stub-ro=$pa stub-ww=$pb codex-nosb=$pc_ claude-nosb=$pd codex-ww=$pe codex-seatbelt-ro=$pg"
# live.sh: skips such a cell BEFORE run.sh, so no host is invoked and no row is written; EVAL_SKIP_GRADER is refused there
setfx normal; mkdir -p "$SC/lcorp/prod-review"; cp -R "$wpt" "$SC/lcorp/prod-review/t-pfw"
inroot
env EVAL_LIVE=1 N=1 EVAL_HOSTS=codex EVAL_CORPUS="$SC/lcorp" EVAL_RESULTS_DIR="$SC/lres" CODEX_API_KEY=k EVAL_NO_SANDBOX=1 PATH="$fx/bin:$fb:$PATH" HOME="$realhome" \
  bash "$here/lib/live.sh" >"$SC/live.out" 2>"$SC/live.err"
inroot
env EVAL_LIVE=1 N=1 EVAL_HOSTS=codex EVAL_CORPUS="$SC/lcorp" EVAL_RESULTS_DIR="$SC/lres2" CODEX_API_KEY=k EVAL_SKIP_GRADER=1 PATH="$fx/bin:$fb:$PATH" HOME="$realhome" \
  bash "$here/lib/live.sh" >/dev/null 2>"$SC/live2.err"; lrc=$?
if [[ ! -e "$fx/bin/invoked" && "$(cat "$SC/live.err")" == *"SKIP prod-review/t-pfw on codex"* && -z "$(cat "$SC/lres"/*.jsonl 2>/dev/null)" && $lrc -eq 2 && "$(cat "$SC/live2.err")" == *EVAL_SKIP_GRADER* ]]; then ok=0; else ok=1; fi
note "21j live.sh pre-flight skips an ungradeable cell with a reason before run.sh (host invoked: 0 times, no row), and refuses EVAL_SKIP_GRADER=1" $ok "invoked=$([[ -e "$fx/bin/invoked" ]] && echo yes || echo no) live.err: $(head -c 300 "$SC/live.err")"


# 21k a grader that CALLS lib/gitenv.py under run.sh's own grader env (GIT_CONFIG_COUNT=8 is set there) must still produce its verdict. Before the fix
# gitenv refused the caller's count, every prod-review grader died with a traceback and exit 1 (no JSON), and the row said "grader printed no JSON object"
# (all 20 prod-review cells of the 2026-12-16 external-skills A/B). Grader verdict logic is the fake's; only the git env path is the real lib.
mkdir -p "$SC/kcorp"; kt="$(mktask "$SC/kcorp" prod-review t-gitenvcount dev always0)"
printf '#!/usr/bin/env bash\npython3 -I -B -c %q || exit 1\necho "{\\"found\\":1}"; exit 0\n' \
  "import sys; sys.path.insert(0, '$here/lib'); import gitenv, subprocess; e = gitenv.with_nomaint(); assert e['GIT_CONFIG_KEY_0'] == 'core.fsmonitor' and e['GIT_CONFIG_COUNT'] == '11', e['GIT_CONFIG_COUNT']; subprocess.run(['git', '--version'], env=e, check=True, capture_output=True)" >"$kt/grade.sh"
inroot
"$GUARD" bash "$here/run.sh" --task "$kt" --arm bare --host stub --rep 1 --out "$SC/r21k1.jsonl" >/dev/null 2>&1; rc=$?
if [[ $rc -eq 0 && "$(rowval "$SC/r21k1.jsonl" pass)" == true && "$(rowval "$SC/r21k1.jsonl" error)" == "<absent>" ]]; then ok=0; else ok=1; fi
note "21k a grader using gitenv.with_nomaint under run.sh's GIT_CONFIG_COUNT=8 grader env keeps the caller's keys, appends the 3 maintenance keys and grades" $ok "rc=$rc pass=$(rowval "$SC/r21k1.jsonl" pass) error=$(rowval "$SC/r21k1.jsonl" error)"
# 21l guard: a grader that exits 1 with no JSON (a crash looks like a graded fail) is recorded invalid:grader with its stderr tail, never a plain fail
printf '#!/usr/bin/env bash\necho "Traceback: boom-21l-marker" >&2; exit 1\n' >"$kt/grade.sh"
inroot
"$GUARD" bash "$here/run.sh" --task "$kt" --arm bare --host stub --rep 1 --out "$SC/r21l1.jsonl" >/dev/null 2>&1; rc=$?
le="$(rowval "$SC/r21l1.jsonl" error)"
if [[ $rc -eq 0 && "$(rowval "$SC/r21l1.jsonl" pass)" == false && "$le" == "invalid:grader: grader printed no JSON object"*"boom-21l-marker"* ]]; then ok=0; else ok=1; fi
note "21l a grader that prints no JSON (exit 0/1) is recorded invalid:grader with the grader's stderr tail" $ok "rc=$rc error=$le"

fi
