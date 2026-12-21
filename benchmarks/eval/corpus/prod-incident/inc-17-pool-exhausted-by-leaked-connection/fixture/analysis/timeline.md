# Timeline

2026-12-09 10:00 a bad input path starts raising mid-transaction on about 1 request in 500.
2026-12-09 10:00-13:30 free connections fall by one for each such error; at 13:30 the pool of 50 is empty and every request waits and times out.
2026-12-09 13:34 the service is restarted; the pool is full again.
Status: FINAL
