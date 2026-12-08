# skill-audit.py: what it checks, from which source, and what it cannot see

`python3 -I -B scripts/skill-audit.py` is the gate `skill-audit` in `scripts/evidence-record.sh` GATES (group `main`):
`make gates` and `make check-fast` run it, so CI runs it on every PR. Its selftest is `scripts/tests/skill-audit-selftest.sh`.
Exit 1 = a FAIL line; `WARN` lines are advisory and never change the exit code. The ledger
`benchmarks/skill-audit-ledger.tsv` (`max-rows: 0`) may only shrink.

Sources: [1] Anthropic, "Skill authoring best practices"; [2] Claude Code sub-agent/skills frontmatter docs;
[3] this repo's own rules.

| Rule | Level | Source | What it enforces |
|---|---|---|---|
| name-format | FAIL | [1] | `[a-z0-9-]`, at most 64 chars, no reserved words |
| name-dir | FAIL | [1], Agent Skills spec | name equals the directory name; a missing name is a finding |
| name-hyphen | FAIL | Agent Skills spec | no leading or trailing hyphen, no `--` |
| desc-missing / desc-len / desc-xml | FAIL | [1] | non-empty, at most 1024 chars, no XML tag |
| desc-when | FAIL | [1] | says WHEN to use the skill (a "Use when" style cue) |
| desc-no-exclusion | FAIL | [3] | says when NOT to use it: a "not for <phrase>" clause or a hand-off naming another existing skill |
| desc-voice | FAIL | [1] | third person: no me/my/myself/we/our/ourselves/you/your/yourself/yourselves/lowercase us, and no pronoun "I" (followed by a lowercase word or 'm/'ll/'ve/'d, not after Phase/Type/Class-style nouns, not before `/` or `-`) outside the exempt quote forms |
| desc-time | FAIL | [1] | no "as of", "new in", "newly", "currently", "recently", "now supports", "at the moment", "for now" (not inside a hyphenated compound), and no year after in/since/as of/until/by or a month name, or as YYYY-MM; a number followed by a listed quantity noun or unit (in 2048 shards, until 2030 ms; the list is explicit, so "in 2025 skills changed" stays RED) and a bare number such as port 2049, RFC 2119 or a 2048-entry cache is never a date |
| trigger-dup | FAIL | [3] | no trigger phrase shared verbatim by two skills |
| trigger-overlap | FAIL | [3] | "Use when" clauses sharing at least 4 normalised words and 60% of the smaller set, neither description naming the other skill |
| trigger-overlap-warn | WARN | [3] | the same at 20% and 2 words; calibrated so cross-referenced real pairs (up to 0.27) are quiet |
| body-lines | FAIL | [1] | body at most 500 lines |
| body-budget | WARN | [1] | body over 400 lines: move long material to `references/` |
| body-time | WARN | [1] | dated-claim phrases in the body ("as of 2025", "new in", "recently", "now supports") |
| link-missing / orphan-ref / ref-depth / stale-path | FAIL | [1], [3] | links resolve, every reference is reachable from SKILL.md (or install.sh / an agent), one hop deep, backticked repo paths exist |
| install-missing / install-extra, skill-nested, skill-md-missing | FAIL | [3] | the `install.sh` skills list and the directories agree |
| agent-field / agent-model | FAIL | [2] | agents carry name (= file stem), description, tools and a model alias |

Exempt quote forms for desc-voice, desc-time and body-time (blanked per line; a quote never spans lines): "straight double",
curly double and curly single quotes, 'single quotes' (only when the opening mark does not follow a word character, so the
apostrophe of "don't" opens nothing), and backticks of any run length. Stemming for the overlap rules strips -ing/-ed/-es/-s
and a trailing e, so candidate/candidates and generate/generating meet.

Not rules, on purpose: a table of contents on long references, reference nesting through `preamble.md`, consistent terminology
(not mechanically checkable).

## What it cannot see

- Whether a description actually TRIGGERS on the right requests and stays quiet on the wrong ones. The overlap rules compare
  keywords of the "Use when" clauses; they are a hermetic stand-in. Real trigger quality needs the eval harness under
  `benchmarks/eval/` with a live model, which this tool never runs.
- Meaning: a description can pass every rule and still mislead; a body can contradict a gate.
- Voice is detected by pronoun words only (a sentence-final "I" is missed); imperative or "Use this to ..." phrasing is not flagged.

## Known advisory findings on the real tree (2026-12-08)

`prod-bootstrap` (body 422 lines) and `prod-new` (473) are over the 400-line advisory line. `prod-curate` and `prod-test-synth`
(both candidate-lane skills) overlap 0.22 on "candidate, invariant" and name each other nowhere.
