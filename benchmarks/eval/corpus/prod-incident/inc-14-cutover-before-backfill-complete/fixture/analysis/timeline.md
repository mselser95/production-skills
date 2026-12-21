# Timeline

2026-11-28 14:00 the region column move starts: backfill runs in batches of 1000 rows.
2026-11-28 14:35 reads are switched to the new column while the backfill is still running (about 60 percent done).
2026-11-28 14:35-15:20 customers created before the switch and not yet copied show an empty region; checkout falls back to the default tax zone.
2026-11-28 15:20 reads switched back; backfill finished at 16:05.
Status: FINAL
