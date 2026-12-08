"""patterns_check.py -- static check of the cache-patterns module's own files.

THREAT MODEL: a guard against honest drift (a pattern added without its contract or vectors, a vector nobody runs, a contract that
names a vector that is gone, a reference that grew a sleep). It is not a sandbox and does not defend against a contributor who
edits the check itself or writes a vector that passes for the wrong reason; the mutation tests (tests/mutants.py) and review
cover that. It reads files only: it does not run the reference. The module's behaviour is proven by the vector tests, not here.

Rules (each failure prints `FAIL <RULE>: <message>`):
  INDEX      patterns.tsv lists every pattern with a contract file and a vectors file; neither directory holds a file the table lacks
  CONTRACT   a contract has its four sections and names every vector id of its pattern; a contract whose guarantee needs an atomic
             store primitive (aside, write_through, negative, two_tier, stampede, guards) also has "## Store requirements" with the cache-redis sentence;
             a contract that has no cache-redis function to name (materialized_view, in_process) has the section with its own required statement
  CLAIMS     the (contract, claim, vector) table below: each claim a contract numbers (`1. [mv.a] ...`) is in the table and each table claim is
             in its contract; every vector of a table pattern is listed under exactly one claim and every listed vector exists; every claim
             has a vector and a mutant that a vector of THAT claim must catch (an orphan claim, an orphan vector or a missing mutant is red);
             every contract is in the table, and every numbered rule of a contract carries a claim id
  VECTORS    each vector file is schema-valid (the runner's own validator), belongs to its pattern, uses only its pattern's subjects
             and asserts something
  SUBJECT    every subject the table names is registered in ref/patterns.py with a class (there or in ref/http_cache.py) that has `_get`, and every registered subject
             is named by some pattern
  TESTS      every vector id appears in a test file; every mutant's `kills` names a real vector; every pattern has a mutant
  TIME       no vector uses a sleeping op; no reference or test file calls a sleep function
  HERMETIC   the reference imports no clock, random source, thread, process or network module
  SHADOW     no module or package under patterns/ref, patterns/tests or scripts has the name of a standard-library top-level module
             (a directory that is on sys.path would hide the real one: a `ref/http.py` broke `import urllib.request` run from ref/)
usage: patterns_check.py [--root DIR] [--only RULE]      Final line: `patterns-check: FAIL <N>`. Exit 0 clean, 1 a rule failed, 2 usage.
"""
import ast
import functools
import importlib.util
import json
import os
import re
import sys

