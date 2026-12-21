# Cycle 2026-12-21: what hardening the destructive-command guard taught (p413)

Papers SE / security front write-up. The guard is a PreToolUse hook that judges a shell command before an agent runs it
(`docs/destructive-guard.md`). This campaign (the p408 series) hardened it against silent destructive forms. Shas below were
checked with `git cat-file -t` (all commits). Figures that come from the dispatch and were not re-measured here are marked
"(unverified)".

## 1. The denylist ceiling

A denylist of destructive forms never closed. Each fresh-eyes release validation found a new batch of silent destructive
forms: 30, then about 40 (unverified). Almost all of them were also silent on master, so they were not regressions of the
hardening; they were holes that had always been there and had simply not been looked at.

The automated per-commit security reviews told the same story from the other side. For about 25 rounds each commit drew 3 to 7
new parser differentials (a command the guard reads one way and the shell executes another) (unverified count). Fixing a
differential and opening the next one were the same commit.

Lesson: when the number of new findings per round does not trend to zero, the model is wrong, not the coverage.

## 2. What converged

- Blunt allowlist rules. A run-time `>>` target is allowed only from a short list, everything else asks (991b69e9). A path
  operand with a variable is allowed only by one allowlist, with a glob beside an expansion or after the variable asking
  (501b7148, 636ad8e1). The rules are crude and over-ask on purpose; that crudeness is why they stopped leaking.
- Evaluate both readings and ask if either asks. A quoted variable is judged as one word and as split words (7e726f30); the
  two-pass taint judges the literal reading and the unknown reading separately (a6b6ad45). The guard no longer has to know
  which reading the shell will pick.
- Fail closed on unknown options and unknown forms: an option the guard does not model makes the whole command ask.

## 3. What kept leaking

Each of these produced new findings in several consecutive rounds:

- Per-builtin modelling: `declare`, `read`, `printf -v` and the like each have their own way of binding a name, and each
  model missed one.
- Regex quote detection: a regex that decides what is quoted disagrees with the shell on nesting, escapes and heredocs.
- Value-based destination matching: deciding on the text of a destination misses the aliasing; matching by POSITION is what held
  (32523a69: `mv` judged by destination position, `-T` voiding the scratch-root exemption).
- fnmatch for shell globs: fnmatch and the shell's glob grammar are different languages.
- `startswith` checks on structured text, for example a condition such as `always() && false` passing a prefix test.

Common cause: each is a second, partial reimplementation of the shell inside the guard.

## 4. Real regressions and two fail-opens

Review caught two real control regressions in the guard's own earlier fixes; 7e726f30 fixed both: `bash -c "$p"` with a quoted
variable that must be judged split and unsplit, and a quoted `'<<'` that was read as a heredoc.

Two cases where "unknown" was MORE permissive than "known" (a fail-open by construction; descriptions are the campaign's, the
fix shas were not traced here (unverified)):

- the environment model was cleared on a hostile line, so later names looked unbound and therefore harmless;
- the run-time model discarded literals it could not place, so the literal part of a destructive operand disappeared.

Rule that fell out: an unknown value must never judge more leniently than any value it could take.

## 5. Measurement

- Harness: the fixed-stub real-shell harness (32523a69). The earlier one ran stubs concurrently and their records interleaved,
  so a run could attribute one command's effect to another; the fixed harness serialises them.
- Master guard: misses 239 recall rows plus 3 / 1 / 3 cases in the three small suites (unverified).
- Stack at 3637e2fa: 0 bypass on 4 corpora across 3 shells (unverified).
- Cost: held-out false asks rose from 307 to 468 of 1424, and 142 of those are COULD-NOT-PARSE (unverified). Part of the
  safety is bought with questions to the human; a command the guard cannot parse asks.

## 6. Recommendation

1. A guard is a confirmation layer, not a security boundary. It catches mistakes and the common hostile forms; it cannot be
   the only control. Pair it with a sandbox or container so that a miss costs a scratch tree, not the host.
