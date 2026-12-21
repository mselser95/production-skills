# Batch 6: Phase 4, Codex as a second host

Base: origin/master 1c4f646. Validated with plan-dag: 8 tasks, 3 waves.

## Already on master (do not redo)

- `_shared/hosts.md`. It maps model names, `tools:`, permissionMode, the "forbid spawning" restriction, the agents dir
  and generic hooks.
- `install.sh --host claude|codex|both`. Agents become `<codex home>/agents/<name>.toml`, ownership is tracked by a
  manifest, and the install uses staging and a lock.
- The eval harness's hosts: `benchmarks/eval/hosts/{claude,codex,stub}.sh` and `lib/parse_codex.py`.

## Inventory (Opus planner, 2026-12-05)

The count covers the 9 `prod-*/SKILL.md`, `agents/*.md`, `_shared/*.md` and `_shared/formats/*.md` on master,
leaving out hosts.md.

**Prose hits:**

| Term | Hits |
|---|---|
| Agent tool | 7 |
| Agent call | 4 |
| Agent dispatch | 1 |
| Skill tool | 2 |
| Workflow tool | 1 |
| `run_in_background` | 6 |
| sonnet | 8 |
| haiku | 10 |
| opus | 2 |
| CLAUDE.md | 2 |
| AGENTS.md | 7 |

About 25 of them are in `_shared/dispatch.md:17-87`.

**Zero hits:** `subagent_type`, TodoWrite, AskUserQuestion, `.claude/`, settings.json, PreToolUse, "Claude Code".

The frontmatter `tools:` and `model:` lines are translated by the installer and stay as they are.

## Design: a neutral core plus a mapping table (decided)

Codex reads skill text verbatim; nothing translates it at run time. The core prose therefore uses NEUTRAL verbs, and
hosts.md gains a **Vocabulary** table that maps each verb to the Claude and Codex forms. The probe enforces it.

**Fixed verb set.** Every W1 task uses exactly these:

| Neutral term (core text) | Claude form | Codex form |
|---|---|---|
| dispatch a subagent / the subagent dispatch | Agent tool (`model`, `run_in_background`) | spawn an agent role (`agents/<name>.toml`) |
| load a skill | Skill tool | skill discovery (`.agents/skills`) |
| run a workflow | Workflow tool | none (UNSUPPORTED: run the steps by hand) |
| run in the background | `run_in_background: true` | UNVERIFIED |
| cheap tier / standard tier / strong tier | haiku / sonnet / opus | the model keys in the role TOML |
| the instructions file | CLAUDE.md | AGENTS.md |

**Allowlist,** which lives in hosts.md and is read by the probe:
- agent frontmatter (`model:`, `tools:`);
- measured-history lines, e.g. "ran 6 times on sonnet": they are a record, not an instruction;
- hosts.md itself;
- quoted CLI output.

## Waves

1. **Wave 1** (all disjoint): T-hosts-vocab, T-neutral-dispatch, T-neutral-agents, T-neutral-skills,
   T-install-smoke, T-live-smoke.
2. **Wave 2:** T-vocab-probe. It is hermetic and under 15 s, and fails on an unmapped host term in core text. It
   reads the table and the allowlist from hosts.md, with one mutation per rule.
3. **Wave 3:** T-wire-batch6:
   - registries, Makefile and README;
   - the install.sh mirrors and TEMPLATE-DIGEST;
   - the references/ mirrors of the rewritten files.

## Smoke

- **T-install-smoke (hermetic):** `install.sh --host claude|codex|both` into a temporary HOME/CODEX_HOME.
  - It checks the layout.
  - It parses every generated TOML with Python's tomllib, against the documented role schema: `name`,
    `description` and `developer_instructions` are required; the optional keys are `model*`, `features.*`,
    `skills.config` and `skills.include_instructions`.
  - Installing twice gives no diff, and `--verify` is consistent.
  - It never touches the real ~/.codex or ~/.claude.
- **T-live-smoke:** `scripts/host-live-smoke.sh` refuses to run unless `SMOKE_LIVE=1`.
  - It runs one trivial prompt that triggers a skill, headless, inside the eval sandbox profile, through the
    existing `benchmarks/eval/hosts/{claude,codex}.sh`.
  - The selftest covers the refusal and the argv the script builds, with a stub host.
  - Agents NEVER run it. The owner runs it once per host, and until then it counts as **needs input**.

## Dropped from the planner's list

- **T-install-uninstall:** master has no uninstall, and an uninstall acting on the owner's home is not part of the
  goal. Add it later if asked.

## UNVERIFIED (from the official Codex docs; resolve with the owner's live smoke)

- that `developer_instructions` and `model` take effect in a spawned role;
- whether `multi_agent_v2` still honours `agents/*.toml`;
- background exec on Codex;
- how Codex handles unknown frontmatter keys;
- how relative references/ paths resolve;
- where user skills live: the docs list `~/.agents/skills`, not `$CODEX_HOME/skills`.
