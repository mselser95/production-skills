# Work queue client contract (Valkey Streams, consumer groups)

What a service must do to use this queue correctly. The reference implementation is
`client/streamq.py` (stdlib, RESP over TLS); every step below is exercised against a real server by
`scripts/cache-streams-live.sh`. Streams are `q:<name>`, dead letters `dlq:<name>`.

## What is guaranteed, and what is not

- **at-least-once.** An entry is delivered to a group until some consumer XACKs it. A consumer that
  crashes after its effect and before XACK sees the entry again. **There is no exactly-once.** Make the
  effect idempotent with the entry's `idem` field (below).
- **Ordering** holds per stream, in id order, for FIRST delivery only. A redelivered entry arrives later
  than entries added after it, and may arrive at a different consumer. Do not rely on order across
  retries or across consumers; carry a version or sequence in the payload if the effect needs one.
- **Loss.** An acknowledged XADD survives a process crash (AOF). After a HOST crash `everysec` can lose
  about 1 s of acknowledged XADD and XACK; `always` loses none (README, Durability). A failover to an
  asynchronous replica can lose acknowledged writes; `WAIT` narrows it and does not remove it.
- **Degraded modes.** At maxmemory XADD answers `OOM` (noeviction): retry with backoff, same `idem`. If
  nothing runs the claim loop, a crashed consumer's entries wait. A dead letter can be written twice
  after a crash between its XADD and the XACK of the original: the reader dedups on (`orig_stream`, `group`, `orig_id`), see Janitor below.

## Producer (role `producer`: XADD only)

1. `XADD q:<name> NOMKSTREAM * idem <key> <field> <value> ...`. NOMKSTREAM: the stream and its group are
   provisioned by an operator (`XGROUP CREATE q:<name> <group> $ MKSTREAM` as admin), so a typo in a name
   creates nothing and a nil reply is an error.
2. `idem` is a key the PRODUCER chooses, stable across its own retries (a business id, never a random one
   per attempt). A retry after a lost reply may add a second entry; the consumer absorbs it.
3. The producer NEVER trims (no MAXLEN, no MINID). Trimming by length drops unacknowledged entries.
   Backpressure is `OOM`, not data loss.

## Consumer (role `consumer`: XREADGROUP, XACK, XAUTOCLAIM, XPENDING; NO append)

Each consumer has a name unique per process START (`consumer_name()`: `host-pid-random`) and loops. There is no
start-up re-read of "own pending": a restarted process has a new name and owns nothing, so what the previous
incarnation left comes back through the claim below, after min-idle.

