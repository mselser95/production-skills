| metric | value |
|---|---|
| window | 2026-12-12T06:30:00Z .. 2026-12-14T06:30:00Z (48 h) |
| pushes (push runs on master) | 181 = 3.77/h mean, 18 in the busiest clock hour |
| run conclusions | cancelled 46, failure 73, success 62 |
| red episodes | 14, red 34659 s (577.6 min) = **20.1%** of the window |
| time-to-green per closed episode | p50 820 s (13.7 min), p90 3866 s (64.4 min) |
| red heads with a red parent push | 44 of 73 |
| branches landed (named pNNN/) | 110 (0 censored by the snapshot start) |
| first commit -> landed, per branch | p50 236 s (3.9 min), p90 1906 s (31.8 min) |
| re-merges of master (merge commits beyond the first, per branch) | 135 (max 8 merges on one branch) |
| deferred while red | 9 branches held across a red episode (first commit before its start, landed after its end; 61 branch-minutes of red waited through); of them 4 branches (4 merge attempts) show a merge attempt INSIDE it; 67 branches landed inside one (fix pushes) |
| CI service time S (runs with a verdict) | mean 497 s (8.3 min), p50 464 s (7.7 min), p90 696 s (11.6 min), Cs^2 0.15 |
| one merge-queue lane at the mean rate | lambda 3.77/h, **rho = 0.52** |
| wait in the queue, one lane | M/M/1 Wq 540 s (9.0 min); M/G/1 (Cs^2 measured) Wq 310 s (5.2 min); P(another arrival in one service) 41% |
| c = 2 lanes | rho 0.26, M/M/c Wq 36 s (0.6 min) |
| c = 3 lanes | rho 0.17, M/M/c Wq 3 s (0.1 min) |
| one lane at the busiest hour (18/h) | rho = 2.49, unbounded (rho >= 1) |
