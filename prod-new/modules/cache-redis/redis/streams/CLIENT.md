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
  after a crash between its XADD and the XACK of the original: dedup on `orig_id`.

## Producer (role `producer`: XADD only)

1. `XADD q:<name> NOMKSTREAM * idem <key> <field> <value> ...`. NOMKSTREAM: the stream and its group are
   provisioned by an operator (`XGROUP CREATE q:<name> <group> $ MKSTREAM` as admin), so a typo in a name
   creates nothing and a nil reply is an error.
2. `idem` is a key the PRODUCER chooses, stable across its own retries (a business id, never a random one
   per attempt). A retry after a lost reply may add a second entry; the consumer absorbs it.
3. The producer NEVER trims (no MAXLEN, no MINID). Trimming by length drops unacknowledged entries.
   Backpressure is `OOM`, not data loss.

## Consumer (role `consumer`: XREADGROUP, XACK, XAUTOCLAIM, XPENDING; NO append)

Each consumer has a stable name per process (`host-pid`) and loops:

1. At start-up only: `XREADGROUP GROUP <g> <name> STREAMS q:<name> 0` (its own pending from a previous
   incarnation). It counts as a delivery. Not part of the loop: re-reading `0` each round would retry a
   failing entry with no delay.
2. `XAUTOCLAIM q:<name> <g> <name> <min-idle-ms> 0-0 COUNT n`: entries idle at least `min-idle`, whoever
   owns them (crashed consumers, and this consumer's own failed ones: min-idle IS the retry delay). Choose
   min-idle above the longest legitimate handler time, or a slow consumer's entry is stolen and run twice.
3. `XREADGROUP GROUP <g> <name> COUNT n [BLOCK ms] STREAMS q:<name> >` for new entries.
4. For each entry: `XPENDING q:<name> <g> <id> <id> 1` gives the delivery count. Above the cap (default
   3): dead-letter. Else if `idem` is already in the effect store: XACK and skip. Else run the handler; on
   success XACK AFTER the effect (never before: a crash between would lose the work); on failure leave it
   pending, and at the cap dead-letter right away.
5. Dead-letter, on a SECOND connection as the `deadletter` user (the consumer role has no XADD): `XADD dlq:<name> * orig_id <id> orig_stream <s> group <g> reason <text> deliveries <n>
   orig.<field> <value> ...` then XACK the original. A poison entry therefore never blocks the group: the
   entries behind it are read in the same round.
6. Stopping: finish or leave pending; a pending entry is claimed by the others after min-idle. Do not
   call `XGROUP DELCONSUMER` (the consumer role cannot).

## Janitor (role `janitor`: trim and deregister, nothing else)

- Trim `XTRIM q:<name> MINID <bound>` where `bound` is the smaller of, over every group, the
  `last-delivered-id` (XINFO GROUPS) and the oldest pending id (XPENDING summary). Read the group state
  FIRST, the pending summary second: a delivery in between has an id above what was read, so the bound can
  only be too low, never too high. Never `MAXLEN`: it deletes by count and takes unacknowledged entries.
  A group that has read nothing holds the whole stream. Exact trim (`=`, the default) is used;
  `~` is cheaper and only ever trims less.
- A consumer name that is gone: first make sure it holds no pending entries (XINFO CONSUMERS); a live
  consumer claims them with XAUTOCLAIM; only then `XGROUP DELCONSUMER`, which DISCARDS the consumer's
  pending records (they are never redelivered).
- ACL cannot tell MAXLEN from MINID: a janitor credential could still trim blindly. That is residual risk
  of the janitor role, bounded by it having no XADD, XDEL or read of entries.

## Operator

`XGROUP CREATE`, re-enqueue of dead letters, `XDEL` of a handled dead letter: `admin` only, from the host.

## Roles

`conf/streams.acl.example`: command allowlists per role, key prefixes `q:*` / `dlq:*`. Denied by the
server and proven live: producer (XDEL, XTRIM, DEL, XRANGE, XREADGROUP, other prefixes), consumer (XADD of any form, XDEL,
XTRIM, DEL, XGROUP, other prefixes), janitor (XADD, XACK, XDEL, XREADGROUP, XAUTOCLAIM, the dlq prefix).
The consumer holds no XADD, so it can neither forge work nor `XADD ... MAXLEN 0` the queue (live: refused). The
`deadletter` user (XADD on `dlq:*` only) can wipe `dlq:*`. The producer can `XADD q:x MAXLEN 0 ...` and delete every
unacknowledged entry: see README, Security.
