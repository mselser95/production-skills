#!/bin/bash
# probe.sh - live negative probes, inside the tools container. Prints `PROBE ok|FAIL name: detail` lines; exit 1 on any FAIL.
# A probe whose helper cannot run FAILS (never reads as "denied = good").
set +e
# shellcheck source=/dev/null
. /bootstrap/lib.sh
bad=0
res() { if [ "$1" = ok ]; then echo "PROBE ok $2"; else echo "PROBE FAIL $2: $3"; bad=1; fi; }
for u in admin app_rw app_ro monitor backup; do cq_prep "$u" || res FAIL "setup $u" "no secret"; done
cq_prep app_migrator "$S/cassandra_migrator_password" || res FAIL "setup app_migrator" "no secret"
for u in app_ro app_rw app_migrator monitor backup; do
  if cq "$u" -e 'SELECT now() FROM system.local' >/dev/null 2>&1; then res ok "login $u (TLS, password from file)"; else res FAIL "login $u" "cannot log in"; fi
done
printf 'cassandra\n' > /tmp/default.pw; cq_prep cassandra /tmp/default.pw
if cq cassandra -e 'SELECT now() FROM system.local' >/dev/null 2>&1; then res FAIL "default role" "cassandra/cassandra still logs in"; else res ok "default role cassandra/cassandra refused"; fi
if cqlsh --no-color --cqlshrc "$CQD.admin/rc" --connect-timeout=10 -e 'SELECT now() FROM system.local' >/dev/null 2>&1; then res FAIL "plaintext" "a non-TLS client was served"; else res ok "plaintext native protocol refused"; fi
if nodetool statusbinary >/dev/null 2>&1; then res FAIL "jmx anonymous" "JMX answered without credentials"; else res ok "JMX refuses anonymous"; fi
if nt monitor snapshot -t denied app >/dev/null 2>&1; then res FAIL "jmx readonly" "monitor user could snapshot"; else res ok "JMX monitor is read-only"; fi
while IFS='|' read -r role stmt rx; do
  role=${role// /}; stmt=${stmt# }; stmt=${stmt% }; rx=${rx# }
  out=$(cq "$role" -e "$stmt" 2>&1 </dev/null); rc=$?
  name="$role: ${stmt:0:60}"
  if [ "$rc" = 0 ]; then res FAIL "$name" "was ACCEPTED"
  elif grep -qE "$rx" <<<"$out"; then res ok "$name"
  else res FAIL "$name" "failed with an unexpected error: $(tr '\n' ' ' <<<"$out" | cut -c1-160)"; fi
done < <(grep -vE '^\s*(#|$)' /conf/denials.table)
exit $bad
