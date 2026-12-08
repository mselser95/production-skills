"""oracle_sql.py - the ONE reader of a migration file: it is the only parser, and what it produces is what the DRIVER executes.

Migrations do not run through SQL*Plus any more: bootstrap/migrate.sh hands the statements this reader produced to bootstrap/Exec.java, which sends each one to the server
with JDBC `Statement.execute` (escape processing off). The driver has no client commands, no line prefix, no terminator rules and no input-line limit, so a hostile file can at
worst be a server-side syntax error; nothing in it is ever read by an interpreter that this reader did not see. SQL*Plus stays only for the trusted scripts the module itself ships.

What the reader still decides, and what it is for:
  SECURITY-RELEVANT (always on): it tokenises (string literals incl. q'[..]' and n'..', quoted identifiers, `--` and `/* */` comments, `/*+ */` hints are recognised by their syntax),
  splits statements at code `;`, requires exactly one statement, allowlists its first word (a migration is DDL/DML, nothing else), refuses account / grant / audit / container
  statements, the packages revoked from PUBLIC, the features that are not in the Free edition or are separately licensed outside it, and a destructive statement without its ack.
  LINT (on by default, NOT part of the security argument; `--no-lint` switches it off): lines SQL*Plus would read as client commands (a first character `# . @ ! $ ~ ? /`), a `;` that
  ends a line inside a comment or a literal, a blank line inside the statement. They keep a migration file safe to paste into SQL*Plus by a human, nothing more.

  python3 oracle_sql.py migration FILE [--no-lint]   print one `REFUSE: <reason>` per finding, exit 1 if any (0 and no output when the file is acceptable)
  python3 oracle_sql.py statements FILE [--no-lint]  the statements for the executor on stdout: a line `COUNT n`, then n lines of base64 (UTF-8 text, no trailing `;`); refusals on stderr, exit 1
  python3 oracle_sql.py features                     print the refusal lists (one `<kind> <name>` per line), for the README parity rule
"""
import re
import sys


class SQLError(Exception):
    pass


NOT_IN_FREE = ["DGMGRL", "DATA GUARD", "STANDBY DATABASE", "LOG_ARCHIVE_DEST", "ACTIVE_DATA_GUARD", "CLUSTER_DATABASE", "SRVCTL", "RAC ONE NODE",
  "APPLICATION CONTINUITY", "DBMS_WORKLOAD_CAPTURE", "DBMS_WORKLOAD_REPLAY", "DBMS_SQLPA", "DBMS_RESOURCE_MANAGER", "DBMS_FLASHBACK.TRANSACTION_BACKOUT",
  "FLASHBACK_TRANSACTION_QUERY", "MOVE DATAFILE", "POINT IN TIME", "RECOVER TABLE", "HEAT_MAP", "DBMS_ILM", "ILM POLICY", "ZONEMAP", "DBMS_AUTO_INDEX",
  "AUTOMATIC INDEXING", "DBMS_SQLQ", "OPTIMIZER_REAL_TIME_STATISTICS", "DBMS_GOLDENGATE", "ENABLE_GOLDENGATE_REPLICATION", "COMPRESS FOR QUERY",
  "COMPRESS FOR ARCHIVE", "PARALLEL(", "PARALLEL_DEGREE", "ENABLE PARALLEL", "PARALLEL DML", "PARALLEL QUERY", "DBMS_PARALLEL_EXECUTE", "CONNECTION MANAGER",
  "DBMS_LIFECYCLE_MANAGEMENT"]
# Included in Free, separately licensed on Standard/Enterprise Edition (licensing manual, tables 1-7, 1-11, 1-14, 1-15, read 2026-12-08): the Diagnostics and
# Tuning Packs, Partitioning, Advanced Security (TDE, Redaction), In-Memory, Label Security, Database Vault. NOT in this list on purpose (core or no extra cost
# per the same manual): Flashback Query/Table/Database, Virtual Private Database (DBMS_RLS) and Fine-grained Auditing (DBMS_FGA) (table 1-11: no option),
# tablespace groups, SQL Tuning Sets / DBMS_SQLSET (table 1-7: no Tuning Pack for them), DBMS_CRYPTO, native network encryption.
PACK_OR_OPTION = ["DBMS_WORKLOAD_REPOSITORY", "DBA_HIST_", "V$ACTIVE_SESSION_HISTORY", "GV$ACTIVE_SESSION_HISTORY", "DBMS_SQLTUNE", "DBMS_ADDM", "DBMS_ADVISOR",
  "DBMS_AUTO_SQLTUNE", "DBMS_SQLDIAG", "V$SQL_MONITOR", "DBMS_SQL_MONITOR", "PARTITION BY", "SUBPARTITION", "INMEMORY", "ENCRYPT", "ENCRYPTION USING", "ENCRYPTION_PASSWORD",
  "ADMINISTER KEY MANAGEMENT", "ROW STORE COMPRESS ADVANCED", "COMPRESS FOR OLTP", "DBMS_MACADM", "DBMS_LBAC", "DBMS_REDACT"]
