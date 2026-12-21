# provenance: candidate
# guards: next_cursor
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert 'len' in impl.page.__code__.co_names
assert impl.page([1, 2, 3, 4], 2, 2) == ([3, 4], None)
