#!/usr/bin/env bash
# monorepo-root-ci-c-selftest.sh -- part c of the monorepo-root-ci suite. The file that holds every case and helper is
# monorepo-root-ci-selftest.sh (part a); it SOURCES from here so that $0 names this file, and the part is derived from that name
# (lib/monorepo-root-ci-common.sh: which regions it owns). Env, final line and exit status are the suite's.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/monorepo-root-ci-selftest.sh"
