#!/usr/bin/env bash
# db-observability-c-selftest.sh -- part c of the db-observability suite: the scrape test against the fake docker. Every case, helper and the part -> sections map is in
# lib/db-observability-common.sh (sections the part does not own are skipped; the case count over a..f equals the one file's).
# Env, final line and exit status are the suite's: `N ok, M failed[, K skipped]`; 0 / 1 / 2. The run is hermetic (no Docker, no network).
DBOBS_PART="c" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/db-observability-common.sh" "$@"
