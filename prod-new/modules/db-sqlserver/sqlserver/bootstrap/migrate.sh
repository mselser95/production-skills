#!/usr/bin/env bash
# migrate.sh - forward-only runner (app_migrator). Every file runs in ONE transaction with SET XACT_ABORT ON, takes an exclusive applock inside
# it (two migrators queue), re-checks the ledger under the lock and inserts its ledger row in the SAME transaction: DDL is transactional on
# SQL Server, so a half-failed migration leaves nothing behind and there is no dirty state. A file whose checksum differs from the ledger is refused.
# The files must match MIGRATE_POLICY_RECEIPT, the sha256 that migration_policy.py (the one classifier the check also uses) printed for them.
set -uo pipefail
dir=${MIGRATIONS_DIR:-/migrations}
cd "$dir" || { echo "REFUSE: no migrations directory" >&2; exit 1; }
files=()
while IFS= read -r f; do
  [ "$f" = README.md ] && continue
  [[ $f =~ ^[0-9]{4}_[a-z0-9_]+\.sql$ ]] || { echo "REFUSE: $f is not NNNN_name.sql" >&2; exit 1; }
  files+=("$f")
done < <(LC_ALL=C ls -A)
[ "${#files[@]}" -gt 0 ] || { echo "REFUSE: no migrations" >&2; exit 1; }
i=0; want=
for f in "${files[@]}"; do
  i=$((i+1)); [ "$((10#${f%%_*}))" -eq "$i" ] || { echo "REFUSE: version gap at $f" >&2; exit 1; }
  want+=$(printf '%s  %s\n' "$(sha256sum <"$f" | cut -d' ' -f1)" "$f")$'\n'
done
got=$(printf '%s' "$want" | sha256sum | cut -d' ' -f1)
[ -n "${MIGRATE_POLICY_RECEIPT:-}" ] && [ "$MIGRATE_POLICY_RECEIPT" = "$got" ] || { echo "REFUSE: policy: MIGRATE_POLICY_RECEIPT is missing or does not match the files this runner sees" >&2; exit 1; }
tmp=$(mktemp "${TMPDIR:-/tmp}/migrate.XXXXXX"); trap 'rm -f -- "$tmp"' EXIT
applied=0
for f in "${files[@]}"; do
  # defence in depth, same patterns as migration_policy.py: client directives and variable substitution never reach the server connection
  if grep -qE '\$\(|!!|^[[:space:]]*:' "$f"; then echo "REFUSE: $f holds a client directive or variable" >&2; exit 1; fi
  V=$((10#${f%%_*})); N=${f%.sql}; C=$(sha256sum <"$f" | cut -d' ' -f1)
  have=$(bash /bootstrap/sql.sh app_migrator -h -1 -Q "SET NOCOUNT ON; SELECT checksum FROM migrations.ledger WHERE version = $V" 2>/dev/null) || { echo "migrate: ledger unreadable" >&2; exit 1; }
  if [ -n "$have" ]; then [ "$have" = "$C" ] || { echo "REFUSE: $f changed after it was applied" >&2; exit 1; }; continue; fi
  {
    printf '%s\n' 'SET XACT_ABORT ON;' 'BEGIN TRANSACTION;' 'DECLARE @r int;'
    printf '%s\n' "EXEC @r = sp_getapplock N'sqlserver-migrate', N'Exclusive', N'Transaction', 120000;" "IF @r < 0 THROW 50002, N'LOCK-TIMEOUT', 1;"
    printf '%s\n' "IF EXISTS (SELECT 1 FROM migrations.ledger WHERE version = $V) THROW 50001, N'ALREADY-APPLIED', 1;" 'GO'
    cat "$f"; printf '\nGO\n'
    printf '%s\n' "INSERT INTO migrations.ledger (version, name, checksum) VALUES ($V, N'$N', '$C');" 'COMMIT TRANSACTION;' 'GO'
  } >"$tmp"
  # the one client wrapper runs with -x (no substitution); the server's error text is NEVER echoed (it can quote file contents): only name, number, line
  if out=$(bash /bootstrap/sql.sh app_migrator -i "$tmp" 2>&1); then applied=$((applied+1)); echo "migrate: applied $f"
  elif grep -q 'ALREADY-APPLIED' <<<"$out"; then echo "migrate: $f was applied by another migrator"
  else echo "migrate: $f FAILED: $(grep -oE -m1 'Msg [0-9]+, Level [0-9]+, State [0-9]+, Server [^,]+, Line [0-9]+' <<<"$out" | sed -E 's/, Server [^,]+//' || true) (rolled back, nothing left behind; error text withheld)" >&2; exit 1; fi
done
echo "migrate: $applied applied, ${#files[@]} total"
