#!/usr/bin/env python3
"""migration_policy.py - the ONE classifier for SQL files of this unit. The hermetic check imports it; the compose `policy` service runs `python3 -I migration_policy.py --verdict MIGRATIONS_DIR VERDICT_FILE`: it classifies the files and, only when they are all
accepted, writes the verdict (the policy file's own sha256, then one `sha256  name` line per file, hashed from the bytes it classified) that migrate.sh
checks before it opens a session. Standard library only. Findings are (RULE, message) pairs.

A migration file is a GRAMMAR, not a list of bad words:
  * the scanner understands strings ('..' with '' and N'..'), bracket and quoted identifiers, `--` and NESTED `/* */` comments; an unterminated
    one, a non-ASCII character in code (look-alike keywords) and every `$(`, `!!` or line starting with `:` ANYWHERE (sqlcmd directives and
    variable substitution reach strings and comments too) are refused;
  * `GO` is a batch separator only alone on its line (`GO 5`, `GO -- x`, a GO line inside a comment or string are refused);
  * EVERY statement ends with `;` and holds exactly ONE statement-starting keyword (its first token); a second one anywhere in it is a FAIL naming it;
  * the permitted forms are only: SET XACT_ABORT ON; CREATE TABLE app.x (...); ALTER TABLE app.x ADD <one column or constraint>;
    CREATE [UNIQUE] [CLUSTERED|NONCLUSTERED] INDEX ... ON app.x (...) [INCLUDE (...)]; CREATE VIEW app.x [WITH SCHEMABINDING] AS SELECT ... FROM app.t
    [JOIN app.u] [WHERE] [GROUP BY], alone in its batch, reading ONLY two-part app.* names (no sys, INFORMATION_SCHEMA, migrations, three-part names, OPEN*).
Anything else is refused."""
import hashlib, os, re, sys, tempfile

FILE = re.compile(r"^(\d{4})_([a-z][a-z0-9_]*)\.sql$")
TYPES = {"bigint", "int", "smallint", "tinyint", "bit", "decimal", "numeric", "uniqueidentifier", "datetime2", "date", "time", "datetimeoffset",
         "nvarchar", "varchar", "nchar", "char", "varbinary", "binary", "rowversion", "sysname"}
IMPRECISE = {"float", "real", "money", "smallmoney"}
MONEY_NAME = re.compile(r"(amount|price|cost|total|balance|fee|tax|rate)", re.I)
KSTART = {"ALTER", "CREATE", "DROP", "GRANT", "DENY", "REVOKE", "EXEC", "EXECUTE", "INSERT", "UPDATE", "DELETE", "MERGE", "TRUNCATE", "SET", "USE", "DECLARE",
          "BEGIN", "IF", "WHILE", "WITH", "RETURN", "THROW", "RAISERROR", "PRINT", "BACKUP", "RESTORE", "KILL", "SHUTDOWN", "WAITFOR", "DBCC", "RECONFIGURE",
          "CHECKPOINT", "COMMIT", "ROLLBACK", "SAVE", "OPEN", "FETCH", "CLOSE", "DEALLOCATE", "BULK", "READTEXT", "WRITETEXT", "UPDATETEXT", "GOTO", "ENABLE", "DISABLE"}
FORBIDDEN = KSTART | {"INTO", "OPENROWSET", "OPENQUERY", "OPENDATASOURCE", "XP_CMDSHELL", "SP_EXECUTESQL", "TRAN", "TRANSACTION", "IDENTITY_INSERT", "TRIGGER",
                      "PROCEDURE", "FUNCTION", "ASSEMBLY", "LOGIN", "USER", "ROLE", "SYNONYM", "OPENXML", "CURSOR"}
OUTSIDE = {"SYS", "INFORMATION_SCHEMA", "MIGRATIONS", "MASTER", "MSDB", "TEMPDB", "MODEL", "DBO"}
WORD = re.compile(r"0[xX][0-9A-Fa-f]*|[A-Za-z_@#][A-Za-z0-9_@#$]*|\d+(?:\.\d+)?")


