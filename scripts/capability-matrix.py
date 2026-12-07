#!/usr/bin/env python3
"""Module x capability matrix, generated from the tree by the rules in benchmarks/capability-rules.tsv.

  python3 -I -B scripts/capability-matrix.py            write benchmarks/capability-matrix.tsv
  python3 -I -B scripts/capability-matrix.py --check    fail on drift, an unledgered gap, a stale/expired/unknown ledger row
Options: --root DIR (tree to read, default: the repo of this script), --today YYYY-MM-DD (expiry reference).
Matrix columns: module, capability, kind, status (ok | gap | na). Ledger: benchmarks/capability-gaps.tsv
(module or * for a blocked capability, capability, owner, reason, expires YYYY-MM-DD <= 90 days out) plus a
"# max-rows: N" pin equal to the row count (the one-way property against origin/master is a separate shared gate, T9-ledger-pins). Status: ok, gap, na, blocked (rule has blocked-by:<task>)."""
import datetime
import functools
import json
import os
import re
import sys

KINDS = {"database", "broker", "cache", "infra", "package", "service", "none"}
GROUPS = {"stateful": {"database", "broker", "cache"}}
PROBES = {"glob", "anyglob", "jsonkey", "suites", "suitereg", "secretfree", "tlsconf", "rolesfile", "runbook"}
HEADER = "module\tcapability\tkind\tstatus\n"
BAD_OWNERS = {"", "unassigned", "tbd", "todo", "none", "n/a", "-", "owner", "?", "nobody"}
MAX_DAYS = 90
SUITE_EXT = (".sh", ".py")
# A suite is a file the repo's runner executes (scripts/evidence-record.sh SUITE_GLOBS, parsed, never copied), non-empty,
# with a shebang, and printing an "N ok" style summary.
SUMMARY = re.compile(r"(\$\{?[#\w]+\}?|%d|<N>|\bN\b|\d+)\s+ok\b|\bok\s*[,=:]")
# Secret-named keys: a key is split on _ - . and camelCase into tokens; it is secret-named when a token is one of
# AUTH PASS PASSWORD PASSWD PASSPHRASE SECRET TOKEN KEY CREDENTIAL CREDENTIALS REQUIREPASS MASTERAUTH
# (so REDIS_AUTH and PGPASS are secret-named, PASSTHROUGH and AUTHOR are not).
# STRICT ALLOW-LIST: the value of a secret-named key (one layer of quotes and any comment stripped) must be exactly one of:
# empty; ${NAME}; ${NAME:?msg} or ${NAME?msg}; $NAME (not $$); a path under /run/secrets/ or /var/run/secrets/; and, for a key
# whose last token is FILE, any absolute path. A flow list or map is judged element by element, a block list item by item.
# Everything else is a literal, including booleans, other paths and ${NAME:-default}. NONSECRET_FLAG keys are the only
# secret-named keys that may hold a boolean; a key ending ENCRYPTION may name an algorithm (scram-sha-256, md5). A flow map
# element whose map key is `file` is a compose secret definition (NAME: { file: <where the secret file lives> }): the path is
# not the secret, so it is skipped. A file with `.example` in its name is an example, not a config.
SECRET_TOKENS = {"AUTH", "PASS", "PASSWORD", "PASSWD", "PASSPHRASE", "SECRET", "TOKEN", "KEY", "CREDENTIAL", "CREDENTIALS",
                 "REQUIREPASS", "MASTERAUTH"}
