# migrations/

Forward-only, numbered `NNNN_snake_name.json`, contiguous from 0001, applied by `bootstrap/migrate.py` as the `migrator` user.
One file = `{"description", "ops": [{"method","path","body"|"body_file","ignore_error_types"}]}`; `body_file` points into `schemas/`
and is part of the checksum. Files are IMMUTABLE once applied: edit one and the runner exits 4 (checksum drift); change schema with a NEW file.

**Nothing here is transactional.** OpenSearch has no multi-request transaction, so a file with two ops that fails on the second
leaves the first applied. The runner records `started` in the ledger index `os_migrations` BEFORE the first op and `applied` after
the last, so a half-failed file shows as DIRTY and the next run refuses to go on (exit 6). Every op must therefore be idempotent
(PUT of a template, policy, alias or repository; an index create that ignores `resource_already_exists_exception`), after which
`--retry-dirty` re-runs the file. Look at the cluster first: the failed op's error is on the runner's stderr.

Concurrency: a lock document (`op_type=create`, so one winner) guards the whole run; a second migrator exits 3 (or waits with
`--lock-wait`). A crashed run leaves the lock: `--unlock`. Refusals before anything runs: any op outside the allowlist (component/index
templates, ISM policies, `app-*` index creates, `_aliases`, snapshot repositories), any path naming the ledger, a system index or a
wildcard. DELETE of an index exists only as `destructive: true` + `guard.max_docs` + the `--destructive` flag, and is refused when the
live document count is above the guard. The migrator role cannot drop the ledger index and cannot touch security or cluster settings.

An ISM policy or template update is a new migration with the same PUT (the runner adds `if_seq_no`/`if_primary_term` for policies).
Existing indices keep the mappings they were created with: a mapping change that is not additive needs a new index version and a reindex
behind the write alias (alias switch, `0007_...` shows the atomic `_aliases` form), never an in-place edit.

## What a migration may do (an ALLOWLIST of operation kinds, `bootstrap/migrate.py` KINDS)
Paths are matched on the parsed path and refused outright when they contain percent-encoding, a query string, `//`, a trailing slash, dot segments, a comma,
a wildcard or `_all`; the method must be an exact upper-case `PUT`/`POST`/`DELETE`. Kinds: create/replace a component template (mappings `dynamic: strict`), an index
template (`app-*` patterns), an ISM policy (`app-*` templates), a filesystem snapshot repository under the snapshots path; create an `app-*` index (aliases only in
the body); `_aliases` add/remove (never `remove_index`; a trailing `*` only on add); `PUT /app-x/_mapping` that only ADDS fields (a retype of an existing field is refused);
`PUT /app-x/_settings` with allowlisted keys; local `_reindex` between two concrete `app-*` indices (no `remote`, no query); `DELETE /app-x`.
Refused in a migration, always: `_close`, `_delete_by_query`, `_update_by_query`, `_forcemerge`, snapshot delete, any security API call, any `_cluster/settings` write.
Only with `destructive: true`, `guard.max_docs` and the `--destructive` flag, and only when the live document count is within the guard: `DELETE /app-x`, a settings change that
lowers `number_of_replicas`, a template/policy replace that lowers replicas, drops or retypes a mapped field or shortens ISM retention, and a `_reindex` whose destination exists.
These live checks run BEFORE the ledger says `started`, so a refusal leaves nothing dirty. The migrator role holds only what these kinds need (`conf/permissions.json`).