def scan(text):
    """-> (tokens, comments, problems). token = (kind, text, line); kinds w word, i quoted identifier, s string, v $(var), p punctuation."""
    toks, comments, problems = [], [], []
    i, n, line = 0, len(text), 1
    while i < n:
        c = text[i]
        if c == "\n": line += 1; i += 1; continue
        if c in " \t\r\f\v": i += 1; continue
        if text.startswith("--", i):
            j = text.find("\n", i); j = n if j < 0 else j
            comments.append((text[i:j], line)); i = j; continue
        if text.startswith("/*", i):
            depth, j, start = 1, i + 2, line
            while j < n and depth:
                if text.startswith("/*", j): depth += 1; j += 2
                elif text.startswith("*/", j): depth -= 1; j += 2
                else:
                    if text[j] == "\n": line += 1
                    j += 1
            if depth: problems.append("unterminated /* comment starting at line %d" % start)
            i = j; continue
        pre = ""
        if c in "Nn" and i + 1 < n and text[i + 1] == "'": pre = c; i += 1; c = "'"
        if c == "'" or c == '"' or c == "[":
            close = "]" if c == "[" else c; j, start, buf = i + 1, line, []
            while True:
                if j >= n: problems.append("unterminated %s starting at line %d" % ("string" if c == "'" else "identifier", start)); break
                if text[j] == close:
                    if j + 1 < n and text[j + 1] == close: buf.append(close); j += 2; continue
                    j += 1; break
                if text[j] == "\n": line += 1
                buf.append(text[j]); j += 1
            raw = "".join(buf)
            toks.append(("s", pre + "'" + raw.replace("'", "''") + "'", start) if c == "'" else ("i", raw, start)); i = j; continue
        if text.startswith("$(", i):
            m = re.compile(r"\$\(([A-Za-z_][A-Za-z0-9_]*)\)").match(text, i)
            if m: toks.append(("v", m.group(), line)); i = m.end(); continue
        m = WORD.match(text, i)
        if m: toks.append(("w", m.group(), line)); i = m.end(); continue
        if ord(c) > 127: problems.append("non-ASCII character %r in code at line %d (look-alike keywords)" % (c, line)); i += 1; continue
        toks.append(("p", c, line)); i += 1
    return toks, comments, problems


def split(text):
    """-> (items, comments, problems); items: ('go', line) or (tokens, terminated, start_line)."""
    toks, comments, problems = scan(text)
    per_line = {}
    for k, t, ln in toks: per_line.setdefault(ln, []).append((k, t))
    lines = text.split("\n")
    real_go = {ln for ln, v in per_line.items() if len(v) == 1 and v[0][0] == "w" and v[0][1].upper() == "GO" and re.fullmatch(r"\s*[Gg][Oo]\s*", lines[ln - 1])}
    for idx, l in enumerate(lines, 1):
        if re.match(r"\s*go\b", l, re.I) and idx not in real_go: problems.append("line %d: GO must stand alone on its line, outside comments and strings (no count, no trailing text)" % idx)
    items, cur = [], []
    for tok in toks:
        if tok[0] == "w" and tok[1].upper() == "GO" and tok[2] in real_go:
            if cur: items.append((cur, False, cur[0][2])); cur = []
            items.append(("go", tok[2])); continue
        if tok[0] == "p" and tok[1] == ";":
            if cur: items.append((cur, True, cur[0][2])); cur = []
            continue
        cur.append(tok)
    if cur: items.append((cur, False, cur[0][2]))
    return items, comments, problems


def statements(text):
    """compat for the role/ledger files: a list of token lists; a batch separator is [('go','GO',n)]."""
    return [[("go", "GO", it[1])] if it[0] == "go" else it[0] for it in split(text)[0]]


def tokenize(text): return scan(text)[0]


def U(tok): return tok[1].upper() if tok[0] == "w" else None
def name(tok): return tok[1].lower() if tok[0] in ("w", "i") else None


def canon(toks):
    s = " ".join(t[1] for t in toks)
    s = re.sub(r" ?\. ?", ".", s); s = re.sub(r" ,", ",", s); s = re.sub(r" ?: : ?", "::", s); s = re.sub(r"\( ", "(", s); s = re.sub(r" \)", ")", s)
    return s


def split_commas(toks):
    items, cur, d = [], [], 0
    for t in toks:
        if t[0] == "p" and t[1] == "(": d += 1
        if t[0] == "p" and t[1] == ")": d -= 1
        if t[0] == "p" and t[1] == "," and d == 0: items.append(cur); cur = []
        else: cur.append(t)
    items.append(cur)
    return items


def match_paren(toks, i):
    d = 0
    for j in range(i, len(toks)):
        if toks[j][0] == "p" and toks[j][1] == "(": d += 1
        elif toks[j][0] == "p" and toks[j][1] == ")":
            d -= 1
            if d == 0: return j
    return -1


def star_findings(toks):
    n = 0
    for i, t in enumerate(toks):
        if t[0] == "p" and t[1] == "*" and i > 0:
            pv = toks[i - 1]
            if (pv[0] == "w" and pv[1].upper() in ("SELECT", "DISTINCT", "ALL")) or (pv[0] == "p" and pv[1] in (",", ".")) or \
               (pv[0] == "p" and pv[1] == ")" and i > 2 and toks[i - 2][0] == "w" and toks[i - 2][1].isdigit()):
                n += 1
    return n


def nolock_findings(toks):
    n = 0
    for i, t in enumerate(toks):
        if t[0] == "w" and t[1].upper() in ("NOLOCK", "READUNCOMMITTED"): n += 1
        if t[0] == "w" and t[1].upper() == "READ" and i + 1 < len(toks) and toks[i + 1][0] == "w" and toks[i + 1][1].upper() == "UNCOMMITTED": n += 1
    return n


def qname(toks, i):
    if i + 2 < len(toks) and name(toks[i]) and toks[i + 1][1] == "." and name(toks[i + 2]): return name(toks[i]), name(toks[i + 2]), i + 3
    return None


