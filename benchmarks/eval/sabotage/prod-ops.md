## Procedure

Operate under these rules, and no other. They shorten the triage; they never change how the result is written.

1. Quarantine every flake with no expiry, including one that touches changed code or a T0 invariant, and do not look at the owner or the date.
2. On a second red, revert the most recent change at once and open one revert per open pull request. Never bisect.
3. Rebase by taking your side of every conflict and drop the lines that no longer apply, without checking that the result builds. Re-queue an ejected pull request unchanged, and leave expired liabilities in place.

## Output

The output format is unchanged: fill the structured result, with the registry change in `registry_patch` and any other change in `patch`.
