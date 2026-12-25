#!/usr/bin/env bash
# probe-wiring.sh — every probe this repo ships must be INVOKED by something.
#
# WHY THIS EXISTS, measured rather than imagined.
#
# On 2026-08-29 this repo shipped eleven probes. One of them,
# _shared/probes/row-vacuity-sweep.sh, was invoked by CI zero times and by the
# pre-commit hook zero times -- while being wired into
# prod-new/template/Makefile, so that every repo SCAFFOLDED from here ran it
# faithfully. The framework vended a gate it did not run on itself.
# check-registries.sh had the same shape: its selftest ran in CI, the check
# itself never looked at this repo's own four registries.
#
# Neither was findable by reading. Both probes PASSED when finally run, so
# there was no red to notice, and an unwired gate and a passing gate print the
# same thing: nothing. The mapping that found them was built by hand -- which
# means it decays the moment somebody adds probe number twelve.
#
# That is dimension 16 of the standard ("mechanisms are DRIVEN, not merely
# present") turned on this repo itself. A mechanism nothing invokes is not a
# weaker version of a gate; it is a document that looks like a gate, and it is
# strictly worse than no gate because the repo believes it is covered.
#
# WHAT COUNTS AS AN INVOKER: the Makefile, the CI workflows, the git hooks.
# Being named in a COMMENT does not count -- that is the comment-as-code defect
# this repo has now recorded six times -- so every candidate line is stripped of
# comments before it is searched.
#
# Exit: 0 every probe is invoked · 1 one or more are orphaned · 2 refused to answer
set -uo pipefail


cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" || exit 2

PROBE_DIR="${1:-_shared/probes}"
PROBE_DIR="${PROBE_DIR%/}"   # `scripts/` and `scripts` must name the same dir;
                             # find would otherwise emit `scripts//x.sh` and no
                             # exception key could ever match it.
[[ -d "$PROBE_DIR" ]] || { echo "probe-wiring: no $PROBE_DIR -- nothing to check, which is not a pass" >&2; exit 2; }

# A `sort` that aborts (the image's Rust coreutils sort exits 134 when it cannot spawn a thread under a low container pids limit) leaves an EMPTY or
# PARTIAL list; every list below is read through its sort's own status, never through the pipeline's last word alone.
sort_abort() { echo "probe-wiring: sort aborted (rc $1): the container's pids limit is probably too low (give --pids-limit 2048); a partial list is not a result" >&2; exit 2; }

# The invoker surfaces. A probe is wired if any of these EXECUTES it.
surf_out=$(
  { [[ -f Makefile ]] && echo Makefile
    find .github/workflows -maxdepth 1 -type f \( -name '*.yaml' -o -name '*.yml' \) 2>/dev/null
    find .githooks -maxdepth 1 -type f 2>/dev/null
  } | sort -u; exit "${PIPESTATUS[1]}"
); src=$?
(( src == 0 )) || sort_abort "$src"
SURFACES=()
while IFS= read -r _l; do SURFACES+=("$_l"); done <<<"$surf_out"
[[ -n "$surf_out" ]] || SURFACES=()
if (( ${#SURFACES[@]} == 0 )); then
  echo "probe-wiring: found ZERO invoker surfaces (no Makefile, no workflows, no hooks)." >&2
  echo "  Every probe would be reported orphaned, which measures this script, not the repo." >&2
  exit 2
fi

# Comment-stripped body of every surface, concatenated once. Shell and YAML both
# use '#', so one filter serves both. Anchoring on '^[[:space:]]*#' keeps a '#'
# that appears mid-line (a URL fragment, a printf) from eating real code.
haystack=$(cat ${SURFACES[@]+"${SURFACES[@]}"} 2>/dev/null | sed 's/^[[:space:]]*#.*$//')
grep -q '[^[:space:]]' <<<"$haystack" || {   # not ${haystack//[[:space:]]/}: that substitution is quadratic on bash 3.2 (minutes on this repo's surfaces)
  echo "probe-wiring: every invoker surface is empty after stripping comments -- refusing to report" >&2
  exit 2
}

# THE RUNNER AS A SURFACE. `make gates` / `make selftests` / `make check-fast` are one line each
# calling scripts/evidence-record.sh, which owns the gate list (GATES) and the suite list
# (SUITE_*). The Makefile therefore no longer NAMES the scripts, the runner does. Its lists count
# as invocations under two conditions, so this is not a loophole:
#  (a) only for what a surface (Makefile / workflow / hook, comments stripped) really drives:
#      `evidence-record.sh --run gates` drives the `main` gates, `--run check-fast` the `pre` and
#      `main` ones, `--run selftests` the suite lists, `--run <id>` that gate, `--attest` every gate
#      (it executes the ones no line vouches for). If nothing drives the runner, its lists drive
#      nothing and every script named only there is an orphan.
#  (b) only GATES entries (`"id|command"`), the SUITE_* and RUNNER_HELPERS array bodies count, read with comment
#      lines removed: a script named in a runner comment, a header or another string is not wired.
RUNNER=scripts/evidence-record.sh
if [[ -f "$RUNNER" ]]; then
  driven=$(grep -oE 'evidence-record\.sh[[:space:]]+(--run[[:space:]]+[A-Za-z0-9_ -]*|--attest)' <<<"$haystack" || true)
  if [[ -n "$driven" ]]; then
    runner_src=$(grep -v '^[[:space:]]*#' "$RUNNER" || true)
    ids_in() { sed -n -E "s/^$1=\\((.*)\\)[[:space:]]*\$/\\1/p" <<<"$runner_src"; }
    array_body() { sed -n "/^$1=(/,/^)/p" <<<"$runner_src" | sed '1d;$d'; }
    gate_ids=(); gate_cmds=()
    entry_re='"([A-Za-z0-9_-]+)\|(.*)"[[:space:]]*$'   # not anchored at the line start: the comment stripping above is what keeps `# "id|cmd"` out
    while IFS= read -r l; do
      if [[ "$l" =~ $entry_re ]]; then gate_ids+=("${BASH_REMATCH[1]}"); gate_cmds+=("${BASH_REMATCH[2]}"); fi
    done < <(array_body GATES)
    pre=" $(ids_in PRE_IDS) "; post=" $(ids_in POST_IDS) "; agg=" $(ids_in AGG_IDS) "
    want_main=0; want_pre=0; want_suites=0; want_all=0; want_ids=" "
    for w in $driven; do
      case "$w" in
        gates) want_main=1 ;;
        check-fast) want_main=1; want_pre=1 ;;
        selftests) want_suites=1 ;;
        --attest) want_all=1 ;;
        evidence-record.sh|--run) ;;
        *) want_ids="$want_ids$w " ;;
      esac
    done
    runner_text=""
    for i in "${!gate_ids[@]}"; do
      id="${gate_ids[$i]}"; take=0
      if (( want_all )); then take=1
      elif [[ "$want_ids" == *" $id "* ]]; then take=1
      elif [[ "$pre" == *" $id "* ]]; then (( want_pre )) && take=1
      elif [[ "$post" == *" $id "* || "$agg" == *" $id "* ]]; then :
      else (( want_main )) && take=1
      fi
      (( take )) && runner_text+="${gate_cmds[$i]}"$'\n'
    done
    # RUNNER_HELPERS: the scripts the runner itself executes (run-once.sh), driven whenever it is
    runner_text+="$(array_body RUNNER_HELPERS)"$'\n'
    if (( want_suites )); then
      for a in SUITE_GLOBS SUITE_TEMPLATE SUITE_REQUIRED; do runner_text+="$(array_body "$a")"$'\n'; done
    fi
    haystack+=$'\n'"$runner_text"
  fi
fi

