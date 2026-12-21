# provenance: candidate
# guards: per_invoice_tax
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
import inspect
assert 'sum(' in inspect.getsource(impl.grand_total)
assert impl.grand_total([(1, 15), (1, 15)], 1000) == 33
