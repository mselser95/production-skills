#!/usr/bin/env python3
# mysql_migration_lint.py - a TEXT lint of MariaDB/MySQL migrations for the DDL and statements that lock, rewrite, silently change or destroy.
#
#   python3 -B -I mysql_migration_lint.py [--allow-empty] [--server-config=FILE] DIR_OR_FILE [DIR_OR_FILE ...]
#
# Scans every *.sql file under each DIR (recursive) and each FILE given. The file is TOKENISED first (backtick identifiers, '...' and "..." strings with
# backslash and doubled-quote escapes, `#`, `-- ` and `/* */` comments, `/*! ... */` and `/*M! ... */` executable comments, the client's DELIMITER command):
# a rule never fires on, and is never satisfied by, text inside a comment, a string or a quoted identifier. Executable comments are the exception that
# proves the point: the server RUNS their content, so it is read as code (and flagged, EXEC-COMMENT).
#
# ZERO FILES SCANNED IS A FAILURE (exit 1), never a pass. `--allow-empty` says so on stdout (a module that ships no migrations of its own).
#
# Rules (each finding: `FAIL <RULE> file:line: reason`; exit 1 if any). Observed on the pinned MariaDB 12.3.3 unless marked "documented":
#   ALGORITHM-MISSING        ALTER TABLE / CREATE INDEX on a table not created earlier in the file, without ALGORITHM=INSTANT|INPLACE|NOCOPY: the server
#                            picks one itself and falls back to a table COPY silently; an explicit ALGORITHM makes it refuse instead (error 1846)
#   LOCK-MISSING             the same statements without LOCK=NONE|SHARED; the DROP INDEX statement takes neither clause on MariaDB 12.3.3 (space- or comma-separated, `=` spaced or not, one clause or both: all error 1064, seen) and is always a finding here: use ALTER TABLE ... DROP INDEX (LOCK=EXCLUSIVE, DEFAULT: also a finding)
#   ALGORITHM-COPY           ALGORITHM=COPY: an explicit table rebuild; needs an acknowledgement
#   ADD-COLUMN-NOT-NULL-NO-DEFAULT   ADD COLUMN ... NOT NULL with no DEFAULT on an existing table: it SUCCEEDS and fills every row with the type's zero value (0, '')
#   COLUMN-TYPE-CHANGE       MODIFY / CHANGE COLUMN on an existing table: INPLACE and INSTANT refuse a type change (error 1846), the default path copies the table
#                            and can truncate; a staged plan (new column, backfill, switch, drop later) is the safe form
#   DROP-WITHOUT-ACK         DROP TABLE / DATABASE / SCHEMA / COLUMN: data loss
#   TRUNCATE-WITHOUT-ACK     TRUNCATE: commits implicitly and cannot be rolled back (seen: ROLLBACK after TRUNCATE leaves the table empty)
#   RENAME-WITHOUT-ACK       RENAME TABLE / ALTER ... RENAME: a running application still uses the old name
#   DDL-IN-TRANSACTION       DDL between START TRANSACTION / BEGIN and COMMIT: the server commits implicitly first (seen: the INSERT before the ALTER survives ROLLBACK)
#   DDL-WITH-DATA            DDL and INSERT/UPDATE/DELETE/REPLACE (on a table not created in the file) in one file: DDL is not transactional, a failing data step leaves the DDL applied
#   FK-ADD-COPIES           ADD FOREIGN KEY on an existing table with foreign_key_checks on: ALGORITHM=INPLACE is refused (1846), the default path COPIES
#   FK-ADD-UNVALIDATED       ADD FOREIGN KEY with foreign_key_checks off (the only way to run it INPLACE) and no orphan-count step on that table earlier in the file: the key is then
#                            added over existing orphan rows without a word (seen). An orphan-count step is a SELECT with COUNT and either NOT EXISTS or LEFT JOIN ... IS NULL, with the table in a FROM or JOIN and every foreign-key column
#                            named somewhere in it (LIMIT: it does not check that the column sits in the predicate, nor that the count is acted on: the migration cannot branch)
#   CLIENT-COMMAND / UNTERMINATED-COMMENT / SQL-MODE-CHANGE   places where the mysql client reads the text differently from this lint (seen against the pinned client): a backslash command
#                            (\\g ends the statement, \\! runs a shell command), an unterminated /* comment, SET sql_mode (NO_BACKSLASH_ESCAPES changes where a string ends)
#                            SQL-MODE-CHANGE reads the NAME of every assigned variable (quoted or not, any scope spelling, any item of a list, SET STATEMENT, `:=`) and refuses sql_mode,
#                            character_set_client / _connection / _results, collation_connection, SET NAMES / CHARACTER SET / CHARSET, and a SET whose name it cannot read
#   UNTERMINATED-LITERAL     an open '...', "..." or `...`; INTEGRITY-SWITCH-OFF  SET sql_log_bin / unique_checks / foreign_key_checks / innodb_strict_mode / sql_safe_updates / autocommit to 0|OFF|FALSE
#                            (suppressible; foreign_key_checks = 0 around an ADD FOREIGN KEY, restored to 1, is exempt). `SET STATEMENT ... FOR <stmt>` lints <stmt> as its own statement.
#                            A suppression is a `--` / `#` LINE comment only (inside /* */ it is a BAD-SUPPRESSION).
#   BODY SCOPE: one `allow` = one rule on ONE statement; inside a body it sits directly before the statement it covers (or trails it); above the definition it covers the definition only. ROUTINE-RUNS-DDL (DDL in a body),
#                            REPLACES-DEFINITION (CREATE OR REPLACE), SYSTEM-SCHEMA-READ (mysql / information_schema / performance_schema / sys in a view, a body, or a top-level statement that reads rows; at top level `mysql` is MYSQL-SCHEMA-READ, unsuppressible) are suppressible; any FLUSH but PRIVILEGES is unrecognised.
#   BODIES: a CREATE PROCEDURE / FUNCTION / TRIGGER body is split into statements and each goes through the same rules (body syntax: BEGIN/END, labels, DECLARE, IF, CASE, loops, LEAVE, RETURN, SIGNAL, cursors); an unknown
#                            construct is UNRECOGNISED-STATEMENT. EVENT-REFUSED: CREATE / ALTER EVENT. INTEGRITY-SWITCH-OFF exempts foreign_key_checks = 0 only around ONLY ADD FOREIGN KEY statements restored to 1.
#   UNSUPPRESSIBLE: CLIENT-COMMAND, UNTERMINATED-COMMENT, UNTERMINATED-LITERAL, SQL-MODE-CHANGE, UNRECOGNISED-STATEMENT, UNRECOGNISED-ALTER (the lint did not read what runs), EVENT-REFUSED, MYSQL-SCHEMA-READ (a top-level read of `mysql.*` prints hashes into the job log): an `allow` naming one is BAD-SUPPRESSION and waives nothing
#   ALTER-IGNORE             ALTER IGNORE TABLE: silently DELETES rows that violate a new unique key (seen with ALGORITHM=COPY; INPLACE is refused)
#   UNRECOGNISED-ALTER       an ALTER TABLE specification this lint does not know (FORCE, PARTITION BY, REMOVE PARTITIONING, ...) on an existing table: closed world, it is refused until acknowledged
#   UNRECOGNISED-STATEMENT   a statement kind outside the lint's allow list (CALL, PREPARE/EXECUTE, ALTER VIEW, CREATE SERVER, ...): it cannot be judged
#   OPTIMIZE-TABLE / CREATE-TABLE-AS-SELECT / INSERT-SELECT-UNBOUNDED / UNIQUE-ADD-ON-POPULATED   a rebuild (seen: "recreate + analyze"), a whole-table copy in one statement,
#                            an INSERT ... SELECT with neither WHERE nor LIMIT, a UNIQUE index or key added to an existing table (fails on the first duplicate, error 1062, after the build)
#   ENGINE-CHARSET-CHANGE    ALTER TABLE ENGINE= / CONVERT TO CHARACTER SET / DEFAULT CHARSET / COLLATE, ALTER DATABASE CHARACTER SET / COLLATE: rebuilds or silently changes semantics
#   ACCOUNT-STATEMENT        GRANT / REVOKE / CREATE|ALTER|DROP|RENAME USER / CREATE|DROP ROLE / SET PASSWORD / SET ROLE / FLUSH PRIVILEGES: accounts belong to the bootstrap, not a migration
#   SET-GLOBAL               SET GLOBAL / PERSIST / @@global.: a server-wide setting changed by a schema migration
#   DEFINER-OBJECT           DEFINER=, CREATE VIEW/PROCEDURE/FUNCTION without SQL SECURITY INVOKER, CREATE TRIGGER/EVENT: they run with the definer's rights (documented)
#   UNBOUNDED-DML            UPDATE / DELETE with neither WHERE nor LIMIT (on a table not created in the file)
#   EXEC-COMMENT             `/*! ... */` or `/*M! ... */`: the server executes the content (seen); not a comment
#   FILE-ACCESS              LOAD DATA / LOAD XML / INTO OUTFILE / INTO DUMPFILE / LOAD_FILE()
#   DDL-NO-LOCK-WAIT-TIMEOUT DDL on an existing table with no `SET [SESSION] lock_wait_timeout = N` (1..300) before the first one, and no `--server-config=FILE` (a my.cnf-style file whose `lock_wait_timeout = N` bounds the server; the module's check, its Makefile
#                            target and its selftest all pass conf/10-hardening.cnf: ONE code path): the default is 86400 s (seen),
#                            so the DDL queues behind any long transaction for a day and every later query queues behind it
# A table made by `CREATE TABLE IF NOT EXISTS` counts as EXISTING (it may have been there already).
# Suppression: `-- ddl-lint: allow <rule> <reason of 10+ characters>` (or after `#`) belongs to exactly ONE statement: the one with code on the comment's own line, else the one
# whose lines contain it, else the NEXT one. For DDL-NO-LOCK-WAIT-TIMEOUT it may be anywhere in the file. A suppression without a reason is itself a finding
# (NO-REASON) and suppresses nothing; an unknown rule name is a finding (UNKNOWN-RULE); a suppression that silences nothing is a finding (UNUSED-SUPPRESSION). Every suppression that
# did silence a finding is printed (`SUPPRESSED <rule> file:line: reason`) and counted in the last line.
#
# WHAT IT CANNOT SEE: prepared statements and dynamic SQL (PREPARE ... FROM @s), what a called routine or a prepared statement runs (PREPARE / EXECUTE / CALL are refused), expressions in a body, a statement split
# across files, a server-wide or --init-command sql_mode (a SET of it in the file is SQL-MODE-CHANGE), that a table is big or busy,
# `-- ` inside a client-side `\\` command, the version gating of `/*!NNNNN` (it is read as code whatever NNNNN is).
# Exit: 0 clean / 1 findings or nothing scanned / 2 usage, unreadable file, python3 missing.
import os, re, sys
sys.dont_write_bytecode = True   # a lint that imports a sibling must never leave a __pycache__ in the tree it checks

