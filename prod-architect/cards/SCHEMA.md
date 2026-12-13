# Decision card schema (prod-architect)

One card per DDIA chapter and per paper. A card answers one question: which choice does this source
inform, and when. Cards are written in OWN words. Never copy text from a book or a paper; cite the
chapter/section or the paper id instead. `scripts/card-lint.py` enforces everything below.

Layout: `<id>.md` anywhere under a cards directory (`ddia/`, `papers/`; subdirectories are walked).
The file stem equals the `id`. The only other files allowed, by exact name, are `SCHEMA.md` and
`index.tsv`, `coverage-ledger.tsv` and `ratchet.tsv`. Dotfiles (names starting with `.`, such as editor swap files) are not cards: the lint skips them and prints `NOTE skipped dotfile <path>` to stderr for each `.md`; anything that lists cards must exclude them too (`! -name '.*'`). A card file that cannot be read (permissions, or gone mid-run) is reported as `<path>: unreadable: <ErrorType>`; the other cards are still linted and the run exits 1. Any other file, any symlink, and any `*.MD`/`*.markdown` file fails.

## Header (between two `---` lines, `key: value`, one line each; a repeated or unknown key fails)

| key | rule |
|-----|------|
| `id` | `[a-z0-9][a-z0-9-]*`, unique across the linted directories, equals the file stem |
| `cite` | the card's primary source: `ddia<E>:ch<NN>[.<section>]` (E = edition digit, `ddia2:ch03`) `paper:<id>` or `doc:<id>` (vendor documentation, see "Vendor documentation"). Must be a row of the index (`--index`); the base before the first `.` is looked up |
| `edition` | required when `cite` starts with `ddia`; `<E>e` and equal to the cite's edition (`2e`) |
| `evidence` | `strong`, `moderate`, `anecdotal` or `contested` |
| `thresholds` | `stated` or `derived`: a declaration, checked for consistency with the tags, not a gate on them. Every numeric claim (a digit on a `Preconditions:`/`Scale:` line or in a Choose/Avoid bullet) needs a `[cite: ...]` or an `[own: ...]` on that same line, whichever value the header holds. `stated` additionally requires at least one numeric line that carries a `[cite:]`; `derived` (the card holds planning judgements of its own) requires at least one `[own: ...]` tag anywhere in the card body. A number under a `[cite:]` that does not contain it stays a review duty |
| `decision` | one line: the design decision the card informs |
| `tools` | comma-separated module ids of `prod-new/modules/` that implement the choice; read from the tree; never empty: when no template applies, the one value `none` says so (alone, never beside a module id), and the card's `## Alternatives` then states what is missing in the tree. A module that is a tool of no live card's decision (header `tools:` or a `[tools:]` on a Choose bullet; an Alternatives mention or a `[tools:]` on an Avoid bullet does not count) fails the coverage gate unless ledgered |
| `related` | comma-separated ids of other cards; every one must exist and must list this card back (reciprocal); may be empty |
| `superseded_by` | optional; an existing card id, never the card itself and never a cycle; the near-copy check skips that one pair (a card and the card it names), never a third card |
| `alternatives` | optional; only the value `none`, which replaces the module-naming rule of `## Alternatives` (see below) |

## Body (second-level headings, each non-empty; headings inside a fence do not count)

- `## When`: a `Preconditions:` line and a `Scale:` line, each with free text. A placeholder
  (`n/a`, `tbd`, `todo`, `none`, `-`) fails unless a reason of at least 5 words follows it.
- `## Choose` (at least 3 bullets) and `## Avoid` (at least 2): BULLETS ONLY. A non-blank line that is
  neither a bullet nor an indented continuation of one fails. Every bullet, nested ones included, ends
  with its own `[cite: <id>[ §section]]` (id grammar and index as for the header `cite`; a `doc:` cite may add `§section`) or `[own: <reason, 5+ words>]` for the card's own heuristic. A `[cite: ...]` anywhere in a card (When lines, Trade-offs, Failure modes included) is checked against the index. Never a number under a `[cite:]` that does not contain it, and may add
  `[tools: id, id]`, checked against the module tree. A tagged code fence may sit in the section.
- `## Trade-offs`, `## Failure modes`: prose or bullets.
- `## Trade-offs` also holds a `Reversal trigger:` line (plain or a bullet): the measured value at which the decision flips. It names a number (a digit outside brackets) and its source, a `[cite: ...]` or an `[own: <reason, 5+ words>]` that says the number is an assumption and why. A card without it fails; a number nobody can source is written as an `[own:]` assumption, never left bare.
- `## Alternatives`: bullets naming what else was considered. Each names a module id of the tree or the
  words `none in tree`, and at least one names an existing module id. A card with header
  `alternatives: none` instead explains in 10 or more words why nothing else applies.

