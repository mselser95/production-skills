#!/usr/bin/env python3
"""query_check.py ROOT [--negative] - static plan gate: every hot query in queries/*.cql must, read against the schema the
migrations build (cqlclass.build_model, the same classifier), hit ONE partition: full partition key bound by `=` (or a
literal IN of at most 5), clustering restrictions a key prefix (equalities, then one range), no ALLOW FILTERING, a LIMIT
<= 1000, ORDER BY a clustering prefix, no bare `*`, a non-key condition only through a declared low-cardinality secondary index AND
with the full partition key, and a declared consistency of LOCAL_QUORUM or QUORUM. gates/negative/*.cql must each be REFUSED with
the named `-- expect:` fragment (a gate that cannot say no is not a gate). The live script confirms the same by tracing."""
import json, os, re, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bootstrap"))
import cqlclass as q

CL_OK = {"LOCAL_QUORUM", "QUORUM"}

def header(text):
    h = {}
    for ln in text.splitlines():
        m = re.match(r"^--\s*([a-z-]+):\s*(.*)$", ln)
        if m:
            h[m.group(1)] = m.group(2).strip()
    return h

def analyse(text, model, idx):
    """-> list of problems (empty = ok). The `[tag]` in each message is what the negative fixtures name."""
    bad = []
    h = header(text)
    if h.get("consistency") not in CL_OK:
        bad.append("[consistency] declared %r, need one of %s" % (h.get("consistency"), sorted(CL_OK)))
    try:
        ss = q.statements(text)
    except q.Refuse as e:
        return bad + ["[parse] %s" % e]
    if len(ss) != 1:
        return bad + ["[parse] exactly one statement per file"]
    toks = ss[0][0]
    c = q.Cur(toks)
    try:
        c.eat("select")
        if c.peek() == "*":
            raise q.Refuse("[star] select names its columns")
        sel = [c.ident()]
        while c.opt(","):
            sel.append(c.ident())
        c.eat("from")
        ks, t = q.qname(c, {"app"})
        if t not in model:
            raise q.Refuse("[table] %s is not created by any migration" % t)
        m = model[t]
        conds, order, limit, filtering = [], [], None, False
        if c.opt("where"):
            while True:
                col = c.ident()
                if col not in m["cols"]:
                    raise q.Refuse("[column] %s.%s does not exist" % (t, col))
                if c.opt("in"):
                    if c.peek() != "(":
                        raise q.Refuse("[unbounded_in] IN needs a literal list of at most 5 values, never a single bind marker")
                    c.eat("("); n = 1
                    c.i += 1
                    while c.opt(","):
                        n += 1; c.i += 1
                    c.eat(")")
                    if n > 5:
                        raise q.Refuse("[unbounded_in] IN list of %d values" % n)
                    conds.append((col, "in"))
                else:
                    op = c.peek()
                    if op not in ("=", ">", "<"):
                        raise q.Refuse("[where] unsupported operator %r" % op)
                    c.i += 1
                    if op in (">", "<") and c.peek() == "=":
                        c.i += 1
                    c.i += 1   # the value: a bind marker or a literal
                    conds.append((col, "eq" if op == "=" else "range"))
                if not c.opt("and"):
                    break
        if c.opt("order", "by"):
            while True:
                order.append(c.ident())
                if c.peek() in ("asc", "desc"):
                    c.i += 1
                if not c.opt(","):
                    break
        if c.opt("limit"):
            limit = c.num()
        if c.opt("allow", "filtering"):
            filtering = True
        c.end()
    except q.Refuse as e:
        msg = str(e)
        return bad + [msg if msg.startswith("[") else "[parse] " + msg]
    if filtering:
        bad.append("[allow_filtering] ALLOW FILTERING is refused (and allow_filtering_enabled is false on the server)")
    if limit is None or limit > 1000:
        bad.append("[limit] a LIMIT of at most 1000 is required (got %r)" % limit)
    eq = {c_ for c_, k in conds if k == "eq"}
    ins = {c_ for c_, k in conds if k == "in"}
    missing = [p for p in m["pk"] if p not in eq and p not in ins]
    key_cols = set(m["pk"]) | set(m["ck"])
    nonkey = [c_ for c_, _ in conds if c_ not in key_cols]
    if missing:
        bad.append("[partition_key] partition key column(s) %s not bound by = (a one-partition read needs all of %s)" % (missing, m["pk"]))
        if nonkey and not [p for p in m["pk"] if p in eq]:
            bad.append("[index_without_partition] a condition on a non-key column without the partition key is a cluster-wide index scan")
    ckconds = [(c_, k) for c_, k in conds if c_ in m["ck"]]
    ranged = False
    for ccol in m["ck"]:
        k = dict(ckconds).get(ccol)
        if k is None:
            ranged = True
            continue
        if ranged:
            bad.append("[clustering] %s is restricted after a gap or a range: clustering restrictions must be a key prefix" % ccol)
        if k != "eq":
            ranged = True
    for col in nonkey:
        ix = [i for i in m["indexes"] if i["col"] == col]
        if not ix:
            bad.append("[unindexed] condition on %s.%s needs an index (and would need ALLOW FILTERING)" % (t, col))
            continue
        decl = [d for d in idx if d["table"] == t and d["column"] == col]
        if not decl or decl[0].get("cardinality") != "low":
            bad.append("[high_cardinality_index] index on %s.%s is not declared low cardinality in schemas/indexes.json" % (t, col))
    if order:
        want = m["ck"][:len(order)]
        if order != want:
            bad.append("[order_by] ORDER BY %s must be a prefix of the clustering columns %s" % (order, m["ck"]))
    n_q = sum(1 for x in toks if x[1] == "?")
    binds = [b for b in re.split(r",\s*(?=(?:[^']*'[^']*')*[^']*$)", h.get("bind", "")) if b.strip()]
    if n_q != len(binds):
        bad.append("[bind] %d markers but %d `-- bind:` literals" % (n_q, len(binds)))
    return bad

