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
ANAME = r"app-[a-z0-9][a-z0-9_-]{0,60}"
# The ALLOWLIST: every operation kind this runner supports, as (kind, METHOD, path regex over the PARSED path). Anything else is refused
# before the cluster is touched: _close, _delete_by_query, _update_by_query, _forcemerge, snapshot delete, security API calls,
# _cluster/settings writes, wildcard / comma / _all index names, percent-encoded or double-slash or trailing-slash spellings.
KINDS = [
    ("component_template", "PUT", r"^/_component_template/%s$" % NAME),
    ("index_template", "PUT", r"^/_index_template/%s$" % NAME),
    ("ism_policy", "PUT", r"^/_plugins/_ism/policies/%s$" % NAME),
    ("create_index", "PUT", r"^/%s$" % ANAME),
    ("aliases", "POST", r"^/_aliases$"),
    ("add_mapping", "PUT", r"^/%s/_mapping$" % ANAME),
    ("update_settings", "PUT", r"^/%s/_settings$" % ANAME),
    ("reindex", "POST", r"^/_reindex$"),
    ("snapshot_repo", "PUT", r"^/_snapshot/%s$" % NAME),
    ("delete_index", "DELETE", r"^/%s$" % ANAME),
]
SETTINGS_OK = {"index.refresh_interval", "index.number_of_replicas", "index.search.slowlog.threshold.query.warn",
               "index.search.slowlog.threshold.query.info", "index.search.slowlog.threshold.fetch.warn"}
FILE_RE = re.compile(r"^(\d{4})_([a-z][a-z0-9_]*)\.json$")
DUR = {"m": 60, "h": 3600, "d": 86400}


def flat(d, pre=""):
    out = {}
    for k, v in d.items():
        if isinstance(v, dict) and v:
            out.update(flat(v, pre + k + "."))
        else:
            out[pre + k] = v
    return out


def norm_path(p):
    """Refuse (fail closed) every spelling that a matcher and the server might read differently."""
    if not isinstance(p, str) or not p.startswith("/") or len(p) > 200:
        die(2, "path %r is not a plain absolute path" % (p,))
    if re.search(r"[%?#\\\s\x00-\x1f,*]|//|/\.{1,2}(/|$)", p) or (len(p) > 1 and p.endswith("/")) or "_all" in p.split("/"):
        die(2, "path %r: percent-encoding, query strings, double or trailing slashes, dot segments, commas, wildcards and _all are refused" % p)
    return p


def classify(name, op):
    m, p = op["method"], norm_path(op["path"])
    if m != m.upper() or m not in ("PUT", "POST", "DELETE"):
        die(2, "%s: method %r must be an exact upper-case PUT, POST or DELETE" % (name, m))
    for kind, km, rx in KINDS:
        if m == km and re.match(rx, p):
            return kind
    die(2, "%s: %s %s is not an allowed migration operation" % (name, m, p))