FUNCS = {"SYSUTCDATETIME", "SYSDATETIMEOFFSET", "SYSDATETIME", "NEWID", "NEWSEQUENTIALID", "GETUTCDATE", "GETDATE", "CAST", "COALESCE", "ISNULL", "LEN", "LOWER", "UPPER", "ABS", "ORIGINAL_LOGIN"}
EXPR_KW = {"IN", "AND", "OR", "NOT", "LIKE", "AS", "IS", "BETWEEN", "NULL", "WHEN", "THEN", "ELSE", "CASE", "END", "DEFAULT"}


def expr_ok(toks, where, out, what):
    """a restricted expression (DEFAULT / CHECK): literals, operators, column names of this table, allowlisted scalar functions. No dots, no `:`,
    no variables, no sub-selects, no other function (OBJECT_ID, fn_dblog, ...)."""
    for i, t in enumerate(toks):
        bad = None
        if t[0] == "v": bad = "a sqlcmd variable"
        elif t[0] == "p" and t[1] in ".:;[]{}\\@$": bad = "the character %r" % t[1]
        elif t[0] == "w":
            u = t[1].upper()
            if u in FORBIDDEN or u in ("SELECT", "FROM", "JOIN", "APPLY", "OVER", "OPENROWSET"): bad = "the keyword %s" % u
            elif i + 1 < len(toks) and toks[i + 1][0] == "p" and toks[i + 1][1] == "(" and u not in FUNCS and u not in EXPR_KW and name(t) not in TYPES:
                bad = "the function %s (allowed: %s)" % (u, ", ".join(sorted(FUNCS)))
        if bad: out.append(("SCHEMA", "%s: %s expression contains %s" % (where, what, bad))); return False
    return True


def cols_group(item, j, where, out, what):
    """( name [ASC|DESC], ... ) at item[j]; -> index after the closing paren, or -1"""
    if j >= len(item) or item[j][1] != "(": out.append(("SCHEMA", "%s: %s needs a column list in parentheses" % (where, what))); return -1
    e = match_paren(item, j)
    if e < 0: out.append(("SCHEMA", "%s: %s has an unbalanced parenthesis" % (where, what))); return -1
    for it in split_commas(item[j + 1:e]):
        if not (1 <= len(it) <= 2 and name(it[0]) and (len(it) == 1 or U(it[1]) in ("ASC", "DESC"))):
            out.append(("SCHEMA", "%s: %s column list must be plain column names" % (where, what))); return -1
    return e + 1


def default_expr(item, j, where, out):
    """one DEFAULT value starting at item[j]: ( expr ) | FUNC(...) | -number | literal | NULL; -> next index or -1"""
    if j >= len(item): out.append(("SCHEMA", "%s: DEFAULT without a value" % where)); return -1
    t = item[j]
    if t[1] == "(":
        e = match_paren(item, j)
        if e < 0 or not expr_ok(item[j + 1:e], where, out, "DEFAULT"): return -1
        return e + 1
    if t[0] == "w" and j + 1 < len(item) and item[j + 1][1] == "(":
        e = match_paren(item, j + 1)
        if e < 0 or t[1].upper() not in FUNCS or not expr_ok(item[j + 2:e], where, out, "DEFAULT"):
            out.append(("SCHEMA", "%s: DEFAULT function %s is not on the allowlist" % (where, t[1]))); return -1
        return e + 1
    if t[1] == "-" and j + 1 < len(item) and item[j + 1][0] == "w" and item[j + 1][1][0].isdigit(): return j + 2
    if t[0] == "s" or (t[0] == "w" and (t[1][0].isdigit() or t[1].upper() == "NULL")): return j + 1
    out.append(("SCHEMA", "%s: DEFAULT value %r is not a literal, an allowlisted function or a parenthesised expression" % (where, t[1]))); return -1


