import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert sum(impl.split_cents(10, 3)) == 10
