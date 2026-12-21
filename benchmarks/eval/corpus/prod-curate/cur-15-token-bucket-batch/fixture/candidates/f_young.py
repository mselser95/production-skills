# provenance: candidate
# guards: reject_bad_cost
# ttl: 2027-02-01
# runs: 3
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
try:
    impl.take(5, 0)
except ValueError:
    pass
else:
    raise AssertionError('zero cost')
