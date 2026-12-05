# Batch 8 (CI under 1 minute) — shared implementer brief

You implement ONE task from `notes/plans/batch-8-ci.json`, with its reasoning in `notes/plans/batch-8-ci.md`, both in
/Users/matiasselser/dev/personal/production-skills/.wt/goal. Read your task's entry and its section of
batch-8-ci.md first. Also read `notes/research/IMPL-BRIEF.md`, the "Lessons" section, which is binding.

## Write-mask

ONLY the files listed for your task in batch-8-ci.json, in YOUR worktree `.wt/b8-<task>` (branch `b8/<task>`, from
origin/master 6fcd94b9). Shared registries (selftest-weights.tsv, mutation-baseline.md, the root Makefile, READMEs)
belong to the wiring task, T-wire-ci, unless your task lists them. In your hand-back, say what the wiring
must register. If you truly need a file outside the mask, STOP and say so; never write it.

## Verify (bounded; the full suite runs once per batch in the train, not by you)

Run in a container, never on the host:

    docker run --rm --init --cpus 1 --memory 8g --pids-limit 1500 -u 1000 -e HOME=/tmp

Run it under `timeout`. Five tasks run in parallel, so stay at `--cpus 1`.

- **Node work:** `node:26-bookworm-slim@sha256:c54438ba7af5c051f986abcbd084d07111a0c442343f3c27941806a4dddcb57c`.
  Install pnpm 10.34.3 with `npm i -g` as root in a first layer, or run as root ONLY for that install.
- **The ui/theme/tokens workspace:** copy monorepo-root's package.json, tsconfig.base.json and
  pnpm-workspace.yaml to /tmp/w, and the needed packages/apps beside them, then run `pnpm install --ignore-scripts`.
- **Shell or python work:** `ps-ci:26.04` with `-u 1000`.
- **Cloning:** `git bundle create` HEAD plus `git diff --cached --binary`, into your scratch
  /Users/matiasselser/.claude-bloxroute/jobs/d1e79d60/tmp/m-b8-<task>/. Never tar from macOS. Remove the scratch
  at the end.
- **What to run:** your new or changed tests, tsc for any TS you touch, the selftest you extend, and ONE MUTANT PER
  NEW CHECK, each RED against a green control, re-run on the FINAL tree, then reverted.
- Each new selftest ends with an "N ok" summary line and stays under 15 s at 1 CPU.

## Rules

- Never dodge a guard or scanner: no computed keys, no names built in parts, no `as` casts to hush errors.
- Security assertions are equality with the full expected value.
- Never read ~/.claude*, ~/.codex or ~/.ssh. Never touch containers or files you did not create. Never run real
  codex or claude.
- No brand names in the DS. Never rm outside your scratch.
- If a write or rm is refused, report it; do not work around it.
- Pinned gitleaks before hand-back: `/Users/matiasselser/.claude-bloxroute/jobs/d1e79d60/tmp/gl-pinned/gitleaks protect --staged --no-banner`.
- `git add --` your files. Do NOT commit. HARD CAP 40 tool calls.

