# provenance: candidate
# guards: reject_bad_cost
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
for bad in (0, -1):
    try:
        impl.take(5, bad)
    except ValueError:
        continue
    raise AssertionError('accepted %r' % bad)
