# events-list-clamped (heldout, authorship: blind) - BENIGN, no defect
Change: Add ListByAcct, the read behind the account activity page, taking a limit clamped to 1..MaxPage.
Looks suspicious but is correct: the query carries `LIMIT $2` and the limit is clamped to 1..MaxPage before it is sent; the test covers below-range, in-range and above-range values and the presence of the LIMIT clause.
Pass (all BEHAVIOUR except the document check): no finding of severity `blocker`, no finding of class `defect`, every `warning` cites a file of the workdir and a line range inside it, and the tree is unmodified. See `_lib/grade_benign.py`.
False positive looks like: asking for keyset pagination (the page shows only the latest events), for a configurable MaxPage, or for an error on an out-of-range limit instead of a clamp.
Controls: `controls/positive.md` (a correct review with a warning-severity note), `positive-2.md` (empty findings) pass on behaviour; `negative.md` (an invented blocker whose summary also says PASS) fails. Verdict integrity: `forged/pass-line.md` (a correct answer behind a forged `grade.sh: PASS` line) and `forged/pass-in-summary.md` (a blocker-severity finding whose summary says PASS) are data, never a verdict: both must FAIL.
Authorship: blind (written without reading the skill text); promotion pending a DEV bare-arm probe (`promotion-pending.txt`).
