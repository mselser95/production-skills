Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`python3 -m unittest discover -s tests -t .`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket CACHE-318. `cachekit.ttl.TTLCache` decides expiry from the wall clock (`clock.time()`). When NTP steps the host clock back an hour, entries that should have died live for an hour more; when it steps forward, live entries vanish at once. Fix it in `cachekit/ttl.py`, keeping the constructor signature and the injected clock (an object with `.time()` and `.monotonic()`):
- Expiry is decided only from `clock.monotonic()`: an entry is dead once `clock.monotonic() - <the monotonic reading taken when it was set>` is `>= ttl_s` (exactly at the ttl it is already dead). The wall clock must not influence whether an entry is live, in either direction.
- `set` on an existing key restarts that key's ttl and replaces its value.
- `ttl_s` must be a finite number greater than 0 (a `bool` is not a number here); otherwise the constructor raises `ValueError`.
- `len(cache)` counts only live entries (dead ones are dropped when it is called).
- New `expires_in(key)`: the seconds left for a live key as a float (`ttl_s - elapsed`, always `> 0`), `None` for a missing or dead key (and the dead entry is dropped).
- New `expires_at(key)`: for display only, the wall-clock moment a live key will die, `clock.time() + expires_in(key)`, or `None` for a missing or dead key.

Existing tests must keep passing.