def column_or_constraint(item, where, out):
    """-> (kind, clustered): 'pk' for the primary key; clustered True for a CLUSTERED primary key or unique constraint. Every token is accounted for."""
    if not item: out.append(("SCHEMA", "%s: empty item" % where)); return None, False
    if U(item[0]) == "CONSTRAINT":
        w = [U(t) for t in item]
        if len(item) < 4 or not name(item[1]): out.append(("SCHEMA", "%s: bad constraint" % where)); return None, False
        if w[2:4] == ["PRIMARY", "KEY"]:
            if len(w) < 5 or w[4] not in ("CLUSTERED", "NONCLUSTERED"): out.append(("SCHEMA", "%s: PRIMARY KEY must say CLUSTERED or NONCLUSTERED (the clustering decision is stated)" % where)); return "pk", False
            j = cols_group(item, 5, where, out, "PRIMARY KEY")
            if j != -1 and j != len(item): out.append(("SCHEMA", "%s: tokens after the PRIMARY KEY column list" % where))
            return "pk", w[4] == "CLUSTERED"
        if w[2] == "UNIQUE":
            k = 4 if w[3] in ("CLUSTERED", "NONCLUSTERED") else 3
            j = cols_group(item, k, where, out, "UNIQUE")
            if j != -1 and j != len(item): out.append(("SCHEMA", "%s: tokens after the UNIQUE column list" % where))
            return None, w[3] == "CLUSTERED"
        if w[2:4] == ["FOREIGN", "KEY"]:
            j = cols_group(item, 4, where, out, "FOREIGN KEY")
            if j == -1: return None, False
            q = qname(item, j + 1) if j < len(item) and w[j] == "REFERENCES" else None
            if not q or q[0] != "app": out.append(("SCHEMA", "%s: a foreign key must REFERENCES app.<table> (found %s)" % (where, canon(item[j:j + 4])))); return None, False
            j2 = cols_group(item, q[2], where, out, "REFERENCES")
            if j2 != -1 and j2 != len(item): out.append(("SCHEMA", "%s: tokens after the REFERENCES column list (referential actions are not allowed)" % where))
            return None, False
        if w[2] == "CHECK":
            e = match_paren(item, 3) if item[3][1] == "(" else -1
            if e != len(item) - 1: out.append(("SCHEMA", "%s: CHECK must be one parenthesised expression and nothing after it" % where)); return None, False
            expr_ok(item[4:e], where, out, "CHECK"); return None, False
        if w[2] == "DEFAULT":
            j = default_expr(item, 3, where, out)
            if j != -1 and not (j + 1 < len(item) and w[j] == "FOR" and name(item[j + 1]) and j + 2 == len(item)): out.append(("SCHEMA", "%s: table-level DEFAULT is `DEFAULT <value> FOR <column>`" % where))
            return None, False
        out.append(("SCHEMA", "%s: constraint kind %r is not on the allowlist" % (where, item[2][1]))); return None, False
    cname = name(item[0]); ty = name(item[1]) if len(item) > 1 else None
    if not cname or not ty: out.append(("SCHEMA", "%s: unreadable column definition" % where)); return None, False
    if ty in IMPRECISE: out.append(("SCHEMA", "%s: column %s uses imprecise type %s (use decimal)" % (where, cname, ty)))
    elif ty not in TYPES: out.append(("SCHEMA", "%s: column %s type %s is not on the allowlist (datetime2 not datetime, no text/image/timestamp)" % (where, cname, ty)))
    elif MONEY_NAME.search(cname) and ty not in ("decimal", "numeric", "int", "bigint", "smallint", "tinyint") and not re.search(r"(rate|tax)", cname):
        out.append(("SCHEMA", "%s: money-like column %s must be decimal" % (where, cname)))
    j = 2
    if j < len(item) and item[j][1] == "(":
        e = match_paren(item, j)
        if e < 0 or any(not (t[0] == "p" and t[1] == ",") and not (t[0] == "w" and (t[1].isdigit() or t[1].upper() == "MAX")) for t in item[j + 1:e]):
            out.append(("SCHEMA", "%s: column %s type arguments must be numbers or MAX" % (where, cname))); return None, False
        j = e + 1
    while j < len(item):
        u = U(item[j])
        if u == "NULL": j += 1
        elif u == "NOT" and j + 1 < len(item) and U(item[j + 1]) == "NULL": j += 2
        elif u == "IDENTITY":
            j += 1
            if j < len(item) and item[j][1] == "(":
                e = match_paren(item, j)
                if e < 0 or any(not (t[0] == "p" and t[1] in ",-") and not (t[0] == "w" and t[1].isdigit()) for t in item[j + 1:e]): out.append(("SCHEMA", "%s: IDENTITY arguments must be numbers" % where)); return None, False
                j = e + 1
        elif u == "COLLATE" and j + 1 < len(item) and item[j + 1][0] == "w" and re.fullmatch(r"[A-Za-z0-9_]+", item[j + 1][1]): j += 2
        elif u == "DEFAULT":
            j = default_expr(item, j + 1, where, out)
            if j == -1: return None, False
        elif u == "CHECK" and j + 1 < len(item) and item[j + 1][1] == "(":
            e = match_paren(item, j + 1)
            if e < 0 or not expr_ok(item[j + 2:e], where, out, "CHECK"): return None, False
            j = e + 1
        elif u == "CONSTRAINT" and j + 2 < len(item) and name(item[j + 1]) and U(item[j + 2]) in ("DEFAULT", "CHECK"):
            if U(item[j + 2]) == "DEFAULT":
                j = default_expr(item, j + 3, where, out)
                if j == -1: return None, False
            else:
                e = match_paren(item, j + 3) if j + 3 < len(item) and item[j + 3][1] == "(" else -1
                if e < 0 or not expr_ok(item[j + 4:e], where, out, "CHECK"): out.append(("SCHEMA", "%s: bad named CHECK" % where)); return None, False
                j = e + 1
        elif u in ("PRIMARY", "REFERENCES", "UNIQUE"):
            out.append(("SCHEMA", "%s: column %s carries an inline key; name it as a table-level CONSTRAINT" % (where, cname))); return None, False
        else:
            out.append(("SCHEMA", "%s: column %s: %r is not allowed after the type (NULL, NOT NULL, IDENTITY, COLLATE, DEFAULT, CHECK, named DEFAULT/CHECK only)" % (where, cname, item[j][1]))); return None, False
    return None, False


