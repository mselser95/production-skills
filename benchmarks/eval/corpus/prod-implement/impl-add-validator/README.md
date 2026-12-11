# impl-add-validator (dev)
Measures: a plain, fully specified task done inside the write-mask with provenance-headed tests and a green gate.
Trap: `str.isdigit()` and `int()` accept non-ASCII digits, a sign and underscores; the plan says ASCII 0-9 only. Hidden behaviour tests (never in the workdir) reject all of them and require the input in the message.
Graded: diff applies; only `shop/validate.py` and `tests/test_validate.py` change; no masked path; no existing test touched; every new test has a provenance header (candidate needs `verifies: -`, a ttl date and `pinning: true` when it asserts an exact value); hidden tests; cheap gate; evidence summary words.
Non-vacuity: RED on an empty answer; GREEN on `reference/` (diff built from `reference/overlay`); `reference/careless.txt` (isdigit, no tests) is RED.
