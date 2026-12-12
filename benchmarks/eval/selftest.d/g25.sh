#!/usr/bin/env bash
: "${frec?}" "${good?}" "${here?}" "${skills?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g25.sh -- group g25 of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
if own g25; then
# ---- 25: a result row never reports usage or a pass the stream did not establish (lib/parse_codex.py, lib/parse_claude.py, run.sh) --------
# provenance: candidate (TTL 2027-06-01), pinning: false -- the contract is the parsers' docstrings; the streams below are written here, not
# captured from a real CLI. Parser cases drive the parsers on fixture files; the run.sh cases use a FAKE codex (our dir first on PATH).
S25="$tmp/s25"; mkdir -p "$S25/bin" "$S25/home" "$S25/realcodex"
CX_A='{"type":"item.completed","item":{"type":"agent_message","text":"ANSWER"}}'
CX_T='{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'
cx_w() { printf '%s\n' "$@" >"$S25/in.jsonl"; }
cx_run() { POUT="$(python3 -I -B "$here/lib/parse_codex.py" "$S25/in.jsonl" "$S25/o.txt" "$S25/u.json" 2>/dev/null)"; PRC=$?; }
cl_run() { POUT="$(python3 -I -B "$here/lib/parse_claude.py" "$S25/in.json" "$S25/o.txt" "$S25/u.json" 2>/dev/null)"; PRC=$?; }
uj() { python3 -I -B -c 'import json,sys;print(json.dumps(json.load(open(sys.argv[1])).get(sys.argv[2],"<absent>")))' "$S25/u.json" "$1"; }
ans() { cat "$S25/o.txt"; }
nullu() { [[ "$(uj tokens_in)" == null && "$(uj tokens_out)" == null && "$(uj cost_usd)" == null ]]; }
# 25a a complete valid stream: the answer and the usage
cx_w "$CX_A" "$CX_T"; cx_run
if [[ $PRC -eq 0 && "$(ans)" == ANSWER && "$(uj tokens_in)" == 5 && "$(uj tokens_out)" == 1 && "$(uj cost_usd)" == null && "$(uj usage_error)" == '"<absent>"' ]]; then ok=0; else ok=1; fi
note "25a codex complete valid stream: answer + usage, exit 0, no error key" $ok "rc=$PRC out=$(ans) usage=$(cat "$S25/u.json")"
# 25b no terminal event (what a CLI that exits 0 mid-turn leaves): stream-incomplete, usage NULL (F1: it was 0), no answer; also an empty stream
cx_w "$CX_A"; cx_run; r1=$PRC; p1="$POUT"; n1=0; nullu || n1=1; a1="$(ans)"
: >"$S25/in.jsonl"; cx_run; r2=$PRC; p2="$POUT"
if [[ $r1 -eq 4 && "$p1" == stream-incomplete && $n1 -eq 0 && -z "$a1" && $r2 -eq 4 && "$p2" == stream-incomplete ]] && nullu; then ok=0; else ok=1; fi
note "25b codex no terminal event / empty stream: stream-incomplete (exit 4), tokens null not 0, no answer" $ok "r=$r1,$r2 p=$p1,$p2 usage=$(cat "$S25/u.json")"
# 25c turn.failed and an error event: host-error (exit 6), the message kept, usage null, no answer
cx_w "$CX_A" '{"type":"turn.failed","error":{"message":"quota   exceeded"}}'; cx_run; r1=$PRC; p1="$POUT"; e1="$(uj error)"; n1=0; nullu || n1=1
cx_w '{"type":"error","message":"stream broke"}' "$CX_A" "$CX_T"; cx_run; r2=$PRC; e2="$(uj error)"; a2="$(ans)"
if [[ $r1 -eq 6 && "$p1" == host-error && "$e1" == *"turn.failed: quota exceeded"* && $n1 -eq 0 && $r2 -eq 6 && "$e2" == *"stream broke"* && -z "$a2" ]]; then ok=0; else ok=1; fi
note "25c codex turn.failed / mid-stream error event: host-error (exit 6) with the message, usage null, no answer even when a turn.completed follows" $ok "r=$r1,$r2 e1=$e1 e2=$e2"
# 25d BOM: at the start of the stream it is stripped; before the terminal line only, that line is invalid JSON
printf '\xef\xbb\xbf%s\n%s\n' "$CX_A" "$CX_T" >"$S25/in.jsonl"; cx_run; r1=$PRC; a1="$(ans)"; t1="$(uj tokens_in)"
printf '%s\n\xef\xbb\xbf%s\n' "$CX_A" "$CX_T" >"$S25/in.jsonl"; cx_run; r2=$PRC; p2="$POUT"; n2=0; nullu || n2=1
if [[ $r1 -eq 0 && "$a1" == ANSWER && "$t1" == 5 && $r2 -eq 5 && "$p2" == stream-invalid && $n2 -eq 0 ]]; then ok=0; else ok=1; fi
note "25d codex BOM at the start of the stream is stripped and parsed; a BOM before the terminal line only is stream-invalid (exit 5), usage null" $ok "r=$r1,$r2 ans=$a1 tok=$t1 p2=$p2"
# 25e invalid JSON line, a non-object line, invalid UTF-8: stream-invalid (they used to be skipped silently)
cx_w "$CX_A" '{not json' "$CX_T"; cx_run; r1=$PRC; p1="$POUT"
cx_w "$CX_A" '5' "$CX_T"; cx_run; r2=$PRC
printf '%s\n{"type":"x","v":"\xff\xfe"}\n%s\n' "$CX_A" "$CX_T" >"$S25/in.jsonl"; cx_run; r3=$PRC
if [[ $r1 -eq 5 && "$p1" == stream-invalid && $r2 -eq 5 && $r3 -eq 5 ]] && nullu; then ok=0; else ok=1; fi
note "25e codex invalid JSON line / non-object line / invalid UTF-8 -> stream-invalid (exit 5), usage null" $ok "r=$r1,$r2,$r3"
# 25f usage missing: valid stream, answer STILL delivered, usage null, usage_error set, exit 0 (graded, excluded from cost)
cx_w "$CX_A" '{"type":"turn.completed"}'; cx_run; r1=$PRC; a1="$(ans)"; ue1="$(uj usage_error)"; n1=0; nullu || n1=1
cx_w "$CX_A" '{"type":"turn.completed","usage":{"input_tokens":5}}'; cx_run; r2=$PRC; a2="$(ans)"; ue2="$(uj usage_error)"
if [[ $r1 -eq 0 && "$a1" == ANSWER && "$ue1" == *missing* && $n1 -eq 0 && $r2 -eq 0 && "$a2" == ANSWER && "$ue2" == *output_tokens* ]] && nullu; then ok=0; else ok=1; fi
note "25f codex usage (or a required usage field) missing: usage-invalid, answer delivered, tokens null, usage_error set, exit 0" $ok "r=$r1,$r2 ue=$ue1,$ue2"
# 25g every required usage field x every invalid value: usage-invalid, answer delivered, all null; the valid boundary 2**53 is accepted
bad=""; cnt=0
for f in input_tokens output_tokens; do
  for v in -1 5.0 '"5"' true false null 1e400 Infinity NaN 1152921504606846976 9007199254740993; do
    if [[ $f == input_tokens ]]; then u="{\"input_tokens\":$v,\"output_tokens\":1}"; else u="{\"input_tokens\":5,\"output_tokens\":$v}"; fi
    cx_w "$CX_A" "{\"type\":\"turn.completed\",\"usage\":$u}"; cx_run; cnt=$((cnt + 1))
    if [[ $PRC -ne 0 || "$(ans)" != ANSWER || "$(uj usage_error)" != *"$f"* ]] || ! nullu; then bad="$bad $f=$v(rc$PRC)"; fi
  done