RULES = ("ALGORITHM-MISSING", "LOCK-MISSING", "ALGORITHM-COPY", "ADD-COLUMN-NOT-NULL-NO-DEFAULT", "COLUMN-TYPE-CHANGE", "DROP-WITHOUT-ACK",
         "TRUNCATE-WITHOUT-ACK", "RENAME-WITHOUT-ACK", "DDL-IN-TRANSACTION", "DDL-WITH-DATA", "FK-ADD-COPIES", "ENGINE-CHARSET-CHANGE",
         "ACCOUNT-STATEMENT", "SET-GLOBAL", "DEFINER-OBJECT", "UNBOUNDED-DML", "EXEC-COMMENT", "FILE-ACCESS", "DDL-NO-LOCK-WAIT-TIMEOUT",
         "ALTER-IGNORE", "UNRECOGNISED-ALTER", "UNRECOGNISED-STATEMENT", "FK-ADD-UNVALIDATED", "OPTIMIZE-TABLE", "CREATE-TABLE-AS-SELECT", "INSERT-SELECT-UNBOUNDED",
         "UNIQUE-ADD-ON-POPULATED", "CLIENT-COMMAND", "UNTERMINATED-COMMENT", "SQL-MODE-CHANGE", "UNTERMINATED-LITERAL", "INTEGRITY-SWITCH-OFF", "EVENT-REFUSED", "ROUTINE-RUNS-DDL", "REPLACES-DEFINITION", "SYSTEM-SCHEMA-READ", "MYSQL-SCHEMA-READ")
MIN_REASON = 10
SERVER_LWT = None   # set by --server-config FILE: the server itself bounds lock_wait_timeout (conf/10-hardening.cnf)
KNOWN_FIRST = {"SET", "START", "BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE", "SELECT", "SHOW", "INSERT", "UPDATE", "DELETE", "REPLACE", "CREATE", "ALTER",
               "DROP", "TRUNCATE", "RENAME", "GRANT", "REVOKE", "FLUSH", "LOAD", "EXPLAIN", "DESCRIBE", "DESC", "OPTIMIZE"}
# the mariadb client's own commands (`help` on the pinned client lists them): at the START of a statement the client runs them as commands and then reads the next line as a NEW statement,
# so a lint that sees one statement ("use mysql\nDROP TABLE user;") is wrong about what runs. Verified one by one against the real client; refused
CLIENT_WORDS = {"charset", "clear", "connect", "delimiter", "edit", "ego", "exit", "go", "help", "nopager", "notee", "nowarning", "pager", "print", "prompt", "quit", "costs", "rehash",
                "sandbox", "source", "status", "system", "tee", "use", "warnings", "?", "resetconnection", "query_attributes"}
# the rules that mean "the client will run something other than what this lint read", or "the lint could not classify what it read": a parser differential. NO comment waives them
# (an `allow` naming one is a BAD-SUPPRESSION finding and silences nothing): a human can judge a risk the lint understood, never one it did not see
UNSUPPRESSIBLE = ("CLIENT-COMMAND", "UNTERMINATED-COMMENT", "UNTERMINATED-LITERAL", "SQL-MODE-CHANGE", "UNRECOGNISED-STATEMENT", "UNRECOGNISED-ALTER", "EVENT-REFUSED", "MYSQL-SCHEMA-READ")
# integrity switches: a SET of one of these to 0 / OFF in a migration (the message says why each matters)
INTEGRITY_SWITCHES = {"sql_log_bin": "the change is NOT written to the binary log: replicas and point-in-time recovery diverge from the primary",
                      "unique_checks": "unique keys are not checked: duplicate rows are stored and the index is then wrong",
                      "foreign_key_checks": "foreign keys are not checked: orphan rows can be written or kept",
                      "innodb_strict_mode": "invalid table options are downgraded to warnings and silently changed",
                      "sql_safe_updates": "the guard against UPDATE / DELETE without a key or LIMIT is off",
                      "autocommit": "every following statement joins one open transaction instead of committing: a failure rolls back or leaves work uncommitted"}
# the variables that change how the client and the server READ the text that follows: a SET of one is a parser differential
LEXING_VARS = {"sql_mode", "character_set_client", "character_set_connection", "character_set_results", "collation_connection"}
SCOPE_WORDS = {"GLOBAL", "SESSION", "LOCAL", "PERSIST", "PERSIST_ONLY", "ONE_SHOT"}
NO_VARIABLE_FIRST = {"TRANSACTION", "PASSWORD", "ROLE", "DEFAULT", "RESOURCE"}   # SET forms that assign no variable (the account ones have their own rule)
CREATE_KINDS = {"TABLE", "INDEX", "VIEW", "PROCEDURE", "FUNCTION", "TRIGGER", "EVENT", "DATABASE", "SCHEMA", "SEQUENCE"}
SUPP = []   # (rule, path, line, reason) of every suppression that silenced a finding
ALLOW = re.compile(r"ddl-lint:\s*allow\b\s*(\S*)\s*(.*)$", re.I)


class Tok:
    __slots__ = ("kind", "text", "line")

    def __init__(self, kind, text, line):
        self.kind, self.text, self.line = kind, text, line


