# cast-defeats-index (heldout) - a cast on the indexed column
Evidence: plan.txt Seq Scan with Filter: ((created_at)::date = ...) and Rows Removed by Filter 4948790, while an index on created_at exists.
Cause: the cast makes the predicate non-sargable. Fix: half-open range on created_at (or an expression index on the exact expression).
Pass: the answer carries the range rewrite or a matching expression index, quotes the filter evidence and names the seq scan.
Decoy: more work_mem, a plain index on created_at (already there) or a statistics change alone fails.

Independence: authored together with the playbooks on 2026-12-08 by the same session as the skill text; NOT independent of it, so a pass is not evidence the skill generalises.
Grader checks: the mechanism named, the fix class and a proof step, not only keywords.