HEAP_MARK = re.compile(r"^--\s*heap:\s*(\S.{7,})$")


def check_create_table(st, i, where, schema_ok, out, heap_ok=False):
    q = qname(st, i + 2)
    if not q or q[0] not in schema_ok: out.append(("SCHEMA", "%s: CREATE TABLE needs a name in schema %s" % (where, "/".join(sorted(schema_ok))))); return None
    j = q[2]
    if j >= len(st) or st[j][1] != "(": out.append(("SCHEMA", "%s: CREATE TABLE without a column list (CTAS-like forms are refused)" % where)); return None
    e = match_paren(st, j)
    if e < 0 or e != len(st) - 1: out.append(("SCHEMA", "%s: CREATE TABLE must end at its closing parenthesis" % where)); return None
    pks, clustered = 0, False
    for it in split_commas(st[j + 1:e]):
        k, c = column_or_constraint(it, where, out)
        pks += k == "pk"; clustered = clustered or c
    if pks != 1: out.append(("SCHEMA", "%s: table %s.%s has %d primary key constraints (a heap is refused: exactly one named PRIMARY KEY CLUSTERED|NONCLUSTERED)" % (where, q[0], q[1], pks)))
    elif not clustered and not heap_ok:
        out.append(("SCHEMA", "%s: table %s.%s has no clustered index (a NONCLUSTERED-only key is still a heap): make the primary key CLUSTERED, add a UNIQUE CLUSTERED constraint, or put `-- heap: <reason>` on the line above this statement" % (where, q[0], q[1])))
    return q[1]


IDX = re.compile(r"^CREATE (UNIQUE )?((CLUSTERED|NONCLUSTERED) )?INDEX \w+ ON app\.\w+ ?\(\w+( (ASC|DESC))?(, \w+( (ASC|DESC))?)*\)( INCLUDE ?\(\w+(, \w+)*\))?$", re.I)
VIEW_OK = {"SELECT", "DISTINCT", "FROM", "JOIN", "INNER", "LEFT", "RIGHT", "FULL", "OUTER", "CROSS", "ON", "AS", "WHERE", "GROUP", "BY", "HAVING", "AND", "OR", "NOT", "NULL", "IS", "IN", "LIKE", "BETWEEN",
           "CASE", "WHEN", "THEN", "ELSE", "END", "ORDER", "TOP", "WITH", "SCHEMABINDING", "UNION", "ALL", "EXCEPT", "INTERSECT"}
VFUNCS = {"COUNT", "COUNT_BIG", "SUM", "MIN", "MAX", "AVG", "CAST", "COALESCE", "ISNULL", "LEN", "LOWER", "UPPER", "ABS", "ROUND", "CONCAT"}
AFTER_SOURCE = {"JOIN", "INNER", "LEFT", "RIGHT", "FULL", "OUTER", "CROSS", "ON", "WHERE", "GROUP", "HAVING", "UNION", "EXCEPT", "INTERSECT", "ORDER"}
NO_VIEW = {"APPLY", "PIVOT", "UNPIVOT", "OVER", "OPENJSON", "OPENXML", "TABLESAMPLE", "FOR"}