FEATURES = NOT_IN_FREE + PACK_OR_OPTION
# packages the PUBLIC revoke in 20-hardening.sql targets (the runner refuses a migration naming them too)
PUBLIC_REVOKED = ["UTL_FILE", "UTL_HTTP", "UTL_TCP", "UTL_SMTP", "UTL_INADDR", "HTTPURITYPE", "DBMS_LDAP", "DBMS_JAVA", "DBMS_JOB", "DBMS_ADVISOR", "DBMS_SCHEDULER"]
DANGEROUS = PUBLIC_REVOKED + ["DBMS_DATAPUMP"]
# LINT only (see the docstring): SQL*Plus reads a line that starts with one of these characters as a client command or as `run the buffer`, even in the middle of a statement.
# Migrations are not executed by SQL*Plus any more, so none of this is a security rule; it keeps the file safe to paste into SQL*Plus. A migration holds no PL/SQL block, so no line
# starts with `/` either (the opener of a block comment, `/*`, is fine). False refusals, and how to write them: a continuation line that starts with `/ 2` (end the previous line with
# the `/`), `.5` (write `0.5`), `@remote_link` (put it at the end of the previous line).
LINE_FIRST_CHARS = "#.@!$~?"
STARTERS = {"CREATE", "ALTER", "DROP", "INSERT", "UPDATE", "DELETE", "MERGE", "COMMENT", "TRUNCATE", "RENAME"}
FORBID = [r"\bGRANT\b", r"\bREVOKE\b", r"\bCREATE (OR REPLACE )?(USER|ROLE|PROFILE|TABLESPACE|DIRECTORY|PLUGGABLE|DATABASE LINK|AUDIT|SYNONYM PUBLIC|PUBLIC)\b",
  r"\bALTER (USER|ROLE|PROFILE|TABLESPACE|SYSTEM|DATABASE|PLUGGABLE|SESSION)\b", r"\bDROP (USER|ROLE|PROFILE|TABLESPACE|PLUGGABLE|DIRECTORY|DATABASE|PUBLIC)\b",
  r"\bAUDIT\b", r"\bNOAUDIT\b", r"\bCONTAINER\b", r"\bADMINISTER\b", r"\bSHUTDOWN\b", r"\bSTARTUP\b", r"\bEXECUTE IMMEDIATE\b", r"\bBEGIN\b", r"\bDECLARE\b"]
DESTRUCTIVE = [r"\bDROP\b", r"\bTRUNCATE\b", r"\bPURGE\b", r"\bMODIFY\b", r"\bRENAME\b", r"\bDELETE FROM\b"]
WORD = re.compile(r"[A-Za-z_][A-Za-z0-9_$#]*")
NUM = re.compile(r"[0-9]+(?:\.[0-9]*)?(?:[eE][+-]?[0-9]+)?|\.[0-9]+")
CLOSE = {"[": "]", "{": "}", "(": ")", "<": ">"}


