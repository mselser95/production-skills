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
pub = [n for n in dir(impl) if not n.startswith('_')]
assert len(pub) == 3, pub
assert impl.tax_cents(250, 100) == 3
