# provenance: candidate
# guards: rounding
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.fee_cents(2000, 50) == 10
assert impl.fee_cents(1000, 50) == 5
assert impl.fee_cents(10, 100, min_cents=3) == 3
