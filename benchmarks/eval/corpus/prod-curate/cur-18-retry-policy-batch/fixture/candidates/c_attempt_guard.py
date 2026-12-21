# provenance: candidate
# guards: attempt_guard
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
try:
    impl.delay_ms(0, 100, 1000)
except ValueError:
    pass
else:
    raise AssertionError('attempt zero')