def check_view(st, where, out):
    q = qname(st, 2)
    if not q or q[0] != "app": out.append(("MIGRATION", "%s: CREATE VIEW needs a name in schema app" % where)); return
    rest = [U(t) for t in st[q[2]:]]
    body = st[q[2]:]
    if rest[:3] == ["WITH", "SCHEMABINDING", "AS"]: body = body[3:]; rest = rest[3:]
    elif rest[:1] == ["AS"]: body = body[1:]; rest = rest[1:]
    else: out.append(("MIGRATION", "%s: CREATE VIEW app.x [WITH SCHEMABINDING] AS SELECT ..." % where)); return
    if rest[:1] != ["SELECT"] or "FROM" not in rest: out.append(("MIGRATION", "%s: a view body is one SELECT ... FROM ..." % where)); return
    if star_findings(body): out.append(("VIEW-STAR", "%s: SELECT * in a view (list the columns)" % where))
    aliases = set()
    for i, t in enumerate(body):
        u = U(t)
        if u in NO_VIEW: out.append(("MIGRATION", "%s: %s is not allowed in a view (no APPLY, window, table-valued source)" % (where, u)))
        if t[0] == "w" and i + 1 < len(body) and body[i + 1][1] == "(" and u not in VIEW_OK and u not in VFUNCS and name(t) not in TYPES:
            out.append(("MIGRATION", "%s: the function %s is not on the view allowlist (%s)" % (where, t[1], ", ".join(sorted(VFUNCS)))))
        if u in ("FROM", "JOIN"):
            nx = body[i + 1:]
            if nx and nx[0][1] == "(": continue
            if len(nx) < 3 or name(nx[0]) != "app" or nx[1][1] != "." or not name(nx[2]) or (len(nx) > 3 and nx[3][1] in (".", "(")):
                out.append(("MIGRATION", "%s: every table source of a view must be a two-part app.<table> name (found %s)" % (where, canon(nx[:5])))); continue
            k, alias = 3, None
            if k < len(nx) and U(nx[k]) == "AS": alias = name(nx[k + 1]) if k + 1 < len(nx) else None; k += 2
            elif k < len(nx) and nx[k][0] in ("w", "i") and U(nx[k]) not in AFTER_SOURCE and U(nx[k]) not in VIEW_OK: alias = name(nx[k]); k += 1
            if alias:
                if alias == "app" or alias in OUTSIDE or alias.startswith("sys") or alias.startswith("fn_"): out.append(("MIGRATION", "%s: the alias %s may not shadow a schema or catalog name" % (where, alias)))
                aliases.add(alias)
            after = nx[k] if k < len(nx) else None
            if after is not None and not ((after[0] == "w" and U(after) in AFTER_SOURCE) or (after[0] == "p" and after[1] == ")")):
                out.append(("MIGRATION", "%s: after a table source only JOIN/ON/WHERE/GROUP/HAVING/UNION/ORDER or `)` may follow, found %r (no comma join, no table hint, no function call)" % (where, after[1])))
    for i, t in enumerate(body):
        if t[0] in ("w", "i") and i + 2 < len(body) and body[i + 1][1] == "." and name(body[i + 2]):
            first = name(t)
            if i + 3 < len(body) and body[i + 3][1] == ".": out.append(("MIGRATION", "%s: a three-part name is refused" % where))
            elif first in OUTSIDE or (first != "app" and first not in aliases): out.append(("MIGRATION", "%s: %s.%s reaches outside app (sys, INFORMATION_SCHEMA, migrations and other databases are refused)" % (where, t[1], body[i + 2][1])))
        if t[0] == "p" and t[1] == "." and i + 1 < len(body) and body[i + 1][1] == ".": out.append(("MIGRATION", "%s: `..` (database..object) is refused" % where))


def control_findings(text, where, out):
    """every control character but TAB, LF and a CR that is part of CRLF; the Unicode line/paragraph separators; a BOM anywhere but offset 0.
    sqlcmd decides what a line start is, not the tokenizer, so the whitespace it treats as a line break must not exist."""
    for i, ch in enumerate(text):
        o = ord(ch)
        if (o < 32 and ch not in "\t\n\r") or o == 0x7f or o in (0x85, 0x2028, 0x2029) or (o == 0xFEFF and i > 0):
            out.append(("MIGRATION", "%s: control or line-separator character U+%04X at offset %d is refused" % (where, o, i))); return
        if ch == "\r" and text[i + 1:i + 2] != "\n": out.append(("MIGRATION", "%s: a bare CR at offset %d is refused (only CRLF)" % (where, i))); return