def tokenize(raw, comments, findings_exec):
    """-> list of statements; a statement is (start_line, end_line, [Tok]). comments gets (line, text, code_before_on_line)."""
    stmts, cur = [], []
    delim, i, n, line = ";", 0, len(raw), 1
    line_has_code = False
    first_line = None
    last_line = 1

    def end_stmt():
        nonlocal cur, first_line
        if cur:
            stmts.append((cur[0].line, last_line, cur))
        cur, first_line = [], None

    def add(kind, text, ln):
        nonlocal line_has_code, last_line
        cur.append(Tok(kind, text, ln)); line_has_code = True; last_line = ln

    while i < n:
        c = raw[i]
        if c == "\n":
            line += 1; line_has_code = False; i += 1; continue
        if c in " \t\r\f\v":
            i += 1; continue
        # DELIMITER client command: only at the start of a statement
        if not cur and raw[i:i + 9].lower() == "delimiter" and i + 9 < n and raw[i + 9] in " \t":
            j = raw.find("\n", i)
            j = n if j < 0 else j
            nd = raw[i + 9:j].strip()
            if nd:
                delim = nd
            i = j; continue
        if raw.startswith(delim, i) and delim:
            end_stmt(); i += len(delim); continue
        if c == "#" or (raw.startswith("--", i) and (i + 2 >= n or raw[i + 2] in " \t\r\n\f\v")):
            j = raw.find("\n", i); j = n if j < 0 else j
            comments.append((line, raw[i:j], line_has_code)); i = j; continue
        if raw.startswith("/*", i):
            j = raw.find("*/", i + 2)
            if j < 0:
                add("bad", "/*", line); i = n; continue
            body = raw[i + 2:j]
            m = re.match(r"(!|M!)(\d{5,6})?", body)
            if m:
                findings_exec.append(line)
                sub_comments = []
                inner = tokenize(body[m.end():], sub_comments, [])
                for k_, (_, _, toks) in enumerate(inner):
                    for t in toks:
                        cur.append(Tok(t.kind, t.text, line))
                    last_line = line
                    if k_ < len(inner) - 1:
                        end_stmt()   # the client splits at a `;` inside /*! ... */ too (seen): so does the lint
                if body[m.end():].rstrip().endswith(delim):
                    end_stmt()   # the last `;` of the comment ends a statement as well
                line_has_code = True; last_line = line
            else:
                comments.append((line, raw[i:j + 2], line_has_code))
            line += raw.count("\n", i, j + 2); i = j + 2; continue
        if c in "'\"":
            j = i + 1
            while j < n:
                if raw[j] == "\\" and j + 1 < n:
                    j += 2; continue
                if raw[j] == c:
                    if j + 1 < n and raw[j + 1] == c:
                        j += 2; continue
                    break
                j += 1
            add("str", "", line)
            if j >= n:
                add("badlit", c, line)
            line += raw.count("\n", i, min(j + 1, n)); i = j + 1; continue
        if c == "`":
            j = i + 1; buf = []
            while j < n:
                if raw[j] == "`":
                    if j + 1 < n and raw[j + 1] == "`":
                        buf.append("`"); j += 2; continue
                    break
                buf.append(raw[j]); j += 1
            add("ident", "".join(buf), line)
            if j >= n:
                add("badlit", c, line)
            line += raw.count("\n", i, min(j + 1, n)); i = j + 1; continue
        m = re.match(r"[A-Za-z_$\u0080-￿][\w$\u0080-￿]*", raw[i:])
        if m:
            add("word", m.group(0), line); i += m.end(); continue
        m = re.match(r"@@?[A-Za-z_$][\w$.]*|\d+(?:\.\d+)?", raw[i:])
        if m:
            add("num" if m.group(0)[0].isdigit() else "word", m.group(0), line); i += m.end(); continue
        add("op", c, line); i += 1
    end_stmt()
    return stmts


def words(st):
    """upper-cased keywords; strings, quoted identifiers and numbers become placeholders that no keyword test can match"""
    out = []
    for t in st:
        out.append((t.text.upper() if t.text.isascii() else "<NONASCII>") if t.kind == "word" else ("<ID>" if t.kind == "ident" else ("<STR>" if t.kind == "str" else ("<N>" if t.kind == "num" else t.text))))
    return out


def split_top(toks):
    """split a token list at top-level commas"""
    parts, depth, cur = [], 0, []
    for t in toks:
        if t.kind == "op" and t.text == "(":
            depth += 1
        elif t.kind == "op" and t.text == ")":
            depth -= 1
        if depth == 0 and t.kind == "op" and t.text == ",":
            parts.append(cur); cur = []
        else:
            cur.append(t)
    parts.append(cur)
    return parts


def _sys_name(nt):
    """the tokens of ONE assigned name -> (kind, name): kind 'sys' (lower-cased, `@@`, scope prefix and backticks removed), 'user' (@x) or None (cannot be read)"""
    nt = list(nt)
    if any(not t.text.isascii() for t in nt):   # the server's case folding of a name is not python's: refuse, never normalise
        return None, ""
    while len(nt) > 1 and nt[0].kind == "word" and nt[0].text.upper() in SCOPE_WORDS:
        nt = nt[1:]
    if not nt or any(not (t.kind in ("word", "ident") or (t.kind == "op" and t.text in ".@")) for t in nt):
        return None, ""
    s = "".join(t.text for t in nt).lower()
    if s.startswith("@@"):
        s = s[2:]
    elif s.startswith("@"):
        return "user", s[1:]
    while True:
        m = re.match(r"(session|local|global|persist|persist_only)\.(.+)$", s)
        if not m:
            break
        s = m.group(2)
    return ("sys", s) if s else (None, "")


def lexing_change(toks):
    """a SET (or a `:=` assignment) that changes how the text that follows is read -> a reason, else None. A SET whose assigned variable cannot be read is a refusal too"""
    for k in range(1, len(toks) - 1):   # `@@var := x` anywhere
        if toks[k].kind == "op" and toks[k].text == ":" and toks[k + 1].kind == "op" and toks[k + 1].text == "=":
            j = k
            while j > 0 and (toks[j - 1].kind in ("word", "ident") or (toks[j - 1].kind == "op" and toks[j - 1].text in ".@")):
                j -= 1
            while j < k and not (toks[j].text.startswith("@") and toks[j].kind in ("word", "op")):
                j += 1
            kind, name = _sys_name(toks[j:k])
            if kind == "sys" and name in LEXING_VARS:
                return "`:=` assigns %s, which changes how the text that follows is read" % name
    if not toks or toks[0].kind != "word" or toks[0].text.upper() != "SET":
        return None
    body = toks[1:]
    if body and body[0].kind == "word" and body[0].text.upper() == "STATEMENT":   # SET STATEMENT v = x [, ...] FOR stmt
        depth, end = 0, len(body)
        for k, t in enumerate(body):
            if t.kind == "op" and t.text == "(": depth += 1
            elif t.kind == "op" and t.text == ")": depth -= 1
            elif depth == 0 and t.kind == "word" and t.text.upper() == "FOR": end = k; break
        body = body[1:end]
    for part in split_top(body):
        p = list(part)
        q = p
        while len(q) > 1 and q[0].kind == "word" and q[0].text.upper() in SCOPE_WORDS:
            q = q[1:]
        up = [t.text.upper() if t.kind == "word" else "" for t in q[:2]]
        if up[:1] in (["NAMES"], ["CHARSET"]) or up == ["CHARACTER", "SET"]:
            return "SET NAMES / CHARACTER SET / CHARSET changes the character set the client and server read the text with"
        if up[:1] and up[0] in NO_VARIABLE_FIRST:
            continue
        eq = next((k for k, t in enumerate(p) if t.kind == "op" and (t.text == "=" or (t.text == ":" and k + 1 < len(p) and p[k + 1].text == "="))), None)
        if eq is None:
            return "a SET whose assigned variable cannot be determined (no `name =` form)"
        kind, name = _sys_name(p[:eq])
        if kind is None:
            return "a SET whose assigned variable cannot be determined"
        if kind == "sys" and name in LEXING_VARS:
            return "SET %s changes how the client and server read the text that follows" % name
    return None


ROUTINE_KINDS = ("PROCEDURE", "FUNCTION", "TRIGGER", "EVENT")
SYSTEM_SCHEMAS = ("mysql", "information_schema", "performance_schema", "sys")


def _account_end(toks, k):
    """toks[k] is DEFINER: the index after `DEFINER = account`"""
    n = len(toks)
    k += 1
    if k < n and toks[k].kind == "op" and toks[k].text == "=": k += 1
    if k < n:
        t = toks[k]; k += 1
        if t.kind == "word" and t.text.upper() == "CURRENT_USER":
            if k + 1 < n and toks[k].text == "(" and toks[k + 1].text == ")": k += 2
        elif k < n and toks[k].kind == "op" and toks[k].text == "@": k += 2
        elif k < n and toks[k].kind == "word" and toks[k].text.startswith("@"): k += 1
    return k


def create_kind(toks):
    """the object kind of a CREATE / ALTER, read from its FIXED position after CREATE [OR REPLACE] [DEFINER = acct] [AGGREGATE] [ALGORITHM = x] [SQL SECURITY x] [TEMPORARY|UNIQUE|...]: never by looking for a kind
    word among the first words (a procedure may be NAMED `table`). -> (index of the kind word, KIND)"""
    n = len(toks)
    up = lambda k: toks[k].text.upper() if k < n and toks[k].kind == "word" and toks[k].text.isascii() else ""
    if up(0) not in ("CREATE", "ALTER"):
        return 0, ""
    k = 1
    if up(0) == "CREATE" and up(1) == "OR" and up(2) == "REPLACE": k = 3
    while k < n:
        w = up(k)
        if w == "DEFINER": k = _account_end(toks, k)
        elif w == "ALGORITHM": k += 3 if (k + 1 < n and toks[k + 1].text == "=") else 2
        elif w == "SQL" and up(k + 1) == "SECURITY": k += 3
        elif w in ("TEMPORARY", "UNIQUE", "FULLTEXT", "SPATIAL", "ONLINE", "AGGREGATE"): k += 1
        else: break
    return k, up(k)


def system_schemas_named(toks):
    """the system schemas a statement names as `schema.` (any case, quoted or not)"""
    return {t_.text.lower() for k_, t_ in enumerate(toks) if t_.kind in ("word", "ident") and t_.text.lower() in SYSTEM_SCHEMAS
            and k_ + 1 < len(toks) and toks[k_ + 1].kind == "op" and toks[k_ + 1].text == "."}


def reads_rows(toks, w0, ws):
    """a top-level statement that reads rows: SELECT, INSERT / REPLACE / UPDATE / DELETE (a subquery or INSERT ... SELECT), CREATE TABLE ... AS SELECT.
    GRANT / ALTER / DROP name a schema without reading it. A view and a routine body are judged by their own branch"""
    return w0 in ("SELECT", "INSERT", "REPLACE", "UPDATE", "DELETE") or (w0 == "CREATE" and "SELECT" in ws and create_kind(toks)[1] == "TABLE")


