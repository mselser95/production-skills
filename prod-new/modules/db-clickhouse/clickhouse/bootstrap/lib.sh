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

# dc PROJECT [--obs] ARGS...: the ONLY way this module runs `docker compose` (a bare `docker compose` anywhere else fails the check).
# It names the compose files explicitly (so a compose.override.yml or compose.yaml is never merged), refuses implicit .env loading
# (--env-file /dev/null) and drops every COMPOSE_* variable from the caller's environment (COMPOSE_FILE, COMPOSE_PROFILES, COMPOSE_PROJECT_NAME...).
dc() {
  local p=$1 d v; local -a fl un
  shift
  d=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  fl=(-f "$d/compose.yml")
  if [ "${1:-}" = "--obs" ]; then fl+=(-f "$d/compose.observability.yml"); shift; fi
  # a run of the bootstrap job gets the classifier's receipt (the pinned image has no python3; see migrate.sh): computed from the migrations
  # directory the job will mount, never from the caller's environment
  rc_=()
  case " $* " in *" bootstrap "*)
    if command -v python3 >/dev/null 2>&1; then
      v=$(python3 -I "$d/bootstrap/migration_policy.py" --receipt "$d/migrations") || return 1
      rc_=(MIGRATE_POLICY_RECEIPT="$v")
    fi;;
  esac
  un=()
  for v in $(compgen -e); do case $v in COMPOSE_*) un+=(-u "$v");; esac; done
  env ${un[@]+"${un[@]}"} ${rc_[@]+"${rc_[@]}"} docker compose --env-file /dev/null --project-directory "$d" -p "$p" "${fl[@]}" "$@"
}