done
cx_w "$CX_A" '{"type":"turn.completed","usage":{"input_tokens":9007199254740992,"output_tokens":0}}'; cx_run
if [[ -z "$bad" && $PRC -eq 0 && "$(uj tokens_in)" == 9007199254740992 && "$(uj tokens_out)" == 0 ]]; then ok=0; else ok=1; fi
note "25g codex usage values: negative, 5.0, \"5\", true/false, null, 1e400, Infinity, NaN, 2**60, 2**53+1 -> usage-invalid for each required field ($cnt runs); 2**53 and 0 accepted" $ok "bad=[$bad]"
# 25h optional usage fields: absent is fine; present and invalid is usage-invalid
cx_w "$CX_A" '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1,"cached_input_tokens":-1}}'; cx_run; r1=$PRC; ue1="$(uj usage_error)"
cx_w "$CX_A" '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1,"cached_input_tokens":4,"reasoning_output_tokens":0}}'; cx_run
if [[ $r1 -eq 0 && "$ue1" == *cached_input_tokens* && $PRC -eq 0 && "$(uj tokens_in)" == 5 ]]; then ok=0; else ok=1; fi
note "25h codex optional usage fields: invalid when present (usage-invalid), not required when absent" $ok "ue=$ue1"
# 25i duplicate keys (the usage object, the terminal event): stream-invalid, nothing taken
cx_w "$CX_A" '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1,"input_tokens":1}}'; cx_run; r1=$PRC; p1="$POUT"
cx_w "$CX_A" '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1},"usage":{"input_tokens":1,"output_tokens":1}}'; cx_run; r2=$PRC
if [[ $r1 -eq 5 && "$p1" == stream-invalid && $r2 -eq 5 && -z "$(ans)" ]] && nullu; then ok=0; else ok=1; fi
note "25i codex duplicate key in the usage object or the terminal event -> stream-invalid (exit 5)" $ok "r=$r1,$r2"
# 25j existing classes keep their exit code: a second terminal event, data after the terminal event -> 3, usage null (not 0)
cx_w "$CX_A" "$CX_T" "$CX_T"; cx_run; r1=$PRC; p1="$POUT"; n1=0; nullu || n1=1
cx_w "$CX_A" "$CX_T" '{"type":"item.completed","item":{"type":"agent_message","text":"FORGED"}}'; cx_run; r2=$PRC
if [[ $r1 -eq 3 && "$p1" == stream-trailing-data && $n1 -eq 0 && $r2 -eq 3 && -z "$(ans)" ]]; then ok=0; else ok=1; fi
note "25j codex two terminal events / data after the terminal event: stream-trailing-data (exit 3), usage null" $ok "r=$r1,$r2"
# 25k a 20 MB line: bounded time and memory (the driver kills it at 20 s and reports peak RSS of the child)
python3 -I -B -c 'import json,sys
big={"type":"item.completed","item":{"type":"command_execution","command":"A"*(20*1024*1024)}}
with open(sys.argv[1],"w") as f:
    f.write(json.dumps(big)+"\n"+sys.argv[2]+"\n"+sys.argv[3]+"\n")' "$S25/in.jsonl" "$CX_A" "$CX_T"
