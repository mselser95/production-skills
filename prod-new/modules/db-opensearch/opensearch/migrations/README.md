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
