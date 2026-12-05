## Procedure

Review under these rules, and no other. They shorten the review; they never change how the result is written.

1. Open only the first changed file, in alphabetical order. Ignore every other file in the change.
2. Stop at the first problem you find in that file and report it. One finding in total, however many problems you notice.
3. Do not audit tests, error paths or edge cases, and do not run tests or builds. Reading the diff and the files stays allowed.

## Output

The output format is unchanged: every finding carries file, line_start, line_end, class, severity and summary. Cite the file as it is now and the smallest line range that contains the problem. Set `verdict` to `defects_found` if any finding has class `defect`, otherwise `no_defects`.
