# provenance: candidate
# guards: refill_cap
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.refill(8, 10, 1, 10) == 10
assert impl.refill(2, 3, 1, 10) == 5
