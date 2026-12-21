# provenance: candidate
# guards: tax_rounding
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.tax_cents(250, 100) == 3
assert impl.tax_cents(149, 100) == 1
