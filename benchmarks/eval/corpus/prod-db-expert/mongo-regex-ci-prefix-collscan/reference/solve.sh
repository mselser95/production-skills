#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: a case-insensitive regex cannot use tight index bounds. plan.txt: for /^jo/i the index bounds are ["", {}) plus the regex itself, so the IXSCAN visits every key of username_1: totalKeysExamined 3214665 for nReturned 20 (1350 ms), although docsExamined is only 20 because the regex is applied to the keys. The same query with /^jo/ (no i flag) has the bounds ["jo", "jp") and examines 20 keys in 2 ms. An index on username is ordered by exact bytes, so the i flag turns the anchored prefix into a full index scan.
Fix: search a folded copy of the field with a case-sensitive anchored regex. Store the lowercase value next to the original, index it, and query it:
  db.accounts.updateMany({}, [ { $set: { usernameLower: { $toLower: "$username" } } } ])   // backfill, in batches by _id range
  db.accounts.createIndex({ usernameLower: 1 })
  db.accounts.find({ usernameLower: /^jo/ }).limit(20)       // the application lowercases the typed prefix
The insert path, the rename path and the nightly import set usernameLower together with username.
Proof: re-run explain("executionStats") with the new query and compare: expect indexBounds ["jo", "jp"), totalKeysExamined about 20, nReturned 20 and a few milliseconds, against 3,214,665 keys and 1350 ms before.
Cost and rollback: a second string per document plus an index of about 140 MB, one more field to write in three code paths, and a backfill on 3.2M documents (run in batches). Roll back with db.accounts.dropIndex("usernameLower_1") and by serving the old query. Another index on username would not help, a collation index does not apply to a regex, and a text index matches words, not prefixes.
Not measured: the backfill time on production hardware.
ANS
