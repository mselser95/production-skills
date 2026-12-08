"""skill-sql-live.py -- the pure parts of skill-sql-live.sh (no I/O except reading the markdown and writing the work dir),
so a selftest can prove them without Docker.

  extract <references-dir> <work-dir>   write fence.NNN.sql / fence.NNN.tag (runnable), skip.NNN (templates, opt-outs)
                                        and refuse.NNN (a fence the DENY-LIST refuses to run; see refusal())
  orphans <now-epoch> <max-age-seconds> read database names on stdin; print the ones that are lane databases (strict
                                        name grammar) whose UTC creation stamp, encoded in the name, is older than the bound
  classify                              read psql output on stdin (VERBOSITY=sqlstate); print `FAIL <states>`,
                                        `TOLERATED <states>` or `OK`; exit 1 only for FAIL

Rules (the header of skill-sql-live.sh states the same):
  * only a references file carrying `<!-- sql-parse -->` is read;
  * a fence with an angle-bracket placeholder (<t>, <pid>) is a template: skipped and listed;
  * positional parameters $1, $2, ... $10 are replaced BY TOKEN with NULL (so $10 is not NULL0), except in a fence
    naming GENERIC_PLAN, which needs the parameters and runs as written;
  * a fence that names pg_stat_statements is skipped, with that reason, when the server did not preload it (flag --no-pgss).
SQLSTATE verdicts: class 22 (data exception) and 23 (integrity violation) are TOLERATED (a NULL bound for a NOT NULL
column is not a text defect); every other state is a FAIL (42 syntax or name, 25001 CONCURRENTLY inside a transaction,
0A000, 55000 ...)."""
import calendar
import importlib.util
import os
import re
import sys
import time

MARK = "<!-- sql-parse -->"
FENCE = re.compile(r"^```sql[ \t]*\n(.*?)^```[ \t]*$", re.S | re.M)
PLACEHOLDER = re.compile(r"<[a-z_ ]+>")
PARAM = re.compile(r"\$[0-9]+(?![0-9A-Za-z_])")
STATE = re.compile(r"^ERROR:\s+([0-9A-Z]{5})\b", re.M)
TOLERATED_CLASSES = ("22", "23")
# a lane database is named skill_sql_live_<UTC yyyymmddHHMMSS>_<pid>_<random>: the stamp is the creation evidence the sweep
# reads, and the strict grammar is why a sweep can never drop a database that merely resembles the prefix
DBNAME = re.compile(r"^skill_sql_live_r?([0-9]{14})_[0-9]+_[0-9]+$")  # r = the role that owns the database
# opt-out: the line directly above a fence, `<!-- sql-live-skip: <reason> -->`; the fence is then SKIPPED, never run
OPTOUT = re.compile(r"^<!--\s*sql-live-skip:\s*(.*?)\s*-->$")
# superuser: the line directly above a fence, `<!-- sql-live-superuser: <reason> -->`; ONLY such a fence runs as superuser
# (every other fence runs as a role that owns nothing but the scratch database); the refusal applies to it in full
SUMARK = re.compile(r"^<!--\s*sql-live-superuser:\s*(.*?)\s*-->$")
MIN_REASON = 8


def orphans(names, now, max_age):
    """-> lane databases older than max_age seconds (by the stamp in the name), oldest first."""
    out = []
    for name in names:
        m = DBNAME.match(name.strip())
        if not m:
            continue
        try:
            made = calendar.timegm(time.strptime(m.group(1), "%Y%m%d%H%M%S"))
        except ValueError:
            continue
        if now - made > max_age:
            out.append((made, name.strip()))
    return [n for _, n in sorted(out)]


