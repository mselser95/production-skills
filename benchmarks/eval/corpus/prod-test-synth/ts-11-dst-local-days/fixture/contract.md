# localdays.py contract

The module models one zone: standard time is UTC-5, daylight time is UTC-4. Daylight time starts on the second Sunday of March at 02:00 local standard time (07:00 UTC) and ends on the first Sunday of November at 02:00 local daylight time (06:00 UTC). All instants are naive `datetime` values in UTC.

- DS-1: `day_length_hours(d)` is the number of hours between local midnight of date `d` and local midnight of the next date: 23 on the day daylight time starts, 25 on the day it ends, 24 on every other day.
- DS-2: local days tile time: `local_day_bounds(d)[1] == local_day_bounds(d + 1 day)[0]`, so the 365 days of a common year add up to 365 * 24 hours.
- DS-3: `local_date(u)` is the local calendar date of instant `u`, and `local_day_bounds(local_date(u))` brackets `u` with the start inclusive and the end exclusive.
- DS-4: `offset_at(u)` is UTC-4 from the start instant (inclusive) to the end instant (exclusive) of daylight time in `u`'s UTC year, and UTC-5 otherwise.
- DS-5: `bucket_counts(instants)` returns a dict mapping each local date that has at least one instant to the number of instants on it; the counts add up to the number of instants.
- DS-6: `days_in_range(a, b)` lists every date from `a` to `b` inclusive, in order, and is [] when `b < a`.