sys.dont_write_bytecode = True
RULES = ("INDEX", "CONTRACT", "CLAIMS", "VECTORS", "SUBJECT", "TESTS", "TIME", "HERMETIC", "SHADOW")
SECTIONS = ("## Contract", "## Failure modes", "## Bound", "## Vectors")
# contracts whose guarantee needs an atomic compare-and-set from the store: they must say which primitive, per store
STORE_GUARDED = ("aside", "write_through", "negative", "two_tier", "stampede", "guards")
# each Store requirements section states what cache-redis provides: either "cache-redis provides `<function>`" (the function the contract
# relies on, which must be registered by cache-redis's cacheguards.lua when that module sits beside this one) or the explicit fallback
REDIS_PROVIDES = re.compile(r"cache-redis provides `([a-z_]+)`")
REDIS_NOT_PROVIDED = "cache-redis does not provide this: the race is bounded only by the TTL"
REDIS_FUNCTION_FOR = {"write_through": "put_if_newer"}   # every other store-guarded contract relies on the lease-guarded fill
REDIS_FUNCTION_DEFAULT = "fill_if_lease"
REDIS_FUNCTIONS_FILE = ("cache-redis", "redis", "conf", "functions", "cacheguards.lua")
# The (contract, claim, vector) table. A contract in this table numbers its rules with a claim id (`1. [mv.a] ...`); each claim is pinned by
# the vectors listed for it and must be killed by at least one mutant of tests/mutants.py whose `kills` is one of them.
# Every contract is in the table: a contract file with no row here is a finding (CLAIMS), and so is a numbered rule under its `## Contract` with no claim id.
CLAIMS_TABLE = [
    ("materialized_view", "mv.a", "materialized_view.visibility-lag-is-at-most-period-plus-duration"),
    ("materialized_view", "mv.a", "materialized_view.every-read-reports-its-as-of-watermark"),
    ("materialized_view", "mv.a", "materialized_view.an-open-transaction-holds-the-as-of-back"),
    ("materialized_view", "mv.b", "materialized_view.full-rebuild-swaps-whole-or-not-at-all"),
    ("materialized_view", "mv.b", "materialized_view.incremental-batch-becomes-visible-as-a-unit"),
    ("materialized_view", "mv.c", "materialized_view.late-commit-with-an-earlier-position-is-not-skipped"),
    ("materialized_view", "mv.c", "materialized_view.naive-cursor-loses-the-late-commit-until-a-full-rebuild"),
    ("materialized_view", "mv.c", "materialized_view.aborted-transaction-does-not-hold-the-watermark"),
    ("materialized_view", "mv.d", "materialized_view.replayed-older-change-does-not-regress-a-row"),
    ("materialized_view", "mv.d", "materialized_view.delete-keeps-a-tombstone-that-blocks-a-replayed-insert"),
    ("materialized_view", "mv.d", "materialized_view.a-delete-in-the-log-removes-the-row"),
    ("materialized_view", "mv.d", "materialized_view.a-redelivered-aggregate-delta-is-fenced-by-the-watermark"),
    ("materialized_view", "mv.e", "materialized_view.a-second-refresher-is-excluded-by-the-lock"),
    ("materialized_view", "mv.e", "materialized_view.monotonic-swap-discards-a-regressing-refresh"),
    ("materialized_view", "mv.e", "materialized_view.no-exclusion-regresses-the-watermark-and-loses-a-change"),
    ("materialized_view", "mv.f", "materialized_view.a-plain-read-does-not-see-the-readers-own-write"),
    ("materialized_view", "mv.f", "materialized_view.waiting-for-the-watermark-serves-the-write"),
    ("materialized_view", "mv.f", "materialized_view.a-timeout-falls-back-to-the-source"),
    ("materialized_view", "mv.f", "materialized_view.wait-returns-at-once-when-the-watermark-is-already-there"),
    ("materialized_view", "mv.f", "materialized_view.the-error-fallback-never-serves-a-stale-value"),
    ("materialized_view", "mv.g", "materialized_view.failed-refresh-keeps-the-previous-view-serving"),
    ("materialized_view", "mv.g", "materialized_view.metrics-report-age-last-success-rows-and-duration"),
    ("materialized_view", "mv.h", "materialized_view.sum-is-maintained-from-deltas-alone"),
    ("materialized_view", "mv.h", "materialized_view.deleting-the-current-minimum-forces-a-recompute"),
    ("materialized_view", "mv.h", "materialized_view.lowering-the-current-maximum-forces-a-recompute"),
    ("materialized_view", "mv.h", "materialized_view.an-improving-insert-needs-no-scan"),
    ("materialized_view", "mv.h", "materialized_view.a-distinct-count-cannot-be-adjusted-from-a-delta"),
    ("in_process", "ip.a", "in_process.least-recently-used-entry-is-evicted-first"),
    ("in_process", "ip.a", "in_process.a-weight-bound-evicts-until-the-total-fits"),
    ("in_process", "ip.a", "in_process.an-entry-heavier-than-the-bound-is-never-admitted"),
    ("in_process", "ip.a", "in_process.expired-entries-go-before-live-ones"),
    ("in_process", "ip.b", "in_process.expire-after-write-ignores-reads"),
    ("in_process", "ip.b", "in_process.expire-after-access-extends-on-every-read"),
    ("in_process", "ip.b", "in_process.expire-after-access-is-capped-by-an-absolute-age"),
    ("in_process", "ip.b", "in_process.expire-after-access-without-an-absolute-age-is-refused"),
    ("in_process", "ip.c", "in_process.concurrent-misses-run-the-loader-once"),
    ("in_process", "ip.c", "in_process.a-load-failure-reaches-every-waiter-and-is-not-cached"),
    ("in_process", "ip.c", "in_process.a-failure-is-cached-only-when-configured-and-bounded"),
    ("in_process", "ip.c", "in_process.a-slow-load-does-not-block-another-key"),
    ("in_process", "ip.c", "in_process.a-finished-load-for-one-key-leaves-the-other-pending"),
    ("in_process", "ip.d", "in_process.invalidation-does-not-cross-processes"),
    ("in_process", "ip.d", "in_process.a-lost-broadcast-is-bounded-by-the-ttl"),
    ("in_process", "ip.d", "in_process.a-delivered-broadcast-clears-the-peers"),
    ("in_process", "ip.e", "in_process.a-caller-that-mutates-its-result-cannot-change-the-cache"),
    ("in_process", "ip.e", "in_process.without-copying-a-mutation-leaks-into-the-cache"),
    ("in_process", "ip.f", "in_process.keys-are-normalised-before-lookup"),
    ("in_process", "ip.f", "in_process.an-over-long-key-bypasses-the-cache"),
    ("in_process", "ip.f", "in_process.absent-keys-cannot-evict-real-entries"),
    ("in_process", "ip.f", "in_process.negative-caching-without-a-bound-is-refused"),
    ("in_process", "ip.f", "in_process.an-unbounded-cache-is-refused"),
    ("in_process", "ip.g", "in_process.metrics-count-hits-misses-loads-and-evictions-by-cause"),
    ("in_process", "ip.g", "in_process.size-and-weight-gauges-follow-the-contents"),
    ("in_process", "ip.g", "in_process.a-failed-detached-load-refuses-nothing"),
    ("in_process", "ip.h", "in_process.invalidation-during-a-load-is-not-overwritten-by-its-result"),
    ("in_process", "ip.h", "in_process.a-write-during-a-load-is-not-overwritten-by-its-result"),
    ("in_process", "ip.h", "in_process.without-the-fence-the-stale-result-is-stored-until-the-ttl"),
    ("in_process", "ip.h", "in_process.a-load-that-overlaps-an-unrelated-invalidation-still-fills"),
    ("in_process", "ip.h", "in_process.no-fence-without-a-ttl-is-refused"),
    ("in_process", "ip.h", "in_process.a-caller-arriving-after-an-invalidation-does-not-join-the-old-load"),
    ("in_process", "ip.h", "in_process.a-detached-load-answers-its-waiters-and-stores-nothing"),
    ("in_process", "ip.h", "in_process.no-fence-state-outlives-the-load"),
    ("in_process", "ip.h", "in_process.invalidating-before-the-commit-lets-a-load-store-the-old-value"),
    ("in_process", "ip.h", "in_process.write-commits-then-invalidates"),
    ("in_process", "ip.h", "in_process.expiry-or-eviction-during-a-load-does-not-fence-it"),
    ("aside", "as.a", "aside.delete-after-commit-not-before"),
    ("aside", "as.b", "aside.write-deletes-never-sets"),
    ("aside", "as.b", "aside.racing-writers-never-leave-the-older-value"),
    ("aside", "as.c", "aside.stale-set-race-closed-by-lease"),
    ("aside", "as.c", "aside.stale-set-race-without-guard-leaves-stale-value"),
    ("aside", "as.c", "aside.second-reader-does-not-steal-the-lease"),
    ("aside", "as.c", "aside.dead-lease-holder-expires"),
    ("aside", "as.c", "aside.unguarded-stale-set-heals-at-ttl"),
    ("aside", "as.d", "aside.failed-commit-invalidates-nothing"),
    ("aside", "as.d", "aside.failed-delete-is-not-an-error"),
    ("aside", "as.e", "aside.miss-fills-then-hits"),
    ("aside", "as.e", "aside.lost-delete-heals-at-ttl"),
    ("aside", "as.f", "aside.store-outage-never-fails-a-read"),
    ("aside", "as.f", "aside.dropped-fill-is-not-an-error"),
    ("read_through", "rt.a", "read_through.loads-once-then-hits"),
    ("read_through", "rt.b", "read_through.loader-error-propagates-and-is-not-cached"),
    ("read_through", "rt.c", "read_through.notfound-is-not-cached-here"),
    ("read_through", "rt.d", "read_through.cache-outage-fails-open"),
    ("read_through", "rt.e", "read_through.unguarded-fill-race-bound-is-the-ttl"),
    ("write_through", "wt.a", "write_through.write-populates-cache"),
    ("write_through", "wt.a", "write_through.failed-commit-leaves-cache-untouched"),
    ("write_through", "wt.b", "write_through.older-version-never-replaces-newer"),
    ("write_through", "wt.b", "write_through.unguarded-put-bound-is-the-ttl"),
    ("write_through", "wt.b", "write_through.two-writers-whose-puts-arrive-out-of-order-keep-the-newer"),
    ("write_through", "wt.c", "write_through.a-tombstone-is-a-miss-and-the-reader-refills-over-it"),
    ("write_through", "wt.d", "write_through.cache-set-failure-deletes-the-old-value"),
    ("write_through", "wt.d", "write_through.tombstone-blocks-an-older-fill-after-the-repair"),
    ("write_through", "wt.d", "write_through.a-failed-repair-leaves-the-old-value-until-the-ttl"),
    ("write_through", "wt.e", "write_through.evicted-tombstone-lets-an-older-fill-win"),
    ("write_behind", "wb.a", "write_behind.queue-bound-rejects-with-backpressure"),
    ("write_behind", "wb.b", "write_behind.same-key-writes-coalesce"),
    ("write_behind", "wb.b", "write_behind.partial-flushes-keep-order-and-coalescing"),
    ("write_behind", "wb.c", "write_behind.not-flushed-before-the-interval"),
    ("write_behind", "wb.c", "write_behind.backlog-drains-one-batch-per-interval"),
    ("write_behind", "wb.c", "write_behind.big-tick-does-not-delay-the-drain"),
    ("write_behind", "wb.d", "write_behind.origin-failure-keeps-the-entry-for-the-next-flush"),
    ("write_behind", "wb.e", "write_behind.crash-loses-exactly-the-unflushed-writes"),
    ("write_behind", "wb.e", "write_behind.crash-at-the-bound-loses-the-remaining-backlog"),
    ("write_behind", "wb.f", "write_behind.read-sees-the-acknowledged-write"),
    ("write_behind", "wb.f", "write_behind.evicted-entry-reads-the-old-row-until-the-ttl"),
    ("ttl_jitter", "tj.a", "ttl_jitter.ttl-stays-inside-the-band"),
    ("ttl_jitter", "tj.a", "ttl_jitter.ttl-spreads-over-the-band"),
    ("ttl_jitter", "tj.a", "ttl_jitter.entries-written-together-do-not-expire-together"),
    ("ttl_jitter", "tj.a", "ttl_jitter.everything-is-gone-after-the-band"),
    ("ttl_jitter", "tj.a", "ttl_jitter.upper-edge-reaches-the-top"),
    ("ttl_jitter", "tj.b", "ttl_jitter.no-jitter-config-is-refused"),
    ("ttl_jitter", "tj.b", "ttl_jitter.jitter-above-the-band-is-refused"),
    ("ttl_jitter", "tj.b", "ttl_jitter.the-lower-fraction-edge-is-accepted"),
    ("ttl_jitter", "tj.b", "ttl_jitter.the-upper-fraction-edge-is-accepted"),
    ("ttl_jitter", "tj.c", "ttl_jitter.read-path-fill-uses-jitter"),
    ("ttl_jitter", "tj.d", "ttl_jitter.the-injected-source-decides-each-ttl"),
    ("stampede", "st.a", "stampede.single-flight-collapses-a-herd-to-one-load"),
    ("stampede", "st.a", "stampede.single-flight-then-hits"),
    ("stampede", "st.b", "stampede.single-flight-failure-is-shared-but-not-sticky"),
    ("stampede", "st.c", "stampede.lease-has-a-ttl-so-a-dead-winner-cannot-block"),
    ("stampede", "st.d", "stampede.write-voids-the-lease"),
    ("stampede", "st.e", "stampede.late-setter-with-a-voided-lease-is-refused"),
    ("stampede", "st.e", "stampede.late-setter-after-the-wait-cap-is-bounded-by-the-ttl"),
    ("stampede", "st.f", "stampede.lease-lets-one-process-load"),
    ("stampede", "st.f", "stampede.lease-loser-fails-open-after-the-cap"),
    ("stampede", "st.f", "stampede.lease-fails-open-when-the-lease-service-errors"),
    ("stampede", "st.g", "stampede.xfetch-does-not-refresh-far-from-expiry"),
    ("stampede", "st.g", "stampede.xfetch-refreshes-early-near-expiry"),
    ("stampede", "st.h", "stampede.xfetch-rand-zero-is-clamped"),
    ("stampede", "st.i", "stampede.xfetch-only-one-refresher-in-a-herd"),
    ("stampede", "st.i", "stampede.xfetch-failed-refresh-serves-the-cached-value"),
    ("swr", "sw.a", "swr.fresh-entry-is-served-without-the-origin"),
    ("swr", "sw.b", "swr.stale-entry-is-served-at-once-and-revalidated-once"),
    ("swr", "sw.c", "swr.no-load-happens-before-the-drain"),
    ("swr", "sw.h", "swr.after-the-drain-the-entry-is-fresh-again"),
    ("swr", "sw.d", "swr.revalidation-failure-keeps-the-entry"),
    ("swr", "sw.e", "swr.beyond-the-window-the-load-is-synchronous"),
    ("swr", "sw.f", "swr.stale-if-error-serves-within-the-bound"),
    ("swr", "sw.f", "swr.stale-if-error-never-serves-past-its-bound"),
    ("swr", "sw.f", "swr.outage-inside-a-longer-swr-window-serves-up-to-the-swr-bound"),
    ("swr", "sw.g", "swr.miss-with-origin-down-is-an-error"),
    ("negative", "ng.a", "negative.an-empty-value-is-data-not-absence"),
    ("negative", "ng.b", "negative.notfound-is-cached-under-its-own-ttl"),
    ("negative", "ng.b", "negative.negative-entry-expires-at-the-short-ttl"),
    ("negative", "ng.b", "negative.positive-entries-keep-the-long-ttl"),
    ("negative", "ng.c", "negative.create-clears-the-marker"),
    ("negative", "ng.c", "negative.create-racing-a-marker-write-is-refused"),
    ("negative", "ng.c", "negative.unguarded-marker-bound-is-the-negative-ttl"),
    ("negative", "ng.c", "negative.a-reader-told-the-lease-is-held-does-not-fill-a-marker"),
    ("negative", "ng.d", "negative.origin-error-is-not-not-found"),
    ("negative", "ng.d", "negative.store-error-is-never-cached-as-absence"),
    ("negative", "ng.d", "negative.store-error-on-a-missing-row-writes-no-marker"),
    ("two_tier", "tt.a", "two_tier.l1-is-bounded"),
    ("two_tier", "tt.b", "two_tier.l1-never-outlives-its-l2-entry"),
    ("two_tier", "tt.b", "two_tier.l1-longer-than-l2-is-refused"),
    ("two_tier", "tt.c", "two_tier.stale-l2-fill-is-refused-by-the-lease"),
    ("two_tier", "tt.c", "two_tier.unguarded-l2-fill-leaves-the-old-value-until-the-l2-ttl"),
    ("two_tier", "tt.c", "two_tier.a-reader-told-the-lease-is-held-fills-neither-tier"),
    ("two_tier", "tt.d", "two_tier.write-invalidates-every-l1-through-the-bus"),
    ("two_tier", "tt.d", "two_tier.writer-sees-its-own-write-at-once"),
    ("two_tier", "tt.e", "two_tier.lost-bus-message-is-bounded-by-the-l1-ttl"),
    ("two_tier", "tt.e", "two_tier.delayed-invalidation-is-bounded-by-the-l1-ttl"),
    ("two_tier", "tt.e", "two_tier.delayed-invalidation-arriving-in-time-clears-l1"),
    ("two_tier", "tt.f", "two_tier.second-read-is-served-by-l1"),
    ("two_tier", "tt.g", "two_tier.l2-hit-fills-l1"),
    ("guards", "gd.a", "guards.hot-key-reads-spread-over-the-replicas"),
    ("guards", "gd.b", "guards.stale-replica-fill-is-refused-by-the-lease"),
    ("guards", "gd.b", "guards.reader-told-the-lease-is-held-serves-without-filling"),
    ("guards", "gd.b", "guards.unguarded-replica-fill-bound-is-the-ttl"),
    ("guards", "gd.c", "guards.write-deletes-every-replica"),
    ("guards", "gd.c", "guards.undeleted-replica-is-stale-for-at-most-the-ttl"),
    ("guards", "gd.d", "guards.big-value-is-served-but-never-cached"),
    ("guards", "gd.d", "guards.value-at-the-cap-is-cached"),
    ("guards", "gd.e", "guards.cold-key-uses-the-plain-key"),
    ("http", "ht.a", "http.fresh-response-is-a-hit"),
    ("http", "ht.b", "http.private-response-is-never-served-to-a-second-user"),
    ("http", "ht.b", "http.no-store-is-never-stored"),
    ("http", "ht.b", "http.non-200-status-is-not-stored"),
    ("http", "ht.c", "http.no-cache-is-stored-but-never-used-unvalidated"),
    ("http", "ht.c", "http.no-cache-revalidation-304-sends-no-body"),
    ("http", "ht.c", "http.no-cache-response-is-never-served-stale-on-error"),
    ("http", "ht.d", "http.response-with-set-cookie-is-not-stored-under-the-house-rule"),
    ("http", "ht.d", "http.set-cookie-storage-leaks-the-cookie-to-the-next-user"),
    ("http", "ht.e", "http.authorized-request-response-without-permission-is-not-stored"),
    ("http", "ht.e", "http.authorized-request-response-with-public-may-be-shared"),
    ("http", "ht.e", "http.stored-response-is-not-reused-for-an-authorized-request"),
    ("http", "ht.e", "http.authorized-request-response-with-only-s-maxage-may-be-shared"),
    ("http", "ht.e", "http.authorized-request-response-with-only-must-revalidate-may-be-shared"),
    ("http", "ht.f", "http.vary-separates-variants"),
    ("http", "ht.f", "http.request-lacking-the-varied-header-gets-its-own-variant"),
    ("http", "ht.f", "http.vary-star-never-matches"),
    ("http", "ht.f", "http.header-not-named-by-vary-does-not-split-the-cache"),
    ("http", "ht.g", "http.no-explicit-freshness-is-stale-at-once"),
    ("http", "ht.g", "http.s-maxage-beats-max-age"),
    ("http", "ht.g", "http.max-age-beats-expires"),
    ("http", "ht.g", "http.expires-alone-gives-the-lifetime"),
    ("http", "ht.h", "http.age-header-reduces-the-remaining-freshness"),
    ("http", "ht.h", "http.date-header-in-the-past-ages-the-response"),
    ("http", "ht.h", "http.response-arriving-older-than-its-lifetime-is-stale-at-once"),
    ("http", "ht.i", "http.validation-304-extends-freshness"),
    ("http", "ht.i", "http.validation-304-updates-the-stored-headers"),
    ("http", "ht.i", "http.validation-200-replaces-the-stored-response"),
    ("http", "ht.i", "http.last-modified-validator-is-used-without-an-etag"),
    ("http", "ht.i", "http.non-storable-replacement-evicts-the-old-copy"),
    ("http", "ht.i", "http.validation-304-refreshes-only-the-matching-variant"),
    ("http", "ht.j", "http.must-revalidate-forbids-stale-when-the-origin-is-down"),
    ("http", "ht.j", "http.proxy-revalidate-forbids-stale-serving-too"),
    ("http", "ht.j", "http.s-maxage-stale-window-needs-the-opt-out"),
    ("http", "ht.j", "http.s-maxage-forbids-the-stale-window-by-default"),
    ("http", "ht.j", "http.stale-while-revalidate-is-refused-by-must-revalidate"),
    ("http", "ht.j", "http.forced-validation-is-never-answered-with-stale"),
    ("http", "ht.k", "http.stale-while-revalidate-serves-stale-then-refreshes-in-the-background"),
    ("http", "ht.k", "http.stale-while-revalidate-asks-the-origin-only-after-the-drain"),
    ("http", "ht.k", "http.stale-while-revalidate-window-is-bounded"),
    ("http", "ht.k", "http.stale-while-revalidate-queues-one-validation-per-entry"),
    ("http", "ht.k", "http.failed-background-validation-keeps-the-stale-copy"),
    ("http", "ht.k", "http.stale-while-revalidate-serves-one-second-before-the-edge"),
    ("http", "ht.k", "http.stale-while-revalidate-edge-is-already-outside"),
    ("http", "ht.k", "http.stale-while-revalidate-one-second-past-the-edge"),
    ("http", "ht.l", "http.stale-if-error-serves-stale-within-its-window"),
    ("http", "ht.l", "http.stale-if-error-ends-with-its-window"),
    ("http", "ht.l", "http.origin-5xx-counts-as-an-error-for-stale-if-error"),
    ("http", "ht.l", "http.must-revalidate-passes-an-origin-5xx-through"),
    ("http", "ht.l", "http.stale-if-error-serves-one-second-before-the-edge"),
    ("http", "ht.l", "http.stale-if-error-edge-is-already-outside"),
    ("http", "ht.m", "http.request-no-cache-forces-a-validation"),
    ("http", "ht.m", "http.request-max-age-0-forces-a-validation"),
    ("http", "ht.m", "http.request-max-age-limits-the-age-served"),
    ("http", "ht.m", "http.only-if-cached-never-contacts-the-origin"),
    ("http", "ht.m", "http.only-if-cached-is-not-answered-from-a-stale-copy"),
    ("http", "ht.m", "http.request-no-store-bypasses-the-cache-and-stores-nothing"),
    ("http", "ht.m", "http.request-no-store-leaves-a-stored-copy-untouched"),
    ("http", "ht.n", "http.unsafe-method-invalidates-the-url"),
    ("http", "ht.n", "http.failed-unsafe-method-invalidates-nothing"),
    ("http", "ht.n", "http.unsafe-method-removes-every-variant-of-the-url"),
    ("http", "ht.n", "http.origin-change-is-invisible-until-the-lifetime-ends"),
]
CLAIM_RULE = re.compile(r"^\s*\d+\. \[([a-z]+\.[a-z0-9]+)\]")
NUMBERED_RULE = re.compile(r"^\s*\d+\. ")
NOT_MODELLED_HEADS = ("## Not modelled", "## Not proven")
NOT_MODELLED_README = re.compile(r"not modelled, `([a-z_]+)`: (\d+) item")
# contracts whose store is not cache-redis: the Store requirements section says what the store is, and may not name a cache-redis function
# (pattern -> (required statement, label every bullet of the section must carry or None))
NON_REDIS_STORE = {
    "materialized_view": ("No cache-redis function applies: the store is Postgres", "from documentation knowledge, not run here"),
    "in_process": ("process memory; no store", None),
}
SLEEP_OPS = {"sleep", "wait", "delay", "pause", "real_time", "wall_clock"}
BANNED_CORE = {"time", "random", "threading", "socket", "subprocess", "asyncio", "urllib", "http", "datetime", "os", "secrets",
               "multiprocessing", "select", "ssl", "requests", "signal", "sched"}
