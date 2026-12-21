import os, sys
sys.path.insert(0, os.environ["IMPL_DIR"])
import impl
assert impl.page([1, 2, 3], 2) == ([1, 2], 2)
assert impl.page([1, 2, 3], 2, 2) == ([3], None)
try:
    impl.page([1], 0)
except ValueError:
    pass
else:
    raise AssertionError('size zero')