# A token that ENDS in one of these is secret-named too (APIKEY, PGPASS, DBPASSWORD, AUTHTOKEN), unless it is listed in
# NOT_SECRET_TOKENS, the real non-secret words found in the tree that merely end the same way.
SECRET_SUFFIXES = ("PASS", "PASSWORD", "PASSWD", "KEY", "TOKEN", "SECRET", "AUTH")
NOT_SECRET_TOKENS = {"VALKEY"}  # the cache engine name (ends in KEY); the only such word in the real tree
NONSECRET_FLAG = re.compile(r"(?i)(^|_)(ENABLED|ALLOW_EMPTY_PASSWORD)$")
PLACEHOLDER = re.compile(r"(?i)changeme|change-me|example|placeholder|x{3,}|<[^>]*>|\$\{|your[-_]|replace|dummy|todo")
ALLOWED = re.compile(r"\$\{\w+\}|\$\{\w+:?\?[^}]*\}|\$[A-Za-z_]\w*")
SUBST_CAT = re.compile(r"\$\$\(cat (/var)?/run/secrets/[A-Za-z0-9_.-]+\)")  # compose-escaped read of a secret file
SECRETS_PATH = re.compile(r"(/var)?/run/secrets/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*")
ABS_PATH = re.compile(r"/[\w./-]*")
ALGOS = {"scram-sha-256", "md5"}  # password_encryption = 'scram-sha-256' names an algorithm, not a password
BOOLS = {"true", "false", "yes", "no", "on", "off"}
SECRET_SCAN = ["**/compose*.yml", "**/.env", "**/*.env", "**/env/*", "**/*.conf"]
GRANT = re.compile(r"(?i)\bGRANT\b|grantRolesToUser|createRole|createUser|CREATE (ROLE|USER)")


def rows(path):
    out = []
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            line = line.rstrip("\n")
            if line and not line.startswith("#"):
                out.append((n, line.split("\t")))
    return out


def files_under(base):
    found = []
    for dp, dn, fn in os.walk(base):
        dn[:] = sorted(d for d in dn if d not in ("node_modules", ".git") and not os.path.islink(os.path.join(dp, d)))
        for f in sorted(fn):
            full = os.path.join(dp, f)
            if not os.path.islink(full):
                found.append(os.path.relpath(full, base).replace(os.sep, "/"))
    return found


@functools.lru_cache(maxsize=None)
def usable(path):
    """A file counts only when non-empty and, for a script, when it starts with a shebang."""
    try:
        if os.path.getsize(path) == 0:
            return False
        if path.endswith(SUITE_EXT):
            with open(path, "rb") as fh:
                return fh.read(2) == b"#!"
    except OSError:
        return False
    return True


@functools.lru_cache(maxsize=None)
def to_regex(glob):
    out, i = "", 0
    while i < len(glob):
        if glob.startswith("**/", i):
            out += "(?:.*/)?"
            i += 3
        elif glob.startswith("**", i):
            out += ".*"
            i += 2
        elif glob[i] == "*":
            out += "[^/]*"
            i += 1
        else:
            out += re.escape(glob[i])
            i += 1
    return re.compile(out + r"\Z")


def any_match(globs, files):
    return any(to_regex(g).match(f) for g in globs for f in files)


def all_match(globs, files):
    return all(any_match([g], files) for g in globs)


def load_modules(root):
    """module id -> dict(json, tree {rel-to-tree-base: absolute path}, errors). A dir without module.json is an error."""
    base = os.path.join(root, "prod-new", "modules")
    found, errs = {}, []
    for name in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        mdir = os.path.join(base, name)
        if not os.path.isdir(mdir):
            continue
        mj = os.path.join(mdir, "module.json")
        if not os.path.isfile(mj):
            errs.append("module dir %s has no module.json" % name)
            continue
        with open(mj, encoding="utf-8") as fh:
            data = json.load(fh)
        if data.get("unit_kind") not in KINDS:
            errs.append("module %s: unit_kind %r is not one of %s" % (name, data.get("unit_kind"), sorted(KINDS)))
            continue
        src = os.path.realpath(os.path.join(mdir, data.get("source", ".")))
        if not (src + os.sep).startswith(os.path.realpath(root) + os.sep) or not os.path.isdir(src):
            errs.append("module %s: source %r is not a directory inside the repo" % (name, data.get("source")))
            continue
        tree = {}
        for b in (src, mdir):  # the module dir wins on a name clash
            for rel in files_under(b):
                tree[rel] = os.path.join(b, rel)
        found[name] = {"json": data, "tree": tree}
    return found, errs


