#!/usr/bin/env python3
"""plan_check.py - the plan gate. For every queries/NAME.sql it runs EXPLAIN json = 1, indexes = 1 on the live server and asserts, per
ReadFromMergeTree node the expectation names, that the named index (primary key, skip index) or projection PRUNES granules:
Selected / Initial <= max_selected_ratio, with at least MIN_GRANULES granules to prune. Every ReadFromMergeTree node of the plan must be
named by an expectation (a table nobody expected is a finding). A negative case (gates/negative) must be REPORTED as a full scan, or the
gate itself is broken.
Usage: plan_check.py EXPECT_DIR QUERIES_DIR NEGATIVE_DIR -- RUNNER...   (RUNNER reads SQL on stdin and prints plain text, e.g. sql.sh app_ro --format TSVRaw)
Plans on synthetic data can differ from production: the data here is seeded, uniform and small (a few hundred granules); the gate proves the
index is USABLE for the query shape, not that production cardinalities prune as well. A projection read shows as a node named after it."""
import json, os, re, subprocess, sys
MIN_GRANULES = 20
def literal(sql, params):
    def sub(m):
        name, typ = m.group(1), m.group(2)
        v = params[name]
        return v if re.match(r"U?Int", typ) else "'%s'" % v.replace("'", "''")
    return re.sub(r"\{(\w+):(\w+)\}", sub, sql)
def strip_comments(s): return "\n".join(l for l in s.splitlines() if not l.lstrip().startswith("--"))
def walk(n):
    yield n
    for c in n.get("Plans", []): yield from walk(c)
def explain(runner, sql):
    q = "EXPLAIN json = 1, indexes = 1 " + sql.strip().rstrip(";")
    r = subprocess.run(runner, input=q, capture_output=True, text=True)
    if r.returncode: raise SystemExit("FAIL runner: %s" % r.stderr.strip()[:300])
    return json.loads(r.stdout)[0]["Plan"]
def judge(plan, reads, strict_nodes):
    out, seen = [], set()
    nodes = [n for n in walk(plan) if n["Node Type"] == "ReadFromMergeTree"]
    for rd in reads:
        cand = [n for n in nodes if n["Description"] == rd["node"]]
        if not cand: out.append("no read node %r in the plan (nodes: %s)" % (rd["node"], [n["Description"] for n in nodes])); continue
        seen.add(rd["node"])
        ix = [i for i in cand[0].get("Indexes", []) if i["Type"] == rd["index"] and i.get("Name") == rd.get("name")]
        if not ix: out.append("%s: no %s%s index entry in the plan" % (rd["node"], rd["index"], " " + rd["name"] if rd.get("name") else "")); continue
        i = ix[0]; init, sel = i["Initial Granules"], i["Selected Granules"]
        if init < rd.get("min_granules", MIN_GRANULES): out.append("%s: only %d granules to prune (seed more rows)" % (rd["node"], init))
        elif sel / init > rd["max_selected_ratio"]: out.append("full-scan: %s %s selects %d of %d granules (limit %.2f)" % (rd["node"], rd["index"], sel, init, rd["max_selected_ratio"]))
    if strict_nodes:
        for n in nodes:
            if n["Description"] not in seen: out.append("read node %r is not named by the expectation" % n["Description"])
    return out
def main():
    ex, qd, nd = sys.argv[1:4]; runner = sys.argv[sys.argv.index("--") + 1:]; bad = 0; ok = 0
    for f in sorted(os.listdir(ex)):
        e = json.load(open(os.path.join(ex, f)))
        sql = literal(strip_comments(open(os.path.join(qd, e["query"] + ".sql")).read()), e["params"])
        problems = judge(explain(runner, sql), e["reads"], True)
        for p in problems: print("FAIL plan %s: %s" % (e["query"], p)); bad += 1
        if not problems: ok += 1; print("PASS plan %s" % e["query"])
    for f in sorted(x for x in os.listdir(nd) if x.endswith(".json")):
        e = json.load(open(os.path.join(nd, f)))
        sql = strip_comments(open(os.path.join(nd, f[:-5] + ".sql")).read())
        problems = judge(explain(runner, sql), [e], False)
        if any(p.startswith(e["must_fail"]) for p in problems): ok += 1; print("PASS plan negative %s is flagged: %s" % (f[:-5], problems[0]))
        else: print("FAIL plan negative %s was NOT flagged (the gate cannot see a full scan): %s" % (f[:-5], problems)); bad += 1
    print("plan_check: %d ok, %d failed" % (ok, bad)); sys.exit(1 if bad else 0)
main()