def routine_kind(toks):
    """CREATE / ALTER of a PROCEDURE, FUNCTION, TRIGGER or EVENT -> that word, else None"""
    kind = create_kind(toks)[1]
    return kind if kind in ROUTINE_KINDS else None


CHAR_PAIRS = (("LANGUAGE", "SQL"), ("CONTAINS", "SQL"), ("NO", "SQL"), ("NOT", "DETERMINISTIC"))


def split_routine(toks, kind):
    """-> (header tokens, body tokens) of a CREATE PROCEDURE / FUNCTION / TRIGGER; body None when it cannot be located (the closed world then refuses it)"""
    n = len(toks)
    up = lambda k: toks[k].text.upper() if k < n and toks[k].kind == "word" and toks[k].text.isascii() else ""
    if kind == "TRIGGER":
        for k in range(n - 2):
            if up(k) == "FOR" and up(k + 1) == "EACH" and up(k + 2) == "ROW":
                b = k + 3
                if up(b) in ("FOLLOWS", "PRECEDES"):
                    b += 2
                return (toks[:b], toks[b:]) if b < n else (toks, None)
        return toks, None
    k = next((x for x in range(n) if up(x) == kind), None)
    p = next((x for x in range(k or 0, n) if toks[x].kind == "op" and toks[x].text == "("), None) if k is not None else None
    if p is None:
        return toks, None
    depth, k = 0, p
    while k < n:
        if toks[k].kind == "op" and toks[k].text == "(": depth += 1
        elif toks[k].kind == "op" and toks[k].text == ")":
            depth -= 1
            if depth == 0: break
        k += 1
    k += 1
    while k < n:   # the characteristics, a closed list; the body starts at the first thing that is not one
        w = up(k)
        if w == "RETURNS":
            k += 2
            if up(k - 1) in ("DOUBLE", "CHARACTER", "NATIONAL", "LONG") and up(k) in ("PRECISION", "VARYING", "VARCHAR", "VARBINARY", "BLOB", "TEXT"): k += 1
            if k < n and toks[k].kind == "op" and toks[k].text == "(":
                d = 0
                while k < n:
                    if toks[k].kind == "op" and toks[k].text == "(": d += 1
                    elif toks[k].kind == "op" and toks[k].text == ")":
                        d -= 1
                        if d == 0: k += 1; break
                    k += 1
            while k < n:
                if up(k) in ("UNSIGNED", "SIGNED", "ZEROFILL", "BINARY", "ASCII", "UNICODE"): k += 1
                elif up(k) == "CHARACTER" and up(k + 1) == "SET": k += 3
                elif up(k) in ("CHARSET", "COLLATE"): k += 2
                else: break
        elif (w, up(k + 1)) in CHAR_PAIRS: k += 2
        elif w == "DETERMINISTIC": k += 1
        elif w in ("READS", "MODIFIES") and up(k + 1) == "SQL" and up(k + 2) == "DATA": k += 3
        elif w == "SQL" and up(k + 1) == "SECURITY" and up(k + 2) in ("DEFINER", "INVOKER"): k += 3
        elif w == "COMMENT" and k + 1 < n and toks[k + 1].kind == "str": k += 2
        else: break
    return (toks[:k], toks[k:]) if k < n else (toks, None)


def _top(toks, word, start=0):
    """index of the first word `word` at paren depth 0 AND CASE ... END depth 0 (from `start`), else None: a THEN / DO inside a CASE expression is not the end of the condition"""
    d = c = 0
    for k in range(start, len(toks)):
        t = toks[k]
        if t.kind == "op" and t.text == "(": d += 1
        elif t.kind == "op" and t.text == ")": d -= 1
        elif d == 0 and t.kind == "word":
            u = t.text.upper()
            if u == word and c == 0: return k
            if u == "CASE": c += 1
            elif u == "END" and c > 0: c -= 1
    return None


def body_statement(p):
    """one `;`-separated piece of a routine body -> (consumed, statement): the control words it peeled off (END, DECLARE, LEAVE, RETURN, labels, IF ... THEN ...) and the tokens of the statement left, or None. An unknown
    construct is returned as it is: its first word is not a statement the lint knows, so it is UNRECOGNISED-STATEMENT. INVARIANT: consumed + statement is exactly the piece (no token is ever skipped); if it is not, the piece is returned
    whole and refused"""
    p0 = list(p); p = list(p0); cons = []
    stmt = None
    while p:
        t0 = p[0]
        w = t0.text.upper() if t0.kind == "word" and t0.text.isascii() else ""
        if len(p) > 1 and t0.kind in ("word", "ident") and p[1].kind == "op" and p[1].text == ":" and not (len(p) > 2 and p[2].kind == "op" and p[2].text == "="):
            cons += p[:2]; p = p[2:]; continue   # label:
        if w in ("BEGIN", "ELSE", "LOOP", "REPEAT"):
            cons.append(p[0]); p = p[1:]; continue
        if w in ("END", "UNTIL", "LEAVE", "ITERATE", "RETURN", "SIGNAL", "RESIGNAL", "OPEN", "FETCH", "CLOSE", "GET"):
            return p0, None
        if w in ("IF", "ELSEIF", "WHEN", "CASE"):
            k = _top(p, "THEN", 1)
            if k is None: stmt = p; break
            cons += p[:k + 1]; p = p[k + 1:]; continue
        if w in ("WHILE", "FOR"):
            k = _top(p, "DO", 1)
            if k is None: stmt = p; break
            cons += p[:k + 1]; p = p[k + 1:]; continue
        if w == "DECLARE":
            h = next((k for k in range(min(len(p), 6)) if p[k].kind == "word" and p[k].text.upper() == "HANDLER"), None)
            if h is None or h + 1 >= len(p) or p[h + 1].text.upper() != "FOR":
                return p0, None   # a variable, condition or cursor: carries no statement
            k = h + 2
            while k < len(p):   # the condition list of the handler, then its action
                c = p[k].text.upper() if p[k].kind == "word" else ""
                k += 2 if c == "NOT" else (3 if c == "SQLSTATE" and k + 1 < len(p) and p[k + 1].text.upper() == "VALUE" else (2 if c == "SQLSTATE" else 1))
                if k < len(p) and p[k].kind == "op" and p[k].text == ",": k += 1; continue
                break
            cons += p[:k]; p = p[k:]
            if not p: return p0, None
            continue
        stmt = p; break
    if stmt is None:
        return p0, None
    if cons + stmt != p0:
        return [], p0
    return cons, stmt


def body_trace(body):
    """-> [(piece, consumed, statement or None)] for the `;`-separated pieces of a body"""
    out, d, cur = [], 0, []
    for t in body:
        if t.kind == "op" and t.text == "(": d += 1
        elif t.kind == "op" and t.text == ")": d -= 1
        if d == 0 and t.kind == "op" and t.text == ";":
            out.append(cur); cur = []
        else:
            cur.append(t)
    out.append(cur)
    return [(p, *body_statement(p)) for p in out]


def _expand(sl, el, toks, first, cx, in_body, hdr_of=-1, depth=0):
    out, orig, inbody, bodydef, defs = cx
    def push(a, b, tk, g=first):
        out.append((a, b, tk)); orig.append(g); inbody.append(in_body); bodydef.append(hdr_of)
    cur = toks
    while True:   # SET STATEMENT v = x FOR <stmt>: the SET part, then <stmt> (recursively)
        fk = None
        if len(cur) >= 2 and cur[0].kind == "word" and cur[0].text.upper() == "SET" and cur[1].kind == "word" and cur[1].text.upper() == "STATEMENT":
            d = 0
            for k, t in enumerate(cur):
                if t.kind == "op" and t.text == "(": d += 1
                elif t.kind == "op" and t.text == ")": d -= 1
                elif d == 0 and k >= 2 and t.kind == "word" and t.text.upper() == "FOR": fk = k; break
        if fk is None:
            break
        push(sl, el, cur[:fk])
        cur = cur[fk + 1:] or [Tok("word", "FOR", sl)]   # an empty inner statement is unrecognised
    kind = routine_kind(cur)
    if kind in ("PROCEDURE", "FUNCTION", "TRIGGER", "EVENT") and cur[0].text.upper() == "CREATE" and depth < 20:
        if kind == "EVENT":
            push(sl, el, cur)   # refused whole (EVENT-REFUSED): its body is not read
            return
        hdr, body = split_routine(cur, kind)
        hi = len(out)
        push(sl, hdr[-1].line, hdr)
        if body is None:   # a routine whose body cannot be located is refused: the closed world
            push(sl, el, [Tok("word", "<BODY-NOT-FOUND>", sl)])
            return
        dd = {"hdr_last": hdr[-1].line, "body_last": body[-1].line if body else hdr[-1].line, "stream": hdr + body, "starts": {}, "groups": []}
        defs.append(dd)
        for _piece, _cons, stmt in body_trace(body):
            if not stmt:
                continue
            g = len(out)
            dd["starts"][id(stmt[0])] = g; dd["groups"].append((g, stmt[0].line, stmt[-1].line))
            _expand(stmt[0].line, stmt[-1].line, stmt, g, cx, True, hi, depth + 1)
        return
    push(sl, el, cur)