def check_body(name, kind, op, doc):
    b = op.get("body")
    if kind != "delete_index" and not isinstance(b, dict):
        die(2, "%s: %s needs an object body" % (name, kind))
    bad = lambda why: die(2, "%s: %s: %s" % (name, kind, why))
    if op.get("ignore_error_types", ["resource_already_exists_exception"]) != ["resource_already_exists_exception"]:
        bad("ignore_error_types may only name resource_already_exists_exception")
    if kind == "create_index":
        if set(b) - {"aliases"} or any(set(v or {}) - {"is_write_index"} for v in (b.get("aliases") or {}).values()):
            bad("an index create may carry only aliases (settings and mappings come from the template)")
    elif kind == "aliases":
        if set(b) != {"actions"}:
            bad("only {actions: [...]}")
        for act in b["actions"]:
            if list(act) not in (["add"], ["remove"]):
                bad("only add / remove actions (remove_index would delete an index)")
            kk, v = next(iter(act.items()))
            if set(v) - {"index", "alias", "is_write_index"} or not re.fullmatch(r"app-[a-z0-9][a-z0-9_-]*", str(v.get("alias", ""))):
                bad("add/remove take index, alias (app-*), is_write_index only")
            if not re.fullmatch(r"app-[a-z0-9][a-z0-9_-]*" + (r"\*?" if kk == "add" else ""), str(v.get("index", ""))):
                bad("index must be an app-* name (a trailing * only on add)")
    elif kind == "add_mapping":
        if set(b) != {"properties"}:
            bad("only {properties: {...}}: dynamic and other mapping keys are not changed here")
        def walk(props):
            for f, d in props.items():
                if not isinstance(d, dict) or ("type" not in d and "properties" not in d) or d.get("dynamic", "strict") != "strict":
                    bad("field %s needs an explicit type (objects: dynamic strict)" % f)
                if "properties" in d:
                    walk(d["properties"])
        walk(b["properties"])
    elif kind == "update_settings":
        fl = flat(b)
        if not fl or set(fl) - SETTINGS_OK:
            bad("setting key(s) %s are not allowlisted" % sorted(set(fl) - SETTINGS_OK))
    elif kind == "reindex":
        s, d = b.get("source"), b.get("dest")
        if set(b) != {"source", "dest"} or not isinstance(s, dict) or not isinstance(d, dict) or set(s) != {"index"} or set(d) != {"index"}:
            bad("only {source: {index}, dest: {index}}: a remote or query source is refused")
        if not (isinstance(s["index"], str) and isinstance(d["index"], str) and re.fullmatch(ANAME, s["index"]) and re.fullmatch(ANAME, d["index"]) and s["index"] != d["index"]):
            bad("source and dest must be two distinct concrete app-* indices")
    elif kind == "component_template":
        if set(b) - {"template", "_meta", "version"} or set(b.get("template", {})) - {"settings", "mappings"}:
            bad("only template.settings / template.mappings")
        if "mappings" in b.get("template", {}) and b["template"]["mappings"].get("dynamic") != "strict":
            bad("template mappings must be dynamic strict")
    elif kind == "index_template":
        if set(b) - {"index_patterns", "composed_of", "priority", "template", "_meta", "version"} or "data_stream" in b:
            bad("keys outside index_patterns, composed_of, priority, template, _meta, version")
        if not b.get("index_patterns") or any(not re.fullmatch(r"app-[a-z0-9][a-z0-9_-]*-?\*?", x) for x in b["index_patterns"]):
            bad("index_patterns must be app-* patterns")
    elif kind == "ism_policy":
        if set(b) != {"policy"} or any(not str(x.get("index_patterns", [""])[0]).startswith("app-") for x in b["policy"].get("ism_template", [])):
            bad("only {policy} whose ism_template patterns are app-*")
    elif kind == "snapshot_repo":
        st = b.get("settings", {})
        if b.get("type") != "fs" or set(b) != {"type", "settings"} or set(st) - {"location", "compress", "max_snapshot_bytes_per_sec"} or not str(st.get("location", "")).startswith("/usr/share/opensearch/snapshots/") or ".." in st.get("location", ""):
            bad("only an fs repository under the snapshots path")
    elif kind == "delete_index":
        g = doc.get("guard") or {}
        if doc.get("destructive") is not True or not isinstance(g.get("max_docs"), int) or g["max_docs"] < 0:
            die(5, "%s: DELETE needs destructive:true and guard.max_docs" % name)


def load(unit, path):
    raw = open(path, "rb").read()
    doc = json.loads(raw)
    if not isinstance(doc, dict) or set(doc) - {"description", "ops", "destructive", "guard"} or not isinstance(doc.get("ops"), list) or not doc["ops"]:
        die(2, "%s: not a migration file (keys: description, ops, destructive, guard)" % path)
    h = hashlib.sha256(raw)
    ops = []
    for op in doc["ops"]:
        if not isinstance(op, dict) or set(op) - {"method", "path", "body", "body_file", "ignore_error_types"} or "method" not in op or "path" not in op:
            die(2, "%s: bad op %r" % (path, op))
        if op.get("ignore_error_types", ["resource_already_exists_exception"]) != ["resource_already_exists_exception"]:
            die(2, "%s: ignore_error_types may only name resource_already_exists_exception" % path)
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
        check_body(name, classify(name, op), op, doc)


def dur(x):
    return int(x[:-1]) * DUR[x[-1]] if re.fullmatch(r"\d+[mhd]", str(x)) else None


