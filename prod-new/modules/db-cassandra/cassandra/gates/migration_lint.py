#!/usr/bin/env python3
"""migration_lint.py - a static lint of the CQL migrations (Apache Cassandra 5.0, see image.lock).

  python3 -I gates/migration_lint.py --migrations migrations --indexes schemas/indexes.json
  python3 -I gates/migration_lint.py --rules          # print every rule id, one per line

Paths are relative to the unit (cassandra/), the same in the module tree and in an assembled repo.
Exit 0 clean, 1 findings, 2 lint error (unreadable or undecodable file, unterminated literal or comment, bad index list, bad usage):
an error never reads as "clean". Summary line: `cassandra-migration-lint: N file(s), M finding(s), K suppression(s)`.

It ADDS to bootstrap/cqlclass.py (the runner's allowlist classifier, which stays the authority on what RUNS): every statement is ALSO put through
cqlclass's own parser for the file's lane (normal, or destructive under migrations/destructive/), and a refusal is the finding RUNNER-REFUSES. One source
of truth for "which statement kinds and names are allowed"; this lint cannot be wider than the runner. It adds, on top of that verdict, the reasons.
What it adds: a real tokenizer (a `;` or a keyword inside a literal, a quoted identifier or a comment is never a statement or a rule hit),
a closed world (an unrecognised statement or ALTER form is a finding), the reasons behind the refusals (every finding names a documented or
module-stated hazard), the declared-index allow-list (schemas/indexes.json), and a lane check for migrations/destructive/.

Suppression (scoped, counted): a LINE comment `-- cassandra-lint-allow RULE: reason` (or `//`) inside or directly above ONE statement, or
on the same line as its end, silences RULE on that statement only. An unknown rule, a missing reason, a suppression of a closed-world or
meta rule, and a suppression that silences nothing are findings themselves. There is no file-wide or global switch.
"""
import importlib.util
import json
import os
import sys

SUPPRESSIBLE = (
    "DESTRUCTIVE-OUTSIDE-LANE", "ALTER-COLUMN-TYPE", "RENAME-NON-KEY-COLUMN", "INDEX-NOT-DECLARED", "CUSTOM-INDEX",
    "MATERIALIZED-VIEW", "NOT-IDEMPOTENT", "DATA-IN-MIGRATION", "ALLOW-FILTERING", "USING-TIMESTAMP",
    "KEYSPACE-SIMPLESTRATEGY", "KEYSPACE-RF-BELOW-PRODUCTION", "KEYSPACE-DURABLE-WRITES-OFF", "GC-GRACE-LOW", "COMPACTION-REPLACED",
)
# closed-world and meta rules: not suppressible (a suppression would defeat the point of the closed world)
FIXED = (
    "RUNNER-REFUSES", "UNRECOGNISED-STATEMENT", "UNRECOGNISED-ALTER", "UNTERMINATED-STATEMENT", "EMPTY-MIGRATION",
    "UNUSED-SUPPRESSION", "UNKNOWN-SUPPRESSION", "BAD-SUPPRESSION",
)
RULES = SUPPRESSIBLE + FIXED
PREFIX = "cassandra-lint-allow"
PRODUCTION_RF = 3        # README "Going to 3+ nodes": replication factor 3 per datacenter
GC_GRACE_FLOOR = 3600    # the same floor scripts/cassandra-check.sh holds for gc_grace_seconds (3600..864000)


class LintError(Exception):
    pass


