#!/usr/bin/env bash
# migrate.sh - forward-only runner (app_migrator). Every file runs in ONE transaction with SET XACT_ABORT ON, takes an exclusive applock inside
# it (two migrators queue), re-checks the ledger under the lock and inserts its ledger row in the SAME transaction: DDL is transactional on
# SQL Server, so a half-failed migration leaves nothing behind and there is no dirty state. A file whose checksum differs from the ledger is refused.
# POLICY GATE (before any database session and any ledger write): the compose `policy` service ran migration_policy.py (the one classifier the check also uses)
# over the same mounted files and, only when it accepted them all, wrote the verdict file. This runner fails closed unless that verdict exists, was written by
# THIS policy file, lists EXACTLY the files it is about to apply, and every file's bytes still hash to the verdict; it re-verifies the bytes it sends. Nothing in the
# environment can stand in for it. The two paths below are plain assignments (not environment) so the selftest can point a copy of this file at scratch directories.
set -uo pipefail
boot=/bootstrap; verdict=/verdict/verdict
dir=${MIGRATIONS_DIR:-/migrations}
cd "$dir" || { echo "REFUSE: no migrations directory" >&2; exit 1; }
files=()
while IFS= read -r f; do
  [ "$f" = README.md ] && continue
  [[ $f =~ ^[0-9]{4}_[a-z0-9_]+\.sql$ ]] || { echo "REFUSE: $f is not NNNN_name.sql" >&2; exit 1; }
  files+=("$f")
done < <(LC_ALL=C ls -A)
[ "${#files[@]}" -gt 0 ] || { echo "REFUSE: no migrations" >&2; exit 1; }
i=0
for f in ${files[@]+"${files[@]}"}; do
  i=$((i+1)); [ "$((10#${f%%_*}))" -eq "$i" ] || { echo "REFUSE: version gap at $f" >&2; exit 1; }
done
[ -f "$verdict" ] && [ -s "$verdict" ] || { echo "REFUSE: policy: no verdict at $verdict (the policy service has not accepted these migrations)" >&2; exit 1; }
vtxt=$(cat -- "$verdict") || { echo "REFUSE: policy: the verdict is unreadable" >&2; exit 1; }
mypol=$(sha256sum <"$boot/migration_policy.py" | cut -d' ' -f1) || mypol=
[ -n "$mypol" ] || { echo "REFUSE: policy: $boot/migration_policy.py is unreadable" >&2; exit 1; }
vfirst=${vtxt%%$'\n'*}; vrest=
[[ $vtxt == *$'\n'* ]] && vrest=${vtxt#*$'\n'}
[ "$vfirst" = "$mypol  migration_policy.py" ] || { echo "REFUSE: policy: the verdict was not written by this runner's migration_policy.py" >&2; exit 1; }
vnames=(); vsums=()
while IFS= read -r line; do
  [[ $line =~ ^([0-9a-f]{64})\ \ ([0-9]{4}_[a-z0-9_]+\.sql)$ ]] || { echo "REFUSE: policy: malformed verdict line" >&2; exit 1; }
  vsums+=("${BASH_REMATCH[1]}"); vnames+=("${BASH_REMATCH[2]}")
done <<<"$vrest"
[ "${vnames[*]-}" = "${files[*]}" ] && [ "${#vnames[@]}" -eq "${#files[@]}" ] || { echo "REFUSE: policy: the verdict does not list exactly the migration files present (a file without a verdict, or a verdict without a file)" >&2; exit 1; }
# every file's bytes against the verdict BEFORE the first database session, so a swapped later file leaves nothing half applied
for k in "${!files[@]}"; do
  [ "$(sha256sum <"${files[$k]}" | cut -d' ' -f1)" = "${vsums[$k]}" ] || { echo "REFUSE: policy: ${files[$k]} differs from the bytes the policy accepted" >&2; exit 1; }
done
tmp=$(mktemp "${TMPDIR:-/tmp}/migrate.XXXXXX"); body=$(mktemp "${TMPDIR:-/tmp}/migrate.XXXXXX"); trap 'rm -f -- "$tmp" "$body"' EXIT
applied=0
for k in "${!files[@]}"; do
  f=${files[$k]}
  # ONE private copy is hashed, checked and sent: the bytes verified are the bytes applied (the mounted file cannot change between the check and the send)
  cat -- "$f" >"$body" || { echo "REFUSE: $f is unreadable" >&2; exit 1; }
  C=$(sha256sum <"$body" | cut -d' ' -f1)
  [ "$C" = "${vsums[$k]}" ] || { echo "REFUSE: policy: $f differs from the bytes the policy accepted" >&2; exit 1; }
  # defence in depth, same patterns as migration_policy.py: client directives and variable substitution never reach the server connection
  cw='reset|ed|quit|exit'   # the client's colon-less commands (the policy's CLIENT_WORDS); matched per raw line, any case, a lone CR counts as a line end
  if ! norm=$(tr '\r' '\n' <"$body" | tr 'A-Z' 'a-z') || grep -qE '\$\(|!!|^[[:space:]]*:|^[[:space:]]*('"$cw"')([^a-z0-9_]|$)' <<<"$norm"; then echo "REFUSE: $f holds a client directive or variable" >&2; exit 1; fi
  V=$((10#${f%%_*})); N=${f%.sql}
  have=$(bash "$boot/sql.sh" app_migrator -h -1 -Q "SET NOCOUNT ON; SELECT checksum FROM migrations.ledger WHERE version = $V" 2>/dev/null) || { echo "migrate: ledger unreadable" >&2; exit 1; }
  if [ -n "$have" ]; then [ "$have" = "$C" ] || { echo "REFUSE: $f changed after it was applied" >&2; exit 1; }; continue; fi
  {
    printf '%s\n' 'SET XACT_ABORT ON;' 'BEGIN TRANSACTION;' 'DECLARE @r int;'
    printf '%s\n' "EXEC @r = sp_getapplock N'sqlserver-migrate', N'Exclusive', N'Transaction', 120000;" "IF @r < 0 THROW 50002, N'LOCK-TIMEOUT', 1;"
    printf '%s\n' "IF EXISTS (SELECT 1 FROM migrations.ledger WHERE version = $V) THROW 50001, N'ALREADY-APPLIED', 1;" 'GO'
    cat "$body"; printf '\nGO\n'
    printf '%s\n' "INSERT INTO migrations.ledger (version, name, checksum) VALUES ($V, N'$N', '$C');" 'COMMIT TRANSACTION;' 'GO'
  } >"$tmp"
  # the one client wrapper runs with -x (no substitution); the server's error text is NEVER echoed (it can quote file contents): only name, number, line
  if out=$(bash "$boot/sql.sh" app_migrator -i "$tmp" 2>&1); then applied=$((applied+1)); echo "migrate: applied $f"
  elif grep -q 'ALREADY-APPLIED' <<<"$out"; then echo "migrate: $f was applied by another migrator"
  else echo "migrate: $f FAILED: $(grep -oE -m1 'Msg [0-9]+, Level [0-9]+, State [0-9]+, Server [^,]+, Line [0-9]+' <<<"$out" | sed -E 's/, Server [^,]+//' || true) (rolled back, nothing left behind; error text withheld)" >&2; exit 1; fi
done
echo "migrate: $applied applied, ${#files[@]} total"
