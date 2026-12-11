import time


def settled_before(deadline_monotonic):
    return time.monotonic() < deadline_monotonic
