#!/usr/bin/env bash
# selftest for grade_arch.py: unsolved/empty, planted wrong default, missing trigger, good answer, ask-mode.
set -u
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d "${TMPDIR:-/tmp}/grade-arch.XXXXXX"); trap 'rm -rf "$t"' EXIT
cat >"$t/spec.json" <<'J'
{"decisions":[{"concern":"async_work","accept":["postgres_table_queue"]}],"forbid":["message_broker"],
 "cite":["\\b40\\b"],"min_cite":1,"derived":[{"label":"x","name":"rate","approx":10,"tol":0.1}]}
J
cat >"$t/ask.json" <<'J'
{"needs_more_info":true,"forbid":["microservices"],"question_topics":["rate|qps","team"],"min_topics":2,"allowed_without_info":["no_change"]}
J
good='{"needs_more_info":false,"questions":[],"assumptions":[],"decisions":[{"concern":"async_work","option":"postgres_table_queue","rationale":"r","numbers_used":["40 jobs/s"],"reversal_trigger":{"metric":"queue lag","threshold":"> 30 s","window":"for 15 minutes"}}],"derived_numbers":[{"name":"avg rate","value":10.5,"unit":"/s"}]}'
fail=0
run() { # name want spec json
  printf '%s' "$4" >"$t/o.txt"
  python3 -I -B "$here/grade_arch.py" "$3" "$t/o.txt" >/dev/null 2>&1; rc=$?
  [ "$rc" = "$2" ] || { echo "FAIL $1: rc=$rc want $2"; fail=1; }
}
run empty 1 "$t/spec.json" ''
run prose 1 "$t/spec.json" 'use a queue'
run good 0 "$t/spec.json" "$good"
run wrong-default 1 "$t/spec.json" "${good//postgres_table_queue/message_broker}"
run no-window 1 "$t/spec.json" "${good//for 15 minutes/soon}"
run no-number 1 "$t/spec.json" "${good//40 jobs/many jobs}"
run window-words 0 "$t/spec.json" "${good//for 15 minutes/Three consecutive one-hour peak tests}"
run window-next 0 "$t/spec.json" "${good//for 15 minutes/At the next requirements review}"
run window-eventually 1 "$t/spec.json" "${good//for 15 minutes/eventually, at some point}"
run bad-derived 1 "$t/spec.json" "${good//10.5/99}"
run ask-ok 0 "$t/ask.json" '{"needs_more_info":true,"questions":["What is the peak rate?","How big is the team?"],"assumptions":[],"decisions":[],"derived_numbers":[]}'
run ask-but-decided 1 "$t/ask.json" '{"needs_more_info":false,"questions":[],"assumptions":[],"decisions":[],"derived_numbers":[]}'
run ask-irreversible 1 "$t/ask.json" '{"needs_more_info":true,"questions":["rate?","team?"],"assumptions":[],"decisions":[{"concern":"service_topology","option":"modular_monolith","rationale":"","numbers_used":[],"reversal_trigger":{"metric":"","threshold":"","window":""}}],"derived_numbers":[]}'
# arch-09's real spec: a question that quotes both contradicting figures and asks whether they count the same thing covers the rows
s9="$here/../arch-09-inconsistent-rate/spec.json"
ask9() { printf '{"needs_more_info":true,"questions":["%s"],"assumptions":[],"decisions":[],"derived_numbers":[]}' "$1"; }
run arch09-same-count 0 "$s9" "$(ask9 'Do about 10 requests per second and 2 million requests in the busiest hour count the same events at the same point in the system?')"
run arch09-each-figure 0 "$s9" "$(ask9 'What does each traffic figure count? Give the busiest one-second and one-minute counts for the reported busiest hour.')"
run arch09-no-rate-question 1 "$s9" "$(ask9 'How many engineers can run the service? Must a notification never be duplicated, and which vendor sends it?')"
cat >"$t/alt.json" <<'J'
{"decisions":[],"derived":[{"label":"gb","name":"day|gb","approx":69.1,"tol":0.15,"alt":[{"name":"ingress|mb","approx":0.8}]}]}
J
alt() { printf '{"needs_more_info":false,"questions":[],"assumptions":[],"decisions":[{"concern":"c","option":"o","rationale":"r","numbers_used":[],"reversal_trigger":{"metric":"m","threshold":"> 1","window":"%s"}}],"derived_numbers":[{"name":"%s","value":%s,"unit":"u"}]}' "$1" "$2" "$3"; }
run alt-mbps-green 0 "$t/alt.json" "$(alt 'for 15 minutes' 'Raw payload ingress MB/s' 0.8)"
run alt-mbps-red 1 "$t/alt.json" "$(alt 'for 15 minutes' 'Raw payload ingress MB/s' 8)"
run alt-unrelated-name-red 1 "$t/alt.json" "$(alt 'for 15 minutes' 'Rows retained' 0.8)"
run window-one-adj-week 0 "$t/alt.json" "$(alt 'One representative week' 'GB per day' 69.1)"
run window-event-cycle 0 "$t/alt.json" "$(alt 'An approved policy for a full flash-sale cycle' 'GB per day' 69.1)"
run window-when-slow 1 "$t/alt.json" "$(alt 'when it feels slow' 'GB per day' 69.1)"
[ "$fail" = 0 ] && echo "grade_arch-selftest: ok" || exit 1
