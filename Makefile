# Makefile — mselser95/production-skills
#
# WHY THIS FILE EXISTS, and it is the finding that produced it.
#
# This repo had no Makefile until 2026-08-29. Every scaffolded repo gets one
# (prod-new/template/Makefile), and its `check-fast` target is where the
# standard says the cheap gate lives -- but the repo that VENDS that Makefile
# had no entrypoint of its own. The consequence was measured, not guessed:
#
#   _shared/probes/row-vacuity-sweep.sh   invoked by CI: 0   by pre-commit: 0
#
# It is wired at prod-new/template/Makefile:28, so every repo scaffolded from
# here runs it. Nothing ran it HERE. Same shape for check-registries.sh, whose
# SELFTEST runs in CI while the check itself never looked at this repo's own
# four registries. Both pass today -- 36 patterns swept, 0 comment-only; 4
# registries present and explicitly empty -- which is precisely why the gap was
# invisible: an unwired gate and a passing gate print the same thing, nothing.
#
# `make check-fast` is the local gate. `make verify` is everything.
#
# THE ORDERING RULE: actionlint runs LOCALLY and first. CI cannot validate its
# own workflow files -- an invalid workflow yields zero checks, not a red one,
# and zero checks is indistinguishable from all checks passing at the branch
# protection layer. It has to be caught before the push that would silence it.

SHELL := /usr/bin/env bash
PROBES := _shared/probes
.PHONY: help suite stress suite-status forward-clock grype-db-bump pin-drift hooks doctor prepush prepush-registry prepush-summary prepush-hygiene repo-policy zizmor check-fast verify ci-status land ci-durations ci-wall-trend weights-from-ci selftests lint actionlint gates tcb evidence template-digest mutation mutation-baseline selftest-weights invariants token-report token-baseline skill-weight-baseline eval eval-extras eval-leg eval-live db-test host-live-smoke kill-durability-crud-mutants flake-ledger shard-model-fit shard-plan-check runner-dataset

help:
	@echo "doctor      read-only environment check (python3+PyYAML under -I, shellcheck, actionlint/gitleaks pins, go, hooks, docker/strace/gh/ssh info); one line per item with the fix; exit 1 if a REQUIRED one is missing"
	@echo "hooks       install the git hooks (core.hooksPath=.githooks): pre-commit + the pre-push guard; check-fast fails without them"
	@echo "prepush     run the pre-push guard by hand over HEAD vs origin/master"
	@echo "check-fast  the cheap local gate (lint + workflow validation + the repo's own probes)"
	@echo "verify      check-fast + every probe selftest + TCB verification"
	@echo "weights-from-ci per-suite CI median of the last RUNS green master runs vs the weights table: make weights-from-ci RUNS=5 [ARGS=--write]"
	@echo "shard-model-fit   refit the shard wall-time model (benchmarks/shard-model.tsv) from CI: make shard-model-fit RUNS=10 ARGS=\"--write --holdout\"; shard-plan-check [SHARDS=n] predicts (default: pr.yaml EVIDENCE_SHARDS) the plan"
	@echo "runner-dataset  append the runner-speed rows (runner.tsv + job wall + suite walls) of the last RUNS green master runs to benchmarks/runner-shards.tsv: make runner-dataset RUNS=30 [SINCE=<sha>]"
	@echo "ci-wall-trend  per-day master CI wall trend appended to benchmarks/ci-wall-trend.tsv: make ci-wall-trend DAYS=7 (manual)"
	@echo "ci-durations per-job p50/p90/max + critical path of the last N master runs: make ci-durations ARGS='-n 40' (manual)"
	@echo "ci-status   CI conclusion of a commit from the shared cache: make ci-status ARGS='conclusion <sha>' (also wait, failures)"
	@echo "suite       run ONE selftest suite and stamp the result for the pre-push guard's PREPUSH_HEAVY=ok: make suite S=scripts/tests/x-selftest.sh"
	@echo "suite-status  is the suite's stamp valid for the current inputs (valid|missing|stale|failed|host-incapable): make suite-status S=<suite>"
	@echo "flake-ledger verdict flips on unchanged inputs over the last RUNS (40) master runs -> benchmarks/flake-ledger.tsv (by hand, weekly)"
	@echo "selftests   the probe selftests only"
	@echo "invariants  the ratified invariants in verification/ratified/"
	@echo "evidence    run every gate and write .prod/evidence/<sha>.json (dimension 11)"
	@echo "template-digest  recompute prod-new/TEMPLATE-DIGEST after a reviewed template change"
	@echo "mutation-baseline  re-record benchmarks/mutation-baseline.md after adding/removing cases"
	@echo "selftest-weights   re-record benchmarks/selftest-weights.tsv (the CI shard plan's weights) from RESULTS=<run-once results.tsv> [RUN_ID=<id>]"
	@echo "token-report    agent token cost per (agentType, model) from ~/.claude* transcripts; exit 1 if tokens/completed rose >25%"
	@echo "token-baseline  re-record benchmarks/token-baseline.md (a trend, not a gate; reads \$$HOME, not in check-fast)"
	@echo "skill-weight-baseline  re-record benchmarks/skill-weight-baseline.md for the skills whose files changed (SKILLS=a,b names them, ALL=1 all) (the file-list and +5 % ratchet of the EAGER and REACHABLE sets; deliberate, never part of a gate run)"
	@echo "grype-db-bump   bump the pinned grype DB (scripts/grype-db.pin) of the image-scan jobs to the current one, checksum-verified"
	@echo "forward-clock   the date time-bomb guard: every suite of scripts/forward-clock-suites.txt with the clock +30 and +365 days ahead (heavy; its cheap tier is in the selftests)"
	@echo "pin-drift  MANUAL report: every pinned image digest / action SHA vs what its tag resolves to today (network metadata only, no pulls; never in CI; --json via ARGS=--json)"
	@echo "eval        skill-eval harness: selftest + corpus lint (hermetic, no agent, not in check-fast)"
	@echo "db-test     Docker, ~1 min: db-postgres bootstrap test, plain then timescale (not in check-fast; CI job db)"
	@echo "eval-live   PAID: every corpus task x claude,codex x skill,bare x N reps; needs EVAL_LIVE=1 (make eval-live EVAL_LIVE=1 N=3)"