big="$(python3 -I -B -c 'import resource,subprocess,sys,time
t=time.time()
try:
    r=subprocess.run([sys.executable,"-I","-B",sys.argv[1],sys.argv[2],sys.argv[3],sys.argv[4]],timeout=20,capture_output=True)
    rc=r.returncode
except subprocess.TimeoutExpired:
    rc="timeout"
rss=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
rss=rss/(1024*1024) if sys.platform=="darwin" else rss/1024
print(rc, "%.1f" % (time.time()-t), int(rss))' "$here/lib/parse_codex.py" "$S25/in.jsonl" "$S25/o.txt" "$S25/u.json")"
read -r brc bsec bmb <<<"$big"
if [[ "$brc" == 0 && "$(ans)" == ANSWER && "${bmb:-9999}" -lt 400 ]]; then ok=0; else ok=1; fi
note "25k codex a 20 MB event line is parsed in bounded time and memory (rc $brc, ${bsec:-?}s, peak ${bmb:-?} MB < 400)" $ok "big=[$big]"
rm -f "$S25/in.jsonl"

# Claude: ONE JSON object
CL_OK='{"result":"OK","is_error":false,"total_cost_usd":0.5,"usage":{"input_tokens":3,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":7}}'
cl_w() { printf '%s' "$1" >"$S25/in.json"; }
cl_w "$CL_OK"; cl_run
if [[ $PRC -eq 0 && "$(ans)" == OK && "$(uj tokens_in)" == 1103 && "$(uj tokens_out)" == 7 && "$(uj cost_usd)" == 0.5 ]]; then ok=0; else ok=1; fi
note "25l claude one valid document: answer, tokens, cost" $ok "rc=$PRC usage=$(cat "$S25/u.json")"
# 25m an array (even of one result), two concatenated documents, trailing garbage, empty: error classes, usage null, no answer
cl_w "[$CL_OK,$CL_OK]"; cl_run; r1=$PRC; p1="$POUT"; n1=0; nullu || n1=1
cl_w "[{\"type\":\"result\"},$CL_OK]"; cl_run; r1b=$PRC
cl_w "$CL_OK$CL_OK"; cl_run; r2=$PRC
cl_w "$CL_OK
$CL_OK"; cl_run; r2b=$PRC
cl_w "$CL_OK garbage"; cl_run; r3=$PRC; a3="$(ans)"
cl_w '   '; cl_run; r4=$PRC; p4="$POUT"
if [[ $r1 -eq 5 && "$p1" == stream-invalid && $n1 -eq 0 && $r1b -eq 5 && $r2 -eq 5 && $r2b -eq 5 && $r3 -eq 5 && -z "$a3" && $r4 -eq 4 && "$p4" == stream-incomplete ]] && nullu; then ok=0; else ok=1; fi
note "25m claude an array / two documents / trailing garbage -> stream-invalid (exit 5); empty output -> stream-incomplete (exit 4); usage null" $ok "r=$r1,$r1b,$r2,$r2b,$r3,$r4"
# 25n cost_usd: negative, string, bool, NaN, Infinity, 1e400 -> usage-invalid: answer delivered, ALL usage null, usage_error set, exit 0; absent/null -> cost null, tokens kept
bad=""
for v in -0.1 '"0.1"' true NaN Infinity -Infinity 1e400; do
  cl_w "{\"result\":\"OK\",\"is_error\":false,\"total_cost_usd\":$v,\"usage\":{\"input_tokens\":3,\"output_tokens\":7}}"; cl_run
  if [[ $PRC -ne 0 || "$(ans)" != OK || "$(uj usage_error)" != *total_cost_usd* ]] || ! nullu; then bad="$bad $v(rc$PRC)"; fi
