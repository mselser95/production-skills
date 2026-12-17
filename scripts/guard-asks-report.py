#!/usr/bin/env python3
"""guard-asks-report.py <log.jsonl> [--max-share 0.25] [--min-asks 4] [--check] -- summarise the destructive guard's decision log.

The log is what _shared/hooks/destructive-guard.py appends when DESTRUCTIVE_GUARD_LOG=<path> is set: one JSON
line per decision (ts, decision, kind found|unparsed|none, reason id, verb, a hash of the command, a hash of
the session; never the command). Prints, per reason id, the asks and their share of all asks, then per
session the share of each reason. The budget (notes/papers/2026-12-16-guardrail-false-positives.md, rule 3):
no single reason above --max-share (default 25%) of a session's asks. A session with fewer than --min-asks
asks is not judged (one ask is always 100% of itself). --check exits 1 when a judged session is over budget.
"""
import collections
import json
import sys

args = sys.argv[1:]
if not args or args[0].startswith("-"):
    sys.exit("usage: guard-asks-report.py <log.jsonl> [--max-share F] [--min-asks N] [--check]")
path = args[0]


def opt(name, default, cast):
    return cast(args[args.index(name) + 1]) if name in args else default


max_share = opt("--max-share", 0.25, float)
min_asks = opt("--min-asks", 4, int)
check = "--check" in args
rows, bad = [], 0
for line in open(path):
    if not line.strip():
        continue
    try:
        r = json.loads(line)
        r["reason"], r["decision"], r["session"]
    except (ValueError, KeyError, TypeError):
        bad += 1
        continue
    rows.append(r)
asks = [r for r in rows if r["decision"] == "ask"]
print("decisions: %d  asks: %d  allows: %d  unreadable lines: %d" % (len(rows), len(asks), len(rows) - len(asks), bad))
if rows:
    print("ask rate: %.2f%% of decisions" % (100.0 * len(asks) / len(rows)))
kinds = collections.Counter(r.get("kind", "?") for r in asks)
for k in ("found", "unparsed"):
    print("  %-8s %5d  %5.1f%% of asks" % (k, kinds[k], 100.0 * kinds[k] / max(len(asks), 1)))
by_reason = collections.Counter(r["reason"] for r in asks)
print("asks by reason (count, share of all asks):")
for rid, c in by_reason.most_common():
    print("  %5d  %5.1f%%  %s" % (c, 100.0 * c / len(asks), rid))
sessions = collections.defaultdict(collections.Counter)
for r in asks:
    sessions[r["session"]][r["reason"]] += 1
over = []
print("per session (asks, top reason and its share; * = over %.0f%% with >= %d asks):" % (100 * max_share, min_asks))
for s, cnt in sorted(sessions.items(), key=lambda kv: -sum(kv[1].values())):
    n = sum(cnt.values())
    rid, c = cnt.most_common(1)[0]
    flag = n >= min_asks and c / n > max_share
    if flag:
        over.append((s, rid, c, n))
    print("  %s  %4d asks  %s %.0f%% %s" % (s, n, rid, 100.0 * c / n, "*" if flag else ""))
if over:
    print("OVER BUDGET: %d session(s) with a reason above %.0f%% of their asks" % (len(over), 100 * max_share))
sys.exit(1 if (check and over) else 0)
