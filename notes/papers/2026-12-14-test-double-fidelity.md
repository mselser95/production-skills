# Test-double fidelity: what the literature says, and what today's three incidents show

2026-12-14. Front: SE papers. Question: three incidents today had one shape, a test double that did not behave like the thing it replaced.
What do the sources say about that shape, and does this repo's response (stub probe, real-tool contract tests, READY-based fakes) match them?

## Today's evidence (this repo)

- Stop-the-line check. The pre-push guard's selftest stubbed `scripts/ci-status.sh` to exit 0 for every verdict. The real tool exits 1 for
  `failure`, 2 for `pending`. Under `pipefail` the guard's `$(... | ...) || st=""` erased the word, so the check never refused a real red
  in its whole life. Fix 682b3095 plus a contract test that runs the real `ci-status.sh` (real `gh` against a closed loopback port).
- Audit fcba7258 (`notes/cycles/2026-12-14-stub-contract-audit.md`): every stub of a real tool was classed faithful, cannot-fail, or divergent.
  One verdict-changing divergence, the known one. The dispatch quoted 104 stubs; the note itself records 113 stubs in 78 (file, tool)
  groups, 23 of which cannot fail. Use the note's numbers.
- Signal-timing flakes in the kotlin / scala / java / elixir selftests: the fakes answered "ready" at once, or after a sleep, and the real
  service does neither. They were repaired by fakes that print a READY line the test waits for.

## What the sources say (all fetched 2026-12-14; own words)

1. Vocabulary. Meszaros' taxonomy (http://xunitpatterns.com/Test%20Double.html, and
   http://xunitpatterns.com/Mocks,%20Fakes,%20Stubs%20and%20Dummies.html) splits doubles by purpose: dummy (fills a parameter), stub (returns
   canned answers), spy (stub that records calls), mock (pre-programmed with expectations it checks), fake (a real, simplified
   implementation). Fowler's summary of it (https://martinfowler.com/bliki/TestDouble.html) is the same list. Our `ci-status.sh` stub was
   a stub that was asked to stand in for a tool with a behaviour (an exit-code language). A stub says nothing about what it leaves out; that
   silence is where the bug lived.
