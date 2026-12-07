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
| `cite` | the card's primary source: `ddia<E>:ch<NN>[.<section>]` (E = edition digit, `ddia2:ch03`) or `paper:<id>`. Must be a row of the index (`--index`); the base before the first `.` is looked up |
| `edition` | required when `cite` starts with `ddia`; `<E>e` and equal to the cite's edition (`2e`) |
| `evidence` | `strong`, `moderate`, `anecdotal` or `contested` |
| `thresholds` | `stated` or `derived`: a declaration, checked for consistency with the tags, not a gate on them. Every numeric claim (a digit on a `Preconditions:`/`Scale:` line or in a Choose/Avoid bullet) needs a `[cite: ...]` or an `[own: ...]` on that same line, whichever value the header holds. `stated` additionally requires at least one numeric line that carries a `[cite:]`; `derived` (the card holds planning judgements of its own) requires at least one `[own: ...]` tag anywhere in the card body. A number under a `[cite:]` that does not contain it stays a review duty |
| `decision` | one line: the design decision the card informs |
| `tools` | comma-separated module ids of `prod-new/modules/` that implement the choice; read from the tree; may be empty |
| `related` | comma-separated ids of other cards; every one must exist; may be empty |
| `superseded_by` | optional; an existing card id, never the card itself and never a cycle |
| `alternatives` | optional; only the value `none`, which replaces the module-naming rule of `## Alternatives` (see below) |

## Body (second-level headings, each non-empty; headings inside a fence do not count)

- `## When`: a `Preconditions:` line and a `Scale:` line, each with free text. A placeholder
  (`n/a`, `tbd`, `todo`, `none`, `-`) fails unless a reason of at least 5 words follows it.
- `## Choose` (at least 3 bullets) and `## Avoid` (at least 2): BULLETS ONLY. A non-blank line that is
  neither a bullet nor an indented continuation of one fails. Every bullet, nested ones included, ends
  with its own `[cite: <id>[ §section]]` (id grammar and index as for the header `cite`) or `[own: <reason, 5+ words>]` for the card's own heuristic. A `[cite: ...]` anywhere in a card (When lines, Trade-offs, Failure modes included) is checked against the index. Never a number under a `[cite:]` that does not contain it, and may add
  `[tools: id, id]`, checked against the module tree. A tagged code fence may sit in the section.
- `## Trade-offs`, `## Failure modes`: prose or bullets.
- `## Alternatives`: bullets naming what else was considered. Each names a module id of the tree or the
  words `none in tree`, and at least one names an existing module id. A card with header
  `alternatives: none` instead explains in 10 or more words why nothing else applies.

## What makes a card applicable

A card is a rule someone can apply on Monday, not generic advice. So: the `Scale:` line holds a number or
a comparison word (digit, above, below, over, under, more than, less than, at least, at most, exceeds,
beyond, per), unless it is the `n/a` form with a reason; `Preconditions:` names the checkable state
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

A reason is arithmetic (`a x b = c`), a mechanism (what breaks and why) or a stated assumption (`assuming X`). It is not a
status label. Two library-wide rules back the 5-word floor, because a length rule alone is passed by appending one clause:
- No tail of 4 or more words (or a whole reason) may end more than 8 reasons across all cards (measured maximum on the
  69 cards when the rule landed: 7). A repeated clause is padding; write each reason for its own claim.
- A reason made only of numbers, units and this closed label vocabulary (planning, heuristic, figure, threshold, rule,
  practice, tuned, per workload, not from a source, ...) is filler ("planning heuristic, tune per workload", "the 20 to 1
  ratio is our rule of thumb"), unless it holds arithmetic (`=` or `a x b`). Filler reasons are capped by `# max-filler: N` in
  `ratchet.tsv` (45 on landing: they exist on master and are not rewritten here); the number may fall, never rise.

## Source coverage (`scripts/card-coverage.sh`)

A source of `index.tsv` is covered when it is the header `cite:` of a live card, or is cited by at least 2 distinct
decision-bearing bullets (Choose, Avoid, Failure modes bullets; Alternatives, When lines and prose never count) across live
cards. Otherwise it needs a dated ledger row. Sources covered by exactly the minimum (one header card and no bullet, or exactly
2 bullets) are listed as `THIN` and their count is capped by `# max-thin: N` in `ratchet.tsv`. `--report` prints one line per
source with the cards that made it covered.

## Own words

A quoted span of more than 25 words fails. Spans counted: straight or curly double quotes, single
quotes, backticks, `*italics*`, `_italics_`, non-code fences, indented blocks, HTML comments, and `>` blocks (blocks separated only by
blank lines count as one span), after joining lines. The lint cannot prove originality; a human
spot-checks summaries, and no source text is stored.

## Running it

`python3 -I -B scripts/card-lint.py DIR --index prod-architect/cards/index.tsv [--also OTHERDIR]`.
Without `--index` the lint fails unless `--no-index` is passed explicitly.
