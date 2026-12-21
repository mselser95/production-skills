# Batch 9 (expansion: CI by module content, prod-architect, gap auditor) — implementer brief

You implement ONE task of `notes/plans/batch-9.json` (rationale: `notes/plans/batch-9-expansion.md`), both in
/Users/matiasselser/dev/personal/production-skills/.wt/goal. Read your task entry (files = your WRITE-MASK, check,
mutant) and the rationale. ALL rules of `notes/plans/batch-8-brief.md` are binding (container rules, lint-pinned,
check-fast, pinned gitleaks with its exit code checked, mutants RED and asserted applied, `git add --`, never commit,
hand back once ≤ 10 lines, shared registries belong to the wire task: say what T9-wire must register).

Batch 9 additions:
- New Python is stdlib only, run as `python3 -I -B`, and exits non-zero on any error; a gate prints one summary line `N ok`.
- A new selftest is hermetic (no network, no docker inside it), private temp dirs, ≤ the seconds its task states at 1 CPU.
- A gate over the tree is generated from the tree (never a hand-kept list) and compared with its committed output; a ledger
  row needs owner, reason and an expiry date, and a stale or expired row FAILS.
- Cards and skill text are OWN words: never copy text from a book or a paper; cite chapter/section or the paper id.
- Worktree: `git -C /Users/matiasselser/dev/personal/production-skills worktree add -b b9/<task> .wt/b9-<task> origin/master`
  (unless your prompt names another base). Scratch: /Users/matiasselser/.claude-bloxroute/jobs/d1e79d60/tmp/m-b9-<task>/.
- A ledger is keyed by the FINDING (path, rule, message), never by (path, rule): one row must not hide a later finding. An owner is a
  real name (never "unassigned"), an expiry is ≤ 90 days out, and a pinned maximum row count makes "the ledger only shrinks" a check.
- A rule imported from outside (a vendor guide, a paper) is adopted only with evidence that it holds in THIS repo; otherwise drop it
  instead of ledgering its findings (skill-audit ledgered 75 rows of two rules with no basis here, 2026-12-06).
- A converter/validator in front of another tool must AGREE with it, proven end to end over every real input class generated from the
  tree (never accept-then-fail): selection-to-assemble accepted selections that assemble.py refused, and its selftest pinned the bug (2026-12-06).
