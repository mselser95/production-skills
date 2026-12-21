# Timeline

2026-12-12 11:00 a hotfix lowers the rate limit from 100 to 80; replica c is unreachable and keeps 100.
2026-12-12 11:00-17:45 one request in three is limited at 80 and the rest at 100; clients see inconsistent 429s.
2026-12-12 17:45 replica c is redeployed with the new limit.
Status: FINAL