def lowering(c, kind, op):
    """Return a reason when this op, applied to the LIVE cluster, would destroy or shorten something; None when it only adds."""
    p, b = op["path"], op.get("body") or {}
    if kind == "update_settings":
        s, r = c.call("GET", p.replace("/_settings", "/_settings/index.number_of_replicas?flat_settings=true"))
        cur = next(iter(r.values()))["settings"].get("index.number_of_replicas") if s == 200 and isinstance(r, dict) and r else None
        new = flat(b).get("index.number_of_replicas")
        if new is not None and (cur is None or int(new) < int(cur)):
            return "lowers number_of_replicas"
    if kind == "add_mapping":
        s, r = c.call("GET", p.replace("/_mapping", "/_mapping"))
        if s != 200:
            return "cannot read the current mapping (HTTP %s)" % s
        cur = next(iter(r.values()))["mappings"].get("properties", {})
        def conflict(old, new):
            for f, d in new.items():
                if f in old:
                    if "properties" in d and "properties" in old[f]:
                        x = conflict(old[f]["properties"], d["properties"])
                        if x:
                            return x
                    elif {k: v for k, v in d.items() if k != "properties"} != {k: v for k, v in old[f].items() if k != "properties"}:
                        return "retypes field %s" % f
            return None
        return conflict(cur, b["properties"])
    if kind == "component_template":
        s, r = c.call("GET", p)
        if s == 200:
            old = r["component_templates"][0]["component_template"]["template"]
            new = b.get("template", {})
            def lost(o, n):
                for f, d in o.items():
                    if f not in n:
                        return "drops field %s" % f
                    if "properties" in d and "properties" in n[f]:
                        x = lost(d["properties"], n[f]["properties"])
                        if x:
                            return x
                    elif {k: v for k, v in d.items() if k != "properties"} != {k: v for k, v in n[f].items() if k != "properties"}:
                        return "retypes field %s" % f
                return None
            x = lost(old.get("mappings", {}).get("properties", {}), new.get("mappings", {}).get("properties", {}))
            if x:
                return x
            fo, fn = flat(old.get("settings", {})), flat(new.get("settings", {}))
            for k in ("index.number_of_replicas", "index.auto_expand_replicas"):
                if k in fo and (k not in fn or str(fn[k]) < str(fo[k])):
                    return "lowers or drops %s" % k
    if kind == "ism_policy":
        s, r = c.call("GET", p)
        if s == 200:
            def ret(pol):
                return [dur(t.get("conditions", {}).get("min_index_age")) for st in pol["states"] for t in st.get("transitions", []) if st.get("name") == "delete" or t.get("state_name") == "delete"]
            o, n = ret(r["policy"]), ret(b["policy"])
            if any(x is not None for x in o) and (not n or min(x or 0 for x in n) < min(x or 0 for x in o)):
                return "shortens retention"
    if kind == "reindex":
        s, r = c.call("GET", "/" + b["dest"]["index"])
        if s == 200:
            return "the destination index exists"
    return None


def die(code, msg):
    print("migrate: " + msg, file=sys.stderr)
    sys.exit(code)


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
            for op in ops:  # classify against the LIVE cluster BEFORE the ledger says `started`: a refusal leaves nothing dirty
                kind = classify(f, op)
                why = "deletes an index" if kind == "delete_index" else lowering(c, kind, op)
                if why:
                    g = doc.get("guard") or {}
                    if doc.get("destructive") is not True or not a.destructive or not isinstance(g.get("max_docs"), int):
                        die(5, "%s: %s %s %s: only a file with destructive:true and guard.max_docs, run with --destructive, may do that" % (f, op["method"], op["path"], why))
                    tgt = g.get("index") or op["path"].split("?")[0].strip("/").split("/")[0]
                    if kind in ("reindex",):
                        tgt = op["body"]["dest"]["index"]
                    s2, r2 = c.call("GET", "/%s/_count" % tgt)
                    if s2 == 200 and r2["count"] > g["max_docs"]:
                        die(5, "%s: %s holds %s documents, guard.max_docs is %s: refused" % (f, tgt, r2["count"], g["max_docs"]))
                    if s2 not in (200, 404):
                        die(5, "%s: cannot count %s (HTTP %s): refused" % (f, tgt, s2))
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
