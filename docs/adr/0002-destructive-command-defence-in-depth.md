# ADR-0002: Destructive-command defence in depth: static guard + OS sandbox

Status: proposed
Date: 2026-12-21
Deciders: production-skills owner (the guard and the agent settings are theirs; this ADR changes neither until accepted)
Reversal level: R1 about 2 person-hours to undo (set the sandbox flag off, restore the guard's old ask rules), no data at risk, blast radius every agent session that runs Bash

## Context

The PreToolUse guard (`_shared/hooks/destructive-guard.py`) is a static classifier: it reads the command text and decides allow, ask or deny.
It cannot know run-time values. `chmod 000 /tmp/$X/y` is harmless or fatal depending on what `$X` expands to, and the guard sees only `$X`.

Two measured facts shape the decision:

- Every second reader of the same command text has been a bypass source. A second parser (a wrapper, a subshell, a quoting form, an
  alias) that tokenises the text differently from the guard has each time found a spelling the guard did not classify. Adding readers
  does not converge; it adds attack surface.
- Tightening the guard costs operator time. The stack moved the held-out false asks from 307 to 468 of 1424 cases (21.6% to 32.9%).
  A false ask is a prompt a human must dismiss, and prompts that are nearly always benign teach people to approve without reading.

Claude Code offers a Bash sandbox setting. We rely on it only at this level: `sandbox.enabled` turns the OS-level sandbox on for Bash
commands, `failIfUnavailable` makes a session refuse to run Bash where the sandbox cannot start (instead of running unconfined), and
`allowUnsandboxedCommands` controls whether a command may be run outside the sandbox on request. Which paths and hosts it allows, and
how, is the product's documentation and is not restated or assumed here. The sandbox acts on what the process does at run time, so it
sees the expanded `$X` the guard cannot.

## Options considered

Threat model, per option (blocks = the option stops it unaided; asks = a human is prompted; open = nothing stops it):

| Threat | (a) guard only | (b) sandbox only | (c) both |
|--------|----------------|------------------|----------|
| Destructive `rm` outside the repo | blocks literal paths; open when the target is built at run time (`rm -rf "$X"/..`) | blocks by OS write policy whatever the spelling | sandbox bounds it; guard catches literal cases early with a clear message |
| Writes under `/etc` | blocks literal `> /etc/..`, `tee /etc/..`; open through an indirect writer (script, interpreter) | blocks by OS write policy | same as (b), plus an early message |
| Git history loss (`reset --hard`, force push, `branch -D`, `clean -fdx`) | blocks the known spellings; false asks on benign variants | open: history lives inside the repo, which the sandbox must leave writable. A force push also goes over the network | guard is the only control for local history; a remote force push is also bounded by network policy |
| Secret exfiltration | open: reading a file and sending it is not a destructive pattern | partly: read restrictions on secret paths and no arbitrary egress, to the extent the sandbox is configured that way | sandbox is the control; guard adds nothing here and is not claimed to |
| Network | open: the guard does not model a connection (`curl`, `nc`, a language runtime) | bounded by the sandbox's network policy | same as (b) |

- (a) Guard only (reversal R0, the status quo): rejected because it is open on run-time paths, indirect writers, exfiltration and
  network, and the held-out set shows the false-ask cost of closing more text spellings (307 to 468 of 1424) with no end in sight.
- (b) Sandbox only (reversal R1): rejected because it does not protect repo-internal state. Git history loss is inside the writable
  tree, and a destructive command there is exactly what an early static refusal prevents. It also removes the explanatory message the
  guard gives, and depends on the sandbox being available on every host (`failIfUnavailable` makes that a hard stop, not a silent gap).
Chosen, not rejected: (c) both, with the guard tuned toward fewer false asks (reversal R1); see Decision.

## Decision

We will run (c): the sandbox is the backstop for run-time damage and the guard stays as the static first line, retuned.

1. Set `sandbox.enabled` on for Bash and `failIfUnavailable` on, so an agent session does not silently fall back to unconfined Bash.
2. Set `allowUnsandboxedCommands` off by default. A command that truly needs to leave the sandbox is a human decision per command,
   not a standing permission.
3. Retune `destructive-guard.py` toward fewer false asks. A pattern whose only failure mode is bounded by the sandbox (a destructive
   write whose reach the OS policy limits anyway) moves from ask to allow. A pattern the sandbox cannot bound moves to, or stays
   at, ask or deny: git history loss, and anything that acts on a remote.
4. The guard does not grow a second parser to chase run-time values. A command it cannot classify statically is judged by what the
   sandbox permits, not by a wider text model.
5. Retuning lands as its own change with the held-out false-ask count and the held-out missed-destructive count reported before
   and after. The false-ask count must fall from 468 of 1424 and the missed count must not rise.

This ADR does not edit the guard, the settings or any existing line; those are the follow-up changes once the owner accepts.

## Consequences

- Easier: run-time path expansion, indirect writers and network egress are bounded by the OS, not guessed from text. Fewer prompts,
  so the ones left are more likely to be read.
- Harder: every host that runs agents needs a working sandbox, or sessions stop (by design, `failIfUnavailable`). Commands that need
  unsandboxed access (some tooling, some container work) now need a deliberate per-command human decision.
- Owed: a sandbox-availability check in the local doctor; a guard test case per pattern moved from ask to allow, with the sandbox
  assumption named in its header; a note in the dispatch rules that the guard no longer claims to cover run-time paths.
- Accepted risk: with fewer asks, a bug in the sandbox configuration is a larger exposure than before. Git history loss and remote
  actions stay with the guard on purpose, because the sandbox does not bound them.
- Not claimed: this does not stop a command that is allowed by the sandbox and harmful inside it (repo files, the network hosts
  the policy permits).

## Reversal trigger

Reopen this ADR (the production-skills owner reopens it) if any of these holds over a window of 14 days of agent sessions:

- the sandbox blocks a legitimate command in more than 5% of sessions, or more than 3 sessions are stopped by `failIfUnavailable`
  on a supported host;
- a destructive command that the retuned guard allowed on the sandbox's account causes damage outside the repo (one case is enough);
- the held-out false-ask count after retuning is not below 468 of 1424, in which case the retune did not buy what (c) was chosen for;
- the Claude Code sandbox setting is renamed, removed or changes the meaning of the three keys above.
