#!/usr/bin/env bash
# acl-check.sh - fail-closed privilege audit of every account this module creates (inside the server container). One `ACL-FAIL <ACCOUNT>: <what>` line
# per finding. It ends `acl-check: ok` ONLY when the SQL ran to its last row (`ACL-DONE accounts=6`), found no ACL-FAIL and printed no error:
# an ORA- error, an empty answer, a missing marker or a wrong account count is a FAILURE (exit 1), never a pass.
set -uo pipefail
. /bootstrap/lib.sh
out=$(printf '@/bootstrap/acl-check.sql\n' | ora_sys 2>&1); rc=$?
fails=$(grep -c '^ACL-FAIL ' <<<"$out" || true)
if [ "$fails" -gt 0 ]; then grep '^ACL-FAIL ' <<<"$out" >&2; echo "acl-check: FAIL ($fails finding(s))" >&2; exit 1; fi
[ "$rc" -eq 0 ] || { printf '%s\n' "$out" | tail -n 8 >&2; echo "acl-check: FAIL (the audit query did not run cleanly)" >&2; exit 1; }
grep -qx 'ACL-DONE accounts=6' <<<"$out" || { printf '%s\n' "$out" | tail -n 8 >&2; echo "acl-check: FAIL (no positive end marker)" >&2; exit 1; }
# the CDB ROOT: the only account that may be OPEN with a password is SYS (SYSTEM is locked by init.sh); anything else, or an answer without its end marker, fails
root=$(printf "select 'ROOT-OPEN ' || username from dba_users where account_status = 'OPEN' and authentication_type = 'PASSWORD' order by username;\nselect 'ROOT-DONE' from dual;\n" | ora_root 2>&1); rrc=$?
[ "$rrc" -eq 0 ] && grep -qx 'ROOT-DONE' <<<"$root" || { printf '%s\n' "$root" | tail -n 6 >&2; echo "acl-check: FAIL (the root account query did not run cleanly)" >&2; exit 1; }
extra=$(grep '^ROOT-OPEN ' <<<"$root" | grep -vx 'ROOT-OPEN SYS' || true)
if [ -n "$extra" ]; then while IFS= read -r l; do echo "ACL-FAIL ${l#ROOT-OPEN }: OPEN with password authentication in the CDB root and not SYS" >&2; done <<<"$extra"; echo "acl-check: FAIL (root)" >&2; exit 1; fi
grep -qx 'ROOT-OPEN SYS' <<<"$root" || { echo "acl-check: FAIL (root: SYS is not in the OPEN list, the query is wrong)" >&2; exit 1; }
echo "acl-check: ok"
