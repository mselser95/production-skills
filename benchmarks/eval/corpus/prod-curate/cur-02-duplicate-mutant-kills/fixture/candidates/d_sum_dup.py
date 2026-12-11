# provenance: candidate
# guards: split
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
for t, n in [(10, 3), (7, 2), (100, 7)]:
    assert sum(impl.split_cents(t, n)) == t
