# Root cause

Each request that missed the cache started its own recompute. With a cold key and many concurrent requests the database served the same query hundreds of times. Fix merged: the first miss recomputes and the others wait for its result. Keys that expired and missed one at a time were never a problem.
