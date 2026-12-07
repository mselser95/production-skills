#!/usr/bin/env bash
# caller.sh - sourced by sql.sh. caller_ok FLAG FIELD...: FIELD... is the parent process's command line split at NUL (interpreter, then script path).
# True ONLY for exactly two fields: the interpreter bash (bare, /bin or /usr/bin) and the exact absolute path of a named caller. Fails closed on anything else
# (no fields, `env bash`, `bash -c ... /bootstrap/init.sh`, an extra argument that merely contains the path, a lookalike directory). Exact-string patterns, no globs.
caller_ok() {
  local flag=$1; shift
  [ "$#" -eq 2 ] || return 1
  case $1 in bash|/bin/bash|/usr/bin/bash) ;; *) return 1;; esac
  case "$flag:$2" in
    --subst:/bootstrap/init.sh|--allow-sa:/bootstrap/init.sh|--allow-sa:/bootstrap/healthcheck.sh|--allow-sa:/bootstrap/sa-probe.sh) return 0;;
  esac
  return 1
}
