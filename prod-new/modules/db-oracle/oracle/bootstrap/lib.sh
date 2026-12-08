#!/usr/bin/env bash
# lib.sh - shared helpers for the operator shell, the bootstrap, the migration runner and the backup job. Sourced, never run. They run INSIDE the
# server container (the image ships sqlplus, expdp and impdp; there is no client image to pin or license).
# Rules: a secret is read from a /run/secrets FILE and reaches sqlplus through STDIN only (a `connect user/"pw"@//host/svc` first line): it is never on
# argv (the easy-connect form `user@host/svc` cannot take a prompted password: sqlplus reads the first `/` as the password separator, observed as SP2-0306)
# and never in the environment. Every helper is FAIL-CLOSED: it succeeds only if sqlplus exited 0 AND the output holds no ORA-/SP2-/TNS- line.
shopt -u patsub_replacement 2>/dev/null || true
ORA_SVC=${ORA_SVC:-localhost:1521/FREEPDB1}
ORA_PDB=${ORA_PDB:-FREEPDB1}
# read_secret FILE -> stdout. Refuses unreadable, empty, multi-line, NUL, and any character outside [A-Za-z0-9_#.+-] (the value goes into a quoted
# Oracle identifier and a connect string; quotes, &, spaces and slashes are refused rather than escaped), shorter than 12.
read_secret() {
  local f=$1 v
  [ -r "$f" ] || { echo "secret file $f is not readable" >&2; return 1; }
  # shellcheck disable=SC2094  # both only read
  tr -d '\000' <"$f" | cmp -s - "$f" || { echo "secret file $f contains NUL" >&2; return 1; }
  v=$(<"$f")
  case $v in *$'\n'*|*$'\r'*) echo "secret file $f contains a line break" >&2; return 1;; esac
  [[ $v =~ ^[A-Za-z0-9_#.+-]{12,128}$ ]] || { echo "secret file $f: 12-128 characters from [A-Za-z0-9_#.+-] only" >&2; return 1; }
  printf '%s' "$v"
}
# _ora_post OUT RC [SECRET...]: print OUT with every secret redacted (sqlplus echoes a failing statement, substitution included), then judge it.
_ora_post() {
  local out=$1 rc=$2 s; shift 2
  for s in "$@"; do [ -z "$s" ] || out=${out//"$s"/<redacted>}; done
  [ -z "$out" ] || printf '%s\n' "$out"
  [ "$rc" -eq 0 ] || return 1
  if grep -qE '^(ORA|SP2|TNS|SQL|DIA|PLS)-[0-9]+|^ERROR|^Warning:' <<<"$out"; then return 1; fi
  return 0
}
# ora USER PWFILE: SQL on stdin, run as USER in the PDB over TCP.
ora() {
  local u=$1 pf=$2 pw out rc
  pw=$(read_secret "$pf") || return 1
  out=$({ printf 'whenever sqlerror exit failure rollback\nwhenever oserror exit failure\nset heading off feedback off pagesize 0 linesize 500 trimspool on verify off define off\nconnect %s/"%s"@//%s\n' "$u" "$pw" "$ORA_SVC"; cat; } | sqlplus -S -L /nolog 2>&1); rc=$?
  _ora_post "$out" "$rc" "$pw"
}
# ora_r USER PWFILE: like ora, for UNTRUSTED SQL files (migrations): `sqlplus -R 3` disables HOST, !, @, @@, START, SPOOL, EDIT, GET, SAVE, STORE (verified live by
# scripts/oracle-live.sh; -R 3 does NOT block CONNECT, SET, DEFINE, EXEC: the static reader in oracle_sql.py refuses a file that starts a statement with any of them).
# `set sqlblanklines on` keeps a blank line from ending a statement early.
ora_r() {
  local u=$1 pf=$2 pw out rc
  pw=$(read_secret "$pf") || return 1
  out=$({ printf 'whenever sqlerror exit failure rollback\nwhenever oserror exit failure\nset heading off feedback off pagesize 0 linesize 500 trimspool on verify off define off sqlblanklines on\nconnect %s/"%s"@//%s\n' "$u" "$pw" "$ORA_SVC"; cat; } | sqlplus -S -L -R 3 /nolog 2>&1); rc=$?
  _ora_post "$out" "$rc" "$pw"
}
# ora_sys: SQL on stdin, run as SYS by OS authentication (no password) with the current container = the PDB. The bootstrap's passwords reach sqlplus as `define`
# lines read from the FILE named by ORA_DEFINES_FILE (a mode-0600 file this process's caller made and removes): the passwords are in no environment variable,
# no argv. Their values are redacted from the output.
ora_sys() {
  local out rc s=() l v
  if [ -n "${ORA_DEFINES_FILE:-}" ]; then
    while IFS= read -r l; do v=${l#*\"}; v=${v%\"*}; [ "$v" = "$l" ] || s+=("$v"); done <"$ORA_DEFINES_FILE"
  fi
  out=$({ printf 'whenever sqlerror exit failure rollback\nwhenever oserror exit failure\nset heading off feedback off pagesize 0 linesize 500 trimspool on verify off\nalter session set container=%s;\n' "$ORA_PDB"; [ -z "${ORA_DEFINES_FILE:-}" ] || cat "$ORA_DEFINES_FILE"; cat; } | sqlplus -S -L / as sysdba 2>&1); rc=$?
  _ora_post "$out" "$rc" ${s[@]+"${s[@]}"}
}
# ora_root: SQL on stdin as SYS in the CDB ROOT (common-user work: SYSTEM's lock, the account audit of the root).
ora_root() {
  local out rc
  out=$({ printf 'whenever sqlerror exit failure rollback\nwhenever oserror exit failure\nset heading off feedback off pagesize 0 linesize 500 trimspool on verify off\n'; cat; } | sqlplus -S -L / as sysdba 2>&1); rc=$?
  _ora_post "$out" "$rc"
}
# dc PROJECT [--obs] ARGS...: the ONLY way this module runs `docker compose`: explicit -f files (no override file is merged), no implicit .env
# (--env-file /dev/null) and every COMPOSE_* variable of the caller dropped.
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
