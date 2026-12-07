#!/usr/bin/env bash
# lib.sh - sourced inside the tools container and by scripts. Rules: a secret is read from a /run/secrets FILE and handed to
# cqlsh through a mode-0600 credentials file in tmpfs; it is never on argv and never in the environment. The one place a
# password becomes CQL is cqlclass.py render (single-quote doubling), never shell substitution.
S=${SECRETS_DIR:-/run/secrets}
CQD=${CQD:-/tmp/cq.$$}   # per-process credential dirs: two runners in one container never share a file
# cq_prep USER [PWFILE]: write /tmp/cq.USER/{creds,rc}; PWFILE defaults to $S/cassandra_USER_password.
cq_prep() {
  local u=$1 pwf=${2:-$S/cassandra_$1_password} d=$CQD.$1 pw
  [ -r "$pwf" ] || return 1
  mkdir -p "$d"; chmod 0700 "$d"; (umask 077
  IFS= read -r pw < "$pwf" || [ -n "$pw" ]
  printf '[PlainTextAuthProvider]\nusername = %s\npassword = %s\n' "$u" "$pw" > "$d/creds"
  printf '[authentication]\ncredentials = %s\n[connection]\nhostname = 127.0.0.1\nport = 9042\n[ssl]\ncertfile = %s\nvalidate = true\n' "$d/creds" "${SSL_CERTFILE:-$S/cassandra_ca}" > "$d/rc")
}
# cq USER cqlsh-args...: TLS is not optional.
cq() { local u=$1; shift; cqlsh --ssl --no-color --cqlshrc "$CQD.$u/rc" --connect-timeout=30 --request-timeout=120 "$@"; }
# cq_val USER QUERY: first data cell of a one-column result (empty when no row).
cq_val() { cq "$1" -e "$2" | awk 'f&&NF&&$1!~/^\(/{print $1; exit} /^-+$/{f=1}'; }
# agree USER: wait (bounded) until every live peer reports the coordinator's schema version. DDL is not transactional and a
# concurrent schema change can leave nodes disagreeing; the next statement must not start before they agree.
agree() {
  local u=$1 loc peers
  for _ in $(seq 1 60); do
    loc=$(cq_val "$u" "SELECT schema_version FROM system.local") || loc=
    peers=$(cq "$u" -e "SELECT schema_version FROM system.peers_v2" | awk 'f&&NF&&$1!~/^\(/{print $1} /^-+$/{f=1}' | sort -u)
    if [ -n "$loc" ] && { [ -z "$peers" ] || [ "$peers" = "$loc" ]; }; then return 0; fi
    sleep 1
  done
  echo "schema disagreement did not resolve in 60s (local=${loc:-unknown})" >&2; return 1
}
# nt USER ...: nodetool over authenticated JMX; USER is monitor|backup|admin. -pwf wants the JMX `user password` line format.
nt() {
  local u=$1 f=/tmp/jmx.$1; shift
  (umask 077; printf '%s %s\n' "$u" "$(cat "$S/cassandra_jmx_${u}_password")" > "$f")
  nodetool -u "$u" -pwf "$f" "$@"
}