## What makes a card applicable

A card is a rule someone can apply on Monday, not generic advice. So: the `Scale:` line holds a digit (a numeric
threshold; a comparison word alone no longer passes), unless it is the `n/a` form with a reason; `Preconditions:` names the checkable state
(read to write ratio, staleness budget in seconds, replica lag bound); every failure mode says how to
detect it (the metric or alert); Alternatives point at real modules; where a tool exists, one tagged config
snippet shows the choice as settings. The lint does NOT check that a snippet is present (some decisions have no tool, so none is
mandatory); that it is real configuration of a real tool, not pseudo-config, is a REVIEW duty, as is its originality.

## Code in cards

A ``` fence tagged with one of yaml, json, toml, sql, sh, bash, go, rust, python, js, ts, java, kotlin,
cs, php, ruby, elixir, cpp, scala, promql, hcl, proto, dockerfile, ini is CODE: at most 40 lines. The
lint BOUNDS how much natural language a code fence can carry; it cannot prove the text is original, which
stays a review duty. Natural-language words are alphabetic tokens of 2 or more letters found in (a)
comments (`#`, `//`, `--`, `;`, `/* */`, by language), (b) string literals (single, double, backtick,
sql `$$..$$`, sh/ruby heredoc bodies) and (c) yaml/ini/toml scalar values holding 4 or more such words,
whatever punctuation the line has. A line outside comments and literals with 3 or more DISTINCT words from the
function-word list (the, a, an, of, that, this, these, those, it, its, are, was, were, be, been, which, to, for, from,
their, there, than, because, should, would, can, will, you, we; deliberately without and/or/in/on/as/by/is/with/not/if/
when, which are code keywords) is a prose line: all its words count toward the fence total (`_` and `-` split words).
Every yaml/ini/toml value with 2 or more words of 3+ letters counts all its words (`image: postgres` adds nothing).
At most 10 in any one comment line, literal or value, 60 in the whole fence, and per card at most 3 fences and 120
such words across all fences. Keys, identifiers and keywords outside comments and literals are not counted. Every other
fence (untagged, `text`, an unknown tag, `~~~`), every indented code block (4 spaces or a tab after a
blank line) and every HTML comment is a quoted span with the 25-word cap below.

## Reasons (`[own: ...]`), checked across the whole library

A reason is arithmetic (two operands and an operator that changes the value, such as `30 x 24`; `x1`, `+0`, `/1` do not count),
a mechanism (what breaks and why) or a stated assumption (`assuming X`). It is not a status label. The 5-word floor is backed by
two library-wide rules, which are TRIPWIRES against mass padding and not proof of quality: the technical review is the control.
- No clause of 3 or more words may START or END more than 10 reasons across all cards (case-insensitive; measured maximum on the
  69 cards when the rule landed: 10 for a tail, 7 for a head). A clause repeated verbatim is padding. Padding with unique clauses, 2-word clauses, rotating
  many distinct clauses, or paraphrases still passes: that is the stated limit of a tripwire.
