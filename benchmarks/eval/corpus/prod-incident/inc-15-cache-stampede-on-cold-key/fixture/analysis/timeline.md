# Timeline

2026-12-03 08:00 deploy restarts the cache tier; every key is cold.
2026-12-03 08:00-08:06 five hundred requests per second for the home page each start their own recompute against the database; its CPU saturates and p99 goes to 14 s.
2026-12-03 08:06 traffic is paused, one recompute completes, the cache fills, traffic resumes.
Status: FINAL
