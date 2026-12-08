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
Destructive-lane operations (delete an index, remove an alias or move the write index, replace a template or policy so that it drops/retypes a field,
lowers replicas or shortens retention, a reindex onto an existing index) need: the file says destructive:true with guard {index, max_docs} where
guard.index EQUALS the object the operation touches, the run has --destructive --expect-docs N, and the live count of that object (HTTP 200 only; a 404
or any other status is a refusal) is <= min(max_docs, N). The classifier is bootstrap/classify.py, shared with scripts/opensearch-check.sh.
Exit codes: 0 ok, 1 an op failed (or a 2xx whose body reports a failure, or the cluster did not answer, or a classification read was not 200/404),
2 usage/validation (every refused file, directory entry, JSON shape), 3 lock held, 4 checksum drift or ledger/directory mismatch, 5 destructive refused, 6 dirty.
The runner and scripts/opensearch-check.sh call the SAME list_files, load and validate (this file) with the same bootstrap/classify.py and conf/migration-limits.json.
"""
import argparse
import hashlib
import json
import os
import re
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osclient import Client  # noqa: E402
import classify as K  # noqa: E402

LEDGER = "os_migrations"
FILE_RE = re.compile(r"([0-9]{4})_([a-z][a-z0-9_]*)\.json")  # ASCII digits only, matched WHOLE (no trailing newline)


def die(code, msg):
    print("migrate: " + msg, file=sys.stderr)
    sys.exit(code)


def list_files(mdir, prefix=""):
    """The migration files of a directory, in order. The runner and scripts/opensearch-check.sh BOTH call this: nothing in the directory is ignored
    (a misspelt file would never run), nothing is a directory / symlink / special file, the numbers are contiguous from 0001, and the set is not empty."""
    if not os.path.isdir(mdir):
        die(2, "%s is not a directory" % mdir)
    names = sorted(os.listdir(mdir))
    files = [n for n in names if n != "README.md"]
    for n in files:
        p = os.path.join(mdir, n)
        if not FILE_RE.fullmatch(n):
            die(2, "stray entry %r in the migrations directory: only NNNN_snake.json (ASCII digits, lower-case .json) and README.md may sit there" % n)
        if os.path.islink(p) or not os.path.isfile(p):
            die(2, "%s is not a regular file (a directory, a symlink or a special file)" % n)
    if not files:
        die(2, "no migration files in %s: an empty or mistyped directory is a refusal, never a successful run" % mdir)
    for i, f in enumerate(files, 1):
        if int(FILE_RE.fullmatch(f).group(1)) != i:
            die(2, "%s%s: numbers must be contiguous from 0001 (NNNN_snake.json; this one sits at position %d)" % (prefix, f, i))
    return files


def load(unit, path):
    try:
        return _load(unit, path)
    except SystemExit:
        raise
    except Exception as e:  # an unreadable or malformed file is a refusal naming it (exit 2), never a traceback
        die(2, "%s: cannot load (%s: %s)" % (path, type(e).__name__, str(e)[:120]))


def _load(unit, path):
    raw = open(path, "rb").read()
    try:
        doc = K.strict_loads(raw)
    except K.Refuse as e:
        die(e.code, "%s: %s" % (path, e.msg))
    if not isinstance(doc, dict) or set(doc) - {"description", "ops", "destructive", "guard"} or not isinstance(doc.get("ops"), list) or not doc["ops"]:
        die(2, "%s: not a migration file (keys: description, ops, destructive, guard)" % path)
    if len(doc["ops"]) > K.LIMITS["max_ops"]:
        die(2, "%s: %d ops, the pinned ceiling is %d" % (path, len(doc["ops"]), K.LIMITS["max_ops"]))
    h = hashlib.sha256(raw)
    ops = []
    for op in doc["ops"]:
        if not isinstance(op, dict) or set(op) - {"method", "path", "body", "body_file", "ignore_error_types"} or "method" not in op or "path" not in op:
            die(2, "%s: bad op %r" % (path, op))
        if "body_file" in op:
            if "body" in op or not isinstance(op["body_file"], str):
                die(2, "%s: an op carries ONE of body / body_file, and body_file is a string" % path)
            bf = os.path.realpath(os.path.join(unit, op["body_file"]))
            if not bf.startswith(os.path.realpath(unit) + os.sep) or not bf.endswith(".json") or not os.path.isfile(bf):
                die(2, "%s: body_file %r is not an existing .json file inside the unit directory" % (path, op["body_file"]))
            b = open(bf, "rb").read()
            h.update(b)
            try:
                op = dict(op, body=K.strict_loads(b))
            except K.Refuse as e:
                die(e.code, "%s: %s: %s" % (path, op["body_file"], e.msg))
        ops.append(op)
    return doc, ops, h.hexdigest()


def validate(name, doc, ops, destructive=False):
    """Static classification of every op (the check calls this too). Returns [(kind, object)]."""
    out = []
    try:
        for op in ops:
            kind, obj = K.classify(name, op)
            K.check_body(name, kind, obj, op, doc)
            out.append((kind, obj))
    except K.Refuse as e:
        die(e.code, e.msg)
    except Exception as e:  # a malformed shape is a refusal naming the file, never a traceback
        die(2, "%s: malformed migration (%s: %s)" % (name, type(e).__name__, e))
    return out


class Unreadable(Exception):
    pass


def read(c, path):
    """GET for the live classification. 200 = it exists, 404 = it does not; ANY other status (500, 403, 429, 3xx, a proxy page) is an unknown, and an unknown
    is never read as 'nothing there yet': that would let a replace or a reindex through on a cluster that merely failed to answer."""
    s, r = c.call("GET", path)
    if s not in (200, 404):
        raise Unreadable("GET %s -> HTTP %s" % (path, s))
    return s, r


def answer_problem(s, r):
    """Why a reply is NOT a success (None when it is). HTTP < 300 is necessary, not sufficient: OpenSearch answers 200 with a failure inside the body
    (`acknowledged: false`, `failures: [...]` of a reindex, `errors: true`, `timed_out: true`, `shards_acknowledged: false`), and a proxy answers 200 with HTML."""
    if s >= 300:
        return "HTTP %s" % s
    if not isinstance(r, dict):
        return "the answer is not a JSON object"
    if r.get("acknowledged") is False or r.get("shards_acknowledged") is False:
        return "the answer says it was not acknowledged"
    if r.get("errors") is True or r.get("timed_out") is True or r.get("failures"):
        return "the answer reports errors / failures / a timeout"
    if (r.get("_shards") or {}).get("failed"):
        return "the answer reports failed shards"
    return None


def lowering(c, kind, obj, op, created=()):
    """The destructive-lane reason for THIS op against the LIVE cluster (None when it only adds)."""
    p, b = op["path"], op.get("body") or {}
    why = K.static_destructive(kind, op)
    if why:
        return why
    if kind in ("aliases", "create_index"):  # moving the write index of an existing alias
        acts = [v for a in b.get("actions", []) for k, v in a.items() if k == "add"] if kind == "aliases" else [dict(index=obj, alias=al, **v) for al, v in (b.get("aliases") or {}).items()]
        for v in acts:
            if v.get("is_write_index") is True:
                s, r = read(c, "/_alias/%s" % v["alias"])
                if s == 200 and any(i != v["index"] and (m.get("aliases", {}).get(v["alias"], {}).get("is_write_index") is True) for i, m in r.items()):
                    return "moves the write index of alias %s to %s" % (v["alias"], v["index"])
    if kind == "update_settings":
        s, r = read(c, "/%s/_settings/index.number_of_replicas?flat_settings=true" % obj)
        cur = next(iter(r.values()))["settings"].get("index.number_of_replicas") if s == 200 and isinstance(r, dict) and r else None
        new = K.flat(b).get("index.number_of_replicas")
        if new is not None and (cur is None or int(new) < int(cur)):
            return "lowers number_of_replicas"
    if kind == "add_mapping":
        s, r = read(c, "/%s/_mapping" % obj)
        if s == 404 and obj in created:  # the index is made by an earlier op of this same file
            return None
        if s != 200:
            return "cannot read the current mapping (HTTP %s)" % s
        cur = next(iter(r.values()))["mappings"].get("properties", {})
        def clash(old, new):
            for f, d in new.items():
                if f in old:
                    if "properties" in d and "properties" in old[f]:
                        x = clash(old[f]["properties"], d["properties"])
                        if x:
                            return x
                    elif {k: v for k, v in d.items() if k != "properties"} != {k: v for k, v in old[f].items() if k != "properties"}:
                        return "retypes field %s" % f
            return None
        return clash(cur, b["properties"])
    if kind in ("component_template", "index_template"):
        s, r = read(c, p)
        if s == 200:
            key = "component_templates" if kind == "component_template" else "index_templates"
            old = r[key][0]["component_template" if kind == "component_template" else "index_template"]
            return K.template_loss(old, b)
    if kind == "ism_policy":
        s, r = read(c, p)
        return K.ism_loss(r if s == 200 else None, b)
    if kind == "reindex":
        s, r = read(c, "/" + b["dest"]["index"])
        if s == 200:
            return "the destination index exists"
    return None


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
    ap.add_argument("--expect-docs", type=int, help="the operator's own ceiling for the document count of the guarded object")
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
    files = list_files(mdir)
    plan = []
    for f in files:  # parse and classify EVERYTHING before touching the cluster
        doc, ops, cks = load(unit, os.path.join(mdir, f))
        plan.append((f, doc, ops, cks, validate(f, doc, ops)))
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
    try:
        if a.hold:
            time.sleep(a.hold)
        c.call("POST", "/%s/_refresh" % LEDGER)
        s, r = c.call("POST", "/%s/_search" % LEDGER, {"size": 1000, "track_total_hits": True, "query": {"bool": {"must_not": {"ids": {"values": ["_lock"]}}}}})
        led = {h["_id"]: h["_source"] for h in r["hits"]["hits"]} if s == 200 and isinstance(r, dict) else die(1, "cannot read the ledger: %s" % s)
        if r["hits"]["total"]["value"] > len(led):
            die(1, "the ledger holds %s rows and only %d were read: a partial ledger would re-run applied files" % (r["hits"]["total"]["value"], len(led)))
        planned = {f[:4]: f for f, *_ in plan}
        for ver, row in sorted(led.items()):  # the ledger and the directory must tell ONE story
            if ver not in planned:
                die(4, "ledger version %s (%s) has no file in the directory: an applied migration was deleted or renumbered" % (ver, (row or {}).get("name")))
            if not isinstance(row, dict) or row.get("status") not in ("started", "applied") or row.get("name") != planned[ver]:
                die(4, "ledger row %s does not match its file %s (name %r, status %r): refusing to guess" % (ver, planned[ver], (row or {}).get("name"), (row or {}).get("status")))
        for f, doc, ops, cks, kinds in plan:
            ver = f[:4]
            row = led.get(ver)
            if row and row["status"] == "applied":
                if row["checksum"] != cks:
                    die(4, "%s was applied with a different checksum: applied files are immutable, add a new migration" % f)
                continue
            if row and row["status"] == "started" and not a.retry_dirty:
                die(6, "%s is DIRTY (started, never finished): inspect the cluster, then re-run with --retry-dirty" % f)
            made = set()
            for op, (kind, obj) in zip(ops, kinds):  # classify against the LIVE cluster BEFORE the ledger says `started`
                try:
                    why = "deletes index %s" % obj if kind == "delete_index" else lowering(c, kind, obj, op, made)
                except Unreadable as e:
                    die(1, "%s: cannot classify %s %s: %s; an unanswered read is never taken as 'absent'" % (f, op["method"], op["path"], e))
                except (KeyError, TypeError, ValueError, AttributeError, IndexError, StopIteration) as e:
                    die(2, "%s: cannot classify %s %s against the cluster (%s: %s)" % (f, op["method"], op["path"], type(e).__name__, e))
                if kind == "create_index":
                    made.add(obj)
                if not why:
                    continue
                g = doc.get("guard") or {}
                tgt = K.touched(kind, obj, op)
                if doc.get("destructive") is not True or not a.destructive or not isinstance(g.get("max_docs"), int) or a.expect_docs is None:
                    die(5, "%s: %s %s %s: only a file with destructive:true and guard {index, max_docs}, run with --destructive --expect-docs N, may do that" % (f, op["method"], op["path"], why))
                if g.get("index") != tgt:
                    die(5, "%s: guard.index %r is not the object this operation touches (%s): refused" % (f, g.get("index"), tgt))
                s2, r2 = c.call("GET", "/%s/_count" % tgt)
                if s2 != 200:
                    die(5, "%s: cannot count %s (HTTP %s): a missing or unreadable object is a refusal, not a pass" % (f, tgt, s2))
                if r2["count"] > min(g["max_docs"], a.expect_docs):
                    die(5, "%s: %s holds %s documents, above min(guard.max_docs %s, --expect-docs %s): refused" % (f, tgt, r2["count"], g["max_docs"], a.expect_docs))
            now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            led_doc = {"version": ver, "name": f, "checksum": cks, "status": "started", "started_at": now}
            s, r = c.call("PUT", "/%s/_doc/%s?refresh=true" % (LEDGER, ver), led_doc)
            if s not in (200, 201):
                die(1, "ledger write failed: %s" % s)
            for op in ops:
                path = op["path"]
                if path.startswith("/_plugins/_ism/policies/"):  # an update needs the current seq_no / primary_term
                    try:
                        s, r = read(c, path)
                    except Unreadable as e:
                        print("migrate: %s: %s: left DIRTY, nothing of this op was sent" % (f, e), file=sys.stderr)
                        return 1
                    if s == 200:
                        path += "?if_seq_no=%d&if_primary_term=%d" % (r["_seq_no"], r["_primary_term"])
                s, r = c.call(op["method"], path, op.get("body"))
                ign = op.get("ignore_error_types", [])
                bad = answer_problem(s, r)
                if bad and not (s >= 300 and ign and isinstance(r, dict) and r.get("error", {}).get("type") in ign):
                    if s < 300:
                        print("migrate: %s: %s %s -> HTTP %s but %s" % (f, op["method"], path, s, bad), file=sys.stderr)
                        print("migrate: %s is left DIRTY: a 2xx that reports a failure is a failure" % f, file=sys.stderr)
                        return 1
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
    return 0


def guarded():
    try:
        return main()
    except OSError as e:  # URLError, a timeout, a reset, a TLS failure: the cluster did not answer, so nothing here is known. Exit 1, never a traceback.
        die(1, "the cluster did not answer (%s: %s); if an operation was in flight its outcome is UNKNOWN: read the cluster, then --retry-dirty" % (type(e).__name__, str(e)[:120]))


if __name__ == "__main__":
    sys.exit(guarded())
