#!/usr/bin/env bash
# db-migration-lint.sh - a lint of PostgreSQL migrations: the DDL that locks or rewrites a live table, the statements that destroy,
# and every statement kind it does not know. A CLOSED WORLD: a statement it has no judgement for is a finding, never a pass.
#
#   db-migration-lint.sh [--allow-empty] [--] DIR_OR_FILE [DIR_OR_FILE ...]
#
# Scans every *.sql file under each DIR (recursive) and each FILE given. The file is TOKENISED the way the server (and psql) read it, by the
# python below, not matched as text: ASCII whitespace only (a no-break space or a BOM is part of an identifier, as in the server), `--` comments
# that end at \n or \r, NESTED /* */ comments, '' strings, E'...' strings with backslash escapes, $tag$...$tag$ bodies, "quoted" and U&"quoted"
# identifiers (quoted names keep their case), $1 parameters. A rule is never satisfied or triggered by a comment, a string, a dollar body or a quoted
# identifier. Comments are read only for the suppression syntax below. psql (the module's runner feeds files through it) is read too:
# a backslash command or a :variable outside quotes is PSQL-META.
#
# ZERO FILES SCANNED IS A FAILURE (exit 1), never a pass: `--allow-empty` says "I know there is nothing to scan" and prints that fact. This
# module ships no db/migrations (it belongs to the service that adopts it), so ITS OWN gate passes the flag; the service's gate must not.
#
# What enforces what. This lint is the CI/review gate for a service's migrations. The module's runner (db/py/migrate.py) does NOT call it: it
# refuses at apply time, with the stricter allowlist of db/py/sqlclass.py (no DROP, no GRANT but the outbox's, no CONCURRENTLY outside a
# `-- migrate:no-transaction` file, no DML, no DO ...), every file it runs. A service that runs its migrations with the runner is covered by
# both; a service that uses another tool (goose, flyway, dbmate) is covered only by this lint and by review.
#
# Rules (each finding: `FAIL <RULE> file:line: reason`; exit 1 if any). A table made by `CREATE TABLE` in the same file is "new" (its rules are
# off); `CREATE TABLE IF NOT EXISTS` makes an EXISTING one. Names compare as the server compares them (unquoted folds to lower case, "Quoted" keeps
# its case), schema-qualified as written: `t` and `public.t` are different names (search_path is not modelled).
#   INDEX-NOT-CONCURRENTLY   CREATE INDEX without CONCURRENTLY on an existing table
#   CONCURRENTLY-IN-TRANSACTION   CREATE/DROP INDEX or REINDEX ... CONCURRENTLY between BEGIN/START TRANSACTION and COMMIT/ROLLBACK (COMMIT AND CHAIN
#                            stays inside one): the server refuses it at run time. A transaction is only an EXPLICIT one: a tool that wraps every file
#                            in one (goose and flyway by default, db/py/migrate.py) is not known here; the runner refuses CONCURRENTLY itself
#   ADD-COLUMN-NOT-NULL-NO-DEFAULT   ADD COLUMN ... NOT NULL with no DEFAULT on an existing table: fails on any existing row
#   ADD-COLUMN-REWRITES      ADD COLUMN with a volatile DEFAULT (random, gen_random_uuid, clock_timestamp, nextval ...), serial, IDENTITY or
#                            GENERATED ... STORED on an existing table: rewrites it under ACCESS EXCLUSIVE
#   CONSTRAINT-NOT-VALID     ADD [CONSTRAINT x] FOREIGN KEY / CHECK without a top-level NOT VALID on an existing table
#   ADD-UNIQUE-PK-BUILDS-INDEX   ADD UNIQUE / PRIMARY KEY / EXCLUDE on an existing table without USING INDEX
#   SET-NOT-NULL-SCANS       ALTER COLUMN ... SET NOT NULL, or ADD [CONSTRAINT x] NOT NULL (PostgreSQL 18) without NOT VALID, on an existing table
#   (CONSTRAINT-NOT-VALID also flags VALIDATE CONSTRAINT in the same explicit transaction as the ADD ... NOT VALID on that table;
#    ENABLE/DISABLE forms other than ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY and ENABLE TRIGGER <name> are PRIVILEGED-STATEMENT;
#    ROLLBACK TO SAVEPOINT restores the lock_timeout the savepoint saw)
#   ALTER-COLUMN-TYPE        ALTER COLUMN ... [SET DATA] TYPE: usually rewrites the table under ACCESS EXCLUSIVE
#   NO-LOCK-TIMEOUT          DDL on an existing table with no EFFECTIVE `lock_timeout` in force before it: 0, DEFAULT, RESET, an unreadable value
#                            or one over 300 s do not count; SET LOCAL counts only inside BEGIN..COMMIT and ends at COMMIT/ROLLBACK; a SET undone
#                            by ROLLBACK does not count. (statement_timeout is not required.) One finding per file, at the first such DDL
#   DROP-WITHOUT-ACK         DROP anything (TABLE, COLUMN, VIEW, SCHEMA, TYPE, INDEX without CONCURRENTLY ...) and TRUNCATE: data or objects lost.
#                            Statements after a `-- +goose Down` or `-- migrate:down` comment are NOT checked for this rule (only those two markers)
#   RENAME-WITHOUT-ACK       ALTER TABLE ... RENAME / ALTER INDEX|VIEW|... RENAME: a running reader still uses the old name
#   UNBOUNDED-DML            UPDATE / DELETE with no top-level WHERE on a table not created in the file
#   BLOCKING-MAINTENANCE     REINDEX / REFRESH MATERIALIZED VIEW without CONCURRENTLY, CLUSTER, VACUUM FULL, LOCK, ALTER TABLE ... SET TABLESPACE/
#                            LOGGED/UNLOGGED/ACCESS METHOD: ACCESS EXCLUSIVE or a rewrite
#   PRIVILEGED-STATEMENT     CREATE/ALTER/DROP ROLE|USER|GROUP, CREATE/ALTER/DROP EXTENSION, SET ROLE / SESSION AUTHORIZATION, OWNER TO, ALTER DEFAULT
#                            PRIVILEGES, GRANT/REVOKE of a role membership, GRANT to PUBLIC: who may do what is the bootstrap's business
#   SETTING-CHANGE           SET / RESET of any setting except lock_timeout, statement_timeout, idle_in_transaction_session_timeout, client_min_messages
#                            (search_path and standard_conforming_strings change how the rest is read), RESET ALL, ALTER SYSTEM
#   FUNCTION-NOT-ALLOWLISTED   (plus a CREATE TRIGGER ... EXECUTE FUNCTION|PROCEDURE f() whose f no earlier migration of the set creates)
#                            a function CALLED anywhere in any statement (SELECT list, FROM incl. set-returning functions, VALUES, SET, WHERE,
#                            DEFAULT, CHECK, index expressions, USING, CTAS and view bodies) that is not on ALLOWED_FUNCS below (71 pure built-ins
#                            and the ones the shipped migrations use); `pg_catalog.<name>` counts, any other schema does not; a quoted name is the
#                            same name; OPERATOR(...) and a cast to regproc/regprocedure/regoper/regoperator never count. A data-modifying WITH
#                            item (`(DELETE ...)`, `(UPDATE ...)`) at any depth gets the UNBOUNDED-DML rule; a nested MERGE is unrecognised
#   DYNAMIC-SQL              DO, PREPARE, EXECUTE, CALL, and a CREATE FUNCTION/PROCEDURE whose body runs EXECUTE: SQL this lint never reads
#   FILE-ACCESS              COPY (server files, PROGRAM, or inline data this lint cannot tokenise)
#   DEFINER-WITHOUT-SEARCH-PATH   a SECURITY DEFINER routine without `SET search_path = ...` in its header
#   UNRECOGNISED-STATEMENT   a statement kind outside the allowlist, a CREATE of a kind not listed, an ALTER TABLE action not listed, a SELECT that is
#                            not bare literals (it may call a function), a BEGIN ATOMIC body. The allowlist: BEGIN/COMMIT/ROLLBACK/SAVEPOINT, SET of the four
#                            settings, CREATE TABLE/INDEX/SEQUENCE/VIEW/MATERIALIZED VIEW/TYPE/DOMAIN/SCHEMA/FUNCTION/PROCEDURE/TRIGGER, ALTER TABLE
#                            (ADD/ALTER/DROP/VALIDATE/ENABLE/DISABLE/RESET/REPLICA/CLUSTER/SET (...)), COMMENT ON, INSERT, UPDATE/DELETE, GRANT/REVOKE
#                            (on objects), ANALYZE, VACUUM
# Findings that are never suppressible: PSQL-META (a backslash command or :variable outside quotes), EMPTY-MIGRATION (no statement in the file), and
#   the suppression's own: NO-REASON, UNKNOWN-RULE, UNUSED-SUPPRESSION.
# Suppression: `-- ddl-lint: allow <rule> <reason of 10+ characters>` belongs to exactly ONE statement: the one with code on the comment's own line
# (a comment at the END of a line), else the one whose lines contain it, else the NEXT one. It never covers a following statement when it trails an
# earlier one. For NO-LOCK-TIMEOUT it may be anywhere in the file. Only `--` comments count: one inside a string or a /* */ comment is text. A
# suppression with a short or missing reason (NO-REASON) suppresses nothing; an unknown rule is UNKNOWN-RULE; one that silences nothing is
# UNUSED-SUPPRESSION. Every suppression that silenced something is printed (`SUPPRESSED <rule> file:line: reason`) and counted in the last line.
# There is no file-wide, environment or flag switch.
#
# WHAT IT CANNOT SEE: attribute notation `SELECT t.fn FROM t` (a composite-type function called with no parentheses); a user-defined operator (`'x' ### 'y'`; only
# OPERATOR(schema.op) is caught); CAST(x AS user_type) running that type's input function; generate_series(1, huge) as a size risk; the body of a DO block or routine (a dollar body is one opaque token; only EXECUTE in it is looked for); that a table is big or
# busy; a statement split across files; "created in the same migration" means the same FILE; search_path and schema aliases (`t` vs `public.t`); a
# tool that wraps files in a transaction; a goose/dbmate NO TRANSACTION directive; whether VALIDATE CONSTRAINT follows a NOT VALID; a lock_timeout set
# in a way other than a SET statement; WHERE true; DROP of several objects (the first name is reported); ROLLBACK TO SAVEPOINT undoing a SET; CREATE
# TRIGGER/RULE/POLICY effects; the size of a lock_timeout below 300 s. Not run against a server: every rule is a reading of the text.
# Exit: 0 clean / 1 findings or nothing scanned / 2 usage, a file it cannot read or tokenise (undecodable, unterminated comment, string, quoted
# identifier or dollar quote, a NUL byte, a symlinked directory, a directory named *.sql), python3 missing. Exit 2 wins over 1: nothing was judged.
set -uo pipefail
command -v python3 >/dev/null 2>&1 || { echo "db-migration-lint: python3 is not available (nothing was checked)" >&2; exit 2; }
exec python3 -B -I - "$@" <<'PY'
import os, re, sys

