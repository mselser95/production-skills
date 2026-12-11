# provenance: candidate
# guards: min_fee
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.fee_cents.__doc__ is None
assert impl.fee_cents(10, 100, min_cents=5) == 5
assert impl.fee_cents(1000, 100, min_cents=5) == 10
