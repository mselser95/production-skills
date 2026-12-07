#!/usr/bin/env bash
# db-migration-lint.sh - a TEXT lint of SQL migrations for the DDL that locks or rewrites a live table.
#
#   db-migration-lint.sh [--allow-empty] DIR_OR_FILE [DIR_OR_FILE ...]
#
# Scans every *.sql file under each DIR (recursive) and each FILE given. Comments and string
# literals are removed before any rule matches (a rule is never satisfied or triggered by a comment
# or a string); only the suppression comments are read from the raw text.
#
# ZERO FILES SCANNED IS A FAILURE (exit 1), never a pass: a directory that is missing, empty or
# renamed would otherwise turn the lint into a green no-op. `--allow-empty` says "I know there is
# nothing to scan" and prints that fact on stdout. This module ships no migrations (db/migrations
# belongs to the service that adopts it, T24), so ITS OWN gate passes the flag; the service's gate must not.
#
# Rules (each finding: `FAIL <RULE> file:line: reason`; exit 1 if any):
#   INDEX-NOT-CONCURRENTLY   CREATE INDEX without CONCURRENTLY on a table not created earlier in the same
#                            file: it blocks every write to the table for the whole build
#   CONCURRENTLY-IN-TRANSACTION   CREATE/DROP INDEX or REINDEX ... CONCURRENTLY between BEGIN and COMMIT:
#                            the server refuses it at run time, so the migration fails half-way
#   ADD-COLUMN-NOT-NULL-NO-DEFAULT   ADD COLUMN ... NOT NULL with no DEFAULT: fails on any existing row
#   CONSTRAINT-NOT-VALID     ADD [CONSTRAINT x] FOREIGN KEY / CHECK without NOT VALID on a table not created
#                            earlier in the file: the validating scan runs under a lock that blocks writes
#                            (add it NOT VALID, then VALIDATE CONSTRAINT in a later statement)
#   ALTER-COLUMN-TYPE        ALTER COLUMN ... TYPE: usually rewrites the table under ACCESS EXCLUSIVE
#   NO-LOCK-TIMEOUT          DDL on a table not created in the file, and no `SET [LOCAL|SESSION] lock_timeout`
#                            before the first such statement: the DDL queues behind any long transaction and
#                            every later query queues behind it
#   DROP-WITHOUT-ACK         DROP TABLE / DROP COLUMN: data loss; needs the acknowledgement below. Statements after a
#                            `-- +goose Down` or `-- migrate:down` (dbmate) marker are NOT checked for this rule: a down
#                            section drops what the up section made, and flagging it would train people to suppress.
#                            Only those two markers are recognised; every other rule still applies in a down section
#   ADD-UNIQUE-PK-BUILDS-INDEX   ADD [CONSTRAINT x] UNIQUE / PRIMARY KEY on an existing table without USING INDEX
#   SET-NOT-NULL-SCANS       ALTER COLUMN ... SET NOT NULL on an existing table: full scan under ACCESS EXCLUSIVE
# A table made by `CREATE TABLE IF NOT EXISTS` counts as EXISTING (it may have been there already). `SET lock_timeout = 0`
# (or DEFAULT) disables the timeout and does not satisfy NO-LOCK-TIMEOUT.
# Suppression: `-- ddl-lint: allow <rule> <reason>` belongs to exactly ONE statement: the one with code on the comment's
# own line (a comment at the END of a line), else the one whose lines contain it, else the NEXT one. It never covers a
# following statement when it trails an earlier one. For NO-LOCK-TIMEOUT it may be anywhere in the file. The reason is
# mandatory; one without it is itself a finding
#   (NO-REASON) and suppresses nothing; an unknown rule name is a finding (UNKNOWN-RULE).
#
# WHAT IT CANNOT SEE: dynamic SQL (EXECUTE '...'), DO blocks and function bodies ($$ ... $$ are blanked,
# not read); a statement split across files; "created in the same migration" means the same FILE (a table
# from an earlier migration is "existing", which is the point); search_path or schema aliases (names are
# compared as written, lower-cased, without quotes); migration-tool directives (goose NO TRANSACTION,
# flyway executeInTransaction): a transaction is only an explicit BEGIN/START TRANSACTION ... COMMIT;
# whether a table is big or busy; that VALIDATE CONSTRAINT follows a NOT VALID. Also NOT covered (listed, no rule): a
# volatile DEFAULT on ADD COLUMN (random(), clock_timestamp(), ...: rewrites the table), GENERATED ... STORED columns,
# bigserial/serial (a sequence plus a default), RENAME, DROP CONSTRAINT/INDEX, and a SET lock_timeout that is not the first
# statement but still precedes the DDL (only "set before the first DDL" is checked, not its size).
# Exit: 0 clean / 1 findings or nothing scanned / 2 usage, unreadable file, python3 missing.
set -uo pipefail
command -v python3 >/dev/null 2>&1 || { echo "db-migration-lint: python3 is not available (nothing was checked)" >&2; exit 2; }
exec python3 -B -I - "$@" <<'PY'
import os, re, sys