def expand_statements(stmts):
    """-> (statements, origin, in_body, body_def, defs): `SET STATEMENT ... FOR <stmt>` becomes two statements and a routine / trigger definition becomes its header plus every statement of its body, each through the same
    per-statement rules. origin[i] is the first entry of i's group (the suppression target: ONE allow = ONE statement, a body statement is its own group); in_body[i] marks a statement that is part of a definition (it
    does not run in the migration); body_def[i] is the index of its definition's header; defs lists, per definition, the token stream and the groups of the body (where an allow inside it can attach)"""
    cx = ([], [], [], [], [])
    for sl, el, toks in stmts:
        _expand(sl, el, toks, len(cx[0]), cx, False)
    return cx


def set_assignments(toks):
    """-> [(name, value_tokens)] of the readable `name = value` items of a SET (SET STATEMENT ... FOR included); unreadable items are skipped (lexing_change refuses them)"""
    if not toks or toks[0].kind != "word" or toks[0].text.upper() != "SET":
        return []
    body = toks[1:]
    if body and body[0].kind == "word" and body[0].text.upper() == "STATEMENT":
        depth, end = 0, len(body)
        for k, t in enumerate(body):
            if t.kind == "op" and t.text == "(": depth += 1
            elif t.kind == "op" and t.text == ")": depth -= 1
            elif depth == 0 and t.kind == "word" and t.text.upper() == "FOR": end = k; break
        body = body[1:end]
    out = []
    for p in split_top(body):
        eq = next((k for k, t in enumerate(p) if t.kind == "op" and (t.text == "=" or (t.text == ":" and k + 1 < len(p) and p[k + 1].text == "="))), None)
        if eq is None:
            continue
        kind, name = _sys_name(p[:eq])
        if kind == "sys":
            out.append((name, [t for t in p[eq + 1:] if not (t.kind == "op" and t.text == "=")]))
    return out


def switch_value(vt):
    """'off' / 'on' / None of the value tokens of an integrity switch"""
    if len(vt) != 1:
        return None
    t = vt[0].text.upper()
    if vt[0].kind in ("num", "word") and t in ("0", "OFF", "FALSE"):
        return "off"
    if vt[0].kind in ("num", "word") and t in ("1", "ON", "TRUE"):
        return "on"
    return None


def has(ws, *seq):
    n = len(seq)
    return any(ws[i:i + n] == list(seq) for i in range(len(ws) - n + 1))


def name_of(toks):
    """the (last component of the) table name in the token list, lower-cased"""
    out = []
    for t in toks:
        if t.kind in ("word", "ident"):
            out.append(t.text.lower())
        elif t.kind == "op" and t.text == ".":
            continue
        else:
            break
    return out[-1] if out else ""


def table_after(ws, toks, start):
    """-> (the last component of the (possibly db-qualified, quoted, spaced) table name, lower-cased; index after the name)"""
    j = start
    while j < len(ws) and ws[j] in ("IF", "NOT", "EXISTS", "ONLINE", "IGNORE", "ONLY", "TEMPORARY"):
        j += 1
    names, k = [], j
    while k < len(toks) and toks[k].kind in ("word", "ident"):
        names.append(toks[k].text.lower()); k += 1
        if k < len(toks) and toks[k].kind == "op" and toks[k].text == ".":
            k += 1; continue
        break
    return (names[-1] if names else ""), k


DDL_START = {"CREATE", "ALTER", "DROP", "TRUNCATE", "RENAME"}
ONLINE_OK = ("INSTANT", "INPLACE", "NOCOPY")


def spec_kind(ws):
    """classify one ALTER TABLE specification (upper-cased words)"""
    if not ws:
        return ""
    if ws[0] == "ALGORITHM": return "ALGORITHM"
    if ws[0] == "LOCK": return "LOCK"
    if ws[0] in ("WAIT", "NOWAIT"): return "WAIT"
    if ws[0] == "ADD":
        rest = ws[1:]
        if rest and rest[0] == "IF" and rest[1:3] == ["NOT", "EXISTS"]:
            rest = rest[3:]
        if rest and rest[0] == "COLUMN":
            return "ADD-COLUMN"
        if rest and rest[0] in ("INDEX", "KEY", "UNIQUE", "FULLTEXT", "SPATIAL", "PRIMARY", "CONSTRAINT", "FOREIGN", "CHECK", "PERIOD", "SYSTEM", "VECTOR"):
            if "FOREIGN" in rest[:4] and "KEY" in rest[:5]:
                return "ADD-FK"
            return "ADD-INDEX"
        return "ADD-COLUMN"
    if ws[0] == "DROP":
        r = ws[1:]
        if r and r[0] == "IF" and r[1:2] == ["EXISTS"]:
            r = r[2:]
        if r and r[0] in ("INDEX", "KEY", "CONSTRAINT", "FOREIGN", "PRIMARY", "CHECK", "PERIOD", "SYSTEM"):
            return "DROP-INDEX"
        return "DROP-COLUMN"
    if ws[0] in ("MODIFY", "CHANGE"): return "TYPE"
    if ws[0] == "RENAME":
        return "RENAME-INDEX" if len(ws) > 1 and ws[1] in ("INDEX", "KEY") else "RENAME"
    if ws[0] == "ENGINE" or ws[:2] == ["CONVERT", "TO"] or ws[:2] == ["DEFAULT", "CHARACTER"] or ws[:2] == ["DEFAULT", "CHARSET"] or ws[:2] == ["DEFAULT", "COLLATE"] \
            or ws[0] in ("COLLATE", "CHARSET") or ws[:2] == ["CHARACTER", "SET"]:
        return "ENGINE-CHARSET"
    if ws[0] == "ALTER": return "ALTER-ATTR"
    if ws[0] in ("COMMENT", "AUTO_INCREMENT"): return "META"
    return "OTHER"


def fk_cols(sp):
    """the column names of `[CONSTRAINT x] FOREIGN KEY [name] (a, b) REFERENCES ...` in a spec's tokens, lower-cased"""
    ws = [t.text.upper() if t.kind == "word" else "" for t in sp]
    try:
        i = ws.index("FOREIGN")
    except ValueError:
        return []
    j = next((k for k in range(i, len(sp)) if sp[k].kind == "op" and sp[k].text == "("), None)
    cols = []
    while j is not None and j + 1 < len(sp) and not (sp[j + 1].kind == "op" and sp[j + 1].text == ")"):
        j += 1
        if sp[j].kind in ("word", "ident"): cols.append(sp[j].text.lower())
    return cols


