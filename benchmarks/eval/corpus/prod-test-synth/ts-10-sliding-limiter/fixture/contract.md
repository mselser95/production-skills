# limiter.py contract

`SlidingWindow(limit, window)` allows at most `limit` requests per key in any span of `window` time units. The caller passes `now` (a number); the module never reads a clock.

- RL-1: `allow(key, now)` returns True and records the request while fewer than `limit` allowed requests of that key lie in the window; otherwise it returns False.
- RL-2: the window is half-open, (now - window, now]: a request allowed at time t stops counting at exactly now == t + window.
- RL-3: a denied request is not recorded and does not extend the window.
- RL-4: keys are independent of each other.
- RL-5: time must not go backwards for a key: `allow` with `now` smaller than the latest `now` seen for that key raises ValueError and records nothing. An equal `now` is fine.
- RL-6: the constructor raises ValueError unless `limit >= 1` and `window > 0`.
