#!/usr/bin/env bash
# mongo-a-selftest.sh -- part a of the db-mongo selftest; the core (every case) is prod-new/modules/db-mongo/scripts/tests/mongo-selftest-core.sh,
# the shared body and the ownership check are lib/mongo-parts.sh. Env and final line: `mongo-selftest: <N> ok (mutations RED of <T>)`, exit 0 / 1 / 2.
export MONGO_PART=a
# shellcheck source=lib/mongo-parts.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/mongo-parts.sh"