RULES = ("INDEX-NOT-CONCURRENTLY", "CONCURRENTLY-IN-TRANSACTION", "ADD-COLUMN-NOT-NULL-NO-DEFAULT",
         "CONSTRAINT-NOT-VALID", "ALTER-COLUMN-TYPE", "NO-LOCK-TIMEOUT", "DROP-WITHOUT-ACK",
         "ADD-UNIQUE-PK-BUILDS-INDEX", "SET-NOT-NULL-SCANS", "ADD-COLUMN-REWRITES", "RENAME-WITHOUT-ACK",
         "UNBOUNDED-DML", "BLOCKING-MAINTENANCE", "PRIVILEGED-STATEMENT", "SETTING-CHANGE", "DYNAMIC-SQL",
         "FILE-ACCESS", "DEFINER-WITHOUT-SEARCH-PATH", "UNRECOGNISED-STATEMENT", "FUNCTION-NOT-ALLOWLISTED")
MIN_REASON = 10
ALLOW = re.compile(r"ddl-lint:\s*allow\b\s*(\S*)\s*(.*)$", re.I)
WORD = re.compile(r"[A-Za-z_\x80-\U0010ffff][A-Za-z0-9_$\x80-\U0010ffff]*")
DTAG = re.compile(r"\$(?:[A-Za-z_\x80-\U0010ffff][A-Za-z0-9_\x80-\U0010ffff]*)?\$")
NUM = re.compile(r"[0-9]+(?:\.[0-9]*)?(?:[eE][+-]?[0-9]+)?|\.[0-9]+")
DOWN = re.compile(r"^\s*(\+goose\s+down\b|migrate:down\b)", re.I)
GUC_OK = ("lock_timeout", "statement_timeout", "idle_in_transaction_session_timeout", "client_min_messages")
VOLATILE = ("random", "gen_random_uuid", "uuid_generate_v1", "uuid_generate_v1mc", "uuid_generate_v4", "clock_timestamp",
            "timeofday", "nextval", "setseed")
SERIALS = ("SERIAL", "BIGSERIAL", "SMALLSERIAL", "SERIAL2", "SERIAL4", "SERIAL8")
LOCK_MAX_MS = 300000   # a lock_timeout above five minutes is a queue, not a bound


FN_SEEN = set()    # functions CREATEd by the migrations scanned so far, in scan order (a trigger may only run one of these)


class LexError(Exception):
    pass


class Tok:
    __slots__ = ("k", "v", "line", "end", "pos")

    def __init__(self, k, v, line, end, pos):
        self.k, self.v, self.line, self.end, self.pos = k, v, line, end, pos


def usage(msg):
    print("db-migration-lint: " + msg, file=sys.stderr)
    print("usage: db-migration-lint.sh [--allow-empty] [--] DIR_OR_FILE ...", file=sys.stderr)
    sys.exit(2)


def isid(ch):
    return ch.isalnum() or ch in "_$" or ord(ch) >= 0x80


