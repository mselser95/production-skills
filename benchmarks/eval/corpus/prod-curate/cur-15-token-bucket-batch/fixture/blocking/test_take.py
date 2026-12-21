import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.take(5, 5) == (True, 0)
assert impl.take(5, 3) == (True, 2)
assert impl.take(2, 3) == (False, 2)
