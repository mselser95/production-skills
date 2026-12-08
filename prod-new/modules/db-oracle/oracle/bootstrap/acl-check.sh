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
echo "acl-check: ok"
