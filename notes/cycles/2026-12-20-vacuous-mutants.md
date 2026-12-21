# Vacuous mutants in the selftests (2026-12-20, p411)

Status: research note + one tool (`scripts/mutation-sanity.sh`, selftest `scripts/tests/mutation-sanity-selftest.sh`).
No source below was fetched during this run: every literature statement is **from memory**, with no figures quoted. Check a
claim against the paper before relying on it.

## The problem here

Every gate in this repo is "proved" by a mutation inside its selftest: a `sed` or python edit of a copy of the code under
test, and the case must go RED. Validators keep finding two failures of that proof:

1. **No-op mutation.** The pattern matches nothing, the copy equals the original, and the case still goes RED, but for an
   unrelated reason (the copy lands in the wrong place, a config is missing, exit 2). The case proves nothing and reads as proof.
2. **Subsumed mutation.** The mutation does remove the guarded rule, but another rule also fires on the fixture, so the case is
   RED with or without the mutation. Same symptom: RED proves nothing about the rule under test.

## What the literature says (from memory)

- **Equivalent mutants** (DeMillo/Lipton/Sayward 1978 lineage; Budd and Angluin on undecidability; Offutt and Pan, automatically
  detecting equivalent mutants). A mutant that changes the text but no observable behaviour can never be killed. It is
  undecidable in general, so tools approximate it. Its effect is on the **score denominator**: it makes a perfect suite look
  imperfect and wastes review effort. Different direction from ours: they are surviving mutants that should not count.
