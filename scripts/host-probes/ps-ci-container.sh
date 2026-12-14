#!/usr/bin/env bash
# Host probe `ps-ci-container`: exit 0 when THIS process runs where the container-only selftests let themselves run: inside a container (/.dockerenv, the
# ps-ci image) or on a hosted GitHub runner (a throwaway VM, GITHUB_ACTIONS=true). Else exit 1: a developer host, where such a selftest refuses with
# exit 2 ("run it inside ps-ci:26.04") and cannot produce a stamp. Same condition the suite itself tests, decided by the host, never by the caller.
set -u
[ -e /.dockerenv ] && exit 0
[ "${GITHUB_ACTIONS:-}" = true ] && exit 0
echo "host-probe: not inside a container and not a hosted GitHub runner" >&2
exit 1
