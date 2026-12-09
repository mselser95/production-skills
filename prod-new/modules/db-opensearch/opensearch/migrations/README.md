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

## The exact grammar (one parse site: `bootstrap/classify.py` + `conf/migration-limits.json`; the runner and `scripts/opensearch-check.sh` both call `migrate.list_files`, `migrate.load`, `migrate.validate`)
- **Directory**: only `NNNN_snake.json` (ASCII digits, lower-case `.json`, contiguous from 0001, regular files, no symlink) and `README.md`. Any other entry (`.JSON`, a dotfile, `.bak`, a directory, Arabic-Indic digits) is a refusal (exit 2), not something silently skipped. An empty or mistyped `--dir` is exit 2, never a green run.
- **File**: strict UTF-8 JSON, at most 1 MiB and 32 levels deep, at most 50 ops; a duplicate key, `NaN`/`Infinity`, an overflowing float, an integer over 40 digits, a BOM or UTF-16 is refused. An op has `method`, `path`, ONE of `body` / `body_file` (a string naming an existing `.json` inside the unit), optionally `ignore_error_types` (only `resource_already_exists_exception`).
- **Paths** (exact, no encoding, no query, no `..`, no `//`, no trailing `/`, no comma, no wildcard, no `_all`): `PUT /_component_template/<pinned name>`, `PUT /_index_template/<pinned name>`, `PUT /_plugins/_ism/policies/<pinned name>`, `PUT /app-<name>`, `POST /_aliases`, `PUT /app-<name>/_mapping`, `PUT /app-<name>/_settings`, `POST /_reindex`, `PUT /_snapshot/<name>`, `POST /_plugins/_ism/add/app-<name>`, `DELETE /app-<name>` (destructive lane, **no body**).
- **Analysis settings** are a grammar, not a prefix: `index.analysis.(analyzer|normalizer).<name>.type = custom`, `.tokenizer` (analyzers only) from `analysis.tokenizers`, `.filter` a list from `analysis.filters`. A filter / char_filter / tokenizer DEFINITION (the only place `synonyms_path`, `stopwords_path`, a script or a regex can live) cannot be written.
- **ISM**: states carry `name`, `actions`, `transitions`; an action is exactly one of `rollover` (`copy_alias`, `min_doc_count`, `min_index_age`, `min_primary_shard_size`, `min_size`), `read_only {}`, `delete {}` plus optional `retry {count, backoff, delay}` / `timeout`; a transition is `state_name` + `conditions` over `min_doc_count`, `min_index_age`, `min_size`.
- **The reply is checked, not only the status**: a 2xx whose body says `acknowledged: false`, `shards_acknowledged: false`, `errors: true`, `timed_out: true`, `failures: [...]`, failed shards, or is not a JSON object leaves the file DIRTY (exit 1). A classification read answered with anything but 200 or 404 (a 500, a 403, a proxy page) is exit 1 before the ledger says `started`: an unanswered read is never "absent". A connection error mid-run is exit 1 with the outcome named UNKNOWN. Redirects are never followed and no environment proxy is used (`osclient.py`), so the credential goes to the one host named.
- **Ledger vs directory**: a ledger row with no file, a row whose name is not the file at that number, a status that is not `started`/`applied`, or a ledger larger than the one page read is exit 4 / 1: the cluster and the directory must tell one story.

## What this does not catch
Nothing here was run against a server. The grammar is the safety; it does not prove the cluster accepts what it allows. Not caught: a semantically wrong but allowed change (a wrong analyzer for a field), index-time cost of an allowed analyzer, the `_meta` free text, `compress` / `max_snapshot_bytes_per_sec` values of a snapshot repository, a second writer that bypasses the runner (the lock is a document, not a fence), and whether the filter / tokenizer names in `analysis` exist in the pinned OpenSearch image (checked by the first apply, not statically). An uncertain write (a timeout during a long `_reindex`) leaves the file DIRTY; the runner never retries it, an operator reads the cluster and runs `--retry-dirty`.

### Client bounds, answer shapes and the lock (follow-ups)
- **One request is bounded twice** (`conf/migration-limits.json` `http`, pinned by the check): the body is read in chunks and refused over `max_response_bytes`, and a watchdog on a monotonic clock shuts the socket after `request_deadline_seconds` (the socket timeout alone never fires on a server that sends one byte per interval, in the headers or the body). Either refusal is an `OSError`: for a write the outcome is UNKNOWN, the file stays DIRTY (exit 1) and the request is never re-sent (only a refused CONNECTION is retried).
- **Every answer the runner reads a value from is shape-checked** (`shape`): a malformed ledger page, `_count`, ISM `_seq_no`/`_primary_term` or lock answer is `Unreadable` (exit 1, nothing written for a read; DIRTY for a write). A truncated body (`IncompleteRead`) and any other `http.client.HTTPException` are handled like an `OSError`: exit 1, never a traceback.
- **Success is typed**: `acknowledged` (and `shards_acknowledged` for an index create) must be the JSON boolean `true` on the kinds that promise it; `errors`/`timed_out` present must be `false`, `failures` `[]` or `false`, `_shards` an object with an integer `failed` of 0; a reindex must answer `failures: []` and `timed_out: false`.
- **The lock is owned**: the create returns `_seq_no`/`_primary_term`; the release deletes with `if_seq_no`/`if_primary_term`. A 409/404 means the lock was not ours any more (an `--unlock` plus another runner): it is left alone, reported, and the run exits non-zero. A failing release never replaces the first failure's exit code (4, 5, 6 ...): it is appended to the message.
- `migration` files and `body_file`s are `stat`ed against the size ceiling BEFORE they are read.

### Not caught (follow-ups)
- A security plugin that answers **404** for an object it hides from the migrator would be read as "absent" by the live classification reads (only 200 and 404 are answers); the pinned plugin normally answers 403 for a forbidden object, which stops the run (exit 1). Not verified against the pinned image.
- `--unlock` is unconditional by design (the operator's tool); the owned release only protects the runner's own `finally`.