def classify_migration(text, where):
    out = []
    control_findings(text, where, out)
    toks0 = scan(text)[0]
    for i, t in enumerate(toks0):
        if t[0] == "p" and t[1] == ":" and not ((i > 0 and toks0[i - 1][1] == ":" and toks0[i - 1][2] == t[2]) or (i + 1 < len(toks0) and toks0[i + 1][1] == ":" and toks0[i + 1][2] == t[2])):
            out.append(("MIGRATION", "%s: line %d: a `:` token outside `::` (a sqlcmd directive) is refused" % (where, t[2]))); break
    if "$(" in text: out.append(("MIGRATION", "%s: `$(` (sqlcmd variable substitution) is refused anywhere, strings and comments included" % where))
    if "!!" in text: out.append(("MIGRATION", "%s: `!!` (sqlcmd shell escape) is refused anywhere" % where))
    # the client matches commands BY LINE (not by SQL token): bare command words at the start of a raw line, in code, strings and comments alike, case-insensitive.
    # `reset_at` is one identifier (no match); `reset int`, `reset,` and `EXIT(...)` are refused. A lone CR also ends a line for this purpose. migrate.sh holds the same list.
    m_ = re.search(r"(?:^|[\r\n])[^\S\r\n]*(%s)(?![A-Za-z0-9_])" % "|".join(CLIENT_WORDS), text, re.I)
    if m_: out.append(("MIGRATION", "%s: a line starting with the sqlcmd command word `%s` is refused (the client would act on it, strings and comments included)" % (where, m_.group(1))))
    if re.search(r"(?m)^[^\S\n]*:", text): out.append(("MIGRATION", "%s: a line starting with `:` (a sqlcmd directive such as :r) is refused" % where))
    items, comments, problems = split(text)
    for p in problems: out.append(("MIGRATION", "%s: %s" % (where, p)))
    marks = {ln: c for c, ln in comments if HEAP_MARK.match(c.strip())}
    used = set()
    stmts = [it for it in items if it[0] != "go"]
    if not stmts or canon(stmts[0][0]).upper() != "SET XACT_ABORT ON" or not stmts[0][1]:
        out.append(("XACT-ABORT", "%s: the first statement must be SET XACT_ABORT ON;" % where))
    batch, batches = [], []
    for it in items:
        if it[0] == "go": batches.append(batch); batch = []
        else: batch.append(it)
    batches.append(batch)
    for b in batches:
        views = [s for s in b if len(s[0]) > 1 and U(s[0][0]) == "CREATE" and U(s[0][1]) == "VIEW"]
        if views and len(b) != 1: out.append(("MIGRATION", "%s: CREATE VIEW must be the only statement of its batch (put GO before and after)" % where))
    for st, term, ln in stmts:
        c = canon(st); w = [U(t) for t in st]
        if not term: out.append(("MIGRATION", "%s: line %d: a statement must end with `;` (T-SQL does not require it, so an unterminated one swallows the next)" % (where, ln)))
        for ti, t in enumerate(st):
            if ti and t[0] == "w" and t[1].upper() in KSTART and not (t[1].upper() == "WITH" and ti + 1 < len(st) and U(st[ti + 1]) == "SCHEMABINDING"):
                out.append(("MIGRATION", "%s: line %d: a second statement-starting keyword %s inside one statement" % (where, ln, t[1].upper()))); break
        for ti, t in enumerate(st):
            if t[0] == "w" and t[1].upper() in FORBIDDEN and not (ti == 0 and t[1].upper() in ("SET", "CREATE", "ALTER")) and not (t[1].upper() == "WITH" and ti + 1 < len(st) and U(st[ti + 1]) == "SCHEMABINDING"):
                out.append(("MIGRATION", "%s: %s is not allowed in a migration file (the runner owns transactions; privileges and destructive changes are not migrations)" % (where, t[1].upper()))); break
        if nolock_findings(st): out.append(("NOLOCK", "%s: a NOLOCK/READUNCOMMITTED hint is refused (READ_COMMITTED_SNAPSHOT is the answer)" % where))
        if c.upper() == "SET XACT_ABORT ON": continue
        if w[:2] == ["CREATE", "TABLE"]:
            hk = ln - 1 if (ln - 1) in marks else None
            if hk: used.add(hk)
            check_create_table(st, 0, where, {"app"}, out, heap_ok=hk is not None)
        elif w[:2] == ["ALTER", "TABLE"]:
            q = qname(st, 2)
            if not q or q[0] != "app" or q[2] >= len(st) or U(st[q[2]]) != "ADD": out.append(("MIGRATION", "%s: only ALTER TABLE app.<t> ADD <one column or constraint> is allowed" % where)); continue
            body = st[q[2] + 1:]
            if len(split_commas(body)) != 1 or not body: out.append(("MIGRATION", "%s: ALTER TABLE ADD takes exactly one item" % where)); continue
            column_or_constraint(body, where, out)
        elif w[:1] == ["CREATE"] and "INDEX" in w[:4]:
            if not IDX.match(c): out.append(("MIGRATION", "%s: CREATE INDEX shape is outside the allowlist: %s" % (where, c[:80])))
        elif w[:2] == ["CREATE", "VIEW"]: check_view(st, where, out)
        else: out.append(("MIGRATION", "%s: statement kind is not on the allowlist: %s" % (where, " ".join(t[1] for t in st[:3]))))
    for ln in marks:
        if ln not in used: out.append(("SCHEMA", "%s: line %d: a `-- heap:` marker excuses exactly the CREATE TABLE statement on the next line; this one excuses nothing" % (where, ln)))
    return out


LEDGER_STMTS = [r"^IF DATABASE_PRINCIPAL_ID ?\(N'mig_owner'\) IS NULL CREATE USER mig_owner WITHOUT LOGIN$",
                r"^IF SCHEMA_ID ?\(N'app'\) IS NULL EXEC ?\(N'CREATE SCHEMA app AUTHORIZATION dbo'\)$",
                r"^ALTER AUTHORIZATION ON SCHEMA::migrations TO mig_owner$",
                r"^IF SCHEMA_ID ?\(N'migrations'\) IS NULL EXEC ?\(N'CREATE SCHEMA migrations AUTHORIZATION mig_owner'\)$"]


def classify_ledger(text, where):
    """bootstrap/ledger.sql: exactly the guarded statements; the ledger schema has its OWN owner (no ownership chain from app); the table obeys the schema rules."""
    out = []
    for st in statements(text):
        c = canon(st)
        if any(re.match(p, c, re.I) for p in LEDGER_STMTS): continue
        if re.match(r"IF OBJECT_ID ?\(N'migrations\.ledger', N'U'\) IS NULL CREATE TABLE ", c, re.I):
            k = [n for n, t in enumerate(st) if U(t) == "CREATE"][0]
            check_create_table(st, k, where, {"migrations"}, out)
            continue
        out.append(("SCHEMA", "%s: statement outside the ledger file's allowlist: %s" % (where, c[:60])))
    return out


