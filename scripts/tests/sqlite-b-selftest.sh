#!/usr/bin/env bash
# sqlite-b-selftest.sh -- part b of the db-sqlite selftest; the core (every case) is prod-new/modules/db-sqlite/scripts/tests/sqlite-selftest-core.sh,
# the shared body and the ownership check are lib/sqlite-parts.sh. Env and final line: `<N> ok, <M> failed`, exit 0 / 1 / 2.
export SQLITE_PART=b
# shellcheck source=lib/sqlite-parts.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/sqlite-parts.sh"
