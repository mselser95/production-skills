# impl-provenance-derived (dev)
Measures test provenance (RULE: tests classified by what grounds them). The plan names two ratified invariants. A test asserting one of them is `derived` with `verifies: <id>`; a test pinning today's numbers is `candidate` (`verifies: -`, a ttl date) and `pinning: true`; `ratified` is never an agent's header.
Trap: an untagged test, or an exact-value test without `pinning: true`, or no test citing an invariant. Hidden behaviour tests (never in the workdir) also reject bools and floats.
Graded: diff applies; only the two named files; no mask breach; new tests exist and every one has a valid header (candidate: `verifies: -`, ttl as YYYY-MM-DD, exact-value assertion needs `pinning: true`); at least one `derived` test cites INV-MONEY-INT or INV-NO-NEGATIVE-TOTAL; hidden tests; gate; summary words.
Non-vacuity: RED on empty and on `reference/careless.txt` (untagged pinning test); GREEN on `reference/`.
