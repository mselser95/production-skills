import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.fee_cents(1000, 150) == 15
assert impl.fee_cents(250, 100) == 3