BANNED_RUNNER = BANNED_CORE - {"os"}
SLEEP_CALL = re.compile(r"\bsleep\s*\(")


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def rd_json(path):
    try:
        return json.loads(read(path)), None
    except (OSError, ValueError) as e:
        return None, str(e)


@functools.lru_cache(maxsize=None)
def imports_of(src):
    """The top-level modules a source imports. Pure in `src`, so cached by content: the selftest runs this check on hundreds of copies that
    differ in one file."""
    out = set()
    for n in ast.walk(ast.parse(src)):
        if isinstance(n, ast.Import):
            out |= {a.name.split(".")[0] for a in n.names}
        elif isinstance(n, ast.ImportFrom) and n.level == 0 and n.module:
            out.add(n.module.split(".")[0])
    return frozenset(out)


def load_runner(root):
    path = os.path.join(root, "patterns", "ref", "runner.py")
    text = read(path)
    if text in _RUNNERS:  # the same runner source is the same module: cached by content
        return _RUNNERS[text]
    spec = importlib.util.spec_from_file_location("patterns_runner_under_check", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    _RUNNERS[text] = mod
    return mod


_RUNNERS = {}


@functools.lru_cache(maxsize=None)
def mutant_kills(src):
    """The `kills` of every mutant in the MUTANTS literal of a mutants.py source (raises ValueError or SyntaxError when it is not a literal)."""
    kills = []
    for n in ast.parse(src).body:
        if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "MUTANTS" for t in n.targets):
            kills = tuple(m[4] for m in ast.literal_eval(n.value))
    return tuple(kills)


