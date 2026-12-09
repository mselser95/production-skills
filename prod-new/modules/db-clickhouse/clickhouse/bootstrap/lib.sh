#!/usr/bin/env bash
# lib.sh - shared helpers for the bootstrap job, the operator shell, the healthcheck and the backup job. Sourced, never run.
# Rules: a secret is read from a /run/secrets FILE, escaped by a function below, and handed to the client through a mode-0600
# client config file in tmpfs. It is never on argv and never in the environment. What reaches the SERVER in SQL is only a
# SHA-256 hash of the password, sent on stdin (see init.sh).
# mk_cnf is the ONLY writer of client config files in this module: scripts/clickhouse-check.sh RUNS it hermetically and
# checks what it wrote. dc() is the ONLY place that runs `docker compose`.
shopt -u patsub_replacement 2>/dev/null || true

# read_secret FILE -> stdout: the value without the final newline. Refuses an empty value, NUL or an inner newline.
read_secret() {
  local f=$1 v
  [ -r "$f" ] || { echo "secret file $f is not readable" >&2; return 1; }
  # shellcheck disable=SC2094  # both only read
  tr -d '\000' <"$f" | cmp -s - "$f" || { echo "secret file $f contains NUL" >&2; return 1; }
  v=$(<"$f")
  [ -n "$v" ] || { echo "secret file $f is empty" >&2; return 1; }
  case $v in *$'\n'*|*$'\r'*) echo "secret file $f contains a line break" >&2; return 1;; esac
  printf '%s' "$v"
}
# xml_esc VALUE -> the text of an XML element: & < > " ' escaped.
xml_esc() { local v=$1; v=${v//&/&amp;}; v=${v//</&lt;}; v=${v//>/&gt;}; v=${v//\"/&quot;}; v=${v//\'/&apos;}; printf '%s' "$v"; }
# sql_hash PWFILE -> lowercase hex SHA-256 of the secret's exact bytes (what CREATE USER ... IDENTIFIED WITH sha256_hash takes).
sql_hash() {
  local pw; pw=$(read_secret "$1") || return 1
  printf '%s' "$pw" | sha256sum | cut -d' ' -f1
}
# mk_cnf OUT USER PWFILE MODE: write a clickhouse-client config file (mode 0600). MODE is `tcp` only: the native TLS port on
# localhost (the job shares the server's network namespace), the server certificate VERIFIED against the CA, no fallback.
# Any other MODE is refused, so a caller cannot ask for an unverified or plaintext login.
mk_cnf() {
  local out=$1 user=$2 pwf=$3 mode=${4:-} pw
  [ "$mode" = tcp ] || { echo "mk_cnf: unknown mode '$mode'" >&2; return 2; }
  pw=$(read_secret "$pwf") || return 1
  (
    umask 077
    {
    printf '<config>\n<user>%s</user>\n<password>%s</password>\n<host>localhost</host>\n<port>9440</port>\n<secure>true</secure>\n' \
      "$(xml_esc "$user")" "$(xml_esc "$pw")"
    printf '<connect_timeout>10</connect_timeout>\n<openSSL><client><caConfig>/run/secrets/ch_ca</caConfig><verificationMode>strict</verificationMode><loadDefaultCAFile>false</loadDefaultCAFile><invalidCertificateHandler><name>RejectCertificateHandler</name></invalidCertificateHandler></client></openSSL>\n</config>\n'
    } >"$out"
  )
}

# policy_verdict_check MIGRATIONS_DIR VERDICT_FILE BOOTSTRAP_DIR: the policy gate's presence/shape half, ONE function for init.sh (before it sends anything to the database) and
# migrate.sh (before it opens a session). Exits 1 (REFUSE: ...) unless the verdict exists, is non-empty, names the sha256 of the migration_policy.py mounted in BOOTSTRAP_DIR,
# and holds exactly one strictly formed `sha256  NNNN_name.sql  statements=1` line per migration file present (no more, no fewer, in order). `statements=1` is what the policy
# asserted: the pinned client runs EVERY statement it is given (`--multiquery` is "Obsolete, does nothing" in Client at v26.8.45.6-lts) so the verdict is the only single-statement guard.
# Sets the globals names, vnames, vsums (the file hashes are compared against the bytes by the caller that reads them).
policy_verdict_check() {
  local m=$1 vf=$2 bd=$3 f bn vtxt mypol vfirst vrest line vtrail vbody vok
  names=(); vnames=(); vsums=()
  for f in "$m"/*.sql; do
    [ -e "$f" ] || { echo "REFUSE: gap: no migration files in $m" >&2; exit 1; }
    bn=${f##*/}
    [[ $bn =~ ^[0-9]{4}_[a-z0-9_]+\.sql$ ]] || { echo "REFUSE: name: $bn is not NNNN_snake_case.sql" >&2; exit 1; }
    names+=("$bn")
  done
  [ -f "$vf" ] && [ -s "$vf" ] || { echo "REFUSE: policy: no verdict at $vf (the policy service has not accepted these migrations)" >&2; exit 1; }
  vtxt=$(cat -- "$vf") || { echo "REFUSE: policy: the verdict is unreadable" >&2; exit 1; }
  mypol=$(sha256sum <"$bd/migration_policy.py" | cut -d' ' -f1) || mypol=
  [ -n "$mypol" ] || { echo "REFUSE: policy: $bd/migration_policy.py is unreadable" >&2; exit 1; }
  # integrity: the LAST line is `verdict-sha256  <sha256 of every line before it>`; checked on the in-memory copy read above (read ONCE), so a verdict replaced or cut short while
  # this runner reads can only be refused, never half-believed
  vtrail=${vtxt##*$'\n'}; vbody=${vtxt%$'\n'*}
  vok=
  [[ $vtxt == *$'\n'* ]] && [[ $vtrail =~ ^verdict-sha256\ \ ([0-9a-f]{64})$ ]] && [ "$(printf '%s\n' "$vbody" | sha256sum | cut -d' ' -f1)" = "${BASH_REMATCH[1]}" ] && vok=1
  [ -n "$vok" ] || { echo "REFUSE: policy: the verdict is torn or incomplete (its verdict-sha256 trailer is missing or does not match the lines before it)" >&2; exit 1; }
  vtxt=$vbody
  vfirst=${vtxt%%$'\n'*}; vrest=
  [[ $vtxt == *$'\n'* ]] && vrest=${vtxt#*$'\n'}
  [ "$vfirst" = "$mypol  migration_policy.py" ] || { echo "REFUSE: policy: the verdict was not written by this runner's migration_policy.py" >&2; exit 1; }
  while IFS= read -r line; do
    [[ $line =~ ^([0-9a-f]{64})\ \ ([0-9]{4}_[a-z0-9_]+\.sql)\ \ statements=1$ ]] || { echo "REFUSE: policy: malformed verdict line (each is: sha256, file name, statements=1)" >&2; exit 1; }
    vsums+=("${BASH_REMATCH[1]}"); vnames+=("${BASH_REMATCH[2]}")
  done <<<"$vrest"
  [ "${vnames[*]-}" = "${names[*]}" ] && [ "${#vnames[@]}" -eq "${#names[@]}" ] || { echo "REFUSE: policy: the verdict does not list exactly the migration files present (a file without a verdict, or a verdict without a file)" >&2; exit 1; }
}

# server_single_statement FILE NAME: the SECOND, independent parser. migration_policy.py is hand-written; the pinned client has no single-statement mode, so if its lexer ever
# mis-split a file the client would run every statement in it. Here the SERVER's own parser (the image's `clickhouse-format`, offline: it opens no database session) must
# accept the private copy as EXACTLY one statement. At the pinned image (26.8.45.6) the formatter WITHOUT -n refuses a second statement ("Multi-statements are not allowed", rc 62)
# and a comment-only file (rc 62), and accepts one statement (a `;` inside a string included) with rc 0 and the formatted text on stdout. Absent tool, nonzero rc or empty
# output is a REFUSAL, never a skip. Exits 1 (REFUSE: server-parser: ...) naming the policy's count and the server's.
server_single_statement() {
  local f=$1 b=$2 out
  command -v clickhouse-format >/dev/null 2>&1 || { echo "REFUSE: server-parser: clickhouse-format is not available here, so the policy's count for $b (statements=1) cannot be cross-checked by the server's parser; refusing, never skipping" >&2; exit 1; }
  if ! out=$(clickhouse-format <"$f" 2>&1) || [ -z "$out" ]; then
    out=${out%%$'\n'*}
    echo "REFUSE: server-parser: $b: the policy counted statements=1, the server's own parser (clickhouse-format) does not see exactly 1 statement (${out:0:160})" >&2; exit 1
  fi
}

# dc PROJECT [--obs] ARGS...: the ONLY way this module runs `docker compose` (a bare `docker compose` anywhere else fails the check).
# It names the compose files explicitly (so a compose.override.yml or compose.yaml is never merged), refuses implicit .env loading
# (--env-file /dev/null) and drops every COMPOSE_* variable from the caller's environment (COMPOSE_FILE, COMPOSE_PROFILES, COMPOSE_PROJECT_NAME...).
dc() {
  local p=$1 d v; local -a fl un
  shift
  d=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  fl=(-f "$d/compose.yml")
  if [ "${1:-}" = "--obs" ]; then fl+=(-f "$d/compose.observability.yml"); shift; fi
  # the migration policy is NOT run here: the compose `policy` service runs it and the bootstrap job depends on it (see compose.yml, migrate.sh)
  un=()
  for v in $(compgen -e); do case $v in COMPOSE_*) un+=(-u "$v");; esac; done
  env ${un[@]+"${un[@]}"} docker compose --env-file /dev/null --project-directory "$d" -p "$p" "${fl[@]}" "$@"
}