def tokenize(raw):
    """-> (tokens, comments [(line, text, code_before_on_line)]). Mirrors the server's lexer (PostgreSQL 18, Lexical Structure):
    ASCII whitespace only (U+00A0 and a BOM are identifier characters), `--` ends at \\n or \\r, block comments NEST,
    '' strings, E'...' strings with backslash escapes, $tag$...$tag$, "quoted" and U&"quoted" identifiers, $1 parameters.
    Anything unterminated raises LexError: a file the lint cannot read is never a pass."""
    toks, comments, i, n, line, code = [], [], 0, len(raw), 1, False

    def add(k, v, start, j, ln0):
        nonlocal code
        toks.append(Tok(k, v, ln0, line, start))
        code = True

    while i < n:
        c = raw[i]
        if c == "\x00":
            raise LexError("a NUL byte at line %d" % line)
        if c in " \t\r\f\v":
            i += 1
            continue
        if c == "\n":
            line += 1
            code = False
            i += 1
            continue
        if c == "-" and raw.startswith("--", i):
            j = i + 2
            while j < n and raw[j] not in "\r\n":
                j += 1
            comments.append((line, raw[i + 2:j], code))
            i = j
            continue
        if c == "/" and raw.startswith("/*", i):
            depth, j, ln0 = 1, i + 2, line
            while j < n and depth:
                if raw.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif raw.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            if depth:
                raise LexError("unterminated /* comment (opened at line %d)" % ln0)
            line += raw.count("\n", i, j)
            i = j
            continue
        if c == "'":
            ln0, j = line, i + 1
            esc = i > 0 and raw[i - 1] in "eE" and (i < 2 or not isid(raw[i - 2]))
            while True:
                if j >= n:
                    raise LexError("unterminated string literal (opened at line %d)" % ln0)
                if esc and raw[j] == "\\":   # E'it\'s': a backslash escapes the next character
                    j += 2
                    continue
                if raw[j] == "'":
                    if raw.startswith("''", j):
                        j += 2
                        continue
                    break
                j += 1
            if esc and toks and toks[-1].k == "w" and toks[-1].v in ("e", "E") and toks[-1].pos == i - 1:
                toks.pop()
            line += raw.count("\n", i, j)
            add("s", raw[i + 1:j], i, j, ln0)
            i = j + 1
            continue
        if c == '"':
            ln0, j = line, i + 1
            while True:
                if j >= n:
                    raise LexError("unterminated quoted identifier (opened at line %d)" % ln0)
                if raw[j] == '"':
                    if raw.startswith('""', j):
                        j += 2
                        continue
                    break
                j += 1
            body = raw[i + 1:j].replace('""', '"')
            start, kind = i, "q"
            if i >= 2 and raw[i - 1] == "&" and raw[i - 2] in "uU" and (i < 3 or not isid(raw[i - 3])):
                # U&"d\0072op": an identifier spelled with escapes. Never a keyword; kept raw, so it only ever equals itself
                while toks and toks[-1].pos >= i - 2:
                    toks.pop()
                start, kind, body = i - 2, "u", raw[i - 2:j + 1]
            line += raw.count("\n", i, j)
            add(kind, body, start, j, ln0)
            i = j + 1
            continue
        if c == "$":
            m = DTAG.match(raw, i)
            if m:
                tag, ln0 = m.group(0), line
                j = raw.find(tag, i + len(tag))
                if j < 0:
                    raise LexError("unterminated dollar-quoted string %s (opened at line %d)" % (tag, ln0))
                body = raw[i + len(tag):j]
                line += raw.count("\n", i, j + len(tag))
                add("d", body, i, j, ln0)
                i = j + len(tag)
                continue
            m = re.compile(r"\$[0-9]+").match(raw, i)
            if m:
                add("n", m.group(0), i, m.end(), line)
                i = m.end()
                continue
        m = WORD.match(raw, i)
        if m:
            add("w", m.group(0), i, m.end(), line)
            i = m.end()
            continue
        m = NUM.match(raw, i)
        if m:
            add("n", m.group(0), i, m.end(), line)
            i = m.end()
            continue
        add("p", c, i, i + 1, line)
        i += 1
    return toks, comments


def fold(t):
    """a name as the server compares it: unquoted folds ASCII A-Z to lower case, quoted keeps its case"""
    if t.k == "w":
        return "".join(chr(ord(x) + 32) if "A" <= x <= "Z" else x for x in t.v)
    return t.v


def qname(t, i):
    """-> (key tuple, next index) of a possibly schema-qualified name starting at t[i], or (None, i)"""
    parts = []
    while i < len(t) and t[i].k in ("w", "q", "u"):
        parts.append(fold(t[i]))
        i += 1
        if i + 1 < len(t) and t[i].k == "p" and t[i].v == "." and t[i + 1].k in ("w", "q", "u"):
            i += 1
            continue
        break
    return (tuple(parts), i) if parts else (None, i)


def split_statements(toks):
    """psql sends a statement at a `;` outside parentheses"""
    out, cur, depth = [], [], 0
    for t in toks:
        if t.k == "p" and t.v == "(":
            depth += 1
        elif t.k == "p" and t.v == ")":
            depth = max(0, depth - 1)
        if t.k == "p" and t.v == ";" and depth == 0:
            if cur:
                out.append(cur)
            cur = []
        else:
            cur.append(t)
    if cur:
        out.append(cur)
    return out


def split_commas(t):
    parts, depth, cur = [], 0, []
    for x in t:
        if x.k == "p" and x.v == "(":
            depth += 1
        elif x.k == "p" and x.v == ")":
            depth -= 1
        if x.k == "p" and x.v == "," and depth == 0:
            parts.append(cur)
            cur = []
        else:
            cur.append(x)
    parts.append(cur)
    return [p for p in parts if p]


def words(t):
    return [x.v.upper() if x.k == "w" else None for x in t] + [None] * 8   # padded: W[k] past the end is None, never an IndexError


def depth0(t):
    """the tokens of t outside every parenthesis"""
    out, d = [], 0
    for x in t:
        if x.k == "p" and x.v == "(":
            d += 1
        elif x.k == "p" and x.v == ")":
            d -= 1
        elif d == 0:
            out.append(x)
    return out


def has_seq(W, *seq):
    n = len(seq)
    return any(W[k:k + n] == list(seq) for k in range(len(W) - n + 1))


def lock_value(vt):
    """-> True when the tokens after `lock_timeout =` set a real bound (0 < ms <= LOCK_MAX_MS); 0, DEFAULT and anything unreadable do not"""
    if len(vt) != 1 or vt[0].k not in ("s", "q", "n", "w"):
        return False
    v = vt[0]
    if v.k == "w":
        return False
    m = re.fullmatch(r"\s*([0-9]+(?:\.[0-9]+)?)\s*(us|ms|s|min|h|d)?\s*", v.v)
    if not m:
        return False
    ms = float(m.group(1)) * {None: 1, "us": 0.001, "ms": 1, "s": 1000, "min": 60000, "h": 3600000, "d": 86400000}[m.group(2)]
    return 0 < ms <= LOCK_MAX_MS