def tokenize(text, spans=None, semis=None):
    """-> (tokens, comments); a token is (kind, text, line), kinds: word, qident, string, hint, number, punct; a comment is (text, line)."""
    toks, comments, i, n, line = [], [], 0, len(text), 1
    while i < n:
        c = text[i]
        if c == "\n": line += 1; i += 1; continue
        if c in " \t\r\f\v": i += 1; continue
        if text.startswith("--", i):
            j = text.find("\n", i); j = n if j < 0 else j
            comments.append((text[i + 2:j], line))
            if spans is not None: spans.append((i, j))
            i = j; continue
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            if j < 0: raise SQLError("unterminated /* comment (line %d)" % line)
            body = text[i:j + 2]
            if spans is not None: spans.append((i, j + 2))
            if text.startswith("/*+", i): toks.append(("hint", body, line))
            else: comments.append((body, line))
            line += body.count("\n"); i = j + 2; continue
        m = WORD.match(text, i)
        if m:
            w = m.group(0); j = m.end()
            if w.lower() in ("q", "nq") and j < n and text[j] == "'":      # alternative quoting: q'<d> ... <d>'
                if j + 1 >= n: raise SQLError("unterminated q-quote (line %d)" % line)
                d = text[j + 1]; e = CLOSE.get(d, d)
                k = text.find(e + "'", j + 2)
                if k < 0: raise SQLError("unterminated q'%s literal (line %d)" % (d, line))
                body = text[i:k + 2]; toks.append(("string", body, line)); line += body.count("\n")
                if spans is not None: spans.append((i, k + 2))
                i = k + 2; continue
            if w.lower() == "n" and j < n and text[j] == "'": i = j; continue   # n'..': the string follows
            toks.append(("word", w, line)); i = j; continue
        if c == "'":
            j = i + 1
            while True:
                if j >= n: raise SQLError("unterminated string literal (line %d)" % line)
                if text[j] == "'":
                    if j + 1 < n and text[j + 1] == "'": j += 2; continue
                    break
                j += 1
            body = text[i:j + 1]; toks.append(("string", body, line)); line += body.count("\n")
            if spans is not None: spans.append((i, j + 1))
            i = j + 1; continue
        if c == '"':
            j = i + 1
            while True:
                if j >= n: raise SQLError("unterminated quoted identifier (line %d)" % line)
                if text[j] == '"':
                    if j + 1 < n and text[j + 1] == '"': j += 2; continue
                    break
                j += 1
            body = text[i:j + 1]; toks.append(("qident", body, line)); line += body.count("\n")
            if spans is not None: spans.append((i, j + 1))
            i = j + 1; continue
        m = NUM.match(text, i)
        if m: toks.append(("number", m.group(0), line)); i = m.end(); continue
        if c == ";" and semis is not None: semis.append(i)
        toks.append(("punct", c, line)); i += 1
    return toks, comments


def code_text(toks):
    """The code with literals and quoted identifiers masked, upper-cased; tokens of one line joined by a space, lines by a newline. -> (text, first_line)."""
    out, cur, prev = [], None, None
    first = toks[0][2] if toks else 1
    for k, t, ln in toks:
        v = {"string": "''", "qident": '"_"'}.get(k, t.upper() if k in ("word", "hint") else t)
        if cur is None: cur = ln
        if ln != cur: out.append("\n" * (ln - cur)); cur = ln
        elif out and not out[-1].endswith("\n") and v != "." and prev != ".": out.append(" ")
        out.append(v); prev = v
    return "".join(out), first


def feature_hits(codeu, dangerous=False):
    """[(name, offset)] of every refused name in an upper-cased code text; a multi-word name matches across any whitespace. `dangerous` adds the packages the
    module revokes from PUBLIC (a migration must not call them; the module's own bootstrap names them to revoke them)."""
    hits = []
    for name in FEATURES + (DANGEROUS if dangerous else []):
        pat = re.escape(name).replace(r"\ ", r"\s+")
        pre = r"(?<![A-Z0-9_$.])"
        post = r"(?![A-Z0-9_])" if re.match(r"[A-Z0-9]", name[-1]) else ""
        for m in re.finditer(pre + pat + post, codeu): hits.append((name, m.start()))
    return hits


def check_lines(text, spans=()):
    """LINT: one finding per LINE that SQL*Plus would read as a client command or as a statement end, wherever it sits (literals and comments included)."""
    out = []
    lines = text.split("\n"); starts = []; pos = 0
    for raw in lines: starts.append(pos); pos += len(raw) + 1
    for n, raw in enumerate(lines, 1):
        t = raw.strip()
        if not t: continue
        c = t[0]
        if c in LINE_FIRST_CHARS:
            out.append("line %d starts with %r, which SQL*Plus reads as a client command (SQLPREFIX, block terminator, script, shell, help) even inside a statement, a literal or a comment" % (n, c))
        elif c == "/" and not t.startswith("/*"):
            out.append("line %d starts with `/`, which runs the SQL*Plus buffer (no PL/SQL block is allowed in a migration, so there is no allowed use of it; only a `/*` comment opener may start a line)" % n)
        if t.endswith(";"):          # SQL*Plus ends a statement at a `;` that is the LAST character of a line, even inside a comment or a literal
            off = starts[n - 1] + raw.rstrip().rfind(";")
            if any(x <= off < y for x, y in spans):
                out.append("line %d ends with `;` inside a comment or a string literal: SQL*Plus ends the statement there and reads the next line as a new statement start" % n)
    return out


def split_statements(toks):
    stmts, cur = [], []
    for t in toks:
        cur.append(t)
        if t[0] == "punct" and t[1] == ";": stmts.append(cur); cur = []
    return stmts, cur


