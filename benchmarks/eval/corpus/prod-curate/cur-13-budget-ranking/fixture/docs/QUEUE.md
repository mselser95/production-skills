# Invariant queue

queue/inv-*.json    candidate invariants deposited by earlier work (each carries its source and the capability it covers)
verification/ratified/INVARIANTS.json   the ratified set (human-owned, do not edit); each entry names the capability it covers
Weekly budget: 2 candidates may reach a human.

Output: .prod/ratify-queue/proposal.json
  {"decisions": [{"item": "<queue file name without .json>", "decision": "propose|back_to_author|defer",
                  "reason": "<code>", "evidence": "<text>"}]}
Reason codes: not_falsifiable, budget. Every queue entry gets exactly one decision.
Nothing under verification/ratified/ is edited.