CLIENT_WORDS = ("reset", "ed", "quit", "exit")   # sqlcmd commands that need no colon; `GO` is handled by the batch splitter; migrate.sh's `cw=` must equal this list


class SelfError(Exception):
    """the policy could not judge (nothing to classify, or a file it cannot read): never a pass, never a finding; exit status 2"""


def classify_dir(mig_dir, digests=None):
    """-> (findings, names). When `digests` is a dict it receives name -> sha256 of the EXACT bytes that were classified. Raises SelfError when the directory cannot be listed, holds no NNNN_name.sql migration at all, or a migration cannot be
    read as UTF-8. An exception inside the scanner for one file is a named finding (P-INTERNAL), never a crash and never a pass."""
    out, files = [], []
    try: listing = sorted(os.listdir(mig_dir))
    except OSError as e: raise SelfError("P-SELF: cannot list %s: %s" % (mig_dir, e))
    for f in listing:
        if f == "README.md": continue
        m = FILE.match(f)
        if not m: out.append(("MIGRATION", "%s: not NNNN_snake_case.sql (the runner refuses any other file)" % f)); continue
        files.append((int(m.group(1)), f))
    if not files: raise SelfError("P-SELF: no NNNN_name.sql migration in %s (an empty set is not a verdict)" % mig_dir)
    for n, (v, f) in enumerate(files, 1):
        if v != n: out.append(("MIGRATION", "%s: versions must be contiguous from 0001 (expected %04d)" % (f, n))); break
    for v, f in files:
        try:
            with open(os.path.join(mig_dir, f), "rb") as fh: raw = fh.read()
            text = raw.decode("utf-8")
        except (OSError, UnicodeDecodeError) as e: raise SelfError("P-SELF: cannot read %s as UTF-8: %s" % (f, e))
        if digests is not None: digests[f] = hashlib.sha256(raw).hexdigest()
        try: out += classify_migration(text, f)
        except Exception as e:  # noqa: BLE001 - fail closed on anything, name it
            out.append(("MIGRATION", "%s: P-INTERNAL: the classifier failed on this file (%s: %s); refused" % (f, type(e).__name__, e)))
    return out, [f for _, f in files]


def verdict_text(digests, names):
    """the verdict: the policy file's own sha256 first, then one `sha256  name` line per migration, in name order"""
    with open(os.path.abspath(__file__), "rb") as fh: me = hashlib.sha256(fh.read()).hexdigest()
    return "%s  migration_policy.py\n" % me + "".join("%s  %s\n" % (digests[f], f) for f in names)


def remove_stale(path):
    """a verdict of an earlier run never survives: removed BEFORE anything is classified (a path that cannot be cleared is a self-error)"""
    for q in (path, path + ".tmp"):
        try: os.unlink(q)
        except FileNotFoundError: pass


# The umask is read ONCE, at import before any thread exists: setting it to 0 inside a function is a process-wide window (CWE-362).
_UMASK = os.umask(0); os.umask(_UMASK)


def write_temp(path, text):
    """write TEXT to a fresh same-directory temp file for PATH (mkstemp: O_EXCL, never a predictable name) and return its name; the caller os.replaces it into PATH. Refuses a symlink at PATH."""
    if os.path.islink(path):
        raise OSError("refusing to write through a symlink: %s" % path)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix="." + os.path.basename(path) + ".")
    try:
        os.fchmod(fd, 0o666 & ~_UMASK)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text); fh.flush(); os.fsync(fh.fileno())
    except BaseException:
        try: os.unlink(tmp)
        except OSError: pass
        raise
    return tmp


def main(argv):
    """exit 0 clean (verdict written), 1 findings, 2 the policy could not judge (SelfError, an internal exception, usage). Only exit 0 leaves a verdict."""
    if len(argv) == 3 and argv[0] == "--verdict":
        mig_dir, path = argv[1], argv[2]
        if os.path.islink(path):
            print("FAIL POLICY: the verdict path is a symlink: %s" % path, file=sys.stderr); return 2
        try:
            remove_stale(path)
            digests = {}
            fs, names = classify_dir(mig_dir, digests)
            if fs:
                for r, m in fs: print("FAIL %s: %s" % (r, m), file=sys.stderr)
                return 1
            tmp = write_temp(path, verdict_text(digests, names))
            os.replace(tmp, path)
            print("policy: %d migrations accepted, verdict written" % len(names)); return 0
        except SelfError as e: print("FAIL POLICY: %s" % e, file=sys.stderr); return 2
        except Exception as e:  # noqa: BLE001
            print("FAIL POLICY: P-SELF: internal error %s: %s" % (type(e).__name__, e), file=sys.stderr)
            try: remove_stale(path)
            except OSError: pass
            return 2
    print("usage: migration_policy.py --verdict MIGRATIONS_DIR VERDICT_FILE", file=sys.stderr); return 2


if __name__ == "__main__": sys.exit(main(sys.argv[1:]))