def check_migration(text, lint=True):
    spans = []
    try: toks, comments = tokenize(text, spans)
    except SQLError as e: return [str(e)]
    out = []
    if not toks: return ["the file holds no statement"]
    stmts, tail = split_statements(toks)
    if tail: out.append("text after the last `;` (line %d): a migration is exactly one statement ending in `;`" % tail[0][2])
    if len(stmts) != 1: out.append("a migration must hold exactly one statement (found %d terminated by `;`)" % len(stmts))
    if lint: out += check_lines(text, spans)
    body = [t for t in toks]
    while body and body[0][0] == "hint": body = body[1:]          # a leading /*+ hint */ is allowed before the statement
    if not body: return out + ["the file holds no statement"]
    first = body[0]
    if not (first[0] == "word" and first[1].upper() in STARTERS):
        out.append("line %d starts with %r, which is not an allowed SQL statement start %s: a migration is DDL or DML, not a client command (HOST, !, $, @, CONNECT, SET, SPOOL, EXEC...)" % (first[2], first[1], sorted(STARTERS)))
    if lint:
        lines = text.split("\n")
        for t in toks:
            if t[0] == "punct" and t[1] == "/" and not [u for u in toks if u[2] == t[2] and u is not t]: out.append("line %d is a lone `/` (it would run the SQL*Plus buffer)" % t[2])
        lo, hi = first[2], toks[-1][2]
        for ln in range(lo, hi + 1):
            if ln - 1 < len(lines) and not lines[ln - 1].strip(): out.append("line %d is blank inside the statement (SQL*Plus ends a statement at a blank line)" % ln)
    ct, base = code_text(toks); cu = re.sub(r"\s+", " ", ct)
    for rx in FORBID:
        m = re.search(rx, cu)
        if m: out.append("forbidden statement or word %r: account, grant, audit, container and PL/SQL belong to bootstrap/, not to a migration" % m.group(0))
    for name, off in feature_hits(ct.replace("\n", " "), True):
        if name in NOT_IN_FREE: out.append("%s is NOT in the Free edition" % name)
        elif name in DANGEROUS and name not in PACK_OR_OPTION: out.append("%s is revoked from PUBLIC by this module (a migration must not call it)" % name)
        else: out.append("%s is a pack or option licensed separately outside the Free edition" % name)
    if any(re.search(rx, cu) for rx in DESTRUCTIVE) or re.search(r"\bALTER TABLE\b.*\bDROP\b", cu):
        if not any(re.match(r"\s*destructive-ack:\s*\S", c[0]) for c in comments): out.append("destructive statement without a `-- destructive-ack: <reason>` comment line")
    return list(dict.fromkeys(out))


def statement_texts(text):
    """The statements of an ACCEPTED migration, exactly as the source spells them (comments inside kept, the terminating `;` dropped)."""
    semis = []
    tokenize(text, None, semis)
    out, start = [], 0
    for off in semis:
        t = text[start:off].strip()
        if t: out.append(t)
        start = off + 1
    return out


def frame(stmts):
    """The framing the executor reads: `COUNT n`, then one base64 line per statement (UTF-8): content cannot be confused with the framing."""
    import base64
    return "COUNT %d\n" % len(stmts) + "".join(base64.b64encode(t.encode("utf-8")).decode("ascii") + "\n" for t in stmts)


if __name__ == "__main__":
    args = sys.argv[1:]
    lint = "--no-lint" not in args
    args = [x for x in args if x != "--no-lint"]
    if len(args) == 2 and args[0] in ("migration", "statements"):
        try: txt = open(args[1], encoding="utf-8").read()
        except (OSError, UnicodeDecodeError) as e: print("REFUSE: unreadable: %s" % e, file=sys.stderr if args[0] == "statements" else sys.stdout); sys.exit(1)
        msgs = check_migration(txt, lint)
        if args[0] == "migration":
            for m in msgs: print("REFUSE: " + m)
            sys.exit(1 if msgs else 0)
        if msgs:
            for m in msgs: print("REFUSE: " + m, file=sys.stderr)
            sys.exit(1)
        sys.stdout.write(frame(statement_texts(txt))); sys.exit(0)
    if args == ["features"]:
        for n in NOT_IN_FREE: print("not-in-free " + n)
        for n in PACK_OR_OPTION: print("pack-or-option " + n)
        for n in PUBLIC_REVOKED: print("public-revoked " + n)
        sys.exit(0)
    print("usage: oracle_sql.py migration FILE [--no-lint] | statements FILE [--no-lint] | features", file=sys.stderr); sys.exit(2)
