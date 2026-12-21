# ADR-0005: Landing train: how dozens of parallel agent branches land on master

Status: proposed
Date: 2026-12-21
Deciders: production-skills maintainers (landing and CI owners)
Reversal level: R1 about half a person-day to undo (drop the manifest and `scripts/train.sh`, land by hand again), no data at risk, blast radius every landing

## Context

Dozens of agent branches are open at once. Each is green alone, and master moves under them. Trial trains v4 to v7 gave these facts:

| Fact | Consequence |
|------|-------------|
| 31 branches and 330 commits merged with 0 code conflicts | the conflicts are in shared files, not in code |
| registry unions duplicate rows on every conflict | a plain union is wrong; rows need a dedupe |
| one branch's lint gate reported ok while 9 tips were red, because it linted the wrong file set | a gate result must name the file set it judged |
| a registry row was malformed with a literal `t` for TAB | row shape needs a check after every merge |
| p433's baseline gate fails until p434's dedupe tool lands | order is part of the input, not a detail |
| a generated golden conflicts | it is regenerated, never merged by hand |
| CI lints every push, so landing one branch per push needs every tip green on its own | per-branch pushes multiply CI runs and red windows |
| the host lacks the CI-pinned tools (shellcheck 0.10.0 is linux-only, gitleaks 8.21.2) | a local green is weaker than CI unless the pinned tools are used or the gap is stated |

## Options considered

- (A) Land branch by branch, pushing each (reversal R1): rejected because every push runs CI and the pre-push guard, so N branches cost N runs and N windows where master is red from a union of registry rows, and the order dependency (p433 before p434) is found only after a push has failed.
- (B) One squashed train merge (reversal R3): rejected because squashing destroys the per-branch history that bisect and revert need, hides which branch broke a gate, and leaves a registry conflict as one unreviewable diff.
Chosen, not rejected: (C) a train through a manifest and `scripts/train.sh` (reversal R1). It merges in manifest order, auto-resolves registries, dedupes, runs the gates after each merge, stops on a code conflict, and pushes the merged tip once.

## Decision

Adopt C.

- The manifest lists branch, tip sha and order, with each ordering dependency stated (p434 before p433). `train.sh` refuses a tip that differs from the manifest.
- Merge with a real merge commit per branch, in order. A conflict in a registry (`benchmarks/*.tsv`, `mutation-baseline.md`, `docs/counts.json`, README counts) is resolved by union, then by the dedupe tool, then by a row-shape check (TAB separators, field count). A generated file (golden, template digest, counts) is regenerated, not merged. Any other conflict stops the train and names the file.
- After each merge run the lint gate on the file set that merge changed, and print that set. A gate that judged zero files is RED. Every intermediate tip must be lint-green, so a later bisect or partial push still lands a green tip.
- Push the final tip once, through the pre-push guard, never with force. Run pinned gitleaks on the staged changes before each commit.
- Tools the host lacks (linux-only shellcheck 0.10.0) are run in the CI-pinned container, or the train report lists them as `not run locally`; CI then gives the verdict. A train never reports ok for a tool it did not run.

## Consequences

- One CI run and one pre-push guard run per train instead of per branch; a red tip is found before the push.
- The manifest is a new reviewed artifact; a stale tip stops the train, which costs a re-plan.
- The dedupe tool and the row-shape check become load-bearing: a bug in them corrupts registries for every branch, so they carry their own mutation selftests.
- A train of dozens of merges is long; it must be split into stages that each finish within a tool's limit, each stage ending on a green tip.

## Verification required

| Check | What |
|-------|------|
| Trial train | run v8 with every gate on a scratch clone of master with the real manifest; 0 code conflicts expected, every intermediate tip lint-green, counts check ok |
| Planted conflict | a code conflict between two branches; the train must stop and name the file, rc non-zero |
| Planted duplicate row | a duplicated registry row must be removed by dedupe; with the tool disabled the baseline gate must be RED |
| Planted malformed row | a literal `t` in place of TAB must be RED in the row-shape check |
| Planted lint failure | a red tip hidden among the merged branches; the per-merge lint must go RED at that merge, and a gate over an empty file set must be RED |
| Planted order violation | p433 before p434 must fail the manifest check, not the baseline gate |
| Planted stale golden | a hand-merged golden must be RED against its regenerated form |
| Planted secret | a fake secret in a staged file must make pinned gitleaks exit non-zero |
| Planted wrong tool version | an unpinned shellcheck must be reported as `not run locally`, never ok |

Each planted failure is a mutation: apply it, see RED, revert it, see green.

## Reversal trigger

- Return to option A for a branch if it carries a change that cannot be merged in order, or if a train stops on a code conflict more than twice in a week.
- Revisit when a train takes more than 540 s per stage after splitting, or when more than 1 intermediate tip is red in a trial.
- Revisit when CI becomes cheap enough that pushing one branch per run costs less than the train's upkeep.
- Revisit if the dedupe tool or row-shape check lets a corrupt registry row reach master once.

## Outcome (2026-12-21)

Trains v10 to v14 ran the manifest end to end with every gate on. Row counts went 44 (v10), 48 (v11, v12), then 46 (v13, v14) after two rows were taken out. Every merge was green and took 0 to 7 s, so the train's own cost was not the limit. Each attempt stopped at a gate, never at the train.

What stopped each attempt, in order:

1. STATE.md conflict (v10). Goal and branch both edited it. Fixed with the manifest policy take=goal:STATE.md (goal 95b562db).
2. Guard selftest over the CPU budget (v11). The combined guard tip measured about 62 s CPU against a 60 s budget, and its baseline row was one case short (5011 against 5009). Fixed by splitting the selftest into 3636 and 1395 cases (about 34 s and 28 s CPU) and correcting the row.
3. Red master (v12). The stop-the-line check refused the push. It was fixed without touching `.github`, by a verified stub-exit-allow row for the g29 fake claude (77d2d54d). CI run 50784995443 was green.
4. Pre-push bash4-scan (v13). It caught `declare -A` in p405 and p423, which would break on the macOS bash 3.2.
5. Stale shell-diff known-bypass rows (v14). The guard now closes X01, X06 and X10, so the rows that recorded them as open were wrong and had to go.

Every one of these was a real defect that a gate caught. None was a flake and none was retried.

What the train automated:

- Registry dedupe and the row-shape check (a literal `t` for TAB is RED).
- Derived counts and the regenerated assemble golden, never hand-merged.
- Merge policies per path: take=goal or take=branch for a file two branches copied, and union for shared tables.
- A trusted-helper model. The helpers are vendored and pinned, and an unpinned tool reports `not run locally`, not ok.

What it could not automate: edits that only the owner may make. Those are `.github` changes (p347, the provenance hazard in pr.yaml) and edits to existing tests or existing secret-rules lines (p424). They were excluded from the train and stay with the owner.

Lesson: run the pre-push refresh list inside the train, at each merge, and not only at land time. The bash4-scan, the CPU budget and the stale-row checks all sat in that list. Run per merge, they would have stopped v11 and v13 at the first affected row, and v14 would not have reached the end of the manifest.

## Gaps and open items

- The numbers come from four trial trains, not from landed ones; the first real train replaces them.
- `scripts/train.sh` and the manifest format are not built; this record only fixes their rules.
- Whether the dedupe tool should live in the train or in each registry's own check is untested.