# ---- the cheap gate -------------------------------------------------------
# One line: the recorder (scripts/evidence-record.sh) owns the gate list and runs each gate
# once, in a clean environment, actionlint and lint first, then `gates`. The Makefile is only
# the caller; nothing reads it to decide what is attested.
# The hooks check comes FIRST and is not a recorded gate: it is about THIS clone (core.hooksPath), not about the code, and is skipped under CI.
check-fast:
	@bash scripts/hooks-installed-check.sh
	@bash scripts/mirror-drift-check.sh
	@bash scripts/evidence-record.sh --run check-fast

# READ-ONLY environment report (never installs): what this machine lacks before a push through the guard. scripts/doctor.sh.
doctor:
	@bash scripts/doctor.sh

# Install the git hooks in this clone: pre-commit (mirrors + check-fast) and pre-push (scripts/prepush-guard.sh). Worktrees share the setting.
hooks:
	@git config core.hooksPath .githooks && chmod +x .githooks/pre-commit .githooks/pre-push && echo "hooks: core.hooksPath=.githooks"

# MANUAL docker lane (not CI, not a *-selftest): the crud kill-durability check goes RED on 4 DB-level row corruptions.
kill-durability-crud-mutants:
	@bash scripts/tests/kill-durability-crud-mutants.sh

# The pre-push guard by hand, over what HEAD adds to origin/master (the hook runs it with the pushed range).
prepush:
	@bash scripts/prepush-guard.sh

# Registry completeness alone (weights, suite-inputs for added suites, baseline + total, counts): the guard's cheapest check.
prepush-registry:
	@bash scripts/prepush-registry.sh

prepush-summary:
	@bash scripts/prepush-summary.sh lint

# GREPQ-UNDER-PIPEFAIL, portably (gate-hygiene's own scan is blind on macOS): the guard runs it over the changed shell; this target over the guard itself.
prepush-hygiene:
	@bash scripts/prepush-hygiene.sh scripts/prepush-guard.sh

# MANUAL lane, not a gate of check-fast or CI (CI runs the ONLINE variant in pr.yaml `fast`: scripts/zizmor-check.sh --online, p337; notes/cycles/2026-12-16-zizmor-audit.md): zizmor over our workflows and the template's, failing on a finding outside benchmarks/zizmor-baseline.tsv.
zizmor:
	@bash scripts/zizmor-check.sh

