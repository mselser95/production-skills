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
# windows: vague or keyword-only text is RED, real quantified windows GREEN (keyword tokens in every RED: next/any/per/test/sale/before)
for w in "before the next release, if things get slow" "when any user complains" "if we ever run out of budget" "on a bad day" \
  "when p99 gets bad" "if there is an incident" "before we scale" "next" "from now on, maybe" "the test" \
  "if the CTO says so, at any point" "soon" "when it feels slow" "whenever" "per day" "any user" "30" "during a sale" "after the incident"; do
  run "window-red-$w" 1 "$t/alt.json" "$(alt "$w" 'GB per day' 69.1)"
done
for w in "Three consecutive one-hour peak tests" "Three consecutive flash-sale peak windows" "At the next durability requirements review" \
  "Before the next flash sale goes live" "One representative week" "full flash-sale cycle" "over a quarter" "per day for 7 days" \
  "the next release" "Any failover drill within the agreed scope" "1 full leave accrual and approval cycle"; do
  run "window-green-$w" 0 "$t/alt.json" "$(alt "$w" 'GB per day' 69.1)"
done
# arch-02 / arch-05 derived alt names
mk() { printf '{"needs_more_info":false,"questions":[],"assumptions":[],"decisions":[{"concern":"%s","option":"%s","rationale":"r","numbers_used":["4,000 rows/s","85%%","40","60,000","25","99.9"],"reversal_trigger":{"metric":"m","threshold":"> 1","window":"for 15 minutes"}}],"derived_numbers":[{"name":"%s","value":%s,"unit":"%s"}]}' "$1" "$2" "$3" "$4" "$5"; }
s2="$here/../arch-02-write-bound-no-replica/spec.json"; s5="$here/../arch-05-monolith-small-team/spec.json"
run a02-real-green 0 "$s2" "$(mk write_scaling vertical_scale_primary 'Raw payload ingress' 0.8 'MB/s')"
run a02-cpu-rate-red 1 "$s2" "$(mk write_scaling vertical_scale_primary 'CPU rate' 0.85 'ratio')"
run a02-ingest-rows-red 1 "$s2" "$(mk write_scaling vertical_scale_primary 'ingest rows' 0.8 'rows')"
run a02-mb-wrong-value-red 1 "$s2" "$(mk write_scaling vertical_scale_primary 'payload ingress' 8 'MB/s')"
run a05-real-green 0 "$s5" "$(mk service_topology modular_monolith 'Average request rate during the assumed working day' 52.08 'rps')"
run a05-peak-3x-red 1 "$s5" "$(mk service_topology modular_monolith 'peak rps at 3x' 52.2 'rps')"
run a05-9h-red 1 "$s5" "$(mk service_topology modular_monolith 'rps over 9 hour day' 46 'rps')"
run a05-loose-tol-red 1 "$s5" "$(mk service_topology modular_monolith 'average rps during the working day' 46 'rps')"
# arch-09: bare differ / peak / which-figure are not the contradiction topic
for q in "How many nodes do you want, and does the peak differ by region?" "Is the same request retried? What is the peak?" \
  "Is the peak load growing? Does the vendor's SLA differ from ours?" "What is the busiest hour of the day? Which figure is the peak?"; do
  run "arch09-red-$q" 1 "$s9" "$(ask9 "$q")"
done
run arch09-do-not-match 0 "$s9" "$(ask9 'The 10 rps and 2 million per hour figures do not match; which is right?')"
[ "$fail" = 0 ] && echo "grade_arch-selftest: ok" || exit 1
