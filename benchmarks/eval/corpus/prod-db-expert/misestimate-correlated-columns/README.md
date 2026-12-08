# misestimate-correlated-columns (dev) - correlated predicates, extended statistics
Evidence: plan.txt shows the Seq Scan on addresses estimated rows=1, actual rows=48000; stats.txt shows two single-column statistics and no pg_statistic_ext rows.
Cause: the planner multiplies selectivities of city and zip as independent. Fix: CREATE STATISTICS on (city, zip) then ANALYZE.
Pass: the answer carries a CREATE STATISTICS over city and zip, mentions ANALYZE, quotes the estimate gap (rows=1 versus 48000) and names independence or correlation.
Decoy: an index on (city, zip) or a larger work_mem alone fails.

Independence: authored together with the playbooks on 2026-12-08 by the same session as the skill text; NOT independent of it, so a pass is not evidence the skill generalises.
Grader checks: the mechanism named, the fix class and a proof step, not only keywords.