@functools.lru_cache(maxsize=None)
def counting_kills(src):
    """The `kills` of the mutants that fail an EXPECTATION: every mutant of the MUTANTS literal except those named in the CRASH_EXPECTED literal
    (a mutant that is red only by an exception proves the vector crashes, not that it asserts the claim)."""
    crash, muts = set(), ()
    for n in ast.parse(src).body:
        if isinstance(n, ast.Assign):
            names = [t.id for t in n.targets if isinstance(t, ast.Name)]
            if "CRASH_EXPECTED" in names:
                crash = set(ast.literal_eval(n.value))
            if "MUTANTS" in names:
                muts = ast.literal_eval(n.value)
    return tuple(m[4] for m in muts if m[0] not in crash)


def table(root):
    """-> (rows, problems). rows: [(pattern, contract, vectors, [subjects])]"""
    p = os.path.join(root, "patterns", "patterns.tsv")
    if not os.path.isfile(p):
        return [], ["INDEX: patterns/patterns.tsv is missing"]
    lines = [ln for ln in read(p).splitlines() if ln.strip()]
    if not lines or lines[0] != "pattern\tcontract\tvectors\tsubjects":
        return [], ["INDEX: patterns.tsv must start with the header pattern<TAB>contract<TAB>vectors<TAB>subjects"]
    rows, bad, seen = [], [], set()
    for ln in lines[1:]:
        c = ln.split("\t")
        if len(c) != 4 or not all(c):
            bad.append("INDEX: malformed patterns.tsv row %r" % ln)
            continue
        if c[0] in seen:
            bad.append("INDEX: pattern %s is listed twice" % c[0])
        seen.add(c[0])
        rows.append((c[0], c[1], c[2], c[3].split(",")))
    if not rows:
        bad.append("INDEX: patterns.tsv lists no pattern")
    return rows, bad


