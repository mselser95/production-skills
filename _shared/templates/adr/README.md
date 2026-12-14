# Architecture decision records

One file per decision, kept in the repo next to the code it governs
(`docs/adr/` in a scaffolded service). Start from `0000-template.md`.

## Numbering

- File name: `NNNN-short-slug.md`, four digits, lowercase slug, no gaps
  reused. The next number is the highest existing number plus one.
- The number is assigned when the file is created and never changes, even if
  the title does. Do not renumber after a merge conflict: take the next free
  number and update the heading.
- `0000-template.md` is the blank form and is never filled in place.

## Status

Exactly one of: `proposed`, `accepted`, `rejected`, `deprecated`,
`superseded`. The line is `Status: <word>` with nothing after the word; the
replacement is named on its own `Superseded by:` line, never in the status.

- `proposed`: under review; may still be edited freely.
- `accepted`: in force. The body is frozen except for typo fixes; a change of
  mind is a NEW record.
- `rejected`: considered and declined; kept so the question is not re-asked
  blind.
- `deprecated`: no longer applies and nothing replaces it.
- `superseded`: replaced by another record.

## Superseding

1. Write the new record. In its Context, name the old one (`ADR-0007`) and say
   what changed.
2. In the old record change only the status line to `Status: superseded` and
   add a line `Superseded by: ADR-0012`.
3. The new record may carry `Supersedes: ADR-0007`.

A `superseded` record without a `Superseded by:` line is a dangling decision
and fails the checker, as does a record that names itself.

## Checking

`python3 -I -B scripts/doc-template-check.py adr docs/adr/0003-x.md` fails on
an unfilled `{{...}}` placeholder, a missing or empty section, a status outside
the set above, a file name not of the form `NNNN-slug.md`, a `superseded`
record without `Superseded by:`, fewer than two options or an option without
`rejected because`, a missing `Reversal level: R0..R4 <estimate>` header or an option without `(reversal R0..R4)`, and a reversal trigger that starts with none / n/a / no / nil / nothing /
tbd / unknown and names no condition (a condition word such as if, when,
unless, once, after, exceeds, above, below, more than, less than, or a < / >
sign). "None at this time." fails; "None until p99 exceeds 200 ms for a week."
passes. The checker only rejects an empty trigger; a reviewer judges whether the
condition is observable ("None until hell freezes over." passes the checker).
