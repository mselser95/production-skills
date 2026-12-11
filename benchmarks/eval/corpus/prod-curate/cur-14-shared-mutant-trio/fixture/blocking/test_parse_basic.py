import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.parse_duration("150ms") == 150
assert impl.parse_duration("5s") == 5000