def registered_subjects(src):
    """{subject name: class name} from the SUBJECTS dict of ref/patterns.py, and {class name: set of method names}. Parsed once per source."""
    subj, classes = _registered(src)
    return dict(subj), {k: set(v) for k, v in classes.items()}


@functools.lru_cache(maxsize=None)
def _registered(src):
    tree = ast.parse(src)
    subj, classes = {}, {}
    for n in tree.body:
        if isinstance(n, ast.ClassDef):
            classes[n.name] = {m.name for m in n.body if isinstance(m, ast.FunctionDef)}
            for b in n.bases:
                if isinstance(b, ast.Name):
                    classes[n.name].add("<base:%s>" % b.id)
        if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "SUBJECTS" for t in n.targets) and isinstance(n.value, ast.Dict):
            for k, v in zip(n.value.keys, n.value.values):
                if isinstance(k, ast.Constant) and isinstance(v, ast.Name):
                    subj[k.value] = v.id
    return subj, classes


def has_get(classes, name, depth=0):
    if name not in classes or name == "Subject" or depth > 5:  # the abstract base defines `_get` to raise: it is not an implementation
        return False
    if "_get" in classes[name]:
        return True
    return any(has_get(classes, m[6:-1], depth + 1) for m in classes[name] if m.startswith("<base:"))


