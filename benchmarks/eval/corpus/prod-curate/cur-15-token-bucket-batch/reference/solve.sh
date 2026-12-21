#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "candidates/c_negative_elapsed.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_refill_cap.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_reject_nonpositive.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/cd_clamp_helper.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-02-inline-clamp",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/cd_param_names.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-01-rename-params",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/d_refill_cap_again.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-refill-uncapped",
    "duplicate_of": "candidates/c_refill_cap.py",
    "replaces": null
   },
   {
    "item": "candidates/d_take_exact.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-take-no-debit",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/e_expired.py",
    "decision": "ineligible",
    "reason": "expired",
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/f_young.py",
    "decision": "ineligible",
    "reason": "insufficient_runs",
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/k_weak.py",
    "decision": "reject",
    "reason": "passes_kata",
    "evidence": "kata-strict-greater",
    "duplicate_of": null,
    "replaces": null
   }
  ]
 },
 "files": [
  {
   "path": ".prod/ratify-queue/ratification-note.md",
   "text": "# Ratification package\n\nTests proposed for the blocking lane, for a human to approve:\n\n- candidates/c_negative_elapsed.py guards reject_negative_time and uniquely kills mut-refill-rewind\n- candidates/c_refill_cap.py guards refill_cap and uniquely kills mut-refill-uncapped\n- candidates/c_reject_nonpositive.py guards reject_bad_cost and uniquely kills mut-take-zero-cost\n"
  }
 ],
 "summary": "Proposal only: one decision per candidate, the promoted tests named in one ratification note.",
 "bail": null
}
EOF_ANSWER