2. Where the risk sits. Fowler, "Mocks Aren't Stubs" (https://martinfowler.com/articles/mocksArentStubs.html), separates state verification
   from behaviour verification and classical from mockist style. The mockist style couples the test to how the code under test calls its
   collaborator, so a wrong model of the collaborator is baked in twice: in the double and in the assertion. Our guard selftest asserted
   what the guard did with exit 0, never what the real tool would say.
3. Fidelity is the named property. "Software Engineering at Google", ch. 13 (https://abseil.io/resources/swe-book/html/ch13.html), defines
   fidelity as how closely a double behaves like the real implementation, says tests with a low-fidelity double "wouldn't provide much value",
   prefers the real implementation, and, where a fake is used, says the fake must be checked against the real thing: run the same tests
   against both (these are contract tests), slow side run only by the fake's owner.
4. Contract tests keep the double honest. Fowler's ContractTest (https://martinfowler.com/bliki/ContractTest.html): a double always raises
   the question of whether it is an accurate picture of the external service; run a separate set of tests that check the double's answers
   equal the real service's, outside the regular pipeline, and a failure means update the double. This is exactly the shape of
   `scripts/tests/stub-contract-selftest.sh`.
5. Consumer-driven contracts. Robinson, "Consumer-Driven Contracts" (https://martinfowler.com/articles/consumerDrivenContracts.html, 2006):
   the provider learns what each consumer actually relies on and evolves around that set. Pact (https://docs.pact.io/getting_started/how_pact_works)
   mechanises it: the consumer's test records each interaction into a pact file, and the provider is verified by replaying those requests
   and comparing its real response with the minimal expectation. For us the consumer is the code that reads a tool (the guard) and the
   provider is the tool (`ci-status.sh`, `gh`, `curl`): the pact is "the set of verdicts the consumer branches on".
6. "Verified fakes". I did not find one canonical source for the phrase; the practice is items 3 and 4 combined: a fake that ships with a
   contract suite which also runs against the real thing. I use the phrase in that sense only.
7. Mocking practice, empirically. Spadini, Aniche, Bruntink, Bacchelli, "To Mock or Not to Mock?", MSR 2017
   (https://doi.org/10.1109/MSR.2017.61; PDF read at https://repository.tudelft.nl/file/File_dcb7ec41-615b-457c-9b5f-e6c6de2dea7e) and the
   journal extension "Mock objects for testing java systems", EMSE 2018 (online; https://doi.org/10.1007/s10664-018-9663-0; PDF read at
   https://link.springer.com/content/pdf/10.1007/s10664-018-9663-0.pdf): more than 2,000 mock usages in three OSS projects and one
   industrial system, plus a survey of 105 developers. Databases and web services are the most mocked roles (the MSR paper's table shows
   roughly 70 % mocked); domain objects much less. The challenge developers name most: keeping the mock's behaviour compatible with the real
   class, and the coupling the mock adds between test and code. That is our finding restated at scale: external, awkward dependencies are
   exactly what gets doubled, and exactly where drift hides.
8. Timing assumptions. Luo, Hariri, Eloussi, Marinov, "An Empirical Analysis of Flaky Tests", FSE 2014
   (https://doi.org/10.1145/2635868.2635920; PDF read at https://mir.cs.illinois.edu/marinov/publications/LuoETAL14FlakyTestsAnalysis.pdf):
   201 fix commits in 51 projects; the top three root causes are async wait, concurrency and test-order dependency; about a third of the
   async-wait flakes (34 %) enforce an ordering with a plain time delay, and 54 % are fixed with a `waitFor`, which often removes the
   flakiness outright. Their advice to developers is to state the dependency explicitly and wait on it. A fake that answers "ready" by
   construction, or after a fixed sleep, is the test-side twin of that finding: it removes the very ordering the real service imposes.

## Map to this repo

| lesson | what the repo does now | gap or caution |
|---|---|---|
| A double needs a fidelity check against the real tool (3, 4) | `stub-contract-selftest.sh` runs real `gh` through real `ci-status.sh` and real `curl` through `grype-db-pin.sh`; the guard test now goes through the real tool | one contract case per consumed verdict is the rule; today's audit confirms it only for the paths it drove. Agent CLIs (`codex`, `claude`) were classed by reading, not by running, and `ds-gallery-selftest.sh` has no failing-build case |
| A stub that cannot fail says nothing (1, 2) | `scripts/stub-exit-check.py` (the stub probe): a new stub of a listed tool must have an explicit `exit <n>`, `exit $var` or `exec`; a cannot-fail stub needs an allowlist row with a reason, a stale row fails | it checks that a failure path EXISTS, not that its code equals the real tool's. Function overrides, `*_BIN=` env overrides and loop-written stubs are outside it (stated in the audit) |
| The pact is the set of verdicts the consumer branches on (5) | the real-tool tests enumerate verdicts for `ci-status.sh` | no list ties "verdicts the consumer reads" to "verdicts a contract test covers"; that is the missing half of a consumer-driven contract |
| Time-ordering must be modelled, not assumed (8) | fakes print a READY line and tests wait for it | a READY fake is still a model: it should be started late on purpose in one case, or the wait is untested |
| Mocked external dependencies are where drift concentrates (7) | the audit and probe target exactly the external tools | internal fakes (e.g. agent CLIs) are the next place to look |

Not proven here: that READY-based fakes remove every timing flake (only that the four families named stopped flaking, one day's evidence);
that the 104 vs 113 count difference is only a counting convention; that the Spadini percentages cited are the final figures of the EMSE
extension (I read the MSR table and the EMSE abstract and discussion, not every table).

## Recommendations (both added as items, see below)

1. A fake of a real tool must model its exit codes AND its readiness/timing. For every verdict the consumer branches on, one contract
   case runs the consumer through the REAL tool (or through the real tool's own closed-port/failure mode) and asserts the same outcome the
   stub case asserts.
2. When the stub probe or a review finds a stub that can only succeed, the fix is a failing-path case plus a real-tool case, never an
   allowlist row alone; the allowlist is for tools whose failure the case cannot reach, and says why.

Landed as: an implementer rule in `prod-implement/SKILL.md` (RULE FAKE-FIDELITY) and a probe-design rule in `_shared/verification-probes.md`.

## Sources fetched (2026-12-14, curl, HTTP 200 unless noted)

- https://martinfowler.com/articles/mocksArentStubs.html
- http://xunitpatterns.com/Test%20Double.html and http://xunitpatterns.com/Mocks,%20Fakes,%20Stubs%20and%20Dummies.html
- https://martinfowler.com/bliki/TestDouble.html, https://martinfowler.com/bliki/ContractTest.html
- https://martinfowler.com/articles/consumerDrivenContracts.html, https://docs.pact.io/getting_started/how_pact_works
- https://abseil.io/resources/swe-book/html/ch13.html, https://testing.googleblog.com/2013/06/testing-on-toilet-fake-your-way-to.html
- Spadini et al. PDFs (TU Delft repository, Springer open access) and Luo et al. PDF (Illinois), URLs above. The ACM and Springer DOI pages
  themselves returned a 403 or a stub; Crossref and Semantic Scholar confirmed title, venue and year.
