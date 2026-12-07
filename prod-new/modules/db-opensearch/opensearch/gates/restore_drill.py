#!/usr/bin/env python3
"""restore_drill.py - compares a source index with its restored copy: document count and a sha256 over the SORTED order_no
values (search_after paging, no scroll). Exit 0 when both match and the count is > 0. python3 standard library only."""
import argparse
import hashlib
import os
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bootstrap"))
from osclient import Client  # noqa: E402


def digest(c, index):
    h, n, after = hashlib.sha256(), 0, None
    while True:
        # The drill must exceed the cluster defaults (search.default_search_timeout 30s soft, search.cancel_after_time_interval 60s hard)
        # on a big index: its own per-request bounds below. A page that timed out is PARTIAL, so it must fail the drill, never be hashed.
        body = {"size": 100, "_source": ["order_no"], "sort": [{"order_no": "asc"}], "track_total_hits": False, "timeout": "5m"}
        if after:
            body["search_after"] = after
        s, r = c.call("POST", "/%s/_search?cancel_after_time_interval=5m" % index, body)
        if s != 200:
            raise SystemExit("restore_drill: search on %s failed: HTTP %s" % (index, s))
        if r.get("timed_out"):
            raise SystemExit("restore_drill: search on %s timed out (partial page): the digest would be wrong" % index)
        if (r.get("_shards") or {}).get("failed"):
            raise SystemExit("restore_drill: search on %s had shard failures (partial page, e.g. task_cancelled_exception): the digest would be wrong" % index)
        hits = r["hits"]["hits"]
        if not hits:
            return n, h.hexdigest()
        for x in hits:
            h.update(x["_source"]["order_no"].encode() + b"\n")
            n += 1
        after = hits[-1]["sort"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--ca", required=True)
    ap.add_argument("--user", required=True)
    ap.add_argument("--password-file", required=True)
    ap.add_argument("--source", required=True)
    ap.add_argument("--restored", required=True)
    a = ap.parse_args()
    # the client socket timeout must outlast the 5m server-side bounds below (osclient defaults to 30 s, which would cut the call first)
    c = Client(a.url, a.ca, a.user, a.password_file, timeout=330)
    s1, s2 = digest(c, a.source), digest(c, a.restored)
    print("source %s: %d docs sha256 %s" % (a.source, s1[0], s1[1][:16]))
    print("restored %s: %d docs sha256 %s" % (a.restored, s2[0], s2[1][:16]))
    return 0 if s1 == s2 and s1[0] > 0 else 1


if __name__ == "__main__":
    sys.exit(main())
