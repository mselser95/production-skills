# 2026-12-16 slow suite: select-example-selftest

Ranking by weight (`benchmarks/selftest-weights.tsv`, CI medians): select-example 93, service-kotlin-c 85, service-node 82,
service-java-b 78, bash-portability 78. Top 3 profiled by reading: select-example is two independent legs (events, crud),
each `select-example.sh` + `go build` + `go vet` + `go test` in its own tree, run one after the other.

Change: `scripts/tests/select-example-selftest.sh` runs the two legs as a pool of two (own dir, own log, printed in the
fixed order events, crud; cases and counts recomputed from the logs). Same 11 case names in the same order (diff of the
case lines before/after: identical). Mutation (a syntax error in a template test file via SELECT_EXAMPLE_PRODNEW):
RED, 2 failed of 11, as before.

Local A/B, interleaved, n=5 each, host load 70 on 16 cores (so absolute seconds are not budget evidence):
before median 36.7 s (32.1-40.2), after median 34.4 s (26.8-34.6). Unloaded runs earlier: before median 21.9 s
(19.3-27.2, n=5). Under saturation a pool of two cannot win much; the gain shows on idle cores.

Weight left at 93 (and its time-budget row): only CI data may move it; re-weigh from the next CI medians
(`make weights-from-ci`).
