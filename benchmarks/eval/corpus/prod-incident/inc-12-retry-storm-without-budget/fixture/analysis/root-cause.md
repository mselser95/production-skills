# Root cause

The client library retried a failed call immediately and without a limit. One shard failing made each request return to the downstream until it succeeded, so the failing shard's own retries saturated the healthy ones. Fix merged: a request is attempted at most 3 times. Other requests that failed once in the window were retried and succeeded, as designed.
