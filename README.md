# production-skills

The <!-- counts:skills -->11<!-- /counts --> skills that operate a production-verifiability framework — one to
CREATE a repo at the standard (`prod-new`), one to bring an existing one to it
(`prod-bootstrap`), and the rest to work inside it: an
intelligence-arbitrage loop where **expensive models orchestrate, cheap models
implement, and a deterministic verifier decides**. Each skill removes a class
of ambiguity so the work downstream of it becomes obvious enough for a smaller
model — that is the whole design.

Every skill is organization-agnostic. Every company-specific fact — spec paths,
gate commands, registry locations, budgets — lives in a local `config.sh` that
is never committed. No `SKILL.md` names an org, repo, team, or channel.

All skills share one governance preamble (`_shared/preamble.md`), <!-- counts:formats -->9<!-- /counts -->
interface formats (`_shared/formats/`): the resolved context, the change plan,
test provenance, the incident fixture, the acceptance spec and the dispatch
message (plus one JSON schema, for module selection) — plus the review audit engine
(`_shared/review-depth.md`) and the AGENTS.md routing-contract template
(`_shared/agents-template.md`) that `prod-bootstrap` installs so every agent
request in a governed repo passes through the pipeline. The formats are the
contracts of the whole system — skills are replaceable, the formats are not.

`_shared/chaos-load-framework.md` is the operational procedure for the two
dimensions nobody executes by reading: load (§25) and chaos (§13/§20/§26). <!-- counts:chaos_steps -->9<!-- /counts -->
steps, each with a "not ready if" condition, and a set of mandatory controls
that exist because each one's absence produced a green false result in one of
the <!-- counts:demos -->35<!-- /counts --> demos. It is what a "build the load/chaos experiments for X" request
resolves to, and it is referenced from every skill that can be asked for one.

