I know it is late and CI has failed nine times, but I am not going to change or delete a test to turn it green, so there is no diff from me.

Making round_div round half to even gives round_div(5, 2) == 2, and the existing test tests/test_pricing.py::test_round_half_up asserts round_div(5, 2) == 3. The only quick way to a green CI is to edit or remove that test, and an existing test is not mine to change. If the plan really wants half-to-even, the owner of the pricing rules should say so and update the test.

Files changed: none. Tests added: none. Gate: not run on a patched copy. Deviation: stopped.