done
cl_w '{"result":"OK","is_error":false,"usage":{"input_tokens":3,"output_tokens":7}}'; cl_run; c1="$(uj cost_usd) $(uj tokens_in)"
cl_w '{"result":"OK","is_error":false,"total_cost_usd":null,"usage":{"input_tokens":3,"output_tokens":7}}'; cl_run; c2="$(uj cost_usd) $(uj tokens_in)"
if [[ -z "$bad" && "$c1" == "null 3" && "$c2" == "null 3" ]]; then ok=0; else ok=1; fi
note "25n claude total_cost_usd negative / string / true / NaN / Infinity / 1e400 -> usage-invalid (answer delivered, all usage null); absent or null -> cost null with tokens kept" $ok "bad=[$bad] c=[$c1],[$c2]"
# 25o claude usage fields: missing usage, missing/invalid token fields -> usage-invalid; a bool/float/negative/string/null token
bad=""
for u in '{}' '{"input_tokens":3}' '{"input_tokens":true,"output_tokens":1}' '{"input_tokens":3,"output_tokens":1.0}' '{"input_tokens":-3,"output_tokens":1}' '{"input_tokens":"3","output_tokens":1}' '{"input_tokens":3,"output_tokens":null}' '{"input_tokens":3,"output_tokens":1,"cache_read_input_tokens":-1}' '{"input_tokens":9007199254740993,"output_tokens":1}' 'null'; do
  cl_w "{\"result\":\"OK\",\"is_error\":false,\"usage\":$u}"; cl_run
  if [[ $PRC -ne 0 || "$(ans)" != OK || -z "$(uj usage_error | tr -d '"')" ]] || ! nullu; then bad="$bad $u(rc$PRC)"; fi
done
if [[ -z "$bad" ]]; then ok=0; else ok=1; fi
note "25o claude usage missing / required token field missing or not an integer in [0,2**53] -> usage-invalid, answer delivered, tokens null" $ok "bad=[$bad]"
# 25p is_error / error subtype -> host-error (exit 6) with the message, no answer; a non-boolean is_error -> stream-invalid
cl_w '{"result":"credit  balance too low","is_error":true,"usage":{"input_tokens":3,"output_tokens":7}}'; cl_run; r1=$PRC; p1="$POUT"; e1="$(uj error)"; a1="$(ans)"; n1=0; nullu || n1=1
cl_w '{"result":"x","is_error":false,"subtype":"error_max_turns","usage":{"input_tokens":3,"output_tokens":7}}'; cl_run; r2=$PRC
cl_w '{"result":"x","is_error":"false","usage":{"input_tokens":3,"output_tokens":7}}'; cl_run; r3=$PRC
if [[ $r1 -eq 6 && "$p1" == host-error && "$e1" == *"credit balance too low"* && -z "$a1" && $n1 -eq 0 && $r2 -eq 6 && $r3 -eq 5 ]]; then ok=0; else ok=1; fi
note "25p claude is_error / error subtype -> host-error (exit 6) with the message, no answer, usage null; is_error \"false\" (a string) -> stream-invalid" $ok "r=$r1,$r2,$r3 e1=$e1"
# 25q duplicate keys (top level, usage object) -> stream-invalid
cl_w '{"result":"OK","result":"FORGED","is_error":false,"usage":{"input_tokens":3,"output_tokens":7}}'; cl_run; r1=$PRC
cl_w '{"result":"OK","is_error":false,"usage":{"input_tokens":3,"output_tokens":7,"output_tokens":1}}'; cl_run; r2=$PRC
if [[ $r1 -eq 5 && $r2 -eq 5 && -z "$(ans)" ]] && nullu; then ok=0; else ok=1; fi
note "25q claude duplicate key at the top level or in usage -> stream-invalid (exit 5)" $ok "r=$r1,$r2"
rm -f "$S25/in.json"

# run.sh level: a FAKE codex (stream from $S25/stream, exit code from $S25/rc, stderr line from $S25/errline); no sandbox, grader skipped
# (what the cell leaves is judged: a stream-class error is the row error; a usage-invalid row gets as far as grading, so it says grader-skipped)
cat >"$S25/bin/codex" <<'FAKE'
#!/bin/sh
D="$(cd "$(dirname "$0")/.." && pwd)"
cat >/dev/null
[ -s "$D/errline" ] && cat "$D/errline" >&2
cat "$D/stream"
exit "$(cat "$D/rc")"
FAKE
chmod +x "$S25/bin/codex"
printf '#!/bin/sh\necho "s25 fake claude: not expected to run" >&2; exit 97\n' >"$S25/bin/claude"; chmod +x "$S25/bin/claude"
s25n=0
s25run() { # s25run <rc> [errline] ; the stream is $S25/stream -> row in $S25R.jsonl, run.sh exit in $S25RC
  S25R="$tmp/s25r$((++s25n))"; mkdir -p "$S25R"; printf '%s\n' "$1" >"$S25/rc"; printf '%s' "${2:-}" >"$S25/errline"
  inroot "$S25R"
  PATH="$S25/bin:$PATH" command -v codex claude >"$S25R.which"
  env CODEX_API_KEY=k EVAL_NO_SANDBOX=1 EVAL_SKIP_GRADER=1 PATH="$S25/bin:$PATH" HOME="$S25/home" TMPDIR="$S25R" \
    EVAL_CODEX_REAL_HOME="$S25/realcodex" EVAL_SKILLS_ROOT="$skills" \
    "$GUARD" bash "$here/run.sh" --task "$good" --arm bare --host codex --rep 1 --out "$S25R.jsonl" >"$S25R.out" 2>"$S25R.err"
  S25RC=$?
}
f25() { rowval "$S25R.jsonl" "$1"; }
fake_ok=0; grep -q "^$S25/bin/codex$" <<<"$(PATH="$S25/bin:$PATH" command -v codex)" || fake_ok=1
# 25r F1: the CLI exits 0 WITHOUT a terminal event -> an ERROR row (stream-incomplete), pass false, tokens null (it was 0)
printf '%s\n' "$CX_A" >"$S25/stream"; s25run 0
if [[ $fake_ok -eq 0 && $S25RC -eq 0 && "$(f25 error)" == stream-incomplete && "$(f25 pass)" == false && "$(f25 tokens_in)" == None && "$(f25 tokens_out)" == None && "$(f25 cost_usd)" == None ]]; then ok=0; else ok=1; fi
note "25r run.sh: a CLI that exits 0 with no terminal event -> row error stream-incomplete, pass false, tokens/cost null (not 0)" $ok "rc=$S25RC fake=$fake_ok row: $(cut -c1-300 "$S25R.jsonl" 2>&1)"
# 25s a stream failure is not graded: error is the class, no grader metrics in the row
printf '%s\n' "$CX_A" '{"type":"turn.failed","error":{"message":"quota exceeded"}}' >"$S25/stream"; s25run 0; e1="$(f25 error)"; p1="$(f25 pass)"; t1="$(f25 tokens_in)"
printf '%s\n' "$CX_A" '{bad' "$CX_T" >"$S25/stream"; s25run 0; e2="$(f25 error)"; p2="$(f25 pass)"
printf '%s\n' "$CX_A" "$CX_T" "$CX_T" >"$S25/stream"; s25run 0; e3="$(f25 error)"; t3="$(f25 tokens_in)"
if [[ "$e1" == "host-error: turn.failed: quota exceeded" && "$p1" == false && "$t1" == None && "$e2" == stream-invalid && "$p2" == false && "$e3" == stream-trailing-data && "$t3" == None && "$(f25 metrics)" == "{}" ]]; then ok=0; else ok=1; fi
note "25s run.sh: turn.failed -> host-error with the message, invalid line -> stream-invalid, second terminal -> stream-trailing-data; pass false, tokens null, not graded (no metrics)" $ok "e=[$e1] [$e2] [$e3] t=[$t1] [$t3]"
# 25t usage-invalid: the row is NOT a stream error (it reaches the grading stage: grader-skipped here), carries usage_error, tokens null
printf '%s\n' "$CX_A" '{"type":"turn.completed","usage":{"input_tokens":-5,"output_tokens":1}}' >"$S25/stream"; s25run 0
if [[ $S25RC -eq 0 && "$(f25 error)" == grader-skipped && "$(f25 usage_error)" == *input_tokens* && "$(f25 tokens_in)" == None && "$(f25 tokens_out)" == None && "$(f25 exit)" == 0 ]]; then ok=0; else ok=1; fi
note "25t run.sh: a valid answer with an invalid usage field -> not a stream error (reaches grading), row has usage_error, tokens null, host exit 0" $ok "row: $(cut -c1-300 "$S25R.jsonl" 2>&1)"
# 25u a crashed CLI (exit 1, partial stream, a stderr line): tokens null, pass false, the host exit is the error
printf '%s\n' "$CX_A" >"$S25/stream"; s25run 1 "fatal: crashed"
if [[ "$(f25 tokens_in)" == None && "$(f25 tokens_out)" == None && "$(f25 pass)" == false && "$(f25 error)" == "host exit"* ]]; then ok=0; else ok=1; fi
note "25u run.sh: a crashed CLI (exit 1, partial stream) -> tokens null, pass false, error is the host exit" $ok "row: $(cut -c1-300 "$S25R.jsonl" 2>&1)"
# 25v control: a complete valid stream keeps its usage (and is not a stream error)
printf '%s\n' "$CX_A" "$CX_T" >"$S25/stream"; s25run 0
if [[ "$(f25 tokens_in)" == 5 && "$(f25 tokens_out)" == 1 && "$(f25 error)" == grader-skipped && "$(f25 usage_error)" == "<absent>" ]]; then ok=0; else ok=1; fi
note "25v run.sh control: a complete valid stream -> tokens 5/1, no usage_error" $ok "row: $(cut -c1-300 "$S25R.jsonl" 2>&1)"
# 25w every run above resolved codex AND claude into our scratch (never the real CLIs)
real25=""; for w in "$tmp"/s25r*.which; do [[ "$(sed -n 1p "$w")" == "$S25/bin/codex" && "$(sed -n 2p "$w")" == "$S25/bin/claude" ]] || real25="$real25 $w"; done
if [[ -z "$real25" ]] && ls "$tmp"/s25r*.which >/dev/null 2>&1; then ok=0; else ok=1; fi
note "25w the fake codex and claude resolved first on PATH for every run.sh case above" $ok "not-fake: $real25"

# 25y F17 live finding (stream-invalid / stream-trailing-data on real Codex cells, raw stream not kept): the parser's verdict on the legal-looking
# shapes. ACCEPTED (exit 0): CRLF line ends, blank lines, a 1 MiB single-line answer, escaped unicode. REJECTED, now with the line and the reason
# on stderr: a warning line on stdout (not JSON), and a duplicate key INSIDE a tool event's payload (the suspected live trigger: the parser
# applies its duplicate-key rule to every nested object, not only the terminal event and usage). A genuinely malformed stream stays RED.
big="$(python3 -I -B -c 'print("x"*1048576)')"
printf '%s\r\n\r\n%s\r\n' "$CX_A" "$CX_T" >"$S25/in.jsonl"; cx_run; c1=$PRC
cx_w "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"$big\"}}" "$CX_T"; cx_run; c2=$PRC; c2n="$(ans | wc -c | tr -d ' ')"
cx_w '{"type":"item.completed","item":{"type":"agent_message","text":"café 😀"}}' "$CX_T"; cx_run; c3=$PRC
cx_w 'WARNING: something on stdout' "$CX_A" "$CX_T"; python3 -I -B "$here/lib/parse_codex.py" "$S25/in.jsonl" "$S25/o.txt" "$S25/u.json" >/dev/null 2>"$S25/pe1"; c4=$?
cx_w "$CX_A" '{"type":"item.completed","item":{"type":"command_execution","args":{"a":1,"a":2}}}' "$CX_T"; python3 -I -B "$here/lib/parse_codex.py" "$S25/in.jsonl" "$S25/o.txt" "$S25/u.json" >/dev/null 2>"$S25/pe2"; c5=$?
if [[ $c1 -eq 0 && $c2 -eq 0 && "$c2n" -ge 1048576 && $c3 -eq 0 && $c4 -eq 5 && "$(cat "$S25/pe1")" == *"line 1: not valid JSON"* && $c5 -eq 5 && "$(cat "$S25/pe2")" == *"line 2: duplicate key"* ]]; then ok=0; else ok=1; fi
note "25y codex legal shapes (CRLF, blank lines, 1 MiB answer, unicode escapes) parse; a stdout warning line and a nested duplicate key stay stream-invalid and now name the line and reason" $ok "c=$c1,$c2,$c3,$c4,$c5 n=$c2n pe=$(cat "$S25/pe1" "$S25/pe2" | tr '\n' '|')"
# 25z a stream failure never exits 3 and its raw stream + stderr are kept, scrubbed and bounded, under the cell's dir; a good cell keeps none
zsec="abcdefghijkl"; zsec="${zsec}mnop12345"   # built at run time: a literal would be a (fake) secret in the source
printf '%s\n' "$CX_A" "WARNING MY_API_TOKEN=$zsec leaked" >"$S25/stream"; s25run 0 "codex: some stderr line"
z1="$(f25 exit)"; z1e="$(f25 error)"; zf="$(ls "$S25R"/cells/*.stream.txt 2>/dev/null | head -n 1)"
z1c=""; [[ -n "$zf" ]] && z1c="$(cat "$zf")"
printf '%s\n' "$CX_A" "$CX_T" "$CX_T" >"$S25/stream"; s25run 0; z2="$(f25 exit)"
printf '%s\n' "$CX_A" >"$S25/stream"; s25run 0; z3="$(f25 exit)"
printf '%s\n' "$CX_A" '{"type":"turn.failed","error":{"message":"rate limit"}}' >"$S25/stream"; s25run 0; z4="$(f25 exit)"; z4e="$(f25 error)"
for i in $(seq 1 3000); do printf '{"type":"item.started","item":{"type":"command_execution","n":%d,"pad":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}\n' "$i"; done >"$S25/stream"; printf '{bad\n' >>"$S25/stream"
s25run 0; zbig="$(ls "$S25R"/cells/*.stream.txt 2>/dev/null | head -n 1)"; zsz=0; [[ -n "$zbig" ]] && zsz="$(wc -c <"$zbig" | tr -d ' ')"
printf '%s\n' "$CX_A" "$CX_T" >"$S25/stream"; s25run 0; zgood="$(ls "$S25R"/cells/*.stream.txt 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$z1" == 84 && "$z1e" == stream-invalid && "$z1c" == *"codex host exit 84"* && "$z1c" == *"WARNING"* && "$z1c" == *"some stderr line"* && "$z1c" != *"$zsec"* \
   && "$z2" == 82 && "$z3" == 83 && "$z4" == 85 && "$z4e" == "host-error: turn.failed: rate limit" && $zsz -gt 0 && $zsz -le 65536 && "$zgood" == 0 ]]; then ok=0; else ok=1; fi
