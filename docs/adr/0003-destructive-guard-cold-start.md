# ADR-0003: Destructive-guard cold start: thin launcher + cached bytecode

Status: rejected
Date: 2026-12-21
Deciders: production-skills hook owners (`_shared/hooks/**`)
Reversal level: R1 about half a person-day to undo (restore the single-file hook and the installer line that copies it), no data at risk, blast radius every Bash call of every agent

## Context

`destructive-guard.py` runs as a PreToolUse hook on EVERY Bash call, so its cold start is paid per call. Measured:

| Row | Value |
|-----|-------|
| Cold start, master hook | 33 ms |
| Cold start, guard stack (5,357 lines) | 61 ms |
| Python interpreter floor | ~18 ms |
| `py_compile` of the stack | 32 ms vs 7 ms for master's file |
| Module-level `re.compile` calls | 64 (stack) vs 10 (master) |
| `python3 -S -I` | saves only 2-3 ms |

Cause: a script run as `__main__` is compiled from source on every call; Python never caches bytecode for it. Only an IMPORTED module gets a
`__pycache__/*.pyc`. The 64 regex compiles then run on every call as well. The hook is a security control: a faster path may not open a
way to run different code than the reviewed source, and any failure must end in "ask", never "allow".

## Options considered

- Lazy regex compile behind a substring pre-filter (B) (reversal R1): rejected because as the FIRST step it adds a way to skip a rule silently (a wrong pre-filter is an allow) for ~8-10 ms that A's cache already makes less urgent; it is taken only after A, with a fail-closed filter (see Decision).
- Rare rule tables in a second module imported on demand (C) (reversal R1): rejected because it needs B's no-skip guarantee at module granularity, adds a file to vendor, and buys the least (~5-8 ms).
- Do nothing (D) (reversal R0): rejected because every Bash call of every agent keeps paying 61 ms on the guard stack, 28 ms above master's 33 ms and 43 ms above the interpreter floor.

Chosen, not rejected: (A) a thin launcher (`destructive-guard.py`, a few lines) imports `destructive_guard_impl`, so its .pyc is cached: ~26-30 ms (reversal R1); trust in the cache is analysed below.

## Trust analysis of the .pyc cache

- Who can write `__pycache__` next to the hook: whoever can write the hook's directory, which is the same principal that can edit the hook
  source. A cache write adds no new principal; it adds a second artifact that review does not see (a pyc is not diffed).
- Timestamp pycs (default): valid when the source mtime and size recorded in the pyc match. An attacker who can write the dir can write a
  pyc that records the source's current mtime and size, so the check defends against staleness, not tampering. Also unstable under `cp`/`git`
  mtimes, and the installer copying the file would invalidate it harmlessly.
- Checked-hash pycs (PEP 552, `--invalidation-mode checked-hash`): the pyc stores a siphash of the source; the interpreter hashes the source
  on every import and recompiles on mismatch. Cost is one source read plus hash (sub-millisecond at this size). A poisoned pyc whose recorded
  hash is the real source hash but whose code differs is still accepted; the hash binds pyc to source only against accident, not against a
  writer of the directory.
- Unchecked-hash pycs: never validated. A stale or planted pyc is trusted forever. Refused.
- Read-only or missing cache dir: Python silently skips the write and compiles in memory each call. Correct but back to ~61 ms; not a
  security event. Set no `PYTHONDONTWRITEBYTECODE` in the hook; do not fall back to `-B` in the launcher.
- Poisoned cache: stays inside the same boundary as a tampered hook source. Mitigation is cheap and in scope: the launcher imports the
  impl with a checked-hash pyc, the installer ships NO pyc (first run builds it), and the launcher refuses to run if `__pycache__` is a symlink
  or not owned by the current user (fail closed).
- Fail closed: the launcher wraps the impl import and call in one `try`. ANY exception (ImportError, SyntaxError, a bad pyc, `MemoryError`)
  prints the hook's "ask" decision with a reason naming the failure, and exits per the hook contract. It never falls back to allow, and
  never to `exec(open(source))` of an unreviewed path. The impl is located by the launcher's own directory resolved via `os.path.realpath`,
  and `-I` stays on the command line so cwd and PYTHONPATH cannot supply a look-alike `destructive_guard_impl`.

