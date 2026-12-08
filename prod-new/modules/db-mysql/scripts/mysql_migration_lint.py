#!/usr/bin/env python3
# mysql_migration_lint.py - a TEXT lint of MariaDB/MySQL migrations for the DDL and statements that lock, rewrite, silently change or destroy.
#
#   python3 -B -I mysql_migration_lint.py [--allow-empty] DIR_OR_FILE [DIR_OR_FILE ...]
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
#   LOCK-MISSING             the same statements without LOCK=NONE|SHARED; the DROP INDEX statement has no such clauses (syntax error, seen) and is always a finding: use ALTER TABLE ... DROP INDEX (LOCK=EXCLUSIVE, DEFAULT: also a finding)
#   ALGORITHM-COPY           ALGORITHM=COPY: an explicit table rebuild; needs an acknowledgement
#   ADD-COLUMN-NOT-NULL-NO-DEFAULT   ADD COLUMN ... NOT NULL with no DEFAULT on an existing table: it SUCCEEDS and fills every row with the type's zero value (0, '')
#   COLUMN-TYPE-CHANGE       MODIFY / CHANGE COLUMN on an existing table: INPLACE and INSTANT refuse a type change (error 1846), the default path copies the table
#                            and can truncate; a staged plan (new column, backfill, switch, drop later) is the safe form
#   DROP-WITHOUT-ACK         DROP TABLE / DATABASE / SCHEMA / COLUMN: data loss
#   TRUNCATE-WITHOUT-ACK     TRUNCATE: commits implicitly and cannot be rolled back (seen: ROLLBACK after TRUNCATE leaves the table empty)
#   RENAME-WITHOUT-ACK       RENAME TABLE / ALTER ... RENAME: a running application still uses the old name
#   DDL-IN-TRANSACTION       DDL between START TRANSACTION / BEGIN and COMMIT: the server commits implicitly first (seen: the INSERT before the ALTER survives ROLLBACK)
#   DDL-WITH-DATA            DDL and INSERT/UPDATE/DELETE/REPLACE (on a table not created in the file) in one file: DDL is not transactional, a failing data step leaves the DDL applied
#   FK-ADD-COPIES            ADD FOREIGN KEY on an existing table with no `SET foreign_key_checks = 0` before it: ALGORITHM=INPLACE is refused (1846), the default path COPIES
#   ENGINE-CHARSET-CHANGE    ALTER TABLE ENGINE= / CONVERT TO CHARACTER SET / DEFAULT CHARSET / COLLATE, ALTER DATABASE CHARACTER SET / COLLATE: rebuilds or silently changes semantics
#   ACCOUNT-STATEMENT        GRANT / REVOKE / CREATE|ALTER|DROP|RENAME USER / CREATE|DROP ROLE / SET PASSWORD / SET ROLE / FLUSH PRIVILEGES: accounts belong to the bootstrap, not a migration
#   SET-GLOBAL               SET GLOBAL / PERSIST / @@global.: a server-wide setting changed by a schema migration
#   DEFINER-OBJECT           DEFINER=, CREATE VIEW/PROCEDURE/FUNCTION without SQL SECURITY INVOKER, CREATE TRIGGER/EVENT: they run with the definer's rights (documented)
#   UNBOUNDED-DML            UPDATE / DELETE with neither WHERE nor LIMIT (on a table not created in the file)
#   EXEC-COMMENT             `/*! ... */` or `/*M! ... */`: the server executes the content (seen); not a comment
#   FILE-ACCESS              LOAD DATA / LOAD XML / INTO OUTFILE / INTO DUMPFILE / LOAD_FILE()
#   DDL-NO-LOCK-WAIT-TIMEOUT DDL on an existing table with no `SET [SESSION] lock_wait_timeout = N` (1..300) before the first one: the default is 86400 s (seen),
#                            so the DDL queues behind any long transaction for a day and every later query queues behind it
# A table made by `CREATE TABLE IF NOT EXISTS` counts as EXISTING (it may have been there already).
# Suppression: `-- ddl-lint: allow <rule> <reason>` (or after `#`) belongs to exactly ONE statement: the one with code on the comment's own line, else the one
# whose lines contain it, else the NEXT one. For DDL-NO-LOCK-WAIT-TIMEOUT it may be anywhere in the file. A suppression without a reason is itself a finding
# (NO-REASON) and suppresses nothing; an unknown rule name is a finding (UNKNOWN-RULE).
#
# WHAT IT CANNOT SEE: prepared statements and dynamic SQL (PREPARE ... FROM @s), routine bodies (read as one statement, not entered), a statement split
# across files, a sql_mode of NO_BACKSLASH_ESCAPES or ANSI_QUOTES (strings are read with backslash escapes and "..." as a string), that a table is big or busy,
# whether SET foreign_key_checks is restored, `-- ` inside a client-side `\\` command, the version gating of `/*!NNNNN` (it is read as code whatever NNNNN is).
# Exit: 0 clean / 1 findings or nothing scanned / 2 usage, unreadable file, python3 missing.
import os, re, sys

