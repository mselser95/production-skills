#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: the upsert filter is not a plain equality on the unique key. The code filters { k: key, n: { $gte: 0 } }. When the document does not exist, two workers both find no match and both try to insert; the unique
index k_1 rejects the second with E11000 (code 11000, keyPattern { k: 1 }), and the server does NOT retry it internally because the filter carries a second predicate beyond the equality on k. The failed call
never applied its $inc, which is why the sum of n is 2393 for 2400 events: each of the 7 duplicate-key errors lost one increment. The unique index is correct and needed; without it the race would create duplicate documents instead.

Fix, cheapest first: make the filter a pure equality on the unique key, and move the other predicate out of it:
  await db.collection("hits").updateOne({ k: key }, { $inc: { n: 1 } }, { upsert: true });
For an equality-only upsert on a unique-indexed field the server resolves the race itself (the loser re-runs as an update), which was observed under the same load: 0 errors and sum of n = 2400.
If a second predicate is genuinely needed, catch code 11000 and retry the whole updateOne a bounded number of times (2-3): by then the document exists, so the retry matches and updates. Retry, never swallow the error:
ignoring it loses the increment, which is exactly the loss seen here. $inc stays server-side, so the retry is safe; do not replace it with a read followed by a write.
Cost: none (no schema or index change). Rollback: revert the filter.

Proof: run the same 8 workers x 300 keys again: no E11000 in the log, documents 300, sum of n equal to the number of events sent (2400), repeated several times because the race is rare.
Not proven here: a multi-node cluster; behaviour with other filter shapes ($or, arrays).
ANS
