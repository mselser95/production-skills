# Metamorphic relations, grammar fuzzing and WAF transforms for security filters (2026-12-21)

Question: when a filter (command guard, WAF, secret scanner) has no oracle for "should this input be blocked", what testing
techniques give one, and how do they map to our guard? Sources are cited from memory; nothing was fetched this session, so
URLs and DOIs are omitted and uncertain details are marked (unverified). The differential half (bash, dash and zsh as oracles,
parser differentials) lives in `notes/papers/2026-12-16-parser-differentials.md` and is not repeated here.

## 1. Sources

1. Chen, Cheung, Yiu, "Metamorphic testing: a new approach for generating next test cases", HKUST technical report, 1998
   (unverified: year and venue). When no oracle exists for one output, check a relation between the outputs of related inputs.
2. Segura, Fraser, Sanchez, Ruiz-Cortes, "A survey on metamorphic testing", IEEE TSE 42(9), 2016 (unverified: volume). Surveys
   relation identification, generation and the oracle problem; relations are usually found by hand from the domain.
3. Holler, Herzig, Zeller, "Fuzzing with code fragments", USENIX Security 2012 (unverified: exact title). Recombines fragments of
   known-bad inputs to reach deeper into a parser than random bytes do.
4. Godefroid, Kiezun, Levin, "Grammar-based whitebox fuzzing", PLDI 2008. Drives the fuzzer from the input grammar so mutants
   pass the lexer and reach the logic (unverified: detail).
5. Demetrescu, Argyros, Keromytis et al. on WAF evasion by transformed payloads, and Appelt, Nguyen, Briand et al. on
   machine-learning-driven testing of SQL-injection filters (unverified: author lists and years). Payloads rewritten by
   semantics-preserving transforms (case, comments, encodings, whitespace substitutes) still reach the target and slip past the filter.
6. McKeeman, "Differential testing for software", Digital Technical Journal 10(1), 1998: covered in the 12-16 note's frame, not here.

## 2. What each technique gives a filter

- **Metamorphic relation.** A filter's verdict is a function of meaning, so a transform that preserves meaning must preserve the
  verdict. Relation: `verdict(T(x)) == verdict(x)` for every semantics-preserving T; for a monotone T (adding a harmless
  prefix) `verdict(T(x)) >= verdict(x)` in severity. No labelled corpus is needed beyond the seed.
- **Grammar-based fuzzing.** Generates inputs that are valid for the reader the attacker targets, so the filter cannot reject them
  as noise. Its weakness is coverage of the grammar's corners, which a seed corpus supplies.
- **WAF transform research.** The attacker's tool is a transform catalogue; the defender can run the same catalogue as a test.
  The finding repeated across this line is that filters fail on the transforms nobody listed, not on the listed ones.

## 3. Mapping to this repo (paths unverified: those tools are not on master at 2026-12-21)

| Technique | Our artifact | Relation or oracle |
|---|---|---|
| Metamorphic relations | the guard's metamorphic checker, 20 transforms (quoting, `\` newlines, brace and variable splits, `env`/`command` prefixes, `;`-vs-newline, and similar; list unverified) | verdict(T(x)) is not weaker than verdict(x) for each blocked seed x |
| Grammar fuzzing | `guard-fuzz --shapes-only` | generates command shapes from the recognized grammar, not byte noise; `--shapes-only` skips payload mutation and checks structure |
| Family oracle | `family-oracle` | groups rows by command family (rm, git push, sql, ...); a family's verdict must agree across all its spellings, so one blocked member is an oracle for the rest |

Reading the table: the checker fixes the transforms, the fuzzer widens the shapes, and the family oracle supplies the seed
verdicts that the other two cannot invent. Only the checker is a metamorphic test in Chen's sense; the family oracle is an
equivalence-class oracle, and the fuzzer is generation.

## 4. Today's lesson and ADR-0008

Every second reader of the same text was a bypass source: the guard's lexer versus the shell (the 12-16 note), a scanner's
regex versus the archive's real bytes, a summary versus the log it summarised. Metamorphic transforms found the readers we had
thought of; each new reader needed its own transform. ADR-0008's blunt-rule policy (block the whole family on a coarse match
and accept false positives; content unverified) trades precision for fewer readers: a coarse rule has fewer places where two
parses can disagree. The cost is the false-positive side, tracked in `notes/papers/2026-12-16-guardrail-false-positives.md`.

## 5. Limits

- Relations are written by hand (Segura), so the checker's 20 transforms are our model of the attacker, not the attacker's.
- A metamorphic pass proves invariance under T, not correctness of x; a seed the guard wrongly allows stays allowed in all variants.
- Grammar-based fuzzing explores the grammar we wrote; constructs outside it are exactly the ones the shells accept.

## 6. Next steps (measurable)

1. Count transforms per relation class and publish the number beside the checker's pass count; target: every class in the
   ADR-0008 family list has at least 2 transforms (today 20 total, class split unmeasured).
2. Add a mutation score for the checker: delete one transform's effect from the guard (a deliberate hole) and require RED for
   each of the 20; report killed/20.
3. Feed every bypass found by shell-diff back as a new transform candidate; metric: bypasses found by the fuzzer that no
   existing transform would have caught, per month, aiming at 0 repeated classes.
4. Run `guard-fuzz --shapes-only` with 3 fixed seeds in CI and record shapes generated and distinct verdicts; fail if the
   distinct-shape count drops by more than 10 percent between runs.
5. Measure family-oracle disagreement rate (rows in one family with different verdicts); target 0 unexplained, every
   disagreement carried by a named exception row.
