#!/usr/bin/env python3
"""report_cost.py -- per arm/task/host cost report over eval result jsonl files.

Usage: python3 -I -B benchmarks/eval/report_cost.py [--rates FILE] [--by FIELDS] FILE...

Reads only fields the rows carry (arm, task, host, pass, duration_s, tokens_in,
tokens_out, tokens_cached; cached is a subset of tokens_in, the cell shows `N (P%)`, P = cached/in over rows carrying both). Rows written
before the field existed carry no tokens_cached and print n/a. A missing or null field prints `n/a`, never 0.
Cost is estimated ONLY with --rates FILE (JSON: {"in": usd_per_Mtok,
"out": usd_per_Mtok[, "cached": usd_per_Mtok]}); there are no built-in prices.
`--by arm,task,prompt_variant` groups by the paraphrase a cell ran (benchmarks/eval/lib/variant.py; rows of a task without variants print n/a) and
adds a SPREAD section: for each group of the other --by fields that ran >= 2 variants, the pass rate of each and max - min in points.
Exit 2 on no readable rows (empty input is never a silent ok), 1 on bad input.
"""
import json
import sys

NA = "n/a"


def die(msg, rc=1):
    print("report_cost: " + msg, file=sys.stderr)
    sys.exit(rc)


def num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def pct(vals, p):
    s = sorted(vals)
    return s[min(len(s) - 1, int(p * len(s)))] if s else None


def median(vals):
    s = sorted(vals)
    if not s:
        return None
    m = len(s) // 2
    return s[m] if len(s) % 2 else (s[m - 1] + s[m]) / 2


def fmt(v, nd=1):
    if v is None:
        return NA
    return str(int(v)) if float(v) == int(v) and nd == 0 else ("%.*f" % (nd, v))


def load(paths):
    rows = []
    for p in paths:
        try:
            fh = open(p, encoding="utf-8")
        except OSError as e:
            die("cannot read %s: %s" % (p, e))
        with fh:
            for i, line in enumerate(fh, 1):
                if not line.strip():
                    continue
                try:
                    d = json.loads(line)
                except ValueError:
                    die("%s:%d: not json" % (p, i))
                if not isinstance(d, dict):
                    die("%s:%d: not an object" % (p, i))
                rows.append(d)
    return rows


def agg(rows, rates):
    n = len(rows)
    passed = sum(1 for r in rows if r.get("pass") is True)
    dur = [num(r.get("duration_s")) for r in rows]
    dur = [x for x in dur if x is not None]

    def tot(k):
        v = [num(r.get(k)) for r in rows]
        v = [x for x in v if x is not None]
        return sum(v) if v else None

    ti, to, tc = tot("tokens_in"), tot("tokens_out"), tot("tokens_cached")
    both = [(num(r.get("tokens_in")), num(r.get("tokens_cached"))) for r in rows]
    both = [(i, c) for i, c in both if i is not None and c is not None]
    share = 100.0 * sum(c for _, c in both) / sum(i for i, _ in both) if both and sum(i for i, _ in both) else None
    cost = None
    if rates and ti is not None and to is not None:
        if tc is not None and "cached" in rates:   # tokens_in already includes the cached part
            cost = (ti - tc) * rates["in"] / 1e6 + tc * rates["cached"] / 1e6 + to * rates["out"] / 1e6
        else:
            cost = ti * rates["in"] / 1e6 + to * rates["out"] / 1e6
    return {"cells": n, "pass": passed, "med": median(dur), "p90": pct(dur, 0.9),
            "dur": sum(dur) if dur else None, "in": ti, "out": to, "cached": tc, "share": share, "cost": cost}


def line(label, a):
    cached = NA if a["cached"] is None else fmt(a["cached"], 0) + ((" (%s%%)" % fmt(a["share"], 1)) if a["share"] is not None else "")
    rate = "%d/%d (%s%%)" % (a["pass"], a["cells"], fmt(100.0 * a["pass"] / a["cells"], 0)) if a["cells"] else NA
    return " | ".join([label, str(a["cells"]), rate, fmt(a["med"]), fmt(a["p90"]), fmt(a["in"], 0),
                       fmt(a["out"], 0), cached, fmt(a["cost"], 4) if a["cost"] is not None else NA])


def spread_lines(rows, by):
    """prompt sensitivity: per group of the other --by fields, the pass rate of each prompt_variant and the max - min spread (points)."""
    others = [k for k in by if k != "prompt_variant"]
    groups = {}
    for r in rows:
        if r.get("prompt_variant") is None:
            continue
        key = tuple(str(r.get(k)) if r.get(k) is not None else NA for k in others)
        groups.setdefault(key, {}).setdefault(str(r["prompt_variant"]), []).append(r)
    out = []
    for key in sorted(groups):
        per = groups[key]
        if len(per) < 2:
            continue
        rates = {v: 100.0 * sum(1 for r in rs if r.get("pass") is True) / len(rs) for v, rs in per.items()}
        out.append("SPREAD %s: %s | max-min = %s points over %d variants" % (
            "/".join(key) or "all", ", ".join("%s %d/%d" % (v, sum(1 for r in per[v] if r.get("pass") is True), len(per[v])) for v in sorted(per)),
            fmt(max(rates.values()) - min(rates.values()), 1), len(per)))
    if not out:
        out.append("SPREAD: no group ran two or more prompt variants (n/a)")
    return out


def main(argv):
    rates, paths, by = None, [], ["arm", "task", "host"]
    it = iter(argv)
    for a in it:
        if a == "--rates":
            f = next(it, None)
            if f is None:
                die("--rates needs a file")
            try:
                rates = json.load(open(f, encoding="utf-8"))
            except (OSError, ValueError) as e:
                die("bad rates file: %s" % e)
            if not isinstance(rates, dict) or num(rates.get("in")) is None or num(rates.get("out")) is None:
                die("rates file needs numeric `in` and `out` (USD per million tokens)")
        elif a == "--by":
            by = (next(it, "") or "").split(",")
        elif a.startswith("-"):
            die("unknown flag " + a)
        else:
            paths.append(a)
    if not paths:
        die("no input files")
    rows = load(paths)
    if not rows:
        die("no result rows in %d file(s)" % len(paths), 2)
    groups = {}
    for r in rows:
        key = tuple(str(r.get(k)) if r.get(k) is not None else NA for k in by)
        groups.setdefault(key, []).append(r)
    print("%s | cells | pass | median_s | p90_s | tokens_in | tokens_out | tokens_cached (hit %% of tokens_in, rows with both) | est_cost_usd" % "/".join(by))
    for key in sorted(groups):
        print(line("/".join(key), agg(groups[key], rates)))
    print(line("TOTAL", agg(rows, rates)))
    if "prompt_variant" in by:
        for l in spread_lines(rows, by):
            print(l)
    if not rates:
        print("est_cost_usd is n/a: pass --rates FILE (no built-in prices)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
