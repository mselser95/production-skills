# ADR-0007: Safe file writes: one house policy for repo tooling

Status: proposed
Date: 2026-12-21
Deciders: production-skills maintainers (tooling and security owners)
Reversal level: R1 about half a person-day to undo (drop the two helpers, go back to per-site guards), no data at risk, blast radius every script that writes a file

## Context

One day of security review found the same CWE-59 (link following) class in about a dozen places. Each was fixed alone (5110866e, dfba35b3, 8120ebd8, 0dc3e30f, 6776ee3b, 091cf94b, 5f24c8a8). The patterns repeat.

| Pattern | Where it was found |
|---------|--------------------|
| a helper ran from an untrusted merged tree | `train.sh` ran helpers a clean-merging branch could replace |
| a write went through a symlink at the output or at a parent | `train.sh` outputs, `counts.py`, `template-digest.sh --write`, `gen-sqs.py`, `kafka_conf.py` |
| a predictable `.tmp` or `$$` name | `ci-status.sh`, `lint-parallel`, outbox relay metrics file, ci-wall-trend cache |
| a venv in shared `/tmp` | `zizmor-check` |

`assemble.py` already does it right: an lstat walk of the path, `O_EXCL|O_NOFOLLOW`, a fresh `mkdtemp`. Every fix above was written from scratch, so each carries its own selftest and each new script risks the same hole.

## Options considered

- (A) Per-site fixes only (reversal R1): rejected because it is what we did today; it found a dozen sites by review, not by construction, and the next script starts unguarded.
- (C) A lint gate alone that flags `> file`, `mv x.tmp`, `open(..., "w")` (reversal R1): rejected because pattern matching has many false hits on legitimate scratch writes and tells an author what not to do, not what to call; it becomes worth adding once the helpers exist.
- (D) Sandboxing every tool (reversal R3): rejected because it costs setup on every host, the dev host has none, and it does not stop a tool from writing through a link inside its own writable area.
Chosen, not rejected: (B) a shared helper per language plus one written policy (reversal R1), with the policy first and the helpers as follow-up.

## Decision

Adopt B. Repo tooling that writes a file follows these rules.

- Write to a temp file made by `mkstemp` (or `mktemp`) in the SAME directory as the destination, with the final mode set, then atomically replace (`os.replace`, `mv -f`). Never a predictable name (`.tmp`, `$$`, a pid, a timestamp).
- Refuse a destination that is a symlink, and refuse any parent that is a symlink, when the path is inside the repo root. Check each component with lstat; do not trust `realpath` alone, as it follows the link it should refuse.
- Caches and venvs go in a per-user directory with mode 0700 owned by the caller (for example under `$XDG_CACHE_HOME` or `~/.cache`), created with `mkdir -m 0700`, never in shared `/tmp`. Refuse a cache directory that is a symlink, foreign-owned, or group/world writable.
- Run helpers from the trusted checkout, never from a tree under test or a merged branch. A deliberate exception is documented where it happens: pre-push runs the branch's own suites, so it trusts the branch by design and says so.
- Scratch is a fresh `mkdtemp` directory with 0700, removed at exit.
- Follow-up: one small shared helper per language (Python `safe_write`, shell `safe-write.sh`) that holds these rules once. New writers call it; existing sites move over when touched.

## Consequences

- New scripts have one thing to call, and review has one rule to check.
- A symlinked output now fails loudly instead of silently writing outside the repo; a tool that relied on a linked output breaks and must be fixed.
- The per-user cache is not shared across users on one host; a second user pays the first fill.
- The helpers become load-bearing, so each carries a mutation selftest.

## Verification required

| Check | What |
|-------|------|
| Planted symlink at the output | the write must be refused and the target left unchanged |
| Planted symlink at a parent | the write must be refused |
| Predictable temp name pre-created as a link | the write must not follow it |
| Cache dir foreign-owned or group-writable | the tool must refuse it |
| Helper run from a merged tree | a planted replacement helper must not execute |

Each planted failure is a mutation: apply it, see RED, revert it, see green.

## Reversal trigger

- Revisit if the shared helper is bypassed in more than 2 new sites in a month, then add option C as a gate.
- Revisit if a refusal blocks a legitimate linked layout (for example a vendored symlink) more than twice.
- Revisit toward D if tools start running on shared hosts with untrusted input at scale.
- Revisit if one new CWE-59 finding lands after the helpers exist.

## Gaps and open items

Known sites still open (debt, not covered by the fixes above):

- The clickhouse and sqlserver anchors, awaiting their owner.
- `evidence-record.sh:938`.
- The `artifact-secret-scan.sh` symlink read.

The helpers are not built. This record fixes the rules only; the count of about a dozen sites is from review, not from a scan.

## Exception: readers that must mirror a consumer (2026-12-21)

The no-follow policy applies to WRITES and to readers that act on data. It does not apply to a SCANNER that guards an upload. That scanner must follow exactly what the uploader follows.

An agent proposed making `scripts/artifact-secret-scan.sh` refuse to follow symlinks out of the scanned artifact. This was REJECTED. `actions/upload-artifact` follows symlinks, so the uploaded artifact contains the target's bytes. A scanner that skips them would MISS secrets that actually get uploaded. `scripts/tests/artifact-secret-scan-archive-selftest.sh:35` already encodes this contract.

Rule: any change to a guard scanner's symlink handling has to cite the consumer's semantics (what the uploader or other consumer follows) in the change itself.

Accepted residuals from the same day's validators:

- The check-then-write race, which needs the same uid to exploit.
- Hard links as read inputs.
- A symlinked parent being followed in `relay`/`ci-wall-trend`, by design.

Commits that implemented the policy: 8120ebd8/d4297887, 0dc3e30f/c2fc5313, 6776ee3b/2feb1bf5, 091cf94b/f5f86826/7f0689ae, 5f24c8a8/5d818d0a/b209b5cb, 33379f4d.
