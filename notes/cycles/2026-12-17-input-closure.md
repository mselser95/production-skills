# 2026-12-17 -- static input closure for suite-inputs rows (p390): closed, retired

## Outcome
A static proposer (`scripts/suite-input-closure.py`) was built to narrow the `.` rows of `benchmarks/suite-inputs.tsv` and then
retired. It never lands. Narrowing must come from MEASURED traces: `scripts/suite-inputs-check.sh` (strace) in CI. What lands is
the confirmation wrapper `scripts/suite-inputs-confirm.sh` and this note.

## Why it was tried
190 of 219 suites carried a `.` column (not yet measured; tool output at 2800b793, per 4180c292), weight 4199 of 4693 CPU-s: the
content gate selected about 87% of the CPU on every commit and saved about 13%. History of the figure: the first run (master
388940f0) counted 188 of 217 suites and weight 4193 of ~4700; two suites were added since, so every figure here uses 190 of 219.

## Trajectory: narrowable suites of 190 unmeasured
49 -> 23 -> 18 -> 0.
- 49: first version, following only literal sourcing and invoked scripts.
- 23: a path word with a variable it cannot bind, and a non-literal argument to a positional-reading script, now force `.`.
- 18: blunt fail-closed rules (`cd`, bare repo names, literal-bound path vars, config-reading tools, git history/index reads).
  A validator had found proposals of "just the suite file" that missed real reads (`cat VERSION`, `cat .env`, `cd sub; cat in.txt`,
  `gitleaks detect --no-git`, `git log`).
- 0: the follower had skipped sourced engines because of their `*-selftest*` names (16 of the 18 were narrowed on a 6-line wrapper).
  Following every sourced or executed file, and switching the blocklists to an allowlist of input-transparent commands (any git
  subcommand, `python3 -m|-c`, `bash -c`, a variable as command all force `.`), left nothing narrowable.

## Why static closure fails for this repo
- Sourced cores: the real work sits in engines the thin wrapper sources (`*-selftest-core.sh`), so the wrapper text says nothing.
- `cd`: after a `cd` every relative path means something else; the target is a runtime value.
- `make`: reads `Makefile`, includes, and whatever the recipes read.
- `git`: HEAD, the index, config and history are inputs no path names.
- Config-reading tools (gitleaks, shellcheck, actionlint, ruff, go, cargo, npm, pytest, docker, ...): they read implicit config and
  walk the cwd tree.
Each rule needed to stay safe forces `.`, and together they cover every suite. A narrowed row is a cache-correctness claim; an
over-approximation that is always the whole tree adds maintenance and no value.

## What to do instead
Narrow from measured traces only. `scripts/suite-inputs-check.sh` (strace, in CI) is the one source of truth for a row.
`scripts/suite-inputs-confirm.sh --proposals FILE [--root DIR] [--tsv FILE] [<suite>...]` takes proposals from a TSV file of any
source (a human, a CI trace): `<suite> TAB <path;path;...> TAB <reason>`. It writes a scratch tsv (each proposal plus the `tool:*` /
`@git` / `@plain-strace` / `@warm-go` columns of the current real row and the shared `@tools` row), refuses a `.` proposal, calls
`suite-inputs-check.sh --tsv <scratch>`, and prints per suite `CONFIRMED` with the ready-to-paste line, `KEEP-DOT` with the
undeclared reads, or `UNVERIFIED`. Without strace it exits 64. It never writes `benchmarks/suite-inputs.tsv`; pasting a CONFIRMED
line is a human step, and the TOOL columns come from the CI trace, not a local run. One clean trace covers the path that run took:
for a suite that branches on env or data, confirm both branches or keep `.`.
Selftest: `scripts/tests/suite-inputs-confirm-selftest.sh` (proposals file and stub tracer; two mutations -> RED).