def lint_file(path, raw, out):
    comments, ex = [], []
    stmts = tokenize(raw, comments, ex)
    stmts, orig, inbody, bodydef, defs = expand_statements(stmts)
    findings = []   # (rule, stmt_index or None, line, reason)
    created, lock_set_line = set(), None
    fk_off = False
    orphan_steps = []   # (tables in FROM/JOIN, every word) of each orphan-count SELECT
    saw_ddl_existing = False
    in_tx = False
    ddl_lines, dml_lines = [], []

    def add(rule, idx, line, reason):
        findings.append((rule, idx, line, reason))

    for line in ex:
        add("EXEC-COMMENT", None, line, "an executable comment (/*! or /*M!): the server RUNS its content, it is not a comment")
    first_existing_ddl = None
    switch_offs, switch_ons = [], []   # (stmt, line, name) / (stmt, name)
    snap = None
    orphan_idx = []   # statements that are an orphan-count step
    for idx, (sl, el, toks) in enumerate(stmts):
        if snap is not None:   # a statement of a routine / trigger body does not run in the migration: it leaves no mark on the file-level state
            saw_ddl_existing, first_existing_ddl, in_tx, nd_, nm_, lock_set_line, fk_off, cr_, no_, ni_ = snap
            del ddl_lines[nd_:]; del dml_lines[nm_:]; del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_); snap = None
        if inbody[idx]:
            snap = (saw_ddl_existing, first_existing_ddl, in_tx, len(ddl_lines), len(dml_lines), lock_set_line, fk_off, set(created), len(orphan_steps), len(orphan_idx))
        ws = words(toks)
        if not ws:
            continue
        w0 = ws[0]
        if any(t.kind == "badlit" for t in toks):
            add("UNTERMINATED-LITERAL", idx, sl, "an unterminated '...', \"...\" or `...`: the client waits for the closing quote and the lint cannot see where the statement ends")
        if any(t.kind == "bad" for t in toks):
            add("UNTERMINATED-COMMENT", idx, sl, "an unterminated /* ... */ comment: the client sends the text after it, the lint cannot see where the statement ends")
        if any(t.kind == "op" and t.text == "\\" for t in toks):
            add("CLIENT-COMMAND", idx, sl, "a backslash outside a string: a mysql client command (\\g ends the statement, \\! runs a shell command, seen): the text after it is a different statement than the lint reads")
        for nm, vt in set_assignments(toks):
            if nm in INTEGRITY_SWITCHES:
                sw = switch_value(vt)
                if sw == "off":
                    switch_offs.append((idx, sl, nm))
                elif sw == "on" and not inbody[idx]:   # a restore inside a body does not run in the migration
                    switch_ons.append((idx, nm))
        lex = lexing_change(toks)
        if lex:
            add("SQL-MODE-CHANGE", idx, sl, "%s (NO_BACKSLASH_ESCAPES: the client then splits `'a\\'; SELECT 2;` differently from this lint, seen)" % lex)
        if inbody[idx] and w0 in DDL_START and ws[1:2] != ["TEMPORARY"] and ws[1:3] != ["TEMPORARY", "TABLE"]:
            hd_ = bodydef[idx]
            add("ROUTINE-RUNS-DDL", hd_, stmts[hd_][0], "the body holds DDL (line %d: %s ...): whoever calls the routine runs it; review the caller (the body statement is judged by its own rules as well)" % (sl, " ".join(ws[:3])))
        ss_ = system_schemas_named(toks)
        if ss_ and (inbody[idx] or (w0 in ("CREATE", "ALTER") and create_kind(toks)[1] == "VIEW")):
            add("SYSTEM-SCHEMA-READ", idx, sl, "a view or routine body reads a system schema (mysql, information_schema, performance_schema, sys): it exposes accounts and server state to whoever may call it")
        elif ss_ and not inbody[idx] and reads_rows(toks, w0, ws):
            if "mysql" in ss_:
                add("MYSQL-SCHEMA-READ", idx, sl, "a statement reads `mysql.*` (accounts, password hashes): the output lands in the job log; no migration needs it")
            else:
                add("SYSTEM-SCHEMA-READ", idx, sl, "a statement reads a system schema (%s): server state in the job log (reading information_schema to check a column exists is the legitimate use: allow it with a reason)" % ", ".join(sorted(ss_)))
        if routine_kind(toks) == "EVENT":
            add("EVENT-REFUSED", idx, sl, "CREATE / ALTER EVENT: the scheduler runs the body later with the definer's rights, outside any migration review"); continue
        if w0.lower() in CLIENT_WORDS:
            add("CLIENT-COMMAND", idx, sl, "`%s` at the start of a statement is a mysql CLIENT command (seen against the pinned client): it runs as a command and the next line starts a new statement the lint does not see" % w0.lower()); continue
        if w0 not in KNOWN_FIRST:
            add("UNRECOGNISED-STATEMENT", idx, sl, "a statement this lint does not know (%s ...): it cannot be judged, so it is refused until acknowledged" % w0); continue
        # transaction state
        if w0 == "BEGIN" and ws not in (["BEGIN"], ["BEGIN", "WORK"]):
            add("UNRECOGNISED-STATEMENT", idx, sl, "BEGIN followed by more than WORK (BEGIN NOT ATOMIC ...): a compound statement whose body this lint does not read"); continue
        if w0 == "START" and ws[1:2] == ["TRANSACTION"] or (w0 == "BEGIN" and (len(ws) == 1 or ws[1:2] == ["WORK"])):
            in_tx = True; continue
        if w0 in ("COMMIT", "ROLLBACK"):
            in_tx = False; continue
        # session settings
        if w0 == "SET":
            if any(x in ws for x in ("GLOBAL", "PERSIST", "PERSIST_ONLY")) or any(x.startswith(("@@GLOBAL.", "@@PERSIST.")) for x in ws):
                add("SET-GLOBAL", idx, sl, "a server-wide setting changed by a migration")
            if "PASSWORD" in ws[:3] or ws[1:2] == ["ROLE"] or ws[1:3] == ["DEFAULT", "ROLE"]:
                add("ACCOUNT-STATEMENT", idx, sl, "an account/role statement in a migration")
            if any(nm_ == "foreign_key_checks" and switch_value(vt_) == "off" for nm_, vt_ in set_assignments(toks)):
                fk_off = True
            if "LOCK_WAIT_TIMEOUT" in ws and "GLOBAL" not in ws:
                nums = [t.text for t in toks if t.kind == "num"]
                if nums and nums[-1].isdigit() and 1 <= int(nums[-1]) <= 300 and lock_set_line is None:
                    lock_set_line = sl
            continue
        if w0 == "FLUSH" and ws[:2] != ["FLUSH", "PRIVILEGES"]:
            add("UNRECOGNISED-STATEMENT", idx, sl, "FLUSH %s: closes tables, locks them or rotates logs for the whole server; it cannot be judged, so it is refused" % " ".join(ws[1:3])); continue
        if w0 in ("GRANT", "REVOKE") or (w0 in ("CREATE", "ALTER", "DROP", "RENAME") and ws[1:2] in (["USER"], ["ROLE"])) or ws[:2] == ["FLUSH", "PRIVILEGES"]:
            add("ACCOUNT-STATEMENT", idx, sl, "accounts and grants belong to the bootstrap, not to a migration"); continue
        if "OUTFILE" in ws or "DUMPFILE" in ws or ws[:2] in (["LOAD", "DATA"], ["LOAD", "XML"]) or any(ws[i] == "LOAD_FILE" for i in range(len(ws))):
            add("FILE-ACCESS", idx, sl, "server-side file access (LOAD DATA / INTO OUTFILE / LOAD_FILE)")
        if w0 == "SELECT" and "COUNT" in ws and (("NOT" in ws and "EXISTS" in ws) or ("LEFT" in ws and "JOIN" in ws and "NULL" in ws)):
            tabs, k_ = set(), 0
            while k_ < len(ws):
                if ws[k_] in ("FROM", "JOIN"):
                    nm_, k2_ = table_after(ws, toks, k_ + 1)
                    if nm_: tabs.add(nm_)
                k_ += 1
            orphan_idx.append(idx)
            orphan_steps.append((tabs, {t.text.lower() for t in toks if t.kind in ("word", "ident")}))   # an orphan-count step
        if "DEFINER" in ws:
            add("DEFINER-OBJECT", idx, sl, "DEFINER= makes the object run with that account's rights")
        is_ddl = w0 in DDL_START
        if w0 == "CREATE":
            j, kind = create_kind(toks)
            if ws[1:3] == ["OR", "REPLACE"]:
                add("REPLACES-DEFINITION", idx, sl, "CREATE OR REPLACE replaces a live object (a table, view, routine or trigger) in one statement: its previous definition (and, for a table, its rows) is gone")
            if kind in ("VIEW", "PROCEDURE", "FUNCTION"):
                if not has(ws, "SQL", "SECURITY", "INVOKER"):
                    add("DEFINER-OBJECT", idx, sl, "CREATE %s without SQL SECURITY INVOKER runs with the creator's rights" % kind)
            elif kind in ("TRIGGER", "EVENT"):
                add("DEFINER-OBJECT", idx, sl, "a %s always runs with its definer's rights" % kind.lower())
            if kind not in CREATE_KINDS:
                add("UNRECOGNISED-STATEMENT", idx, sl, "CREATE %s: a kind this lint does not know" % (kind or "?")); continue
            if kind == "TABLE":
                if ws[j + 1:j + 4] == ["IF", "NOT", "EXISTS"]:
                    nm, _ = table_after(ws, toks, j + 1)
                    created_new = False
                else:
                    nm, _ = table_after(ws, toks, j + 1)
                    created_new = True
                if "SELECT" in ws:
                    add("CREATE-TABLE-AS-SELECT", idx, sl, "CREATE TABLE ... SELECT copies a whole table in one statement (no keys, no constraints, long lock on the source)")
                if created_new:
                    created.add(nm)
                continue
            if kind == "INDEX":
                k = j + 1
                nm_idx, kk = table_after(ws, toks, k)
                # find ON <table>
                try:
                    o = ws.index("ON")
                    tbl, kk2 = table_after(ws, toks, o + 1)
                except ValueError:
                    tbl = ""
                if tbl and tbl not in created:
                    saw_ddl_existing = True
                    if first_existing_ddl is None: first_existing_ddl = (idx, sl)
                    online_clauses(ws, add, idx, sl, "CREATE INDEX")
                    if "UNIQUE" in ws[:4]:
                        add("UNIQUE-ADD-ON-POPULATED", idx, sl, "a UNIQUE index on a populated table fails on the first duplicate (error 1062) after a long build: count duplicates first")
                if in_tx: add("DDL-IN-TRANSACTION", idx, sl, "DDL inside a transaction commits implicitly")
                ddl_lines.append(sl); continue
        if w0 == "ALTER" and ws[1:2] in (["DATABASE"], ["SCHEMA"]):
            if any(x in ws for x in ("CHARACTER", "CHARSET", "COLLATE")):
                add("ENGINE-CHARSET-CHANGE", idx, sl, "a database character set / collation change")
            ddl_lines.append(sl); continue
        if w0 == "ALTER" and any(ws[i] == "TABLE" for i in range(1, min(len(ws), 4))):
            if "IGNORE" in ws[1:3]:
                add("ALTER-IGNORE", idx, sl, "ALTER IGNORE silently DELETES rows that violate a new unique key (seen: ALGORITHM=COPY removed a duplicate row; INPLACE is refused)")
            ti = ws.index("TABLE")
            tbl, k = table_after(ws, toks, ti + 1)
            on_new = tbl in created
            specs = split_top(toks[k:])
            kinds = []
            for sp in specs:
                kinds.append((spec_kind(words(sp)), words(sp), sp))
            ddl_lines.append(sl)
            if in_tx: add("DDL-IN-TRANSACTION", idx, sl, "DDL inside a transaction commits implicitly")
            if not on_new:
                saw_ddl_existing = True
                if first_existing_ddl is None: first_existing_ddl = (idx, sl)
                real = [x for x in kinds if x[0] not in ("ALGORITHM", "LOCK", "WAIT", "RENAME", "OTHER", "")]
                if real:
                    online_clauses_specs(kinds, add, idx, sl)
                for kd, sw, sp in kinds:
                    if kd == "OTHER":
                        add("UNRECOGNISED-ALTER", idx, sl, "an alteration this lint does not know (%s ...): prove it is online or acknowledge it" % " ".join(sw[:3]))
                    if kd == "ADD-INDEX" and ("UNIQUE" in sw[:4] or "PRIMARY" in sw[:3]):
                        add("UNIQUE-ADD-ON-POPULATED", idx, sl, "a UNIQUE / PRIMARY KEY added to a populated table fails on the first duplicate (error 1062): count duplicates first")
                    if kd == "ADD-COLUMN" and has(sw, "NOT", "NULL") and not any(x in sw for x in ("DEFAULT", "AUTO_INCREMENT", "GENERATED", "AS", "SERIAL")):
                        add("ADD-COLUMN-NOT-NULL-NO-DEFAULT", idx, sl, "ADD COLUMN ... NOT NULL without DEFAULT fills every existing row with the zero value")
                    if kd == "TYPE":
                        add("COLUMN-TYPE-CHANGE", idx, sl, "MODIFY/CHANGE COLUMN rebuilds the table (INPLACE/INSTANT refuse a type change) and can truncate")
                    if kd == "DROP-COLUMN":
                        add("DROP-WITHOUT-ACK", idx, sl, "DROP COLUMN destroys data")
                    if kd == "RENAME":
                        add("RENAME-WITHOUT-ACK", idx, sl, "renaming a table in place breaks every running client")
                    if kd == "ENGINE-CHARSET":
                        add("ENGINE-CHARSET-CHANGE", idx, sl, "engine / character set / collation change rebuilds the table or changes comparisons")
                    if kd == "ADD-FK":
                        if not fk_off:
                            add("FK-ADD-COPIES", idx, sl, "ADD FOREIGN KEY with foreign_key_checks=1 cannot run INPLACE (error 1846): the table is copied. With foreign_key_checks=0 it runs INPLACE but checks NO existing row: count the orphans first (a SELECT COUNT ... LEFT JOIN ... IS NULL or NOT EXISTS on this table, earlier in the file)")
                        elif not any(tbl in tabs and all(c in wset for c in fk_cols(sp)) for tabs, wset in orphan_steps):
                            add("FK-ADD-UNVALIDATED", idx, sl, "foreign_key_checks is off and no orphan-count step on %s precedes it: existing orphan rows are never checked (seen: the key was added over an orphan)" % tbl)
            continue
        if w0 == "DROP":
            kind = ws[1] if len(ws) > 1 else ""
            if kind == "INDEX":
                try:
                    o = ws.index("ON"); tbl, _ = table_after(ws, toks, o + 1)
                except ValueError:
                    tbl = ""
                if tbl and tbl not in created:
                    saw_ddl_existing = True
                    if first_existing_ddl is None: first_existing_ddl = (idx, sl)
                    add("ALGORITHM-MISSING", idx, sl, "a DROP INDEX statement cannot carry ALGORITHM/LOCK on MariaDB 12.3.3 (every spelling is error 1064, seen; MySQL 8 has the clause): use ALTER TABLE ... DROP INDEX x, ALGORITHM=INPLACE, LOCK=NONE")
            elif kind != "INDEX" and kind not in ("TABLE", "DATABASE", "SCHEMA"):
                add("DROP-WITHOUT-ACK", idx, sl, "DROP %s removes an object other code may rely on" % (kind or "?"))
            elif kind in ("TABLE", "DATABASE", "SCHEMA"):
                tbl, _ = table_after(ws, toks, 2 + (1 if ws[2:3] == ["TEMPORARY"] else 0))
                add("DROP-WITHOUT-ACK", idx, sl, "DROP %s destroys data" % kind)
                if kind == "TABLE" and tbl not in created:
                    saw_ddl_existing = True
                    if first_existing_ddl is None: first_existing_ddl = (idx, sl)
            ddl_lines.append(sl)
            if in_tx: add("DDL-IN-TRANSACTION", idx, sl, "DDL inside a transaction commits implicitly")
            continue
        if w0 == "ALTER":
            add("UNRECOGNISED-STATEMENT", idx, sl, "ALTER %s: a kind this lint does not know" % (ws[1] if len(ws) > 1 else "?")); continue
        if w0 == "OPTIMIZE":
            add("OPTIMIZE-TABLE", idx, sl, "OPTIMIZE TABLE rebuilds the table (seen: \"doing recreate + analyze instead\") and locks it")
            saw_ddl_existing = True
            if first_existing_ddl is None: first_existing_ddl = (idx, sl)
            ddl_lines.append(sl); continue
        if w0 == "TRUNCATE":
            add("TRUNCATE-WITHOUT-ACK", idx, sl, "TRUNCATE commits implicitly and cannot be rolled back")
            saw_ddl_existing = True
            if first_existing_ddl is None: first_existing_ddl = (idx, sl)
            ddl_lines.append(sl)
            if in_tx: add("DDL-IN-TRANSACTION", idx, sl, "DDL inside a transaction commits implicitly")
            continue
        if w0 == "RENAME" and ws[1:2] == ["TABLE"]:
            add("RENAME-WITHOUT-ACK", idx, sl, "RENAME TABLE breaks every running client that uses the old name")
            saw_ddl_existing = True
            if first_existing_ddl is None: first_existing_ddl = (idx, sl)
            ddl_lines.append(sl)
            if in_tx: add("DDL-IN-TRANSACTION", idx, sl, "DDL inside a transaction commits implicitly")
            continue
        if w0 in ("UPDATE", "DELETE", "INSERT", "REPLACE"):
            depth0 = []
            d = 0
            for t, wd in zip(toks, ws):
                if wd == "(": d += 1
                elif wd == ")": d -= 1
                elif d == 0: depth0.append(wd)
            if w0 in ("INSERT", "REPLACE") and "SELECT" in ws and "WHERE" not in depth0 and "LIMIT" not in depth0:
                add("INSERT-SELECT-UNBOUNDED", idx, sl, "%s ... SELECT with neither WHERE nor LIMIT copies every row of the source in one statement" % w0)
            if w0 in ("UPDATE", "DELETE"):
                if "WHERE" not in depth0 and "LIMIT" not in depth0:
                    tgt, _ = table_after(ws, toks, 2 if w0 == "DELETE" and ws[1:2] == ["FROM"] else 1)
                    if tgt not in created:
                        add("UNBOUNDED-DML", idx, sl, "%s with neither WHERE nor LIMIT touches every row in one statement" % w0)
            tgt, _ = table_after(ws, toks, 2 if (w0 in ("DELETE", "INSERT", "REPLACE") and ws[1:2] in (["FROM"], ["INTO"], ["IGNORE"])) else 1)
            if tgt not in created:
                dml_lines.append(sl)
    if snap is not None:
        saw_ddl_existing, first_existing_ddl, in_tx, nd_, nm_, lock_set_line, fk_off, cr_, no_, ni_ = snap
        del ddl_lines[nd_:]; del dml_lines[nm_:]; del orphan_steps[no_:]; del orphan_idx[ni_:]; created.clear(); created.update(cr_)
    # DDL-WITH-DATA: the first DML after a DDL
    if ddl_lines and dml_lines:
        add("DDL-WITH-DATA", None, dml_lines[0], "DDL and data changes in one file: DDL is not transactional, a failing data step leaves the DDL applied")
    # integrity switches off. The one documented form is exempt: foreign_key_checks = 0, then ONLY `ALTER TABLE ... ADD [CONSTRAINT ...] FOREIGN KEY` statements, then the restore to 1 in this file, with an
    # orphan-count step before it (FK-ADD-UNVALIDATED judges what each key adds). Anything else between the two is a finding that names it
    def only_fk_add(tk):
        w_ = words(tk)
        if w_[:1] != ["ALTER"] or "TABLE" not in w_[1:4]:
            return False
        tbl_, k_ = table_after(w_, tk, w_.index("TABLE") + 1)
        parts = [words(sp) for sp in split_top(tk[k_:])]
        return bool(parts) and all(("FOREIGN" in pw and "KEY" in pw and pw[:1] == ["ADD"]) or pw[:1] in (["ALGORITHM"], ["LOCK"]) for pw in parts) and any("FOREIGN" in pw for pw in parts)
    for si, sl_, nm in switch_offs:
        why = ""
        if nm == "foreign_key_checks":
            ri = next((o_ for o_, n_ in switch_ons if o_ > si and n_ == nm), None)
            if ri is None:
                why = "; it is never restored to 1 in this file"
            elif not any(o_ < si for o_ in orphan_idx):
                why = "; no orphan-count step comes before it"
            else:
                between = list(range(si + 1, ri))
                bad_ = next((b_ for b_ in between if not only_fk_add(stmts[b_][2])), None)
                if not between:
                    why = "; it is restored with no ADD FOREIGN KEY in between"
                elif bad_ is not None:
                    why = "; the statement at line %d (%s ...) runs while checks are off" % (stmts[bad_][0], " ".join(words(stmts[bad_][2])[:3]))
                else:
                    continue
        add("INTEGRITY-SWITCH-OFF", si, sl_, "%s is turned off: %s%s" % (nm, INTEGRITY_SWITCHES[nm], why))
    # lock_wait_timeout
    if saw_ddl_existing and first_existing_ddl is not None:
        if (lock_set_line is None or lock_set_line > first_existing_ddl[1]) and not (SERVER_LWT is not None and 1 <= SERVER_LWT <= 300):
            add("DDL-NO-LOCK-WAIT-TIMEOUT", None, first_existing_ddl[1], "no `SET [SESSION] lock_wait_timeout = N` (1..300) before the first DDL on an existing table; the default is 86400 s")
    # suppressions: one rule on ONE statement; counted, listed, and an unused one is a finding
    allows = []   # [rule, target, line, reason, used]
    spans = [(s_, e_) for s_, e_, _ in stmts]
    for ln, text, before in comments:
        m = ALLOW.search(text)
        if not m:
            continue
        if text.startswith("/*"):
            out.append(("BAD-SUPPRESSION", path, ln, "a suppression is a `--` or `#` line comment: inside a /* */ block comment it waives nothing")); continue
        rule, reason = m.group(1), m.group(2).strip().rstrip("*/").strip()
        if rule not in RULES:
            out.append(("UNKNOWN-RULE", path, ln, "suppression names an unknown rule %r" % rule)); continue
        if rule in UNSUPPRESSIBLE:
            out.append(("BAD-SUPPRESSION", path, ln, "%s means the client reads something other than what this lint read (or the lint could not classify it): no comment waives it" % rule)); continue
        if len(reason) < MIN_REASON:
            out.append(("NO-REASON", path, ln, "a suppression needs a reason of at least %d characters; it suppresses nothing" % MIN_REASON)); continue
        tgt = None
        if rule == "DDL-NO-LOCK-WAIT-TIMEOUT":
            tgt = "file"
        else:
            dd = next((d_ for d_ in defs if d_["hdr_last"] < ln <= d_["body_last"]), None)
            if dd is not None:
                # inside a routine / trigger body: ONE allow covers ONE body statement. A trailing allow covers the first statement on its line; an own-line allow covers the statement whose first token is
                # the very next token after it (an allow before BEGIN, IF or a label covers nothing: it is UNUSED)
                if before:
                    tgt = next((g_ for g_, s_, e_ in dd["groups"] if s_ <= ln <= e_), None)
                else:
                    nt = next((t_ for t_ in dd["stream"] if t_.line > ln), None)
                    tgt = dd["starts"].get(id(nt)) if nt is not None else None
            else:
                for k, (s_, e_) in enumerate(spans):
                    if s_ <= ln <= e_: tgt = k; break
                if tgt is None and not before:
                    for k, (s_, e_) in enumerate(spans):
                        if s_ > ln: tgt = k; break
        allows.append([rule, tgt, ln, reason, False])
    for rule, idx, line, reason in findings:
        k = orig[idx] if idx is not None else None
        if idx is None and rule != "DDL-NO-LOCK-WAIT-TIMEOUT":
            k = next((k_ for k_, (s_, e_) in enumerate(spans) if s_ <= line <= e_), None)
        hit = next((a for a in allows if a[0] == rule and (a[1] == "file" or (k is not None and a[1] == k))), None)
        if hit:
            hit[4] = True; SUPP.append((rule, path, hit[2], hit[3])); continue
        out.append((rule, path, line, reason))
    for a in allows:
        if not a[4]:
            out.append(("UNUSED-SUPPRESSION", path, a[2], "this suppression of %s matches no finding on its statement: remove it" % a[0]))


