# provenance: candidate
# guards: page_count
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: true
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.count_pages(10, 3) == 4
assert impl.count_pages(3, 3) == 1
