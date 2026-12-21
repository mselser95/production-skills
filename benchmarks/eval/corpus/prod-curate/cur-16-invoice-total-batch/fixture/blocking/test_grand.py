import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.grand_total([(2, 500)], 1000) == 1100
assert impl.line_total(3, 7) == 21
