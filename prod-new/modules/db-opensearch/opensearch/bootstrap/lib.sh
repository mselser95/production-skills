#!/usr/bin/env bash
# lib.sh - shared helpers for the operator shell and the live script. Sourced, never run.
# Rules: a secret is read from a FILE and handed to curl through a config on stdin (`curl -K -`), never on argv and never
# in the environment. dc is the ONLY way this module runs `docker compose`.
shopt -u patsub_replacement 2>/dev/null || true
OS_MODULE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# cfg_esc VALUE -> the body of a double-quoted curl config value: backslash and double quote escaped.
cfg_esc() { local v=$1; v=${v//\\/\\\\}; v=${v//\"/\\\"}; printf '%s' "$v"; }
# os_curl USER PWFILE CACERT URL [curl args...]: an authenticated TLS-verified request; the credential goes via stdin.
os_curl() {
  local user=$1 pwf=$2 ca=$3 url=$4 pw; shift 4
  pw=$(<"$pwf"); [ -n "$pw" ] || { echo "empty secret $pwf" >&2; return 1; }
  printf 'user = "%s:%s"\n' "$(cfg_esc "$user")" "$(cfg_esc "$pw")" | curl -sS -K - --cacert "$ca" --max-time 30 "$@" "$url"
}
# dc PROJECT [--obs] ARGS...: the ONLY way this module runs `docker compose`. It names the compose files explicitly (so a
# compose.override.yml or compose.yaml is never merged), refuses implicit .env loading (--env-file /dev/null) and drops every
# COMPOSE_* variable from the caller's environment (COMPOSE_FILE, COMPOSE_PROFILES, COMPOSE_PROJECT_NAME...).
dc() {
  local project=$1 files=(-f "$OS_MODULE_DIR/compose.yml") v; shift
  if [ "${1:-}" = "--obs" ]; then files+=(-f "$OS_MODULE_DIR/compose.observability.yml"); shift; fi
  for v in $(compgen -e); do case $v in COMPOSE_*) unset "$v";; esac; done
  ( cd "$OS_MODULE_DIR" && docker compose --env-file /dev/null --project-directory "$OS_MODULE_DIR" -p "$project" "${files[@]}" "$@" )
}
