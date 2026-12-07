#!/usr/bin/env python3
"""migrate.py - forward-only OpenSearch migration runner (python3 standard library only).

  migrate.py --url https://host:9200 --ca CA --user migrator --password-file FILE [--dir migrations]
             [--lock-wait SEC] [--retry-dirty] [--destructive] [--unlock]

Files: NNNN_snake_name.json, contiguous from 0001, applied in order. One file = {"description": str, "ops": [op, ...]}; an op is
{"method","path","body"|"body_file"[,"ignore_error_types":[...]]}. body_file is relative to the unit directory and is part of
the checksum. Every op must be IDEMPOTENT (PUT of a template, policy, alias, snapshot repository, or an index create that
ignores resource_already_exists_exception), because NOTHING IS TRANSACTIONAL: a file that fails after its first op leaves the
first op applied and the ledger entry `started` (dirty). The next run refuses to go on (exit 6) until an operator looks and
re-runs with --retry-dirty, which re-runs the whole file.

Ledger: index os_migrations, one document per version {version, name, checksum, status started|applied, ...}. The runner is its
only writer (paths naming it are refused in migration files, and the migrator role cannot delete the index). Lock: document
_lock created with op_type=create (409 = held), removed at the end; a crashed run leaves it, --unlock removes it.
DELETE of an index is refused unless the file says destructive:true with guard.max_docs, the run has --destructive, and the live
document count of the index is <= guard.max_docs.
Exit codes: 0 ok, 1 an op failed, 2 usage/validation, 3 lock held, 4 checksum drift, 5 destructive refused, 6 dirty.
"""
import argparse
import glob
import hashlib
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osclient import Client  # noqa: E402

LEDGER = "os_migrations"
NAME = r"[a-z][a-z0-9_-]{0,60}"
ALLOWED = [  # (method, path regex): an ALLOWLIST; anything else is refused before anything runs
    ("PUT", r"^/_component_template/%s$" % NAME),
    ("PUT", r"^/_index_template/%s$" % NAME),
    ("PUT", r"^/_plugins/_ism/policies/%s$" % NAME),
    ("PUT", r"^/app-%s$" % NAME),
    ("POST", r"^/_aliases$"),
    ("PUT", r"^/_snapshot/%s$" % NAME),
]
DESTRUCTIVE = [("DELETE", r"^/app-%s$" % NAME)]
FILE_RE = re.compile(r"^(\d{4})_([a-z][a-z0-9_]*)\.json$")


def die(code, msg):
    print("migrate: " + msg, file=sys.stderr)
    sys.exit(code)


def load(unit, path):
    raw = open(path, "rb").read()
    doc = json.loads(raw)
    if not isinstance(doc, dict) or set(doc) - {"description", "ops", "destructive", "guard"} or not isinstance(doc.get("ops"), list) or not doc["ops"]:
        die(2, "%s: not a migration file (keys: description, ops, destructive, guard)" % path)
    h = hashlib.sha256(raw)
    ops = []
    for op in doc["ops"]:
        if set(op) - {"method", "path", "body", "body_file", "ignore_error_types"} or "method" not in op or "path" not in op:
            die(2, "%s: bad op %r" % (path, op))
        if "body_file" in op:
            bf = os.path.realpath(os.path.join(unit, op["body_file"]))
            if not bf.startswith(os.path.realpath(unit) + os.sep) or not bf.endswith(".json"):
                die(2, "%s: body_file escapes the unit directory" % path)
            b = open(bf, "rb").read()
            h.update(b)
            op = dict(op, body=json.loads(b))
        ops.append(op)
    return doc, ops, h.hexdigest()