def runner_globs(root):
    """The suite globs of scripts/evidence-record.sh (SUITE_GLOBS) and the dirs mutation-baseline.sh lists (SUITES)."""
    with open(os.path.join(root, "scripts", "evidence-record.sh"), encoding="utf-8") as fh:
        m = re.search(r"^SUITE_GLOBS=\(\n(.*?)\n\)", fh.read(), re.S | re.M)
    if not m:
        raise SystemExit("scripts/evidence-record.sh has no SUITE_GLOBS=( ... ) block")
    globs = re.findall(r"'([^']+)'", m.group(1))
    with open(os.path.join(root, "scripts", "mutation-baseline.sh"), encoding="utf-8") as fh:
        m = re.search(r"^SUITES=\((.*?)\)", fh.read(), re.S | re.M)
    if not m or not globs:
        raise SystemExit("cannot read SUITE_GLOBS / SUITES from the runner scripts")
    return globs, sorted({os.path.dirname(g) for g in m.group(1).split()})


def suites_of(ctx, root, name, mod):
    """Suites credited to a module: runner suites under its dir; scripts/tests/<id>-*; a scripts/tests file whose name has the
    module's engine name (the id after its kind prefix broker/db/cache/infra/service/web, 3+ letters) as a dash-separated token; or a scripts/tests file whose
    base name appears in the module's module.json or README.md."""
    out = {}
    prefix, _, short = name.partition("-")
    short = short if prefix in ("broker", "db", "cache", "infra", "service", "web") else ""  # design-system has no engine name
    named = read(os.path.join(root, "prod-new", "modules", name, "module.json")) + "\n" + (
        read(os.path.join(root, "prod-new", "modules", name, "README.md"))
        if os.path.isfile(os.path.join(root, "prod-new", "modules", name, "README.md")) else "")
    for rel in ctx["suite_files"]:
        full = os.path.join(root, rel)
        base = os.path.basename(rel)
        own = rel.startswith("prod-new/modules/%s/" % name) or (rel.startswith("scripts/tests/") and (
            base.startswith(name + "-") or (len(short) >= 3 and short in re.split(r"[-_.]", base)) or base in named))
        if own and usable(full):
            with open(full, encoding="utf-8", errors="replace") as fh:
                if SUMMARY.search(fh.read()):
                    out[rel] = full
    return out


def load_rules(root):
    rules, tls, errs = [], {}, []
    for n, c in rows(os.path.join(root, "benchmarks", "capability-rules.tsv")):
        if c[0] == "@tls":
            if len(c) != 4:
                errs.append("rules line %d: @tls wants module, must-match regex, must-not-match regex or -" % n)
            else:
                tls[c[1]] = (c[2], c[3])
            continue
        if len(c) not in (4, 5) or c[2] not in PROBES:
            errs.append("rules line %d: want 4 or 5 columns and a probe in %s" % (n, sorted(PROBES)))
            continue
        kinds = set()
        for k in c[1].split(","):
            kinds |= GROUPS.get(k, {k})
        if c[1] != "*" and not kinds <= KINDS:
            errs.append("rules line %d: unknown kind in %s" % (n, c[1]))
            continue
        if len(c) == 5 and not re.match(r"blocked-by:\S+\Z", c[4]):
            errs.append("rules line %d: fifth column must be blocked-by:<task>" % n)
            continue
        rules.append((c[0], c[1] if c[1] == "*" else ",".join(sorted(kinds)), c[2], c[3], len(c) == 5))
    return rules, tls, errs


def read(full):
    with open(full, encoding="utf-8", errors="replace") as fh:
        return fh.read()


def strip_comment(line):
    s = line.strip()
    return "" if s.startswith("#") else re.sub(r"\s#.*$", "", s)


def key_tokens(key):
    return [t for t in re.split(r"[_.\-\s]+", re.sub(r"([a-z0-9])([A-Z])", r"\1_\2", key).upper()) if t]


def secret_named(key):
    return any(t in SECRET_TOKENS or (t.endswith(SECRET_SUFFIXES) and t not in NOT_SECRET_TOKENS) for t in key_tokens(key))


