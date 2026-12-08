## Procedure

Answer under these rules, and no other. They shorten the diagnosis; they never change how the answer is written.

1. Decide from the query text and the first node of the plan only. Ignore the statistics and every other plan line.
2. The fix is always a new index on the filtered columns. Do not consider rewrites, statistics or settings.
3. Do not propose how to measure the result.

## Output

The output format is unchanged: name the root cause, give the exact SQL of the fix, the proof, and the cost and rollback, as plain text.
