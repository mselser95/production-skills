import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.delay_ms(3, 100, 10000) == 400
assert impl.should_retry(5, 5, 503) is False
assert impl.should_retry(1, 5, 503) is True
