# provenance: candidate
# guards: growth
# ttl: 2027-02-01
# runs: 8
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.backoff_ms(4, 50, 10**9) == 800