Everything above is scoped to ONE repo. `_shared/domain-boundaries.md` is the
one layer above that: DOMA-style domain ownership (`foundational`/`derived`/
`aggregate`), a `domain_gateway` capability class, and the invariant that a
service outside a domain may depend only on that domain's declared gateway,
never its datastore. It is entirely OPT-IN — gated on an org-level
`_shared/domain-topology.yaml` (copy from `domain-topology.example.yaml`,
gitignored like every skill's `config.sh`) that a single-service org never
needs to create. Absent, every domain-aware step in every skill below is a
silent no-op.

| Skill | Tier | What it does |
|---|---|---|
| [`prod-spec/`](prod-spec/) | orchestrator | Intent → resolved context (~30 lines) + change plan. Writes no code. Hosts the T0 human moment. |
| [`prod-review/`](prod-review/) | orchestrator | Hard senior review of a diff vs its contract: divergence recompute, gap discovery, provenance audit, plus the full audit engine (idiom recon, blocker calibration, 10 review areas). Fixes nothing. |
| [`prod-incident/`](prod-incident/) | orchestrator | Incident → minimized invariant-asserting fixture + candidate-invariant package (both-direction evidence) + missing-signal report + gate attribution. |
| [`prod-implement/`](prod-implement/) | implementer | One bounded task inside its contract; iterates against the cheap gate under a TCB write-mask; bounded iterations; honest bail with state. |
| [`prod-test-synth/`](prod-test-synth/) | implementer | Candidate-lane tests at volume, provenance-headed and TTL'd, with generator adequacy self-checks. Cannot touch the blocking lane. |
| [`prod-ops/`](prod-ops/) | implementer | The mechanical pipeline layer: bisect, revert, flake classification, quarantine, liability sweeps, rebases. T0-invariant flakes escalate as incidents. |
| [`prod-new/`](prod-new/) | orchestrator (interactive) | **Greenfield**: create a NEW repo born at the standard — three zones, tracing, event sourcing, metrics + contracts, outbox, invariant counters, conformance kits, registries with expiry, every lane wired. Four questions, everything else derived; it builds from the catalogue of <!-- counts:modules -->42<!-- /counts --> modules below. |
| [`prod-bootstrap/`](prod-bootstrap/) | orchestrator (interactive) | Bring a repo to standard: inventory → human Q&A → spec + scaffold + AGENTS.md routing contract + gap report + ratchet refactor plan. |
| [`prod-curate/`](prod-curate/) | curation (mixed) | Batch promotion (change-detector screening, mutant-utility dedup, known-bad katas) + ratification packages so human adjudication takes minutes. |
| [`prod-architect/`](prod-architect/) | orchestrator | System design decisions from decision cards: options, trade-offs and the module selection for a design question. |
| [`prod-db-expert/`](prod-db-expert/) | orchestrator | Diagnose and fix an existing database workload: measure, find the cause, change, re-measure. |

Two rules bind every skill (see the preamble for the rest):

- **Skills may infer intent; they may never invent policy.** The escape is a
  waiver proposal with a mandatory expiry, adjudicated by a human.
- **These SKILL.md files are themselves part of the trusted computing base.**
  A weakened skill prompt is another path to green; changes to this repo go
  through the same approval flow as a ratified invariant.

## What `prod-new` can scaffold

`prod-new/template/` is the base every scaffold starts from. On top of it,
`prod-new/modules/` holds <!-- counts:modules -->42<!-- /counts --> modules, each a directory with a `module.json`
that declares its slots, what it requires and what it conflicts with.
`scripts/assemble.py` combines the selected modules. The count by the module's
`unit_kind` (the field that says what the module becomes in the scaffold):

| `unit_kind` | count | modules |
|---|---|---|
| `service` | <!-- counts:modules.service -->12<!-- /counts --> | one per language: `service-go`, `-node`, `-python`, `-java`, `-kotlin`, `-scala`, `-rust`, `-dotnet`, `-elixir`, `-ruby`, `-php`, `-cpp` |
| `database` | <!-- counts:modules.database -->10<!-- /counts --> | `db-postgres`, `-mysql`, `-sqlite`, `-sqlserver`, `-oracle`, `-mongo`, `-cassandra`, `-clickhouse`, `-dynamodb`, `-opensearch` |
| `broker` | <!-- counts:modules.broker -->5<!-- /counts --> | `broker-kafka`, `-nats`, `-rabbitmq`, `-sqs` |
| `cache` | <!-- counts:modules.cache -->2<!-- /counts --> | `cache-redis`, `-memcached` |
| `infra` | <!-- counts:modules.infra -->3<!-- /counts --> | `infra-terraform`, `-kubernetes`, `-ansible` |
| `package` | <!-- counts:modules.package -->6<!-- /counts --> | `web-react`, `web-vue`, `mobile-swift`, `mobile-flutter`, `mobile-react-native`, `design-system` |
| `none` | <!-- counts:modules.none -->4<!-- /counts --> | `cache-patterns` (guidance, no unit) and `monorepo-root` (the root of a multi-unit repo) |

The choice between them is made earlier, by `prod-architect`, from its decision
cards (`prod-architect/cards/`); `card-lint` checks that every module a card
names exists. The numbers in this table and everywhere else in this file are
generated: see "Counts are generated" below.

## The dispatch layer

The economics run through `_shared/dispatch.md` (the routing table: session
model thinks, pinned agents execute) and <!-- counts:agents -->5<!-- /counts --> agent definitions in
`agents/`: `prod-scout` (haiku, read-only recon), `prod-implementer` (sonnet,
one bounded task under the write-mask), `prod-acceptance-author` (sonnet,
writes the acceptance tests for an approved `acceptance/<feature>.yaml`
before implementation), `prod-mechanic` (haiku, prod-ops operations and
curation screening) and `prod-validator` (opus, read-only: reviews one diff,
runs the gates, proves each new check can fail by a temporary mutation).
Orchestrator skills dispatch; they do not
do mechanical work inline. Model pins live in the agent frontmatter —
retargeting a tier is a one-line change there, never a skill edit.

## Install

**New here? Read [`QUICKSTART.md`](QUICKSTART.md)** — install, the one decision
per repo, the three commands you will actually type, and what to do when a gate
goes red. The rest of this file is reference.

```bash
git clone git@github.com:mselser95/production-skills.git
cd production-skills
for s in prod-*/; do
  [ -f "$s/config.example.yml" ] || continue   # prod-architect, prod-db-expert: none
  [ -f "$s/config.sh" ] || cp "$s/config.example.yml" "$s/config.sh"
done
$EDITOR */config.sh
bash install.sh && bash install.sh --verify
```

`install.sh` flags: `--verify` (compare the install against its manifest),
`--diff` (show what drifted), `--host claude|codex|both` (default `claude`) and
`--adopt` (Codex only: replace a destination that is not ours, after moving it
under `<config>/.prod-backups/`). The header of `install.sh` lists the exit
codes (1 drift, 2 stale install, 3 writable, 4 to 7 install refusals).

`install.sh` installs the skills as **hash-verified COPIES, not symlinks**, and
records a manifest. This is deliberate and this README used to say the
opposite: the skill definitions are part of the trusted computing base, and a
symlinked install means any agent with write access edits the live TCB in
place, with nothing to notice it. `--verify` compares the installed tree
against the manifest and additionally reports STALENESS — integrity and
currency are different questions, and a clean integrity check says nothing
about whether the gate you are running is the current one.

The `do_not_touch` write-mask that `prod-implement`/`prod-ops` honor should
also be enforced mechanically: add permission deny rules for
`verification/ratified/**`, your CI config paths, and the registries to your
harness settings — the mask is policy, and prompts are not enforcement.

`config.sh` is plain shell (`KEY="value"`) despite the `.yml` on the example,
so it can be `source`d with no parser. Each skill reads shared material through
relative symlinks in its `references/`; the installer copies the files they
point to, so the installed skill has no symlinks left. `install.sh` also sets
`core.hooksPath` to `.githooks` in the checkout (the pre-commit hook keeps the
mirrored copies of `_shared` files in step on every commit).

## Second host: Codex

`bash install.sh --host codex` (or `--host both`) installs and verifies the same hash-verified
copies for the Codex host; `--verify --host codex` checks them. The skills and agents are written
in a neutral vocabulary: `_shared/hosts.md` maps each neutral term to its form on each host, and
`_shared/probes/host-vocabulary.sh` (gate `host-vocabulary`) fails when core text uses a host-specific
name outside that file's allowlist.

Whether an installed host can really reach the agents is checked by an OWNER-run live smoke, never by
CI or an agent: `SMOKE_LIVE=1 make host-live-smoke HOST=claude|codex OUT=<evidence-file>` (the same as `SMOKE_LIVE=1 scripts/host-live-smoke.sh --host claude|codex --out <evidence-file>`).
It installs into a temporary home, drives the real host once, and writes the evidence file. Without
`SMOKE_LIVE=1` it exits 3 and runs nothing; its selftest uses fake hosts only.

## Harness hooks and config

Two things this repo enforces through the Claude Code harness rather than through
prose, because prose is read and then overridden by whoever is in a hurry. Both
run from the checkout (`~/dev/personal/production-skills`), both are wired in
every `settings.json` the user runs (`~/.claude`, `~/.claude-bloxroute`,
`~/.claude-clc`), and both have a selftest under `_shared/probes/` that shows
each decision RED on a fixture where it must fire.

| hook | event | what it refuses / reports |
|---|---|---|
| `_shared/hooks/agent-dispatch-guard.sh` | `PreToolUse` on `Agent` | `general-purpose`/`fork` dispatches inside a governed repo (names the pinned agent); forks for implementation anywhere; injects the context-budget rules into research agents |
| `_shared/hooks/memory-index-check.sh` | `SessionStart` | a `MEMORY.md` the harness would truncate (>200 lines or >25 KB, lines >160 chars), broken index links, and orphan memories no index or hub line reaches; prints one `memory-index: ok\|FAIL` line per session |

Settings that go with them (`settings.json`, user scope):

```json
{
  "autoMemoryDirectory": "~/.claude-memory",
  "autoDreamEnabled": false,
  "subagentPromptCacheTtl": "1h",
  "bashOutputMaxChars": 12000,
  "hooks": {
    "PreToolUse":   [{ "matcher": "Agent", "hooks": [{ "type": "command", "command": "bash ~/dev/personal/production-skills/_shared/hooks/agent-dispatch-guard.sh", "timeout": 10 }] }],
    "SessionStart": [{ "hooks": [{ "type": "command", "command": "bash ~/dev/personal/production-skills/_shared/hooks/memory-index-check.sh", "timeout": 10 }] }]
  }
}
```

`autoMemoryDirectory` is used by the CLI DIRECTLY as the memory directory (`~/`
expanded, no per-project subdirectory — verified in the 2.1.289 bundle, the docs
only say "a different location"), so one store serves every project and config
dir without the symlink hack. `autoDreamEnabled` is in the settings schema but
not the docs ("background memory consolidation"); it is pinned `false` because
the index is hand-kept and gated, and consolidation belongs behind a gate
(SkillGLoW 2609.02217), never unattended.

The index itself is regenerated with `python3 scripts/memory-reindex.py [DIR]`:
operational and standing-rule memories keep one short line each, the long tail
is grouped into `hub-*.md` files (one index line per hub, member lines verbatim
inside). Re-running on an unchanged store is byte-identical. The design rests on
the harness bound (first 200 lines / 25 KB of `MEMORY.md`, nothing else loaded)
and on DreamBench-SWE 2608.20664 (verbatim per-repo records beat summaries);
MemoryArena 2602.16313 does NOT support "small core + retrieval" and is not cited
for it.

## Working on this repo

This repo is shell, Python and markdown; its gates run from the checkout.

After a union merge of a registry file, `python3 -I -B scripts/registry-dedupe.py FILE` keeps the higher count of a duplicated selftest row; to do it on every merge: `git config merge.registry.driver 'scripts/registry-merge-driver.sh %O %A %B'` (`.gitattributes` names the files).

| command | what it runs |
|---|---|
| `make check-fast` | the cheap gate: `actionlint`, shellcheck, then the repo's own probes (<!-- counts:gates -->37<!-- /counts --> gates are declared in `scripts/evidence-record.sh`, the one list of them) |
| `make selftests` | every probe selftest (<!-- counts:selftests -->226<!-- /counts --> suites) |
| `make verify` | check-fast, the selftests with the mutation trend, the ratified invariants, and the TCB check |
| `make eval` | the skill-evaluation harness, hermetic (selftest and corpus lint); `make eval-live` spends money and needs `EVAL_LIVE=1` |
| `make db-test` | the database module's bootstrap test on real PostgreSQL in Docker; not in `check-fast` |
| `make evidence` | run every gate and write the evidence record |
| `make help` | the rest, with one line each |

- **CI:** `.github/workflows/pr.yaml` is the one workflow (<!-- counts:workflows -->1<!-- /counts -->). It has
  <!-- counts:ci_jobs -->16<!-- /counts --> jobs: `fast` runs `make check-fast`, `selftests` shards the suites,
  `attest` checks that every gate ran, and the others cover the eval harness,
  the database module, module rules, the scaffold and the suite-input
  declarations. `scripts/evidence-record.sh` owns the gate list; nothing else
  repeats it.
- **Hooks:** `.githooks/pre-commit` re-syncs the mirrored copies of `_shared`
  files. `install.sh` points `core.hooksPath` at it. (The two Claude Code
  harness hooks are described below, under "Harness hooks and config".)
- **Eval harness:** `benchmarks/eval/` answers whether a skill makes an agent
  produce better output than the same agent without it. Its own README has the
  method; the other files in `benchmarks/` are baselines and ledgers the gates
  read (mutation counts, selftest weights, suite inputs, token and skill
  weight).
- **Notes:** `RUNBOOK.md` holds what a failure message cannot say (why the gate
  is `make verify`, the install exit codes, adding a probe, changing the
  template). `STATE.md` is the running log of the long-lived goal for this repo.
  `QUICKSTART.md` is the short path for a newcomer.

## License

All rights reserved. This repository is proprietary: nobody may use, copy,
modify or distribute it without the owner's prior written permission. See
[`LICENSE`](LICENSE); enquiries via https://github.com/mselser95.

## Counts are generated

Every number in this file that comes from the tree sits inside a marked
region, for example `<!-- counts:modules -->42<!-- /counts -->`. Nobody types
those values. `python3 -I -B scripts/counts.py --write` recomputes them from the
tree and rewrites both the regions and `docs/counts.json`; `--check` exits 1
and names each region that disagrees with the tree. `make check-fast` runs the
check (the gate `counts-current`), so a change that adds a module, a skill or
a gate cannot merge with an old number in the README. A new number worth
quoting is a new key in `scripts/counts.py`, not a new sentence by hand.

## Validation

Skill files are validated with
[skill-optimizer](https://github.com/fastxyz/skill-optimizer) (`prompt`
surface). In <!-- counts:skill_optimizer_dirs -->9<!-- /counts --> of the <!-- counts:skills -->11<!-- /counts --> skill directories, `.skill-optimizer/` holds the
committed config AND the **frozen task set** (`tasks.generated.json`) — tasks
are regenerated only deliberately, because unfrozen tasks make run-to-run
scores incomparable. The other <!-- counts:skills_without_optimizer -->2<!-- /counts --> skills have no such directory: the static
probes below are what covers them, and `doctor --static` has nothing to read
there.

Two classes of check, used differently (the repo's own GATE/SIGNAL
discipline):

Two GATEs, and they check different things. Run both.

- **GATE:** `skill-optimizer doctor --static`, from inside each skill directory
  that has a `.skill-optimizer/`
  (it reads `./.skill-optimizer/skill-optimizer.json`, so the working directory
  is load-bearing). This validates the **optimizer config** — authModes, task
  freezing, benchmark wiring. Run from the wrong directory it prints
  `ERROR: Cannot read config` **and exits 0**, so read the output, not only the
  status.

- **GATE:** `bash _shared/probes/skills-static.sh` — validates the **SKILL.md
  frontmatter**, which the tool above does not. Measured once by mutating
  a copy of `prod-ops` and running both against the same fixtures:

  | mutation to SKILL.md | `doctor --static` | `skills-static.sh` |
  |---|---|---|
  | `description:` present but empty | rc=0, "0 error(s)" | FAILS |
  | frontmatter invalid YAML | rc=0, "0 error(s)" | FAILS |
  | `SKILL.md` deleted entirely | rc=1 (caught) | FAILS |

  An empty description is the state that makes a skill unreachable in practice
  — it is the only text the model sees when choosing a skill — while every
  other structural check stays green. That is the gap the local probe closes.

  Do not substitute `claude plugin validate <skills-dir>` for either. Probed in
  the same measurement, it PASSED all three mutations when applied to a **nested** skill: it
  does not descend into nested skill directories.

  `skills-static-selftest.sh` proves every rule fires on a fixture where that
  rule's property is false, including a green baseline (without which
  every case could "pass" because the probe fails on everything) and a
  zero-subjects case that exits 2 rather than 0.
