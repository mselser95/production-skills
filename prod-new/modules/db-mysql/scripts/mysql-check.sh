#!/usr/bin/env bash
# mysql-check.sh - hermetic static gate for the db-mysql module (MariaDB). No docker, no network, seconds.
#   mysql-check.sh [--root MODULE_DIR] [--manifest]     (MODULE_DIR holds mysql/; module.json too when --manifest)
#   mysql-check.sh --live-sh FILE...   (print what live_sh keeps of each file; for the selftest)
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`.
# Dead-code reduction (live_sh) is a drift guard, not a sandbox: see THREAT MODEL above live_sh().
# Rules:
#   MODULE-JSON  manifest is exactly the database/mysql unit, placement mysql/** and scripts/**
#   IMAGE-PIN    every image (compose, overlay, locks) is tag@sha256 digest and equals image.lock; no latest
#   STALE        image.lock verified_utc present and not older than 365 days
#   SECRETS      no password literal, private key or credentialed URL in the tree; compose (parsed as YAML, every string of every
#                service) carries no password in env or argv (only *_FILE paths), no MYSQL_PWD / -p<x> / --password anywhere, no
#                world-readable chmod, tls-init writes 0400 files
#   TLS          require_secure_transport ON (effective [mysqld] group), ssl_* set, TLS 1.2+ only, every network account REQUIRE SSL, clients verify the server,
#                the exporter option file carries ssl-ca
#   ROLE         every SQL file is TOKENISED (comments, strings, quoting, case, line breaks); every GRANT is checked against an
#                exact allowlist per account (app_migrator, app_rw, app_ro, monitor, backup); unknown accounts, GRANT OPTION, *.* for an
#                app role, account statements outside 10-roles.sql, or a network root FAIL
#   CONF         the cnf is PARSED (sections, last-wins duplicates are a FAIL, !include is a FAIL, -/_ and ON/1 normalised); strict sql_mode, utf8mb4 + deterministic collation, local_infile 0, skip_name_resolve, slow log, log_queries_not_using_indexes,
#                performance_schema, binlog and InnoDB durability settings
#   PORTS        every published port of every service binds 127.0.0.1 explicitly (any YAML spelling); no host network, privileged, cap_add, docker.sock
#   HARDENING    compose files are parsed as a strict YAML subset (anything outside it FAILS); EVERY service has cap_drop ALL, read_only, no-new-privileges,
#                cpus, mem_limit, pids_limit, a non-root user; the server healthcheck is a verified-TLS query
#   SCHEMA       any spelling of CREATE TABLE: InnoDB, PRIMARY KEY, explicit utf8mb4 + COLLATE, no FLOAT/DOUBLE/REAL, money-like columns DECIMAL, NOT NULL, CHECK + FK
#   MIGRATION    NNNN_snake.sql contiguous from 0001, ONE idempotent statement per file, no GRANT/USE/SET/DROP DATABASE, no down sections,
#                ledger with checksum + state, runner keeps its refusals and its lock
#   PLACEMENT-PREFIX (--manifest) every directory this module places under scripts/tests starts with mysql-: two modules may not place the same file
#   MIGRATION-LINT   the migrations pass scripts/mysql_migration_lint.py (a tokenised lint of the DDL that locks, rewrites or destroys; rules in its header)
#   EXPLAIN      every query has an expectation naming an index that exists in the migrations (and the plan gate keeps its checks)
#   METRICS      required-metrics.txt vs alerts: no unknown name, no orphan, the exporter collectors that produce them are enabled
#   ALERT-TEST   every alert has a test where it fires and one where it stays quiet; every alert has its annotations
#   RUNBOOK      every alert's runbook anchor is a heading of RUNBOOK.md; README documents mariadb-dump, mariadb-backup and a restore drill
#   CLIENT       CLIENT.md DSN requires TLS verification and carries connect/read/write timeouts
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
MANIFEST=0; ONLY=; BATCH=; LIVE=
while [ "$#" -gt 0 ]; do
  case $1 in
    --root) [ "$#" -ge 2 ] || { echo "usage: mysql-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] | --live-sh FILE..." >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2;;
    --manifest) MANIFEST=1; shift;;
    --live-sh) shift; LIVE=1; break;;
    --batch) [ "$#" -ge 2 ] || exit 2; BATCH=$2; shift 2;;
    --only) [ "$#" -ge 2 ] || { echo "usage: mysql-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] | --live-sh FILE..." >&2; exit 2; }; ONLY=$2; shift 2;;
    *) echo "usage: mysql-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] | --live-sh FILE..." >&2; exit 2;;
  esac
done
PYARGS=("$R" "$MANIFEST" "$ONLY"); [ -z "${BATCH:-}" ] || PYARGS=(--batch "$BATCH")
[ -z "$LIVE" ] || PYARGS=(--live-sh "$@")
exec python3 -B -I - ${PYARGS[@]+"${PYARGS[@]}"} <<'PY'
import sys
# live_sh(text): the lines of a shell file that can RUN, decided on its STRUCTURE, not on one regex per statement: comments dropped; the body of a heredoc that is only
# PRINTED (`: <<X`, or cat/echo/printf with no pipe and no redirect on its command line) dropped (one that feeds a command or writes a file stays); the body of a block that
# cannot run dropped (then-branch of `if false`, else-branch of `if true`, body of `while false` / `until true`; if/while/until/for/case nesting counted; a one-line
# `if false; then ..; fi` too). The control lines themselves are KEPT whenever the state around them is live (`if ! f; then`, `done < <(cmd)` carry live text).
# WHEN IN DOUBT THE LINE IS KEPT: dropping live code is the worse error (a false red the day a rule reads it), keeping a decoy is the documented limit.
# THREAT MODEL: a guard against honest drift and plausible mistakes, not a sandbox against an author who hides code on purpose. KNOWN LIMITS (not detected): `then` on
# its own line, other always-false conditions, `exit` before the statement, a function defined and never called, `|| true` tails, an `elif` branch of a dead `if`.
FALSE_C = r"(?:false|/bin/false|!\s*true|\[\s+0\s+-eq\s+1\s+\]|\[\s+1\s+-eq\s+0\s+\])"; TRUE_C = r"(?:true|/bin/true|:|\[\s+1\s+-eq\s+1\s+\]|\[\s+0\s+-eq\s+0\s+\])"
def live_sh(text):
    import re
    out = []; stack = []; hd = None   # stack frame: [kind, body_dead_now, else_dead]
    for l in text.splitlines():
        dead = any(st[1] for st in stack)
        if hd is not None:
            if l.strip() == hd[0]: hd = None
            elif not hd[1] and not dead: out.append(l)
            continue
        if re.match(r"\s*#", l): continue
        c = re.sub(r"\s#\s.*$", "", l)
        bare = re.sub(r"(<<-?\s*)([\"'])(\w+)\2|\$\(\(.*?\)\)|\"[^\"]*\"|'[^']*'", lambda mm: mm.group(1) + mm.group(3) if mm.group(3) else "", c)   # quotes and $(( )) cannot hold a heredoc operator
        hm = re.search(r"(?<![<\w])<<-?\s*['\"]?([A-Za-z_]\w*)", bare)
        if hm:
            head = bare[:hm.start()].strip()
            hd = (hm.group(1), (head == ":" or re.match(r"(?:cat|echo|printf)\b", head) is not None) and "|" not in bare and ">" not in bare)
        m = re.match(r"\s*(if|while|until)\s+(.*?)\s*;\s*(?:then|do)\b", c)
        one = re.search(r";\s*(?:fi|done)\b[^;]*$", c) is not None
        if one:   # opener and closer on one line: no frame; kept unless it is ENTIRELY a dead branch
            k = "?"
            if m: k = "f" if re.fullmatch(FALSE_C, m.group(2)) else "t" if re.fullmatch(TRUE_C, m.group(2)) else "?"
            entirely_dead = m is not None and not re.search(r"\b(?:else|elif)\b", c) and (k == "t" if m.group(1) == "until" else k == "f")
            # one-line if/else: emit ONLY the live branch, and only for an UNAMBIGUOUS line (exactly one if/then/else/fi outside quotes, and exactly three `; then|else|fi`
            # in the raw text, so no quoted `; else` and no nested if). Anything else is kept WHOLE: a decoy surviving on such a line is inside the stated limits, dropping live text is not.
            if m and m.group(1) == "if" and k in "ft" and not re.search(r"\belif\b", c):
                em = re.match(r"(\s*if\s.*?;\s*then\b)(.*?)(;\s*else\b)(.*?)(;\s*fi\b.*)$", c)
                if em and re.findall(r"\b(?:if|then|elif|else|fi)\b", bare) == ["if", "then", "else", "fi"] and len(re.findall(r";\s*(?:then|else|fi)\b", c)) == 3: l = em[1] + (" :" if k == "f" else em[2]) + em[3] + (em[4] if k == "f" else " :") + em[5]
            if not dead and not entirely_dead: out.append(l)
            continue
        if m:
            k = "f" if re.fullmatch(FALSE_C, m.group(2)) else "t" if re.fullmatch(TRUE_C, m.group(2)) else "?"
            if not dead: out.append(l)
            stack.append([m.group(1), (k == "t") if m.group(1) == "until" else (k == "f"), (k == "t") and m.group(1) == "if"]); continue
        if re.match(r"\s*(?:if|while|until|for|select)\b", c) or (re.match(r"\s*case\b", c) and not re.search(r"\besac\b", c)):
            if not dead: out.append(l)
            stack.append(["x", False, False]); continue
        if re.match(r"\s*(?:else|elif)\b", c) and stack:
            if stack[-1][0] == "if": stack[-1][1] = stack[-1][2] if re.match(r"\s*else\b", c) else False
            if not any(st[1] for st in stack[:-1]): out.append(l)
            continue
        if re.match(r"\s*(?:fi|done|esac)\b", c) and stack:
            stack.pop()
            if not any(st[1] for st in stack): out.append(l)
            continue
        if not dead: out.append(l)
    return "\n".join(out)
def _main(R, MANIFEST, ONLY):
    import json, os, re, sys, datetime
    M = R + "/mysql"; O = M + "/observability"
    fails = []
    def fail(rule, msg):
        if not ONLY or rule == ONLY: fails.append("FAIL %s: %s" % (rule, msg))
    def rd(p):
        try: return open(p, encoding="utf-8").read()
        except OSError: fail("MODULE-JSON" if p.endswith("module.json") else "MISSING", p[len(R)+1:]); return ""
    def lock(p):
        d = {}
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#") and " = " in l:
                k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
        return d
    def ls(p, ext=None):
        return sorted(f for f in os.listdir(p) if ext is None or f.endswith(ext)) if os.path.isdir(p) else []
    DIG = re.compile(r"^sha256:[0-9a-f]{64}$")

    # ---------- a strict YAML subset (block maps, block lists, flow lists/maps, scalars); anything else raises ----------
    class YErr(Exception): pass
    def ycut(line):
        q = None
        for i, ch in enumerate(line):
            if q:
                if ch == q: q = None
            elif ch in "\"'": q = ch
            elif ch == "#" and (i == 0 or line[i-1] in " \t"): return line[:i]
        return line
    def yscalar(t):
        t = t.strip()
        if t[:1] == '"':
            if len(t) < 2 or t[-1] != '"': raise YErr("bad double quote: " + t)
            return re.sub(r'\\(["\\])', r"\1", t[1:-1])
        if t[:1] == "'":
            if len(t) < 2 or t[-1] != "'": raise YErr("bad single quote: " + t)
            return t[1:-1].replace("''", "'")
        if t == "" or t[0] in "&*!|>%@`" or " #" in t: raise YErr("unsupported scalar: " + t)
        if t in ("true", "false"): return t == "true"
        if t in ("null", "~"): return None
        if re.fullmatch(r"-?\d+", t): return int(t)
        if re.fullmatch(r"-?\d+\.\d+", t): return float(t)
        return t
    def yflow(s, i, key=False):
        while i < len(s) and s[i] == " ": i += 1
        if i >= len(s): raise YErr("unexpected end of flow value")
        c = s[i]
        if c == "[":
            i += 1; out = []
            while True:
                while s[i] == " ": i += 1
                if s[i] == "]": return out, i + 1
                v, i = yflow(s, i); out.append(v)
                while s[i] == " ": i += 1
                if s[i] == ",": i += 1
                elif s[i] != "]": raise YErr("bad flow list")
        if c == "{":
            i += 1; out = {}
            while True:
                while s[i] == " ": i += 1
                if s[i] == "}": return out, i + 1
                k, i = yflow(s, i, True)
                while s[i] == " ": i += 1
                if s[i] != ":": raise YErr("bad flow map")
                v, i = yflow(s, i + 1); out[k] = v
                while s[i] == " ": i += 1
                if s[i] == ",": i += 1
                elif s[i] != "}": raise YErr("bad flow map")
        if c in "\"'":
            j = i + 1
            while j < len(s) and s[j] != c:
                j += 2 if (c == '"' and s[j] == "\\") else 1
            return yscalar(s[i:j+1]), j + 1
        j = i
        while j < len(s) and s[j] not in ",]}" and not (key and s[j] == ":"): j += 1
        return yscalar(s[i:j]), j
    def yvalue(rest):
        if rest[0] in "[{":
            v, i = yflow(rest, 0)
            if rest[i:].strip(): raise YErr("trailing text after flow value: " + rest)
            return v
        return yscalar(rest)
    def ykv(c):
        q = None
        for i, ch in enumerate(c):
            if q:
                if ch == q: q = None
            elif ch in "\"'": q = ch
            elif ch == ":" and (i + 1 == len(c) or c[i+1] == " "): return yscalar(c[:i]), c[i+1:].strip()
        return None
    def ymap(L, i, ind):
        d = {}
        while i < len(L) and L[i][0] == ind:
            c = L[i][1]
            if c.startswith("- ") or c == "-": raise YErr("list item inside a mapping: " + c)
            kv = ykv(c)
            if not kv: raise YErr("not a key: value line: " + c)
            k, rest = kv
            if k in d: raise YErr("duplicate key " + str(k))
            if rest == "":
                if i + 1 < len(L) and L[i+1][0] > ind: v, i = yblock(L, i + 1, L[i+1][0])
                elif i + 1 < len(L) and L[i+1][0] == ind and L[i+1][1].startswith("- "): v, i = yseq(L, i + 1, ind)
                else: v = None; i += 1
            else: v = yvalue(rest); i += 1
            d[k] = v
        if i < len(L) and L[i][0] > ind: raise YErr("bad indentation near: " + L[i][1])
        return d, i
    def yseq(L, i, ind):
        out = []
        while i < len(L) and L[i][0] == ind and (L[i][1].startswith("- ") or L[i][1] == "-"):
            rest = L[i][1][1:].strip()
            if rest == "":
                if i + 1 < len(L) and L[i+1][0] > ind: v, i = yblock(L, i + 1, L[i+1][0])
                else: v = None; i += 1
            elif rest[0] not in "\"'[{" and ykv(rest):
                L[i] = (ind + 2, rest); v, i = ymap(L, i, ind + 2)
            else: v = yvalue(rest); i += 1
            out.append(v)
        return out, i
    def yblock(L, i, ind):
        return yseq(L, i, ind) if (L[i][1].startswith("- ") or L[i][1] == "-") else ymap(L, i, ind)
    def yaml_load(text):
        L = []
        for raw in text.split("\n"):
            c = ycut(raw).rstrip()
            if not c.strip(): continue
            lead = c[:len(c) - len(c.lstrip())]
            if "\t" in lead: raise YErr("tab indentation")
            if c.strip() in ("---", "..."): raise YErr("document markers are outside the subset")
            L.append((len(lead), c.strip()))
        if not L: return {}
        v, i = yblock(L, 0, L[0][0])
        if i != len(L): raise YErr("unparsed lines from: " + L[i][1])
        return v
    def ystrings(v):
        if isinstance(v, str): yield v
        elif isinstance(v, dict):
            for k, x in v.items(): yield from ystrings(x)
        elif isinstance(v, list):
            for x in v: yield from ystrings(x)

    # ---------- SQL tokenizer ----------
    TOK = re.compile(r"""(?P<ws>\s+)|(?P<c>--(?=\s|$)[^\n]*|\#[^\n]*|/\*.*?\*/)|(?P<s>'(?:[^'\\]|\\.|'')*'|"(?:[^"\\]|\\.|"")*")|(?P<b>`(?:[^`]|``)*`)|(?P<w>@@?[A-Za-z0-9_.$]+|[A-Za-z_$][A-Za-z0-9_$]*|\d+(?:\.\d+)?)|(?P<p>.)""", re.S)
    def sql_stmts(text, where):
        if re.search(r"/\*(!|M!)", text): fail("ROLE", "%s: executable comment /*! ... */ is refused (it runs as SQL)" % where)
        out, cur = [], []
        for m in TOK.finditer(text):
            k = m.lastgroup
            if k in ("ws", "c"): continue
            t = m.group(k)
            if k == "p" and t == ";":
                if cur: out.append(cur)
                cur = []
            else: cur.append((k, t))
        if cur: out.append(cur)
        return out
    def U(t): return t[1].upper() if t[0] == "w" else t[1]
    def unq(t):
        if t[0] == "s": return t[1][1:-1].replace("''", "'")
        if t[0] == "b": return t[1][1:-1].replace("``", "`")
        return t[1]
    def acct(toks, i):
        u = unq(toks[i]); i += 1; h = "%"
        if i < len(toks) and toks[i] == ("p", "@") and i + 1 < len(toks): h = unq(toks[i+1]); i += 2
        return (u, h.lower()), i
    def accts(toks, i):
        out = []
        while i < len(toks):
            a, i = acct(toks, i); out.append(a)
            if i < len(toks) and toks[i] == ("p", ","): i += 1
            else: break
        return out, i

    # MODULE-JSON
    WANT = {"id": "db-mysql", "requires": [], "conflicts": [], "source": ".", "slots": {}, "unit_kind": "database",
            "placement": {"mysql/**": "root", "scripts/**": "root"},
            "units": [{"id": "mysql", "kind": "database", "language": "mysql", "path": "mysql"}]}
    # Only with --manifest: the assembler never places a module's module.json, so a generated repo has none. The module's own selftest passes
    # --manifest; the shipped Makefile targets (what a generated repo runs) do not.
    if MANIFEST:
        try:
            if json.loads(rd(R + "/module.json")) != WANT: fail("MODULE-JSON", "manifest differs from the db-mysql contract")
        except Exception as e: fail("MODULE-JSON", "unreadable: %s" % e)
    # An assembled monorepo has repo.yaml at its root: its unit entry must be this unit (flow or block entries, keys in any order).
    if os.path.isfile(R + "/repo.yaml"):
        sys.dont_write_bytecode = True; sys.path.insert(0, R + "/scripts")
        try: import repo_units
        except Exception as e: repo_units = None; fail("REPO-YAML", "scripts/repo_units.py is missing or unreadable (%s); a repo.yaml cannot be checked without it" % e)
        if repo_units is not None:
            try:
                if not repo_units.registered(rd(R + "/repo.yaml"), {"id": "mysql", "kind": "database", "language": "mysql", "path": "mysql"}):
                    fail("REPO-YAML", "repo.yaml has no unit database/database/mysql path mysql")
            except repo_units.RepoYamlError as e: fail("REPO-YAML", "repo.yaml refused: %s" % e)

    # IMAGE-PIN / STALE
    il = lock(M + "/image.lock"); ol = lock(O + "/image.lock")
    for nm, d, keys in (("image.lock", il, ("mariadb",)), ("observability/image.lock", ol, ("exporter", "prometheus"))):
        for k in keys:
            if not d.get(k + ".image") or d.get(k + ".tag", "latest") in ("latest", "") or not DIG.match(d.get(k + ".digest", "")):
                fail("IMAGE-PIN", "%s: %s needs image, a non-latest tag and a sha256 digest" % (nm, k))
        try:
            age = (datetime.date.today() - datetime.date.fromisoformat(d["verified_utc"])).days
            if age > 365: fail("STALE", "%s verified_utc is %d days old" % (nm, age))
        except Exception: fail("STALE", "%s has no valid verified_utc" % nm)
    mk = rd(M + "/Makefile")
    if "observability/image.lock" not in mk or "prometheus.digest" not in mk: fail("IMAGE-PIN", "Makefile must take the promtool image from observability/image.lock")

    # ---------- compose: parse, then ALLOWLIST every key (anything not named here is refused) ----------
    compose_t = rd(M + "/compose.yml"); ov_t = rd(M + "/compose.observability.yml")
    docs = {}
    for nm, txt in (("compose.yml", compose_t), ("compose.observability.yml", ov_t)):
        try:
            d = yaml_load(txt)
            if not isinstance(d, dict): raise YErr("not a mapping")
            docs[nm] = d
        except (YErr, IndexError) as e:
            fail("HARDENING", "%s is outside the supported YAML subset: %s" % (nm, e)); docs[nm] = {}
    TOP_KEYS = {"compose.yml": {"name", "services", "volumes", "secrets"}, "compose.observability.yml": {"services", "secrets"}}
    SVC_KEYS = {"image", "user", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "pids_limit", "ports", "environment", "tmpfs", "volumes", "secrets", "healthcheck", "depends_on", "restart", "entrypoint", "command", "profiles"}
    SVC_NEED = ("image", "user", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "pids_limit")
    SERVICES = {"compose.yml": {"mysql", "bootstrap", "backup"}, "compose.observability.yml": {"exporter"}}
    ENV_ALLOW = {"HOME": r"/tmp", "MARIADB_ROOT_PASSWORD_FILE": r"/run/secrets/mysql_root_password", "MARIADB_AUTO_UPGRADE": r"1",
                 "MIGRATIONS_DIR": r"/migrations", "DB_HOST": r"mysql", "BACKUP_DIR": r"/backup/full"}
    ENTRYPOINTS = [["bash", "/bootstrap/init.sh"], ["bash", "/bootstrap/backup.sh"]]
    EXPORTER_FLAG = re.compile(r"^--(web\.listen-address=:\d+|config\.my-cnf=/run/secrets/exporter_cnf|mysqld\.address=mysql:3306|collect\.[a-z_.]+)$")
    BACKUPS_VOL = {"driver": "local", "driver_opts": {"type": "none", "o": "bind", "device": "${BACKUP_HOST_DIR:-${PWD}/backups}"}}
    CONF_MNT = "./conf/10-hardening.cnf:/etc/mysql/conf.d/10-hardening.cnf:ro"
    VOL_ALLOW = {"mysql": ["mysql-data:/var/lib/mysql", "mysql-run:/run/mysqld", CONF_MNT, "./bootstrap:/bootstrap:ro"],
                 "bootstrap": ["mysql-run:/run/mysqld", "./bootstrap:/bootstrap:ro", "./migrations:/migrations:ro"],
                 "backup": ["mysql-data:/var/lib/mysql:ro", "mysql-run:/run/mysqld", "backups:/backup", CONF_MNT, "./bootstrap:/bootstrap:ro"], "exporter": []}
    TMPFS_ALLOW = {"mysql": ["/tmp", "/var/log/mysql:size=128m,uid=999,gid=999,mode=0750", "/var/lib/mysql-files:size=1m,uid=999,gid=999,mode=0750"], "bootstrap": ["/tmp"], "backup": ["/tmp"], "exporter": []}
    TMPFS = re.compile(r"^/[A-Za-z0-9_./-]+(:(size=\d+[mMgG]|uid=\d+|gid=\d+|mode=0?\d+)(,(size=\d+[mMgG]|uid=\d+|gid=\d+|mode=0?\d+))*)?$")
    dvols, dsecs = set(), set()
    for nm, d in docs.items():
        for k in d:
            if k not in TOP_KEYS[nm]: fail("HARDENING", "%s: top-level key %r is not allowed (include, extends and friends are refused)" % (nm, k))
        for k, v in (d.get("volumes") or {}).items():
            dvols.add(k)
            if not (v == {} or (k == "backups" and v == BACKUPS_VOL)): fail("HARDENING", "%s: top-level volume %s must be {} (or the one documented backups bind)" % (nm, k))
        for k, v in (d.get("secrets") or {}).items():
            dsecs.add(k)
            if v != {"file": "${MYSQL_SECRETS_DIR:-./secrets}/" + k}: fail("SECRETS", "%s: secret %s must be exactly {file: ${MYSQL_SECRETS_DIR:-./secrets}/%s}" % (nm, k, k))
    svcs = {}
    PWNAME = re.compile(r"(PWD|PASSWORD|PASSWD|SECRET|TOKEN)", re.I)
    ENVPW = re.compile(r"\b\w*(?:PWD|PASSWORD|PASSWD|SECRET|TOKEN)\w*=\S", re.I)
    want_img = "%s:%s@%s" % (il.get("mariadb.image"), il.get("mariadb.tag"), il.get("mariadb.digest"))
    for nm, d in docs.items():
        sv_all = d.get("services")
        if not isinstance(sv_all, dict) or not sv_all:
            if d: fail("HARDENING", "%s: no services mapping" % nm)
            continue
        if set(sv_all) != SERVICES[nm]: fail("HARDENING", "%s: services must be exactly %s, got %s" % (nm, sorted(SERVICES[nm]), sorted(sv_all)))
        for name, sv in sv_all.items():
            if not isinstance(sv, dict): fail("HARDENING", "%s: service %s is not a mapping" % (nm, name)); continue
            svcs[(nm, name)] = sv
            w = "%s service %s" % (nm, name)
            for k in sv:
                if k not in SVC_KEYS: fail("HARDENING", "%s: key %r is not on the allowlist" % (w, k))
            for k in SVC_NEED:
                if sv.get(k) in (None, 0, "0", [], ""): fail("HARDENING", "%s: %s is required" % (w, k))
            img = sv.get("image")
            if nm == "compose.yml":
                if img != want_img: fail("IMAGE-PIN", "%s: image %r differs from image.lock (image:tag@digest)" % (w, img))
            elif img != "%s:%s@%s" % (ol.get("exporter.image"), ol.get("exporter.tag"), ol.get("exporter.digest")):
                fail("IMAGE-PIN", "%s: image %r must equal observability/image.lock exactly" % (w, img))
            if sv.get("cap_drop") != ["ALL"]: fail("HARDENING", "%s: cap_drop must be exactly [ALL]" % w)
            if sv.get("read_only") is not True: fail("HARDENING", "%s: read_only must be true" % w)
            if sv.get("security_opt") != ["no-new-privileges:true"]: fail("HARDENING", "%s: security_opt must be exactly [no-new-privileges:true] (no seccomp/apparmor override)" % w)
            if not re.fullmatch(r"[1-9]\d*:[1-9]\d*", str(sv.get("user", "0"))): fail("HARDENING", "%s: user must be a non-root uid:gid (gid non-zero too)" % w)
            if sv.get("restart", "no") != "no": fail("HARDENING", "%s: restart must be \"no\" or absent" % w)
            if not set(sv.get("profiles") or []) <= {"backup"}: fail("HARDENING", "%s: unknown profile" % w)
            if sv.get("ports") not in (None, ["127.0.0.1:${MYSQL_PORT:-}:3306"]): fail("PORTS", "%s: ports must be exactly [127.0.0.1:${MYSQL_PORT:-}:3306], got %r" % (w, sv.get("ports")))
            if sorted(sv.get("tmpfs") or []) != sorted(TMPFS_ALLOW.get(name, [])): fail("HARDENING", "%s: tmpfs must be exactly %s, got %s" % (w, TMPFS_ALLOW.get(name, []), sv.get("tmpfs")))
            vols = sv.get("volumes") or []
            if not all(isinstance(v, str) for v in vols) or sorted(vols) != sorted(VOL_ALLOW.get(name, [])):
                fail("HARDENING", "%s: volumes must be exactly %s, got %s (mount TARGETS are an allowlist per service; long syntax is refused)" % (w, VOL_ALLOW.get(name, []), vols))
            for s_ in sv.get("secrets") or []:
                if s_ not in dsecs and nm == "compose.yml": fail("SECRETS", "%s: secret %r is not declared" % (w, s_))
            env = sv.get("environment") or {}
            if not isinstance(env, dict): fail("SECRETS", "%s: environment must be a mapping" % w); env = {}
            for k, v in env.items():
                if k not in ENV_ALLOW: fail("SECRETS", "%s: environment variable %s is not on the allowlist %s" % (w, k, sorted(ENV_ALLOW)))
                elif not re.fullmatch(ENV_ALLOW[k], str(v)): fail("SECRETS", "%s: environment %s=%r is outside its allowed value" % (w, k, v))
            dep = sv.get("depends_on") or {}
            if not isinstance(dep, dict) or any(k not in SERVICES[nm] | SERVICES["compose.yml"] or v != {"condition": "service_healthy"} for k, v in dep.items()): fail("HARDENING", "%s: depends_on must be {svc: {condition: service_healthy}}" % w)
            hcd = sv.get("healthcheck")
            if hcd is not None and (not isinstance(hcd, dict) or set(hcd) - {"test", "interval", "timeout", "retries", "start_period"} or hcd.get("test") != ["CMD", "sh", "/bootstrap/healthcheck.sh"]): fail("HARDENING", "%s: healthcheck must be the verified-TLS bootstrap/healthcheck.sh" % w)
            if sv.get("entrypoint") is not None and sv["entrypoint"] not in ENTRYPOINTS: fail("HARDENING", "%s: entrypoint %r is not one of the module's scripts" % (w, sv["entrypoint"]))
            if sv.get("command") is not None and (name != "exporter" or not isinstance(sv["command"], list) or not all(isinstance(c, str) and EXPORTER_FLAG.match(c) for c in sv["command"])): fail("HARDENING", "%s: command flags outside the exporter allowlist (no --tls.insecure-skip-verify)" % w)
            for s in ystrings({k: v for k, v in sv.items() if k != "environment"}):
                if ENVPW.search(s) or "MYSQL_PWD" in s: fail("SECRETS", "%s: a password in env or argv: %s" % (w, s[:60]))
                for tok in s.split():
                    if re.match(r"^-p\S", tok) or re.match(r"^--pass(wor)?d?(=|$)", tok): fail("SECRETS", "%s: password option on argv: %s" % (w, tok[:30]))
    srv = svcs.get(("compose.yml", "mysql"), {})
    hs = rd(M + "/bootstrap/healthcheck.sh"); hs_code = live_sh(re.sub(r"(?m)^\s*#.*$|\s#.*$", "", hs))
    if "SELECT 1" not in hs_code or "--ssl-verify-server-cert" not in hs_code or "--protocol=tcp" not in hs_code: fail("HARDENING", "healthcheck.sh must run SELECT 1 over TCP with --ssl-verify-server-cert (comments do not count)")
    tm = " ".join(srv.get("tmpfs") or [])
    if not re.search(r"/var/log/mysql:\S*size=\d+[mMgG]", tm): fail("CONF", "the slow log directory /var/log/mysql must be a size-capped tmpfs on the server")
    if "/var/lib/mysql-files:" not in tm: fail("CONF", "secure_file_priv's directory /var/lib/mysql-files must be a tmpfs on the server")
    if (srv.get("environment") or {}).get("MARIADB_AUTO_UPGRADE") != "1" and "MARIADB_AUTO_UPGRADE" not in compose_t: fail("HARDENING", "mysql needs MARIADB_AUTO_UPGRADE (the image otherwise skips the system-table upgrade)")

    # ---------- CONF: the option ALLOWLIST (conf/settings.table is the one source; the live script reads the same file) ----------
    sys.dont_write_bytecode = True; sys.path.insert(0, R + "/scripts")
    import mysql_cnf   # the ONE option-file parser (the migration lint reads lock_wait_timeout through the same code)
    def parse_cnf(text, name, groups, keys, rule):
        out = {}
        items, problems = mysql_cnf.entries(text)
        for pr in problems: fail("CONF", "%s: %s" % (name, pr))
        seen_sec = []
        for sec, raw, k, v, no in items:
            if sec not in seen_sec:
                seen_sec.append(sec)
                if sec not in groups: fail("CONF", "%s: option group [%s] is not allowed (allowed: %s)" % (name, sec, sorted(groups)))
            if sec not in groups: continue
            if k not in keys: fail(rule, "%s: option %r is not on the allowlist (loose-/skip-/enable-/abbreviated spellings are refused by not being listed)" % (name, k)); continue
            if k in out: fail(rule, "%s: option %s is set twice (the server takes the LAST one)" % (name, k)); continue
            out[k] = v
        return out
    TABLE = {}
    for ln in rd(M + "/conf/settings.table").splitlines():
        if not ln.strip() or ln.lstrip().startswith("#"): continue
        c = [x.strip() for x in ln.split("|")]
        if len(c) != 5 or c[0] in TABLE or c[1] not in ("0", "1"): fail("CONF", "settings.table: bad or duplicate row: %s" % ln[:60]); continue
        try: re.compile(c[2])
        except re.error: fail("CONF", "settings.table: bad regex for %s" % c[0]); continue
        TABLE[c[0]] = c
    PIN = {"require_secure_transport": ("ON", "OFF"), "local_infile": ("0", "1"), "skip_name_resolve": ("ON", "OFF"), "ssl_ca": ("/run/secrets/mysql_ca", ""),
           "ssl_cert": ("/run/secrets/mysql_server_cert", ""), "ssl_key": ("/run/secrets/mysql_server_key", ""), "tls_version": ("TLSv1.2,TLSv1.3", "TLSv1.1,TLSv1.2"),
           "secure_file_priv": ("/var/lib/mysql-files", ""), "innodb_strict_mode": ("ON", "OFF"), "sync_binlog": ("1", "0"), "log_queries_not_using_indexes": ("ON", "OFF"), "slow_query_log": ("ON", "OFF")}
    TLSKEYS = {"require_secure_transport", "ssl_ca", "ssl_cert", "ssl_key", "tls_version"}
    for k, (good, badv) in PIN.items():
        c = TABLE.get(k)
        if not c or c[1] != "1" or not re.fullmatch(c[2], good, re.I) or (badv and re.fullmatch(c[2], badv, re.I)): fail("TLS" if k in TLSKEYS else "CONF", "settings.table: row %s must be required and accept %r but not %r" % (k, good, badv))
    cnf_files = ls(M + "/conf", ".cnf")
    if cnf_files != ["10-hardening.cnf"]: fail("CONF", "conf/ must hold exactly 10-hardening.cnf, got %s" % cnf_files)
    eff = parse_cnf(rd(M + "/conf/10-hardening.cnf"), "10-hardening.cnf", {"mysqld"}, set(TABLE), "CONF")
    for k, c in TABLE.items():
        v = eff.get(k)
        if v is None:
            if c[1] == "1": fail("TLS" if k in TLSKEYS else "CONF", "%s must be set in [mysqld]" % k)
        elif not re.fullmatch(c[2], v, re.I): fail("TLS" if k in TLSKEYS else "CONF", "%s = %r is outside its allowed value /%s/" % (k, v, c[2]))
    sm = eff.get("sql_mode", "")
    SQL_MODE = {"STRICT_ALL_TABLES", "ONLY_FULL_GROUP_BY", "NO_ZERO_IN_DATE", "NO_ZERO_DATE", "ERROR_FOR_DIVISION_BY_ZERO", "NO_ENGINE_SUBSTITUTION"}
    if set(x.strip().upper() for x in sm.split(",")) != SQL_MODE: fail("CONF", "sql_mode must be exactly %s (nothing added, nothing dropped), got %s" % (",".join(sorted(SQL_MODE)), sm))
    try:
        if not 0.1 <= float(eff.get("long_query_time", "x")) <= 10: fail("CONF", "long_query_time must be within 0.1..10 seconds (below it the slow log floods its 128 MB tmpfs)")
    except ValueError: fail("CONF", "long_query_time is not a number")
    import hashlib
    TABLE_SHA = "0000fc4a63300ec1c83dc8ffe513e3a815605330faad6d0ee4562563a4d28d2b"
    norm_rows = ["|".join(x.strip() for x in ln.split("|")) for ln in rd(M + "/conf/settings.table").splitlines() if ln.strip() and not ln.lstrip().startswith("#")]
    for r_ in norm_rows:
        if re.search(r"(?<!\\)\.[*+?]", r_.split("|")[2]): fail("CONF", "settings.table: pattern of %s contains an unanchored wildcard (.* .+ .?): each pattern must be as tight as the value allows" % r_.split("|")[0])
    if hashlib.sha256("\n".join(norm_rows).encode()).hexdigest() != TABLE_SHA: fail("CONF", "settings.table differs from its pinned sha256 (TABLE_SHA in this check): a change to the table needs the pin changed in the same diff")
    if "NO_BACKSLASH_ESCAPES" in sm: fail("CONF", "sql_mode must not have NO_BACKSLASH_ESCAPES (the secret escaping assumes backslash escapes)")

    # ---------- TLS: run the ONE client-option-file writer hermetically and check what it wrote ----------
    import subprocess, tempfile, stat
    CLIENT_KEYS = {"user", "password", "socket", "host", "port", "ssl_ca", "ssl_verify_server_cert"}
    lib_sh = M + "/bootstrap/lib.sh"; DUMMY = "a&b'c\\d$e f\"g"
    if ONLY in ("", "TLS"):   # --only skips the subprocess proofs of other rules
        with tempfile.TemporaryDirectory() as td:
            pw = td + "/pw"; open(pw, "w").write(DUMMY)
            for mode, want_keys in (("socket", {"socket"}), ("tcp", {"host", "port", "ssl_ca", "ssl_verify_server_cert"}), ("exporter", {"ssl_ca", "ssl_verify_server_cert"})):
                out = "%s/%s.cnf" % (td, mode)
                r = subprocess.run(["bash", "-c", '. "$1" && mk_cnf "$2" someuser "$3" "$4"', "x", lib_sh, out, pw, mode], capture_output=True, text=True)
                if r.returncode != 0 or not os.path.exists(out): fail("TLS", "lib.sh mk_cnf %s failed: %s" % (mode, r.stderr.strip()[:80])); continue
                if stat.S_IMODE(os.stat(out).st_mode) != 0o600: fail("TLS", "mk_cnf %s wrote mode %o, not 0600" % (mode, stat.S_IMODE(os.stat(out).st_mode)))
                got = parse_cnf(open(out).read(), "mk_cnf(%s)" % mode, {"client"}, CLIENT_KEYS, "TLS")
                if set(got) != want_keys | {"user", "password"}: fail("TLS", "mk_cnf %s wrote keys %s, expected %s" % (mode, sorted(got), sorted(want_keys | {"user", "password"})))
                if mode != "socket" and (got.get("ssl_ca") != "/run/secrets/mysql_ca" or "ssl_verify_server_cert" not in got): fail("TLS", "mk_cnf %s must set ssl-ca and ssl-verify-server-cert" % mode)
                pwv = re.search(r'(?m)^password="(.*)"$', open(out).read())
                if not pwv or re.sub(r'\\(["\\])', r"\1", pwv.group(1)) != DUMMY: fail("TLS", "mk_cnf %s does not round-trip a password with & ' \\ $ space and \"" % mode)
            r = subprocess.run(["bash", "-c", '. "$1" && mk_cnf "$2" u "$3" insecure', "x", lib_sh, td + "/bad.cnf", pw], capture_output=True, text=True)
            if r.returncode == 0 or os.path.exists(td + "/bad.cnf"): fail("TLS", "mk_cnf must refuse an unknown mode")
    # every client invocation in the module's shell goes through an option file written by mk_cnf; nobody writes a [client] file by hand
    CLIENT_CALL = re.compile(r"(^|[|;{(]\s*|\bexec\s+)(\"?\$tool\"?|mariadb|mariadb-dump|mariadb-backup|mariadb-admin)\s")
    shell_code = {}
    for dp, dn, fn in os.walk(M):
        for f in fn:
            if f.endswith(".sh"):
                p = os.path.join(dp, f); shell_code[p] = re.sub(r"(?m)^\s*#.*$|(?<=\s)#\s.*$", "", rd(p))
    for p, t in shell_code.items():
        rel = p[len(R)+1:]
        if not p.endswith("/lib.sh") and "[client]" in t: fail("TLS", "%s writes a [client] option file by hand: use mk_cnf" % rel)
        if p.endswith("/healthcheck.sh") or p.endswith("/lib.sh"): continue
        for ln in t.splitlines():
            if CLIENT_CALL.search(ln.strip()) and "--defaults-extra-file=" not in ln: fail("TLS", "%s: client call without a mk_cnf option file: %s" % (rel, ln.strip()[:60]))
    mig_sh = rd(M + "/bootstrap/migrate.sh"); mig_code = live_sh(shell_code.get(M + "/bootstrap/migrate.sh", ""))
    for need in (r'mk_cnf "\$CNF_M" app_migrator \S+ tcp', r'mk_cnf "\$CNF_L" app_ledger \S+ tcp'):
        if not re.search(need, mig_code): fail("TLS", "migrate.sh must build its option files with mk_cnf ... tcp (verified server certificate)")
    if not re.search(r'mk_cnf exporter_cnf monitor \S+ exporter', live_sh(shell_code.get(M + "/bootstrap/tls-init.sh", ""))): fail("TLS", "tls-init.sh must write exporter_cnf with mk_cnf ... exporter")
    if "--config.my-cnf" not in " ".join(ystrings(svcs.get(("compose.observability.yml", "exporter"), {}))): fail("TLS", "the exporter must read its login and CA from --config.my-cnf")

    # ---------- SECRETS (files) ----------
    LIT = re.compile(r"(?i)\b([A-Za-z0-9_]*(?:PWD|PASSWORD|PASSWD|SECRET|TOKEN)[A-Za-z0-9_]*)\s*[=:]\s*[\"']?([^\s\"']*)")
    scan = []
    for dp, dn, fn in os.walk(M):
        for f in fn: scan.append(os.path.join(dp, f))
    if os.path.exists(R + "/scripts/mysql-live.sh"): scan.append(R + "/scripts/mysql-live.sh")
    for p in scan:
        if p.endswith(".example") or "/secrets/" in p and not p.endswith(".example") and os.path.basename(p) in ("README.md", ".gitignore"): continue
        try: t = open(p, encoding="utf-8").read()
        except Exception: continue
        rel = p[len(R)+1:]
        if re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", t) or re.search(r"mysql(\+\w+)?://[^/\s:@$<]+:[^@\s$<{]{3,}@", t): fail("SECRETS", "secret material in %s" % rel)
        if re.search(r"IDENTIFIED\s+BY\s+'(?!\*0{40}')[^']*'", t, re.I) and p.endswith(".sql") and not p.endswith("10-roles.sql"): fail("SECRETS", "literal IDENTIFIED BY password in %s" % rel)
        if "MYSQL_PWD" in t: fail("SECRETS", "%s puts a password in the environment (MYSQL_PWD): use an option file" % rel)
        for ln in t.splitlines():
            if ln.lstrip().startswith(("#", "--", "//")): continue
            # a password on a client's argv, or in a docker exec/run environment, shows in `ps` / `docker inspect`: an option file only
            if re.search(r"\b(?:mariadb|mysql)[a-z-]*\b[^|;&\n]*\s(?:-p\S|--password\b)", ln) or re.search(r"\bdocker\s+(?:exec|run)\b[^|;&\n]*\s-e\s+(?!\w*_FILE=)\w*(?:PWD|PASS\w*|SECRET|TOKEN)\w*=", ln):
                fail("SECRETS", "%s: a password on argv or in a docker -e environment: %s" % (rel, ln.strip()[:60]))
            for m in LIT.finditer(ln):
                n, v = m.group(1), m.group(2)
                if n.upper().endswith(("_FILE", "_DIR")) or n.lower() == "secrets" or v == "" or v[0] in "$%<@{(/*[": continue
                if re.fullmatch(r"change-me-[a-z-]+", v): continue
                fail("SECRETS", "literal %s value in %s: %s" % (n, rel, ln.strip()[:60]))
            if re.search(r"\bchmod\s+(-\w+\s+)?(0?[0-7]{2}[4-7]\b|[ugo]*a[ugo]*\+\w*r|o\+\w*r|\+r\b)", ln) and "mysql_ca" not in ln:
                fail("SECRETS", "world-readable chmod in %s: %s" % (rel, ln.strip()[:60]))
    ti = rd(M + "/bootstrap/tls-init.sh")
    if "umask 077" not in ti or "chmod 0400" not in ti or "chmod 0700" not in ti: fail("SECRETS", "tls-init.sh must write the directory 0700 and the files 0400 (umask 077)")
    for f in ls(M + "/secrets"):
        if f.startswith("mysql_") and f.endswith("_password.example") and not re.fullmatch(r"change-me-[a-z-]+\n?", rd(M + "/secrets/" + f)): fail("SECRETS", "%s must be a change-me-<role> placeholder" % f)

    # ---------- ROLE: tokenise bootstrap/*.sql and migrations/*.sql ----------
    ALLOW = {("app_migrator", "%"): {"app.*": {"CREATE", "ALTER", "DROP", "INDEX", "REFERENCES", "SELECT", "INSERT", "UPDATE"}},
             ("app_ledger", "%"): {"app_meta.schema_migrations": {"SELECT", "INSERT", "UPDATE"}},
             ("app_rw", "%"): {"app.*": {"SELECT", "INSERT", "UPDATE", "DELETE"}},
             ("app_ro", "%"): {"app.*": {"SELECT"}},
             ("monitor", "%"): {"*.*": {"PROCESS", "REPLICATION CLIENT", "SLAVE MONITOR"}, "performance_schema.*": {"SELECT"}},
             ("backup", "localhost"): {"*.*": {"RELOAD", "PROCESS", "LOCK TABLES", "BINLOG MONITOR"}}}
    # app_ledger has NO limit: migrate.sh holds the migration lock with GET_LOCK(...,WAIT); SLEEP(3600) as that account, a limit would cut the SLEEP and release the lock mid-run
    NOCAP = {("app_ledger", "%")}
    # per-account statement time limit, seconds (MariaDB ALTER USER ... WITH MAX_STATEMENT_TIME): the migrator keeps the LONGEST one
    STMT_TIME = {("app_migrator", "%"): 3600, ("app_rw", "%"): 30, ("app_ro", "%"): 60, ("monitor", "%"): 10}
    ZERO = "'*" + "0" * 40 + "'"
    roles_t = rd(M + "/bootstrap/10-roles.sql")
    got = {}; created = {}; altered = {}; revoked = set(); dropped_root = False
    for st in sql_stmts(roles_t, "10-roles.sql"):
        T = [U(t) for t in st]; w = " ".join(T[:2])
        if T[:2] == ["SET", "@Q"]:
            ok = len(st) == 12 and T[2] == "=" and T[3] == "CONCAT" and T[4] == "(" and st[5][0] == "s" and T[6] == "," and T[7] == "QUOTE" and T[8] == "(" and T[10:] == [")", ")"] and re.fullmatch(r"'ALTER USER ''(\w+)''@''(%|localhost)'' IDENTIFIED BY '", st[5][1]) and T[9].startswith("@PW_")
            if not ok: fail("ROLE", "10-roles.sql: a SET @q statement outside the one allowed ALTER USER ... QUOTE(@pw_x) shape")
        elif T in (["PREPARE", "S", "FROM", "@Q"], ["EXECUTE", "S"], ["DEALLOCATE", "PREPARE", "S"], ["FLUSH", "PRIVILEGES"]): pass
        elif T[:3] == ["CREATE", "DATABASE", "IF"] and unq(st[5]) == "app": pass
        elif T[:4] == ["DROP", "USER", "IF", "EXISTS"]:
            a, _ = accts(st, 4)
            if a == [("root", "%")]: dropped_root = True
            else: fail("ROLE", "10-roles.sql: DROP USER of %s is not allowed" % a)
        elif T[:2] == ["CREATE", "USER"]:
            i = 5 if T[2:5] == ["IF", "NOT", "EXISTS"] else 2
            a, i = accts(st, i); rest = T[i:]
            for x in a:
                if x not in ALLOW: fail("ROLE", "10-roles.sql creates unknown account %s@%s" % x)
                created[x] = rest
            if "IDENTIFIED" in rest:
                j = rest.index("IDENTIFIED")
                if rest[j+1:j+3] != ["BY", "PASSWORD"] or st[i+j+3][1] != ZERO: fail("ROLE", "10-roles.sql: an account is created with a literal password (only the unusable placeholder hash is allowed)")
            for x in a:
                if x[1] != "localhost" and not ("REQUIRE" in rest and rest[rest.index("REQUIRE")+1] in ("SSL", "X509", "ISSUER", "SUBJECT")): fail("TLS", "account %s@%s is created without REQUIRE SSL" % x)
        elif T[:2] == ["ALTER", "USER"]:
            a, i = accts(st, 2); rest = T[i:]
            for x in a:
                if x in NOCAP:
                    if rest != ["REQUIRE", "SSL"]: fail("ROLE", "10-roles.sql: %s must have NO statement limit (it holds the migration lock with GET_LOCK + SLEEP(3600); a limit releases the lock mid-run and lets two migrators run)" % x[0])
                elif rest[:3] != ["REQUIRE", "SSL", "WITH"] or rest[3:] not in (["MAX_STATEMENT_TIME", str(STMT_TIME.get(x, "?"))], ["MAX_USER_CONNECTIONS", "3", "MAX_STATEMENT_TIME", str(STMT_TIME.get(x, "?"))]) or (len(rest) == 7) != (x[0] == "monitor"):
                    fail("ROLE", "10-roles.sql: ALTER USER of %s may only be REQUIRE SSL WITH [MAX_USER_CONNECTIONS 3 (monitor only)] MAX_STATEMENT_TIME <the pinned seconds of STMT_TIME>" % x[0])
            for x in a: altered[x] = rest
        elif T[:5] == ["REVOKE", "ALL", "PRIVILEGES", ",", "GRANT"] and T[5] == "OPTION" and T[6] == "FROM":
            a, _ = accts(st, 7); revoked.update(a)
        elif T[0] == "GRANT":
            if "ON" not in T: fail("ROLE", "10-roles.sql: a GRANT without ON (role grant) is refused"); continue
            o = T.index("ON"); privs, cur = [], []
            for t in T[1:o]:
                if t == ",": privs.append(" ".join(cur)); cur = []
                else: cur.append(t)
            privs.append(" ".join(cur))
            if "TO" not in T: fail("ROLE", "10-roles.sql: GRANT without TO"); continue
            tix = T.index("TO"); scope = "".join(unq(t) for t in st[o+1:tix]).lower()
            a, i = accts(st, tix + 1)
            if T[i:]: fail("ROLE", "10-roles.sql: GRANT carries trailing clauses %s (GRANT OPTION and friends are refused)" % T[i:])
            for x in a: got.setdefault(x, {}).setdefault(scope, set()).update(privs)
        else: fail("ROLE", "10-roles.sql: statement %s is outside the allowlist" % " ".join(T[:4]))
    for x, want in ALLOW.items():
        if x not in created: fail("ROLE", "account %s@%s is not created" % x)
        if x not in revoked: fail("ROLE", "account %s@%s is not reset with REVOKE ALL PRIVILEGES, GRANT OPTION before its grants" % x)
        if x in STMT_TIME and x in altered and altered[x][-2:] != ["MAX_STATEMENT_TIME", str(STMT_TIME[x])]: fail("ROLE", "account %s@%s has no MAX_STATEMENT_TIME %d" % (x + (STMT_TIME[x],)))
        if x[1] != "localhost" and x not in altered: fail("TLS", "account %s@%s has no ALTER USER ... REQUIRE SSL (an existing account would keep an old requirement)" % x)
        if got.get(x) != want: fail("ROLE", "account %s@%s grants %s; the allowlist is %s" % (x + ({k: sorted(v) for k, v in got.get(x, {}).items()}, {k: sorted(v) for k, v in want.items()})))
    for x in got:
        if x not in ALLOW: fail("ROLE", "grant to unknown account %s@%s" % x)
    if not dropped_root: fail("ROLE", "10-roles.sql must DROP USER IF EXISTS 'root'@'%' (the image creates a network root)")
    FORBID_FIRST = {"GRANT", "REVOKE", "SET", "USE", "FLUSH", "KILL", "SHUTDOWN", "INSTALL", "UNINSTALL", "LOAD", "CALL", "DO", "RENAME", "PREPARE", "EXECUTE", "CHANGE", "START", "STOP", "RESET", "PURGE", "BINLOG", "XA", "LOCK", "UNLOCK", "HANDLER"}
    for dp, dn, fn in os.walk(M):
        for f in fn:
            p = os.path.join(dp, f); rel = p[len(R)+1:]
            if f == "10-roles.sql" or "/gates/" in p or "/queries/" in p: continue
            if f.endswith(".sql"):
                for st in sql_stmts(rd(p), rel):
                    T = [U(t) for t in st]
                    if T[0] in FORBID_FIRST or T[:2] in (["CREATE", "USER"], ["ALTER", "USER"], ["DROP", "USER"], ["CREATE", "ROLE"], ["DROP", "ROLE"]) or any(unq(t).lower() in ("mysql", "information_schema", "performance_schema") and t[0] != "s" for t in st[:-1]) or T[:2] == ["DELETE", "FROM"] and "MYSQL" in T[:4]:
                        fail("ROLE", "%s: %s changes accounts, sessions or system schemas (only 10-roles.sql may)" % (rel, " ".join(T[:3])))
    # no SQL account/privilege statement may appear anywhere in a shell file (comments stripped, any case, any position, here-docs included)
    PRIV = re.compile(r"\b(GRANT|REVOKE|CREATE\s+USER|ALTER\s+USER|DROP\s+USER|RENAME\s+USER|SET\s+PASSWORD|IDENTIFIED\s+BY|CREATE\s+ROLE)\b", re.I)
    for p, t in shell_code.items():
        for ln in t.splitlines():
            if PRIV.search(ln): fail("ROLE", "%s: SQL privilege statement in a shell file (only bootstrap/10-roles.sql may): %s" % (p[len(R)+1:], ln.strip()[:60]))

    # ---------- TREE: the unit's directory listing is an allowlist (compose reads override/.env files, mariadbd reads option files) ----------
    MODULE_SCRIPTS = ["scripts/mysql-check.sh", "scripts/mysql-live.sh", "scripts/tests/mysql-selftest.sh", "scripts/tests/mysql-live-mutants.sh",
                      "scripts/mysql_migration_lint.py", "scripts/mysql_cnf.py", "scripts/repo_units.py"]   # repo_units.py is the shared repo.yaml parser (identical in every module; a python file, so it is not scanned as shell)
    if MANIFEST and ONLY in ("", "PLACEMENT-PREFIX"):   # in an assembled repo scripts/tests holds other modules' trees: this is checked in the module tree only
        for d_ in ls(R + "/scripts/tests"):
            if os.path.isdir(R + "/scripts/tests/" + d_) and not d_.startswith("mysql-"):
                fail("PLACEMENT-PREFIX", "scripts/tests/%s is placed by this module but does not start with mysql-: another database module may place the same path (the assembler refuses two modules placing one file)" % d_)
    if MANIFEST and ONLY in ("", "TREE"):
        for dp, dn, fn in os.walk(R + "/scripts"):
            for f in fn:
                rel = os.path.relpath(os.path.join(dp, f), R)
                if re.fullmatch(r"scripts/tests/mysql-ddl-lint-fixtures/(bad|good)/[a-z0-9_]+\.sql", rel): continue   # the lint's fixtures: inert .sql text, never executed
                if rel not in MODULE_SCRIPTS: fail("TREE", "%s is placed by module.json (scripts/**) but is not on the module's script list in this check: add it there so it is scanned" % rel)
    if ONLY in ("", "TREE"):
        # backups/ is runtime output (git-ignored, EMPTY in a checkout): mariadb-backup --prepare reads backup-my.cnf from its target dir, so nothing under backups/ is trusted or listed here
        TREE = [r"\.gitignore", r"CLIENT\.md", r"Makefile", r"README\.md", r"compose\.yml", r"compose\.observability\.yml", r"image\.lock",
                r"bootstrap/(10-roles\.sql|ledger\.sql|backup\.sh|dc\.sh|healthcheck\.sh|init\.sh|lib\.sh|migrate\.sh|sql\.sh|tls-init\.sh)",
                r"conf/(10-hardening\.cnf|settings\.table)", r"gates/plan_check\.py", r"gates/expect/[a-z0-9_]+\.json", r"gates/negative/[a-z0-9_]+\.(sql|json)",
                r"migrations/README\.md", r"migrations/\d{4}_[a-z0-9_]+\.sql", r"observability/(RUNBOOK\.md|image\.lock|required-metrics\.txt|external-metrics\.txt)",
                r"observability/alerts/(mysql\.rules\.yml|mysql\.rules\.test\.yml)", r"queries/[a-z0-9_]+\.sql", r"secrets/(\.gitignore|README\.md)",
                r"secrets/mysql_(root|app_rw|app_ro|migrator|ledger|monitor|backup)_password\.example", r"backups/(\.gitignore|README\.md)"]
        RUNTIME = re.compile(r"secrets/(mysql_(root|app_rw|app_ro|migrator|ledger|monitor|backup)_password|mysql_ca|mysql_server_cert|mysql_server_key|exporter_cnf)$")
        SUSPECT = re.compile(r"(compose|^\.env|\.cnf$|\.ya?ml$|override)", re.I)
        for dp, dn, fn in os.walk(M):
            rel_d = os.path.relpath(dp, M)
            for n in dn:
                if os.path.islink(os.path.join(dp, n)): fail("TREE", "%s is a symlink" % os.path.join(rel_d, n))
            for n in fn:
                rel = os.path.normpath(os.path.join(rel_d, n)); fp = os.path.join(dp, n)
                if os.path.islink(fp): fail("TREE", "%s is a symlink" % rel); continue
                if any(re.fullmatch(t, rel) for t in TREE): continue
                if RUNTIME.match(rel):
                    if stat.S_IMODE(os.stat(fp).st_mode) & 0o077: fail("TREE", "runtime secret %s must be mode 0400/0600" % rel)
                    continue
                fail("TREE", "%s is not an expected file of this unit%s" % (rel, " (compose merges override/.env files and mariadbd reads option files: nothing unlisted may sit here)" if SUSPECT.search(n) else ""))

    # ---------- COMPOSE wrapper: lib.sh dc is the only `docker compose`; its behaviour is proven here with a fake docker ----------
    def compose_hits(text, skip_dc):
        hits = []; heredoc = None; in_dc = False
        for ln in text.replace("\\\n", " ").splitlines():
            if heredoc is not None:
                if ln.strip() == heredoc: heredoc = None
                continue
            if skip_dc:
                if re.match(r"^dc\(\)\s*\{", ln): in_dc = True
                if in_dc:
                    if ln.startswith("}"): in_dc = False
                    continue
            toks = []
            for t in re.findall(r"""'[^']*'|"(?:[^"\\]|\\.)*"|[^\s'"]+""", ln):
                if t.startswith("#"): break
                toks.append(t)
            masked = re.sub(r"'[^']*'|\"[^\"]*\"", lambda m_: "x" * len(m_.group()), ln)
            for i, t in enumerate(toks):
                bare = t.strip("'\"")
                if t[0] not in "'\"" and "docker-compose" in t: hits.append(ln.strip()[:70])
                elif bare == "compose" and i > 0: hits.append(ln.strip()[:70])
            hm = re.search(r"(?<!<)<<(?!<)-?\s*", masked)
            if hm:
                dm = re.match(r"""['"]?(\w+)['"]?""", ln[hm.end():])
                if dm: heredoc = dm.group(1)
        return hits
    if ONLY in ("", "COMPOSE"):
        files_ = [M + "/Makefile"]
        for dp, dn, fn in os.walk(M):
            files_ += [os.path.join(dp, f) for f in fn if f.endswith(".sh")]
        # scripts/ is shared with other units in an assembled repo: scan the files THIS module ships (the fixed list below); in the module tree
        # (--manifest) scan every scripts/**.sh, and the TREE rule refuses any file that is not on the list, so a new script cannot ship unscanned
        for f_ in MODULE_SCRIPTS:
            if f_.endswith(".sh"): files_.append(R + "/" + f_)
        if MANIFEST:
            for dp, dn, fn in os.walk(R + "/scripts"):
                files_ += [os.path.join(dp, f) for f in fn if f.endswith(".sh")]
        files_ = [f for f in files_ if os.path.isfile(f)]
        for p_ in sorted(set(files_)):
            for h_ in compose_hits(rd(p_), p_.endswith("/bootstrap/lib.sh")): fail("COMPOSE", "%s: `compose` as an argument of a command outside lib.sh dc(): %s" % (p_[len(R)+1:], h_))
    if ONLY in ("", "COMPOSE"):
        with tempfile.TemporaryDirectory() as td:
            os.mkdir(td + "/bin"); fake = td + "/bin/docker"
            open(fake, "w").write("#!/bin/sh\nprintf 'ARG %s\\n' \"$@\"\nenv | grep '^COMPOSE_' | sed 's/^/ENV /' || true\n"); os.chmod(fake, 0o755)
            env = {"PATH": td + "/bin:/usr/bin:/bin", "HOME": td, "COMPOSE_FILE": "evil.yml", "COMPOSE_PROFILES": "evil", "COMPOSE_PROJECT_NAME": "evil", "COMPOSE_ENV_FILES": "/x"}
            for obs in (False, True):
                r = subprocess.run(["bash", "-c", '. "$1" && dc proj %s--profile backup config' % ("--obs " if obs else ""), "x", lib_sh], capture_output=True, text=True, env=env)
                args = [l[4:] for l in r.stdout.splitlines() if l.startswith("ARG ")]
                d = os.path.realpath(M)
                want = ["compose", "--env-file", "/dev/null", "--project-directory", d, "-p", "proj", "-f", d + "/compose.yml"] + (["-f", d + "/compose.observability.yml"] if obs else []) + ["--profile", "backup", "config"]
                if [os.path.realpath(a) if a.startswith("/") and a != "/dev/null" else a for a in args] != want or "ENV " in r.stdout:
                    fail("COMPOSE", "lib.sh dc must run docker compose with explicit -f files, --env-file /dev/null, --project-directory and no COMPOSE_* env (got %s %s)" % (args, [l for l in r.stdout.splitlines() if l.startswith("ENV ")]))

    # ---------- MIGRATION / SCHEMA ----------
    migd = M + "/migrations"; migs = ls(migd, ".sql")
    if not migs: fail("MIGRATION", "no migrations")
    alltext = []; tables = {}; idx = {}
    for i, f in enumerate(migs):
        if not re.match(r"^\d{4}_[a-z0-9_]+\.sql$", f) or int(f[:4]) != i + 1: fail("MIGRATION", "%s: expected NNNN_snake.sql numbered 0001.. without gap or duplicate" % f)
        raw = rd(migd + "/" + f)
        if re.search(r"(?im)^\s*--\s*(down|rollback)\b", raw): fail("MIGRATION", "%s: forward-only, no down section" % f)
        sts = sql_stmts(raw, f)
        if len(sts) != 1: fail("MIGRATION", "%s: must hold exactly ONE statement (found %d): DDL commits implicitly, one statement per file" % (f, len(sts))); continue
        T = [U(t) for t in sts[0]]; j = " ".join(T)
        if re.match(r"^CREATE (UNIQUE )?(TABLE|INDEX) ", j) and "IF NOT EXISTS" not in j: fail("MIGRATION", "%s: CREATE must say IF NOT EXISTS (idempotent re-run)" % f)
        elif T[0] == "DROP" and "IF EXISTS" not in j: fail("MIGRATION", "%s: DROP must say IF EXISTS" % f)
        elif T[:2] == ["ALTER", "TABLE"] and "IF EXISTS" not in j and "IF NOT EXISTS" not in j: fail("MIGRATION", "%s: ALTER TABLE must use IF [NOT] EXISTS" % f)
        if not re.match(r"^(CREATE (UNIQUE )?(TABLE|INDEX)|ALTER TABLE|DROP (TABLE|INDEX)|INSERT|UPDATE|DELETE)\b", j): fail("MIGRATION", "%s: statement shape %s is not on the migration allowlist (tables, indexes, data; no routines, triggers, events, views, definers)" % (f, " ".join(T[:3])))
        if re.search(r"\b(DEFINER|PROCEDURE|FUNCTION|TRIGGER|EVENT|VIEW|DELIMITER|SECURITY)\b", j): fail("MIGRATION", "%s: DEFINER/PROCEDURE/FUNCTION/TRIGGER/EVENT/VIEW/DELIMITER are refused in migrations (they would run with the definer's rights)" % f)
        if re.search(r"\b(SCHEMA_MIGRATIONS|APP_META)\b", " ".join(t[1].upper().strip("`'\"") for t in sts[0])): fail("MIGRATION", "%s: a migration must not mention the ledger (app_meta.schema_migrations): only the runner's ledger account writes it" % f)
        for e_ in re.findall(r"\bENGINE\s*=?\s*(\w+)", j):
            if e_.upper() != "INNODB": fail("SCHEMA", "%s: ENGINE=%s (only InnoDB)" % (f, e_))
        for c_ in re.findall(r"\b(?:CHARSET|CHARACTER SET)\s*=?\s*(\w+)", j):
            if c_.upper() != "UTF8MB4": fail("SCHEMA", "%s: character set %s (only utf8mb4)" % (f, c_))
        for c_ in re.findall(r"\bCOLLATE\s*=?\s*(\w+)", j):
            if not c_.upper().startswith("UTF8MB4_"): fail("SCHEMA", "%s: collation %s (only utf8mb4_*)" % (f, c_))
        if re.match(r"^CREATE TABLE", j) and (re.search(r"\bSELECT\b", j) or re.match(r"^CREATE TABLE (IF NOT EXISTS )?[`\w.]+ (LIKE|AS)\b", j)): fail("SCHEMA", "%s: CREATE TABLE ... SELECT/LIKE copies a shape the schema rules cannot see (no primary key, engine, charset)" % f)
        if re.search(r"\bLOAD_FILE\s*\(|\bINTO\s+(OUTFILE|DUMPFILE)\b|\bLOAD\s+DATA\b", j): fail("MIGRATION", "%s: LOAD_FILE / INTO OUTFILE / INTO DUMPFILE / LOAD DATA are refused (file access)" % f)
        if re.match(r"^(DROP|CREATE) (DATABASE|SCHEMA)", j): fail("MIGRATION", "%s: DROP/CREATE DATABASE or SCHEMA is refused" % f)
        if T[0] not in ("CREATE", "ALTER", "DROP", "INSERT", "UPDATE", "DELETE"): fail("MIGRATION", "%s: a migration statement may only start with CREATE/ALTER/DROP/INSERT/UPDATE/DELETE, got %s" % (f, T[0]))
        alltext.append(" ".join(unq(t) if t[0] != "s" else t[1] for t in sts[0]))
        body = re.sub(r"(?m)--(?=\s|$).*$|#.*$", "", re.sub(r"/\*.*?\*/", "", raw, flags=re.S))
        m = re.search(r"CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?`?(\w+)`?\s*\((.*)\)\s*([^;)]*);?\s*$", body.strip(), re.I | re.S)
        if m:
            name, inner, tail = m.group(1), m.group(2), m.group(3); tables[name] = inner
            if not re.search(r"ENGINE\s*=\s*InnoDB\b", tail, re.I): fail("SCHEMA", "%s: ENGINE=InnoDB must be explicit" % name)
            if not re.search(r"(DEFAULT\s+)?(CHARSET|CHARACTER\s+SET)\s*=?\s*utf8mb4\b", tail, re.I) or not re.search(r"COLLATE\s*=?\s*utf8mb4_\w+", tail, re.I): fail("SCHEMA", "%s: utf8mb4 with an explicit COLLATE is required (a bare utf8mb4 maps to the server's character_set_collations)" % name)
            if not re.search(r"\bPRIMARY\s+KEY\b", inner, re.I): fail("SCHEMA", "%s: no PRIMARY KEY" % name)
            depth, cur, defs = 0, "", []
            for ch in inner:
                if ch == "(": depth += 1
                if ch == ")": depth -= 1
                if ch == "," and depth == 0: defs.append(cur.strip()); cur = ""
                else: cur += ch
            defs.append(cur.strip())
            for d in defs:
                if re.match(r"(PRIMARY|UNIQUE|KEY|CONSTRAINT|INDEX|FOREIGN|CHECK|FULLTEXT)\b", d, re.I) or not d: continue
                if not re.search(r"\bNOT\s+NULL\b", d, re.I): fail("SCHEMA", "%s: column without NOT NULL: %s" % (name, d[:50]))
                cn = re.match(r"`?(\w+)`?\s+(\w+)", d)
                if cn and re.search(r"(price|total|amount|cost|balance|fee|salary|revenue|tax)", cn.group(1), re.I) and cn.group(2).upper() not in ("DECIMAL", "NUMERIC", "DEC", "FIXED"): fail("SCHEMA", "%s.%s looks like money and is %s: use DECIMAL" % (name, cn.group(1), cn.group(2)))
            for n in re.findall(r"(?:UNIQUE\s+)?(?:KEY|INDEX)\s+`?(\w+)`?\s*\(", inner, re.I): idx.setdefault(n, set()).add(name)
            idx.setdefault("PRIMARY", set()).add(name)
        for n, t in re.findall(r"CREATE\s+(?:UNIQUE\s+)?INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?`?(\w+)`?\s+ON\s+`?(\w+)`?", body, re.I): idx.setdefault(n, set()).add(t)
    alls = " ".join(alltext)
    if not tables: fail("SCHEMA", "no CREATE TABLE in migrations")
    if re.search(r"\b(FLOAT|FLOAT4|FLOAT8|DOUBLE|REAL)\b", alls, re.I): fail("SCHEMA", "FLOAT/DOUBLE/REAL is forbidden: money is DECIMAL")
    if not re.search(r"\bCHECK\s*\(", alls, re.I) or not re.search(r"FOREIGN\s+KEY", alls, re.I): fail("SCHEMA", "the sample domain needs CHECK constraints and foreign keys")
    led = rd(M + "/bootstrap/ledger.sql")
    if not re.search(r"CREATE TABLE IF NOT EXISTS app_meta\.schema_migrations", led) or not re.search(r"\bchecksum\s+CHAR\(64\)\s+NOT NULL", led) or "PRIMARY KEY (version)" not in led or not re.search(r"\bstate\s+ENUM\('started',\s*'applied'\)\s+NOT NULL", led):
        fail("MIGRATION", "ledger.sql must create schema_migrations(version PK, checksum CHAR(64) NOT NULL, state ENUM('started','applied') NOT NULL)")
    for tok in ("REFUSE: $*", "gap:", "duplicate:", "statements:", "out of order:", "checksum:", "missing file:", "DIRTY:", "GET_LOCK", "sha256sum", "'started'", "'applied'", "another migration is running", "IS_USED_LOCK", "ledger:", "MIGRATE_LOCK_WAIT", "app_ledger"):
        if tok not in mig_code: fail("MIGRATION", "migrate.sh lost its %r" % tok)

    # ---------- MIGRATION-LINT: the migrations pass scripts/mysql_migration_lint.py (tokenised; its rules are listed in that file) ----------
    if ONLY in ("", "MIGRATION-LINT"):
        lint = R + "/scripts/mysql_migration_lint.py"
        if not os.path.isfile(lint): fail("MIGRATION-LINT", "scripts/mysql_migration_lint.py is missing")
        else:
            cnf_ = M + "/conf/10-hardening.cnf"   # the server's own bound on metadata-lock waits: the SAME file the unit's Makefile target hands to the lint
            r = subprocess.run(["python3", "-B", "-I", lint] + (["--server-config=" + cnf_] if os.path.isfile(cnf_) else []) + [migd], capture_output=True, text=True)
            if r.returncode == 2: fail("MIGRATION-LINT", "the lint could not run: %s" % (r.stderr.strip() or r.stdout.strip())[:200])
            for l in r.stdout.splitlines():
                if l.startswith("FAIL "): fail("MIGRATION-LINT", l[5:])
            if r.returncode == 1 and not any(l.startswith("FAIL ") for l in r.stdout.splitlines()): fail("MIGRATION-LINT", "the lint exited 1 without a finding")

    # ---------- EXPLAIN ----------
    qd = M + "/queries"; ed = M + "/gates/expect"
    qs = [f[:-4] for f in ls(qd, ".sql")]
    if not qs: fail("EXPLAIN", "no queries/*.sql")
    for q in qs:
        try: ex = json.loads(rd(ed + "/" + q + ".json"))
        except Exception as e: fail("EXPLAIN", "%s: missing or unreadable expectation: %s" % (q, e)); continue
        qt = rd(qd + "/" + q + ".sql")
        if ex.get("index") not in idx or ex.get("table") not in idx.get(ex.get("index"), set()): fail("EXPLAIN", "%s: expected index %r on %r does not exist in the migrations" % (q, ex.get("index"), ex.get("table")))
        if not re.search(r"\b%s\b" % re.escape(str(ex.get("table"))), qt): fail("EXPLAIN", "%s: the query does not read table %s" % (q, ex.get("table")))
        if not isinstance(ex.get("max_rows"), int) or ex["max_rows"] <= 0 or ex["max_rows"] > 5000: fail("EXPLAIN", "%s: max_rows must be an int in 1..5000" % q)
        if ex.get("allow_filesort") is not False: fail("EXPLAIN", "%s: allow_filesort must be false on a hot path" % q)
        for p in re.findall(r":(\w+)", re.sub(r"(?m)--.*$", "", qt)):
            if p not in ex.get("params", {}): fail("EXPLAIN", "%s: parameter :%s has no sample value" % (q, p))
    for f in ls(ed, ".json"):
        if f[:-5] not in qs: fail("EXPLAIN", "expectation %s has no query" % f)
    pc = rd(M + "/gates/plan_check.py")
    for tok in ('"ALL"', "filesort", "max_rows", "EXPLAIN FORMAT=JSON", "for t in ts:", "ESTIMATE"):
        if tok not in pc: fail("EXPLAIN", "gates/plan_check.py lost its %s check" % tok)

    # ---------- CLIENT ----------
    cl = rd(M + "/CLIENT.md")
    um = re.search(r"\n\s*(\w[^\s]*@tcp\(\S+\)/\S+\?\S+)", cl)
    if not um: fail("CLIENT", "CLIENT.md must show a DSN with parameters")
    else:
        q = dict(kv.split("=", 1) for kv in um.group(1).split("?", 1)[1].split("&") if "=" in kv)
        if q.get("tls") in (None, "false", "skip-verify", "preferred"): fail("CLIENT", "the DSN must require verified TLS (tls=<registered config>), got %r" % q.get("tls"))
        for k in ("timeout", "readTimeout", "writeTimeout"):
            if not re.fullmatch(r"\d+(ms|s)", q.get(k, "")) or q[k] in ("0s", "0ms"): fail("CLIENT", "the DSN needs %s > 0" % k)
    for tok in ("1213", "1205", "1020", "ROLLBACK", "SKIP LOCKED", "REPEATABLE READ", "innodb_snapshot_isolation", "innodb_rollback_on_timeout"):
        if tok not in cl: fail("CLIENT", "CLIENT.md must cover %s" % tok)

    # ---------- ALERTS / METRICS ----------
    rules = rd(O + "/alerts/mysql.rules.yml"); tests = rd(O + "/alerts/mysql.rules.test.yml"); rb = rd(O + "/RUNBOOK.md")
    req = {}
    for l in rd(O + "/required-metrics.txt").splitlines():
        if l.strip() and not l.lstrip().startswith("#"): req[l.split("#")[0].split()[0]] = "dashboard-only" in l
    ext = {}
    for l in rd(O + "/external-metrics.txt").splitlines():
        if l.strip() and not l.lstrip().startswith("#"): ext[l.split("#")[0].split()[0]] = l
    blocks = re.split(r"^\s*-\s*alert:\s*", rules, flags=re.M)[1:]
    anchors = set(re.sub(r"[^a-z0-9 -]", "", h.strip().lower()).replace(" ", "-") for h in re.findall(r"^#+\s+(.*)$", rb, re.M))
    used = set(); names = []
    for b in blocks:
        name = b.split()[0]; names.append(name)
        ex = re.findall(r"^\s*expr:\s*(.*)$", b, re.M)
        if len(ex) != 1 or ex[0].strip() in ("", "|", ">"): fail("METRICS", "%s: expr must be one line" % name); continue
        for mt in re.findall(r"\bmysql_[A-Za-z0-9_]+", ex[0]):
            used.add(mt)
            if mt not in req and mt not in ext: fail("METRICS", "%s uses %s which is in neither required-metrics.txt nor external-metrics.txt" % (name, mt))
        for a in ("severity", "summary", "description", "runbook"):
            if not re.search(r"^\s*%s:\s*\S" % a, b, re.M): fail("ALERT-TEST", "%s lacks the %s annotation/label" % (name, a))
        rbk = re.search(r"runbook:\s*\"?[^\"#\s]*#([a-z0-9-]+)", b)
        if not rbk or rbk.group(1) not in anchors: fail("RUNBOOK", "%s: runbook anchor is not a heading of RUNBOOK.md" % name)
    for mt, dash in req.items():
        if mt not in used and not dash: fail("METRICS", "%s is used by no alert and is not marked dashboard-only" % mt)
    for mt in ext:
        if mt not in used: fail("METRICS", "external metric %s is used by no alert" % mt)
    # only lines that can RUN count (live_sh: comments, printed heredocs and dead if/while blocks are gone)
    bk = [l for l in live_sh(rd(M + "/bootstrap/backup.sh")).splitlines() if l.strip()]
    # command position only: a quoted string assigned to a variable (X='mariadb-backup --prepare') is a decoy, not a command
    ix_prep = [n for n, l in enumerate(bk) if re.match(r"\s*(?:\S*/)?mariadb-backup\b.*--prepare\b", l)]
    ix_w = [n for n, l in enumerate(bk) if re.match(r"\s*(?:printf|echo)\b", l) and "mysql_backup_last_success_timestamp_seconds" in l and re.search(r">\s*\S*\.tmp\b", l)]
    ix_mv = [n for n, l in enumerate(bk) if (re.match(r"\s*mv\s+\S*\.tmp\S*\s+\S*\.prom\S*\s*$", l) or re.match(r"\s*mv\s+\"?\$prom\.tmp\"?\s+\"?\$prom\"?\s*$", l))]
    ix_wa = [n for n in ix_w if ix_prep and n > max(ix_prep)]  # only a stamp write AFTER the last real --prepare counts; earlier lines are decoys
    w_tmp = {n: re.search(r">\s*(\S*\.tmp\S*)", bk[n]).group(1).strip("\"'") for n in ix_wa}  # the temp file each write targets
    mv_src = {n: bk[n].split()[1].strip("\"'") for n in ix_mv}
    if not (ix_prep and ix_wa and ix_mv and any(m > w and mv_src[m] == w_tmp[w] for w in ix_wa for m in ix_mv)): fail("METRICS", "bootstrap/backup.sh must, in NON-comment lines and in this order, run mariadb-backup --prepare, write mysql_backup_last_success_timestamp_seconds to a .tmp file, then mv THAT SAME .tmp file to the .prom path")
    ovs = " ".join(ystrings(svcs.get(("compose.observability.yml", "exporter"), {})))
    COLL = (("mysql_global_status_", "--collect.global_status"), ("mysql_global_variables_", "--collect.global_variables"),
            ("mysql_binlog_", "--collect.binlog_size"), ("mysql_info_schema_innodb_metrics", "--collect.info_schema.innodb_metrics"))
    for mt in req:
        for pre, flag in COLL:
            if mt.startswith(pre) and flag not in ovs.split(): fail("METRICS", "%s needs the exporter collector %s in the overlay" % (mt, flag))
    if re.search(r"--no-collect\.(global_status|global_variables)", ovs): fail("METRICS", "global_status/global_variables collectors must stay enabled")
    def alert_cases(src):
        """(alertname, state) per alert_rule_test item, keys in any order; state is quiet (`[]`, `[ ]`, comment cut first), fire (a non-empty flow
        list, or a block list under the key, also with a comment on the key line) or undecl (omitted key, bare key, null, ~: the pinned rule tool
        reads all of them like `[]`, the module wants the case stated). Guards honest drift, not an evasive author."""
        tl = []
        for x in src.splitlines():
            if x.strip() and not x.lstrip().startswith("#"):
                t = re.sub(r"(^|\s)#.*", "", x).strip()
                if t: tl.append((len(x) - len(x.lstrip()), t))
        out, i = [], 0
        while i < len(tl):
            if tl[i][1] != "alert_rule_test:" or i + 1 >= len(tl) or not re.match(r"-(\s|$)", tl[i + 1][1]):
                i += 1; continue
            ii, k, items = tl[i + 1][0], i + 1, []
            while k < len(tl):
                ind, tx = tl[k]
                dash = re.match(r"-(\s|$)", tx) is not None
                if ind < ii or (ind == ii and not dash): break
                if ind == ii and dash: items.append([])
                items[-1].append(k); k += 1
            for it in items:
                name, state, kc = None, "undecl", ii + 2
                for k2 in it:
                    ind, tx = tl[k2]
                    if k2 == it[0]:
                        m = re.match(r"-\s*", tx); kc = ii + m.end(); tx, ind = tx[m.end():], kc
                    if ind != kc: continue
                    m = re.fullmatch(r"alertname:\s*(\S+)", tx)
                    if m: name = m.group(1).strip("\"'")
                    if tx.startswith("exp_alerts:"):
                        rest = tx[len("exp_alerts:"):].strip()
                        nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                        if re.fullmatch(r"\[\s*\]", rest): state = "quiet"
                        elif rest.startswith("["): state = "fire"
                        elif rest == "" and re.match(r"-(\s|$)", nxt[1]) and nxt[0] >= kc: state = "fire"
                        else: state = "undecl"
                if name is not None: out.append((name, state))
            i = k
        return out
    ac_ = alert_cases(tests)
    cases = [(an_, st_ == "quiet") for an_, st_ in ac_ if st_ != "undecl"]
    for an_ in sorted({an_ for an_, st_ in ac_ if st_ == "undecl"}): fail("ALERT-TEST", "the alert_rule_test for %s has no exp_alerts value in mysql.rules.test.yml (omitted, bare, null and ~ all read as []): add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)" % an_)
    for n in names:
        if not any(a == n and not qq for a, qq in cases): fail("ALERT-TEST", "%s has no test where it fires" % n)
        if not any(a == n and qq for a, qq in cases): fail("ALERT-TEST", "%s has no test where it stays quiet" % n)
    if not names: fail("ALERT-TEST", "no alerts")

    # ---------- RUNBOOK (README) ----------
    rm = rd(M + "/README.md")
    for tok in ("mariadb-dump", "mariadb-backup", "restore drill", "GPL-2.0", "MariaDB", "MARIADB_AUTO_UPGRADE", "ESTIMATE", "chown"):
        if tok.lower() not in rm.lower(): fail("RUNBOOK", "README.md must document %s" % tok)
    if re.search(r"(?im)^\s*(server|mariadb).{0,40}\bstopped\b.{0,40}mariadb-backup", rm): fail("RUNBOOK", "mariadb-backup is a hot backup: the server stays up")

    print("\n".join(fails)); print("FAIL %d" % len(fails)); sys.exit(1 if fails else 0)
import contextlib, io
if sys.argv[1] == "--live-sh":
    # --live-sh FILE...: print what live_sh keeps of each file (the selftest drives the reducer directly with it)
    for f_ in sys.argv[2:]: print("### " + f_); print(live_sh(open(f_).read()))
elif sys.argv[1] == "--batch":
    # --batch FILE: lines "ROOT<TAB>MANIFEST<TAB>ONLY"; one process checks them all (the selftest's speed path). Output per root: "### ROOT rc" then the check's lines.
    for ln_ in open(sys.argv[2]):
        root_, man_, only_ = ln_.rstrip("\n").split("\t"); buf_ = io.StringIO(); rc_ = 0
        with contextlib.redirect_stdout(buf_):
            try: _main(root_, man_ == "1", only_)
            except SystemExit as e_: rc_ = e_.code
            except Exception as x_: rc_ = 99; print("FAIL CHECK-CRASH: %r" % x_)
        print("### %s %s" % (root_, rc_)); print(buf_.getvalue(), end="")
else:
    _main(sys.argv[1], sys.argv[2] == "1", sys.argv[3])
PY
