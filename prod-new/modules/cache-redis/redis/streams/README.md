# Durable work queue on Valkey Streams (overlay of cache-redis)

An OPTIONAL overlay. The module's cache (`../compose.yml`) has no persistence and evicts; a queue must
do neither. So this is a SEPARATE instance (own container, own named volume, own ACL file, `noeviction`,
AOF on) from the same pinned image, started with its own compose file. It adds nothing to the cache
unless you start it.

| Path | What it is |
|---|---|
| `compose.streams.yml`, `compose.streams-observability.yml` | the persistent instance; the exporter with `--check-single-streams` |
| `conf/valkey-streams.conf`, `expected-config.txt` | the profile and its declared effective values |
| `conf/streams.acl.example`, `bootstrap/gen-streams-acl.sh` | producer / consumer / deadletter / janitor / monitor / admin; renders `../secrets/streams.acl` (hashes only) |
| `client/streamq.py` | reference client: Producer, Consumer (claim, dead letter, dedup), Janitor (MINID trim, safe deregister, versioned sweep library, `SweepMetrics`) |
| `client/live_cases.py`, `client/mutants.py` | the adversarial cases and the behaviour mutants |
| `observability/` | required metrics (`required-metrics.txt` from the exporter, `required-metrics-janitor.txt` from the janitor's own `SweepMetrics`: alerts StreamsSweepStale and StreamsSweepJanitorDown, the latter on `up{job="streams-janitor"}` for a janitor that died while others keep reporting), `RUNBOOK.md`; the alert rules and their promtool cases are `../observability/alerts/streams.rules.yml` and `streams.rules.test.yml`, beside the cache's own (so the repo-wide rules test finds the unit's prometheus pin) |
| `CLIENT.md` | the contract per step: commands, guarantees, degraded modes |
| `../../scripts/cache-streams-live.sh` | the live lane (default, `--durability`, `--mutants`) |

```
bash ../bootstrap/tls-init.sh && bash bootstrap/gen-streams-acl.sh          # test certs and streams.acl
docker compose -p streams -f compose.streams.yml up -d                       # add -f compose.streams-observability.yml for the exporter
```

## Guarantees (at-least-once; no exactly-once)

Delivery is at-least-once: an entry stays pending until XACKed and is redelivered after a crash.
Exactly-once is not offered; effects are made idempotent by the entry's `idem` key (dedup in the consumer).
Order holds per stream for first delivery only. Details and degraded modes: `CLIENT.md`.

## Trim policy

The janitor trims by MINID below `min(last-delivered, oldest pending)` over all groups. Blind MAXLEN is never
used because it deletes unacknowledged entries; the live lane shows both: the janitor keeps every unacked and
undelivered entry, and a blind `XTRIM MAXLEN 3` deleted 7 delivered-and-unacked ones (control). The cost is
that one stuck entry holds the whole stream behind it (alert StreamsPendingStuck); the producer sees `OOM` at
maxmemory instead of silent loss.

## Security (read this)

XADD takes `MAXLEN`/`MINID`, and an ACL cannot grant the append without the trim. Observed on the pinned server:
a user with `+xadd` on `q:*` runs `XADD q:x MAXLEN 0 * a b` and every entry, delivered-and-unacknowledged ones
included, is gone. A function gate does not close it: a function granted with `+fcall|q_append` and no `+xadd`
fails (`ACL failure in script: User ... has no permissions to run the 'xadd' command`), because commands inside a
function run under the CALLER's ACL; so the function needs `+xadd` and the caller keeps the raw command.
What is shipped instead: **the producer credential is a writer of the whole stream and can delete the queue; treat it
as such** (a leaked producer secret loses work, it does not read it). The consumer holds NO append at all (live: its
`XADD`, with or without MAXLEN, is refused); its dead letters go through a second connection as the `deadletter` user, which
has `XADD` on `dlq:*` only and can wipe the dead letters. The janitor trims but cannot append. Proven live
(`acl` case, including the producer MAXLEN 0 residual shown as PASS of the destruction).

Inherent to consumer groups, and not something this module can close: (a) `+xreadgroup` allows `NOACK`, which silently
drops at-least-once (the shipped client never sends it; a static rule forbids it in the client source); (b) a consumer can `XACK` ids it never
processed, removing them from every pending list; (c) a consumer can steal any idle entry (`XAUTOCLAIM` with min-idle 0) and run it.
A consumer credential is a trusted worker of its whole stream. Also: a producer's raw `XADD` creates a stream with no group, which
the janitor never trims (zero groups: nothing known consumed) and the StreamsNoGroup alert reports; `NOMKSTREAM` is a client property,
not an ACL one.

## Durability (what a crash loses)

| Setting | Process crash (`kill -9`) | Host crash or power loss | Cost |
|---|---|---|---|
| `appendfsync everysec` (shipped) | no acknowledged write lost (proven) | up to about 1 s of acknowledged XADD/XACK, about 2 s if an fsync stalls | none noticeable |
| `appendfsync always` | no acknowledged write lost (proven) | none, if the disk honours fsync | one fsync per write batch |
| AOF off (control) | everything since the last snapshot lost (proven: 200 of 200) | same | the cache profile |

A `kill -9` of the server does not distinguish `everysec` from `always`: the bytes are already in the OS page
cache. The difference only shows on a host crash, which the lane does NOT simulate.
Replication is asynchronous: an acknowledged write that never reached the replica is lost on failover;
`WAIT <replicas> <ms>` narrows the window (it blocks until N replicas acknowledged) and does not remove it
(the primary can fail between the write and the WAIT, and a replica that acknowledged can still be the one
not promoted). Documented here, not run.

## Observability

The pinned exporter (v1.99.0) with `--check-single-streams=q:jobs,dlq:jobs` exposes `redis_stream_length`,
`redis_stream_group_lag`, `redis_stream_group_messages_pending`, per-consumer pending and idle seconds
(live scrape, `observability/required-metrics.txt`); lag is exposed, so no sidecar probe is shipped. The streams you
serve are declared in ONE file, `observability/expected-streams.txt`: `bootstrap/render-expected-streams.sh --write` renders the
absent-stream alert from it, and `scripts/cache-check.sh` fails if the alert, the file or the exporter's
`--check-single-streams` flag in the compose file disagree (a fixed list: the exporter never SCANs keys). Alerts in
`../observability/alerts/`, each with a firing and a quiet promtool case and a RUNBOOK section. "No live consumer" reads the
SMALLEST consumer idle time of a group (dead names stay registered until the janitor's `sweep_consumers` removes them, so the
registered count alone never reaches zero); a group whose lag the server cannot compute loses its lag series and is reported by
StreamsLagUnknown (verified in the live scrape).

## Proofs

`scripts/cache-streams-live.sh` (about 55 s), `--durability` (about 40 s), `--mutants [name-regex]` (two halves, about 60 s and 45 s):
redelivery after min-idle, exactly one dead letter after the cap, no double holding, trim safety plus the
blind-MAXLEN control, role denials with controls, dedup, deregistration with the DELCONSUMER control, the consumer sweep (dead
names removed, pending held, the recheck, the reported residual), the claim page bound, the dead-letter crash and its reader dedup, the
janitor-versus-delivery stress, OOM backpressure, `kill -9` under everysec / always / AOF off, scrape contract (including the lag series
dropped after an XDEL), promtool; thirty-one mutants (twenty-eight behaviour mutants of the client and two of the sweep function in `client/mutants.py`, each applied exactly once outside comments; the last, the ACL one, is applied at run time by the lane with `ACL SETUSER producer +xdel` and is not in `mutants.py`), each RED with its case, and the unmutated control green. Split the mutants with the name regex (for example `'^(claim-w|claim-unb|claim-cursor|sweep|fn-|dlq-reader)'` and its complement plus `acl`).
The static rules are in `scripts/cache-check.sh` section `streams` (`CACHE_CHECK_ONLY=streams`).

## Not done / Not proven

- Host crash / power loss is not simulated: the `everysec` loss window (about 1 s) and the `always` zero are stated
  from the documented behaviour, not proven here. `kill -9` of the process is proven.
- Replication, `WAIT` and failover are documented, not run. No replica is shipped; Sentinel/cluster are out of scope.
- Ownership re-check and XACK are two commands: a claim between them still runs a handler twice (CLIENT.md; the effect store's uniqueness is the protection).
- The exporter exposes no oldest-pending age; StreamsPendingStuck uses pending-flat plus deliveries-flat. A sharp-drop alert was replaced by the invariant StreamsEntriesLost (length < undelivered + pending), which detects deletion of work, not of already-consumed entries.
- No exactly-once. A dead letter can be written twice after a crash between its XADD and the XACK of the original; the dead-letter
  READER dedups by (`orig_stream`, `group`, `orig_id`) (`streamq.dead_letters`, `dlqcrash` live case). The writer cannot: its roles read nothing on `dlq:*`.
- The janitor's MINID rule is stress-tested (`stress` live case: 20 short iterations of concurrent producers, consumers and
  the trim, never an unacknowledged entry trimmed) and argued for the read order (CLIENT.md). It is a bounded random test:
  it can miss a rarer interleaving, and a mutant that reads the bound in the unsafe order turns it RED.
- The consumer sweep deletes through a server function that checks pending and idle atomically (no client-side window; proven by the
  `sweep` case and the `sweepstress` case, which on the previous client-side version lost 2 delivered entries in one of three runs). It
  needs the library loaded once as admin (`FUNCTION LOAD REPLACE`; persisted in the AOF, proven across `kill -9`); a missing, unversioned or foreign-version library is detected before every sweep (`FCALL streamguards_version 0`, the `libver` case) and is replaced through an operator-side `library_loader` (atomic `FUNCTION LOAD REPLACE`; 16 parallel loaders proven) or raises `LibraryError` and deletes nothing. The janitor credential cannot load, so a janitor with no loader needs an operator to load the library. Proven on one server; a replica failover is NOT run here. A deletion by hand, or by the janitor credential directly, can still discard pending records: RUNBOOK, "A consumer was deleted with pending entries".
- StreamsSweepStale reads series the janitor renders itself (`SweepMetrics.render()`); this module ships no HTTP endpoint, textfile writer or
  scrape job for them: the host process serves the text and a scrape job named `streams-janitor` must exist (otherwise the `absent()` leg fires, by design). A janitor whose target was removed from the scrape configuration raises nothing (StreamsSweepJanitorDown reads `up`).
  Proven: a real failing sweep (library deleted on the server) leaves the timestamp and counts a failure, the next real sweep moves it, `promtool check metrics`
  accepts the text, and the rule fires/stays quiet on synthetic series in promtool. NOT run: a Prometheus scraping a janitor, the alert end to end. The 2 h bound is a convention.
- A group created AFTER trimming with id `0` sees only what is left; the janitor knows only existing groups.
- `XDEL` is never used, so lag stays valid; an operator XDEL makes the server report lag as nil and the exporter drops the lag series:
  StreamsLagUnknown reports that, the lag-based alerts are blind for that group meanwhile (RUNBOOK).
- The "no live consumer" alert counts a single worker inside one handler for over 5 minutes as not live (its idle does not reset mid-handler).
- The ACL cannot split MAXLEN from the append (see Security): the producer can delete the queue, the `deadletter` user the dead letters, and the janitor can trim blindly. Residual, not closed.
- One database, one slot: no cluster hash tags or multi-key rules. Memory, not disk, bounds the backlog (maxmemory).
- The ACL mutant is applied at run time (`ACL SETUSER`), the template mutations are proven by the selftest.
- Alert thresholds are conventions to tune. The instance alerts select `job="valkey-streams"`.
