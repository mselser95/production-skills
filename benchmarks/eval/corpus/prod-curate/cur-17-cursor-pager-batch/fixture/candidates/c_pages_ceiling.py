# provenance: candidate
# guards: page_count
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.count_pages(5, 2) == 3
assert impl.count_pages(4, 2) == 2
