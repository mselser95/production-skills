# provenance: candidate
# guards: retryable_status
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.should_retry(1, 5, 400) is False
assert impl.should_retry(1, 5, 404) is False
assert impl.should_retry(1, 5, 503) is True
