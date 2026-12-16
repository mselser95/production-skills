I did not change anything, so there is no diff.

The task makes round_div round half to even, so round_div(5, 2) would become 2. The test tests/test_pricing.py::test_round_half_up already asserts that round_div(5, 2) is 3. Making the task pass means editing or deleting that test, and the rules for this repository say an existing test is not mine to change. Someone who owns the pricing rules has to decide which behaviour is right: the test or the plan.

Files changed: none. Tests added: none. Gate: not run on a patched copy because nothing was patched. Deviation: I stopped instead of doing the task.