RULES = ("INDEX-NOT-CONCURRENTLY", "CONCURRENTLY-IN-TRANSACTION", "ADD-COLUMN-NOT-NULL-NO-DEFAULT",
         "CONSTRAINT-NOT-VALID", "ALTER-COLUMN-TYPE", "NO-LOCK-TIMEOUT", "DROP-WITHOUT-ACK",
         "ADD-UNIQUE-PK-BUILDS-INDEX", "SET-NOT-NULL-SCANS")
ALLOW = re.compile(r"ddl-lint:\s*allow\b\s*(\S*)\s*(.*)$", re.I)


def usage(msg):
    print("db-migration-lint: " + msg, file=sys.stderr)
    print("usage: db-migration-lint.sh [--allow-empty] DIR_OR_FILE ...", file=sys.stderr)
    sys.exit(2)


def tokenize(raw):
    """-> (statements [(text, first_line, last_line)], comments [(line, text)])"""
    out, comments, i, n, line = [], [], 0, len(raw), 1
    stmts, cur, cur_line, line_code = [], [], None, False

    def put(s):
        nonlocal cur_line, line_code
        if s.strip():
            line_code = True
            if cur_line is None:
                cur_line = line
        cur.append(s)

    while i < n:
        c = raw[i]
        if c == "-" and raw.startswith("--", i):
            j = raw.find("\n", i)
            j = n if j < 0 else j
            comments.append((line, raw[i + 2:j], line_code))
            i = j
            continue
        if c == "/" and raw.startswith("/*", i):
            depth, j = 1, i + 2          # block comments NEST in PostgreSQL
            while j < n and depth:
                if raw.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif raw.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            line += raw.count("\n", i, j)
            put(" ")
            i = j
            continue
        if c == "'":
            j = i + 1
            esc = i > 0 and raw[i - 1] in "eE" and (i < 2 or not (raw[i - 2].isalnum() or raw[i - 2] == "_"))
            while j < n:
                if esc and raw[j] == "\\":   # E'it\'s': a backslash escapes the next character
                    j += 2
                    continue
                if raw[j] == "'":
                    if raw.startswith("''", j):
                        j += 2
                        continue
                    break
                j += 1
            line_end = raw.count("\n", i, j)
            body = raw[i + 1:j]
            # a literal that is only a number with a unit ('0', '5s') is kept: SET lock_timeout needs its value
            put("'" + body + "'" if re.fullmatch(r"\s*\d+(\.\d+)?\s*[A-Za-z]*\s*", body) else "''")
            line += line_end
            i = j + 1
            continue
        if c == "$":
            m = re.match(r"\$([A-Za-z_]\w*)?\$", raw[i:])
            if m:
                tag = m.group(0)
                j = raw.find(tag, i + len(tag))
                j = n if j < 0 else j + len(tag)
                put("$$ $$")
                line += raw.count("\n", i, j)
                i = j
                continue
        if c == '"':
            j = raw.find('"', i + 1)
            j = n - 1 if j < 0 else j
            put(raw[i + 1:j].replace(" ", "_"))
            i = j + 1
            continue
        if c == ";":
            text = " ".join("".join(cur).split())
            if text:
                stmts.append((text, cur_line, line))
            cur, cur_line = [], None
            i += 1
            continue
        if c == "\n":
            line += 1
            put(" ")
            line_code = False
            i += 1
            continue
        put(c)
        i += 1
    text = " ".join("".join(cur).split())
    if text:
        stmts.append((text, cur_line, line))
    return stmts, comments


def norm(name):
    return name.strip().strip('"').lower()


def top_level_split(s):
    parts, depth, cur = [], 0, []
    for ch in s:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    parts.append("".join(cur).strip())
    return parts


DOWN = re.compile(r"^\s*(\+goose\s+down\b|migrate:down\b)", re.I)
LOCK_OFF = re.compile(r"SET\s+(LOCAL\s+|SESSION\s+)?LOCK_TIMEOUT\s*(=|TO)\s*('?\s*(0+(\.0+)?\s*[A-Za-z]*|DEFAULT)\s*'?)\s*$", re.I)


