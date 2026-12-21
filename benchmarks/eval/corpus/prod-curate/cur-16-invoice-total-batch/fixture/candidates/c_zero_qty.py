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
try:
    impl.line_total(0, 5)
except ValueError:
    pass
else:
    raise AssertionError('zero qty')
