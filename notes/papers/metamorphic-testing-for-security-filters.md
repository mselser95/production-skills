# Metamorphic testing for security filters: a guard has no oracle for new inputs, but it has relations

Front: SE papers. Trigger: the destructive-command guard is a filter (command string in, allow or block out). It has a table of
labelled rows, but the space of equivalent spellings of one command is unbounded. Metamorphic testing replaces the missing
expected output with a relation between two outputs.

## What the literature says (own words)

- Chen, Cheung, Yiu, "Metamorphic Testing: A New Approach for Generating Next Test Cases", HKUST technical report
  HKUST-CS98-01, 1998 (tech report; no DOI cited here). The founding idea: when the correct output of a test cannot be known,
  use a necessary property that links the outputs of several runs. A source input and a follow-up input derived from it by a
  transformation must satisfy a stated relation; a violation proves a fault, a pass proves nothing.
- Chen et al., "Metamorphic Testing: A Review of Challenges and Opportunities", ACM Computing Surveys 51(1), 2018. Covers the
  oracle problem, how relations are found, and how to pick source inputs; the weak point it names is that good relations need
  domain knowledge.
- Segura, Fraser, Sanchez, Ruiz-Cortes, "A Survey on Metamorphic Testing", IEEE Transactions on Software Engineering 42(9), 2016.
  Classifies the field by relation, application domain and tooling; a large share of the work is in numerical, search and
  machine-learning code, and relation discovery is mostly manual.
- Barr, Harman, McMinn, Shahbaz, Yoo, "The Oracle Problem in Software Testing: A Survey", IEEE TSE 41(5), 2015. Places
  metamorphic relations among the answers to a missing oracle (with specifications, N-version and human oracles).
- Classifiers: Murphy, Kaiser, Arias, "Properties of Machine Learning Applications for Use in Metamorphic Testing", SEKE 2008
  (unverified: venue and year from memory). Xie, Ho, Murphy, Kaiser, Xu, Chen, "Testing and validating machine learning
  classifiers by metamorphic testing", Journal of Systems and Software 84(4), 2011. Relations such as permuting the training
  rows or the feature order, or relabelling classes consistently, must not change the prediction.
- Tian, Pei, Jana, Ray, "DeepTest", ICSE 2018: image transformations (blur, brightness, rotation) as label-preserving relations
  for a vision classifier. Ribeiro, Wu, Guestrin, Singh, "Beyond Accuracy: Behavioral Testing of NLP Models with CheckList",
  ACL 2020: invariance tests (a change that must not flip the label), the same shape as a verdict-preserving transform.
- Security filters: Mai, Pastore, Goknil, Briand, "Metamorphic Security Testing for Web Systems", ICST 2020 (unverified: title
  and year from memory). Relations drawn from security properties (an input that was refused must stay refused after a change
  that does not alter its meaning) find bypasses in web filters.

The common pattern for a filter: an INVARIANCE relation, "transform T keeps the meaning, so the verdict must not change". The
transform must preserve meaning for the relation to be valid. A broken transform yields false alarms, not bugs.

## What this repo measured

A metamorphic checker for the destructive-command guard takes each row of the guard's table and applies 11 verdict-preserving
transforms: `; :`, `true &&`, braces, subshell, comment, env prefix, `command`, `if true; then ... fi`, `cd . &&`, whitespace,
and an unparsable suffix. The relation: the verdict on the transformed row equals the verdict on the row.

- On master it found 108 rows where appending ` # note` made `git push` pass (a block turned into an allow).
- The guard stack cut that to 58, and later fixes to 0.
- 4 bypasses remain: a brace or if-wrap hides an env-prefixed command.
- A suffix transform on a row ending in `\` was a FALSE bypass: a trailing backslash continues the line, so the suffix changed
  the command and the transform did not preserve the verdict. The relation was invalid for that input, not the guard wrong.

## Reading the numbers

- 108 to 58 to 0 shows the relation works as a progress meter for one transform; the 4 left show the transform set is not
  closed. Env prefix composed with brace or if-wrap is a pair the single transforms did not reach.
- The `\` case is the literature's warning made concrete: a relation is only as good as its precondition. The fix belongs in the
  transform (skip rows where the suffix is not independent) and not in the guard.
- Zero violations proves nothing about transforms not in the set. A passing run covers 11 relations, not shell semantics.

## Recommendations (each testable)

1. Run the checker in CI on every change to the guard or its table. Test: a mutation that drops the comment handling must turn
   the run RED with the ` # note` rows named.
2. Compose transforms pairwise (all 55 pairs of the 11). Test: the 4 known env-prefix with brace or if-wrap bypasses must
   appear; any new pair violation is a finding.
3. Add relations from shell semantics beyond insertion: quoting equivalents, `$'..'`, line-continuation, `\;` vs `;`.
   Test: each new relation has a hand case that bypasses a deliberately weakened guard.
4. Give every transform a precondition check that the follow-up parses to the same command as the source (for example the
   `\` ending). Test: the `\` row yields "skipped", not "bypass".
5. Add a mirror relation: a transform that must flip or keep a block (an allowed command stays allowed under the 11), so a guard
   that blocks everything cannot pass. Test: an always-block guard is RED.