# SECURITY.md and .github/dependabot.yml exist; dependabot parses and covers github-actions.
repo-policy:
	@bash scripts/repo-policy-check.sh

# actionlint FIRST and locally -- see the ordering rule above.
actionlint:
	@al=$$(bash scripts/pinned-tool.sh actionlint) || { echo "actionlint missing or not the pin -- install it: go install github.com/rhysd/actionlint/cmd/actionlint@v1.7.12" >&2; exit 2; }; bash scripts/actionlint-pin-check.sh && "$$al"
	@bash prod-new/template/scripts/workflow-permissions-fitness.sh --strict-run-exprs .github/workflows
	@bash prod-new/template/scripts/actions-pinned-fitness.sh .github/workflows
	@bash prod-new/template/scripts/checkout-persist-fitness.sh .github/workflows --strict
	@bash prod-new/template/scripts/checkout-persist-fitness.sh prod-new/template/.github/workflows --strict
	@bash scripts/repo-policy-check.sh
	@bash prod-new/template/scripts/tool-install-integrity-fitness.sh
	@bash prod-new/template/scripts/tool-install-integrity-fitness.sh prod-new/template/.github/workflows prod-new/template/scripts prod-new/template/Makefile prod-new/template-crud/Makefile
	@bash prod-new/template/scripts/tool-install-integrity-fitness.sh $(wildcard prod-new/modules/*/.github/workflows) $(wildcard prod-new/modules/*/scripts) $(wildcard prod-new/modules/*/template/Makefile)
	@echo "actionlint: workflows valid, token least-privilege, tool installs verified"

# `make lint` is `scripts/lint-parallel.sh`: shellcheck at -S warning, with -x, over the
# tracked shell scripts, ONE FILE PER shellcheck call, in parallel (LINT_JOBS, default
# min(4, cores)). Largest files are dispatched first (the run lasts as long as its longest tail).
#
# CONTENT-ADDRESSED CACHE (LINT_CACHE=on|readonly|verify|off, default on; GATE_CACHE is the fallback so CI's
# `readonly` on a pull request is honoured). One entry per real file, keyed by sha256 over shellcheck's version, the flags,
# SHELLCHECK_OPTS, every .shellcheckrc on the way up, the file's path and its bytes. An earlier cache of clean verdicts was
# removed because a file that sources can read ANY file; so here such a file (a `source`/`.` command word outside a comment, or
# a `# shellcheck` source directive) is keyed on top by a digest of every tracked or untracked file of the tree, which makes
# it sound at the price of being re-run whenever anything changes. Measured here: 338 of 602 real files (11% of the bytes)
# source nothing and survive an edit elsewhere; an unchanged tree is a 100% hit (about 1.4 s against about 65 s cold,
# --cpus 2). A cold run is as long as before: shellcheck's CPU is the cost. Entries are checked before use (header = key,
# output size and hash), anything else is a miss; `verify` re-runs everything and exits 2 on an entry that lies.
#
# WHAT IS LINTED: REAL FILES. Every tracked *.sh is resolved to its real path (symlinks
# followed) and each distinct real file is linted exactly once, `shellcheck -x -S warning
# -- <path>` from the repo root. A tracked symlink is not a script of its own, it IS its
# target; findings print under the real path plus `also reachable as: <links>`. A link
# out of the tree, dangling or to a directory is exit 2. No verdict is shared between
# different real files, even byte-identical ones: four review rounds failed on predicting
# what shellcheck follows (rc files, source-path, ignored or binary sources, links out of
# the tree), and shellcheck applies those itself. Measured here: 176 tracked paths, 25 of
# them symlinks, 151 real files; sharing between byte-identical real files would have saved
# 22 invocations (761 KB), including the second copy of the largest script
# (verify-standard.sh, about 3 s of CPU), so those are linted separately on purpose.
# A symlinked script that sources directory-relatively (source-path=SCRIPTDIR) is checked
# only against its real directory's siblings.
#
# -x per file is LOOSER than the old single-call recipe in two cases: a script sourcing a
# tracked non-.sh file or an untracked file is followed and can be clean where the old
# recipe printed a false positive. So an untracked or out-of-tree sourced file can make the
# local verdict differ from CI's, which has only the clone.
#
# COST. 151 shellcheck invocations; the largest real file (verify-standard.sh, about 3 s of
# CPU alone) is the floor. CPU of one run, measured 2026-11-27 on a laptop (macOS, 4 jobs,
# shellcheck 0.11.0, load average about 9 from other work): about 19 s (17 user + 2
# system); a run under load average 50+ cost about 34 s. No wall-clock promise: it depends on load.
#
# TRACKED FILES ONLY (`git ls-files`). The gate used to walk the working tree
# while CI lints what the clone contains, so the two ran over different sets:
# raising the severity turned the local gate red on gitignored per-user
# `config.sh` files that CI has never seen, and a gate that fails only on the
# author's machine is one they learn to bypass. `git ls-files` also covers a NEW
# file the moment it is staged, which is when the pre-commit hook runs, so nothing
# being committed escapes it; uncommitted scratch and per-user config are skipped.
#
# ONE FILE PER CALL, WITH -x. Without -x shellcheck follows a sourced file only if
# that file happens to be on the same command line, so a verdict depended on which
# files shared a call. Every file is now linted alone and sources are always followed.
#
# Exit codes (0 clean, 1 findings, 2 tool error with 2 over 1; the list of what is a
# tool error, timeouts and refused links included, is in the header of the script). A lint that cannot run must not look like one that found
# nothing. The recipe is ONE command on purpose: make grades its exit status directly
# (the old multi-line recipe once stayed green over a real finding because only its
# trailing `echo` was graded).
lint:
	@command -v shellcheck >/dev/null || { echo "shellcheck missing -- brew install shellcheck" >&2; exit 2; }
	@bash scripts/lint-parallel.sh && python3 -I scripts/skill-frontmatter-lint.py && python3 -I scripts/citation-check.py >/dev/null && python3 -I scripts/heavy-container-check.py && python3 -I scripts/papers-registry-check.py >/dev/null && python3 -I scripts/guard-latency-ratchet.py --static-only && python3 -I -B scripts/mutation-parse-guard-check.py && python3 -I scripts/tmp-hygiene-check.py

# The repo's own probes, run against the repo itself -- the half that was missing.
# The list lives in scripts/evidence-record.sh (GATES, group `main`), with the reason each gate
# exists; this line only calls it. It stops at the first failing gate, as the recipe lines did.
gates:
	@bash scripts/evidence-record.sh --run gates

# The database module's bootstrap test: starts a REAL PostgreSQL per variant (Docker,
# ~30 s each), so it is in no aggregate target. The pr.yaml job `db` runs it.
# Sequential, first failure stops the target (make aborts on a non-zero recipe line).
# DB_VARIANT=all (default, local) runs everything; CI runs two legs, `plain` and `timescale`
# (job `db` matrix, parallel), each with its own bootstrap run. The scrape checks do not depend on
# the variant: promtool rides the plain leg, the revoke-monitor mutation the timescale leg.
DB_VARIANT ?= all
db-test:
	@case "$(DB_VARIANT)" in all|plain|timescale) ;; *) echo "db-test: DB_VARIANT must be all, plain or timescale (got '$(DB_VARIANT)')" >&2; exit 2 ;; esac
	@bash prod-new/modules/db-postgres/db/observability/parity-check.sh
	@case "$(DB_VARIANT)" in all|plain) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh --variant plain ;; esac
	@case "$(DB_VARIANT)" in all|timescale) bash prod-new/modules/db-postgres/scripts/db-bootstrap-test.sh --variant timescale ;; esac
	@case "$(DB_VARIANT)" in all|plain) bash prod-new/modules/db-postgres/scripts/db-scrape-test.sh --promtool ;; esac
	@case "$(DB_VARIANT)" in all|timescale) bash prod-new/modules/db-postgres/scripts/db-scrape-test.sh --mutate revoke-monitor; rc=$$?; [ $$rc -eq 1 ] || { echo "db-scrape-test: revoking pg_monitor must turn the scrape RED (exit 1), got $$rc" >&2; exit 1; } ;; esac

# ---- the full gate --------------------------------------------------------
# `mutation` records the selftests pass itself (under a run id) and reads the trend from it, so the suites run ONCE here.
verify: check-fast mutation invariants tcb

# THE RATIFIED INVARIANTS. Each is an executable test whose failure IS the
# detection -- ratification here is not a status field, and the standard says so
# in as many words: writing the key without the test 'launders scaffold-time
# authorship into ratification, which is the one thing the human gate exists to
# prevent'. Each has a package in .prod/ratify-queue/ carrying the mutation that
# was RUN to prove the test is not decoration.
#
# Globbed with a zero-guard, for the same reason selftests are: a list is a
# denominator somebody has to remember, and an invariant nothing runs is exactly
# the shape these three exist to refuse.
invariants:
	@set -e; n=0; \
	  for t in verification/ratified/inv-*.sh; do \
	    [ -f "$$t" ] || continue; \
	    printf '  %-52s ' "$$(basename $$t)"; \
	    out=$$(mktemp "$${TMPDIR:-/tmp}/invariant.XXXXXX") || { echo; echo 'invariants: mktemp failed, cannot capture the output of '"$$t" >&2; exit 2; }; \
	    if bash "$$t" >"$$out" 2>&1; then echo ok; rm -f "$$out"; else echo FAIL; awk '/^[ \t]*FAIL[ :]/ { k++; if (k <= 50) print } END { if (k > 50) printf "... %d more FAIL line(s) omitted\n", k - 50 }' "$$out" || true; tail -n 20 "$$out" || true; rm -f "$$out"; exit 1; fi; \
	    n=$$((n+1)); \
	  done; \
	  if [ "$$n" -eq 0 ]; then echo 'invariants: found ZERO ratified invariants -- refusing to report a pass over an empty set' >&2; exit 2; fi; \
	  echo "invariants: $$n ratified invariant(s) hold"

# In `verify`, NOT in `check-fast`. It re-runs all ten selftests to count what
# they actually execute, which costs about as much as the selftests target
# itself -- putting it in the pre-commit path would take the hook from ~10s to
# ~22s, and a hook people wait for is a hook people bypass with --no-verify.
# A trend belongs in the fuller gate anyway.
# The trend gate never runs a suite: it reads the counts a recorded selftests pass wrote under a run id. This target makes
# that pass first (with a run id the suite cache is off, so every suite really runs), then reads it.
# `verify` depends on this target instead of `selftests` + `mutation`: one pass, never two.
mutation:
	@id="mutation-$$PPID-$$(date +%s)"; EVIDENCE_RUN_ID="$$id" bash scripts/evidence-record.sh --run selftests && EVIDENCE_RUN_ID="$$id" bash scripts/mutation-baseline.sh

# Every selftest, enumerated by GLOB rather than by a list -- which directly
# contradicts .github/workflows/pr.yaml:48 ("Listed individually, never
# globbed"), so the disagreement is settled here rather than left for a reader
# to notice.
#
# The workflow's objection is exactly right about a BARE glob: `for f in
# _shared/probes/*-selftest.sh` reports success over an empty match if the
# directory is ever renamed, which is the fail-open shape these files exist to
# refuse. That is why the counter below exists and why it exits 2 on zero. A
# glob with a zero-guard is not fail-open; it fails on the same input that
# would make a list fail, and it cannot silently omit the one added last.
#
# Both denominators have a failure mode and they are opposite ones: a list
# shrinks silently when someone forgets to extend it, a glob widens silently
# when something unrelated matches the pattern. The list's failure is the one
# this repo has actually suffered -- sbom-ordering and check-registries sat RED
# for weeks because nothing invoked them -- so the glob is the safer default
# HERE, with the guard closing the hole the workflow names.
# THE SUITE LIST (the globs, the template-only suites and the REQUIRED ones that must exist and
# must have run) lives in ONE place, scripts/evidence-record.sh, which runs it: each suite
# once through scripts/run-once.sh (one suite may instead be served from a local content-keyed cache unless
# GATE_CACHE=off; never under CI, with a run id, or inside a recorded gate), one line per suite with its case count, which
# mutation-baseline.sh reads instead of running the suite again. There is NO aggregate line:
# `make evidence` derives the `probe-selftests` gate from the per-suite lines of the same run.
# Each suite still runs exactly once, but up to SELFTEST_JOBS of them at a time (default min(4, CPUs); SELFTEST_JOBS=1 is the old
# one-after-another loop that stops at the first failure): output is replayed in list order, after a failure nothing new starts and
# every failure that happened is reported. The rules are in the header of scripts/evidence-record.sh.
# WEB_E2E_ONLY narrows web-e2e-selftest.sh to one section; a value inherited from the invoker must never shrink the gate.
unexport WEB_E2E_ONLY
# Contributor/agent CLI over one shared cache (RUNBOOK.md): never `gh run watch`. Not a gate.
ci-status:
	@bash scripts/ci-status.sh $(ARGS)
# Host-wide landing mutex (docs/landing-lock.md): make land ARGS='bash -c "git fetch -q origin && git merge --no-edit origin/master && git push origin HEAD:refs/heads/master"'. Not a gate.
land:
	@bash scripts/land-lock.sh $(ARGS)
# Weekly, BY HAND (no scheduled workflow): rebuild benchmarks/flake-ledger.tsv from the evidence of the last RUNS master runs.
# One gh download per run not already cached (~/.cache/flake-ledger); never retries a suite. Not a gate; commit the result.
flake-ledger:
	@python3 -I -B scripts/flake-ledger.py all --runs $(or $(RUNS),40)

# Manual, never scheduled, never a gate: per-job p50/p90/max over the last N master pr.yaml runs, the jobs over the 120 s
# budget or trending up, and the critical path (the owner's rule: every CI job under 2 minutes). One API call per run, cached.
# The weights from what CI measured: the median per suite over the last RUNS green master runs (artifacts cached), as a diff
# against benchmarks/selftest-weights.tsv + time-budget.tsv. Read-only; `make weights-from-ci RUNS=5 ARGS=--write` rewrites.
weights-from-ci:
	@python3 -I -B scripts/ci-durations.py --runs $(or $(RUNS),5) $(ARGS)

# Artifacts expire: this copies the covariate rows out of the last RUNS green master runs (idempotent, append-only; scratch deleted).
runner-dataset:
	@python3 -I -B scripts/runner-dataset.py live --runs $(or $(RUNS),10) --out benchmarks/runner-shards.tsv $(if $(SINCE),--since $(SINCE))

ci-durations:
	@python3 -I -B scripts/ci-duration-report.py $(ARGS)

# Manual, never a gate: per-day runs, green %, reruns, transient reds, run wall and max selftest shard p50/p90, queue wait of the master pr.yaml runs; appends the complete days not yet in benchmarks/ci-wall-trend.tsv (idempotent).
ci-wall-trend:
	@python3 -I -B scripts/ci-wall-trend.py --days $(or $(DAYS),7)

# ONE model of a selftests shard's wall time (benchmarks/shard-model.tsv: wall = a*sum(weights) + b*max(weight) + c), refit from the last RUNS green
# master runs' shard jobs and artifacts (cached under ~/.cache/shard-model). Without ARGS it only prints the fit and its error;
# `make shard-model-fit ARGS="--write --holdout"` also reports the error on the newest run unseen, and rewrites the model file.
# `make shard-plan-check` (SHARDS defaults to pr.yaml's EVIDENCE_SHARDS) predicts every shard of the plan and fails when the largest plus the fit's error is over the 110 s budget.
shard-model-fit:
	@python3 -I -B scripts/shard-model.py fit-live --runs $(or $(RUNS),10) $(ARGS)

# SHARDS is the CI shard count, read from pr.yaml's EVIDENCE_SHARDS (single source). It is NOT `N` (eval-live's run count, N ?= 3): a shared
# variable once made this check price a 3-shard plan. An absent EVIDENCE_SHARDS fails loudly.
SHARDS ?= $(shell sed -n 's/^ *EVIDENCE_SHARDS: *"\([0-9][0-9]*\)".*/\1/p' .github/workflows/pr.yaml | head -n 1)
shard-plan-check:
	@test -n "$(SHARDS)" || { echo "FAIL: EVIDENCE_SHARDS not found in .github/workflows/pr.yaml and SHARDS not given" >&2; exit 1; }
	@bash scripts/evidence-record.sh --shard-plan $(SHARDS) | python3 -I -B scripts/shard-model.py check -

selftests:
	@bash scripts/evidence-record.sh --run selftests

# One suite, stamped (scripts/suite-stamp.sh): the evidence PREPUSH_HEAVY=ok needs. Not a gate.
suite:
	@test -n "$(S)" || { echo "usage: make suite S=<suite file>" >&2; exit 2; }
	@bash scripts/run-suite.sh "$(S)"

# Prove a suite under load: N runs beside K noise processes the script owns, kills and verifies gone (scripts/stress-suite.sh). Not a gate.
stress:
	@test -n "$(SUITE)" || { echo "usage: make stress SUITE=<suite file> [RUNS=N] [NOISE=K]" >&2; exit 2; }
	@bash scripts/stress-suite.sh "$(SUITE)" --runs "$(or $(RUNS),5)" --noise "$(or $(NOISE),4)"

suite-status:
	@test -n "$(S)" || { echo "usage: make suite-status S=<suite file>" >&2; exit 2; }
	@bash scripts/suite-stamp.sh check "$(S)"

# TCB verification is part of `verify` because the probes above are only
# meaningful if the installed copy is the one they describe.
tcb:
	@bash install.sh --verify

# EVIDENCE RECORD (dimension 11, reproducibility). Separate from `verify` on
# purpose: verify answers "is this tree green right now" and prints to a terminal
# that scrolls away, while this writes the durable answer to "under what standard
# was this commit held?". Ninety days later the CI log is gone and only the
# record can answer it.
#
# Not folded into `verify` because a record written on every local run of a
# dirty tree is noise -- those land as dirty-*.json and are gitignored, which is
# also why the filename discipline matters: a <sha>.json name is an ATTESTATION
# and must never be produced from an unclean tree.
#
# --attest: a gate that already ran in this job through scripts/run-once.sh (which every
# gate of check-fast, gates and selftests does), on the same command string and the same
# tree, is ATTESTED from its recorded line instead of being executed again; anything else is
# executed here. See evidence-record.sh.
evidence:
	@bash scripts/evidence-record.sh --attest

# Regenerating is a deliberate act, never part of a gate run. A digest recomputed
# automatically would certify whatever happened to be on disk -- which is exactly
# the "re-stamp to silence the report" failure the provenance file warns about.
template-digest:
	@bash scripts/template-digest.sh --write

# Re-recording is deliberate, like the template digest: a baseline refreshed
# automatically records whatever the suite happens to do today, which is how a
# shrinking one stops being visible.
mutation-baseline:
	@bash scripts/mutation-baseline.sh --write

# The CI shard plan's weights, from the per-suite durations of a recorded selftest run
# (EVIDENCE_RUN_ID set). Deliberate, like the baseline above; the generator refuses to
# write a partial table.
selftest-weights:
	@test -n "$(RESULTS)" || { echo "usage: make selftest-weights RESULTS=<results.tsv> [RUN_ID=<id>]" >&2; exit 2; }
	@bash scripts/selftest-weights.sh "$(RESULTS)" $(RUN_ID)

# The date time-bomb guard on every suite of scripts/forward-clock-suites.txt, at +30 and +365 days (heavy: the whole list, twice). Its
# cheap tier runs at +365 inside the selftests (scripts/tests/forward-clock-suites-selftest.sh), so CI has it; this target is the full run.
forward-clock:
	@bash scripts/forward-clock-check.sh

# Bump the pinned grype DB of the image-scan CI jobs (scripts/grype-db.pin) to anchore's current one, checksum-verified. Deliberate: commit the result.
grype-db-bump:
	@bash scripts/grype-db-bump.sh

# A MANUAL report, never a gate: it makes network requests (registry metadata over HTTPS, `gh api`), so it is
# in no CI job, no schedule and not in check-fast. It never edits a pin and always exits 0 (2 on a usage error).
pin-drift:
	@python3 -I scripts/pin-drift.py $(ARGS)

# Agent token cost, as a TREND. Deliberately outside `gates`/`check-fast`: it
# reads the user's home directory (transcripts), not the repo.
token-report:
	@bash scripts/token-report.sh

token-baseline:
	@bash scripts/token-report.sh --write

# Deliberate re-recording of the skill eager-weight ratchet, like the other baselines.
skill-weight-baseline:
	@bash $(PROBES)/skill-weight.sh --write $(if $(ALL),--all,$(if $(SKILLS),--skill $(SKILLS)))

# ---- skill-eval harness (benchmarks/eval/README.md) --------------------------
# eval: hermetic. The corpus may not exist yet; only then is an empty lint allowed.
# selftest.sh is sharded into parts (S24; `selftest.sh --parts` is the list, pinned against EVAL_PARTS by case 13i): `make eval` runs
# ALL parts then the extras, in turn; CI runs one leg per part and one for the extras (`eval-leg`, the matrix of the `eval` job).
EVAL_PARTS := adapters adapters2 core rows rows2 g23 kp0 kp1 kp2 kp3
# The corpus lint is sharded the same way (lint.sh --shard I/N): one CI leg `lint<I>` per shard, EVAL_LINT_N legs, pinned against the workflow matrix by
# scripts/tests/pr-workflow-graph-selftest.sh; `make eval` runs the unsharded lint (every task) in eval-extras.
EVAL_LINT_N := 3
# The corpus helper selftests (benchmarks/eval/lib/libtests.sh) are sharded too (--shard I/N): one CI leg `lib<I>` per shard, EVAL_LIB_N legs, pinned
# against the workflow matrix by scripts/tests/pr-workflow-graph-selftest.sh. They were the whole of the single `extras` leg (8 of its 10 minutes).
EVAL_LIB_N := 4
eval:
	@for p in $(EVAL_PARTS); do bash benchmarks/eval/selftest.sh $$p </dev/null || exit 1; done
	@$(MAKE) --no-print-directory eval-extras

eval-extras:
	@if [ -n "$(EVAL_LIBS_SKIP)" ]; then echo "eval-extras: corpus helper selftests skipped here (the lib<I> legs run them, sharded)"; else bash benchmarks/eval/lib/libtests.sh </dev/null; fi
	@if [ -n "$(EVAL_LINT_SKIP)" ]; then echo "eval-extras: corpus lint skipped here (the lint<I> legs run it, sharded)"; elif [ -d benchmarks/eval/corpus ]; then bash benchmarks/eval/lint.sh; else bash benchmarks/eval/lint.sh --allow-empty; fi
	@python3 -I -B benchmarks/routing/check.py
	@python3 -I -B benchmarks/routing/heldout-lint.py
	@bash benchmarks/routing/selftest.sh </dev/null
	@bash benchmarks/routing/live-selftest.sh </dev/null

# One CI leg: LEG is a selftest part, `lint<I>` (shard I of EVAL_LINT_N of the corpus lint) or `lib<I>` (shard I of EVAL_LIB_N of the corpus helper selftests) or `extras` (eval-extras minus the lint and the libtests: the routing gate and its selftest, benchmarks/routing/README.md). Anything else is refused by selftest.sh (exit 2): never a silent pass.
eval-leg:
	@case "$(LEG)" in \
	  extras) $(MAKE) --no-print-directory eval-extras EVAL_LINT_SKIP=1 EVAL_LIBS_SKIP=1 ;; \
	  lib[0-9]*) bash benchmarks/eval/lib/libtests.sh --shard "$(LEG:lib%=%)/$(EVAL_LIB_N)" ;; \
	  lint[0-9]*) bash benchmarks/eval/lint.sh --shard "$(LEG:lint%=%)/$(EVAL_LINT_N)" ;; \
	  *) bash benchmarks/eval/selftest.sh "$(LEG)" ;; \
	esac

