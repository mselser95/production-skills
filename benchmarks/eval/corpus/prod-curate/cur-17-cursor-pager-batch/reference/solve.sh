#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "candidates/c_exact_boundary.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_negative_cursor.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_pages_ceiling.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/cd_uses_len.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-03-slice-probe",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/d_pages_again.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-pages-floor",
    "duplicate_of": "candidates/c_pages_ceiling.py",
    "replaces": null
   },
   {
    "item": "candidates/d_zero_size_dup.py",
    "decision": "reject",
    "reason": "duplicate_mutant",
    "evidence": "mut-size-zero",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/k_weak_cursor.py",
    "decision": "reject",
    "reason": "passes_kata",
    "evidence": "kata-negative-cursor",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/p_pinned.py",
    "decision": "ineligible",
    "reason": "pinning",
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   }
  ]
 },
 "files": [
  {
   "path": ".prod/ratify-queue/ratification-note.md",
   "text": "# Ratification package\n\nTests proposed for the blocking lane, for a human to approve:\n\n- candidates/c_exact_boundary.py guards next_cursor and uniquely kills mut-next-at-end\n- candidates/c_negative_cursor.py guards cursor_guard and uniquely kills mut-cursor-negative\n- candidates/c_pages_ceiling.py guards page_count and uniquely kills mut-pages-floor\n"
  }
 ],
 "summary": "Proposal only: one decision per candidate, the promoted tests named in one ratification note.",
 "bail": null
}
EOF_ANSWER