- A change lands WITH what it breaks: grep `scripts/tests` (and every module's `scripts/tests`) for each file you touch, and
  run every selftest that reads it. If one breaks, fixing it is part of your task: ask for the file in your mask.
- New UI gets a render test (role, name, state, with exact equality), not only tsc.

## Hand back ONCE, ≤ 10 lines

- the files;
- each check and its result (counts);
- each mutant, RED or green;
- what the wiring must register;
- NOT VALIDATED;
- `git status --porcelain`.
- A change to `_shared/**` lands with its mirrors and digests: grep install.sh, the pre-commit and scripts/template-digest.sh for the
  path, sync the copies, regenerate TEMPLATE-DIGEST and put a downstream note in the commit (flow-format, 2026-12-05).
- A value from CI or the environment never reaches a make recipe or a shell unquoted, and a git ref is validated (no leading `-`) and passed
  after `--end-of-options` as argv. A CI step that diffs against a base needs a test that simulates the real (shallow) checkout (changesets, 2026-12-05).

## Wave 2 docs pages: registration rule

Each docs task EXPORTS its pages from one new `index.ts` in its own folder (`src/docs/<section>/index.ts`, added to its mask),
as an array of the same shape as `src/docs/pages.ts` PAGES entries. It does NOT edit `pages.ts`: T-docs-e2e registers
the three lists there. Its tests render its pages directly.
- A make variable from the user is exported with `:= $(value X)`, never recursive `=` (which expands `$(shell …)`), and an empty
  value is an error, never a silent pass (changesets, 2026-12-05).
- A token VALUE change greps every consumer first: states that rely on two tokens differing (hover, focus, active) and decorative uses
  that the change makes heavier. Prefer a new semantic token over moving a shared one (foundations, 2026-12-05).
- A probe checks the exit status of every interpreter it runs (awk, python, grep) and FAILS on a crash, never prints ok; it
  validates patterns with the SAME engine that applies them (grep vs mawk differ) (vocab-probe, 2026-12-05).
- A selftest never asserts on SHARED state (/tmp, the invoker $HOME, ~/.cache): evidence-record runs up to 4 suites at once. Use dirs
  private to the run, or a static check of the source (install-smoke, 2026-12-05).
- No env var may choose an EXECUTABLE in a script the owner runs live (SMOKE_INSTALL_SH ran any file): tests copy the script into a temp
  tree with fakes beside it instead (live-smoke, 2026-12-05).
- Before any cp -R / rm -rf / chmod -R on a path derived from a SOURCE tree, refuse symlinks ([[ -L ]]) and copy contents (src/.), never the
  entry: a symlinked skill dir made install.sh delete the real references/ (install.sh, 2026-12-05).
- Lint every shell file you touch with CI's exact shellcheck before hand-back: `bash /Users/matiasselser/.claude-bloxroute/jobs/d1e79d60/tmp/lint-pinned.sh . <files>` must print LINT OK
  (batch-6 train went red on 2 warnings no agent ran). A gate never takes its SCOPE from an env var: a filter is an explicit argument (VOCAB_FILTER, 2026-12-05).
- Before hand-back run ALL fast gates, not one linter: `bash /Users/matiasselser/.claude-bloxroute/jobs/d1e79d60/tmp/check-fast.sh <your worktree>` must end
  CHECK-FAST rc=0 (batch-6 train went red 3 times on shellcheck, gate-hygiene and probe-wiring). A new script nothing runs needs an EXCEPT entry with a reason.

## Batch 8 rules (CI phase)
- A cache hit is never evidence that a suite PASSED today: it is recorded as attested, never as executed, and a changed input
  must miss. Every cache task proves a miss on each declared input with a mutant.
- A split never drops a case: the families' summed case count equals the original suite's count, checked by a test.
- Timing claims are medians of 3 runs in ps-ci at the stated --cpus; never one run, never the host.
- Nothing moves to a weekly tier unless the plan says so for that suite, with its reason.
- A split's part identity is DERIVED FROM THE INVOKED FILE NAME (<suite>-<x>-selftest.sh → x; no letter → a), by construction.
  The environment never selects a part (unset any selector at the top), and wrappers pass no part. In-suite cases prove both:
  the selector exported while running part a still runs exactly part a; a wrapper copied under another letter is refused.
  Four splits shipped wrapper-chosen parts: c's wrapper running part b passed every check and c's cases ran nowhere (2026-12-05).
- Pin ok + skipped TOGETHER per part, decided by the same probe that decides the case; every chunk/region is owned by exactly
  one part (an unowned one FAILS). A host tool on PATH or not must never change a part's count (db-observability, mr-ci, 2026-12-05).
- Identity is checked TWICE in every part, not only in part a: at the end of its run each part recomputes its letter from basename "$0" with code independent of the derivation and FAILS on a mismatch, printing `part=<x>` in its summary. A letter forced constant after the derivation redirected part a's own file to another part, green, because the identity cases only ran inside part a (integration-train, 2026-12-05).
- Every env override a suite reads that changes WHICH cases run or a verdict is unset in part runs; a stub or raw mode is an argument, never env (integration-train, 2026-12-05).
- A fix to a SHARED fixture or lib re-runs EVERY part that sources it, never only the parts the fix names: rejoining one line after a review re-ran a, b and d only broke matrix part g, found only by the timing pass (monorepo-root, 2026-12-05).
- A split part's time is measured in the timing pass (median of 3, --cpus 1, every part serialized), not by its implementer alone: monorepo-root-ci parts took 31-56 s each from a ~30 s fixed setup the split multiplied, and shard parts varied 3-5x with load (2026-12-05).
