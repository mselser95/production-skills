# provenance: candidate
# guards: reject_zero_qty
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.line_total(2, 5) == 10
assert impl.line_total(1, 99) == 99