RULES = ("ALGORITHM-MISSING", "LOCK-MISSING", "ALGORITHM-COPY", "ADD-COLUMN-NOT-NULL-NO-DEFAULT", "COLUMN-TYPE-CHANGE", "DROP-WITHOUT-ACK",
         "TRUNCATE-WITHOUT-ACK", "RENAME-WITHOUT-ACK", "DDL-IN-TRANSACTION", "DDL-WITH-DATA", "FK-ADD-COPIES", "ENGINE-CHARSET-CHANGE",
         "ACCOUNT-STATEMENT", "SET-GLOBAL", "DEFINER-OBJECT", "UNBOUNDED-DML", "EXEC-COMMENT", "FILE-ACCESS", "DDL-NO-LOCK-WAIT-TIMEOUT")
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
                for _, _, toks in inner:
                    for t in toks:
                        cur.append(Tok(t.kind, t.text, line))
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
            add("str", "", line); line += raw.count("\n", i, min(j + 1, n)); i = j + 1; continue
        if c == "`":
            j = i + 1; buf = []
            while j < n:
                if raw[j] == "`":
                    if j + 1 < n and raw[j + 1] == "`":
                        buf.append("`"); j += 2; continue
                    break
                buf.append(raw[j]); j += 1
            add("ident", "".join(buf), line); line += raw.count("\n", i, min(j + 1, n)); i = j + 1; continue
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
        out.append(t.text.upper() if t.kind == "word" else ("<ID>" if t.kind == "ident" else ("<STR>" if t.kind == "str" else ("<N>" if t.kind == "num" else t.text))))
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
    j = start
    while j < len(ws) and ws[j] in ("IF", "NOT", "EXISTS", "ONLINE", "IGNORE", "ONLY"):
        j += 1
    k = j
    while k < len(toks) and (toks[k].kind in ("word", "ident") or (toks[k].kind == "op" and toks[k].text == ".")):
        k += 1
        if k < len(toks) and not (toks[k].kind == "op" and toks[k].text == "."):
            break
    return name_of(toks[j:k]), k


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
    return "OTHER"