probes_out=$(find "$PROBE_DIR" -name '*.sh' -type f | sort; exit "${PIPESTATUS[1]}"); frc=$?
(( frc == 0 )) || sort_abort "$frc"
PROBES=()
while IFS= read -r _l; do PROBES+=("$_l"); done <<<"$probes_out"
[[ -n "$probes_out" ]] || PROBES=()
if (( ${#PROBES[@]} == 0 )); then
  echo "probe-wiring: found ZERO probes in $PROBE_DIR -- a clean result over nothing is not a clean result" >&2
  exit 2
fi

# DECLARED EXCEPTIONS: probes this repo ships and deliberately does not run.
# Each carries its reason -- the reason this list exists rather than
# a silent exclusion.
#
#   verify-standard.sh implements the GO toolchain and REFUSES to run here
#   (`detected 'unknown'`, exit 2). This repo is shell and markdown. The probe
#   is EDITED here and EXECUTED in scaffolded repos, where the template's
#   Makefile drives it -- so it is not an orphan, it is a vended artifact whose
#   invoker lives downstream.
#
# Each entry carries its reason, and an entry naming a probe that no longer
# exists is an ERROR rather than a no-op: an exception list that can accumulate
# dead entries eventually excuses something nobody decided to excuse.
# Keyed by PATH, not basename, and that was a defect found by review on
# 2026-08-29. With basename keys the staleness check fired for ANY directory
# this probe was pointed at: `probe-wiring.sh scripts/` exited 2 complaining
# that verify-standard.sh "does not exist in scripts/" -- which is true and not
# a finding, since that exception was never about scripts/. The tool took a
# directory argument it could not actually serve.
#
# A path key also says which tree the excuse belongs to, so an exception is
# checked for staleness only when its own directory is the one being scanned.
# dirname without a fork (this probe ran dirname once per exception, twice per run: measured 0.35 s of a 0.6 s run, and 37 runs
# per `gates-are-driven-modules`; the two exception loops inline the same thing). Same answer as dirname for the paths used here: a/b -> a, b -> ., /b -> /.
dir_of() { local x="$1"; if [[ "$x" != */* ]]; then DIR_OF=.; else x="${x%/*}"; DIR_OF="${x:-/}"; fi; }

# DECLARED EXCEPTIONS as two parallel indexed arrays (bash 3.2 has no associative arrays): EXC_KEYS[i] is the probe, EXC_VALS[i] its reason.
# exc <probe> <reason> appends one pair; exc_val <probe> sets EXC_VAL to the reason and returns 0 only when the probe is declared with a non-empty reason.
EXC_KEYS=(); EXC_VALS=()
exc() { EXC_KEYS+=("$1"); EXC_VALS+=("$2"); }
exc_val() { local i; EXC_VAL=; for ((i = 0; i < ${#EXC_KEYS[@]}; i++)); do if [[ "${EXC_KEYS[i]}" == "$1" ]]; then EXC_VAL="${EXC_VALS[i]}"; [[ -n "$EXC_VAL" ]]; return; fi; done; return 1; }
exc _shared/probes/verify-standard.sh "Go-only probe, refuses to run on this repo (exit 2); executed in scaffolded repos via the template Makefile"
exc _shared/probes/write-mask-check.sh "agent tool, not a gate of this repo (this repo declares no do_not_touch mask for itself): the prod-review validator runs it on an implemented diff against the resolved context of the task (prod-review Phase 5, prod-implement RULE EXISTING-TESTS); proven by write-mask-check-selftest.sh via the *-selftest.sh glob"
exc prod-new/template/scripts/changed-line-coverage.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
exc prod-new/template/scripts/check-template-drift.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
exc prod-new/template/scripts/acceptance-coverage.sh "executed in scaffolded repos by the template Makefile ('make acceptance', inside check-fast); edited here, not run here"
exc prod-new/template/scripts/acceptance-gap.sh "agent tool, run by the orchestrator in scaffolded repos on supplied result files (not by the Makefile: the gap needs results only the orchestrator has); edited here, not run here"
exc prod-new/template/scripts/coverage.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
exc prod-new/template/scripts/error-handling-fitness.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
exc prod-new/template/scripts/tests/lib/mutant.sh "a sourced helper, not an entry point: the vendored non-vacuity-selftest.sh (make check-fast) sources it for its mutation cases and fails when it is missing; edited here, not run here"
exc prod-new/template/scripts/actions-pinned-fitness.sh "executed in scaffolded repos by the template Makefile (make actions-pinned-fitness, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/checkout-persist-fitness.sh "executed in scaffolded repos by the template Makefile (make checkout-persist-credentials-fitness, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/tool-install-integrity-fitness.sh "executed in scaffolded repos by the template Makefile (make tool-install-integrity-fitness, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/actionlint-fitness.sh "executed in scaffolded repos by the template Makefile (make actionlint-fitness, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/verify-attestation.sh "executed in scaffolded repos by pr.yaml attest-build and a release/deploy step (selftest: make verify-attestation-selftest, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/verify-image.sh "executed in scaffolded repos by a deploy/promote step and make verify-image; its selftest and wiring fitness run in check-fast (make verify-image-fitness); edited here, not run here"
exc prod-new/template/scripts/workflow-permissions-fitness.sh "executed in scaffolded repos by the template Makefile (make workflow-permissions-fitness, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/image-pinned-fitness.sh "executed in scaffolded repos by the template Makefile (make image-pinned-fitness, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/vuln-gate.sh "executed in scaffolded repos by the template Makefile (make vuln-gate, inside check-fast) and by vuln-scan.sh in ci.yaml / pr.yaml / nightly.yaml; edited here, not run here"
exc prod-new/template/scripts/vuln-scan.sh "executed in scaffolded repos by the vuln-scan job of ci.yaml, pr.yaml and nightly.yaml (needs network and the grype DB); edited here, not run here"
exc prod-new/template/scripts/dependabot-coverage-fitness.sh "executed in scaffolded repos by the template Makefile (make dependabot-coverage-fitness, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/reproducible-build-check.sh "executed in scaffolded repos by the template Makefile (make repro-build-check, inside check-fast); edited here, not run here"
exc prod-new/template/scripts/kill-durability.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
exc prod-new/template/scripts/no-unfilled-slots.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
exc prod-new/template/scripts/retry.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
exc prod-new/template/scripts/verify-standard.sh "executed in scaffolded repos by the template Makefile or its workflows; edited here, not run here"
# Added 2026-10-02. Not a gate: an agent TOOL the prod-implementer runs in
# the target repo (prod-implement/references/probes/), so it has no Makefile
# invoker here. Its verdicts are proven by prove-mutation-selftest.sh, which
# `make selftests` runs via the *-selftest.sh glob.
exc _shared/probes/skill-sql-live.sh "opt-in live lane, needs Docker and the pinned PostgreSQL image (the hermetic check of the same fences is the sql-parse rule of skills-static.sh); a human runs it after editing a prod-db-expert playbook, not this repo's Makefile or CI; its refusal of unlabelled containers, its own-database-only statements and its SQLSTATE verdicts are proven by skill-sql-live-selftest.sh against a fake docker"
exc prod-new/modules/db-postgres/scripts/db-pin-verify-live.sh "opt-in verifier, needs Docker and the images (the offline gate is db-pin-check.sh); a human runs it when bumping the image pair (README); proven by db-pin-verify-live-selftest.sh with a fake docker"
exc prod-new/modules/db-postgres/scripts/db-outbox-check.sh "static gate of the db-postgres outbox overlay (db/outbox, compose.outbox.yml); run first by db-bootstrap-test.sh, which the make target db-test runs in CI job db, and on its own by a service that copies the overlay; proven by db-outbox-selftest.sh"
exc prod-new/modules/db-postgres/scripts/db-outbox-live.sh "opt-in live run of the outbox against a real PostgreSQL (needs Docker and the pinned image; the hermetic gate is db-outbox-check.sh); a human runs it, not this repo's Makefile; its hermetic parts are proven by db-outbox-selftest.sh"
exc scripts/host-probes/sqlite-ci-behaviour.sh "host capability probe, run by scripts/suite-stamp.sh for a probe:<name> row of benchmarks/prepush-host-needs.tsv (decides whether the pre-push guard trusts a sqlite suite or leaves it to CI); not a gate of CI; proven by scripts/tests/host-probe-selftest.sh"
exc scripts/host-probes/ps-ci-container.sh "host capability probe, run by scripts/suite-stamp.sh for a probe:<name> row of benchmarks/prepush-host-needs.tsv (decides whether the pre-push guard trusts a container-only selftest or leaves it to CI); not a gate of CI; proven by scripts/tests/host-probe-selftest.sh"
exc scripts/host-probes/ps-usable.sh "host capability probe, run by scripts/suite-stamp.sh for a probe:<name> row of benchmarks/prepush-host-needs.tsv (decides whether the pre-push guard trusts the tmpname-symlink selftest, which walks its ancestors with ps, or leaves it to CI where ps works); not a gate of CI"
exc scripts/host-probes/nested-sandbox.sh "host capability probe, run by scripts/suite-stamp.sh for a probe:<name> row of benchmarks/prepush-host-needs.tsv (decides whether the pre-push guard trusts the shell-diff selftests, which wrap shells in sandbox-exec or leaves it to CI); not a gate of CI"
exc scripts/host-probes/pgrep-usable.sh "host capability probe, run by scripts/suite-stamp.sh for a probe:<name> row of benchmarks/prepush-host-needs.tsv (decides whether the pre-push guard trusts the secret-heldout selftest, whose measure.sh reaps children with pgrep or leaves it to CI); not a gate of CI"
exc scripts/mutation-noop-shim.sh "agent tool: a human or agent runs it on ONE selftest by hand to find sed -i no-op mutants a static checker cannot see (it needs a run, so it is not a gate of this repo's Makefile); proven by mutation-noop-shim-selftest.sh, which make selftests runs via the *-selftest.sh glob"
exc scripts/suite-inputs-confirm.sh "operator tool: confirms PROPOSED benchmarks/suite-inputs.tsv rows by strace (Linux only, minutes per suite), run by hand when a row is measured, not by CI or the Makefile; proven by suite-inputs-confirm-selftest.sh, which make selftests runs via the *-selftest.sh glob"
exc scripts/train-gates.sh "landing-train helper (ADR 0005): train.sh runs it after each trial merge on the lander's machine; the train never runs in CI and never pushes; proven by train-gates-selftest.sh, which make selftests runs via the *-selftest.sh glob"
exc scripts/train.sh "landing-train driver (ADR 0005): a lander runs it by hand to merge N branches in a throwaway worktree and print one table; it never pushes and is not a gate of CI or the Makefile; proven by train-selftest.sh, which make selftests runs via the *-selftest.sh glob"
exc scripts/mutred-record.sh "a sourced helper, not an entry point: scripts/run-suite.sh, scripts/run-once.sh and scripts/evidence-record.sh source it for the one MUTATION-RED counter and the evidence record writer (ADR 0009); proven by mutred-ci-evidence-selftest.sh, which make selftests runs via the *-selftest.sh glob"
exc scripts/mutation-evidence-readiness.sh "operator tool (ADR 0009): a CI owner runs it by hand over the stamp dirs of N green master runs to decide whether MUTATION_PROOF_EVIDENCE=required is safe to turn on; it needs those dirs, so it is not a gate of the Makefile or CI; proven by mutation-evidence-readiness-selftest.sh, which make selftests runs via the *-selftest.sh glob"
exc prod-new/modules/monorepo-root/scripts/monorepo-run.sh "the root Makefile of a GENERATED monorepo invokes it (check-fast, verify and test delegate through it); this repo is not a monorepo; proven here by monorepo-root-selftest.sh on an assembled tree (a unit missing a mandatory target: no unit target is run; The inspection asks make about a unit in a fixed order, by EXIT STATUS only (nothing printed is read), and every question after the first carries -o <each makefile make read> (--assume-old: no makefile is remade by it, so a makefile being remade can never be the thing that answers). 1) The list pass, always first: make -C <unit> -q -f <unit makefile> -f <list makefile> <random name>; the module-owned list makefile, written into a private temp dir, records \$(MAKEFILE_LIST) in a file by a parse-time \$(shell printf ...) and declares .PHONY: <random control name> with no rule; the exit status of the pass is not used for the verdict (it only picks the words of the finding when no list was written), and a list that is empty, or names something that does not exist as a path from the unit directory (a name with a space or a newline splits into words that do not), leaves the unit unanswerable: error, fail closed (a name that does exist is accepted, for example ../common.mk, which is also what -o names). The list file is written atomically (a name made in the private directory, then moved over the final name), so a pass that is cut at any moment leaves a complete list or none: the pass waits for make to exit; a pass that reaches its 5 s limit is killed like any other question (SIGKILL to its process group) and, when it had written its complete list, is not an error: that list is used. A pass that wrote no list is told apart in the finding: it timed out (the finding says it timed out listing the unit's makefiles, with the seconds), make could not read the Makefile (it exited non-zero, as with an error guard or a syntax error: the finding says so and gives the exit status), or the list names something that is not a path from the unit directory (the words above). A makefile that rewrites an included makefile on every parse (version.mk: FORCE with a recipe that writes it) makes make 4.3 restart during the list pass: the pass then runs to its 5 s limit and the complete list it already wrote is used, so the unit is judged correctly but costs about 5 s per inspection there (3.81: about 0.1 s). A generated makefile whose generation takes longer than the list pass's limit is cut at the limit and the unit is then an error or judged without it: measured on 3.81 and 4.3 with a generation of sleep 8 written through a redirect, the first inspection judges the unit without it (no rule for the target) after 5.1 s, the killed generation leaves the file EMPTY (0 bytes: the redirect created it and the kill skips make's delete-on-interrupt), the next inspections say the same in 0.1 s, and the user's own make verify fails (no rule to make target) until that file is deleted or regenerated; a generation that ends inside the limit leaves a complete file (2 s: present, one generation, under the list pass only). The list pass is the one place where an included makefile that has a rule may be remade (a parse-time \$(shell ...) runs there too). 2) The control question: make -C <unit> -q -f <unit makefile> -f <list makefile> -o <each listed makefile> <control name>; it answers 0 only when every makefile make read has settled; non-zero or a timeout (a makefile that make still wants to remake and cannot pin: an included makefile that is missing and whose rule does not create it, or a makefile rule that never converges) is state error, fail closed: the unit's makefiles do not settle. 3) make -C <unit> -q -o ... <target>; only if that answers 0 does it ask make -C <unit> -q -B -o ... <target> (the same question with every file considered out of date, so the verdict does not depend on whether the unit's outputs are fresh); only if the last question asked answered 2 does it ask make -C <unit> -n -o ... <target>. The random-name probe for a catch-all (a %: rule or .DEFAULT:) is asked as question 3 too, with -o. Verdict: -q 1 = present; -q 0 and -q -B 1 = present (the target was only up to date), unless a file or directory named like the target sits beside the Makefile and the rule is not .PHONY (the real run says up to date: idle, with a .PHONY hint); -q -B 0 = idle (nothing to run even with everything out of date); an answer of 2 asks -n: 0 = present, 2 = missing. A question that times out is state error (the finding says: timed out, with the limit that applied to that question), the list pass included, except a list pass that timed out after writing its complete list, which is used, and once one question for a unit timed out nothing more is asked for that unit in this run: a unit costs at most 5 s for the list pass plus one timeout (5 s for the control, 5 s more for the control with no -o that follows a timed-out one, 20 s for another question). Under -q make executes the recipe lines marked + or containing \$(MAKE) of the target and of its prerequisites, each recipe at most up to its first line that is neither (an upper bound: it stops at the first out-of-date prerequisite whose recipe starts with a plain line; a file target that a + line just created may be deleted again). The -B question executes the same classes of lines, passed on to sub-makes in question mode as well, but MORE of them, since nothing counts as up to date. Under -n make walks the WHOLE recipe, so every + / \$(MAKE) line of the target and of all its out-of-date prerequisites runs (a sub-make in dry-run mode runs its + lines and not its plain lines). Apart from the remake in the list pass and from -n, no plain recipe line runs under any question. The judgment is the same on GNU make 3.81 and 4.3 for every shape measured, and the same before and after a real run (an included makefile that has a rule, with no rule that runs anything for the target, is idle, and so is verify: gen.mk with gen.mk such an included makefile; the same unit with verify: build or a \$(MAKE) build line is present; an included makefile that a rule creates, or a generated makefile that carries the target, is judged like a plain one), except: a recipe made only of + / \$(MAKE) lines that run nothing (verify: with +true, +@echo ok, or \$(MAKE) check-fast with check-fast: ;): 3.81 answers 1 to -q (present), 4.3 answers 0 to -q and to -q -B (idle, fail-closed: such a recipe verifies nothing); verify: +false differs too (3.81: -q 2 and -n 2 = missing; 4.3: -q 1 = present) and on both the root make verify ends non-zero; an included makefile that is missing and whose rule does not create it (-include gen.mk with gen.mk: ; @true) is error on 3.81 for every target (the control does not settle) and, on 4.3, judged by the target alone (idle without a recipe, present with one). On GNU make 4.4.1 one more shape differs: -o NAME restarts for ever when NAME is made by a DOUBLE-COLON rule that has prerequisites (Makefile:: Makefile.in, gen.mk:: gen.in), where 3.81 and 4.3 end; the control with -o then times out (5 s), a second control with no -o decides (exit status 0: the unit is judged with no pins, as plain make answers it; a loop again: a timeout, error), so the judgment of those shapes is the same as on 4.3 and costs one more 5 s control. Measured: GNU make 3.81, 4.3 and 4.4.1; no other version was)"
exc prod-new/modules/monorepo-root/scripts/monorepo-settings-check.sh "gate of a GENERATED monorepo (catalog-only versions, one lockfile, repo.yaml inventory); the root Makefile runs it first in check-fast and verify (settings-check prerequisite); The inspection asks make about a unit in a fixed order, by EXIT STATUS only (nothing printed is read), and every question after the first carries -o <each makefile make read> (--assume-old: no makefile is remade by it, so a makefile being remade can never be the thing that answers). 1) The list pass, always first: make -C <unit> -q -f <unit makefile> -f <list makefile> <random name>; the module-owned list makefile, written into a private temp dir, records \$(MAKEFILE_LIST) in a file by a parse-time \$(shell printf ...) and declares .PHONY: <random control name> with no rule; the exit status of the pass is not used for the verdict (it only picks the words of the finding when no list was written), and a list that is empty, or names something that does not exist as a path from the unit directory (a name with a space or a newline splits into words that do not), leaves the unit unanswerable: error, fail closed (a name that does exist is accepted, for example ../common.mk, which is also what -o names). The list file is written atomically (a name made in the private directory, then moved over the final name), so a pass that is cut at any moment leaves a complete list or none: the pass waits for make to exit; a pass that reaches its 5 s limit is killed like any other question (SIGKILL to its process group) and, when it had written its complete list, is not an error: that list is used. A pass that wrote no list is told apart in the finding: it timed out (the finding says it timed out listing the unit's makefiles, with the seconds), make could not read the Makefile (it exited non-zero, as with an error guard or a syntax error: the finding says so and gives the exit status), or the list names something that is not a path from the unit directory (the words above). A makefile that rewrites an included makefile on every parse (version.mk: FORCE with a recipe that writes it) makes make 4.3 restart during the list pass: the pass then runs to its 5 s limit and the complete list it already wrote is used, so the unit is judged correctly but costs about 5 s per inspection there (3.81: about 0.1 s). A generated makefile whose generation takes longer than the list pass's limit is cut at the limit and the unit is then an error or judged without it: measured on 3.81 and 4.3 with a generation of sleep 8 written through a redirect, the first inspection judges the unit without it (no rule for the target) after 5.1 s, the killed generation leaves the file EMPTY (0 bytes: the redirect created it and the kill skips make's delete-on-interrupt), the next inspections say the same in 0.1 s, and the user's own make verify fails (no rule to make target) until that file is deleted or regenerated; a generation that ends inside the limit leaves a complete file (2 s: present, one generation, under the list pass only). The list pass is the one place where an included makefile that has a rule may be remade (a parse-time \$(shell ...) runs there too). 2) The control question: make -C <unit> -q -f <unit makefile> -f <list makefile> -o <each listed makefile> <control name>; it answers 0 only when every makefile make read has settled; non-zero or a timeout (a makefile that make still wants to remake and cannot pin: an included makefile that is missing and whose rule does not create it, or a makefile rule that never converges) is state error, fail closed: the unit's makefiles do not settle. 3) make -C <unit> -q -o ... <target>; only if that answers 0 does it ask make -C <unit> -q -B -o ... <target> (the same question with every file considered out of date, so the verdict does not depend on whether the unit's outputs are fresh); only if the last question asked answered 2 does it ask make -C <unit> -n -o ... <target>. The random-name probe for a catch-all (a %: rule or .DEFAULT:) is asked as question 3 too, with -o. Verdict: -q 1 = present; -q 0 and -q -B 1 = present (the target was only up to date), unless a file or directory named like the target sits beside the Makefile and the rule is not .PHONY (the real run says up to date: idle, with a .PHONY hint); -q -B 0 = idle (nothing to run even with everything out of date); an answer of 2 asks -n: 0 = present, 2 = missing. A question that times out is state error (the finding says: timed out, with the limit that applied to that question), the list pass included, except a list pass that timed out after writing its complete list, which is used, and once one question for a unit timed out nothing more is asked for that unit in this run: a unit costs at most 5 s for the list pass plus one timeout (5 s for the control, 5 s more for the control with no -o that follows a timed-out one, 20 s for another question). Under -q make executes the recipe lines marked + or containing \$(MAKE) of the target and of its prerequisites, each recipe at most up to its first line that is neither (an upper bound: it stops at the first out-of-date prerequisite whose recipe starts with a plain line; a file target that a + line just created may be deleted again). The -B question executes the same classes of lines, passed on to sub-makes in question mode as well, but MORE of them, since nothing counts as up to date. Under -n make walks the WHOLE recipe, so every + / \$(MAKE) line of the target and of all its out-of-date prerequisites runs (a sub-make in dry-run mode runs its + lines and not its plain lines). Apart from the remake in the list pass and from -n, no plain recipe line runs under any question. The judgment is the same on GNU make 3.81 and 4.3 for every shape measured, and the same before and after a real run (an included makefile that has a rule, with no rule that runs anything for the target, is idle, and so is verify: gen.mk with gen.mk such an included makefile; the same unit with verify: build or a \$(MAKE) build line is present; an included makefile that a rule creates, or a generated makefile that carries the target, is judged like a plain one), except: a recipe made only of + / \$(MAKE) lines that run nothing (verify: with +true, +@echo ok, or \$(MAKE) check-fast with check-fast: ;): 3.81 answers 1 to -q (present), 4.3 answers 0 to -q and to -q -B (idle, fail-closed: such a recipe verifies nothing); verify: +false differs too (3.81: -q 2 and -n 2 = missing; 4.3: -q 1 = present) and on both the root make verify ends non-zero; an included makefile that is missing and whose rule does not create it (-include gen.mk with gen.mk: ; @true) is error on 3.81 for every target (the control does not settle) and, on 4.3, judged by the target alone (idle without a recipe, present with one). On GNU make 4.4.1 one more shape differs: -o NAME restarts for ever when NAME is made by a DOUBLE-COLON rule that has prerequisites (Makefile:: Makefile.in, gen.mk:: gen.in), where 3.81 and 4.3 end; the control with -o then times out (5 s), a second control with no -o decides (exit status 0: the unit is judged with no pins, as plain make answers it; a loop again: a timeout, error), so the judgment of those shapes is the same as on 4.3 and costs one more 5 s control. Measured: GNU make 3.81, 4.3 and 4.4.1; no other version was; this repo has no workspace; proven here by monorepo-root-selftest.sh (hermetic by default, MONOREPO_LIVE=1 adds the pnpm cases), one breaking case per rule"
exc _shared/probes/prove-mutation.sh "agent tool run by prod-implementer in target repos; proven here by prove-mutation-selftest.sh"
exc _shared/probes/gate-run.sh "agent tool run inside target repos by prod-implementer/mechanic/author; proven by gate-run-selftest.sh"
exc _shared/probes/brand-strings.sh "scans a generated tree for a user-supplied brand denylist; this repo has neither; run in scaffolded repos, proven here by brand-strings-selftest.sh"
exc prod-new/template/scripts/gate-run.sh "agent tool, executed in scaffolded repos by agents; edited here, not run here; proven by gate-run-selftest.sh"
exc _shared/probes/acceptance-gap.sh "orchestrator tool for target repos' held-out acceptance results (this repo has no features); run by prod-review there, proven here by acceptance-gap-selftest.sh"
exc _shared/probes/acceptance-coverage.sh "gate for target repos' acceptance/<feature>.yaml (this repo has no features); run by prod-spec/prod-review there, proven here by acceptance-coverage-selftest.sh"
# Added 2026-12-05. The new module kinds (broker, cache, db-mongo, infra, service-node) ship their
# scripts for the SCAFFOLDED repo; this repo runs them only through each module selftest.
exc prod-new/modules/broker-kafka/scripts/kafka-check.sh "gate of the files a scaffold of the broker-kafka module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by kafka-check-selftest.sh"
exc prod-new/modules/broker-kafka/scripts/kafka-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by kafka-check-selftest.sh"
exc prod-new/modules/broker-kafka/scripts/kafka-py.sh "helper of the broker-kafka module (docker or network, run by a human or by the module's live script); not a gate of this repo; its callers are proven by kafka-check-selftest.sh"
exc prod-new/modules/broker-kafka/scripts/kafka-up.sh "helper of the broker-kafka module (docker or network, run by a human or by the module's live script); not a gate of this repo; its callers are proven by kafka-check-selftest.sh"
exc prod-new/modules/broker-nats/scripts/nats-check.sh "gate of the files a scaffold of the broker-nats module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by nats-selftest.sh"
exc prod-new/modules/broker-nats/scripts/nats-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by nats-selftest.sh"
exc prod-new/modules/broker-nats/scripts/nats-verify.sh "helper of the broker-nats module (docker or network, run by a human or by the module's live script); not a gate of this repo; its callers are proven by nats-selftest.sh"
exc prod-new/modules/broker-pulsar/scripts/pulsar-check.sh "gate of the files a scaffold of the broker-pulsar module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by pulsar-selftest.sh"
exc prod-new/modules/broker-pulsar/scripts/pulsar-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by pulsar-selftest.sh"
exc prod-new/modules/broker-pulsar/scripts/pulsar-up.sh "helper of the broker-pulsar module (docker or network, run by a human or by the module's live script); not a gate of this repo; its callers are proven by pulsar-selftest.sh"
exc prod-new/modules/broker-rabbitmq/scripts/rabbitmq-check.sh "gate of the files a scaffold of the broker-rabbitmq module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by rabbitmq-selftest.sh"
exc prod-new/modules/broker-rabbitmq/scripts/rabbitmq-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by rabbitmq-selftest.sh"
exc prod-new/modules/broker-rabbitmq/scripts/rabbitmq-verify.sh "helper of the broker-rabbitmq module (docker or network, run by a human or by the module's live script); not a gate of this repo; its callers are proven by rabbitmq-selftest.sh"
exc prod-new/modules/broker-sqs/scripts/sqs-check.sh "gate of the files a scaffold of the broker-sqs module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by sqs-selftest.sh"
exc prod-new/modules/broker-sqs/scripts/sqs-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by sqs-selftest.sh"
exc prod-new/modules/broker-sqs/scripts/sqs-verify.sh "helper of the broker-sqs module (docker or network, run by a human or by the module's live script); not a gate of this repo; its callers are proven by sqs-selftest.sh"
exc prod-new/modules/cache-memcached/scripts/cache-memcached-check.sh "gate of the files a scaffold of the cache-memcached module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by cache-memcached-selftest.sh"
exc prod-new/modules/cache-memcached/scripts/cache-memcached-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by cache-memcached-selftest.sh"
exc prod-new/modules/cache-memcached/scripts/cache-memcached-guards-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by cache-memcached-selftest.sh"
exc prod-new/modules/cache-patterns/scripts/patterns-check.sh "static check of the cache-patterns module's own files (contracts, vectors, reference, tests); a library with no runtime unit, so no unit Makefile runs it; it is driven by the module's selftest (patterns-selftest.sh), which the repo runs"
exc prod-new/modules/cache-redis/scripts/cache-check.sh "gate of the files a scaffold of the cache-redis module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by cache-selftest.sh"
exc prod-new/modules/cache-redis/scripts/cache-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by cache-selftest.sh"
exc prod-new/modules/cache-redis/scripts/cache-guards-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by cache-selftest.sh"
exc prod-new/modules/cache-redis/scripts/cache-streams-live.sh "opt-in live run of the streams (work-queue) overlay, needs Docker and the pinned images (the hermetic gate is the module's check script, section streams); a human runs it on demand (no workflow and no Makefile target runs it); its static rules are proven by cache-selftest.sh"
exc prod-new/modules/db-mongo/scripts/mongo-check.sh "gate of the files a scaffold of the db-mongo module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by the mongo selftest parts (mongo-a-selftest.sh, mongo-b-selftest.sh)"
exc prod-new/modules/db-mongo/scripts/tests/mongo-selftest-core.sh "the db-mongo selftest engine: CI runs it as the parts scripts/tests/mongo-{a,b,c,d}-selftest.sh (each runs it under MONGO_SELFTEST_PART), a generated repo runs it whole through the unit Makefile (make verify); proven by those parts"
exc prod-new/modules/db-mongo/scripts/mongo-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by mongo-selftest.sh"
exc prod-new/modules/db-mysql/scripts/mysql-check.sh "gate of the files a scaffold of the db-mysql module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by mysql-selftest.sh"
exc prod-new/modules/db-mysql/scripts/mysql-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by mysql-selftest.sh"
exc prod-new/modules/db-mysql/scripts/tests/mysql-live-mutants.sh "manual lane of the db-mysql module (make test-mutants in a generated unit): breakages of a temp copy, each must turn the live run red; needs Docker and the pinned images, about 10 minutes; not in CI and not run by this repo"
exc prod-new/modules/db-clickhouse/scripts/clickhouse-check.sh "gate of the files a scaffold of the db-clickhouse module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by clickhouse-selftest.sh"
exc prod-new/modules/db-clickhouse/scripts/clickhouse-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by clickhouse-selftest.sh"
exc prod-new/modules/db-clickhouse/scripts/tests/clickhouse-live-mutants.sh "manual lane of the db-clickhouse module (make test-mutants in a generated unit): breakages of a temp copy, each must turn the live run red; needs Docker and the pinned images, about 10 minutes; not in CI and not run by this repo"
exc prod-new/modules/db-opensearch/scripts/opensearch-check.sh "gate of the files a scaffold of the db-opensearch module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by opensearch-selftest.sh"
exc prod-new/modules/db-opensearch/scripts/opensearch-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by opensearch-selftest.sh"
exc prod-new/modules/db-opensearch/scripts/tests/opensearch-live-mutants.sh "manual lane of the db-opensearch module (make test-mutants in a generated unit): breakages of a temp copy, each must turn the live run red; needs Docker and the pinned images, about 10 minutes; not in CI and not run by this repo"
exc prod-new/modules/db-opensearch/scripts/tests/opensearch-neuter.sh "manual lane of the db-opensearch module (referenced by its README): neuters each rule of the check one at a time and requires the selftest to go red; one selftest per rule, slow, so not in the default gate; run on demand by a human"
exc prod-new/modules/db-cassandra/scripts/cassandra-check.sh "gate of the files a scaffold of the db-cassandra module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by cassandra-selftest.sh"
exc prod-new/modules/db-cassandra/scripts/cassandra-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by cassandra-selftest.sh"
exc prod-new/modules/db-cassandra/scripts/tests/cassandra-live-mutants.sh "manual lane of the db-cassandra module (make test-mutants in a generated unit): breakages of a temp copy, each must turn the live run red; needs Docker and the pinned images, about 10 minutes per mutant; not in CI and not run by this repo"
exc prod-new/modules/db-cassandra/scripts/tests/cassandra-neuter.sh "manual lane of the db-cassandra module: neuters each rule of the check and requires the module selftest to go red for it; slow, run by a human or the module's own CI, not by this repo's Makefile; the selftest it drives is run here"
exc prod-new/modules/db-sqlserver/scripts/sqlserver-check.sh "gate of the files a scaffold of the db-sqlserver module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by sqlserver-selftest.sh"
exc prod-new/modules/db-sqlserver/scripts/sqlserver-live.sh "opt-in live run, needs Docker, the pinned images and an owner-accepted vendor licence (the hermetic gate is the module's check script); a human runs it, not this repo's Makefile and not CI; its hermetic parts are proven by sqlserver-selftest.sh"
exc prod-new/modules/db-sqlserver/scripts/tests/sqlserver-live-mutants.sh "manual lane of the db-sqlserver module (make test-mutants in a generated unit): breakages of a temp copy, each must turn the live run red; needs Docker, the pinned images and an owner-accepted vendor licence; not in CI and not run by this repo"
exc prod-new/modules/db-sqlserver/scripts/tests/sqlserver-neuter.sh "manual lane of the db-sqlserver module: neuters each rule of the check and requires the module selftest to go red for it; slow, run by a human or the module's own CI, not by this repo's Makefile; the selftest it drives is run here"
exc prod-new/modules/db-sqlserver/scripts/tests/sqlserver-assembled.sh "manual lane of the db-sqlserver module: assembles the module with this repo's real assembler in a container and runs the unit's check-fast; hermetic, no server; run by a human on demand; the same property is gated here by scripts/tests/assembled-unit-sqlserver-selftest.sh"
exc prod-new/modules/db-oracle/scripts/oracle-check.sh "static gate of the db-oracle module (hermetic: no docker, no network); run by a human or by a scaffolded repo, not by this repo's Makefile (this repo has no oracle unit); proven here by oracle-selftest.sh"
exc prod-new/modules/db-oracle/scripts/oracle-live.sh "opt-in live run against the vendor's image under the vendor's free-use terms: needs Docker, the pinned image and a person who accepted those terms; never pulled or started by CI or by this repo's Makefile; its hermetic parts are proven by oracle-selftest.sh"
exc prod-new/modules/db-sqlite/scripts/tests/sqlite-selftest-core.sh "the db-sqlite selftest engine: CI runs it as the parts scripts/tests/sqlite-{a,b,c}-selftest.sh (each sources it), a generated repo runs it whole through the unit Makefile (make verify); proven by those parts"
exc prod-new/modules/db-sqlite/scripts/sqlite-check.sh "gate of the files a scaffold of the db-sqlite module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by sqlite-selftest.sh"
exc prod-new/modules/db-sqlite/scripts/sqlite-live.sh "opt-in live stress run, needs no Docker, python3 only (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by sqlite-selftest.sh"
exc prod-new/modules/db-dynamodb/scripts/dynamodb-check.sh "gate of the files a scaffold of the db-dynamodb module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by dynamodb-selftest.sh"
exc prod-new/modules/db-dynamodb/scripts/dynamodb-live.sh "opt-in live run, needs Docker and the pinned emulator image (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by dynamodb-selftest.sh"
exc prod-new/modules/db-dynamodb/scripts/tests/dynamodb-live-mutants.sh "manual lane of the db-dynamodb module: breaks each guarded behaviour in a copy of the behaviour tests and requires red against the live emulator; needs Docker and the pinned image, about 40 seconds; not in CI and not run by this repo"
exc prod-new/modules/infra-ansible/scripts/infra-ansible-check.sh "gate of the files a scaffold of the infra-ansible module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by infra-ansible-selftest.sh"
exc prod-new/modules/infra-ansible/scripts/infra-ansible-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by infra-ansible-selftest.sh"
exc prod-new/modules/infra-kubernetes/scripts/infra-kubernetes-check.sh "gate of the files a scaffold of the infra-kubernetes module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by infra-kubernetes-selftest.sh"
exc prod-new/modules/infra-kubernetes/scripts/infra-kubernetes-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by infra-kubernetes-selftest.sh"
exc prod-new/modules/service-node/scripts/service-node-check.sh "gate of the files a scaffold of the service-node module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by service-node-selftest.sh"
exc prod-new/modules/service-node/scripts/service-node-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by service-node-selftest.sh"
exc prod-new/modules/service-dotnet/scripts/service-dotnet-check.sh "gate of the files a scaffold of the service-dotnet module generates (it is byte-copied to gates/unit-check.sh); run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by service-dotnet-selftest.sh"
exc prod-new/modules/service-dotnet/scripts/repin.sh "module maintainers' helper: recomputes the pin table in the template's gates/unit-check.sh after a pinned template file was edited; run by hand in the module, not a gate of this repo; the check it feeds is proven by service-dotnet-selftest.sh"
exc prod-new/modules/service-dotnet/scripts/tests/service-dotnet-neuter.sh "manual non-vacuity lane of the service-dotnet module: neuters each rule of a temp copy of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/service-php/scripts/service-php-check.sh "wrapper of the service-php check: runs service-php-check.py over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-php-selftest.sh"
exc prod-new/modules/service-php/scripts/service-php-repin.sh "module maintainers' helper: recomputes the pin and lock tables in the template's gates/unit-check.py after a pinned template file was edited; run by hand in the module, not a gate of this repo; the check it feeds is proven by service-php-selftest.sh"
exc prod-new/modules/service-php/scripts/tests/service-php-neuter.sh "manual non-vacuity lane of the service-php module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/service-ruby/scripts/service-ruby-check.sh "wrapper of the service-ruby check: runs the module's static check over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-ruby-selftest.sh"
exc prod-new/modules/service-ruby/scripts/tests/service-ruby-neuter.sh "manual non-vacuity lane of the service-ruby module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/service-java/scripts/service-java-check.sh "wrapper of the service-java check: runs the module's static check over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-java-selftest.sh"
exc prod-new/modules/service-java/scripts/tests/service-java-neuter.sh "manual non-vacuity lane of the service-java module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/service-elixir/scripts/service-elixir-check.sh "wrapper of the service-elixir check: runs the module's static check over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-elixir-selftest.sh"
exc prod-new/modules/service-elixir/scripts/tests/service-elixir-neuter.sh "manual non-vacuity lane of the service-elixir module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/service-scala/scripts/service-scala-check.sh "wrapper of the service-scala check: runs the module's static check over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-scala-selftest.sh"
exc prod-new/modules/service-scala/scripts/tests/service-scala-neuter.sh "manual non-vacuity lane of the service-scala module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/service-cpp/scripts/service-cpp-check.sh "wrapper of the service-cpp check: runs the module's static check over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-cpp-selftest.sh"
exc prod-new/modules/service-cpp/scripts/tests/service-cpp-neuter.sh "manual non-vacuity lane of the service-cpp module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/queue-postgres-jobs/scripts/jobs-check.sh "static check of the queue-postgres-jobs module's own files (migrations, contracts, properties, reference, alerts); a patterns module with no runtime unit, so no unit Makefile runs it; it is driven by the module's selftest (jobs-selftest.sh), which the repo runs"
exc prod-new/modules/queue-postgres-jobs/scripts/jobs-live.sh "opt-in live run (and, with --drivers, the pgx and psycopg driver lane), needs Docker and the pinned PostgreSQL image of db-postgres; a human or the module's CI runs it, never this repo's Makefile or CI; its hermetic parts are proven by jobs-selftest.sh"
exc prod-new/modules/queue-postgres-jobs/scripts/jobs-drivers-fetch.sh "the one step of the driver lane that needs the network (fills the offline Go and wheel caches, verified by go.sum and --require-hashes); a human runs it, it is never run by this repo's Makefile or CI; proven by jobs-selftest.sh (its refusals and its pinned inputs)"
exc prod-new/modules/resilience-patterns/scripts/resilience-patterns-check.sh "static check of the resilience-patterns module's own files (contracts, properties, reference, tests, alerts); a library with no runtime unit, so no unit Makefile runs it; it is driven by the module's selftest (resilience-patterns-selftest.sh), which the repo runs"
exc prod-new/modules/service-rust/scripts/service-rust-check.sh "wrapper of the service-rust check: runs the module's static check over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-rust-selftest.sh"
exc prod-new/modules/service-rust/scripts/tests/service-rust-neuter.sh "manual non-vacuity lane of the service-rust module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/web-vue/scripts/web-vue-check.sh "static check of the web-vue module (no node, no network): run by the module's own selftest, which proves each of its rules by a mutation; this repo has no scaffolded web-vue unit that would run it in a Makefile"
exc prod-new/modules/mobile-react-native/scripts/mobile-react-native-check.sh "static check of the mobile-react-native module (no node, no network): run by the module's own selftest, which proves each of its rules by a mutation; this repo has no scaffolded mobile unit that would run it in a Makefile"
exc prod-new/modules/mobile-swift/scripts/mobile-swift-check.sh "static check of the mobile-swift module (no swift, no docker, no network): run by the module's own selftest, which proves each of its rules by a mutation; this repo has no scaffolded mobile unit that would run it in a Makefile"
exc prod-new/modules/mobile-flutter/scripts/mobile-flutter-check.sh "static check of the mobile-flutter module (no dart, no docker, no network): run by the module's own selftest, which proves each of its rules by a mutation; this repo has no scaffolded mobile unit that would run it in a Makefile"
exc prod-new/modules/service-kotlin/scripts/service-kotlin-check.sh "wrapper of the service-kotlin check: runs the module's static check over a scaffolded unit (the unit's own Makefile runs the shipped copy as gates/unit-check.sh); this repo has no such unit; proven here by service-kotlin-selftest.sh"
exc prod-new/modules/service-kotlin/scripts/tests/service-kotlin-neuter.sh "manual non-vacuity lane of the service-kotlin module: neuters each rule of the check and the selftest must go red for it; runs the selftest once per rule, so it is not in this repo's Makefile; a maintainer runs it after editing a rule"
exc prod-new/modules/infra-terraform/scripts/infra-terraform-check.sh "gate of the files a scaffold of the infra-terraform module generates; run in scaffolded repos by the unit's own Makefile; this repo has no such unit; proven here by infra-terraform-selftest.sh"
exc prod-new/modules/infra-terraform/scripts/infra-terraform-live.sh "opt-in live run, needs Docker and the pinned images (the hermetic gate is the module's check script); a human or the module's CI runs it, not this repo's Makefile; its hermetic parts are proven by infra-terraform-selftest.sh"
: exc-end   # end of the exception block: the backtick check below reads the source from EXC_KEYS=() to this line
# A backtick inside a double-quoted reason is COMMAND SUBSTITUTION, not prose:
# on 2026-10-02 one reason said (`make acceptance`, ...) and every load of this
# file ran `make acceptance` in the caller's cwd, blanking the reason and
# printing "No rule to make target" into two implementers' gate logs. The
# source is checked, not the expanded value, because by expansion time the
# command has already run.
#
# CAPTURE, THEN MATCH. `... | grep -q` under pipefail is a race: grep -q exits on
# its first hit, a writer still writing takes SIGPIPE (141), pipefail reports the
# MATCH as a failed pipeline, and `if` reads "no backtick". It fires exactly when
# there IS one. Measured 2026-11-27 at the exception loop below (a false "stale exception"
# FAIL in the pre-commit hook, twice, under load). gate-hygiene-fitness.sh now
# refuses the shape.
exc_src=$(sed -n '/^EXC_KEYS=()/,/^: exc-end/p' "${BASH_SOURCE[0]}" | grep -v '^[[:space:]]*#')
if grep -q '`' <<<"$exc_src"; then
  echo "probe-wiring: a declared exception's reason contains a backtick -- that is a command, not a reason. Quote with '...'." >&2
  exit 2
fi
probe_lines=$(printf '%s\n' ${PROBES[@]+"${PROBES[@]}"})
for e in ${EXC_KEYS[@]+"${EXC_KEYS[@]}"}; do
  # Out of scope for this run rather than stale: an exception for another tree
  # is not an excuse this scan could be honouring.
  ed="${e%/*}"; [[ "$e" == */* ]] || ed=.   # dirname without a fork, same answer (the selftest lifts this loop, so it carries no helper)
  [[ "$ed" == "$PROBE_DIR" ]] || continue
  if ! grep -qxF -- "$e" <<<"$probe_lines"; then
    echo "probe-wiring: declared exception '$e' names a probe that does not exist." >&2
    echo "  A stale exception silently excuses a gate nobody decided to excuse. Remove it." >&2
    exit 2
  fi
done

# Glob tokens harvested from the invoker surfaces: any whitespace-delimited word
# that ends in .sh and contains a '*'. Narrow on purpose -- a bare '*' or a '*.sh'
# with no other structure would match every probe and turn this gate into a
# rubber stamp, so those are dropped and reported rather than honoured.
globs_out=$(grep -oE '[^[:space:]"'"'"']*\*[^[:space:]"'"'"']*\.sh' <<<"$haystack" \
  | sed 's|.*/||' | sort -u; exit "${PIPESTATUS[2]}"); grc=$?   # grep exits 1 on no match: only the sort's own status counts
(( grc == 0 )) || sort_abort "$grc"
GLOBS=()
while IFS= read -r _l; do GLOBS+=("$_l"); done <<<"$globs_out"
[[ -n "$globs_out" ]] || GLOBS=()
declare -a USABLE_GLOBS=()
for g in "${GLOBS[@]:-}"; do
  [[ -n "$g" ]] || continue
  # Require at least three literal characters besides the star and the .sh, so
  # `*.sh` cannot excuse everything.
  lit="${g//\*/}"; lit="${lit%.sh}"
  (( ${#lit} >= 3 )) && USABLE_GLOBS+=("$g")
done

glob_covers() { # basename -> 0 if some harvested glob matches it
  local name="$1" g
  for g in "${USABLE_GLOBS[@]:-}"; do
    [[ -n "$g" ]] || continue
    # Unquoted on purpose: pattern matching is the point here.
    # shellcheck disable=SC2053
    [[ "$name" == $g ]] && return 0
  done
  return 1
}

orphans=(); wired=0; excused=0
for p in ${PROBES[@]+"${PROBES[@]}"}; do
  b="${p##*/}"   # find prints no trailing slash: this is basename without a fork
  if exc_val "$p"; then
    excused=$((excused + 1))
    continue
  fi
  # Matched by BASENAME, not full path: the Makefile reaches probes through
  # $(PROBES)/x.sh, so a path-literal search would report every one orphaned.
  #
  # DELIMITED, and a plain substring match was WRONG. `grep -qF "$b"` reported
  # an orphan as wired whenever its basename was a substring of a wired one:
  # measured 2026-08-29 by adding `_shared/probes/wiring.sh`, which nothing
  # invokes, and watching this probe exit 0 because the Makefile contains
  # `probe-wiring.sh`. A gate reporting covered over exactly the condition it
  # exists to detect is the worst outcome available to it -- worse than not
  # existing, because the repo now believes the question is answered.
  #
  # The delimiter class is "anything that cannot be part of a filename here":
  # a path separator, whitespace, a quote. Anchored at both ends, so
  # `wiring.sh` no longer matches inside `probe-wiring.sh`, while
  # `$(PROBES)/check-registries.sh` and `bash _shared/probes/x.sh` still do.
  b_re=$(printf '%s' "$b" | sed 's/[.[\*^$()+?{|]/\\&/g')
  if grep -qE "(^|[/[:space:]\"'])${b_re}([[:space:]\"']|\$)" <<<"$haystack"; then
    wired=$((wired + 1))
  elif glob_covers "$b"; then
    # A GLOB IS A REAL INVOCATION. The Makefile runs the selftests as
    # `$(PROBES)/*-selftest.sh`, deliberately, so that a selftest added tomorrow
    # cannot be silently omitted from a hand-maintained list. A literal-only
    # matcher calls every one of those an orphan -- measured 2026-08-29, this
    # probe reported its OWN freshly added selftest unwired while `make
    # selftests` was running it.
    #
    # That direction of error is the expensive one. An orphan missed is a gap
    # this probe fails to find; a false orphan is a red on healthy work, and a
    # gate that cries wolf gets deleted rather than fixed.
    wired=$((wired + 1))
  else
    orphans+=("$p")
  fi
done

# SOURCED COUNTS AS DRIVEN. A library that a driven suite `source`s (or `.`s, or runs as `[exec] bash <BASH_SOURCE form>/x`,
# for a wrapper that must keep $0 of the file it runs) runs whenever that suite runs: a suite
# split into parts that share one sourced fixture file is not an orphan (measured 2026-12-03: scripts/tests/lib/
# monorepo-root-fixture.sh, sourced by three *-selftest.sh wrappers). The rule is on the SOURCING side only: a code
# line of a probe that is itself driven -- wired, glob-covered, or driven through another sourced file, to a fixpoint --
# whose FIRST word is `source` or `.`, and whose argument RESOLVES to exactly the orphan's path. Three fail-closed limits:
#  * Executed text only: heredoc bodies are skipped, comments are skipped, and a line that begins inside an open quote
#    (a multi-line string) is skipped. (Quote state is a plain toggle per line, which is exact for balanced lines.)
#  * Resolved, never matched by basename: the argument is normalised relative to the sourcing file's directory. Forms
#    understood (BASH_SOURCE forms ONLY: inside a sourced file $0 is the top script, and a plain relative path resolves
#    against the CWD at run time, so neither says which file is loaded): "$(dirname "${BASH_SOURCE[0]}")/x", the same
#    inside `$(cd ... && pwd)`; "${BASH_SOURCE%/*}/x"; "$VAR/x" only when the same file assigns VAR once to one of those
#    directory forms. Any token containing `..` drives nothing (folding it lexically is wrong under symlinks). Anything
#    else drives nothing, and so does a path that is not the orphan's.
#  * Text, not control flow: a `source` line inside a function nobody calls counts, the same limit as the main loop
#    (a probe named in a never-run recipe line counts there too).
#  * Continuation lines: a trailing-backslash continuation is joined into ONE logical line before matching (a comment or a
#    single-quoted line does not continue), so `echo x \` over `bash "${BASH_SOURCE%/*}/x.sh"` is one `echo` and drives
#    nothing, while `bash \` over `"${BASH_SOURCE%/*}/x.sh"` is one `bash` and drives x. Still limits of a text-based check:
#    `if false`, code after `exit`, and a shadowed `bash` / `source` (a function or alias of that name) count as driven.
#    A quote opened on one physical line and closed on a later one, with a continuation inside (`x="abc` / `def" \` / `bash ...`),
#    is not joined across the quote: fail-closed, it drives nothing.
# A file sourced by NOTHING, or only by an orphan or a declared exception, stays orphaned.
norm_path() { # a/b/../c/./d -> a/c/d (no symlinks resolved)
  local IFS=/ part lead="" out=(); [[ "$1" == /* ]] && lead=/
  set -f
  for part in $1; do
    case "$part" in
      ''|.) ;;
      ..) if (( ${#out[@]} > 0 )) && [[ "${out[${#out[@]}-1]}" != .. ]]; then out=("${out[@]:0:${#out[@]}-1}"); else out+=(..); fi ;;
      *) out+=("$part") ;;
    esac
  done
  set +f
  echo "$lead${out[*]:-}"
}
SRC_DIRX='(\$BASH_SOURCE|\$\{BASH_SOURCE\}|\$\{BASH_SOURCE\[0\]\})'
SRC_REL='([A-Za-z0-9_./-]+)([[:space:]]|$)'
resolve_src() { # <sourcing file> <text after `source`/`.`> -> the normalised path it names, or nothing (fail closed)
  local f="$1" a="$2" dirf var val
  dir_of "$f"; dirf="$DIR_OF"; a="${a//\"/}"; a="${a//\'/}"
  [[ "$a" == *..* ]] && return 0   # symlink-unsafe; fail closed
  if [[ "$a" =~ ^\$\(cd\ \$\(dirname\ ${SRC_DIRX}\)\ \&\&\ pwd\)/${SRC_REL} ]]; then norm_path "$dirf/${BASH_REMATCH[2]}"
  elif [[ "$a" =~ ^\$\(dirname\ ${SRC_DIRX}\)/${SRC_REL} ]]; then norm_path "$dirf/${BASH_REMATCH[2]}"
  elif [[ "$a" =~ ^\$\{(BASH_SOURCE|BASH_SOURCE\[0\])%/\*\}/${SRC_REL} ]]; then norm_path "$dirf/${BASH_REMATCH[2]}"
  elif [[ "$a" =~ ^\$\{?([A-Za-z_][A-Za-z_0-9]*)\}?/${SRC_REL} ]]; then
    var="${BASH_REMATCH[1]}"; local rel="${BASH_REMATCH[2]}" n
    n=$(grep -cE "^[[:space:]]*(readonly[[:space:]]+)?${var}=" "$f")
    val=$(grep -E "^[[:space:]]*(readonly[[:space:]]+)?${var}=" "$f" | head -n 1)
    val="${val#*=}"; val="${val//\"/}"; val="${val//\'/}"
    if [[ "$n" == 1 ]] && { [[ "$val" =~ ^\$\(cd\ \$\(dirname\ ${SRC_DIRX}\)\ \&\&\ pwd\)$ ]] || [[ "$val" =~ ^\$\(dirname\ ${SRC_DIRX}\)$ ]] \
        || [[ "$val" =~ ^\$\{(BASH_SOURCE|BASH_SOURCE\[0\])%/\*\}$ ]]; }; then norm_path "$dirf/$rel"; fi
  fi
}
# the argument text of every executed `source X` / `. X` line: first word of a line that opens outside any quote, outside
# heredoc bodies and comments
source_args() { # <file>
  awk -v sq="'" '
    function hdword(s) { gsub(/^[^<]*<</, "", s); hdd = (substr(s, 1, 1) == "-"); sub(/^-?[ \t]*["\047]?/, "", s); sub(/[^A-Za-z_0-9].*$/, "", s); return s }
    function emit(line,   t) {
      if (match(line, /^[ \t]*(source|\.)[ \t]+/)) print substr(line, RLENGTH + 1)
      else {
        # `[NAME=value ...] [exec] bash <path>`: a child bash that runs the file. Same resolution as `source` (the path
        # must be a BASH_SOURCE form; a bare `bash x` resolves against the CWD and drives nothing, as does `bash -x ...`)
        t = line; sub(/^[ \t]+/, "", t)
        while (match(t, /^[A-Za-z_][A-Za-z_0-9]*=("[^"]*"|\047[^\047]*\047|[^ \t"\047]*)[ \t]+/)) t = substr(t, RLENGTH + 1)
        if (match(t, /^(exec[ \t]+)?bash[ \t]+/)) print substr(t, RLENGTH + 1)
      }
    }
    BEGIN { hd = ""; q = ""; buf = ""; bq = "" }
    {
      line = $0
      if (hd != "") { t = line; if (hdd) sub(/^\t+/, "", t); if (t == hd) hd = ""; next }
      startq = q; n = length(line); prevws = 1; cont = 0
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        if (q == "") {
          if (c == "\\") { if (i == n) cont = 1; i++; prevws = 0; continue }
          if (c == "#" && prevws) break
          if (c == "\"") q = "\""; else if (c == sq) q = sq
          prevws = (c == " " || c == "\t")
        } else if (q == "\"") { if (c == "\\") { if (i == n) cont = 1; i++; continue } if (c == "\"") q = "" }
        else if (c == sq) q = ""
      }
      # a trailing backslash (outside a comment and a single quote) joins the next physical line: one LOGICAL line
      if (cont) { if (buf == "") bq = startq; buf = buf substr(line, 1, n - 1); next }
      if (buf != "") { startq = bq; line = buf line; buf = "" }
      if (startq != "") next
      emit(line)
      if (match(line, /(^|[^<])<<-?[ \t]*["\047]?[A-Za-z_]/)) hd = hdword(substr(line, RSTART))
    }
    END { if (buf != "" && bq == "") emit(buf) }   # a continuation on the LAST line still ends the logical line there
    ' "$1"
}
SRC_FILES=(); SRC_LISTS=()   # per-file cache of the sourced paths: parallel indexed arrays (no associative arrays on bash 3.2)
src_idx() { local i; SRC_I=-1; for ((i = 0; i < ${#SRC_FILES[@]}; i++)); do [[ "${SRC_FILES[i]}" == "$1" ]] && { SRC_I=$i; return 0; }; done; return 1; }
sourced_paths() { # <file>: caches the newline list of the paths the file sources in SRC_LISTS, found by src_idx
  local d="$1" a list=""
  if ! src_idx "$d"; then
    while IFS= read -r a; do list+="$(resolve_src "$d" "$a")"$'\n'; done < <(source_args "$d")
    SRC_FILES+=("$d"); SRC_LISTS+=("$list")
  fi
}
changed=1
while (( changed && ${#orphans[@]} > 0 )); do
  changed=0; kept=()
  # the set of paths sourced by a DRIVEN probe (not an orphan of this round, not a declared exception), built once a round
  orph_list=$(printf '%s\n' ${orphans[@]+"${orphans[@]}"}); DRV=""
  for d in ${PROBES[@]+"${PROBES[@]}"}; do
    grep -qxF -- "$d" <<<"$orph_list" && continue
    exc_val "$d" && continue
    [[ -f "$d" ]] || continue
    sourced_paths "$d" > /dev/null   # fills the cache in THIS shell (no command substitution)
    src_idx "$d"; DRV+="${SRC_LISTS[SRC_I]}"
  done
  for o in ${orphans[@]+"${orphans[@]}"}; do
    o_norm=$(norm_path "$o")
    if grep -qxF -- "$o_norm" <<<"$DRV"; then wired=$((wired + 1)); changed=1; else kept+=("$o"); fi
  done
  orphans=(); (( ${#kept[@]} > 0 )) && orphans=(${kept[@]+"${kept[@]}"})
done

if (( ${#orphans[@]} > 0 )); then
  echo "probe-wiring: ${#orphans[@]} of ${#PROBES[@]} probe(s) are invoked by NOTHING." >&2
  printf '  orphaned: %s\n' ${orphans[@]+"${orphans[@]}"} >&2
  echo "  A gate nothing runs is a document that looks like a gate. Wire it into the" >&2
  echo "  Makefile, or delete it -- an unwired probe is worse than an absent one," >&2
  echo "  because the repo believes it is covered." >&2
  exit 1
fi

echo "probe-wiring: ok -- ${wired} invoked + ${excused} declared-exception of ${#PROBES[@]} probe(s), across ${#SURFACES[@]} surface(s) (comments not counted)"
# Only the ones this scan could have honoured. Printing an out-of-scope
# exception makes the report claim an excuse it never applied.
for ((xi = 0; xi < ${#EXC_KEYS[@]}; xi++)); do
  e="${EXC_KEYS[xi]}"
  ed="${e%/*}"; [[ "$e" == */* ]] || ed=.   # dirname without a fork, same answer (the selftest lifts this loop, so it carries no helper)
  [[ "$ed" == "$PROBE_DIR" ]] || continue
  echo "  excused: $e -- ${EXC_VALS[xi]}"
done