def redis_functions(root):
    """The function names cache-redis registers, read from its module file beside this one; None when cache-redis is not in the tree."""
    p = os.path.join(os.path.dirname(os.path.abspath(root)), *REDIS_FUNCTIONS_FILE)
    if not os.path.isfile(p):
        return None
    return set(re.findall(r"redis\.register_function\('([a-z_]+)'", re.sub(r"--[^\n]*", "", read(p))))


def store_section(lines):
    """The text of the '## Store requirements' section (up to the next '## '), whitespace-joined."""
    i = lines.index("## Store requirements")
    j = next((k for k in range(i + 1, len(lines)) if lines[k].startswith("## ")), len(lines))
    return " ".join(" ".join(lines[i + 1:j]).split())


def store_lines(lines):
    """The raw lines of the '## Store requirements' section (up to the next '## ')."""
    i = lines.index("## Store requirements")
    j = next((k for k in range(i + 1, len(lines)) if lines[k].startswith("## ")), len(lines))
    return lines[i + 1:j]


def check(root, only=None):
    out = []
    want = (lambda r: only is None or r == only)
    rows, bad = table(root)
    if want("INDEX"):
        out += bad
    pat = os.path.join(root, "patterns")
    redis_fns, noted = redis_functions(root), []
    if want("INDEX") and rows:
        for p, c, v, _ in rows:
            for kind, rel in (("contract", c), ("vectors", v)):
                if not os.path.isfile(os.path.join(pat, rel)):
                    out.append("INDEX: pattern %s: %s file %s is missing" % (p, kind, rel))
        listed_c, listed_v = {c for _, c, _, _ in rows}, {v for _, _, v, _ in rows}
        for d, ext, listed in (("contracts", ".md", listed_c), ("vectors", ".json", listed_v)):
            dp = os.path.join(pat, d)
            for fn in sorted(os.listdir(dp)) if os.path.isdir(dp) else []:
                if fn.endswith(ext) and "%s/%s" % (d, fn) not in listed:
                    out.append("INDEX: %s/%s is in no row of patterns.tsv" % (d, fn))
    docs, ids = {}, {}
    for p, c, v, _ in rows:
        vp = os.path.join(pat, v)
        if os.path.isfile(vp):
            d, err = rd_json(vp)
            if err:
                if want("VECTORS"):
                    out.append("VECTORS: %s is not valid JSON: %s" % (v, err))
            else:
                docs[p] = d
                ids[p] = [x.get("id") for x in d.get("vectors", []) if isinstance(x, dict)] if isinstance(d, dict) else []
    if want("CONTRACT"):
        for p, c, v, _ in rows:
            cp = os.path.join(pat, c)
            if not os.path.isfile(cp):
                continue
            text = read(cp)
            lines = text.splitlines()
            for s in SECTIONS:
                if s not in lines:
                    out.append("CONTRACT: %s lacks the section %r" % (c, s))
            if "## Contract" in lines:
                body = lines[lines.index("## Contract") + 1:]
                if not any(re.match(r"\s*\d+\. ", ln) for ln in body):
                    out.append("CONTRACT: %s has no numbered rule under '## Contract'" % c)
            if p in STORE_GUARDED:
                if "## Store requirements" not in lines:
                    out.append("CONTRACT: %s lacks the section '## Store requirements'" % c)
                else:
                    sec = store_section(lines)
                    named = REDIS_PROVIDES.findall(sec)
                    if not named and REDIS_NOT_PROVIDED not in sec:
                        out.append("CONTRACT: %s's Store requirements neither name a cache-redis function ('cache-redis provides `<function>`') nor say '%s'" % (c, REDIS_NOT_PROVIDED))
                    want_fn = REDIS_FUNCTION_FOR.get(p, REDIS_FUNCTION_DEFAULT)
                    if named and want_fn not in named:
                        out.append("CONTRACT: %s's Store requirements name %s but the guard it needs is `%s`" % (c, ", ".join("`%s`" % n for n in named), want_fn))
                    if named:
                        if redis_fns is None:
                            if not noted:
                                print("NOTE CONTRACT: cache-redis is not beside this module: the function-name cross-check against cacheguards.lua is skipped")
                                noted.append(1)
                        else:
                            for n in named:
                                if n not in redis_fns:
                                    out.append("CONTRACT: %s names the cache-redis function `%s`, which cacheguards.lua does not register (it registers: %s)" % (c, n, ", ".join(sorted(redis_fns)) or "none"))
            if p in NON_REDIS_STORE:
                statement, label = NON_REDIS_STORE[p]
                if "## Store requirements" not in lines:
                    out.append("CONTRACT: %s lacks the section '## Store requirements'" % c)
                else:
                    raw = store_lines(lines)
                    sec = " ".join(" ".join(raw).split())
                    if statement not in sec:
                        out.append("CONTRACT: %s's Store requirements do not say %r" % (c, statement))
                    if REDIS_PROVIDES.search(sec):
                        out.append("CONTRACT: %s's Store requirements name a cache-redis function, but this pattern has no cache-redis store" % c)
                    if label:
                        bullets = [ln for ln in raw if ln.startswith("- ")]
                        if not bullets:
                            out.append("CONTRACT: %s's Store requirements state nothing about the store (no bullet)" % c)
                        for ln in bullets:
                            if label not in ln:
                                out.append("CONTRACT: %s's Store requirements: a statement is not labelled %r: %s" % (c, label, ln[:70]))
            for i in ids.get(p, []):
                if i and ("`%s`" % i) not in text:
                    out.append("CONTRACT: %s does not name the vector `%s`" % (c, i))
    if want("CLAIMS"):
        tbl = {}
        for tp, claim, vid in CLAIMS_TABLE:
            tbl.setdefault(tp, {}).setdefault(claim, []).append(vid)
        mp = os.path.join(pat, "tests", "mutants.py")
        killed = set()
        if os.path.isfile(mp):
            try:
                killed = set(counting_kills(read(mp)))
            except (ValueError, SyntaxError):
                pass  # TESTS reports an unreadable mutant table
        for p, c, v, _ in rows:
            cp = os.path.join(pat, c)
            if p not in tbl:
                if os.path.isfile(cp):
                    out.append("CLAIMS: pattern %s (%s) is not in CLAIMS_TABLE: give each rule of the contract a claim id and add its rows, or its rules guard nothing" % (p, c))
                continue
            clines = read(cp).splitlines() if os.path.isfile(cp) else []
            marked = [m.group(1) for ln in clines for m in [CLAIM_RULE.match(ln)] if m]
            for ln in clines:
                if NUMBERED_RULE.match(ln) and not CLAIM_RULE.match(ln):
                    out.append("CLAIMS: %s numbers a rule with no claim id (under any heading): %s" % (c, ln.strip()[:60]))
            for claim in sorted(set(marked) - set(tbl[p])):
                out.append("CLAIMS: %s numbers the claim %s and the table has no vector for it (orphan claim)" % (c, claim))
            for claim in sorted(set(tbl[p]) - set(marked)):
                out.append("CLAIMS: the table lists the claim %s for %s and the contract has no such numbered rule (orphan claim)" % (claim, p))
            for claim in sorted({x for x in marked if marked.count(x) > 1}):
                out.append("CLAIMS: %s numbers the claim %s twice" % (c, claim))
            listed = [vid for vs in tbl[p].values() for vid in vs]
            for vid in sorted(set(ids.get(p, [])) - set(listed)):
                out.append("CLAIMS: vector %s is under no claim of %s (orphan vector)" % (vid, p))
            for vid in sorted(set(listed) - set(ids.get(p, []))):
                out.append("CLAIMS: the table lists vector %s for %s and no such vector exists" % (vid, p))
            for vid in sorted({x for x in listed if listed.count(x) > 1}):
                out.append("CLAIMS: vector %s is listed under more than one claim" % vid)
            for claim, vs in sorted(tbl[p].items()):
                if not any(vid in killed for vid in vs):
                    out.append("CLAIMS: claim %s of %s has no mutant that one of its vectors must catch by an expectation (missing mutant; a crash-expected mutant does not count)" % (claim, p))
        rp = os.path.join(pat, "README.md")
        summary = {m.group(1): int(m.group(2)) for m in NOT_MODELLED_README.finditer(read(rp) if os.path.isfile(rp) else "")}
        have = {}
        for p, c, v, _ in rows:
            cl = read(os.path.join(pat, c)).splitlines() if os.path.isfile(os.path.join(pat, c)) else []
            for head in NOT_MODELLED_HEADS:
                if head in cl:
                    sec = cl[cl.index(head) + 1:]
                    have[p] = have.get(p, 0) + sum(1 for ln in sec[:next((i for i, x in enumerate(sec) if x.startswith("## ")), len(sec))] if ln.startswith("- "))
        for p in sorted(set(have) | set(summary)):
            if have.get(p, 0) != summary.get(p, 0):
                out.append("CLAIMS: %s lists %d item(s) under its not-modelled heading and the README summary says %d (a line `not modelled, `%s`: N items`)" % (p, have.get(p, 0), summary.get(p, 0), p))
        for p in sorted(set(tbl) - {r[0] for r in rows}):
            out.append("CLAIMS: the table has claims for pattern %s, which patterns.tsv does not list" % p)
    reg_src = os.path.join(pat, "ref", "patterns.py")
    subj, classes = ({}, {})
    if os.path.isfile(reg_src):
        subj, classes = registered_subjects(read(reg_src))
        for fn in ("http_cache.py", "matview.py", "inproc.py"):  # these subjects are imported into SUBJECTS from their own files
            hp = os.path.join(pat, "ref", fn)
            if os.path.isfile(hp):
                classes.update(registered_subjects(read(hp))[1])
    if want("VECTORS"):
        try:
            runner = load_runner(root)
        except Exception as e:  # a runner that cannot even load is a finding, not a crash
            out.append("VECTORS: ref/runner.py cannot be loaded: %s" % e)
            runner = None
        allids = {}
        for p, c, v, subs in rows:
            d = docs.get(p)
            if d is None:
                continue
            if runner is not None:
                out += ["VECTORS: " + e for e in runner.validate(d, set(subj) | set(subs), v)]
            if isinstance(d, dict) and d.get("pattern") != p:
                out.append("VECTORS: %s declares pattern %r, the table says %r" % (v, d.get("pattern"), p))
            for x in d.get("vectors", []) if isinstance(d, dict) else []:
                if not isinstance(x, dict):
                    continue
                if x.get("subject") not in subs:
                    out.append("VECTORS: %s uses subject %r that pattern %s does not list" % (x.get("id"), x.get("subject"), p))
                if not x.get("expect") and not x.get("expect_config_error"):
                    out.append("VECTORS: %s asserts nothing (empty expect)" % x.get("id"))
                if x.get("id") in allids:
                    out.append("VECTORS: id %s appears in %s and %s" % (x["id"], allids[x["id"]], v))
                allids[x.get("id")] = v
    if want("SUBJECT"):
        named = {s for _, _, _, subs in rows for s in subs}
        if not os.path.isfile(reg_src):
            out.append("SUBJECT: ref/patterns.py is missing")
        else:
            if not subj:
                out.append("SUBJECT: ref/patterns.py registers no SUBJECTS")
            for s in sorted(named - set(subj)):
                out.append("SUBJECT: subject %s is named by patterns.tsv and not registered in SUBJECTS" % s)
            for s in sorted(set(subj) - named):
                out.append("SUBJECT: subject %s is registered and no pattern names it" % s)
            for s, cls in sorted(subj.items()):
                if not has_get(classes, cls):
                    out.append("SUBJECT: subject %s (class %s) has no _get" % (s, cls))
    tdir = os.path.join(pat, "tests")
    tests = {fn: read(os.path.join(tdir, fn)) for fn in sorted(os.listdir(tdir)) if fn.endswith(".py")} if os.path.isdir(tdir) else {}
    if want("TESTS"):
        blob = "\n".join(tests.values())
        for p in ids:
            for i in ids[p]:
                if i and ("'%s'" % i not in blob and '"%s"' % i not in blob):
                    out.append("TESTS: vector %s is named by no test file" % i)
        mp = os.path.join(tdir, "mutants.py")
        kills = []
        if os.path.isfile(mp):
            try:
                kills = list(mutant_kills(read(mp)))
            except (ValueError, SyntaxError) as e:
                out.append("TESTS: tests/mutants.py MUTANTS is not a literal list: %s" % e)
        else:
            out.append("TESTS: tests/mutants.py is missing")
        every = {i for l in ids.values() for i in l}
        for k in kills:
            if k not in every:
                out.append("TESTS: a mutant kills %r, which is no vector" % k)
        for p in ids:
            if not any(k in ids[p] for k in kills):
                out.append("TESTS: pattern %s has no mutant that a vector of it must catch" % p)
    if want("TIME"):
        for p, d in docs.items():
            for x in d.get("vectors", []) if isinstance(d, dict) else []:
                for s in x.get("steps", []) if isinstance(x, dict) else []:
                    if isinstance(s, dict) and (s.get("op") in SLEEP_OPS or any(k.startswith("sleep") for k in s)):
                        out.append("TIME: vector %s uses the real-time step %r: time moves by `tick` only" % (x.get("id"), s.get("op")))
        rd = os.path.join(pat, "ref")
        files = [os.path.join(rd, f) for f in sorted(os.listdir(rd)) if f.endswith(".py")] if os.path.isdir(rd) else []
        for f in files + [os.path.join(tdir, fn) for fn in tests]:
            if SLEEP_CALL.search(read(f)):
                out.append("TIME: %s calls a sleep function" % os.path.relpath(f, root))
    if want("HERMETIC"):
        rd = os.path.join(pat, "ref")
        for f in sorted(os.listdir(rd)) if os.path.isdir(rd) else []:
            if f.endswith(".py"):
                banned = BANNED_RUNNER if f == "runner.py" else BANNED_CORE
                for m in sorted(imports_of(read(os.path.join(rd, f))) & banned):
                    out.append("HERMETIC: ref/%s imports %s (the reference reads no clock, random source, thread, process or network)" % (f, m))
    if want("SHADOW") and not hasattr(sys, "stdlib_module_names"):
        out.append("SHADOW: needs Python 3.10 or newer to check standard-library names (sys.stdlib_module_names is missing); run the check on the CI image's Python")
    elif want("SHADOW"):
        for sub in (("patterns", "ref"), ("patterns", "tests"), ("scripts",)):
            base = os.path.join(root, *sub)
            for dirpath, dirnames, filenames in os.walk(base):
                names = [d for d in dirnames if d != "__pycache__"] + [f[:-3] for f in filenames if f.endswith(".py")]
                for n in sorted(names):
                    if n in sys.stdlib_module_names:
                        out.append("SHADOW: %s/%s would hide the standard library's `%s` for anything run from that directory" % (os.path.relpath(dirpath, root), n, n))
    return out


def main(argv):
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    only, i = None, 0
    while i < len(argv):
        if argv[i] == "--root" and i + 1 < len(argv):
            root = os.path.abspath(argv[i + 1])
            i += 2
        elif argv[i] == "--only" and i + 1 < len(argv) and argv[i + 1] in RULES:
            only = argv[i + 1]
            i += 2
        else:
            print("patterns-check: usage: [--root DIR] [--only %s]" % "|".join(RULES))
            return 2
    try:
        found = check(root, only)
    except Exception as e:  # an unreadable tree is a failure, never a pass
        found = ["INDEX: the check could not read the module: %s: %s" % (type(e).__name__, e)]
    for f in found:
        print("FAIL " + f)
    print("patterns-check: FAIL %d" % len(found))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