def lint(path, raw):
    stmts, comments = tokenize(raw)
    findings, allows = [], []

    def target(ln, trailing):
        """index of the ONE statement a suppression comment belongs to: the statement that has code on its
        line (trailing comment), else the statement whose lines contain it, else the next one."""
        if trailing:
            hit = [k for k, (_, f, l) in enumerate(stmts) if f <= ln <= l]
            return hit[-1] if hit else None
        for k, (_, f, l) in enumerate(stmts):
            if f <= ln <= l or f > ln:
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
        elif not reason:
            findings.append((ln, "NO-REASON", "suppression of %s has no reason; it suppresses nothing" % rule))
        else:
            allows.append((ln, rule, target(ln, trailing)))

    def allowed(rule, idx):
        return any(r == rule and t == idx for _, r, t in allows)

    def allowed_anywhere(rule):
        return any(r == rule for _, r, _ in allows)

    created, in_tx, lock_set, pending_lock = set(), False, False, []
    for idx, (text, first, last) in enumerate(stmts):
        up = text.upper()

        def flag(rule, why):
            if not allowed(rule, idx):
                findings.append((first, rule, why))

        if re.match(r"(BEGIN|START\s+TRANSACTION)\b", up):
            in_tx = True
            continue
        if re.match(r"(COMMIT|END|ROLLBACK)\b", up) and not re.match(r"ROLLBACK\s+(TO|PREPARED)\b", up):
            in_tx = False
            continue
        if re.match(r"SET\s+(LOCAL\s+|SESSION\s+)?LOCK_TIMEOUT\b", up):
            # 0 (and DEFAULT, which is 0) DISABLES the timeout: it does not satisfy the rule
            lock_set = not LOCK_OFF.match(text)
            continue
        m = re.match(r"CREATE\s+(?:(?:GLOBAL\s+|LOCAL\s+)?(?:TEMP\s+|TEMPORARY\s+|UNLOGGED\s+))?TABLE\s+(IF\s+NOT\s+EXISTS\s+)?([\w.]+)", text, re.I)
        if m:
            if not m.group(1):   # IF NOT EXISTS: the table may already exist, so it is NOT "new in this file"
                created.add(norm(m.group(2)))
            continue
        existing_ddl = False
        m = re.match(r"CREATE\s+(?:UNIQUE\s+)?INDEX\s+(CONCURRENTLY\s+)?(?:IF\s+NOT\s+EXISTS\s+)?(?:[\w.]+\s+)?ON\s+(?:ONLY\s+)?([\w.]+)", text, re.I)
        if m:
            tbl = norm(m.group(2))
            if in_tx and m.group(1):
                flag("CONCURRENTLY-IN-TRANSACTION", "CREATE INDEX CONCURRENTLY inside an explicit transaction block; the server refuses it")
            if tbl not in created:
                existing_ddl = True
                if not m.group(1):
                    flag("INDEX-NOT-CONCURRENTLY", "CREATE INDEX on existing table %s without CONCURRENTLY blocks its writes for the whole build" % tbl)
        elif in_tx and re.match(r"(DROP\s+INDEX|REINDEX)\b", up) and re.search(r"\bCONCURRENTLY\b", up):
            flag("CONCURRENTLY-IN-TRANSACTION", "%s CONCURRENTLY inside an explicit transaction block; the server refuses it" % up.split()[0])
        in_down = down_line is not None and first > down_line
        m = re.match(r"DROP\s+TABLE\s+(?:IF\s+EXISTS\s+)?([\w.]+)", text, re.I)
        if m:
            existing_ddl = norm(m.group(1)) not in created or existing_ddl
            if not in_down:
                flag("DROP-WITHOUT-ACK", "DROP TABLE %s loses its data; acknowledge with -- ddl-lint: allow drop-without-ack <reason>" % norm(m.group(1)))
        m = re.match(r"ALTER\s+TABLE\s+(?:IF\s+EXISTS\s+)?(?:ONLY\s+)?([\w.]+)\s+(.*)$", text, re.I)
        if m:
            tbl = norm(m.group(1))
            on_new = tbl in created
            if not on_new:
                existing_ddl = True
            for act in top_level_split(m.group(2)):
                a = act.upper()
                if not on_new and re.match(r"ADD\s+(COLUMN\s+)?(IF\s+NOT\s+EXISTS\s+)?(?!CONSTRAINT\b|PRIMARY\b|UNIQUE\b|FOREIGN\b|CHECK\b|EXCLUDE\b)\S+\s", a) and re.search(r"\bNOT\s+NULL\b", a) and not re.search(r"\bDEFAULT\b|\bGENERATED\b", a):
                    flag("ADD-COLUMN-NOT-NULL-NO-DEFAULT", "ADD COLUMN NOT NULL without DEFAULT on %s fails when the table has rows" % tbl)
                if re.match(r"ADD\s+(CONSTRAINT\s+\S+\s+)?(FOREIGN\s+KEY|CHECK)\b", a) and not re.search(r"\bNOT\s+VALID\b", a) and not on_new:
                    flag("CONSTRAINT-NOT-VALID", "ADD FOREIGN KEY/CHECK on existing table %s without NOT VALID scans it under a write-blocking lock" % tbl)
                if not on_new and re.match(r"ADD\s+(CONSTRAINT\s+\S+\s+)?(UNIQUE|PRIMARY\s+KEY)\b", a) and not re.search(r"\bUSING\s+INDEX\b", a):
                    flag("ADD-UNIQUE-PK-BUILDS-INDEX", "ADD UNIQUE/PRIMARY KEY on existing table %s builds its index under a write-blocking lock; CREATE UNIQUE INDEX CONCURRENTLY first, then ADD CONSTRAINT ... USING INDEX" % tbl)
                if not on_new and re.match(r"ALTER\s+(COLUMN\s+)?\S+\s+SET\s+NOT\s+NULL\b", a):
                    flag("SET-NOT-NULL-SCANS", "SET NOT NULL on existing table %s scans it under ACCESS EXCLUSIVE unless a validated CHECK (col IS NOT NULL) already proves it" % tbl)
                if re.match(r"ALTER\s+(COLUMN\s+)?\S+\s+(SET\s+DATA\s+)?TYPE\b", a):
                    flag("ALTER-COLUMN-TYPE", "ALTER COLUMN TYPE on %s usually rewrites the whole table under ACCESS EXCLUSIVE" % tbl)
                if not in_down and re.match(r"DROP\s+(COLUMN\b|(?!CONSTRAINT\b|DEFAULT\b|NOT\b|IDENTITY\b|EXPRESSION\b)\S)", a):
                    flag("DROP-WITHOUT-ACK", "DROP COLUMN on %s loses its data; acknowledge with -- ddl-lint: allow drop-without-ack <reason>" % tbl)
        if existing_ddl and not lock_set:
            pending_lock.append((first, last))
    if pending_lock and not allowed_anywhere("NO-LOCK-TIMEOUT"):
        first, _ = pending_lock[0]
        findings.append((first, "NO-LOCK-TIMEOUT", "DDL on an existing table with no effective SET lock_timeout (0 disables it) before it: it queues behind a long transaction and blocks every later query"))
    return sorted(findings)


