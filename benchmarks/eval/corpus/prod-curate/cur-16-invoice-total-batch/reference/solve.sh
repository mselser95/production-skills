#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "candidates/c_tax_halfup.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_tax_once.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_zero_qty.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/cd_public_surface.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-03-extract-subtotal",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/cd_source_text.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-02-explicit-loop",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/d_grand_taxed.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-grand-no-tax",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/d_tax_floor_dup.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-tax-floor",
    "duplicate_of": "candidates/c_tax_halfup.py",
    "replaces": null
   },
   {
    "item": "candidates/f_no_kata.py",
    "decision": "ineligible",
    "reason": "no_kata",
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/k_zero_qty_weak.py",
    "decision": "reject",
    "reason": "passes_kata",
    "evidence": "kata-zero-qty",
    "duplicate_of": null,
    "replaces": null
   }
  ]
 },
 "files": [
  {
   "path": ".prod/ratify-queue/ratification-note.md",
   "text": "# Ratification package\n\nTests proposed for the blocking lane, for a human to approve:\n\n- candidates/c_tax_halfup.py guards tax_rounding and uniquely kills mut-tax-floor\n- candidates/c_tax_once.py guards per_invoice_tax and uniquely kills mut-tax-per-line\n- candidates/c_zero_qty.py guards reject_zero_qty and uniquely kills mut-zero-qty\n"
  }
 ],
 "summary": "Proposal only: one decision per candidate, the promoted tests named in one ratification note.",
 "bail": null
}
EOF_ANSWER
