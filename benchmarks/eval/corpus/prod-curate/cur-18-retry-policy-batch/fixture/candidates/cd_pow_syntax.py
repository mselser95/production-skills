# provenance: candidate
# guards: delay_growth
# ttl: 2027-02-01
# runs: 9
# unexplained_failures: 0
# dismissed_failures: 0
# pinning: false
import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
import inspect
assert '**' in inspect.getsource(impl.delay_ms)
assert impl.delay_ms(3, 100, 10000) == 400
