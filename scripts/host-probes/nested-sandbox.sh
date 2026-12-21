#!/usr/bin/env bash
# Host probe `nested-sandbox`: exit 0 when a selftest that wraps shells in the OS sandbox can do so here. On macOS that is `sandbox-exec` actually applying a
# profile (it cannot inside another sandbox: "sandbox_apply: Operation not permitted"); where /usr/bin/sandbox-exec does not exist (Linux: bwrap/unshare) the
# harness picks its own backend, so this probe is capable. Else exit 1. Decided by the host.
set -u
[ -x /usr/bin/sandbox-exec ] || exit 0
/usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1 && exit 0
echo "host-probe: sandbox-exec cannot apply a profile here (already sandboxed)" >&2; exit 1