2. Invest in parsing, meaning judging the inner commands (what `bash -c`, `eval`, `xargs`, substitutions will run), rather than
   in exemptions. Every exemption is a new place for the guard's reading and the shell's reading to differ.
3. Prefer blunt allowlists and "ask if either reading asks" to per-builtin or per-form models; accept the false-ask cost and
   measure it (section 5).
4. Every rule change is measured on the corpora, by mutation (the change must be provably load-bearing), by fuzz, and against
   a real-shell harness. A rule that only passes its own hand-written cases is not evidence.

## 7. Parser and directory-option rounds (2026-12-21, later)

Three more rounds taught the same lesson from different sides.

1. An exact reader for `"$( ... )"` spans cleared 50 held-out false asks. A security review then found 6 HIGH fail-opens
   across two rounds:
   - the tokenizer and the new reader disagreed on where a span ends;
   - `${x:-(}` made the reader mis-delimit a span;
   - the "unsure" check covered only part of the text;
   - word counts were compared instead of contents;
   - a TooComplex refusal returned allow.
   Shrunk to the safe subset, the reader cleared 0 rows, so it was dropped.
2. Backslash-newline splicing cleared 10 rows. The review found readers judging different texts: the pre-scans saw the raw
   text and the tokenizer saw the spliced text. Fix: splice once at hook entry, in a blunt safe subset, and replace the
   command, so every reader sees one string.
3. The tar directory-option rules took 4 review rounds. Each round added a case: bundles, `--remove-files`, cumulative `-C`,
   `~`, unknown cwd, `--one-top-level`, `--cd`, `--`, and option values. They ended as "any tar with any directory option
   asks". Package runners with `-C` or `--prefix` that keyed on a name list ended as "any directory option that is not a
   plain relative literal asks".

Measured: held-out asks went from 307 on master to 468 on the stack, then 458 with splicing.

Rule that fell out: every second reader of the same text is a new attack surface. Prefer one reading plus a blunt subset to
"read better". If a rule needs a third review round on the same command family, switch it to always-ask.

## Secret-scanner rule rounds (2026-12-21)

Seven review and validator rounds on the 64-hex key rules each found a new escape:

- Substring line allowlists (root, pub, sha) let a key hide on a line that merely contained one of those words.
- One match spanning key word to hex made the allowlist judge a decoy instead of the key.
- Delegating names to an older rule failed because that rule's own allowlist skipped them: 18 names were flagged by no prod rule.
- An unanchored descriptor suffix matched too much (`...ANDROID` ends in "oid").
- An entropy floor let a zero-filled hex hide a later real key on the same line.
- Free-name manifest and image exemptions were open doors.
- Removing the capture group made gitleaks' global allowlist (`^true|false|null$`, unanchored) judge the WHOLE line, so a `false` anywhere hid the key.
- CRLF and YAML header variants slipped past the two-line rules.

How it ended: one blunt line rule (key word plus 64-hex anywhere). It captures the first run, the last run, and a
hex-digit-plus-delimiter for lines with 3 or more runs. Exemptions are anchored whole-line and fixed-name only. There is
no entropy test for hex. Precision stayed at 107 findings across all rounds. Recall was 120/120 on a synthetic seeded
benchmark, with 0/48 decoys flagged. Accepted residual: a single repeated-letter a-f run.

Lessons:

- This is the same non-convergence as the guard: each fix to a clever reader opened a new gap. Prefer one blunt rule.
- Never let line context become the Secret. If the match includes surrounding words, the allowlist judges the words.
- Exemptions must be whole-line and fixed-name, never substring or free-name.
- A delegation to another rule is only as strong as that rule's allowlist. Check what the target skips.
- Measure every rule change with BOTH a repo-wide precision run and a seeded recall benchmark. One without the other
  hides either noise or escapes.