1. `XAUTOCLAIM q:<name> <g> <name> <min-idle-ms> <cursor> COUNT n`: entries idle at least `min-idle`, whoever
   owns them (crashed consumers, and this consumer's own failed ones: min-idle IS the retry delay). It scans only about
   `n x 10` pending entries per call and returns a cursor: FOLLOW it until it returns `0-0`, or busy entries at the head of the pending
   list starve the idle ones behind them. **Sizing:** a batch of `COUNT` entries starts idling when it is DELIVERED and is handled one
   after another, so entry k can be claimed by another consumer while this one is still on entry k-1. Keep
   `min-idle > COUNT x the longest handler time`, or use `COUNT 1`. The client re-checks OWNERSHIP (`XPENDING` of that id: the owner must be
   this consumer) before the handler and again before XACK, and reports `lost` (no effect, no ack) or `lost-after-effect` (no ack: an XACK by a
   non-owner succeeds on this server and would drop the NEW owner's pending record). The check and the act are two commands: a claim in
   between still runs the handler twice, so the effect must be idempotent regardless. A call spends at most `max_claim_pages` (default
   10) XAUTOCLAIM calls: a huge pending list must not hold the loop while new entries wait. A call that finds nothing within its pages
   leaves the cursor and the next call resumes there (a find, or the end of the list, restarts from `0-0`).
2. `XREADGROUP GROUP <g> <name> COUNT n [BLOCK ms] STREAMS q:<name> >` for new entries.
3. For each entry: `XPENDING q:<name> <g> <id> <id> 1` gives the owner and the delivery count. Not the owner: skip. Above the cap (default
   3): dead-letter. Else if `idem` is already in the effect store: XACK and skip. Else run the handler; on
   success XACK AFTER the effect (never before: a crash between would lose the work); on failure leave it
   pending, and at the cap dead-letter right away.
4. Dead-letter, on a SECOND connection as the `deadletter` user (the consumer role has no XADD): `XADD dlq:<name> * orig_id <id> orig_stream <s> group <g> reason <text> deliveries <n>
   orig.<field> <value> ...` then XACK the original. A poison entry therefore never blocks the group: the
   entries behind it are read in the same round.
5. Never `NOACK` on XREADGROUP (it drops at-least-once: the entry is never pending, so never redelivered). The client does not send it.
6. Consumer name: UNIQUE per process start (`consumer_name()`: host-pid-random). A reused name inherits the old pending list and
   makes the janitor's check-then-delete lose fresh entries. The price is that every restart leaves a registered consumer
   record: the janitor's sweep (below) removes them, and a worker must poll at least once per sweep idle bound (an empty
   read counts) or its record can be swept while it waits (it is re-created by the next read; only an entry delivered inside
   the sweep's check-to-delete gap is lost, and the sweep reports it).
7. Stopping: finish or leave pending; a pending entry is claimed by the others after min-idle. Do not
   call `XGROUP DELCONSUMER` (the consumer role cannot).

## Dedup: where the record lives

The `idem` record lives in the CONSUMER'S OWN store (its database), never in the queue, and it must be written in the SAME transaction as
the effect (`INSERT ... ON CONFLICT DO NOTHING` plus the business write, or a unique key on the effect). The client's
check-then-act (`if idem in effects`) is only a fast path: it gives NO protection when two consumers run one entry at once (the
blocker above, a claim between check and act, a producer retry delivered to two consumers): only the effect store's uniqueness does.

## Janitor (role `janitor`: trim, sweep and deregister, nothing else)

- Trim `XTRIM q:<name> MINID <bound>` where `bound` is the smaller of, over every group, the
  `last-delivered-id` (XINFO GROUPS) and the oldest pending id (XPENDING summary). Read the group state
  FIRST, the pending summary second: a delivery in between has an id above what was read, so the bound can
  only be too low, never too high. Never `MAXLEN`: it deletes by count and takes unacknowledged entries.
  A group that has read nothing holds the whole stream. Exact trim (`=`, the default) is used;
  `~` is cheaper and only ever trims less.
- A zero-group stream is never trimmed (no group: nothing is known consumed); alert StreamsNoGroup reports it.
- A consumer name that is gone: first make sure it holds no pending entries (XINFO CONSUMERS); a live
  consumer claims them with XAUTOCLAIM; only then `XGROUP DELCONSUMER`, which DISCARDS the consumer's
  pending records (they are never redelivered). The check and the delete are two commands: with unique consumer names per start
  (step 6) nothing can add to a dead name in between; a name reused by a live process can lose entries (residual).
- **Sweep** `Janitor.sweep_consumers(stream, group, idle_ms)` (run it on the janitor's schedule; default idle bound one hour). For each
  name idle longer than the bound it calls the server function `sweep_consumer` (`conf/functions/streamguards.lua`), which re-reads that
  consumer's pending count and idle time and deletes it ONLY if pending is 0 and idle >= the bound, ATOMICALLY: a function runs to
  completion, so no delivery lands between the check and the `XGROUP DELCONSUMER` (a client-side check-then-delete had exactly that
  window and lost the entry for good: it sits below last-delivered, nothing returns it, the next trim removes it). A name with
  pending entries is `held` and kept until a live consumer claims them (min-idle); a later sweep removes the emptied name.
  The library is provisioned by an operator as `admin` (`FUNCTION LOAD REPLACE`, persisted in the AOF, proven to survive `kill -9`); there is
  no loader user or sidecar here (the cache instance has one). The library reports a version (`FCALL streamguards_version 0`, the janitor holds
  that grant); BEFORE it reads the consumer list the sweep compares it with `streamq.LIB_VERSION`. Absent (a fresh volume, a replica that never got it),
  unversioned (an older file) or another number: with `Janitor(..., library_loader=fn)` the sweep calls `fn` (an operator-side callable, e.g.
  `streamq.load_library(admin_conn, lua_text)`: one `FUNCTION LOAD REPLACE`, atomic, idempotent, safe in parallel; the janitor credential itself
  cannot load) and reads the version again; without a loader, or if it is still wrong, it raises `LibraryError` and deletes nothing. A library that
  vanishes between the check and the call is reloaded once and the call retried once; a load that fails surfaces from the sweep. A library of
  another version is never used, and one NEWER than the client's is never replaced (`LibraryError` naming both versions, nothing loaded): two client versions would otherwise undo each other for ever. Before this check a missing library was only noticed when some consumer was old enough to call it; with nothing
  to sweep the sweep returned an empty result. The sweep reports itself (`Janitor(..., metrics=SweepMetrics())`; `render()` is the exposition text for
  the host's /metrics): `streams_janitor_sweep_last_success_timestamp_seconds` moves on every completed sweep, `streams_janitor_sweep_failures_total`
  counts the ones that raised; alert StreamsSweepStale reads them. The janitor holds `+fcall|sweep_consumer` and `+fcall|streamguards_version` BY NAME and, because commands inside a function run under
  the caller's ACL, `+xinfo|consumers` and `+xgroup|delconsumer`; nothing else (proven live: other functions, FUNCTION LOAD/LIST/DELETE/FLUSH, EVAL denied).
  Floor: the bound is refused below 60 s and below 10 x the claim min-idle the janitor was built with (`Janitor(conn, claim_min_idle_ms=...)`;
  tests use the named `_unsafe_floor_override_for_tests`). A worker must POLL at least once per bound (an empty read counts) or it is swept while alive:
  harmless, its next read re-creates it. Residual: the janitor credential can still `XGROUP DELCONSUMER` directly (ACL cannot split it from the function).
- **Dead-letter reader.** A crash between the dead-letter XADD and the XACK of the original leaves the original pending, and it is
  dead-lettered AGAIN: one `orig_id` appears twice. Every entry carries `orig_id`, `orig_stream` and `group`; a reader dedups on
  that triple, first one wins (`streamq.dead_letters`, proven by the `dlqcrash` live case). The writer cannot dedup: the consumer
  and deadletter roles cannot read `dlq:*`.
- ACL cannot tell MAXLEN from MINID: a janitor credential could still trim blindly. That is residual risk
  of the janitor role, bounded by it having no XADD, XDEL or read of entries.

## Operator

`XGROUP CREATE`, re-enqueue of dead letters, `XDEL` of a handled dead letter: `admin` only, from the host.

## Roles

`conf/streams.acl.example`: command allowlists per role, key prefixes `q:*` / `dlq:*`. Denied by the
server and proven live: producer (XDEL, XTRIM, DEL, XRANGE, XREADGROUP, other prefixes), consumer (XADD of any form, XDEL,
XTRIM, DEL, XGROUP, other prefixes), janitor (XADD, XACK, XDEL, XREADGROUP, XAUTOCLAIM, the dlq prefix, and of XGROUP everything but DELCONSUMER: DESTROY, SETID, CREATE, CREATECONSUMER).
The consumer holds no XADD, so it can neither forge work nor `XADD ... MAXLEN 0` the queue (live: refused). The
`deadletter` user (XADD on `dlq:*` only) can wipe `dlq:*`. The producer can `XADD q:x MAXLEN 0 ...` and delete every
unacknowledged entry: see README, Security.