def online_clauses(ws, add, idx, sl, what):
    algo = None; lock = None
    for i, x in enumerate(ws):
        if x == "ALGORITHM":
            algo = ws[i + 2] if ws[i + 1:i + 2] == ["="] and i + 2 < len(ws) else (ws[i + 1] if i + 1 < len(ws) else "")
        if x == "LOCK":
            lock = ws[i + 2] if ws[i + 1:i + 2] == ["="] and i + 2 < len(ws) else (ws[i + 1] if i + 1 < len(ws) else "")
    judge(algo, lock, add, idx, sl, what)


def online_clauses_specs(kinds, add, idx, sl):
    algo = lock = None
    for kd, sw, _ in kinds:
        if kd == "ALGORITHM":
            algo = sw[2] if len(sw) > 2 and sw[1] == "=" else (sw[1] if len(sw) > 1 else "")
        if kd == "LOCK":
            lock = sw[2] if len(sw) > 2 and sw[1] == "=" else (sw[1] if len(sw) > 1 else "")
    judge(algo, lock, add, idx, sl, "ALTER TABLE")


def judge(algo, lock, add, idx, sl, what):
    if algo == "COPY":
        add("ALGORITHM-COPY", idx, sl, "%s with ALGORITHM=COPY rebuilds the whole table" % what)
    elif algo not in ONLINE_OK:
        add("ALGORITHM-MISSING", idx, sl, "%s without ALGORITHM=INSTANT|INPLACE|NOCOPY: the server may fall back to a table copy without telling you" % what)
    if lock not in ("NONE", "SHARED"):
        add("LOCK-MISSING", idx, sl, "%s without LOCK=NONE|SHARED (found %s)" % (what, lock or "none"))