def validate(name, doc, ops, destructive):
    for op in ops:
        m, p = op["method"], op["path"].split("?")[0]
        if LEDGER in p or p.startswith("/.") or "*" in p or "_all" in p.split("/"):
            die(2, "%s: path %s is refused (ledger, system index or wildcard)" % (name, p))
        if any(m == mm and re.match(rx, p) for mm, rx in ALLOWED):
            b = op.get("body")
            if m == "PUT" and p.startswith("/app-") and set(b or {}) - {"aliases"}:
                die(2, "%s: an index create may carry only aliases (settings and mappings come from the template)" % name)
            if p == "/_aliases":  # alias add / switch only: remove_index would delete an index
                for act in (b or {}).get("actions", []):
                    if list(act) not in (["add"], ["remove"]) or set(next(iter(act.values()))) - {"index", "alias", "is_write_index"}:
                        die(2, "%s: _aliases accepts add/remove with index, alias, is_write_index only" % name)
            continue
        if any(m == mm and re.match(rx, p) for mm, rx in DESTRUCTIVE):
            g = doc.get("guard") or {}
            if not (doc.get("destructive") is True and isinstance(g.get("max_docs"), int) and g["max_docs"] >= 0):
                die(5, "%s: DELETE needs destructive:true and guard.max_docs" % name)
            continue  # the --destructive flag and the document count are checked when the file is about to RUN (applied files are skipped)
        die(2, "%s: %s %s is not an allowed migration operation" % (name, m, p))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--ca", required=True)
    ap.add_argument("--user", required=True)
    ap.add_argument("--password-file", required=True)
    ap.add_argument("--dir", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "migrations"))
    ap.add_argument("--lock-wait", type=int, default=0)
    ap.add_argument("--retry-dirty", action="store_true")
    ap.add_argument("--destructive", action="store_true")
    ap.add_argument("--unlock", action="store_true")
    ap.add_argument("--after-lock", help="live-script hook: touch this file once the lock is held")
    ap.add_argument("--hold", type=int, default=0, help="live-script hook: sleep this many seconds holding the lock")
    a = ap.parse_args()
    mdir = os.path.realpath(a.dir)
    unit = os.path.dirname(mdir)
    c = Client(a.url, a.ca, a.user, a.password_file)
    if a.unlock:
        s, _ = c.call("DELETE", "/%s/_doc/_lock?refresh=true" % LEDGER)
        if s not in (200, 404):
            die(1, "unlock: HTTP %s" % s)
        print("unlocked")
        return 0
    files = sorted(os.path.basename(f) for f in glob.glob(os.path.join(mdir, "*.json")))
    for i, f in enumerate(files, 1):
        m = FILE_RE.match(f)
        if not m or int(m.group(1)) != i:
            die(2, "migration file names must be NNNN_snake.json, contiguous from 0001 (got %s at position %d)" % (f, i))
    plan = []
    for f in files:  # parse and validate EVERYTHING before touching the cluster
        doc, ops, cks = load(unit, os.path.join(mdir, f))
        validate(f, doc, ops, a.destructive)
        plan.append((f, doc, ops, cks))
    s, r = c.call("PUT", "/%s" % LEDGER, {
        "settings": {"index": {"number_of_shards": 1, "auto_expand_replicas": "0-1"}},
        "mappings": {"dynamic": "strict", "properties": {
            "version": {"type": "keyword"}, "name": {"type": "keyword"}, "checksum": {"type": "keyword"},
            "status": {"type": "keyword"}, "started_at": {"type": "date"}, "applied_at": {"type": "date"},
            "owner": {"type": "keyword"}, "at": {"type": "date"}}}})
    if s not in (200, 400) or (s == 400 and "resource_already_exists" not in json.dumps(r)):
        die(1, "cannot create the ledger index: HTTP %s %s" % (s, json.dumps(r)[:300]))
    deadline = time.time() + a.lock_wait
    while True:
        s, r = c.call("PUT", "/%s/_create/_lock?refresh=true" % LEDGER, {"owner": "pid%d" % os.getpid(), "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())})
        if s in (200, 201):
            break
        if s != 409 or time.time() >= deadline:
            die(3 if s == 409 else 1, "lock not acquired (HTTP %s): another migrator holds it; --unlock clears a crashed run's lock" % s)
        time.sleep(0.5)
    if a.after_lock:
        open(a.after_lock, "w").close()
    code = 0
    try:
        if a.hold:
            time.sleep(a.hold)
        c.call("POST", "/%s/_refresh" % LEDGER)
        s, r = c.call("POST", "/%s/_search" % LEDGER, {"size": 1000, "query": {"bool": {"must_not": {"ids": {"values": ["_lock"]}}}}})
        led = {h["_id"]: h["_source"] for h in r["hits"]["hits"]} if s == 200 else die(1, "cannot read the ledger: %s" % s)
        for f, doc, ops, cks in plan:
            ver = f[:4]
            row = led.get(ver)
            if row and row["status"] == "applied":
                if row["checksum"] != cks:
                    die(4, "%s was applied with a different checksum: applied files are immutable, add a new migration" % f)
                continue
            if row and row["status"] == "started" and not a.retry_dirty:
                die(6, "%s is DIRTY (started, never finished): inspect the cluster, then re-run with --retry-dirty" % f)
            if any(op["method"] == "DELETE" for op in ops) and not a.destructive:
                die(5, "%s: DELETE refused without --destructive" % f)
            for op in ops:  # the document-count guard runs BEFORE the ledger says `started`: a refusal leaves nothing dirty
                if op["method"] == "DELETE":
                    idx = op["path"].split("?")[0].lstrip("/")
                    s, r = c.call("GET", "/%s/_count" % idx)
                    if s != 200 or r["count"] > doc["guard"]["max_docs"]:
                        die(5, "%s: %s holds %s documents, guard.max_docs is %s: refused" % (f, idx, r.get("count") if s == 200 else "?", doc["guard"]["max_docs"]))
            now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            led_doc = {"version": ver, "name": f, "checksum": cks, "status": "started", "started_at": now}
            s, r = c.call("PUT", "/%s/_doc/%s?refresh=true" % (LEDGER, ver), led_doc)
            if s not in (200, 201):
                die(1, "ledger write failed: %s" % s)
            for op in ops:
                path = op["path"]
                if path.startswith("/_plugins/_ism/policies/"):  # an update needs the current seq_no / primary_term
                    s, r = c.call("GET", path)
                    if s == 200:
                        path += "?if_seq_no=%d&if_primary_term=%d" % (r["_seq_no"], r["_primary_term"])
                s, r = c.call(op["method"], path, op.get("body"))
                ign = op.get("ignore_error_types", [])
                if s >= 300 and not (ign and isinstance(r, dict) and r.get("error", {}).get("type") in ign):
                    print("migrate: %s: %s %s -> HTTP %s %s" % (f, op["method"], path, s, json.dumps(r)[:300]), file=sys.stderr)
                    print("migrate: %s is left DIRTY: ops before this one are applied, nothing is rolled back" % f, file=sys.stderr)
                    return 1
            led_doc.update(status="applied", applied_at=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
            s, r = c.call("PUT", "/%s/_doc/%s?refresh=true" % (LEDGER, ver), led_doc)
            if s not in (200, 201):
                die(1, "ledger update failed: %s" % s)
            print("applied %s" % f)
    finally:
        c.call("DELETE", "/%s/_doc/_lock?refresh=true" % LEDGER)
    return code


if __name__ == "__main__":
    sys.exit(main())
