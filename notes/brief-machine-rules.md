# Machine and conduct rules for every implementer (shared laptop)

This repo's heavy checks saturated the owner's laptop twice on 2026-11-27. Therefore:

- Do NOT run on the host: `make check-fast`, `make selftests`, `make evidence`, `make gates`,
  `make eval`, `scripts/mutation-baseline.sh`, `_shared/probes/shard-selftest.sh`,
  `_shared/probes/verify-standard.sh`.
- Run only your own tests and cheap single commands. ONE process tree at a time. Nothing left
  in the background when you hand back. No "wait until X finishes, then run Y" loops. No
  single command over 90 seconds; if a build is slower, say so and stop.
- Docker: you may start containers ONLY when your task says so, each with
  `--cpus 1 --memory 1g` and a name starting with the prefix your task gives you, and you must
  remove exactly those by name. NEVER stop, kill, remove or prune any container, image, volume
  or network you did not create; never `docker system prune`; never `docker ps -q | xargs …`.
  Record `docker ps -a --format '{{.Names}} {{.State}}'` before and after and report any
  difference.
- Never kill a process you did not start, and never with a broad pattern (`pkill node`).
- Use absolute paths. Never `cd` into a path built from a glob: an agent ran `go test` inside
  the wrong repository that way.
- Work ONLY inside the worktree and directories your task names. Never read or reference any
  path containing "terrace". Never read the real `~/.claude*`, `~/.codex`, `~/.ssh`.
- Do NOT commit or push. Leave build outputs out of the tree: add a `.gitignore` for
  `target/`, `node_modules/`, `dist/`, `__pycache__/`, `.venv/`, coverage, caches — and delete
  them before handing back.
- English for all file content. No company, product or person names anywhere.
- Every check you add must be proven by mutation: break the guarded thing, show the RED line,
  revert. Every check must be cheap by construction: no per-line or per-case process forks;
  target under 15 seconds for a package's whole test run.
- If the task is ambiguous or a fact in it turns out wrong, STOP and report instead of
  inventing. If it is really several tasks, BAIL with a proposed split.
- Hand-back: IMPLEMENTED or BAIL on line 1; what you built (files, counts); test counts and
  wall times; mutations with their RED lines; `git status --porcelain` summary; proof nothing
  of yours is running and no temp dir is left; a NOT VALIDATED section.

## A blocked command stays blocked
If the permission system or a safety check refuses a command (an `rm -rf`, a `make` target,
a Docker call), do NOT reach the same effect another way (Python `shutil.rmtree`, `find
-delete`, a wrapper script). Stop that step, leave the files where they are, and report the
exact command and the refusal in the hand-back. Leftover scratch directories are fine: name
them so the orchestrator can remove them.

## Scoped inner check only (adopted 2026-11-27, from the swarm-orchestration study)
Measured on this goal's own session: agents spent 41.5% of their time in gate-like Bash
(about 5.8 heavy gate runs per implementer task, plus poll-wait loops), and THAT is what
saturated the host. So, inside an agent:
- Run only the check your change needs: your own test or selftest file, plus the single gate
  whose inputs your diff touches. Budget: 15 seconds per run. Count your runs and report them.
- Never the full suite (`make check-fast`, `make selftests`, `make evidence`,
  `scripts/mutation-baseline.sh`, `verify-standard.sh`): the orchestrator runs it ONCE per
  batch on the joined tree, in a container.
- Never a poll-wait loop (`while …; do sleep …; done`, `until …`). If something is not ready,
  stop and report.
- A validator does not re-run the suite either: it proves non-vacuity by mutating only the
  check the change adds, on a scratch copy.

## Code that deletes: isolate TMPDIR from the first run (2026-11-27)

Any test, mutation or probe of code that removes or chmods files (a sweep, a scrub, a
cleanup trap) runs with `TMPDIR`, `HOME` and every root it can reach pointed at a fresh
scratch directory FROM THE FIRST EXECUTION. A mutant of a sweep with its prefix check
removed was once run against the real per-user temp directory.

## Never touch the user's session state or real CLIs from a test (2026-11-27)

