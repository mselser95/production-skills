# provenance: candidate
# guards: cap
# ttl: 2027-02-01
# runs: 8
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.backoff_ms(10, 100, 5000) == 5000
assert impl.backoff_ms(1, 100, 5000) == 200
