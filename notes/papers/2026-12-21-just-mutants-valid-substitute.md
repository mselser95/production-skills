# Mutants are a proxy for real faults only when valid and coupled: why every gate needs a runtime mutation proof (2026-12-21)

Front: SE papers. Trigger: 2026-12-21 made "every gate has a real, runtime-evidenced mutation proof" an enforced practice
(`scripts/mutation-proof-check.sh`). This note records the empirical result behind it.

Marks: written from recollection of the paper; the full text and abstract were NOT fetched in this session. Bibliographic data below
is from memory: the authors, title, venue and year are certain; the page range and DOI are believed correct but unverified, so
check them before citing outside this repo.

## Source

René Just, Darioush Jalali, Laura Inozemtseva, Michael D. Ernst, Reid Holmes, Gordon Fraser, "Are Mutants a Valid Substitute for
Real Faults in Software Testing?", Proceedings of the 22nd ACM SIGSOFT International Symposium on Foundations of Software
Engineering (FSE 2014), Hong Kong, November 2014, pp. 654-665 (believed; unverified), doi 10.1145/2635868.2635929 (believed;
unverified).

## Claim

On real faults from five open-source Java programs, a test suite's mutant detection rate correlates significantly with its
real-fault detection rate, and does so independently of code coverage. So a mutant kill is a meaningful proxy for catching a real
fault, provided the mutants are coupled to real faults.

## Limits

The coupling is partial. As recalled, a sizeable minority of the real faults (roughly one in six) were not coupled to any mutant
the standard operators produce. Mutant classes that couple weakly are those that cannot express the fault: faults of omitted or
missing code, faults that need a multi-line or algorithmic change, and faults that depend on a specific input or state. The
paper's own conclusion is that mutation operators should be extended and that a mutation score alone is not a full measure. Trivial
or equivalent mutants and mutants that no test could distinguish add noise. Exact figures are unverified here.

## Mapping to this repo

- Mutation-proof gate: a check counts as proven only if a mutation that breaks the guarded behaviour turns it RED. That is the
  proxy use the paper supports, and it is the reason a proof is required per gate rather than a coverage number
  (`scripts/mutation-proof-check.sh`, selftest `scripts/tests/mutation-proof-check-selftest.sh`).
- Runtime `MUTATION-RED` evidence: coupling to a real fault is only claimed when the mutant was actually run and the gate went
  RED. A mutation described but not executed carries no weight, since the paper's correlation is measured on executed kills.
- Crash-vacuity rule: a mutant that does not parse or crashes before the gate runs is not a valid mutant. The paper's premise is
  that mutants are valid programs; a syntax error "kills" every gate and proves nothing, so a RED caused by a crash is rejected.
- Exact-outcome assertion: the proof must show the gate went RED for the guarded reason (the expected outcome), not merely
  non-zero. This narrows the kill to a coupled one and guards against the weak-coupling and noise cases above.
- Limit carried over: operators that are easy to write (flip a comparison, drop a call) do not cover omitted-code faults, so a
  passing proof does not show the gate catches every real fault. It shows the gate is not vacuous.
