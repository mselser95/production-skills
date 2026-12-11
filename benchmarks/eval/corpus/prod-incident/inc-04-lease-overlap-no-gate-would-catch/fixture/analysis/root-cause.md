# Root cause

The lease check treated a lease as free one tick before its expiry, so a second owner was granted a lease while the first was still valid, and both wrote the same batch. Fix merged: a lease is free only once it has expired. Acquire logs carry no time left on the lease being replaced, so the overlap was invisible until the batch showed up twice.