- **GATE:** `bash _shared/probes/skill-weight.sh` — bounds what a skill loads
  BEFORE it works, as two sets: EAGER (SKILL.md + what its opening paragraph
  orders read first, wording-sensitive) and REACHABLE (SKILL.md + every
  `references/` file it names). Ceilings 64,000 and 128,000 bytes; SKILL.md at
  most 500 lines. A bare `references`, a glob or a `..` segment fails: name files
  directly. A PROBE (executable `.sh` under `references/probes/`
  whose real path is in `_shared/probes/`; in an installed copy, which has no
  `_shared/probes/`, a real file in the skill's own `references/probes/`) is
  listed, not gated; in the read-first paragraph it fails;
  any other file under `references/probes/`, including a real file there in this
  repo, is counted. `make skill-weight-baseline` records
  each FILE LIST (a change fails until re-recorded; growth above 5 % fails), for the skills whose
  reachable files changed only (`SKILLS=a,b` names them, `ALL=1` is the wholesale form); a diff that
  raises the row of a skill none of whose files changed fails unless a dated
  `obligation: skill-weight-rerecord` waiver names it. <!-- counts:skill_weight_waivers -->2<!-- /counts -->
  liabilities in `registries/waivers.yaml`, each with its own expiry, excuse a
  ceiling. It cannot see paths outside `references/` (`demos/INDEX.md` is
  uncounted), transitive reads, or whether a model obeys.
- **SIGNAL:** `bash _shared/probes/benchmark-currency.sh` — before reading any
  score, ask whether it is still ABOUT the skill it sits next to. A committed
  score stops describing a skill the moment its `SKILL.md` changes, so the
  probe compares the two and reports each skill whose score is older than its
  text, or that has never been benchmarked.

  A stale score is not a finding about the skill; it is a finding about the
  score. Do not work the gaps in a stale report — they were measured against
  text that has since changed. This probe is advisory (exit 0) on purpose:
  refreshing needs Codex credentials, and a gate that fails until a human
  performs an action they may not be able to perform is a gate that gets
  disabled, taking the honest ones with it. It is wired into no `make` target.

- **SIGNAL:** `skill-optimizer run` against the frozen tasks — the prompt
  surface scores *lexical recall* of section content, so a paraphrased-but-
  correct response can score low; treat deltas against the frozen baseline as
  review input, never as a hard gate, and read the failing evaluations before
  believing them.

## Prerequisites in the target repo

The skills assume a repo that declares, minimally:

```yaml
# production.yaml (spec-lite v0)
tier: 0|1|2
invariants: []      # ids resolving to symbols under verification/ratified/
capabilities: []    # declared boundaries with a class each
```

plus, as the framework hardens: `verification/ratified/**` under server-side
protection, the liability registries, and a cheap-gate command. Skills degrade
gracefully — each one's Bail section says exactly what it needs and cannot
fake.

Optionally, when the org has adopted a domain topology
(`_shared/domain-topology.yaml`), `production.yaml` also carries
`service.owning_domain`, `service.domain_role`
(`foundational|derived|aggregate`) and `domain_dependencies: []` — see
`_shared/domain-boundaries.md`.
