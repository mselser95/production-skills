"""Local-day arithmetic for one zone with daylight saving. Instants are naive UTC datetimes."""
from datetime import date, datetime, timedelta

STD = timedelta(hours=-5)
DST = timedelta(hours=-4)


def _nth_sunday(year, month, n):
    first_of_month = date(year, month, 1)
    first = first_of_month + timedelta(days=(6 - first_of_month.weekday()) % 7)
    return first + timedelta(days=7 * (n - 1))


def dst_start_utc(year):
    return datetime.combine(_nth_sunday(year, 3, 2), datetime.min.time()) + timedelta(hours=7)


def dst_end_utc(year):
    return datetime.combine(_nth_sunday(year, 11, 1), datetime.min.time()) + timedelta(hours=6)


def offset_at(u):
    if dst_start_utc(u.year) <= u < dst_end_utc(u.year):
        return DST
    return STD


def local_day_start_utc(d):
    m = datetime.combine(d, datetime.min.time())
    return m - offset_at(m - STD)


def local_day_bounds(d):
    return local_day_start_utc(d), local_day_start_utc(d + timedelta(days=1))


def day_length_hours(d):
    s, e = local_day_bounds(d)
    return (e - s) // timedelta(hours=1)


def local_date(u):
    return (u + offset_at(u)).date()


def bucket_counts(instants):
    out = {}
    for u in instants:
        k = local_date(u)
        out[k] = out.get(k, 0) + 1
    return out


def days_in_range(a, b):
    out = []
    d = a
    while d <= b:
        out.append(d)
        d += timedelta(days=1)
    return out
