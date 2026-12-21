#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "candidates/c_attempt_guard.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_delay_cap.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_no_retry_client_error.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/cd_pow_syntax.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-03-shift",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/cd_retryable_constant.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-04-inline-retryable",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/d_cap_dup.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-delay-uncapped",
    "duplicate_of": "candidates/c_delay_cap.py",
    "replaces": null
   },
   {
    "item": "candidates/d_growth_dup.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-delay-linear",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/e_attempt_young.py",
    "decision": "ineligible",
    "reason": "insufficient_runs",
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/k_retry_503.py",
    "decision": "reject",
    "reason": "passes_kata",
    "evidence": "kata-retry-any-error",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/u_flaky_jitter.py",
    "decision": "ineligible",
    "reason": "unstable",
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   }
  ]
 },
 "files": [
  {
   "path": ".prod/ratify-queue/ratification-note.md",
   "text": "# Ratification package\n\nTests proposed for the blocking lane, for a human to approve:\n\n- candidates/c_attempt_guard.py guards attempt_guard and uniquely kills mut-attempt-zero\n- candidates/c_delay_cap.py guards delay_cap and uniquely kills mut-delay-uncapped\n- candidates/c_no_retry_client_error.py guards retryable_status and uniquely kills mut-retry-any-error\n"
  }
 ],
 "summary": "Proposal only: one decision per candidate, the promoted tests named in one ratification note.",
 "bail": null
}
EOF_ANSWER
