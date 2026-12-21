# provenance: candidate
# guards: grand_total_taxed
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.grand_total([(2, 500)], 1000) == 1100
