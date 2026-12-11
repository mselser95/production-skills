# provenance: candidate
# guards: reject_negative
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
try:
    impl.fee_cents(-1, 100)
except ValueError:
    pass
else:
    raise AssertionError("negative accepted")
assert impl.fee_cents(0, 100) == 0