# ---- DENY-LIST -------------------------------------------------------------------------------------------------------
# Fences run as a role that owns only the scratch database (superuser only for a fence carrying the sql-live-superuser
# marker, which gets this same refusal in full), and a fence that leaves the scratch database or the SQL session is refused
# BEFORE anything runs. Tokens, not substrings (prod-new/modules/db-postgres/db/py/sqlclass.py, the reader the static check uses):
# a forbidden word inside a string literal or a comment is not a token and does not trip it, and a keyword split across
# lines or spaced oddly still is one. WHAT IT CANNOT CATCH (the residual, also stated in skill-sql-live.sh):
#   * SQL built at run time in text the tokeniser sees as a string: `EXECUTE format(...)` and DO are refused, and a
#     CREATE FUNCTION/PROCEDURE body is scanned recursively, but a name computed by concatenation inside a body that
#     passes the scan, or `set_config(<computed name>, ...)`, is not seen;
#   * a function that is ALREADY in the server and does harm under a name not listed here (the list is names, not
#     capabilities), and extensions outside the listed ones;
#   * psql variable interpolation (`:name`) producing a forbidden word: no `\set` can run (backslash is refused) but a
#     variable set by the environment could;
# the real boundary is the throwaway container; this list only stops an honest mistake in a reference from leaving it.
FORBIDDEN_FUNCS = {"pg_stat_file", "lo_import", "lo_export", "pg_terminate_backend", "pg_cancel_backend", "pg_reload_conf",
                   "pg_rotate_logfile", "pg_promote", "pg_switch_wal", "pg_stat_statements_reset", "pg_wal_replay_pause",
                   "query_to_xml", "query_to_xml_and_xmlschema", "query_to_xmlschema", "cursor_to_xml", "cursor_to_xmlschema"}
FORBIDDEN_PREFIXES = ("pg_read_", "pg_ls_", "pg_file_", "dblink", "pg_logdir")
BAD_EXTENSIONS = ("dblink", "postgres_fdw", "file_fdw", "adminpack", "plpython", "pltcl", "plperlu", "plsh", "plr")
DDL = ("CREATE", "DROP", "ALTER")
ADMIN_OBJECTS = ("DATABASE", "ROLE", "USER", "GROUP", "TABLESPACE", "SERVER", "SUBSCRIPTION", "LANGUAGE", "FOREIGN", "EVENT")
SHARED_OBJECTS = ("DATABASE", "ROLE", "TABLESPACE")
ALLOWED_LANGUAGES = ("sql", "plpgsql")
COPY_OK_END = ("STDIN", "STDOUT")
BUILDERS = ("format", "concat", "concat_ws", "quote_literal", "quote_ident", "quote_nullable")