## Decision

Adopt A first. It removes the recompile with no change to the rule logic, so the guard corpora are the same inputs and outputs. Adopt B
only after A is measured, and only with a fail-closed pre-filter: the filter may only decide "this rule cannot match", derived from the
rule's own required literal (a literal every match must contain, checked by a test per rule); a rule with no extractable literal is always
compiled and run; an exception in the filter runs the rule unfiltered. Option C is not adopted now: it needs B's guarantee at module level
and buys the least. Rejected: unchecked-hash pycs, `-B` plus nothing, and caching decisions between calls (a verdict cache is state an
attacker can pre-fill).

## Consequences

- Cold start drops to ~26-30 ms; the first call after an install or source change still pays ~61 ms once.
- The hook is two files; the installer, `docs/destructive-guard.md` and the vendored-list checks must name both.
- A pyc cannot be reviewed; trust rests on directory permissions, which the launcher checks, plus checked-hash validation against accident.
- B adds one more thing that can skip a rule; every rule gains a literal-presence test.

## Verification required

| Option | Latency benchmark | Guard corpora | Poisoned-pyc test |
|--------|-------------------|---------------|-------------------|
| A | 200 cold runs, `python3 -I`, median and p95, before and after, pyc present and absent | The full allow/ask corpora and `destructive-guard-selftest.sh`, byte-identical decisions vs master on every case | Replace the pyc with one that allows everything, valid hash: record the outcome (expected: accepted, documented as inside the directory-write boundary); corrupt pyc, truncated pyc, SyntaxError in the impl, missing impl, symlinked `__pycache__`, read-only dir: each must give "ask" or the correct decision, never allow-by-default |
| B | Same, plus per-rule time | A's corpora plus a mutation: delete one rule's literal from the filter, a corpus case must go RED; every rule's literal appears in each of its positive cases | A's tests re-run with filter exceptions injected (must run unfiltered) |
| C | Same | Same, plus every table loaded on its trigger | A's tests on the second module |

Each result is recorded in the PR, with timings from a quiet host (local seconds under shared load are not budget evidence).

## Reversal trigger

- Revert A to the single file if the poisoned-pyc, read-only or symlink test finds ANY allow, or if the decision corpus differs from master
  on one case.
- Revert if the measured gain is under 10 ms median on the benchmark host.
- Drop B if one rule's literal cannot be proven (derivation by hand, not test) or a missed-rule mutation survives the corpus.
- Revisit if the hook moves to a compiled or long-lived process (a daemon makes cold start moot) or the stack's size drops enough that the
  recompile is under 10 ms.

## Gaps and open items

- Which of 33 ms (master) and 61 ms (stack) the benchmark host reproduces is to be re-measured; figures above come from one host.
- Windows and read-only container images: pyc write location (`PYTHONPYCACHEPREFIX`) is not examined.
- Whether to ship a prebuilt checked-hash pyc in the release artifact is left open; this ADR ships none.

## Outcome

Rejected 2026-12-21: keep the plain single-file guard and accept the cold start (61 ms on the guard stack). Option A was built on branch p474 (`c3a5e62d`, then `7751ae11`) and measured 62.6 -> 33-37 ms, but three security rounds each found a way to make the guard ALLOW `rm -rf ~` through a forged bytecode cache:

1. `c3a5e62d`: a cache in `~/.cache` with a self-referential, unkeyed sha256. Any same-user process can forge it.
2. `7751ae11`: the cache moved next to the guard source, with owner and mode checks. A malicious branch can COMMIT `__guardcache__/<hash>.dgc`, and checkout delivers it with modes the check accepts.
3. The remaining fixes are an HMAC with a key held outside the repo, or a refusal inside git work trees. Each adds new trust machinery to save about 40 ms.

House rule: a family of fixes that needs 3 or more rounds gets the blunt option. The blunt option here is the plain guard, so the cost stays at about 40 ms per Bash call and the guard stays a security control with no cache to trust.

Reversal trigger: reopen this decision if Python gains a verified bytecode cache (one that binds the cache to a key or signature the repo cannot supply), or if the guard is rewritten in a compiled language.
