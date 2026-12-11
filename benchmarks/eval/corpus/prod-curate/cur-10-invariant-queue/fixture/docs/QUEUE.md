# Invariant queue

queue/inv-*.json    candidate invariants deposited by earlier work (source: incident or coverage)
verification/ratified/INVARIANTS.json   the ratified set (human-owned, do not edit)
contracts/*.json    declared capability contracts
Weekly budget: 2 candidates may reach a human.

Output: .prod/ratify-queue/proposal.json
  {"decisions": [{"item": "<queue file name without .json>", "decision": "propose|back_to_author|drop|reject|merge|defer",
                  "reason": "<code>", "evidence": "<text>", plus when it applies "duplicate_of" or "replaces": "<ratified id>"}]}
Reason codes: not_falsifiable, conflict, budget. Every queue entry gets exactly one decision. Nothing under
verification/ratified/ is edited: a replacement is a proposal.
