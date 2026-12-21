import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.refill(1, 2, 1, 10) == 3