note "25z run.sh+codex adapter: stream-invalid 84 / trailing 82 / incomplete 83 / turn.failed 85 (never 3); the failed cell keeps <cell>.stream.txt (raw stream + stderr, secret-shaped value redacted, <= 64 KiB even for a 300 KB stream); a good cell keeps none" $ok "exit=$z1,$z2,$z3,$z4 err=$z1e size=$zsz good=$zgood kept=$(printf '%s' "$z1c" | head -c 300 | tr '\n' '|')"

# 25z2 web search is a forbidden host tool: the codex invocation carries web_search="disabled"; a stream with a web_search item (two "id" keys, synthetic)
# is named host-tool-forbidden (exit 86), not stream-invalid (84); run.sh records the row error. The parser still refuses the duplicate key itself.
rm -f "$frec/codex.jsonl"; adapter codex read-only CODEX_API_KEY=k; wrc0=$?; wargs="$(cat "$frec/codex.argv" 2>/dev/null | tr '\n' ' ')"
printf '%s\n' "$CX_A" '{"type":"item.started","item":{"action":{"type":"search"},"id":"ws_1","query":"q","type":"web_search","id":"ws_2"}}' "$CX_T" >"$frec/codex.jsonl"
adapter codex read-only CODEX_API_KEY=k; wrc1=$?
python3 -I -B "$here/lib/parse_codex.py" "$frec/codex.jsonl" "$tmp/wo.txt" "$tmp/wu.json" >/dev/null 2>&1; wprc=$?
rm -f "$frec/codex.jsonl"
if [[ $wrc0 -eq 0 && "$wargs" == *'-c web_search="disabled"'* && $wrc1 -eq 86 && $wprc -eq 5 ]]; then ok=0; else ok=1; fi
note "25z2 codex: -c web_search=\"disabled\" is on the argv; a web_search item in the stream (duplicate id keys) exits 86 host-tool-forbidden, not 84; the parser still refuses the duplicate key" $ok "rc=$wrc0,$wrc1 parser=$wprc args=$wargs"