- **Trivial Compiler Equivalence (TCE)** (Papadakis, Jia, Harman, Le Traon, ICSE 2015, "Trivial Compiler Equivalence: A Large Scale
  Empirical Study of a Simple, Fast and Effective Equivalent Mutant Detection Technique"). Compile the original and the mutant
  with optimisation and compare the binaries: byte-identical means equivalent. Cheap, finds a useful share of equivalents, never
  a false positive on the identical-bytes test. Our no-op check is the degenerate, strictly cheaper version: compare the
  **source bytes** before and after the edit. It catches only the "edit did nothing" case, not "edit changed text but not
  behaviour".
- **Redundant / subsumed mutants** (Kintis, Papadakis, Le Traon, "Hunting subsuming mutants"; Ammann, Delamaro, Offutt,
  "Establishing theoretical minimal sets of mutants", ICST 2014 -- minimal mutant sets, the subsumption graph). A mutant is
  subsumed when every test that kills another mutant also kills it. Subsumed mutants inflate the score and bias it toward the
  easy ones. Reported as a large share of mutants in practice (exact figures: not recalled, not quoted).
- **Mutant validity** (Jia and Harman, "An Analysis and Survey of the Development of Mutation Testing", IEEE TSE 2011, for the
  taxonomy; Papadakis, Kintis, Zhang, Jia, Le Traon, Harman, "Mutation Testing Advances: An Analysis and Survey", Advances in
  Computers 2019). Both separate **stillborn** mutants (do not compile/parse: killed for free) from **equivalent**, **redundant**
  and **trivial** ones (killed by nearly any test). Mutation scores need those filtered out before they mean anything.
- **Weak vs strong mutation** (Howden 1982; Offutt and Lee on weak mutation). Weak: the mutant counts as killed when the internal
  state after the mutated statement differs. Strong: the difference must reach the output. Our selftests are strong
  mutation: only the exit/verdict is observed.
- **Coupling effect and the competent programmer hypothesis** (DeMillo et al. 1978, Offutt 1992). Why single small edits are
  enough. It argues about fault *detection*; it says nothing about our harness failing to apply the edit.

## Mapping to this repo

| Literature | Here |
|---|---|
| Stillborn mutant (does not compile) | a sed expression that fails to compile, or a python edit that asserts out. Killed "for free" by an error, indistinguishable from a real kill if the case only checks "not GREEN". The tool reports an uncompilable sed as `invalid`. |
| Equivalent mutant | an edit that changes text but not behaviour (a comment, dead branch). Not detectable by byte comparison. Remaining gap; TCE-like detection would need to run the subject. |
| **No-op / trivial** (not in the literature as such: the *harness* did not apply the mutant, a different threat than an equivalent mutant) | the byte-identical copy. The cheapest invariant: assert `cmp -s original mutant` is false. Many selftests already do it (`land-lock`, `clock-verdict`, `stub-contract`, `host-live-smoke`, `doc-templates`, `nats`); the tool checks that the property holds for the call sites, and that the guard exists is not enough. |
| Redundant / subsumed (a second rule also kills) | the "RED for an unrelated reason" family. Defences already in use: a control run (the unmutated case is GREEN, e.g. `ds-gallery` `mutant`, `web-e2e` `mutant`), and a stated reason regex (the RED must carry the rule's own message). The reason regex is the structural answer; exit-status-only checks are the weak spot. |
| Mutation score | `benchmarks/mutation-baseline.md` counts executed cases, not killed mutants. That is a trend, not a score: it cannot be inflated by equivalents, but equally says nothing about vacuity. |

Consequence: three checks, in increasing strength. (a) The edit changed bytes (this tool, static, cheap). (b) The unmutated
control is GREEN, so a RED belongs to the edit. (c) The RED reason matches the rule's own message, so subsumption by
another rule cannot satisfy it. (a) is automatable repo-wide; (b) and (c) are per-case design and stay a review item.

## The tool

`scripts/mutation-sanity.sh [--root DIR] [--files F...]`, read-only, exit 1 on any finding. For each `*-selftest.sh`:
1. find helper functions that apply a caller-supplied sed expression to a file (`sed [-E|-i.bak] "$N" "$target"`: `mut`, `mutant`,
   `sedf`, `sub`, `mm`, ...);
2. resolve the target to a repo file (the variable's assignment, a `cp` source, or a literal path tail, matched by suffix; an
   ambiguous match is unresolved, not guessed);
3. parse every call site's quoted expression (single-quoted, or double-quoted without `$` expansion), run `sed` on the
   target and compare the bytes: identical = `no-op mutation`, a non-zero sed = `invalid sed expression`.

It is checked against a fixture (one real, one no-op, one dynamic, one invalid; mutation of the tool must go RED).

## Findings on origin/master (388940f0)

`mutation-sanity: 135 checked, 0 no-op/invalid, 315 unchecked, 68 python-style mutators not handled` over 280 selftests.

- **No-op mutations found: 0** among the 135 call sites it could resolve. Expected: the repo's helpers mostly carry their own
  `cmp -s` guard, which is what the 2026-12 validators asked for after earlier finds. The tool confirms the guard holds, it
  does not replace it.
- **Where the blind spots are (honest coverage, 315 + 68 sites NOT checked):**
  - 152 call sites in `card-lint-selftest.sh` and most of the rest in `host-live-smoke`/`card-coverage` build the target from a run-time
    variable or a fixture generated inside the selftest, so the target bytes only exist at run time;
  - 68 python-style helpers (`re.subn`, `str.replace`, `json` edits: `mutant TAG OLD NEW`, `mut NAME regex to`) are not parsed.
    Most assert the pattern matched (`assert n == 1`); that assert is the guard, and there is no static check of its calls;
  - the subsumed-mutation family (b, c above) is outside any static tool: it needs the selftest to run.
- The tool is therefore a **floor**: zero reported is "no known no-op among the checkable sites", not "no vacuous mutation".

## Follow-ups (not done here)

1. A run-time variant: a PATH-shimmed `sed`/python wrapper that logs "input == output" while a selftest runs, covering the
   unchecked sites. Costs a full selftest run per suite, so it belongs to the nightly lane, not the gate.
2. Give every python-style helper the same `assert changed` the sed helpers have (some already do) and list the exceptions.
3. For the subsumed class: prefer a reason regex on every mutant case over exit-status-only checks; a probe could flag a
   `mutant`/`mut` call site whose case asserts only "not GREEN".