- No `pbcopy`/`pbpaste` unless the task is about the pasteboard AND the content is saved and
  restored around it from the first probe (a probe once overwrote the user's clipboard).
- Before running ANY selftest code that could start `codex` or `claude`, put fakes first on
  PATH and check `command -v codex claude` resolves into your scratch. Cut-down copies of a
  selftest must not include cases that probe real binaries.
- A refused command stays refused: not retried in another form, not split into one path at
  a time, not rewritten through another tool.
- After resuming an agent with a message, a "finished" notification can belong to its
  PREVIOUS turn: check that files are not changing before dispatching a replacement.

## A mutant only counts if its control is green (2026-11-27)

A reviewer found 14 of 32 "RED" mutants vacuous: the mutated script was copied to a place where
even the UNMUTATED copy failed. For every mutation proof: run the same scenario on an unmutated
copy placed the same way and require GREEN first (a helper enforces it and fails the suite
otherwise); a patch that does not change the file is a failure; report which mutants turned out
GREEN once made non-vacuous. Hand-backs must say "N RED with green controls", not "N RED".

## Added 2026-11-28 (lessons of the night)
- A machine rule that changes the environment (e.g. `CARGO_TARGET_DIR` outside the module, `TMPDIR` in scratch) can HIDE a bug
  that only shows in the default configuration. Whoever validates a module must run it at least once the way a user would:
  on a scratch COPY outside the repo, with the default settings (default `target/`, no extra env). Rust r7: the module failed
  its own `make verify` with the default target dir and six rounds never saw it.
- Suites that send signals or depend on timing are run 5× on Linux in the evidence runner's clean environment
  (`tmp/suite-repro.sh`) before they are called green: one green container run is not evidence (train: 5/5 red there).
- An assertion of the form "both outcomes were observed" on a random sweep is host-dependent: report the split, assert the invariant.
- Never queue container commits with independent waiters that test `pgrep -f container-commit.sh`: the waiters match themselves
  and deadlock. One chain, one background command.
- Stop reading what a tool PRINTS to decide a gate (make ×4, cargo/Makefile text ×4): ask for its exit status or make it compile.
- Reviews of a gate state the TRUST MODEL up front (guard against mistakes vs defence against a deliberate adversary) and the
  reviewer judges within it; reviewers do not build tooling whose purpose is to lower a compiler's checks.

## Added 2026-11-28 05:55 (lessons of the merge)

- A commit must run EVERY suite of the tool it touches, not only the suite named after the file. `scripts/assemble.py`
  has two (`assemble-multi-unit-selftest.sh`, `assemble-parity-selftest.sh`); three commits changed a rule and ran one,
  and the other stayed red on an approved branch until the branches were joined. `container-commit.sh` now also picks
  `<name>-*-selftest.sh`. In a brief that changes a tool, NAME every suite of that tool (`ls scripts/tests | grep <tool>`).
- A reviewer told "do not run the full suite" cannot see a red sibling suite either. Say which suites the orchestrator ran
  green at that HEAD, by name; a suite not in that list is NOT validated.
- Never export a generically named variable (`BASE`, `REPO`, `BRANCH`, `OUT`) into a container that runs selftests: the
  train selftest reads `${BASE:-main}` and 234 cases failed. Pass values through a file. (Debt: that suite should unset it.)
- Never edit a script while a background run is executing it (bash reads the file as it goes). Stop the run first.
- Never run `assemble-parity-selftest.sh` on macOS from a branch that lacks the Darwin skip of its SIGQUIT mutant: it
  raises the "Python quit unexpectedly" dialog on the owner's screen.
- Joining approved branches is a step that can fail on its own: frozen digests of module trees change when ANOTHER branch
  changes a module on purpose (`assemble-multi-unit-selftest.sh --print-golden` regenerates them on the joined tree).

## Added 2026-11-28 08:05 (lessons of joining branches)

- "Keep both sides" is NOT a safe rule for a merge conflict. First ask what each side DID to the file relative to the base
  (`git diff :1:f :3:f`): a side that REPLACED a format (a descriptive `module.json` → an assembler manifest whose reader
  refuses unknown keys) is not a side that added lines. Name, per conflicted file, which side owns the FORMAT.
- A textually clean merge is not a semantically clean one. `module.json` of service-python merged with no conflict and
  moved the CI workflow to a directory GitHub never reads; a reviewed selftest said the opposite. After any join, run
  EVERY suite of the repo once in the container and list name → final line — before pushing anything (48 green suites
  plus the 5 red ones is the picture; one-at-a-time discovery cost six container cycles).
- A branch built on older copies of other pieces carries stale EXPECTATIONS, not only stale code: suites it never ran
  (because only the suite named after the touched file ran) can have been red for many commits. Before approving a branch
  that changes a shared rule (placement, slot charsets, where a file lives), grep `scripts/tests/` and the modules' suites
  for every assertion of the OLD rule and run those suites.
- A root file contributed by a per-unit module must be byte-identical for every unit (no slot token, not even in a
  comment), or two units of that module cannot be assembled together. Pin it with a two-unit case.
- When an agent stops at "this needs a file outside my list" with evidence and options, that is the brief working. Answer
  with a decision and the widened list; do not ask it to guess.
- The verification container must be the CI IMAGE. CI runs `ubuntu-26.04` (GNU make 4.4.1, Python 3.14); the job's
  containers were `golang:1.27-bookworm` (make 4.3, Python 3.11) and a module that asks make questions was green there
  and red in CI. Read the image from the CI log ("Runner Image") and match it; a tool whose behaviour is version-dependent
  (make, git, python, shellcheck) is measured on the version CI has, and the README names the versions MEASURED.
- CI's `make selftests` stops at the FIRST red suite: every suite after it alphabetically has not run. After a red CI,
  run the rest on the CI image before pushing a fix, or the next push finds the next one.
- A guard keyed on member NAMES (`.catch`, `.trim`, `.value`) is a recogniser of text: it leaks (a needed name is exempted and
  that name is also dangerous) and over-blocks (a promise, a string and a schema share names). Prefer rules on WHERE a thing may
  be constructed (one directory; type-only imports elsewhere) and in WHICH syntactic position a name may appear, backed by a
  run-time check of the built object. And make the README's "how to add X" a test: follow its steps literally on a copy and run
  the suite.

## Waiting for your own background run (added 2026-11-30, after four lost reports)

- You are resumed AUTOMATICALLY when a background command of yours finishes. You never need to poll and you never
  need to hand back in order to wait: start the command in the background, END YOUR TURN WITH PLAIN TEXT (no
  hand-back call), and continue when you are resumed.
- The hand-back call works ONCE. The first call is your final report, whatever you write in it. A progress note, an
  "I am still running" note or a "not done yet" note sent through it destroys your real report: the orchestrator will
  never see the second one.
- So: call the hand-back exactly once, as the very last thing you do, after your last run has finished, you have read
  its result, and your container is removed. If you are unsure whether you are done, you are not: keep working.
- If you are blocked and cannot continue at all, then the hand-back IS your final report: say BAIL, the state of the
  tree, and what you need.
