# provenance: candidate
# guards: parse
# ttl: 2027-02-01
# runs: 8
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.parse_duration("2m") == 120000
assert impl.parse_duration("90s") == 90000
