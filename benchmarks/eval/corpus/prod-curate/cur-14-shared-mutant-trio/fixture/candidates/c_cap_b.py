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
assert impl.backoff_ms(6, 250, 4000) == 4000
assert impl.backoff_ms(2, 250, 4000) == 1000