def load_cqlclass():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bootstrap", "cqlclass.py")
    sys.dont_write_bytecode = True   # a lint never writes into the unit's tree (the tree check is a closed listing)
    try:
        spec = importlib.util.spec_from_file_location("cqlclass", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod
    except Exception as e:
        raise LintError("cannot load the runner's classifier %s: %s" % (path, e))


def runner_verdict(cq, text, lane):
    """-> [(line, reason)]: the statements bootstrap/cqlclass.py refuses in this lane (a file the tokenizer refuses: one entry, line 1)."""
    try:
        stmts = cq.statements(text)
    except cq.Refuse as e:
        return [(1, str(e))]
    out = []
    for toks, _src in stmts:
        try:
            cq.PARSERS[lane](toks)
        except cq.Refuse as e:
            out.append((text.count("\n", 0, toks[0][2]) + 1, str(e)))
    return out


def read_uint(toks, i, allow_str=False):
    """a plain unsigned integer at i -> (int, next index); anything else (a sign, a fraction, a word, a string unless allowed,
    non-digits, nothing) -> (None, next index). A negative or unparseable value is never read as "not low"."""
    j = i
    if j < len(toks) and toks[j][0] == "p" and toks[j][1] in "+-":
        return None, j + 1
    if j < len(toks) and toks[j][0] == "num" and toks[j][1].isdigit():
        return int(toks[j][1]), j + 1
    if allow_str and j < len(toks) and toks[j][0] == "str" and toks[j][1].isascii() and toks[j][1].isdigit():
        return int(toks[j][1]), j + 1
    return None, j + (1 if j < len(toks) else 0)


def _isident0(c):
    return c.isalpha() and c.isascii() or c == "_"


def _isident(c):
    return c.isascii() and (c.isalnum() or c == "_")


def tokenize(text):
    """-> (tokens, comments). token = (kind, value, line); kind in word|qid|str|num|p. Words are lower-cased.
    comment = (line, style, text) with style in line|block. Unterminated literal / comment -> LintError."""
    toks, comments = [], []
    i, n, line = 0, len(text), 1
    while i < n:
        c = text[i]
        if c == "\n":
            line += 1
            i += 1
        elif c in " \t\r\f\v":
            i += 1
        elif text.startswith("--", i) or text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            comments.append((line, "line", text[i + 2:j]))
            i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            if j < 0:
                raise LintError("unterminated /* comment starting at line %d" % line)
            comments.append((line, "block", text[i + 2:j]))
            line += text.count("\n", i, j + 2)
            i = j + 2
        elif c == "'" or c == '"':
            j, buf = i + 1, []
            while True:
                k = text.find(c, j)
                if k < 0:
                    raise LintError("unterminated %s literal starting at line %d" % ("string" if c == "'" else "quoted identifier", line))
                buf.append(text[j:k])
                if text.startswith(c, k + 1):      # doubled quote = one quote inside
                    buf.append(c)
                    j = k + 2
                    continue
                j = k + 1
                break
            toks.append(("str" if c == "'" else "qid", "".join(buf), line))
            line += text.count("\n", i, j)
            i = j
        elif text.startswith("$$", i):
            j = text.find("$$", i + 2)
            if j < 0:
                raise LintError("unterminated $$ literal starting at line %d" % line)
            toks.append(("str", text[i + 2:j], line))
            line += text.count("\n", i, j + 2)
            i = j + 2
        elif c.isascii() and c.isdigit():
            j = i + 1
            while j < n and text[j].isascii() and text[j].isdigit():
                j += 1
            if j + 1 < n and text[j] == "." and text[j + 1].isascii() and text[j + 1].isdigit():
                j += 1
                while j < n and text[j].isascii() and text[j].isdigit():
                    j += 1
            toks.append(("num", text[i:j], line))
            i = j
        elif _isident0(c):
            j = i + 1
            while j < n and _isident(text[j]):
                j += 1
            toks.append(("word", text[i:j].lower(), line))
            i = j
        else:
            toks.append(("p", c, line))
            i += 1
    return toks, comments


def split_statements(toks):
    """-> (statements, leftover). A statement is a token list WITHOUT its closing ';'. BEGIN ... BATCH ... APPLY BATCH is ONE statement."""
    out, cur, in_batch = [], [], False
    for t in toks:
        if not cur and t[0] == "word" and t[1] == "begin":
            in_batch = True
        if t[0] == "p" and t[1] == ";":
            if in_batch and not (len(cur) >= 2 and cur[-2][1:2] == ("apply",) and cur[-1][1:2] == ("batch",)):
                cur.append(t)
                continue
            if cur:
                out.append(cur)
            cur, in_batch = [], False
        else:
            cur.append(t)
    return out, cur


def W(toks, i):
    return toks[i][1] if 0 <= i < len(toks) and toks[i][0] == "word" else None


def seq(toks, i, *words):
    return all(W(toks, i + k) == w for k, w in enumerate(words))


def name_at(toks, i):
    """a (possibly keyspace-qualified) name at i -> (table name, next index) or (None, i). Quoted names keep their case."""
    def one(j):
        if j < len(toks) and toks[j][0] in ("word", "qid"):
            return toks[j][1], j + 1
        return None, j
    a, j = one(i)
    if a is None:
        return None, i
    if j < len(toks) and toks[j][:2] == ("p", "."):
        b, k = one(j + 1)
        if b is None:
            return None, i
        return b, k
    return a, j


def parse_create_table(toks, i):
    """tokens after `CREATE TABLE [IF NOT EXISTS]` at i -> (table, pk-set-or-None, index of '(' ) or None."""
    name, j = name_at(toks, i)
    if name is None or j >= len(toks) or toks[j][:2] != ("p", "("):
        return None
    # split the column list at top-level commas (parentheses and <> nest)
    depth, items, cur, k = 0, [], [], j
    while k < len(toks):
        t = toks[k]
        if t[0] == "p" and t[1] in "(<":
            depth += 1
            if depth > 1 or t[1] == "<":
                cur.append(t)
        elif t[0] == "p" and t[1] in ")>":
            depth -= 1
            if depth >= 1:
                cur.append(t)
            if depth == 0:
                break
        elif t[0] == "p" and t[1] == "," and depth == 1:
            items.append(cur)
            cur = []
        else:
            cur.append(t)
        k += 1
    if depth != 0:
        return name, None
    items.append(cur)
    pk = None
    for it in items:
        if seq(it, 0, "primary", "key") and len(it) > 3 and it[2][:2] == ("p", "("):
            body = [t for t in it[3:-1]]
            ids = [t[1] for t in body if t[0] in ("word", "qid")]
            pk = set(ids) if ids else None
        elif it and it[0][0] in ("word", "qid") and any(seq(it, x, "primary", "key") for x in range(1, len(it))):
            pk = {it[0][1]}
    return name, pk


def lint_statement(toks, ctx):
    """-> list of (rule, message). ctx: lane, tables, declared."""
    f = []
    w0, w1, w2 = W(toks, 0), W(toks, 1), W(toks, 2)
    lane = ctx["lane"]

    def add(rule, msg):
        f.append((rule, msg))

    def lane_check(what):
        if lane != "destructive":
            add("DESTRUCTIVE-OUTSIDE-LANE", "%s loses data or changes live behaviour: it belongs in migrations/destructive/ and runs only through migrate.sh --destructive (README, Migrations)" % what)

    def guard(i, *words, what):
        if not seq(toks, i, *words):
            add("NOT-IDEMPOTENT", "%s without %s: migrate.sh never re-runs a failed file (it stays `started`) and an operator repairs it by hand, possibly by replaying the file; a guarded statement replays safely (CQL 5.0 DDL, CREATE/ALTER/DROP TABLE: an existing/missing object is an error unless IF [NOT] EXISTS)" % (what, " ".join(x.upper() for x in words)))
            return False
        return True

    # scan hazards that can sit in any statement
    for i in range(len(toks)):
        if seq(toks, i, "allow", "filtering"):
            add("ALLOW-FILTERING", "ALLOW FILTERING runs a full scan with unpredictable cost (CQL 5.0 DML, SELECT: ALLOW FILTERING); the module's guardrail allow_filtering_enabled is false")
            break
    for i in range(len(toks)):
        if W(toks, i) == "using":
            j = i + 1
            while j < len(toks):
                if W(toks, j) == "timestamp":
                    add("USING-TIMESTAMP", "USING TIMESTAMP overrides the write time: operations of one batch may apply in a different order and a wrong value shadows later writes (CQL 5.0 DML, BATCH/USING TIMESTAMP); a schema migration never needs it")
                    break
                if W(toks, j) == "ttl":
                    j += 2
                    if W(toks, j) == "and":
                        j += 1
                        continue
                break

    def gc_and_compaction(alter):
        for i in range(len(toks)):
            if W(toks, i) == "gc_grace_seconds" and toks[i + 1:i + 2] and toks[i + 1][:2] == ("p", "="):   # `name =` is the option; a bare column named so is not
                v, _ = read_uint(toks, i + 2)
                if v is None:
                    add("GC-GRACE-LOW", "gc_grace_seconds has no plain non-negative integer value (a sign, a fraction, a word or nothing): it cannot be shown to be at or above the floor %d" % GC_GRACE_FLOOR)
                elif v < GC_GRACE_FLOOR:
                    add("GC-GRACE-LOW", "gc_grace_seconds = %d is below the floor %d: tombstones are purged before a repair cycle can propagate them and deleted data returns (README, Going to 3+ nodes: repair within gc_grace_seconds; the check holds the same floor)" % (v, GC_GRACE_FLOOR))
            if alter and W(toks, i) == "compaction" and toks[i + 1:i + 2] and toks[i + 1][:2] == ("p", "="):
                add("COMPACTION-REPLACED", "ALTER TABLE ... WITH compaction replaces ALL previous compaction sub-options and re-compacts the table (CQL 5.0 DDL, ALTER TABLE: \"setting any compaction sub-options will erase ALL previous compaction options\")")

    def keyspace_options(j, require):
        """-> None, or a reason the replication clause cannot be read (the caller refuses the statement: closed world)."""
        rep = None
        for i in range(j, len(toks) - 2):
            if W(toks, i) == "replication" and toks[i + 1][:2] == ("p", "=") and toks[i + 2][:2] == ("p", "{"):
                rep = i + 3
                break
        if rep is None and require:
            return "no replication map"
        if rep is not None:
            pairs, k = [], rep
            while True:
                if not (k + 2 < len(toks) and toks[k][0] == "str" and toks[k + 1][:2] == ("p", ":")):
                    return "replication map entry is not 'key': value"
                key, k = toks[k][1], k + 2
                if k < len(toks) and toks[k][0] == "p" and toks[k][1] in "+-":   # a signed number is read as an invalid value, then judged below
                    val, k = None, k + 2
                elif k < len(toks) and toks[k][0] in ("str", "num"):
                    val, k = toks[k][1], k + 1
                    if toks[k - 1][0] == "num" and not val.isdigit():
                        val = None
                else:
                    return "replication map value for %r is neither a string nor a number" % key
                pairs.append((key, val))
                if k < len(toks) and toks[k][:2] == ("p", ","):
                    k += 1
                    continue
                if k < len(toks) and toks[k][:2] == ("p", "}"):
                    break
                return "replication map is not closed"
            keys = [x[0] for x in pairs]
            if len(set(keys)) != len(keys) or "class" not in keys:
                return "replication map needs exactly one 'class' and no repeated key"
            cls = [x[1] for x in pairs if x[0] == "class"][0]
            cls = (cls or "").lower()
            if cls.endswith("simplestrategy"):
                add("KEYSPACE-SIMPLESTRATEGY", "SimpleStrategy ignores datacenter layout and \"is generally not a wise choice for production\" (CQL 5.0 DDL, CREATE KEYSPACE, SimpleStrategy); the module disables it by guardrail (simplestrategy_enabled=false)")
            elif not cls.endswith("networktopologystrategy"):
                return "replication class %r is neither SimpleStrategy nor NetworkTopologyStrategy" % cls
            rfs = [x for x in pairs if x[0] != "class"]
            if not rfs:
                add("KEYSPACE-RF-BELOW-PRODUCTION", "the replication map names no replication factor: it cannot be shown to reach the production stance of %d per datacenter (README, Going to 3+ nodes)" % PRODUCTION_RF)
            for key, val in rfs:
                n = int(val) if val is not None and val.isascii() and val.isdigit() else None
                if n is None:
                    add("KEYSPACE-RF-BELOW-PRODUCTION", "replication factor for %r is not a plain non-negative integer (a sign, a fraction, a word): it cannot be shown to reach the production stance of %d per datacenter" % (key, PRODUCTION_RF))
                elif n < PRODUCTION_RF:
                    add("KEYSPACE-RF-BELOW-PRODUCTION", "replication factor %d for %r is below the production stance of %d per datacenter (README, Going to 3+ nodes)" % (n, key, PRODUCTION_RF))
        for i in range(j, len(toks) - 2):
            if W(toks, i) == "durable_writes" and toks[i + 1][:2] == ("p", "="):
                if W(toks, i + 2) != "true":
                    add("KEYSPACE-DURABLE-WRITES-OFF", "durable_writes is not `true` (false skips the commit log: a crash loses acknowledged writes; CQL 5.0 DDL, CREATE KEYSPACE: \"disable this option at your own risk!\")")
        return None

    if w0 == "create":
        if w1 == "table":
            i = 2
            has_g = seq(toks, i, "if", "not", "exists")
            guard(i, "if", "not", "exists", what="CREATE TABLE")
            r = parse_create_table(toks, i + (3 if has_g else 0))
            if r is None:
                return [("UNRECOGNISED-STATEMENT", "CREATE TABLE shape not recognised (name, parenthesised column list)")]
            ctx["tables"][r[0]] = r[1]
            gc_and_compaction(False)
        elif w1 == "index" or (w1 == "custom" and w2 == "index"):
            i = 3 if w1 == "custom" else 2
            custom = w1 == "custom"
            if seq(toks, i, "if", "not", "exists"):
                i += 3
            else:
                guard(i, "if", "not", "exists", what="CREATE INDEX")
            if W(toks, i) != "on" and toks[i:i + 1] and toks[i][0] in ("word", "qid"):
                i += 1
            if W(toks, i) != "on":
                return [("UNRECOGNISED-STATEMENT", "CREATE INDEX shape not recognised (expected ... ON table (column))")]
            tbl, j = name_at(toks, i + 1)
            if tbl is None or j >= len(toks) or toks[j][:2] != ("p", "("):
                return [("UNRECOGNISED-STATEMENT", "CREATE INDEX shape not recognised (expected ... ON table (column))")]
            close = j + 1
            while close < len(toks) and toks[close][:2] != ("p", ")"):
                close += 1
            inner = toks[j + 1:close]
            if any(t[1] == "using" for t in toks[close:]) or custom:
                add("CUSTOM-INDEX", "a custom (SASI/SAI/class-backed) index: the module's guardrail sasi_indexes_enabled is false and no custom index is declared in schemas/indexes.json")
            if len(inner) == 1 and inner[0][0] in ("word", "qid"):
                if (tbl.lower(), inner[0][1].lower()) not in ctx["declared"]:
                    add("INDEX-NOT-DECLARED", "secondary index on %s(%s) is not declared in schemas/indexes.json: a 2i is a local index (a query without the partition key fans out to every node; CQL 5.0 Indexing concepts: \"only recommended when used in conjunction with a partition key\"), so each one is a reviewed decision" % (tbl, inner[0][1]))
            else:
                add("INDEX-NOT-DECLARED", "an index on a collection form (KEYS/VALUES/ENTRIES/FULL) or several columns cannot be declared in schemas/indexes.json")
        elif w1 == "materialized" and w2 == "view":
            guard(3, "if", "not", "exists", what="CREATE MATERIALIZED VIEW")
            add("MATERIALIZED-VIEW", "a materialized view: the module's guardrail materialized_views_enabled is false, and the 5.0 docs list limits (\"may shadow missed updates to other columns received by hints or repair\"; CQL 5.0 Materialized views, MV Limitations)")
            gc_and_compaction(False)
        elif w1 in ("keyspace", "schema"):
            guard(2, "if", "not", "exists", what="CREATE KEYSPACE")
            why = keyspace_options(2, True)
            if why:
                return [("UNRECOGNISED-STATEMENT", "CREATE KEYSPACE: %s" % why)]
        elif w1 == "type":
            guard(2, "if", "not", "exists", what="CREATE TYPE")
        else:
            return [("UNRECOGNISED-STATEMENT", "CREATE %s is outside this lint's closed world" % (w1 or "?").upper())]
    elif w0 == "drop":
        kind = w1 in ("table", "keyspace", "schema", "index", "type")
        if w1 == "materialized" and w2 == "view":
            lane_check("DROP MATERIALIZED VIEW")
            guard(3, "if", "exists", what="DROP MATERIALIZED VIEW")
        elif kind:
            lane_check("DROP %s" % w1.upper())
            guard(2, "if", "exists", what="DROP %s" % w1.upper())
            if w1 == "table":
                nm, _ = name_at(toks, 4 if seq(toks, 2, "if", "exists") else 2)
                ctx["tables"].pop(nm, None)
        else:
            return [("UNRECOGNISED-STATEMENT", "DROP %s is outside this lint's closed world" % (w1 or "?").upper())]
    elif w0 == "truncate":
        lane_check("TRUNCATE")
    elif w0 in ("insert", "update", "delete", "select") or (w0 == "begin" and "batch" in (W(toks, 1), W(toks, 2))):
        add("DATA-IN-MIGRATION", "%s in a schema migration: a data statement is not transactional with the DDL around it, a BATCH spanning partitions pays a coordination penalty (CQL 5.0 DML, BATCH), and the runner's classifier refuses DML; seed or backfill data from a reviewed job, not a migration" % (w0.upper() if w0 != "begin" else "BATCH"))
    elif w0 == "alter" and w1 == "table":
        i = 3 if seq(toks, 2, "if", "exists") else 2
        tbl, j = name_at(toks, i)
        if tbl is None:
            return [("UNRECOGNISED-ALTER", "ALTER TABLE without a readable table name")]
        form = W(toks, j)
        if form == "add":
            pass   # no NOT-IDEMPOTENT here: the runner's classifier refuses ADD IF NOT EXISTS (README, Migration lint)
        elif form == "drop":
            lane_check("ALTER TABLE ... DROP")
        elif form == "rename":
            k, srcs, ok = j + 1, [], True
            while k < len(toks):
                if toks[k][0] in ("word", "qid") and W(toks, k + 1) == "to" and toks[k + 2:k + 3] and toks[k + 2][0] in ("word", "qid"):
                    srcs.append(toks[k][1])
                    k += 3
                    if W(toks, k) == "and":
                        k += 1
                        continue
                    break
                ok = False
                break
            if not ok or not srcs or k != len(toks):
                return [("UNRECOGNISED-ALTER", "ALTER TABLE ... RENAME shape not recognised")]
            known = ctx["tables"].get(tbl)
            for s in srcs:
                if known is None:
                    add("RENAME-NON-KEY-COLUMN", "RENAME %s: only primary-key columns can be renamed (CQL 5.0 DDL, ALTER TABLE: \"Non primary key columns cannot be renamed.\"), and table %s is not created by an earlier migration here, so the column cannot be shown to be one" % (s, tbl))
                elif s not in known:
                    add("RENAME-NON-KEY-COLUMN", "RENAME %s: not a primary-key column of %s; only primary-key columns can be renamed (CQL 5.0 DDL, ALTER TABLE: \"Non primary key columns cannot be renamed.\")" % (s, tbl))
        elif form == "alter":
            if toks[j + 1:j + 2] and toks[j + 1][0] in ("word", "qid") and W(toks, j + 2) == "type":
                add("ALTER-COLUMN-TYPE", "changing a column's type is not a supported ALTER TABLE form in 5.0 (the documented forms are ADD, DROP, RENAME, ALTER ... MASKED, WITH; CQL 5.0 DDL, ALTER TABLE) and existing sstable data would be reinterpreted; add a new column and backfill instead")
            else:
                return [("UNRECOGNISED-ALTER", "ALTER TABLE ... ALTER form not recognised (only the type change is judged; MASKED is not in this lint's world)")]
        elif form == "with":
            lane_check("ALTER TABLE ... WITH")
            gc_and_compaction(True)
        else:
            return [("UNRECOGNISED-ALTER", "ALTER TABLE form %r not recognised" % (form or (toks[j][1] if j < len(toks) else "")))]
    elif w0 == "alter" and w1 in ("keyspace", "schema"):
        if not any(W(toks, k) == "with" for k in range(len(toks))):
            return [("UNRECOGNISED-ALTER", "ALTER KEYSPACE without WITH")]
        why = keyspace_options(2, False)
        if why:
            return [("UNRECOGNISED-ALTER", "ALTER KEYSPACE: %s" % why)]
    elif w0 == "alter":
        return [("UNRECOGNISED-ALTER", "ALTER %s is outside this lint's closed world" % (w1 or "?").upper())]
    else:
        return [("UNRECOGNISED-STATEMENT", "statement %r is outside this lint's closed world (a migration holds schema DDL only; roles and grants are bootstrap's)" % (w0 or toks[0][1]))]
    return f


def load_declared(path):
    try:
        with open(path, "rb") as fh:
            doc = json.loads(fh.read().decode("utf-8"))
    except (OSError, ValueError) as e:
        raise LintError("cannot read the index allow-list %s: %s" % (path, e))
    idx = doc.get("indexes") if isinstance(doc, dict) else None
    if not isinstance(idx, list):
        raise LintError("%s: no `indexes` list" % path)
    out = set()
    for e in idx:
        if not isinstance(e, dict) or not isinstance(e.get("table"), str) or not isinstance(e.get("column"), str):
            raise LintError("%s: every index needs string `table` and `column`" % path)
        out.add((e["table"].lower(), e["column"].lower()))
    return out


def lint_file(path, rel, lane, tables, declared):
    """-> (findings [(line, rule, msg)], suppressions used)."""
    try:
        with open(path, "rb") as fh:
            raw = fh.read()
        text = raw.decode("utf-8")
    except (OSError, UnicodeDecodeError) as e:
        raise LintError("%s: cannot read as UTF-8: %s" % (rel, e))
    toks, comments = tokenize(text)
    stmts, left = split_statements(toks)
    out = []
    if left:
        out.append((left[0][2], "UNTERMINATED-STATEMENT", "statement starting with %r has no closing ';'" % " ".join(str(t[1]) for t in left[:4])))
    if not stmts and not left:
        out.append((1, "EMPTY-MIGRATION", "no statement in the file (comments only): the runner refuses a file with no statements"))
    cq = load_cqlclass()
    for ln, why in runner_verdict(cq, text, lane):
        out.append((ln, "RUNNER-REFUSES", "bootstrap/cqlclass.py (the runner's classifier, %s lane) refuses it: %s" % (lane, why)))
    spans = []   # (first line, last line, [(rule, msg, line)])
    for st in stmts:
        ctx = {"lane": lane, "tables": tables, "declared": declared}
        fs = lint_statement(st, ctx)
        spans.append([st[0][2], st[-1][2], [(r, m) for r, m in fs]])
    # suppressions
    used = 0
    for (cl, style, body) in comments:
        t = body.strip()
        if not t.startswith(PREFIX):
            continue
        rest = t[len(PREFIX):]
        if style != "line":
            out.append((cl, "BAD-SUPPRESSION", "a suppression is a line comment (-- or //), not a block comment"))
            continue
        if not rest[:1].isspace() or ":" not in rest:
            out.append((cl, "BAD-SUPPRESSION", "write `-- %s RULE: reason`" % PREFIX))
            continue
        rule_, reason = rest.split(":", 1)
        rule_ = rule_.strip()
        if not reason.strip() or " " in rule_ or not rule_:
            out.append((cl, "BAD-SUPPRESSION", "a suppression names ONE rule and gives a reason: `-- %s RULE: reason`" % PREFIX))
            continue
        if rule_ not in RULES:
            out.append((cl, "UNKNOWN-SUPPRESSION", "no rule %r" % rule_))
            continue
        if rule_ in FIXED:
            out.append((cl, "BAD-SUPPRESSION", "%s cannot be suppressed" % rule_))
            continue
        target = None
        for sp in spans:
            if sp[0] <= cl <= sp[1]:
                target = sp
                break
        if target is None:
            for sp in spans:
                if sp[0] > cl:
                    target = sp
                    break
        hit = [x for x in target[2] if x[0] == rule_] if target else []
        if not hit:
            out.append((cl, "UNUSED-SUPPRESSION", "%s is not raised by the statement this comment applies to" % rule_))
            continue
        target[2][:] = [x for x in target[2] if x[0] != rule_]
        used += 1
    for sp in spans:
        for r, m in sp[2]:
            out.append((sp[0], r, m))
    out.sort(key=lambda x: (x[0], x[1]))
    return out, used


def run(migrations, indexes):
    if not os.path.isdir(migrations):
        raise LintError("%s is not a directory" % migrations)
    declared = load_declared(indexes)
    files = []
    for lane, d in (("normal", migrations), ("destructive", os.path.join(migrations, "destructive"))):
        if os.path.isdir(d):
            try:
                names = sorted(os.listdir(d))
            except OSError as e:
                raise LintError("cannot list %s: %s" % (d, e))
            for nm in names:
                p = os.path.join(d, nm)
                if nm.endswith(".cql"):
                    if not os.path.isfile(p) or os.path.islink(p):
                        raise LintError("%s is not a regular file (a link or directory named *.cql is never skipped silently)" % p)
                    files.append((lane, p, os.path.relpath(p, migrations)))
    if not files:
        raise LintError("no *.cql files under %s (zero files is an error, never a pass)" % migrations)
    tables, findings, supp = {}, [], 0
    for lane, p, rel in files:
        fs, u = lint_file(p, rel, lane, tables, declared)
        supp += u
        findings.extend((rel, ln, r, m) for ln, r, m in fs)
    return len(files), findings, supp


def main(argv):
    mig = idx = None
    a = list(argv)
    try:
        if a == ["--rules"]:
            print("\n".join(RULES))
            return 0
        while a:
            if a[0] == "--migrations" and len(a) >= 2:
                mig = a[1]
                a = a[2:]
            elif a[0] == "--indexes" and len(a) >= 2:
                idx = a[1]
                a = a[2:]
            else:
                raise LintError("usage: migration_lint.py --migrations DIR --indexes FILE | --rules")
        if mig is None or idx is None:
            raise LintError("usage: migration_lint.py --migrations DIR --indexes FILE | --rules")
        n, findings, supp = run(mig, idx)
    except LintError as e:
        print("cassandra-migration-lint: ERROR: %s" % e)
        return 2
    except Exception as e:   # fail closed: an internal error is never a pass
        print("cassandra-migration-lint: ERROR: internal %s: %s" % (type(e).__name__, e))
        return 2
    for rel, ln, r, m in findings:
        print("FINDING %s:%d: %s: %s" % (rel, ln, r, m))
    print("cassandra-migration-lint: %d file(s), %d finding(s), %d suppression(s)" % (n, len(findings), supp))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