def _sqlclass():
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "..", "..", "prod-new", "modules", "db-postgres", "db", "py", "sqlclass.py")
    spec = importlib.util.spec_from_file_location("sqlclass", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _statements(toks):
    cur = []
    for t in toks:
        if t[0] == "punct" and t[1] == ";":
            if cur:
                yield cur
            cur = []
        else:
            cur.append(t)
    if cur:
        yield cur


def _kw(stmt):
    return [t[1].upper() if t[0] == "word" else "?" for t in stmt]


def _names(stmt):
    return [t[1].lower() for t in stmt if t[0] in ("word", "qident")]


def _inner(tok):
    """the text a string or dollar token holds, for a function body"""
    text = tok[1]
    if tok[0] == "dollar":
        end = text.index("$", 1) + 1
        return text[end:len(text) - end]
    if text[:1] in "eE":
        text = text[1:]
    return text[1:-1].replace("''", "'")


def _statement_refusal(sc, stmt, nested):
    kw, names = _kw(stmt), _names(stmt)
    if not kw:
        return None
    starts = range(len(kw)) if nested else (0,)
    for i in starts:
        k = kw[i:]
        if k[0] == "DO":
            return "a DO block runs code this list cannot read"
        if k[0] == "LOAD":
            return "LOAD loads a shared library into the server"
        if k[0] == "IMPORT":
            return "IMPORT FOREIGN SCHEMA reaches another server"
        if k[0] in DDL and len(k) > 1 and k[1] in ADMIN_OBJECTS:
            return "%s %s changes something outside the scratch database" % (k[0], k[1])
        if k[0] == "CREATE" and "LANGUAGE" in k[1:4]:
            return "CREATE LANGUAGE adds an untrusted language"
        if k[0] in ("REASSIGN", "DROP") and k[1:2] == ["OWNED"]:
            return "%s OWNED also reaches shared objects (a database or tablespace owned by the role) and, for DROP, drops the role's tables" % k[0]
        if k[:2] == ["ALTER", "SYSTEM"]:
            return "ALTER SYSTEM rewrites the server's settings"
        if k[0] in ("SET", "RESET") and any(w in ("ROLE", "AUTHORIZATION") for w in k[1:4]):
            return "%s ROLE / SESSION AUTHORIZATION changes who the session is" % k[0]
        if k[0] in ("SET", "RESET") and any(n == "session_authorization" or n == "role" for n in names[i + 1:i + 4]):
            return "%s of role / session_authorization changes who the session is" % k[0]
        if k[0] == "VACUUM" and "FULL" in k[1:6]:
            return "VACUUM FULL rewrites tables under an exclusive lock and can be database-wide"
        if k[0] == "REINDEX" and any(w in ("DATABASE", "SYSTEM") for w in k[1:6]):
            return "REINDEX DATABASE/SYSTEM is not scoped to a table"
        if k[0] == "CREATE" and "EXTENSION" in k[1:4]:
            after = names[names.index("extension") + 1:] if "extension" in names else []
            for n in after:
                if n.startswith(BAD_EXTENSIONS):
                    return "CREATE EXTENSION %s reaches files, other servers or untrusted code" % n
        if k[0] == "COPY":
            depth, first = 0, None
            for j, t in enumerate(stmt[i:]):
                if t[0] == "punct" and t[1] == "(":
                    depth += 1
                elif t[0] == "punct" and t[1] == ")":
                    depth -= 1
                elif depth <= 0 and k[j] in ("TO", "FROM"):
                    first = j
                    break
            tail = k[first + 1] if first is not None and first + 1 < len(k) else ""
            if tail not in COPY_OK_END:
                return "COPY other than TO STDOUT / FROM STDIN touches server files or a program"
        if k[0] in ("GRANT", "REVOKE"):
            if "ON" not in k:
                return "%s of a role membership changes who may do what outside the scratch database" % k[0]
            nxt = k[k.index("ON") + 1:k.index("ON") + 2]
            if nxt and nxt[0] in ("DATABASE", "TABLESPACE", "LANGUAGE", "FOREIGN", "LARGE"):
                return "%s ON %s is a shared or server-level object" % (k[0], nxt[0])
        if (k[0] == "COMMENT" and k[1:2] == ["ON"] and k[2:3] and k[2] in SHARED_OBJECTS) or \
                (k[0] == "SECURITY" and k[1:2] == ["LABEL"] and "ON" in k and k[k.index("ON") + 1:k.index("ON") + 2] and k[k.index("ON") + 1] in SHARED_OBJECTS):
            return "%s ON a database, role or tablespace writes a shared catalog" % k[0]
        if k[0] == "EXECUTE" and i == 0 and not nested:
            nxt = stmt[1] if len(stmt) > 1 else None
            if nxt is None or nxt[0] not in ("word", "qident") or nxt[1].lower() in BUILDERS:
                return "EXECUTE of built text is dynamic SQL"
        if nested and k[0] == "EXECUTE":
            return "EXECUTE inside a function body is dynamic SQL"
    if kw[0] == "CREATE" and any(w in ("FUNCTION", "PROCEDURE") for w in kw[1:5]):
        for j, t in enumerate(stmt):
            if t[0] == "word" and t[1].upper() == "LANGUAGE":
                nt = stmt[j + 1] if j + 1 < len(stmt) else None
                lang = None
                if nt is not None and nt[0] in ("word", "qident"):
                    lang = nt[1].strip().lower()
                elif nt is not None and nt[0] == "string":
                    lang = _inner(nt).strip().lower()
                if lang not in ALLOWED_LANGUAGES:
                    return "LANGUAGE %s: only %s may be defined in a fence" % (lang or "(unreadable)", " and ".join(sorted(ALLOWED_LANGUAGES)))
        for t in stmt:
            if t[0] in ("string", "dollar"):
                body = _inner(t)
                r = refusal(body, nested=True)
                if r:
                    return "function body: " + r
    return None


def _spans(sc, text):
    """-> [(kind, text, line, start, end)]: the sqlclass tokens with their place in `text`. The tokeniser drops whitespace and
    comments only, so each token is searched for exactly where the skipping of those stops; a token that is not there raises."""
    toks, out, pos, n = sc.tokenize(text), [], 0, len(text)
    for kind, tx, line in toks:
        while pos < n:
            if text[pos] in " \t\r\n\f\v":
                pos += 1
            elif text.startswith("--", pos):
                j = text.find("\n", pos)
                pos = n if j < 0 else j
            elif text.startswith("/*", pos):
                depth, pos = 1, pos + 2
                while pos < n and depth:
                    if text.startswith("/*", pos):
                        depth, pos = depth + 1, pos + 2
                    elif text.startswith("*/", pos):
                        depth, pos = depth - 1, pos + 2
                    else:
                        pos += 1
            else:
                break
        raw = '"' + tx.replace('"', '""') + '"' if kind == "qident" else tx
        if not text.startswith(raw, pos):
            raise sc.SqlError("internal: token %r is not where the reader expected it (line %d)" % (raw[:20], line))
        out.append((kind, tx, line, pos, pos + len(raw)))
        pos += len(raw)
    return out


def bind(fence):
    """positional parameters $1, $2 ... -> NULL BY TOKEN: only a `$` immediately followed by digits, outside strings, quoted
    identifiers, dollar-quoted bodies and comments (they are tokens or skipped text, never `$` + number). A fence naming
    GENERIC_PLAN keeps them. The caller runs refusal() on the RETURNED text, which is the text that is executed."""
    if "GENERIC_PLAN" in fence:
        return fence
    sc = _sqlclass()
    try:
        sp = _spans(sc, fence)
    except sc.SqlError:
        return fence
    out, last = [], 0
    for i, t in enumerate(sp[:-1]):
        nx = sp[i + 1]
        if t[0] == "punct" and t[1] == "$" and nx[0] == "number" and nx[1].isdigit() and nx[3] == t[4]:
            if nx[4] < len(fence) and (fence[nx[4]].isalnum() or fence[nx[4]] == "_"):
                continue
            out.append(fence[last:t[3]])
            out.append("NULL")
            last = nx[4]
    out.append(fence[last:])
    return "".join(out)


def sha256(text):
    import hashlib
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def refusal(body, nested=False):
    """-> None when the fence may run, else the reason it is refused (one line). Pass the EXACT text that will be executed."""
    sc = _sqlclass()
    try:
        sp = _spans(sc, body)
    except sc.SqlError as e:
        return "cannot be read as SQL (%s); an unreadable fence is not run" % e
    toks = [t[:3] for t in sp]
    for i, t in enumerate(sp):
        if t[0] == "word" and t[1].lower() == "uescape":
            return "UESCAPE: a Unicode-escaped name is not compared as written"
        if t[0] == "word" and t[1].lower() == "u" and i + 2 < len(sp) and sp[i + 1][1] == "&" and sp[i + 1][3] == t[4] \
                and sp[i + 2][0] in ("qident", "string") and sp[i + 2][3] == sp[i + 1][4]:
            return "a U& Unicode-escaped identifier or string can spell a forbidden name (line %d)" % t[2]
    if not nested:
        for t in toks:
            if t[0] == "punct" and t[1] == "\\":
                return "a psql meta-command or backslash outside a string (line %d): \\! runs a shell, \\c changes database, \\copy, \\i, \\o, \\g | program" % t[2]
    for t in toks:
        if t[0] in ("word", "qident"):
            n = t[1].lower()
            if n in FORBIDDEN_FUNCS or n.startswith(FORBIDDEN_PREFIXES):
                return "%s reads server files, signals other sessions or changes the server" % n
    for stmt in _statements(toks):
        r = _statement_refusal(sc, stmt, nested)
        if r:
            return r
        names = _names(stmt)
        if "set_config" in names and any(t[0] == "string" and re.search(r"role|session_authorization", t[1], re.I) for t in stmt):
            return "set_config of role / session_authorization changes who the session is"
    return None


def extract(refs, work, pgss=True):
    n = 0
    for name in sorted(os.listdir(refs)):
        if not name.endswith(".md"):
            continue
        with open(os.path.join(refs, name), encoding="utf-8") as f:
            text = f.read()
        if MARK not in text:
            continue
        for i, m in enumerate(FENCE.finditer(text), 1):
            body = m.group(1)
            tag = "%s#%d" % (name[:-3], i)
            reason = None
            refuse = None
            su = None
            prev = text[:m.start() - 1].rsplit("\n", 1)[-1] if m.start() else ""
            opt = OPTOUT.match(prev.strip())
            if opt:
                if len(opt.group(1)) < MIN_REASON:
                    refuse = "the sql-live-skip opt-out carries no reasoned explanation (at least %d characters)" % MIN_REASON
                else:
                    reason = "opt-out sql-live-skip: %s" % opt.group(1)
            else:
                su = None
                sm = SUMARK.match(prev.strip())
                if sm and len(sm.group(1)) < MIN_REASON:
                    refuse = "the sql-live-superuser marker carries no reasoned explanation (at least %d characters)" % MIN_REASON
                elif sm:
                    su = sm.group(1)
                if not refuse:
                    bound = bind(body)
                    refuse = refusal(bound)
            if refuse:
                with open(os.path.join(work, "refuse.%03d" % n), "w") as f:
                    f.write("%s  (%s)" % (tag, refuse))
                n += 1
                continue
            if reason:
                pass
            elif PLACEHOLDER.search(body):
                reason = "template with an angle-bracket placeholder"
            elif not pgss and "pg_stat_statements" in body:
                reason = "needs pg_stat_statements, which this server did not preload (the lane never alters a server)"
            if reason:
                with open(os.path.join(work, "skip.%03d" % n), "w") as f:
                    f.write("%s  (%s)" % (tag, reason))
            else:
                with open(os.path.join(work, "fence.%03d.tag" % n), "w") as f:
                    f.write(tag)
                with open(os.path.join(work, "fence.%03d.sql" % n), "w", newline="") as f:
                    f.write(bound)
                with open(os.path.join(work, "fence.%03d.sql" % n), newline="", encoding="utf-8") as f:
                    assert f.read() == bound, "the executed text differs from the checked text"
                with open(os.path.join(work, "fence.%03d.sha" % n), "w") as f:
                    f.write(sha256(bound))
                if su:
                    with open(os.path.join(work, "fence.%03d.su" % n), "w") as f:
                        f.write(su)
            n += 1
    return n


def classify(output):
    states = STATE.findall(output)
    bad = [s for s in states if not s.startswith(TOLERATED_CLASSES)]
    if bad:
        return "FAIL", bad
    if states:
        return "TOLERATED", states
    return "OK", []


def batch(directory):
    """selftest helper: for every <n>.sql in `directory`, run the SAME extract() a one-fence references file would get and print
    `<n> refused|runs|skipped`, so a hundred cases cost one interpreter instead of a hundred"""
    import tempfile
    for name in sorted(f for f in os.listdir(directory) if f.endswith(".sql")):
        with open(os.path.join(directory, name), encoding="utf-8") as f:
            sql = f.read()
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(d + "/r")
            os.makedirs(d + "/w")
            with open(d + "/r/v.md", "w", encoding="utf-8") as f:
                f.write("<!-- sql-parse -->\n```sql\n%s\n```\n" % sql)
            extract(d + "/r", d + "/w")
            got = "refused" if os.path.exists(d + "/w/refuse.000") else "runs" if os.path.exists(d + "/w/fence.000.sql") else "skipped"
        print("%s %s" % (name[:-4], got))
    return 0


def main(argv):
    if len(argv) >= 4 and argv[1] == "extract":
        pgss = "--no-pgss" not in argv[4:]
        extract(argv[2], argv[3], pgss)
        return 0
    if len(argv) == 2 and argv[1] == "classify":
        verdict, states = classify(sys.stdin.read())
        print(verdict + (" " + " ".join(sorted(set(states))) if states else ""))
        return 1 if verdict == "FAIL" else 0
    if len(argv) == 4 and argv[1] == "orphans":
        for name in orphans(sys.stdin.read().split(), int(argv[2]), int(argv[3])):
            print(name)
        return 0
    if len(argv) == 3 and argv[1] == "batch":
        return batch(argv[2])
    if len(argv) == 3 and argv[1] == "sha256":
        with open(argv[2], newline="", encoding="utf-8") as f:
            print(sha256(f.read()))
        return 0
    print("usage: skill-sql-live.py extract <refs> <work> [--no-pgss] | classify | orphans <now> <age>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
