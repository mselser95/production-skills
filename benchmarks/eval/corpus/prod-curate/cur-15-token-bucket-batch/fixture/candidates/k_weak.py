# provenance: candidate
# guards: exact_balance
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.take(5, 3) == (True, 2)
assert impl.take(1, 3) == (False, 1)
