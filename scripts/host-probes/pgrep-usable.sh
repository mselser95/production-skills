#!/usr/bin/env bash
# Host probe `pgrep-usable`: exit 0 only when `pgrep -P <pid>` can SEE a child this probe just started (a sentinel `sleep`), else exit 1.
# An rc of 0 or 1 alone proves nothing: a blind lister (the macOS agent sandbox's "Cannot get process list" is rc 3, but a minimal container's or a
# stubbed pgrep answers rc 1 with no output) is indistinguishable from "no child" until it is asked about a child that certainly exists.
# CI's Linux runner passes; the macOS agent sandbox fails. Decided by the host.
set -u
me="$$"
sleep 300 & s=$!
out="$(pgrep -P "$me" 2>/dev/null)"; rc=$?
kill "$s" 2>/dev/null; wait "$s" 2>/dev/null
case $'\n'"$out"$'\n' in *$'\n'"$s"$'\n'*) exit 0 ;; esac
echo "host-probe: pgrep cannot list a live child here (rc=$rc)" >&2; exit 1