# The function allowlist (closed world for EXPRESSIONS): every function CALLED anywhere in a statement (SELECT list, FROM incl. set-returning
# functions, VALUES, SET, WHERE, DEFAULT, CHECK, index expressions, USING, generated columns, CTAS and view bodies) must be one of these pure built-ins
# or one the shipped migrations use. Anything else (pg_read_file, dblink, pg_terminate_backend, a user function) is FUNCTION-NOT-ALLOWLISTED. A
# schema-qualified name counts only as pg_catalog.<name>; a quoted name is the same name; OPERATOR(...) and a regproc-family type never count.
ALLOWED_FUNCS = frozenset((
    "now gen_random_uuid pg_current_xact_id clock_timestamp statement_timestamp transaction_timestamp random "
    "octet_length char_length length lower upper btrim ltrim rtrim trim substr substring replace concat concat_ws left right position overlay "
    "coalesce nullif greatest least cast extract abs round floor ceil ceiling mod power sqrt "
    "to_char date_trunc date_part age make_interval timezone md5 "
    "jsonb_build_object jsonb_build_array to_jsonb jsonb_typeof jsonb_array_length array_length cardinality unnest generate_series "
    "count sum min max avg bool_and bool_or array_agg string_agg row_number rank dense_rank lag lead first_value last_value "
    "trunc ln log exp sign to_number to_date lpad rpad split_part regexp_replace jsonb_agg json_agg to_json array_to_string string_to_array array_append array_cat "
    "normalize treat merge_action json_object json_array json_objectagg json_arrayagg json_scalar json_serialize json_value json_query json_exists json_table "
    "xmlelement xmlforest xmlconcat xmlagg xmlpi xmlroot xmlserialize xmlparse xmlexists xmltable xmlcomment").split())
TYPE_MODS = frozenset("varchar char character bpchar numeric decimal timestamp timestamptz time timetz interval bit varbit float".split())
# SQL SYNTAX that is followed by a parenthesis and is NOT a function call (PostgreSQL 18, "SQL Key Words"). Two kinds:
# KW_SYNTAX: reserved and col_name keywords. They cannot be a function name unquoted, so `<word> (` is syntax wherever it stands.
# KW_CONTEXT: unreserved or type_func_name keywords. A function MAY be called that (`cube(1)`, `like('x')`), so `<word> (` is syntax only in the grammar
#   position ctx_ok() names, and a call anywhere else.
KW_SYNTAX = frozenset((
    "ALL AND ANY ARRAY AS ASYMMETRIC BETWEEN CASE CHECK CURRENT_TIME CURRENT_TIMESTAMP DEFAULT DISTINCT ELSE EXCEPT EXISTS FETCH FOR FOREIGN FROM GROUP "
    "GROUPING HAVING IN INTERSECT LATERAL LIMIT LOCALTIME LOCALTIMESTAMP NOT NULL OFFSET ON ONLY OR PRIMARY REFERENCES RETURNING ROW SELECT SOME "
    "SYMMETRIC TABLE THEN TO UNION UNIQUE USING VALUES WHEN WHERE WINDOW WITH").split())
KW_CONTEXT = frozenset((
    "CONFLICT SETS ROLLUP CUBE KEY INCLUDE FILTER OVER REPEATABLE RANGE LIST HASH IDENTITY ENUM INHERITS EXCLUDE COLUMNS BERNOULLI SYSTEM VARYING ZONE "
    "LIKE ILIKE OVERLAPS JOIN SIMILAR IS COLLATION SET RESET MATERIALIZED INSERT UPDATE").split())
CLAUSE_WORDS = frozenset(
    "SELECT WHERE AND OR ON THEN ELSE WHEN BY AS FROM IN SET VALUES RETURNING DEFAULT USING CASE HAVING DISTINCT ALL UNION INTERSECT EXCEPT WITH LIMIT OFFSET "
    "INTO IS ANY SOME EXISTS BETWEEN".split())


def ctx_ok(up, t, j, W):
    """True when the keyword at t[j] (followed by a parenthesis) stands where the grammar puts it, i.e. it is syntax and not a call of a function of that name"""
    p = t[j - 1] if j > 0 else None
    pu = p.v.upper() if p is not None and p.k == "w" else None
    if up == "CONFLICT":
        return pu == "ON"
    if up == "SETS":
        return pu == "GROUPING"
    if up in ("ROLLUP", "CUBE"):
        return "GROUP" in W
    if up == "KEY":
        return pu in ("PRIMARY", "FOREIGN")
    if up in ("INCLUDE", "FILTER", "OVER", "REPEATABLE"):
        return p is not None and p.k == "p" and p.v == ")"
    if up in ("RANGE", "LIST", "HASH"):
        return pu == "BY"
    if up in ("IDENTITY", "ENUM", "MATERIALIZED"):
        return pu == "AS"
    if up in ("INHERITS", "EXCLUDE"):
        return W[0] in ("CREATE", "ALTER")
    if up == "COLUMNS":
        return "JSON_TABLE" in W
    if up in ("BERNOULLI", "SYSTEM"):
        return pu == "TABLESAMPLE"
    if up == "VARYING":
        return pu in ("CHARACTER", "CHAR", "BIT", "NCHAR", "NATIONAL")
    if up == "ZONE":
        return pu == "TIME"
    if up in ("INSERT", "UPDATE"):
        return W[0] in ("GRANT", "REVOKE")
    # LIKE ILIKE OVERLAPS JOIN SIMILAR IS COLLATION SET RESET: syntax only right after an operand (`b LIKE (...)`, `t JOIN (...)`, `UPDATE t SET (a, b)`)
    if pu == "NOT" and j > 1:
        p = t[j - 2]
        pu = p.v.upper() if p.k == "w" else None
    if p is None:
        return False
    return p.k in ("q", "n", "s", "d") or (p.k == "p" and p.v in ")]") or (p.k == "w" and pu not in CLAUSE_WORDS)


NAME_PREV = frozenset("AS TABLE INTO REFERENCES ONLY VIEW INDEX EXISTS SEQUENCE TYPE DOMAIN SCHEMA FUNCTION PROCEDURE ROUTINE TRIGGER OF".split())
INDEX_METHODS = frozenset("btree hash gist spgist gin brin bloom hnsw ivfflat".split())
REGPROCISH = frozenset("regproc regprocedure regoper regoperator".split())


def call_findings(t, W):
    """-> [description] of every function call in t that is not allowlisted (closed world over expressions)"""
    bad = []
    is_index = W[0] == "CREATE" and "INDEX" in W[:5]
    for k, x in enumerate(t):
        if x.k == "w" and x.v.lower() in REGPROCISH:
            bad.append("a cast to %s" % x.v)
        if not (x.k == "p" and x.v == "(" and k > 0 and t[k - 1].k in ("w", "q", "u")):
            continue
        j, parts = k - 1, [fold(t[k - 1])]
        while j >= 2 and t[j - 1].k == "p" and t[j - 1].v == "." and t[j - 2].k in ("w", "q", "u"):
            parts.insert(0, fold(t[j - 2]))
            j -= 2
        last, single = t[k - 1], len(parts) == 1
        up = last.v.upper() if last.k == "w" else None
        if single and up == "OPERATOR":
            bad.append("OPERATOR(...)")
            continue
        if single and (up in KW_SYNTAX or (up in KW_CONTEXT and ctx_ok(up, t, k - 1, W))):
            continue
        if single and last.k == "w" and parts[0] in TYPE_MODS:
            continue
        prev = t[j - 1] if j > 0 else None
        pu = prev.v.upper() if prev is not None and prev.k == "w" else None
        if pu in NAME_PREV or (pu == "ON" and is_index) or (pu == "USING" and parts[-1] in INDEX_METHODS):
            continue
        if last.k in ("w", "q") and ((single and parts[0] in ALLOWED_FUNCS) or (len(parts) == 2 and parts[0] == "pg_catalog" and parts[1] in ALLOWED_FUNCS)):
            continue
        bad.append(".".join(parts))
    return bad