# eval-live: spends money (real agent runs). Refuses unless EVAL_LIVE=1; prints the plan either way.
N ?= 3
eval-live:
	@N=$(N) bash benchmarks/eval/lib/live.sh

# host-live-smoke: OWNER-ONLY. Runs one headless skill-triggering prompt against a REAL host
# CLI (it spends tokens and needs the owner's login), so CI and agents never run it; the
# script itself refuses unless SMOKE_LIVE=1. HOST and OUT are taken with $(value ...) so make
# never expands them, reach the shell only quoted, and an empty value is an error.
#   SMOKE_LIVE=1 make host-live-smoke HOST=claude OUT=/tmp/smoke-claude.txt
# Command-line variables are exported to recipes EXPANDED (a $(shell ...) in HOST would run):
# unexport them whenever this target is a goal, so only the $(value ...) copies reach the shell.
ifneq ($(filter host-live-smoke,$(MAKECMDGOALS)),)
unexport HOST OUT
endif
host-live-smoke: export HLS_HOST := $(value HOST)
host-live-smoke: export HLS_OUT := $(value OUT)
host-live-smoke:
	@[ -n "$$HLS_HOST" ] && [ -n "$$HLS_OUT" ] || { echo "usage: SMOKE_LIVE=1 make host-live-smoke HOST=claude|codex OUT=<file>" >&2; exit 2; }
	@bash scripts/host-live-smoke.sh --host "$$HLS_HOST" --out "$$HLS_OUT"
