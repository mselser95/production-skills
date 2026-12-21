#!/usr/bin/env bash
# Host probe `ps-usable`: exit 0 when THIS process can read the process table with `ps -o ppid= -p <pid>` (what a selftest that walks its own ancestors needs),
# else exit 1. The macOS agent sandbox denies ps ("Operation not permitted"); CI's Linux runner allows it. Behavioural, decided by the host.
set -u
out=$(ps -o ppid= -p $$ 2>/dev/null) || { echo "host-probe: ps cannot read the process table here" >&2; exit 1; }
[ -n "${out//[[:space:]]/}" ] || { echo "host-probe: ps printed no parent pid" >&2; exit 1; }
exit 0