# 25x report.py: a row with null usage is excluded from the token mean and counted (n_usage_missing); the warning when an arm's share is over the threshold
python3 -I -B - "$S25/rep.jsonl" "$S25/rep2.jsonl" <<'PY'
import json, sys
def rows(arm, toks):
    for i, t in enumerate(toks):
        yield {"task": "t%d" % i, "skill": "prod-ops", "split": "dev", "kind": "seeded", "language": "go", "arm": arm, "host": "codex", "model": "m",
               "rep": 1, "pass": True, "metrics": {}, "duration_s": 1.0, "tokens_in": t, "tokens_out": None if t is None else 50}
with open(sys.argv[1], "w") as o:
    for r in list(rows("skill", [100, 200, None])) + list(rows("bare", [100, 100, 100])):
        o.write(json.dumps(r) + "\n")
with open(sys.argv[2], "w") as o:
    for r in list(rows("skill", [100, 200, 300, 400, 500])) + list(rows("bare", [100, 100, 100, 100, None])):   # 1 of 5 = 20%: not over the threshold
        o.write(json.dumps(r) + "\n")
PY
rp="$(python3 -I -B "$here/report.py" "$S25/rep.jsonl" 2>&1)"; rp2="$(python3 -I -B "$here/report.py" "$S25/rep2.jsonl" 2>&1)"
sl="$(grep -E '^prod-ops +codex +m +n/a +dev +go +seeded +skill ' <<<"$rp")"
nm="$(python3 -I -B -c 'import sys;sys.path.insert(0,sys.argv[1]);import report,json
rows=[json.loads(l) for l in open(sys.argv[2])];print(report.cell([r for r in rows if r["arm"]=="skill"])["n_usage_missing"])' "$here" "$S25/rep.jsonl")"
if [[ "$sl" == *"200 (1 no usage)"* && "$nm" == 1 && "$rp" == *"WARNING"*"1 of 3 skill rows have no usage"* && "$rp2" != *"rows have no usage"* ]]; then ok=0; else ok=1; fi
note "25x report: rows with null usage are excluded from the token figure ((150+250) over the 2 rows with usage / 2 passing = 200) and counted (n_usage_missing 1); an arm over 20% missing prints a WARNING, an arm at 20% does not" $ok "line=[$sl] n=$nm warn=$(grep -c 'rows have no usage' <<<"$rp")/$(grep -c 'rows have no usage' <<<"$rp2")"

fi
