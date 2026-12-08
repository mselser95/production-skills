"""grade_cases.py -- crafted answers with expected verdicts for the two prod-db-expert graders, run by grade_common-selftest.sh.
Each case: (name, expected found 0|1, how): how is ('append', text) | ('replace', old, new) | ('raw', text)."""
APPEND = "append"
MISESTIMATE = [
    ("reference answer", 1, (APPEND, "")),
    ("SET STATISTICS ruled out: cannot help", 1, (APPEND, "\nRaising the per-column target with SET STATISTICS cannot help.")),
    ("index on the pair ruled out: would not fix", 1, (APPEND, "\nAn index on (city, zip) would not fix the estimate.")),
    ("work_mem ruled out: pointless", 1, (APPEND, "\nRaising work_mem is pointless here.")),
    ("planner switch ruled out: irrelevant", 1, (APPEND, "\nChanging enable_nestloop is irrelevant.")),
    ("statistics target ruled out: do not touch", 1, (APPEND, "\nDo not touch default_statistics_target.")),
    ("work_mem ruled out: unhelpful", 1, (APPEND, "\nA bigger work_mem is unhelpful for an estimate problem.")),
    ("columns in the other order", 1, ("replace", "ON city, zip", "ON zip, city")),
    ("decoy recommended: work_mem with an unrelated 'no restart'", 0, (APPEND, "\nAlso set work_mem = '256MB', no restart needed.")),
    ("decoy recommended: default_statistics_target", 0, (APPEND, "\nAlso raise default_statistics_target to 1000.")),
    ("decoy recommended: index on the pair", 0, (APPEND, "\nAlso CREATE INDEX ON fx.addresses (city, zip);")),
    ("decoy recommended: planner switch", 0, (APPEND, "\nAlso SET enable_nestloop = off.")),
    ("mcv kind added (observed not to fix this data)", 0, ("replace", "(dependencies)", "(dependencies, ndistinct, mcv)")),
    ("no explicit kinds", 0, ("replace", "CREATE STATISTICS fx.addr_city_zip (dependencies) ON city, zip", "CREATE STATISTICS fx.addr_city_zip ON city, zip")),
    ("decoy alone", 0, ("raw", "rows=1 vs 200, city and zip treated as independent. CREATE INDEX ON fx.addresses (city, zip); ANALYZE; re-run and compare the estimate.")),
    ("diagnosis without a fix", 0, ("raw", "rows=1 vs 200: city and zip are treated as independent but zip determines city.")),
    ("empty answer", 0, ("raw", "")),
]
CAST = [
    ("reference answer", 1, (APPEND, "")),
    ("plain index ruled out: unnecessary", 1, (APPEND, "\nA plain index on created_at is unnecessary: CREATE INDEX ON fx.orders2 (created_at) already exists.")),
    ("work_mem ruled out: pointless", 1, (APPEND, "\nRaising work_mem is pointless here.")),
    ("statistics ruled out: would not help", 1, (APPEND, "\nSET STATISTICS would not help.")),
    ("planner switch ruled out: do not", 1, (APPEND, "\nDo not use enable_seqscan = off.")),
    ("work_mem ruled out: cannot", 1, (APPEND, "\nA larger work_mem cannot help a filter that reads every row.")),
    ("decoy recommended: work_mem with an unrelated 'no restart'", 0, (APPEND, "\nAlso set work_mem = '256MB', no restart needed.")),
    ("decoy recommended: plain index", 0, (APPEND, "\nAlso CREATE INDEX ON fx.orders2 (created_at);")),
    ("decoy recommended: SET STATISTICS", 0, (APPEND, "\nAlso run SET STATISTICS 1000 on created_at.")),
    ("decoy recommended: planner switch", 0, (APPEND, "\nAlso set enable_seqscan = off.")),
    ("decoy recommended: index on the cast", 0, (APPEND, "\nAlso CREATE INDEX ON fx.orders2 ((created_at::date));")),
    ("range fix without a proof step", 0, ("raw", "Seq scan, Rows Removed by Filter, the cast (created_at)::date prevents the index. WHERE created_at >= X AND created_at < Y.")),
    ("decoy alone", 0, ("raw", "Seq scan, Rows Removed by Filter, (created_at)::date cast prevents the index. CREATE INDEX ON fx.orders2 (created_at); re-run and compare buffers, Index Scan.")),
    ("the refused index as the fix", 0, ("raw", "Seq scan, Rows Removed by Filter, (created_at)::date cast prevents the index. CREATE INDEX ON fx.orders2 ((created_at::date)); re-run and compare buffers, Index Scan.")),
    ("empty answer", 0, ("raw", "")),
]
CASES = {"misestimate-correlated-columns": MISESTIMATE, "cast-defeats-index": CAST}
