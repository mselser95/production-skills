#!/usr/bin/env bash
# lib.sh - shared helpers for the bootstrap job, the operator shell and the backup job. Sourced, never run.
# Rules: a secret is read from a /run/secrets FILE, escaped by a function below, and handed to the client through
# stdin or a mode-0600 option file in tmpfs. It is never on argv and never in the environment.
# mk_cnf is the ONLY writer of client option files in this module (migrate, init, backup, sql.sh, tls-init for the
# exporter, and the live script): scripts/mysql-check.sh RUNS it hermetically and checks what it wrote.
# Bash 5.2 has patsub_replacement on: `&` in a REPLACEMENT would be expanded. The escapes below contain no `&`,
# and the option is switched off anyway; mysql-live.sh logs in with a password made of & ' \ $ space and ".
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
# sql_esc VALUE -> the body of a single-quoted SQL literal: backslash and quote doubled.
sql_esc() { local v=$1; v=${v//\\/\\\\}; v=${v//\'/\'\'}; printf '%s' "$v"; }
# cnf_esc VALUE -> the body of a double-quoted option-file value: backslash and double quote escaped.
cnf_esc() { local v=$1; v=${v//\\/\\\\}; v=${v//\"/\\\"}; printf '%s' "$v"; }
# mk_cnf OUT USER PWFILE MODE: write a [client] option file (mode 0600). MODE is one of
#   socket    root/backup over the unix socket in the server container (no TLS: a socket is local)
#   tcp       any network client: host, port, ssl-ca and ssl-verify-server-cert (the server certificate is VERIFIED)
#   exporter  the Prometheus exporter: ssl-ca and ssl-verify-server-cert (its address comes from a flag)
# Any other MODE is refused, so a caller cannot ask for an unverified TCP login.
mk_cnf() {
  local out=$1 user=$2 pwf=$3 mode=${4:-} pw
  case $mode in socket|tcp|exporter) ;; *) echo "mk_cnf: unknown mode '$mode'" >&2; return 2;; esac
  pw=$(read_secret "$pwf") || return 1
  (
    umask 077
    {
      printf '[client]\nuser=%s\npassword="%s"\n' "$user" "$(cnf_esc "$pw")"
      case $mode in
        socket) printf 'socket=/run/mysqld/mysqld.sock\n';;
        tcp) printf 'host=%s\nport=3306\nssl-ca=/run/secrets/mysql_ca\nssl-verify-server-cert\n' "${DB_HOST:-mysql}";;
        exporter) printf 'ssl-ca=/run/secrets/mysql_ca\nssl-verify-server-cert\n';;
      esac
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
  un=()
  for v in $(compgen -e); do case $v in COMPOSE_*) un+=(-u "$v");; esac; done
  env ${un[@]+"${un[@]}"} docker compose --env-file /dev/null --project-directory "$d" -p "$p" "${fl[@]}" "$@"
}
