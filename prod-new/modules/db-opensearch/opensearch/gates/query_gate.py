#!/usr/bin/env python3
"""query_gate.py - the query gate (python3 standard library only). Seeds deterministic documents through the application writer,
then for every file in queries/ asserts, against the RUNNING node, that
  * the static lint passes (no leading wildcard, no script, bounded size, no deep from);
  * every queried field exists in the live mapping with the type gates/expect/<name>.json declares;
  * _validate/query?explain=true is valid and the explanation names the intended field;
  * profile:true shows an expected Lucene query type and none of the forbidden ones, and the query finds data;
and that every file in gates/negative/ is REFUSED by the lint (or names a field the mapping does not have). It also proves the
mapping-explosion guard: the field limit is set, the mapping stays within it and a document with an unknown field is rejected.
Plans on 120 synthetic documents can differ from plans on production data; this proves the SHAPE of the query, not its speed.
"""
import argparse
import hashlib
import json
import os
import sys

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
UNIT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(UNIT, "bootstrap"))
from osclient import Client  # noqa: E402
import query_lint  # noqa: E402

N = 120
STATUS = ["new", "paid", "shipped", "delivered"]


def docs():
    for i in range(N):
        yield {"order_no": "ord-%06d" % i, "customer_id": "c-%03d" % (i % 10), "customer_email": "User%d@Example.COM" % (i % 10),
               "status": STATUS[i % 4], "currency": "EUR", "total_cents": 1000 + i,
               "created_at": "2026-02-%02dT%02d:00:00Z" % (1 + i // 24, i % 24),
               "notes": "fragile glass, handle with care" if i % 7 == 0 else "standard parcel"}


def profile_types(prof):
    out = set()

    def rec(q):
        out.add(q.get("type"))
        for ch in q.get("children", []):
            rec(ch)
    for sh in prof.get("shards", []):
        for s in sh.get("searches", []):
            for q in s.get("query", []):
                rec(q)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--ca", required=True)
    ap.add_argument("--rw", nargs=2, metavar=("USER", "PWFILE"), required=True)
    ap.add_argument("--ro", nargs=2, metavar=("USER", "PWFILE"), required=True)
    ap.add_argument("--admin", nargs=2, metavar=("USER", "PWFILE"), required=True)
    ap.add_argument("--queries", default=os.path.join(UNIT, "queries"))
    ap.add_argument("--expect", default=os.path.join(HERE, "expect"))
    ap.add_argument("--negative", default=os.path.join(HERE, "negative"))
    a = ap.parse_args()
    rw, ro, ad = (Client(a.url, a.ca, u, p) for u, p in (a.rw, a.ro, a.admin))
    bad = []
    nq = 0

    def need(cond, msg):
        if not cond:
            bad.append(msg)

    # seed
    lines = []
    for d in docs():
        lines.append({"index": {"_index": "app-orders", "_id": d["order_no"]}})
        lines.append(d)
    s, r = rw.call("POST", "/_bulk?refresh=true", ndjson=lines)
    need(s == 200 and not r.get("errors"), "seed bulk failed: HTTP %s %s" % (s, str(r)[:200]))
    s, r = ro.call("GET", "/app-orders/_count")
    need(s == 200 and r.get("count") == N, "seeded %s documents, expected %d" % (r.get("count") if s == 200 else s, N))

    # mapping-explosion guard
    limit = json.load(open(os.path.join(UNIT, "schemas", "app-orders.settings.json")))["template"]["settings"]["index"]["mapping"]["total_fields"]["limit"]
    s, r = ad.call("GET", "/app-orders-*/_settings/index.mapping.total_fields.limit,index.max_result_window?flat_settings=true")
    for idx, v in (r.items() if s == 200 else []):
        need(v["settings"].get("index.mapping.total_fields.limit") == str(limit), "%s: total_fields.limit is %s, expected %s" % (idx, v["settings"].get("index.mapping.total_fields.limit"), limit))
        need(v["settings"].get("index.max_result_window") == "1000", "%s: max_result_window is not 1000" % idx)
    need(s == 200 and r, "cannot read the index settings: HTTP %s" % s)
    s, m = ad.call("GET", "/app-orders-*/_mapping")
    for idx, v in (m.items() if s == 200 else []):
        need(v["mappings"].get("dynamic") == "strict", "%s: dynamic is not strict" % idx)
        need(len(v["mappings"].get("properties", {})) <= limit, "%s: more mapped fields than the limit %s" % (idx, limit))
    s, r = rw.call("POST", "/app-orders/_doc", {"order_no": "x", "surprise_field": 1})
    need(s == 400 and "strict_dynamic_mapping_exception" in json.dumps(r), "a document with an unknown field was not rejected (HTTP %s)" % s)

    # hot queries
    for fn in sorted(os.listdir(a.queries)):
        if not fn.endswith(".json"):
            continue
        nq += 1
        name = fn[:-5]
        q = json.load(open(os.path.join(a.queries, fn)))
        ex = json.load(open(os.path.join(a.expect, fn)))
        body, idx = q["body"], q["index"]
        for p in query_lint.lint(body):
            bad.append("%s: lint: %s" % (name, p))
        s, fm = ro.call("GET", "/%s/_mapping/field/%s" % (idx, ",".join(sorted(query_lint.fields(body)))))
        types = {}
        for _, v in (fm.items() if s == 200 else []):
            for f, spec in v["mappings"].items():
                types[f] = spec["mapping"][f.split(".")[-1]]["type"]
        for f in query_lint.fields(body):
            need(f in ex["fields"], "%s: field %s is queried but not declared in the expectation" % (name, f))
            need(types.get(f) == ex["fields"].get(f), "%s: field %s has mapping type %s, expected %s" % (name, f, types.get(f), ex["fields"].get(f)))
        s, v = ro.call("POST", "/%s/_validate/query?explain=true" % idx, {"query": body.get("query", {"match_none": {}})})
        expl = json.dumps(v.get("explanations", [])) if s == 200 else ""
        need(s == 200 and v.get("valid") is True, "%s: _validate/query not valid (HTTP %s)" % (name, s))
        for sub in ex["explain_contains"]:
            need(sub in expl, "%s: explanation does not contain %r (got %s)" % (name, sub, expl[:200]))
        s, r = ro.call("POST", "/%s/_search" % idx, dict(body, profile=True))
        need(s == 200, "%s: search failed HTTP %s %s" % (name, s, str(r)[:200]))
        if s == 200:
            pt = profile_types(r["profile"])
            need(bool(pt & set(ex["profile_types_any"])), "%s: profile has %s, none of %s" % (name, sorted(pt), ex["profile_types_any"]))
            need(not (pt & set(ex["forbid_profile_types"])), "%s: profile has forbidden type(s) %s" % (name, sorted(pt & set(ex["forbid_profile_types"]))))
            hits = r["hits"]["total"]["value"] if body.get("size") != 0 else sum(b["doc_count"] for b in r.get("aggregations", {}).get("by_status", {}).get("buckets", []))
            need(hits >= ex["min_hits"], "%s: found %s documents, expected at least %s" % (name, hits, ex["min_hits"]))

    # negative queries must be refused
    for fn in sorted(os.listdir(a.negative)):
        q = json.load(open(os.path.join(a.negative, fn)))
        refused = bool(query_lint.lint(q["body"]))
        if not refused:
            s, fm = ro.call("GET", "/%s/_mapping/field/%s" % (q["index"], ",".join(sorted(query_lint.fields(q["body"]))) or "_none_"))
            known = {f for _, v in (fm.items() if s == 200 else []) for f in v["mappings"]}
            refused = bool(query_lint.fields(q["body"]) - known)
        need(refused, "negative %s was NOT refused" % fn)
    print("query gate: %d queries, %d negatives, %d problem(s)" % (nq, len(os.listdir(a.negative)), len(bad)))
    for b in bad:
        print("FAIL " + b)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
