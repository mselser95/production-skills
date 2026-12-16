# A guard is graded on commands it did not see, and on what a user still reads (2026-12-16)

Front: SE papers / security. Trigger: the destructive-command guard (`_shared/hooks/destructive-guard.py`) reported 8% false asks
on `_shared/hooks/tests/commands.tsv`, a corpus its author wrote beside it; on 1,420 real commands extracted from this repo it
asked on 34% (27% after the p314 narrowing), and its recall is unmeasured: 3 destructive commands in the set, 0 missed, no sample
(`notes/cycles/2026-12-16-guard-heldout.md`).

Marks: **read** = abstract fetched 2026-12-16 (arXiv abstract page, Crossref or OpenAlex record, USENIX presentation page);
nothing was read in full, so every claim is the abstract's. DOIs resolve in Crossref; the arXiv id resolves on arxiv.org.

## Sources (ids in `prod-architect/cards/index.tsv`, all new)

1. Cui et al., "OR-Bench: An Over-Refusal Benchmark for Large Language Models", arXiv 2405.20947, 2024,
   https://arxiv.org/abs/2405.20947 (`paper:over-refusal-benchmark-llm`). Safety alignment brings over-refusal of innocuous
   prompts; measuring it needs prompts built to elicit it (80,000 generated, about 1,000 hard ones) plus 600 toxic prompts so that
   indiscriminate refusal does not look good. Card: `guard-measure-overrefusal-on-real-commands`.
2. Johnson, Song, Murphy-Hill, Bowdidge, "Why don't software developers use static analysis tools to find bugs?", ICSE 2013,
   https://doi.org/10.1109/ICSE.2013.6606613 (`paper:why-developers-dont-use-static-analysis`). 20 interviews: false positives and
   the way warnings are presented are barriers to use. Card: `guard-parse-failure-asks-are-false-alarms`.
3. Akhawe, Felt, "Alice in Warningland", USENIX Security 2013,
   https://www.usenix.org/conference/usenixsecurity13/technical-sessions/presentation/akhawe (`paper:alice-in-warningland`). Over 25
   million warning impressions in Firefox and Chrome telemetry: users continued through a tenth to a third of most warnings and
   through 70.2% of Chrome's SSL warnings, so the design of one warning changes behaviour. Card: `guard-false-ask-rate-budget`.
4. Anderson, Kirwan, Jenkins, Eargle, Howard, Vance, "How Polymorphic Warnings Reduce Habituation in the Brain", CHI 2015,
   https://doi.org/10.1145/2702123.2702322 (`paper:polymorphic-warnings-habituation-fmri`). fMRI shows a dramatic drop in visual
   processing after only the second exposure to a warning, falling further after; a warning that changes its look resists it.
   Card: `guard-repeat-ask-habituation`.
5. Allamanis, "The adverse effects of code duplication in machine learning models of code", Onward! 2019,
   https://doi.org/10.1145/3359591.3359735 (`paper:code-duplication-ml-models-of-code`). Metrics measured on duplicated corpora are
   inflated by up to 100% against de-duplicated ones. Card: `guard-heldout-corpus-hygiene`.

Not added: ShellCheck-specific research (no abstract fetched that measures its false-alarm rate); ToolEmu (Ruan et al., arXiv
2309.15817: 68.8% of LM-judged agent failures valid) was read but evaluates agents, not a permission guard's ask rate.

## Where each lands

| Source | Implication for the guard | Files |
|---|---|---|
| OR-Bench | Report false asks per command shape beside recall on a toxic set | `_shared/hooks/tests/heldout-run.py`, `_shared/hooks/tests/commands.tsv` |
| Johnson | Triage asks by reason; a parse failure is not evidence of danger; show the reason | `_shared/hooks/destructive-guard.py`, `docs/destructive-guard.md` |
| Akhawe, Felt | A stated ask budget, and the answer to each ask logged | `_shared/hooks/tests/heldout-run.py` |
| Anderson | The second sighting of one text is the last read; make the first line carry command and target | `_shared/hooks/destructive-guard.py` |
| Allamanis | Dedupe the held-out set, never tune on graded commands, add a non-author source | `_shared/hooks/tests/heldout-gen.py` |

## The three rules

1. **Grade the guard on commands it was not written against, per shape, with recall on a separate toxic set.** The headline is
   the plain-command rate (11.8% in the p306 run) with its Wilson bound, never one pooled number; the held-out set is de-duplicated,
   disjoint from the tuning corpus, and gets a second, non-author source (agent session logs, secret-scanned). Recall comes from a
   generated or incident-sourced toxic set, not from 3 destructive commands in a script extraction. Cards:
   `guard-measure-overrefusal-on-real-commands`, `guard-heldout-corpus-hygiene`. (Cui, Allamanis.)
2. **An ask means a destructive construct was found, not that the parser gave up.** Triage false asks by reason and fix the
   largest first (400 of 486 were one reason); keep asking on an unparsed text that contains a destructive word, and prove each
   narrowing against the adversarial corpus with 0 ask-to-allow flips. Card: `guard-parse-failure-asks-are-false-alarms`.
   (Johnson.)
3. **An ask repeated is an ask unread: budget the rate and vary what the ask says.** Put the command's destructive word and target
   in the first line, log the answer and the per-session count per reason, and fail the held-out run when the upper bound of the
   plain-command false-ask rate passes the budget. Cards: `guard-false-ask-rate-budget`, `guard-repeat-ask-habituation`.
   (Akhawe and Felt, Anderson.)

## Target false-ask rate

The sources do not support a number. Anderson et al. give a direction (attention falls sharply from the second exposure to the
same warning), and Akhawe and Felt give behaviour of browser warnings (continue rates 10% to 70%), none of it an acceptable
false-alarm rate for a command guard, and none measured on agents or developers at a shell. Johnson et al. report false positives
as a barrier without a threshold. So the budget is an assumption, recorded as such in the cards: for plain commands, an upper
95% bound of 5% false asks (own; today 11.8%), and no single reason above 25% of a session's asks. Both are to be replaced by a
measured continue rate once the guard logs the answers.

Not done here: no change to `_shared/hooks/` (other agents own it); the ask log, the budget gate and the non-author source are
described in the cards as "none in tree".