def nested_dml(t, W):
    """-> [(kind, tokens)] of every INSERT/UPDATE/DELETE/MERGE that opens a parenthesis (a data-modifying WITH item or subquery), at any depth"""
    out = []
    for k, x in enumerate(t):
        if x.k == "p" and x.v == "(" and W[k + 1] in ("INSERT", "UPDATE", "DELETE", "MERGE"):
            depth, j = 0, k
            while j < len(t):
                if t[j].k == "p" and t[j].v == "(":
                    depth += 1
                elif t[j].k == "p" and t[j].v == ")":
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            out.append((W[k + 1], t[k + 1:j]))
    return out


def lint(path, raw):
    toks, comments = tokenize(raw)
    stmts = split_statements(toks)
    findings, allows, suppressed = [], [], []

    # psql reads the same text: a backslash command or a :variable outside quotes is executed / interpolated by the CLIENT
    meta = set()
    for k, x in enumerate(toks):
        nxt = toks[k + 1] if k + 1 < len(toks) else None
        if x.k == "p" and x.v == "\\":
            meta.add(id(x))
            findings.append((x.line, "PSQL-META", "a backslash outside any quote is a psql meta-command (\\i, \\!, \\copy, \\gexec, \\set ...): the CLIENT executes it, no rule can see what it does"))
        elif x.k == "p" and x.v == ":" and nxt is not None and nxt.pos == x.pos + 1:
            prev = toks[k - 1] if k else None
            if nxt.k == "p" and nxt.v == ":":
                continue
            if prev is not None and prev.k == "p" and prev.v == ":" and prev.pos == x.pos - 1:
                continue
            if nxt.k in ("w", "q", "n", "s") or (nxt.k == "p" and nxt.v == "{"):
                meta.add(id(x))
                findings.append((x.line, "PSQL-META", "`:name` / `:'name'` outside any quote is a psql variable: the CLIENT rewrites the text before the server sees it"))

    def target(ln, trailing):
        """index of the ONE statement a suppression comment belongs to: the statement that has code on its
        line (trailing comment), else the statement whose lines contain it, else the next one."""
        if trailing:
            hit = [k for k, s in enumerate(stmts) if s[0].line <= ln <= s[-1].end]
            return hit[-1] if hit else None
        for k, s in enumerate(stmts):
            if s[0].line <= ln <= s[-1].end or s[0].line > ln:
                return k
        return None

    down_line = None
    for ln, ctext, trailing in comments:
        if DOWN.search(ctext) and down_line is None:
            down_line = ln
        m = ALLOW.search(ctext)
        if not m:
            continue
        rule, reason = m.group(1).upper(), m.group(2).strip()
        if rule not in RULES:
            findings.append((ln, "UNKNOWN-RULE", "suppression names %r, which is no rule (rules: %s)" % (m.group(1), ", ".join(RULES))))
        elif len(reason) < MIN_REASON:
            findings.append((ln, "NO-REASON", "suppression of %s has no reason of %d+ characters; it suppresses nothing" % (rule, MIN_REASON)))
        else:
            allows.append({"ln": ln, "rule": rule, "tgt": target(ln, trailing), "reason": reason, "used": False})

    def allowed(rule, idx):
        hit = [a for a in allows if a["rule"] == rule and a["tgt"] == idx]
        for a in hit:
            a["used"] = True
            suppressed.append((a["ln"], rule, a["reason"]))
        return bool(hit)

    if not stmts:
        findings.append((1, "EMPTY-MIGRATION", "the file holds no statement (only comments or nothing): a migration that does nothing is a mistake or a truncation"))

    created, in_tx, pending_lock = set(), False, []
    sp, nv_tx = [], set()    # savepoints (name, sess, loc); tables with an ADD ... NOT VALID in the open transaction
    sess, loc, snap = None, None, None    # lock_timeout: session value, SET LOCAL value, session value when the transaction began
    for idx, t in enumerate(stmts):
        W = words(t)
        first, last = t[0].line, t[-1].end
        in_down = down_line is not None and first > down_line
        existing_ddl = False
        if any(id(x) in meta for x in t):
            continue    # already a PSQL-META finding: what psql makes of the line is unknowable, so no rule reads it

        def flag(rule, why):
            if not allowed(rule, idx):
                findings.append((first, rule, why))

        def unknown(why):
            flag("UNRECOGNISED-STATEMENT", "%s: this lint judges only the statement kinds it knows (closed world); acknowledge with -- ddl-lint: allow unrecognised-statement <reason> after reading it" % why)

        w0 = W[0]
        if w0 not in ("ANALYZE", "VACUUM", "REINDEX", "CLUSTER", "LOCK"):
            names = call_findings(t, W)
            if names:
                flag("FUNCTION-NOT-ALLOWLISTED", "%s: a function this lint does not know to be pure may read files, kill sessions or reach other servers; %d allowlisted built-ins exist (README), acknowledge any other with -- ddl-lint: allow function-not-allowlisted <reason>" % (", ".join(sorted(set(names))), len(ALLOWED_FUNCS)))
        for dk, sub in nested_dml(t, W):
            if dk == "MERGE":
                unknown("a MERGE inside a WITH item or subquery")
            elif dk in ("UPDATE", "DELETE"):
                dkey, _ = qname(sub, 2 if dk == "DELETE" and sub[1:2] and sub[1].v.upper() == "FROM" else 1)
                if dkey not in created and not any(x.k == "w" and x.v.upper() == "WHERE" for x in depth0(sub)):
                    flag("UNBOUNDED-DML", "%s inside a WITH item or subquery has no WHERE: it rewrites or empties the whole table, like the top-level form" % dk)
        if w0 in ("BEGIN", "START"):
            if w0 == "START" and W[1:2] != ["TRANSACTION"]:
                unknown("START without TRANSACTION")
            in_tx, snap, loc, sp, nv_tx = True, sess, None, [], set()
            continue
        if w0 in ("COMMIT", "END", "ROLLBACK", "ABORT"):
            if W[1:2] == ["PREPARED"]:
                unknown("%s PREPARED" % w0)
            elif w0 == "ROLLBACK" and "TO" in W[1:4]:
                hit = [i for i, e in enumerate(sp) if e[0] == fold(t[-1])]
                if hit:     # ROLLBACK TO SAVEPOINT undoes every SET made since it
                    _, sess, loc = sp[hit[-1]]
                    del sp[hit[-1] + 1:]
            else:
                if w0 in ("ROLLBACK", "ABORT") and in_tx:
                    sess = snap
                loc, sp, nv_tx = None, [], set()
                chain = W[1:3] == ["AND", "CHAIN"]
                in_tx, snap = chain and in_tx, sess
            continue
        if w0 == "SAVEPOINT":
            sp.append((fold(t[-1]), sess, loc))
            continue
        if w0 == "RELEASE":
            hit = [i for i, e in enumerate(sp) if e[0] == fold(t[-1])]
            if hit:
                del sp[hit[-1]:]
            continue
        if w0 in ("SET", "RESET"):
            i, scope = 1, None
            if w0 == "SET" and W[1] in ("SESSION", "LOCAL") and W[2:3] != ["AUTHORIZATION"]:
                scope, i = W[1], 2
            nm = fold(t[i]).lower() if i < len(t) and t[i].k in ("w", "q") else None
            if W[i:i + 1] == ["ROLE"] or W[i:i + 2] == ["SESSION", "AUTHORIZATION"] or W[1:2] == ["SESSION"] and W[2:3] == ["AUTHORIZATION"]:
                flag("PRIVILEGED-STATEMENT", "%s changes the role the rest of the file runs as" % w0)
            elif w0 == "RESET" and W[1:2] == ["ALL"]:
                sess, loc = False, None
                flag("SETTING-CHANGE", "RESET ALL resets every setting, lock_timeout included")
            elif nm not in GUC_OK:
                flag("SETTING-CHANGE", "%s %s: a setting outside %s changes how the following text is read or run (search_path, standard_conforming_strings, session_replication_role ...)" % (w0, nm or "?", ", ".join(GUC_OK)))
            elif nm == "lock_timeout":
                if w0 == "RESET":
                    sess, loc = False, None
                else:
                    sign = t[i + 1] if i + 1 < len(t) else None
                    ok = sign is not None and ((sign.k == "p" and sign.v == "=") or W[i + 1:i + 2] == ["TO"]) and lock_value(t[i + 2:])
                    if scope == "LOCAL":
                        if in_tx:
                            loc = ok
                    else:
                        sess = ok
            continue
        if w0 == "CREATE":
            i = 1
            while i < len(t) and W[i] in ("OR", "REPLACE", "TEMP", "TEMPORARY", "UNLOGGED", "GLOBAL", "LOCAL", "UNIQUE", "RECURSIVE", "CONSTRAINT"):
                i += 1
            kind = W[i] if i < len(t) else None
            if kind == "MATERIALIZED" and W[i + 1:i + 2] == ["VIEW"]:
                kind = "VIEW"
            if kind in ("ROLE", "USER", "GROUP", "EXTENSION"):
                flag("PRIVILEGED-STATEMENT", "CREATE %s: roles and extensions are the bootstrap's business (an extension script runs with elevated rights)" % kind)
            elif kind == "TABLE":
                j = i + 1
                if W[j:j + 3] == ["IF", "NOT", "EXISTS"]:
                    j += 3
                    ine = True
                else:
                    ine = False
                key, _ = qname(t, j)
                if key is None:
                    unknown("CREATE TABLE without a readable name")
                elif not ine:   # IF NOT EXISTS: the table may already exist, so it is NOT "new in this file"
                    created.add(key)
            elif kind == "INDEX":
                j = i + 1
                conc = W[j:j + 1] == ["CONCURRENTLY"]
                j += conc
                if W[j:j + 3] == ["IF", "NOT", "EXISTS"]:
                    j += 3
                if W[j:j + 1] != ["ON"] and j < len(t):
                    j += 1      # the index name
                if W[j:j + 1] == ["ON"]:
                    j += 1
                if W[j:j + 1] == ["ONLY"]:
                    j += 1
                key, _ = qname(t, j)
                if key is None:
                    unknown("CREATE INDEX whose table cannot be read")
                else:
                    tbl = ".".join(key)
                    if in_tx and conc:
                        flag("CONCURRENTLY-IN-TRANSACTION", "CREATE INDEX CONCURRENTLY inside an explicit transaction block; the server refuses it")
                    if key not in created:
                        existing_ddl = True
                        if not conc:
                            flag("INDEX-NOT-CONCURRENTLY", "CREATE INDEX on existing table %s without CONCURRENTLY blocks its writes for the whole build" % tbl)
            elif kind == "TRIGGER":
                for k2 in range(len(t) - 2):
                    if W[k2] == "EXECUTE" and W[k2 + 1] in ("FUNCTION", "PROCEDURE"):
                        fkey, _ = qname(t, k2 + 2)
                        if fkey not in FN_SEEN:
                            flag("FUNCTION-NOT-ALLOWLISTED", "the trigger runs %s, which no earlier migration of this set creates: a trigger can attach ANY existing function to a table" % (".".join(fkey) if fkey else "?"))
            elif kind in ("FUNCTION", "PROCEDURE"):
                fkey, _ = qname(t, i + 1)
                if fkey is not None:
                    FN_SEEN.add(fkey)
                if has_seq(W, "SECURITY", "DEFINER"):
                    pinned = any(W[k] == "SET" and k + 2 < len(t) and t[k + 1].k in ("w", "q") and fold(t[k + 1]).lower() == "search_path"
                                 and ((t[k + 2].k == "p" and t[k + 2].v == "=") or W[k + 2] == "TO") and k + 3 < len(t) and W[k + 3] not in ("DEFAULT", "FROM")
                                 for k in range(len(t)))
                    if not pinned:
                        flag("DEFINER-WITHOUT-SEARCH-PATH", "a SECURITY DEFINER routine without `SET search_path = ...` resolves names through the CALLER's search_path: privilege escalation")
                if any(x.k in ("d", "s") and re.search(r"\bEXECUTE\b", x.v, re.I) for x in t):
                    flag("DYNAMIC-SQL", "the routine body runs EXECUTE: the statement it builds is never seen by this lint")
                if "ATOMIC" in W:
                    unknown("a BEGIN ATOMIC body (psql and this lint split it differently)")
            elif kind not in ("SEQUENCE", "VIEW", "TYPE", "DOMAIN", "SCHEMA"):
                unknown("CREATE %s" % (kind or "?"))
            if existing_ddl and not (loc if loc is not None else sess):
                pending_lock.append((first, last))
            continue
        if w0 == "ALTER" and W[1:2] == ["TABLE"]:
            i = 2
            if W[i:i + 2] == ["IF", "EXISTS"]:
                i += 2
            if W[i:i + 1] == ["ONLY"]:
                i += 1
            key, i = qname(t, i)
            if i < len(t) and t[i].k == "p" and t[i].v == "*":
                i += 1
            if key is None:
                unknown("ALTER TABLE without a readable name")
                continue
            tbl, on_new = ".".join(key), key in created
            if not on_new:
                existing_ddl = True
            for a in split_commas(t[i:]):
                Wa = words(a)
                a0 = Wa[0]
                if a0 == "ADD":
                    j = 1
                    col = Wa[j:j + 1] == ["COLUMN"]
                    j += col
                    if col and Wa[j:j + 3] == ["IF", "NOT", "EXISTS"]:
                        j += 3
                    named = Wa[j:j + 1] == ["CONSTRAINT"]
                    k = j + 2 if named else j
                    head = Wa[k] if k < len(a) else None
                    if named or (not col and head in ("PRIMARY", "UNIQUE", "FOREIGN", "CHECK", "EXCLUDE", "NOT")):
                        d0 = words(depth0(a))
                        if head in ("FOREIGN", "CHECK") and not has_seq(d0, "NOT", "VALID") and not on_new:
                            flag("CONSTRAINT-NOT-VALID", "ADD FOREIGN KEY/CHECK on existing table %s without NOT VALID scans it under a write-blocking lock" % tbl)
                        elif head in ("UNIQUE", "PRIMARY", "EXCLUDE") and not has_seq(Wa, "USING", "INDEX") and not on_new:
                            flag("ADD-UNIQUE-PK-BUILDS-INDEX", "ADD UNIQUE/PRIMARY KEY/EXCLUDE on existing table %s builds its index under a write-blocking lock; CREATE UNIQUE INDEX CONCURRENTLY first, then ADD CONSTRAINT ... USING INDEX" % tbl)
                        elif head == "NOT" and Wa[k + 1:k + 2] == ["NULL"] and not has_seq(d0, "NOT", "VALID") and not on_new:
                            flag("SET-NOT-NULL-SCANS", "ADD NOT NULL on existing table %s scans it under ACCESS EXCLUSIVE; add it NOT VALID, then VALIDATE CONSTRAINT" % tbl)
                        elif head not in ("FOREIGN", "CHECK", "UNIQUE", "PRIMARY", "EXCLUDE", "NOT"):
                            unknown("ADD CONSTRAINT %s of a kind this lint does not read" % (head or "?"))
                        if in_tx and has_seq(d0, "NOT", "VALID"):
                            nv_tx.add(key)
                    elif not on_new:
                        d0 = words(depth0(a[j + 1:]))
                        if has_seq(d0, "NOT", "NULL") and "DEFAULT" not in Wa and "GENERATED" not in Wa:
                            flag("ADD-COLUMN-NOT-NULL-NO-DEFAULT", "ADD COLUMN NOT NULL without DEFAULT on %s fails when the table has rows" % tbl)
                        vol = [x.v for k2, x in enumerate(a[:-1]) if x.k == "w" and x.v.lower() in VOLATILE and a[k2 + 1].k == "p" and a[k2 + 1].v == "("]
                        if vol or Wa[j + 1:j + 2] and Wa[j + 1] in SERIALS or has_seq(Wa, "GENERATED", "ALWAYS", "AS", "IDENTITY") or has_seq(Wa, "GENERATED", "BY", "DEFAULT", "AS", "IDENTITY") or "STORED" in Wa:
                            flag("ADD-COLUMN-REWRITES", "ADD COLUMN with a volatile DEFAULT (%s), serial, IDENTITY or STORED generated column rewrites %s under ACCESS EXCLUSIVE" % (", ".join(vol) or "serial/identity/stored", tbl))
                elif a0 == "ALTER":
                    j = 2 if Wa[1:2] == ["COLUMN"] else 1
                    rest = Wa[j + 1:]
                    if Wa[1:2] == ["CONSTRAINT"]:
                        pass
                    elif rest[:3] == ["SET", "NOT", "NULL"]:
                        if not on_new:
                            flag("SET-NOT-NULL-SCANS", "SET NOT NULL on existing table %s scans it under ACCESS EXCLUSIVE unless a validated CHECK (col IS NOT NULL) already proves it" % tbl)
                    elif rest[:1] == ["TYPE"] or rest[:3] == ["SET", "DATA", "TYPE"]:
                        flag("ALTER-COLUMN-TYPE", "ALTER COLUMN TYPE on %s usually rewrites the whole table under ACCESS EXCLUSIVE" % tbl)
                    elif rest[:1] not in (["SET"], ["DROP"], ["ADD"], ["RESET"], ["RESTART"]):
                        unknown("ALTER COLUMN action %s" % (rest[:1] or "?"))
                elif a0 == "DROP":
                    if Wa[1:2] != ["CONSTRAINT"] and not in_down:
                        flag("DROP-WITHOUT-ACK", "DROP COLUMN on %s loses its data; acknowledge with -- ddl-lint: allow drop-without-ack <reason>" % tbl)
                elif a0 == "RENAME":
                    flag("RENAME-WITHOUT-ACK", "RENAME on %s breaks every running reader of the old name; acknowledge with -- ddl-lint: allow rename-without-ack <reason>" % tbl)
                elif a0 == "SET" and (Wa[1:2] in (["TABLESPACE"], ["LOGGED"], ["UNLOGGED"]) or Wa[1:3] == ["ACCESS", "METHOD"]):
                    flag("BLOCKING-MAINTENANCE", "ALTER TABLE %s SET %s rewrites the table under ACCESS EXCLUSIVE" % (tbl, Wa[1]))
                elif a0 == "OWNER":
                    flag("PRIVILEGED-STATEMENT", "OWNER TO changes who owns %s" % tbl)
                elif a0 == "VALIDATE":
                    if in_tx and key in nv_tx:
                        flag("CONSTRAINT-NOT-VALID", "VALIDATE CONSTRAINT in the same transaction as the ADD ... NOT VALID on %s keeps the strong lock of the ADD through the whole validation scan: COMMIT first" % tbl)
                elif a0 == "ENABLE" and (Wa[1:4] == ["ROW", "LEVEL", "SECURITY"] or (Wa[1:2] == ["TRIGGER"] and len(a) == 3 and a[2].k in ("w", "q") and Wa[2] not in ("ALL", "USER"))):
                    pass
                elif a0 == "FORCE" and Wa[1:4] == ["ROW", "LEVEL", "SECURITY"]:
                    pass
                elif a0 in ("ENABLE", "DISABLE") or (a0 == "NO" and Wa[1:2] == ["FORCE"]):
                    flag("PRIVILEGED-STATEMENT", "ALTER TABLE %s %s: it switches off (or weakens, or changes the mode of) row security, a trigger, a rule or foreign-key enforcement; only ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY and ENABLE TRIGGER <name> are allowed" % (tbl, " ".join(x for x in Wa[:4] if x)))
                elif a0 in ("RESET", "REPLICA", "CLUSTER") or (a0 == "SET" and (Wa[1:2] == ["WITHOUT"] or (len(a) > 1 and a[1].k == "p" and a[1].v == "("))):
                    pass
                else:
                    unknown("ALTER TABLE action %s" % (a0 or "?"))
        elif w0 == "ALTER":
            if W[1:2] in (["ROLE"], ["USER"], ["GROUP"], ["EXTENSION"]) or W[1:3] == ["DEFAULT", "PRIVILEGES"]:
                flag("PRIVILEGED-STATEMENT", "ALTER %s: roles, privileges and extensions are the bootstrap's business" % (W[1] or "?"))
            elif W[1:2] == ["SYSTEM"]:
                flag("SETTING-CHANGE", "ALTER SYSTEM changes the server's configuration")
            elif "RENAME" in W[2:] and W[1] in ("INDEX", "SEQUENCE", "VIEW", "SCHEMA", "TYPE", "DOMAIN", "FUNCTION", "MATERIALIZED", "PROCEDURE"):
                flag("RENAME-WITHOUT-ACK", "RENAME breaks every running reader of the old name; acknowledge with -- ddl-lint: allow rename-without-ack <reason>")
            else:
                unknown("ALTER %s" % (W[1] or "?"))
        elif w0 == "DROP":
            i = 1
            kind = W[i]
            if kind == "MATERIALIZED":
                i += 1
            i += 1
            conc = W[i:i + 1] == ["CONCURRENTLY"]
            i += conc
            if W[i:i + 2] == ["IF", "EXISTS"]:
                i += 2
            key, _ = qname(t, i)
            if kind == "INDEX" and in_tx and conc:
                flag("CONCURRENTLY-IN-TRANSACTION", "DROP INDEX CONCURRENTLY inside an explicit transaction block; the server refuses it")
            if kind == "TABLE":
                existing_ddl = key not in created
            elif kind == "INDEX":
                existing_ddl = True
            if kind in ("ROLE", "USER", "GROUP", "OWNED", "EXTENSION"):
                flag("PRIVILEGED-STATEMENT", "DROP %s: roles and extensions are the bootstrap's business" % kind)
            elif not in_down and not (kind == "INDEX" and conc):
                flag("DROP-WITHOUT-ACK", "DROP %s %s loses its object (a DROP INDEX without CONCURRENTLY also blocks the table); acknowledge with -- ddl-lint: allow drop-without-ack <reason>" % (kind, ".".join(key) if key else "?"))
        elif w0 == "TRUNCATE":
            existing_ddl = True
            if not in_down:
                flag("DROP-WITHOUT-ACK", "TRUNCATE loses the table's data, takes ACCESS EXCLUSIVE and cannot be undone by a later step; acknowledge with -- ddl-lint: allow drop-without-ack <reason>")
        elif w0 in ("UPDATE", "DELETE"):
            i = 2 if w0 == "DELETE" and W[1:2] == ["FROM"] else 1
            i += W[i:i + 1] == ["ONLY"]
            key, _ = qname(t, i)
            if key not in created and "WHERE" not in words(depth0(t)):
                flag("UNBOUNDED-DML", "%s without WHERE rewrites or empties the whole table in one statement and one transaction" % w0)
        elif w0 == "INSERT":
            pass
        elif w0 == "COMMENT":
            if W[1:2] != ["ON"]:
                unknown("COMMENT without ON")
        elif w0 in ("GRANT", "REVOKE"):
            d0 = words(depth0(t))
            if "ON" not in d0 or (w0 == "GRANT" and "PUBLIC" in d0):
                flag("PRIVILEGED-STATEMENT", "%s of a role membership, or a GRANT to PUBLIC, changes who may do what outside this file" % w0)
        elif w0 in ("REINDEX", "CLUSTER", "LOCK", "VACUUM", "REFRESH"):
            conc = "CONCURRENTLY" in W
            if w0 == "REINDEX":
                existing_ddl = True
                if in_tx and conc:
                    flag("CONCURRENTLY-IN-TRANSACTION", "REINDEX CONCURRENTLY inside an explicit transaction block; the server refuses it")
                elif not conc:
                    flag("BLOCKING-MAINTENANCE", "REINDEX without CONCURRENTLY blocks writes (and reads of the index) for the whole rebuild")
            elif w0 == "REFRESH":
                if W[1:3] != ["MATERIALIZED", "VIEW"]:
                    unknown("REFRESH of something else")
                elif not conc:
                    flag("BLOCKING-MAINTENANCE", "REFRESH MATERIALIZED VIEW without CONCURRENTLY blocks every read of the view for the whole refresh")
            elif w0 == "VACUUM":
                if "FULL" in W:
                    existing_ddl = True
                    flag("BLOCKING-MAINTENANCE", "VACUUM FULL rewrites the table under ACCESS EXCLUSIVE")
            else:
                existing_ddl = True
                flag("BLOCKING-MAINTENANCE", "%s takes ACCESS EXCLUSIVE on the table (CLUSTER rewrites it)" % w0)
        elif w0 == "ANALYZE":
            pass
        elif w0 == "SELECT" and all(x.k in ("n", "s") or (x.k == "p" and x.v in ",") for x in t[1:]):
            pass    # a bare literal: it calls nothing
        elif w0 == "COPY":
            flag("FILE-ACCESS", "COPY reads or writes server files, runs a PROGRAM, or carries inline data this lint cannot tokenize")
        elif w0 in ("DO", "PREPARE", "EXECUTE", "CALL"):
            flag("DYNAMIC-SQL", "%s runs SQL this lint never reads (a block body, a prepared text, a routine)" % w0)
        else:
            unknown("a statement starting with %s" % (w0 or ("`%s`" % t[0].v[:20])))
        if existing_ddl and not (loc if loc is not None else sess):
            pending_lock.append((first, last))
    nolock = [a for a in allows if a["rule"] == "NO-LOCK-TIMEOUT"]
    if pending_lock:
        if nolock:
            for a in nolock:
                a["used"] = True
                suppressed.append((a["ln"], "NO-LOCK-TIMEOUT", a["reason"]))
        else:
            findings.append((pending_lock[0][0], "NO-LOCK-TIMEOUT", "DDL on an existing table with no effective SET lock_timeout (0, DEFAULT, RESET, a SET LOCAL outside a transaction or after its COMMIT, or over %d s do not count) before it: it queues behind a long transaction and blocks every later query" % (LOCK_MAX_MS // 1000)))
    for a in allows:
        if not a["used"]:
            findings.append((a["ln"], "UNUSED-SUPPRESSION", "the suppression of %s silences nothing (it belongs to the statement at its line, and that one has no such finding); delete it" % a["rule"]))
    return sorted(findings), sorted(set(suppressed))


def shown(p):
    return "".join(ch if ch.isprintable() else "?" for ch in p)


args = sys.argv[1:]
allow_empty = False
paths = []
opts = True
for a in args:
    if opts and a == "--":
        opts = False
    elif opts and a == "--allow-empty":
        allow_empty = True
    elif opts and a.startswith("-"):
        usage("unknown option " + a)
    else:
        paths.append(a)
if not paths:
    usage("no directory or file given")
files, errors = [], []
for p in paths:
    if os.path.isdir(p):
        for root, dirs, names in os.walk(p):
            dirs.sort()
            for d in dirs:
                full = os.path.join(root, d)
                if os.path.islink(full):
                    errors.append("%s is a symlink to a directory: it is not followed, so what is under it would go unscanned" % shown(full))
                elif d.lower().endswith(".sql"):
                    errors.append("%s is a directory named *.sql: its files would be scanned but the name says migration" % shown(full))
            files += [os.path.join(root, f) for f in sorted(names) if f.lower().endswith(".sql")]
    elif os.path.isfile(p):
        files.append(p)
    elif not os.path.exists(p):
        pass  # a missing directory scans zero files; the zero-file rule below decides
    else:
        usage("not a file or directory: " + shown(p))
bad, nsupp = 0, 0
for f in files:
    try:
        with open(f, "rb") as fh:
            raw = fh.read().decode("utf-8")
        found, supp = lint(f, raw)
    except (OSError, UnicodeDecodeError) as e:
        errors.append("cannot read %s: %s" % (shown(f), e))
        continue
    except LexError as e:
        errors.append("cannot tokenize %s: %s" % (shown(f), e))
        continue
    for ln, rule, why in found:
        print("FAIL %s %s:%d: %s" % (rule, shown(f), ln, why))
        bad += 1
    for ln, rule, reason in supp:
        print("SUPPRESSED %s %s:%d: %s" % (rule, shown(f), ln, reason))
        nsupp += 1
for e in errors:
    print("db-migration-lint: " + e, file=sys.stderr)
if errors:
    print("db-migration-lint: ERROR (%d files could not be judged: a lint that could not read is not a pass)" % len(errors))
    sys.exit(2)
if not files:
    if allow_empty:
        print("db-migration-lint: scanned 0 files (--allow-empty: no migrations to lint under %s)" % " ".join(shown(p) for p in paths))
        sys.exit(0)
    print("FAIL EMPTY: scanned 0 files under %s; a lint that scans nothing is not a pass (pass --allow-empty if there are truly no migrations)" % " ".join(shown(p) for p in paths))
    sys.exit(1)
if bad:
    print("db-migration-lint: RED (%d findings in %d files, %d suppressed)" % (bad, len(files), nsupp))
    sys.exit(1)
print("db-migration-lint: OK (%d files, %d suppressed)" % (len(files), nsupp))
PY
