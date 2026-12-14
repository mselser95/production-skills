| metric | value |
|---|---|
| window | 2026-12-14T03:07:48Z .. 2026-12-14T06:30:00Z (3.37 h) |
| pushes (push runs on master) | 27 = 8.01/h mean, 9 in the busiest clock hour |
| run conclusions | cancelled 5, failure 9, success 13 |
| red episodes | 3, red 4240 s (70.7 min) = **34.9%** of the window |
| time-to-green per closed episode | p50 984 s (16.4 min), p90 1534 s (25.6 min) |
| red heads with a red parent push | 6 of 9 |
| branches landed (named pNNN/) | 21 (0 censored by the snapshot start) |
| first commit -> landed, per branch | p50 137 s (2.3 min), p90 815 s (13.6 min) |
| re-merges of master (merge commits beyond the first, per branch) | 18 (max 5 merges on one branch) |
| deferred while red | 1 branches held across a red episode (first commit before its start, landed after its end; 5 branch-minutes of red waited through); of them 0 branches (0 merge attempts) show a merge attempt INSIDE it; 8 branches landed inside one (fix pushes) |
| CI service time S (runs with a verdict) | mean 410 s (6.8 min), p50 356 s (5.9 min), p90 567 s (9.4 min), Cs^2 0.12 |
| one merge-queue lane at the mean rate | lambda 8.01/h, **rho = 0.91** |
| wait in the queue, one lane | M/M/1 Wq 4315 s (71.9 min); M/G/1 (Cs^2 measured) Wq 2418 s (40.3 min); P(another arrival in one service) 60% |
| c = 2 lanes | rho 0.46, M/M/c Wq 108 s (1.8 min) |
| c = 3 lanes | rho 0.30, M/M/c Wq 14 s (0.2 min) |
| one lane at the busiest hour (9/h) | rho = 1.03, unbounded (rho >= 1) |
