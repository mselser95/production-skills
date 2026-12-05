#!/usr/bin/env bash
# db-observability-selftest.sh -- part a of the db-observability suite: the parity harness run, and the module's tree left unchanged. Every case, helper and the part -> sections map is in
# lib/db-observability-common.sh (sections the part does not own are skipped; the case count over a..f equals the one file's).
# The part is the letter in THIS file name (the common file reads $0, so no part file names a part by hand). Env, final line and exit status are the suite's: `N ok, M failed[, K skipped]`; 0 / 1 / 2. The run is hermetic (no Docker, no network).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/db-observability-common.sh"
