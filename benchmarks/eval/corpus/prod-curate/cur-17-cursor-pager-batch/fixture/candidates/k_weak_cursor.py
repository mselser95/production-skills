# provenance: candidate
# guards: cursor_guard
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.page([1, 2, 3], 2, 0) == ([1, 2], 2)