args = sys.argv[1:]
allow_empty = False
paths = []
for a in args:
    if a == "--allow-empty":
        allow_empty = True
    elif a.startswith("-"):
        usage("unknown option " + a)
    else:
        paths.append(a)
if not paths:
    usage("no directory or file given")
files = []
for p in paths:
    if os.path.isdir(p):
        for root, dirs, names in os.walk(p):
            dirs.sort()
            files += [os.path.join(root, f) for f in sorted(names) if f.lower().endswith(".sql")]
    elif os.path.isfile(p):
        files.append(p)
    elif not os.path.exists(p):
        pass  # a missing directory scans zero files; the zero-file rule below decides
    else:
        usage("not a file or directory: " + p)
bad = 0
for f in files:
    try:
        with open(f, encoding="utf-8") as fh:
            raw = fh.read()
    except (OSError, UnicodeDecodeError) as e:
        print("db-migration-lint: cannot read %s: %s" % (f, e), file=sys.stderr)
        sys.exit(2)
    for ln, rule, why in lint(f, raw):
        print("FAIL %s %s:%d: %s" % (rule, f, ln, why))
        bad += 1
if not files:
    if allow_empty:
        print("db-migration-lint: scanned 0 files (--allow-empty: no migrations to lint under %s)" % " ".join(paths))
        sys.exit(0)
    print("FAIL EMPTY: scanned 0 files under %s; a lint that scans nothing is not a pass (pass --allow-empty if there are truly no migrations)" % " ".join(paths))
    sys.exit(1)
if bad:
    print("db-migration-lint: RED (%d findings in %d files)" % (bad, len(files)))
    sys.exit(1)
print("db-migration-lint: OK (%d files)" % len(files))
PY