- A reason is filler when, after removing numbers and units, what is left is SOLELY one of a short pinned list of stock label
  phrases (`FILLER_PHRASES` in the lint, the ones measured on the cards: "planning heuristic, tune per workload", "reversal rule
  from operating practice", ...). A stated assumption or a derivation in words ("assumed 1000 rps per workload", "the target is
  99.9% per 30 days") is never filler. A REWORDED stock label is not caught either; only the exact list is. Filler reasons are
  capped by `# max-filler: N` in `ratchet.tsv` (45 on landing: they exist and are not rewritten here).
- The header `cite:` source must be cited by at least one Choose/Avoid/Failure-modes bullet of the same card, otherwise it is a label
  and not a basis. Cards that do not yet comply are capped by `# max-header-unbacked: N` (14 on landing).

`ratchet.tsv` holds the numbers. Every `max-*` there (and the ledger's `max-rows`) may fall and never rise past the value on the
base ref (`card-coverage.sh --base REF`, default `origin/master`; unreadable base is a NOTE locally and a FAIL when `CI=true`);
a rise needs a line `# raise: <key> <old>-><new> <reason of 5+ words>` in the same file, which the gate prints. The line authorises a rise only in the change that makes it: it must be NEW (absent on the base ref) and its numbers must equal base -> current. A new line that matches no change (parked for later, or reworded) is an error; a line already on the base authorises nothing and only prints a NOTE (delete it at leisure), so master stays green after a merge. Duplicate keys,
non-digit and absurd (over 6 digits) values are errors. When a count falls below its ratchet the lint prints a NOTE: tighten it.

- A card may not share more than 60% of its decision bullets (tags stripped, identical or within 2 words) with ONE other card:
  a near copy covers nothing and is not a card (measured maximum on the 69 cards: 8%). Tripwire: a real rewrite passes.

## Source coverage (`scripts/card-coverage.sh`)

A source of `index.tsv` is covered iff (a) decision bullets (Choose, Avoid, Failure modes) cite it in 2 or more DISTINCT live
cards, or (b) it is the header `cite:` of a live card that also cites it in one of its own decision bullets. A bullet counts once
per source whatever its number of tags; an identical bullet counts once across the whole library (a card copied under a new id covers nothing); struck-through (`~~..~~`), backticked
or double-quoted text, Alternatives, Trade-offs and When lines never count. Everything else needs a dated ledger row (expiries are
staggered in cohorts; `max-rows` is a pin equal to the row count). Sources covered by exactly the minimum are listed as `THIN` and
capped by `# max-thin: N`. `--report` prints one line per source with the cards that made it covered.

## Vendor documentation (`doc:<id>`)

The authoritative source of an operational threshold (a connection cap, a per-partition rate, a retention age, a fsync window) is
usually the vendor's own page, not a book or paper. `doc:<id>` (`[a-z0-9-]+`, no dot) cites one such page. Its row in `index.tsv`
has 9 tab-separated columns, none empty: `id`, `title`, `vendor`, `version` (the product version or `docs latest, as of <date>`),
`url` (https), `accessed` (YYYY-MM-DD, the day the page was read), `section` (the heading or paragraph that holds the figure),
`authoritative_for` (comma-separated card ids) and `figure` (the number as the page states it, with a digit). The number must
appear in that section: reading the page is the duty, `card-lint` checks the row's shape and the wiring, not the page.
Rows are headed by a `# doc rows` comment line that names the columns.

Coverage rule (decided, not inherited from the 2-card rule): a book or paper is covered by breadth (2 cards), because its value is
the range of decisions it informs. A doc is covered by ONE live card, because a doc is cited for one number on one card, and
demanding a second card would invite a padding bullet. So a doc row is covered iff a live (not superseded) card in its
`authoritative_for` column exists; the lint proves that card cites it, and refuses a doc cited by a card its row does not list
(so a doc cannot drift into a decision it was not read for). A doc row is never THIN, and a Reversal trigger citation counts here
(it does not for books and papers). A row that no live card backs needs a ledger row like any other source. A doc may name several cards.

## Measured sources (`bench:<id>`)

When no paper or vendor page states a threshold, the repository measures it. `bench:<id>` (`[a-z0-9-]+`, no dot) cites one such
measurement. Its row in `index.tsv` has 9 tab-separated columns, none empty: `id`, `title`, `harness` (a repo-relative path to
the script that runs it), `results` (a repo-relative path to the file it wrote), `seed` (an integer), `statistic` (the key of one
`key = value` line of the results file), `scope` (5+ words: what does NOT transfer to production), `authoritative_for` (comma-separated
card ids) and `figure` (the value, with a digit). `card-lint` checks the shape, that both paths are plain relative files of the
repository (no `..`, no absolute path; root = the repo, or `$CARD_LINT_ROOT` for the selftest), and that the results file still
holds the exact line `statistic = figure`, so an edited figure or a stale results file is RED. Rerunning the harness and its
tolerance are the harness README's duty (`benchmarks/card-thresholds/README.md`). Wiring and coverage are the `doc:` rules: the row
is cited only by the cards it lists, each of which must cite it, and ONE live listed card covers it (never THIN). Rows are headed by a
`# bench rows` comment line that names the columns.

## Own words

A quoted span of more than 25 words fails. Spans counted: straight or curly double quotes, single
quotes, backticks, `*italics*`, `_italics_`, non-code fences, indented blocks, HTML comments, and `>` blocks (blocks separated only by
blank lines count as one span), after joining lines. The lint cannot prove originality; a human
spot-checks summaries, and no source text is stored.

## Running it

`python3 -I -B scripts/card-lint.py DIR --index prod-architect/cards/index.tsv [--also OTHERDIR]`.
Without `--index` the lint fails unless `--no-index` is passed explicitly.