def run(root, negative_only=False, out=print):
    model = q.build_model(os.path.join(root, "migrations"))
    idx = json.load(open(os.path.join(root, "schemas", "indexes.json")))["indexes"]
    for ix in idx:
        if not any(i["col"] == ix["column"] for i in model.get(ix["table"], {}).get("indexes", [])):
            out("FAIL index declared in schemas/indexes.json but not created by a migration: %s.%s" % (ix["table"], ix["column"])); return 1
    for t, m in model.items():
        for i in m["indexes"]:
            if not any(d["table"] == t and d["column"] == i["col"] for d in idx):
                out("FAIL index %s on %s.%s is not declared in schemas/indexes.json (state its cardinality)" % (i["name"], t, i["col"])); return 1
    rc = 0
    qd = os.path.join(root, "queries")
    if not negative_only:
        names = sorted(f for f in os.listdir(qd) if f.endswith(".cql"))
        if not names:
            out("FAIL queries/ holds no query"); return 1
        for f in names:
            bad = analyse(open(os.path.join(qd, f), encoding="utf-8").read(), model, idx)
            if bad:
                rc = 1
                for b in bad:
                    out("FAIL %s: %s" % (f, b))
            else:
                out("ok %s" % f)
    nd = os.path.join(root, "gates", "negative")
    for f in sorted(os.listdir(nd)):
        text = open(os.path.join(nd, f), encoding="utf-8").read()
        want = header(text).get("expect", "")
        bad = analyse(text, model, idx)
        if not want or not any("[" + want in b for b in bad):
            rc = 1
            out("FAIL negative %s: expected a refusal tagged [%s*], got %s" % (f, want, bad or "nothing (the gate cannot say no)"))
        else:
            out("ok negative %s refused" % f)
    return rc

if __name__ == "__main__":
    sys.exit(run(sys.argv[1], "--negative" in sys.argv[2:]))
