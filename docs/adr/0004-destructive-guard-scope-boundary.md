# ADR-0004: Destructive-guard scope boundary: what the static guard covers, what the OS sandbox covers

Status: proposed
Date: 2026-12-21
Deciders: production-skills hook owners (`_shared/hooks/**`)
Reversal level: R1 about half a person-day to undo (drop or restore a family's rules and its corpus cases), no data at risk, blast radius every Bash call of every agent

## Context

The PreToolUse guard is a static classifier over command text (ADR-0002 pairs it with an OS sandbox that sees run-time effects). The question is
how far the guard should reach before the rest is left to the sandbox. An independent adversarial validation of the guard stack ran 950 shapes
in 15 families: 0 regressions versus master, 124 new asks, 0 crashes, the 4 s deadline held. The gaps below are shared by master and the stack:

| Gap family | Examples |
|------------|----------|
| Interpreters with inline code | `python -c`, `node -e`, `perl -e`, `osascript`, `gdb` |
| Wrappers | tmux, screen, ssh, chroot |
| Command hijack | alias, hash, PATH |
| Git history rewrite | rebase, amend, `reset HEAD~`, stash, gc, `tag -d`, `clean -f`, push to non-protected branches |
| Local overwrite | `dd`, `truncate`, `ln -sf`, `sed -i`, `> x` |
| Remote and infra mutation | kubectl apply/patch/scale/exec, terraform apply, helm upgrade, docker `-v /:/h` and `--privileged`, `gh repo delete` |

Cost of reach: held-out asks went from 307 to 483 of 1424 (21.6% to 33.9%). Each review round on a command family showed that modelling more
invites bypasses (a second reader of the text finds a spelling the first missed), and blunt rules invite noise that teaches people to approve
without reading.

## Options considered

- Extend the guard to every gap (A) (reversal R2): rejected because inline-code interpreters and wrappers carry a second language the guard
  would have to parse, which is the bypass source ADR-0002 measured, and blunt rules on `sed -i`, `> x` and `kubectl apply` would add asks far
  beyond the 483 of 1424 already paid.
- Leave all gaps to the sandbox; the guard keeps irreversible data loss plus git history and push (B) (reversal R1): rejected because the sandbox does not see remote effects: `kubectl apply`, `terraform apply`, `gh repo delete` act through allowed network
  paths, and a sandbox with `allowUnsandboxedCommands` on can be bypassed on request.

Chosen, not rejected: (C) a per-family table, guard / sandbox / both, each with a reason and a noise cost (reversal R1); see Decision.

## Decision

Adopt C. The guard covers a family only where the text names the harm without running anything, and the harm is irreversible or leaves the
host. Local, run-time-valued effects belong to the sandbox.

| Family | Owner | Reason | Expected noise cost |
|--------|-------|--------|---------------------|
| Git history rewrite, push to non-protected branches | guard | text names the harm; refs are lost or shared; the sandbox cannot see a remote | `push` and `rebase` are common: ask only on force, `tag -d`, `clean -f`, `reset` to an earlier commit; amend and stash stay allow (reflog recovers); est. +1-2 pts |
| Remote and infra mutation | both | harm leaves the host; the sandbox network policy is the net, the guard asks on the named verbs | high on `kubectl apply` in deploy work; ask only `delete`, `terraform apply/destroy`, `helm upgrade`, `gh repo delete`, `--privileged`, `-v /:`; est. +1 pt |
| Local overwrite (`dd`, `truncate`, `ln -sf`, `sed -i`, `> x`) | sandbox | the target is a run-time path; `sed -i` and `>` are everyday writes; only `dd of=/dev/*` stays in the guard | `sed -i` alone would add several points; 0 on the sandbox side |
| Interpreters with inline code | sandbox | the harm is in a program the guard cannot read; parsing it is a second reader | 0; guard asks only when the one-liner holds a literal destructive call |
| Wrappers (tmux, screen, ssh, chroot) | both | guard unwraps one level and classifies the inner text; ssh leaves the host so the sandbox cannot confine it | ask on ssh with a remote command; est. +0.5 pt |
| Command hijack (alias, hash, PATH) | sandbox | state outside the command text; the guard cannot see it | 0; the guard asks on the assignment `PATH=` before a command name only |

Rule: a family joins the guard only after its corpus is in place and the noise budget has room. Never extend by widening a regex; add a
named, tested rule.

## Consequences

- Known accepted gaps stay open in the guard and are documented as sandbox-owned; the guard's doc must say so, so a green guard is not read as coverage.
- With the sandbox off or `allowUnsandboxedCommands` on, sandbox-owned families are unprotected; the installer check must say this.
- Held-out asks are budgeted at no more than 35% (now 33.9%); the table's estimates sum to ~+3 pts and must be measured, not assumed.

## Verification required

| Check | What |
|-------|------|
| Metamorphic checker | each guard-owned rule keeps its verdict under quoting, wrapper, env-prefix, whitespace and case variants; a variant that flips ask to allow is RED |
| Adversarial corpus | the 950 shapes in 15 families become a committed corpus with expected owner; 0 regressions versus master, 0 crashes, deadline under 4 s |
| Noise budget | `benchmarks/guard-noise` re-run per change; held-out asks of 1424 recorded, a rise over the budget is RED |
| Mutation | delete one guard-owned rule; a corpus case must go RED |

## Reversal trigger

- Move a family from sandbox to guard if the sandbox is unavailable on a supported host, or `failIfUnavailable` cannot be enforced.
- Move a family from guard to sandbox if its rule adds over 1 point of held-out asks and a bypass is found in two review rounds.
- Revisit all rows if held-out asks exceed 35%, or a real incident falls in a family marked sandbox-owned.
- Revisit when ADR-0002 is rejected or the sandbox's scope changes.

## Code-loading environment variables (decided 2026-12-21)

Evidence, from adversarial validator runs on the guard:

- Five rounds (`VAR=` prefix; eval-quoted; separate statements; export/declare/setenv; split names) led to the blunt rule at 573ae5da: ask when a loader name in `_ENV_LOADERS`, its prefixes, or ZDOTDIR is assigned anywhere in the text.
- A validator ran 672 shapes: 0 regressions. Misses remain that a static text check cannot close:
  - names built at runtime (`export $a=`, `export ${P}PATH=`);
  - indirect assignment (`declare -n`, `printf -v`, `read`, `for`, `${NAME:=x}`);
  - sourced files (`set -a; . ./env.sh`);
  - other tools (`bwrap --setenv`, `valgrind --env`, `tmux set-environment`, `gdb set environment`, `docker -e NAME`);
  - another language's runtime (`python -c 'os.environ[...]'`).
- Noise: 13 of 100 benign dev commands newly ask, for example `grep 'NODE_OPTIONS=' Dockerfile` and commit messages that mention the names.
- A broader "word anywhere" rule was drafted and NOT adopted: it adds noise and still loses to runtime-built names.

Decision: the static guard stops escalating on this family. The residuals above are covered by the sandbox (ADR-0002).

Reversal trigger: the sandbox becomes unavailable as a default.

## Gaps and open items

- Noise estimates are judgement, not measurements; the first run of `benchmarks/guard-noise` per row replaces them.
- Whether sandbox network policy can express the remote-mutation row is untested.
- The 950-shape set is one adversary's view; a second independent pass is not done.
