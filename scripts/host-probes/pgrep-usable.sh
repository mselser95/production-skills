#!/usr/bin/env bash
# Host probe `pgrep-usable`: exit 0 when THIS process can query the process table with `pgrep -P <pid>` (exit 0 = matches, 1 = none; anything else, 3 on
# macOS "Cannot get process list", is an error), else exit 1. The macOS agent sandbox denies it; CI's Linux runner allows it. Decided by the host.
set -u
pgrep -P $$ >/dev/null 2>&1; rc=$?
[ "$rc" -le 1 ] && exit 0
echo "host-probe: pgrep cannot read the process table here (rc=$rc)" >&2; exit 1