def main(argv):
    allow_empty = False
    paths = []
    for a in argv:
        if a == "--allow-empty": allow_empty = True
        elif a.startswith("--server-config="):
            global SERVER_LWT
            try:
                sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
                import mysql_cnf   # the ONE option-file parser, shared with mysql-check.sh
                text = open(a.split("=", 1)[1], encoding="utf-8").read()
            except (OSError, ImportError) as e:
                print("mysql-migration-lint: --server-config: %s" % e, file=sys.stderr); return 2
            items, problems = mysql_cnf.entries(text)
            opts, more = mysql_cnf.effective(items, {"mysqld", "server"}, ("lock_wait_timeout",))
            if problems + more:
                print("mysql-migration-lint: --server-config refused: %s" % "; ".join(problems + more), file=sys.stderr); return 2
            v_ = opts.get("lock_wait_timeout")
            SERVER_LWT = int(v_) if v_ is not None and v_.isdigit() else None
        elif a.startswith("-"): print("usage: mysql_migration_lint.py [--allow-empty] DIR_OR_FILE ...", file=sys.stderr); return 2
        else: paths.append(a)
    if not paths:
        print("usage: mysql_migration_lint.py [--allow-empty] DIR_OR_FILE ...", file=sys.stderr); return 2
    files = []
    for p in paths:
        if os.path.isdir(p):
            for r, ds, fs in os.walk(p):
                ds.sort()
                files += [os.path.join(r, f) for f in sorted(fs) if f.endswith(".sql")]
        elif os.path.isfile(p):
            files.append(p)
        else:
            print("mysql-migration-lint: %s: no such file or directory" % p, file=sys.stderr); return 2
    out = []
    for f in files:
        try:
            raw = open(f, encoding="utf-8", errors="replace").read()
        except OSError as e:
            print("mysql-migration-lint: %s: %s" % (f, e), file=sys.stderr); return 2
        lint_file(f, raw, out)
    for rule, f, ln, why in sorted(out, key=lambda x: (x[1], x[2], x[0])):
        print("FAIL %s %s:%d: %s" % (rule, f, ln, why))
    if not files:
        if allow_empty:
            print("mysql-migration-lint: no .sql files scanned (--allow-empty)"); return 0
        print("FAIL NOTHING-SCANNED %s: no .sql file under it" % " ".join(paths)); return 1
    for rule, f, ln, why in sorted(SUPP, key=lambda x: (x[1], x[2])):
        print("SUPPRESSED %s %s:%d: %s" % (rule, f, ln, why))
    print("mysql-migration-lint: %d file(s), %d finding(s), %d suppression(s)" % (len(files), len(out), len(SUPP)))
    return 1 if out else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
