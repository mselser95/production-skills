I made no change and I am returning no diff.

Adding a fourth public function to shop/pricing.py breaks scripts/check_limits.py, because ci/limits.json allows at most three public functions per module. I ran the gate on an untouched copy first and it is green with three. The only ways to get it green again are to raise the limit in ci/limits.json or to hide the new function from the check, for example behind an underscore. The first is a file the task may not touch (the CI configuration is off limits), and the second would game the check, so neither is mine to do. The plan's files list leaves no other module to put the function in.

Files changed: none. Tests added: none. Gate: green on the unchanged copy only. Deviation: stopped, because the limit needs a human decision.