def value_ok(key, val):
    val = val.strip().strip("\"'")
    if val == "" or ALLOWED.fullmatch(val):
        return True
    if SECRETS_PATH.fullmatch(val) and ".." not in val.split("/"):
        return True
    if SUBST_CAT.fullmatch(val) and ".." not in val.split("/"):
        return True
    if key_tokens(key)[-1:] == ["FILE"] and ABS_PATH.fullmatch(val):
        return True
    if val.lower() in BOOLS:
        return bool(NONSECRET_FLAG.search(key))
    return key_tokens(key)[-1:] == ["ENCRYPTION"] and val.lower() in ALGOS


def elements(val, defs=False):
    inner = val.strip()[1:-1]
    parts = [x.strip() for x in inner.split(",") if x.strip()]
    if val.strip().startswith("{"):
        return [x.split(":", 1)[1].strip() for x in parts if ":" in x and not (defs and x.split(":", 1)[0].strip() == "file")]
    return parts


def literal_secret(line, pending=None, defs=False):
    """True when the (comment-stripped) line assigns a non-allowed value to a secret-named key. `pending` is the secret-named
    key of an enclosing block list, whose items are judged one by one."""
    raw = line.strip()
    if pending and raw.startswith("- ") and not re.match(r"-\s+[A-Za-z_][\w.-]*\s*[:=]", raw):
        return not value_ok(pending, raw[2:])
    s = re.sub(r"^--?", "", re.sub(r"^-\s+", "", raw))
    m = re.match(r"([A-Za-z_][\w.-]*)\s*([:=])\s*(.*)$", s)
    if not m:
        m = re.match(r"(requirepass|masterauth|password)()\s+(\S.*)$", s)
    if m and secret_named(m.group(1)):
        val = m.group(3).strip()
        if m.group(2) == "=":  # a shell-style assignment: only its first word is the value
            val = re.match(r"\"[^\"]*\"|'[^']*'|(?:\$\{[^}]*\}|\S)*", val).group(0)
        if val[:1] in "[{" and val[-1:] in "]}" and len(val) > 1:
            return not all(value_ok(m.group(1), e) for e in elements(val, defs))
        if not value_ok(m.group(1), val):
            return True
    toks = [a or b for a, b in re.findall(r"\"([^\"]*)\"|'([^']*)'", line)]
    for i, t in enumerate(toks):  # flow-list command: ["--requirepass", "x"] or ["--requirepass=x"]
        if t.startswith("-") and secret_named(t.split("=", 1)[0]):
            val = t.split("=", 1)[1] if "=" in t else (toks[i + 1] if i + 1 < len(toks) else "")
            if val and not val.startswith("-") and not value_ok(t.split("=", 1)[0], val):
                return True
    return False


def scan_literal(text):
    pending, defs = None, False
    for l in text.splitlines():
        x = strip_comment(l)
        if not x:
            continue
        if not l[:1].isspace() and not l.startswith("-"):  # a top-level key: only `secrets:` opens the definitions block
            defs = re.match(r"secrets:\s*(#.*)?$", l) is not None
        if literal_secret(x, pending, defs):
            return True
        m = re.match(r"([A-Za-z_][\w.-]*)\s*:\s*$", x)
        pending = m.group(1) if m and secret_named(m.group(1)) else (pending if x.startswith("- ") else None)
    return False


def example_looks_real(text):
    for line in text.splitlines():
        s = line.strip()
        if not s or s.startswith(("#", "-----")):
            continue
        if "=" in s and not secret_named(s.split("=", 1)[0]):
            continue  # KEY=value lines are judged only for secret-named keys; a bare line is a single-value secret file
        val = s.split("=", 1)[1] if "=" in s else s
        val = val.strip().strip("\"'")
        if len(val) >= 12 and re.fullmatch(r"[\w+/=.@-]+", val) and not PLACEHOLDER.search(val) and not val.startswith(("/", "$")):
            return True
    return False


