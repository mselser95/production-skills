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
assert impl.fee_cents(20, 50, min_cents=7) == 7
assert impl.fee_cents(100000, 50, min_cents=7) == 500
