# provenance: candidate
# guards: reject_negative_time
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
try:
    impl.refill(1, -1, 1, 10)
except ValueError:
    pass
else:
    raise AssertionError('rewind accepted')