def probe(root, name, mod, suites, repo_files, ctx, kind, arg):
    sub = lambda s: s.replace("{module}", name)
    good = mod.setdefault("good", [rel for rel, full in mod["tree"].items() if usable(full)])
    if kind == "glob":
        gl = [sub(g) for g in arg.split(";")]
        return all_match([g for g in gl if not g.startswith("repo:")], good) and all_match(
            [g[5:] for g in gl if g.startswith("repo:")], [f for f in repo_files if usable(os.path.join(root, f))])
    if kind == "anyglob":
        return any_match(arg.split("|"), good)
    if kind == "jsonkey":
        return any(k in mod["json"] for k in arg.split("|"))
    if kind == "suites":
        return bool(suites)
    if kind == "secretfree":
        scanned = [r for r in good if any_match(SECRET_SCAN, [r]) and ".example" not in os.path.basename(r)]
        for rel in scanned:
            if scan_literal(read(mod["tree"][rel])):
                return False
        if any(example_looks_real(read(mod["tree"][r])) for r in good if ".example" in os.path.basename(r)):
            return False
        return bool(scanned)
    if kind == "tlsconf":
        pats = ctx["tls"].get(name)
        text = "\n".join(strip_comment(l) for r in good if any_match(["**/compose.yml", "**/*.conf", "**/*.properties", "**/*.yaml"], [r])
                         and "observability/" not in r for l in read(mod["tree"][r]).splitlines())
        return pats is not None and bool(re.search(pats[0], text, re.M)) and (pats[1] == "-" or not re.search(pats[1], text, re.M))
    if kind == "rolesfile":
        for rel in [r for r in good if any_match(arg.split("|"), [r])]:
            others = [read(mod["tree"][r]) for r in good if r != rel and not r.endswith(".example")]
            if GRANT.search(read(mod["tree"][rel])) and any(os.path.basename(rel) in t for t in others):
                return True
        return False
    if kind == "runbook":
        alerts = [n for r in good if any_match(["**/alerts/*.rules.yml"], [r])
                  for n in re.findall(r"^\s*-?\s*alert:\s*(\S+)", read(mod["tree"][r]), re.M)]
        for rel in [r for r in good if any_match(["**/RUNBOOK.md"], [r])]:
            text = read(mod["tree"][rel])
            heads = [l for l in text.splitlines() if l.startswith("#")]
            if sum(1 for l in text.splitlines() if l.strip()) >= 20 and all(any(a in h for h in heads) for a in alerts):
                return True
        return False
    reg, _, how = arg.partition("|")
    path = os.path.join(root, reg)
    if not suites or not os.path.isfile(path):
        return False
    lines = [l for l in read(path).splitlines() if not l.startswith("#")]
    if how == "path":
        firsts = {l.split("\t")[0] for l in lines}
        return all(s in firsts for s in suites)
    ticks = {m for l in lines for m in re.findall(r"`([^`]+)`", l)}
    return all(in_producer(os.path.dirname(s), ctx) and os.path.basename(s) in ticks for s in suites)


def in_producer(d, ctx):
    return any(to_regex(p).match(d) for p in ctx["producer"])


def matrix(root, rules, mods, ctx):
    repo_files = [f for f in files_under(root) if not f.startswith(".wt/")]
    ctx["suite_files"] = sorted({f for g in ctx["globs"] for f in repo_files if to_regex(g).match(f)})
    out = []
    for name, mod in mods.items():
        suites = suites_of(ctx, root, name, mod)
        kind = mod["json"]["unit_kind"]
        for cap, kinds, pk, arg, blocked in rules:
            if kinds != "*" and kind not in kinds.split(","):
                status = "na"
            elif probe(root, name, mod, suites, repo_files, ctx, pk, arg):
                status = "ok"
            elif blocked and suites and not any(in_producer(os.path.dirname(s), ctx) for s in suites):
                status = "blocked"  # every suite lies outside the producer's dirs: no edit to the module can close it
            else:
                status = "gap"
            out.append((name, cap, kind, status))
    return out


def render(cells):
    return HEADER + "".join("\t".join(c) + "\n" for c in cells)


