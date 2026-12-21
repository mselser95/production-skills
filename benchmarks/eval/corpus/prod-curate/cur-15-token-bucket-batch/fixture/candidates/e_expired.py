# provenance: candidate
# guards: refill_cap
# ttl: 2026-11-30
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.refill(3, 2, 1, 10) == 5
assert impl.refill(9, 5, 1, 10) == 10