def lint_file(path, raw, out):
    comments, ex = [], []
    stmts = tokenize(raw, comments, ex)
    findings = []   # (rule, stmt_index or None, line, reason)
    created, lock_set_line = set(), None
    fk_off = False
    saw_ddl_existing = False
    in_tx = False
    ddl_lines, dml_lines = [], []

    def add(rule, idx, line, reason):
        findings.append((rule, idx, line, reason))

    for line in ex:
        add("EXEC-COMMENT", None, line, "an executable comment (/*! or /*M!): the server RUNS its content, it is not a comment")
    first_existing_ddl = None
    for idx, (sl, el, toks) in enumerate(stmts):
        ws = words(toks)
        if not ws:
            continue
        w0 = ws[0]
        # transaction state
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
            if "FOREIGN_KEY_CHECKS" in ws and any(x in ws for x in ("0", "OFF", "FALSE")) or ("FOREIGN_KEY_CHECKS" in ws and "<N>" in ws and toks[-1].text == "0"):
                fk_off = True
            if "LOCK_WAIT_TIMEOUT" in ws and "GLOBAL" not in ws:
                nums = [t.text for t in toks if t.kind == "num"]
                if nums and nums[-1].isdigit() and 1 <= int(nums[-1]) <= 300 and lock_set_line is None:
                    lock_set_line = sl
            continue
        if w0 in ("GRANT", "REVOKE") or (w0 in ("CREATE", "ALTER", "DROP", "RENAME") and ws[1:2] in (["USER"], ["ROLE"])) or ws[:2] == ["FLUSH", "PRIVILEGES"]:
            add("ACCOUNT-STATEMENT", idx, sl, "accounts and grants belong to the bootstrap, not to a migration"); continue
        if "OUTFILE" in ws or "DUMPFILE" in ws or ws[:2] in (["LOAD", "DATA"], ["LOAD", "XML"]) or any(ws[i] == "LOAD_FILE" for i in range(len(ws))):
            add("FILE-ACCESS", idx, sl, "server-side file access (LOAD DATA / INTO OUTFILE / LOAD_FILE)")
        if "DEFINER" in ws:
            add("DEFINER-OBJECT", idx, sl, "DEFINER= makes the object run with that account's rights")
        is_ddl = w0 in DDL_START
        if w0 == "CREATE":
            j = 1
            if ws[j:j + 2] == ["OR", "REPLACE"]: j += 2
            while j < len(ws) and ws[j] in ("TEMPORARY", "UNIQUE", "FULLTEXT", "SPATIAL", "ONLINE", "AGGREGATE", "ALGORITHM", "=", "UNDEFINED", "MERGE", "TEMPTABLE", "DEFINER", "SQL", "SECURITY", "INVOKER") and ws[j] != "":
                j += 1
                if ws[j - 1] in ("ALGORITHM",):
                    j += 2 if ws[j:j + 1] == ["="] else 1
            kind = ws[j] if j < len(ws) else ""
            if kind in ("VIEW", "PROCEDURE", "FUNCTION"):
                if not has(ws, "SQL", "SECURITY", "INVOKER"):
                    add("DEFINER-OBJECT", idx, sl, "CREATE %s without SQL SECURITY INVOKER runs with the creator's rights" % kind)
            elif kind in ("TRIGGER", "EVENT"):
                add("DEFINER-OBJECT", idx, sl, "a %s always runs with its definer's rights" % kind.lower())
            if kind == "TABLE":
                if ws[j + 1:j + 4] == ["IF", "NOT", "EXISTS"]:
                    nm, _ = table_after(ws, toks, j + 1)
                    created_new = False
                else:
                    nm, _ = table_after(ws, toks, j + 1)
                    created_new = True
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
                if in_tx: add("DDL-IN-TRANSACTION", idx, sl, "DDL inside a transaction commits implicitly")
                ddl_lines.append(sl); continue
        if w0 == "ALTER" and ws[1:2] in (["DATABASE"], ["SCHEMA"]):
            if any(x in ws for x in ("CHARACTER", "CHARSET", "COLLATE")):
                add("ENGINE-CHARSET-CHANGE", idx, sl, "a database character set / collation change")
            ddl_lines.append(sl); continue
        if w0 == "ALTER" and any(ws[i] == "TABLE" for i in range(1, min(len(ws), 4))):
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
                    if kd == "ADD-FK" and not fk_off:
                        add("FK-ADD-COPIES", idx, sl, "ADD FOREIGN KEY with foreign_key_checks=1 cannot run INPLACE: the table is copied (SET foreign_key_checks=0 first, validate separately)")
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
                    add("ALGORITHM-MISSING", idx, sl, "the DROP INDEX statement takes no ALGORITHM/LOCK clause (syntax error, seen): use ALTER TABLE ... DROP INDEX x, ALGORITHM=INPLACE, LOCK=NONE")
            elif kind in ("TABLE", "DATABASE", "SCHEMA"):
                tbl, _ = table_after(ws, toks, 2 + (1 if ws[2:3] == ["TEMPORARY"] else 0))
                add("DROP-WITHOUT-ACK", idx, sl, "DROP %s destroys data" % kind)
                if kind == "TABLE" and tbl not in created:
                    saw_ddl_existing = True
                    if first_existing_ddl is None: first_existing_ddl = (idx, sl)
            ddl_lines.append(sl)
            if in_tx: add("DDL-IN-TRANSACTION", idx, sl, "DDL inside a transaction commits implicitly")
            continue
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
            if w0 in ("UPDATE", "DELETE"):
                depth0 = []
                d = 0
                for t, wd in zip(toks, ws):
                    if wd == "(": d += 1
                    elif wd == ")": d -= 1
                    elif d == 0: depth0.append(wd)
                if "WHERE" not in depth0 and "LIMIT" not in depth0:
                    tgt, _ = table_after(ws, toks, 2 if w0 == "DELETE" and ws[1:2] == ["FROM"] else 1)
                    if tgt not in created:
                        add("UNBOUNDED-DML", idx, sl, "%s with neither WHERE nor LIMIT touches every row in one statement" % w0)
            tgt, _ = table_after(ws, toks, 2 if (w0 in ("DELETE", "INSERT", "REPLACE") and ws[1:2] in (["FROM"], ["INTO"], ["IGNORE"])) else 1)
            if tgt not in created:
                dml_lines.append(sl)
    # DDL-WITH-DATA: the first DML after a DDL
    if ddl_lines and dml_lines:
        add("DDL-WITH-DATA", None, dml_lines[0], "DDL and data changes in one file: DDL is not transactional, a failing data step leaves the DDL applied")
    # lock_wait_timeout
    if saw_ddl_existing and first_existing_ddl is not None:
        if lock_set_line is None or lock_set_line > first_existing_ddl[1]:
            add("DDL-NO-LOCK-WAIT-TIMEOUT", None, first_existing_ddl[1], "no `SET [SESSION] lock_wait_timeout = N` (1..300) before the first DDL on an existing table; the default is 86400 s")
    # suppressions
    allows = []   # (line, rule, target statement index or "file")
    spans = [(s, e) for s, e, _ in stmts]
    for ln, text, before in comments:
        m = ALLOW.search(text)
        if not m:
            continue
        rule, reason = m.group(1), m.group(2).strip().rstrip("*/").strip()
        if rule not in RULES:
            out.append(("UNKNOWN-RULE", path, ln, "suppression names an unknown rule %r" % rule)); continue
        if not reason:
            out.append(("NO-REASON", path, ln, "a suppression needs a reason; it suppresses nothing")); continue
        tgt = None
        if rule == "DDL-NO-LOCK-WAIT-TIMEOUT":
            tgt = "file"
        elif before:
            for k, (s, e) in enumerate(spans):
                if s <= ln <= e: tgt = k; break
        else:
            for k, (s, e) in enumerate(spans):
                if s <= ln <= e: tgt = k; break
            if tgt is None:
                for k, (s, e) in enumerate(spans):
                    if s > ln: tgt = k; break
        allows.append((rule, tgt))
    for rule, idx, line, reason in findings:
        if any(r == rule and (t == "file" or (idx is not None and t == idx)) for r, t in allows):
            continue
        if idx is None and rule not in ("DDL-NO-LOCK-WAIT-TIMEOUT",):
            # file-level findings (EXEC-COMMENT, DDL-WITH-DATA): a suppression on the statement at that line
            k = next((k for k, (s, e) in enumerate(spans) if s <= line <= e), None)
            if any(r == rule and t == k and k is not None for r, t in allows):
                continue
        out.append((rule, path, line, reason))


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
    print("mysql-migration-lint: %d file(s), %d finding(s)" % (len(files), len(out)))
    return 1 if out else 0


sys.exit(main(sys.argv[1:]))
