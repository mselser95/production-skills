#!/usr/bin/env bash
# Fails when any direct or transitive package has a known vulnerability, or when the audit itself cannot run.
set -euo pipefail
out="$(dotnet list Svc.slnx package --vulnerable --include-transitive 2>&1)" || { echo "$out"; echo "audit: dotnet list failed" >&2; exit 1; }
echo "$out" | tail -n 5
if grep -q 'has the following vulnerable packages' <<<"$out"; then echo "audit: vulnerable packages found" >&2; exit 1; fi
if ! grep -q 'no vulnerable packages' <<<"$out"; then echo "audit: the audit did not report a verdict" >&2; exit 1; fi