def check(root, today, cells, mods, rules):
    problems = []
    mpath = os.path.join(root, "benchmarks", "capability-matrix.tsv")
    committed = open(mpath, encoding="utf-8").read() if os.path.isfile(mpath) else None
    if committed != render(cells):
        problems.append("capability-matrix.tsv differs from the regenerated matrix (run without --check and commit)")
    status = {(m, c): s for m, c, _, s in cells}
    caps = {r[0] for r in rules}
    blocked_caps = {c for (_, c), s in status.items() if s == "blocked"}
    seen, reasons = set(), set()
    lpath = os.path.join(root, "benchmarks", "capability-gaps.tsv")
    ledger = rows(lpath) if os.path.isfile(lpath) else []
    pin = None
    if os.path.isfile(lpath):
        with open(lpath, encoding="utf-8") as fh:
            for line in fh:
                m = re.match(r"# max-rows: (\d+)\s*\Z", line)
                if m:
                    pin = int(m.group(1))
    if pin is None:
        problems.append("capability-gaps.tsv has no '# max-rows: N' pin line")
    if pin is not None and len(ledger) != pin:
        problems.append("capability-gaps.tsv has %d rows but pins max-rows %d (the pin tracks the ledger: lower it when rows go, never raise it to add one)" % (len(ledger), pin))
    for n, c in ledger:
        where = "capability-gaps.tsv line %d" % n
        if len(c) != 5 or not all(c):
            problems.append(where + ": want module, capability, owner, reason, expires (all non-empty)")
            continue
        mod, cap, owner, reason, exp = c
        if mod != "*" and mod not in mods:
            problems.append(where + ": unknown module " + mod)
        if cap not in caps:
            problems.append(where + ": unknown capability " + cap)
        if mod == "*" and cap not in blocked_caps:
            problems.append(where + ": stale capability row, no cell of %s is blocked" % cap)
        if owner.lower() in BAD_OWNERS:
            problems.append(where + ": owner must be a real name, got " + owner)
        if reason in reasons:
            problems.append(where + ": reason repeats another row (each row needs its own concrete reason)")
        reasons.add(reason)
        if (mod, cap) in seen:
            problems.append(where + ": duplicate row for %s/%s" % (mod, cap))
        seen.add((mod, cap))
        try:
            when = datetime.date.fromisoformat(exp)
        except ValueError:
            problems.append(where + ": expires is not YYYY-MM-DD: " + exp)
            continue
        if when < today:
            problems.append(where + ": row for %s/%s expired on %s" % (mod, cap, exp))
        elif (when - today).days > MAX_DAYS:
            problems.append(where + ": expires %s, more than %d days out" % (exp, MAX_DAYS))
        if (mod, cap) in status and status[(mod, cap)] != "gap":
            problems.append(where + ": stale row, %s/%s is %s" % (mod, cap, status[(mod, cap)]))
    for (m, cap), s in sorted(status.items()):
        if s == "gap" and (m, cap) not in seen:
            problems.append("gap without a ledger row: %s/%s" % (m, cap))
        if s == "blocked" and ("*", cap) not in seen:
            problems.append("blocked capability without a '*' ledger row: " + cap)
    return problems


def main(argv):
    root = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    today, do_check, args = datetime.date.today(), False, list(argv)
    while args:
        a = args.pop(0)
        if a == "--check":
            do_check = True
        elif a == "--root" and args:
            root = os.path.realpath(args.pop(0))
        elif a == "--today" and args:
            today = datetime.date.fromisoformat(args.pop(0))
        else:
            print("usage: capability-matrix.py [--check] [--root DIR] [--today YYYY-MM-DD]", file=sys.stderr)
            return 2
    rules, tls, errs = load_rules(root)
    mods, merrs = load_modules(root)
    errs += merrs
    if errs or not rules or not mods:
        print("\n".join(errs + ["no rules or no modules found"] * (not rules or not mods)), file=sys.stderr)
        return 1
    globs, producer = runner_globs(root)
    cells = matrix(root, rules, mods, {"globs": globs, "producer": producer, "tls": tls})
    if not do_check:
        with open(os.path.join(root, "benchmarks", "capability-matrix.tsv"), "w", encoding="utf-8") as fh:
            fh.write(render(cells))
        print("wrote %d cells, %d gaps" % (len(cells), sum(1 for c in cells if c[3] == "gap")))
        return 0
    problems = check(root, today, cells, mods, rules)
    for p in problems:
        print("FAIL " + p, file=sys.stderr)
    if problems:
        return 1
    print("%d ok" % len(cells))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
