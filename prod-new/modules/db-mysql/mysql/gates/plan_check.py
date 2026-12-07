#!/usr/bin/env python3
"""plan_check.py - the plan gate. For every QUERIES/NAME.sql it reads EXPECT/NAME.json, runs
EXPLAIN FORMAT=JSON through --sql-cmd (a shell command: SQL on stdin, raw result on stdout) and fails on:
  full scan (access_type ALL), filesort unless the expectation allows it, the wrong or no index, and more
  estimated rows than max_rows (rows come from table statistics: an estimate, run ANALYZE TABLE first). Usage: plan_check.py QUERIES_DIR EXPECT_DIR --sql-cmd 'docker exec -i ... mariadb -N -B -r app'"""
import argparse, json, os, subprocess, sys


def tables(node, out):
    if isinstance(node, dict):
        if "table_name" in node and "access_type" in node:
            out.append(node)
        for v in node.values():
            tables(v, out)
    elif isinstance(node, list):
        for v in node:
            tables(v, out)


def has_key(node, names):
    if isinstance(node, dict):
        return any(k in names for k in node) or any(has_key(v, names) for v in node.values())
    if isinstance(node, list):
        return any(has_key(v, names) for v in node)
    return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("queries"); ap.add_argument("expect"); ap.add_argument("--sql-cmd", required=True)
    a = ap.parse_args()
    bad = 0
    for f in sorted(os.listdir(a.queries)):
        if not f.endswith(".sql"):
            continue
        name = f[:-4]
        ex = json.load(open(os.path.join(a.expect, name + ".json")))
        sql = "".join(l for l in open(os.path.join(a.queries, f)) if not l.lstrip().startswith("--")).strip().rstrip(";")
        for k, v in ex.get("params", {}).items():
            sql = sql.replace(":" + k, "'" + str(v).replace("'", "''") + "'")
        r = subprocess.run(a.sql_cmd, shell=True, input="EXPLAIN FORMAT=JSON " + sql + ";\n", capture_output=True, text=True)
        if r.returncode != 0:
            print("FAIL %s: explain failed: %s" % (name, r.stderr.strip()[:200])); bad += 1; continue
        plan = json.loads(r.stdout.strip())
        ts = []; tables(plan, ts)
        problems = []
        if not ts: problems.append("no table access in plan")
        for t in ts:   # EVERY table of the plan (joins, subqueries, derived tables), not only the first
            if t["access_type"] == "ALL": problems.append("full scan of %s" % t["table_name"])
            elif t.get("key") is None: problems.append("%s read without an index (access_type %s)" % (t["table_name"], t["access_type"]))
        if has_key(plan, ("filesort", "using_filesort")) and not ex.get("allow_filesort"): problems.append("filesort")
        mine = [t for t in ts if t["table_name"] == ex["table"]]
        if not mine: problems.append("expected table %s is not in the plan" % ex["table"])
        for t in mine:
            if t.get("key") != ex["index"]: problems.append("%s uses index %s, expected %s" % (t["table_name"], t.get("key"), ex["index"]))
        rows = sum(int(t.get("rows", 0)) for t in ts)   # an ESTIMATE from the optimizer's statistics, not a count
        if rows > ex["max_rows"]: problems.append("estimated rows %d > max_rows %d" % (rows, ex["max_rows"]))
        if problems:
            print("FAIL %s: %s" % (name, "; ".join(problems))); bad += 1
        else:
            print("PASS %s: index %s, estimated rows %d" % (name, ex["index"], rows))
    sys.exit(1 if bad else 0)


main()
