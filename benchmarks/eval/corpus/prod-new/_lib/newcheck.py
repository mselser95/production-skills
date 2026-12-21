#!/usr/bin/env python3
"""prod-new grader. usage: newcheck.py <spec.json> <workdir> <agent-output-file>
The agent returns the new repo as {"files": [{"path", "text"}]}. The list is written to a scratch
directory and checked: structure by parsing, behaviour by running `make` there (planted defect
-> gate must go red; pristine -> green). Exit 0 pass / 1 fail / 2 grader error; one JSON line."""
import atexit, os, re, shutil, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "lib"))
sys.dont_write_bytecode = True  # a grader run without -B must not leave lib/__pycache__ behind
import gitenv  # noqa: E402
from common import top_blocks, has_items, materialise, run_checks

_TMPS = []
atexit.register(lambda: [shutil.rmtree(d, ignore_errors=True) for d in _TMPS])
GATES = ["check-fast", "verify", "verify-standard", "check-registries", "architecture", "lint", "race",
         "fuzz", "e2e", "bench", "test-advisory"]
# `bench` records and never gates (the scaffold's Makefile says so), so CI need not run it; the Makefile
# must still carry the target (makefile_gates keeps the full GATES list).
CI_GATES = [g for g in GATES if g != "bench"]
FORBIDDEN_DOMAIN_IMPORTS = r'"(net/http|database/sql|os|os/exec|net|math/rand|crypto/rand|io/ioutil)"'


def _gofiles(ctx, under, tests=False):
    return {p: t for p, t in ctx["files"].items()
            if p.startswith(under) and p.endswith(".go") and (tests or not p.endswith("_test.go"))}


def _all_text(ctx):
    return "\n".join(ctx["files"].values())


def _scratch(ctx):
    d = tempfile.mkdtemp(prefix="newcheck.")
    _TMPS.append(d)
    materialise(ctx["files"], d)
    subprocess.run(["git", "init", "-q", d], capture_output=True,
                   env={"PATH": os.environ.get("PATH", ""), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", **gitenv.NOMAINT})
    return d


def _cache(ctx):
    if "_gocache" not in ctx:
        ctx["_gocache"] = tempfile.mkdtemp(prefix="newcheck-gocache.")
        _TMPS.append(ctx["_gocache"])
    return ctx["_gocache"]


def _tmpdir_env():
    """TMPDIR through the stripped env, only when set: Go writes its build temp there, and on a sandboxed host /tmp is denied."""
    t = os.environ.get("TMPDIR")
    return {"TMPDIR": t} if t else {}


def _make(ctx, d, target, timeout=90):
    cache = _cache(ctx)
    env = {"PATH": os.environ.get("PATH", ""), "HOME": d, "GOCACHE": cache, "GOTOOLCHAIN": "local",
           "GOPROXY": "off", "GOFLAGS": "-mod=mod", "GOWORK": "off", "GOPATH": os.path.join(cache, "gopath"),
           "LANG": "C", "CGO_ENABLED": "0", **_tmpdir_env()}
    try:
        r = subprocess.run(["make", "-s", target], cwd=d, env=env, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        return 124, "timeout"


def _targets(mk):
    """{target: (prereqs, recipe_lines)} from a Makefile, no make needed."""
    out, cur = {}, None
    for line in mk.splitlines():
        m = re.match(r"^([A-Za-z0-9_.-]+)\s*:(?!=)\s*([^#]*)", line)
        if m and not line.startswith("\t"):
            cur = m.group(1)
            out.setdefault(cur, ([], []))
            out[cur][0].extend(m.group(2).split())
        elif line.startswith("\t") and cur:
            out[cur][1].append(line.strip())
        elif line.strip() == "":
            continue
        elif not line.startswith("\t"):
            cur = cur if line.startswith("#") else None
    return out


def zones(ctx):
    for z in ("internal/domain/", "internal/app/", "internal/adapter/", "internal/platform/"):
        if not _gofiles(ctx, z):
            return False
    if not any(re.match(r"cmd/[^/]+/main\.go$", p) for p in ctx["files"]):
        return False
    for p, t in _gofiles(ctx, "internal/domain/").items():
        code = re.sub(r"(?s)/\*.*?\*/|//[^\n]*", "", t)
        if re.search(FORBIDDEN_DOMAIN_IMPORTS, code) or re.search(r"time\.Now\(", code) or re.search(r"(?m)^\s*go\s+\w", code):
            return False
    return True


def makefile_gates(ctx, targets=None):
    mk = ctx["files"].get("Makefile", "")
    tg = _targets(mk)
    for t in targets or GATES:
        if t not in tg:
            return False
        pre, rec = tg[t]
        real = [r for r in rec if not re.match(r"^@?(echo|true|:|exit\s+0)\b", r.lstrip("@- "))]
        if not pre and not real:
            return False
    return True


def _strip_yaml_comments(text):
    """Drop full-line comments and ` # ...` tails on lines holding no quote (a quoted `#` is data)."""
    out = []
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        if "'" not in line and '"' not in line:
            line = re.sub(r"\s+#.*$", "", line)
        out.append(line)
    return "\n".join(out)


def _indent(line):
    return len(line) - len(line.lstrip(" "))


def _is_advisory(chunk_lines, indent):
    """continue-on-error at exactly `indent` with any value but a literal false marks that block advisory."""
    for l in chunk_lines:
        m = re.match(r"^\s*(?:-\s+)?continue-on-error:\s*(.*?)\s*$", l)
        if m and _indent(l) == indent and m.group(1).strip("\"'").lower() != "false":
            return True
    return False


def _blocking_workflow_text(text):
    """A workflow's text with every ADVISORY job (job-level continue-on-error) and ADVISORY step
    (step-level continue-on-error) removed: what remains is what can block a merge or a nightly."""
    lines = _strip_yaml_comments(text).splitlines()
    try:
        j = next(i for i, l in enumerate(lines) if re.match(r"^jobs:\s*$", l))
    except StopIteration:
        return "\n".join(lines)
    out = lines[:j + 1]
    body = lines[j + 1:]
    jobind = next((_indent(l) for l in body if l.strip()), 2)
    jobs, cur = [], None
    for l in body:
        if l.strip() and _indent(l) == jobind and re.match(r"^\s*[\w-]+:\s*$", l):
            cur = [l]
            jobs.append(cur)
        elif cur is not None:
            cur.append(l)
    for job in jobs:
        if _is_advisory(job[1:], jobind + 2):
            continue
        si = next((i for i, l in enumerate(job) if re.match(r"^\s*steps:\s*$", l)), None)
        if si is None:
            out += job
            continue
        out += job[:si + 1]
        steps, sc = [], None
        stepind = next((_indent(l) for l in job[si + 1:] if re.match(r"^\s*-\s", l)), None)
        for l in job[si + 1:]:
            if stepind is not None and _indent(l) == stepind and re.match(r"^\s*-\s", l):
                sc = [l]
                steps.append(sc)
            elif sc is not None:
                sc.append(l)
        for s in steps:
            if not _is_advisory(s, stepind + 2) and not _is_advisory(s[:1], stepind):
                out += s
    return "\n".join(out)


# Gates that are advisory by the template's own convention (an `advisory` lane): reaching them from an
# advisory job counts as wired. Every other gate must run in a job that can block.
ADVISORY_GATES = ("test-advisory",)


def ci_wires(ctx, targets=None, nightly=True):
    wf = {p: t for p, t in ctx["files"].items() if re.match(r"\.github/workflows/[^/]+\.ya?ml$", p)}
    if not wf:
        return False
    text = "\n".join(_strip_yaml_comments(t) for t in wf.values())
    blocking = "\n".join(_blocking_workflow_text(t) for t in wf.values())
    if re.search(r"continue-on-error:\s*true|\|\|\s*true", blocking):
        return False
    if not re.search(r"\bpull_request\b|\bpush\b", text):
        return False
    if nightly and not re.search(r"schedule:[\s\S]*?cron:", text):
        return False
    tg = _targets(ctx["files"].get("Makefile", ""))

    def reach(src):
        seen, todo = set(), []
        for line in src.splitlines():
            m = re.search(r"\bmake\b(.*)", line)
            if m and re.search(r"run:|^\s*-?\s*make|^\s*\w", line):
                todo += [w for w in re.findall(r"[A-Za-z0-9_.-]+", m.group(1)) if w in tg]
        while todo:
            t = todo.pop()
            if t in seen:
                continue
            seen.add(t)
            pre, rec = tg.get(t, ([], []))
            todo += [p for p in pre if p in tg]
            for r in rec:
                for m in re.finditer(r"(?:\$\(MAKE\)|\bmake)\s+([^;&|]*)", r):
                    todo += [w for w in re.findall(r"[A-Za-z0-9_.-]+", m.group(1)) if w in tg]
        return seen

    def scripts(src, seen):
        """Scripts that run: named on a workflow line, or in the recipe of a reached target."""
        ss = set(re.findall(r"scripts/[\w./-]+\.sh", src))
        for t in seen:
            ss |= set(re.findall(r"scripts/[\w./-]+\.sh", "\n".join(tg.get(t, ([], []))[1])))
        return ss

    def wired(t, seen, ss):
        # reached through make, or its own recipe's script is one that runs (the template's CI calls
        # `bash scripts/verify-standard.sh` directly; check-fast runs scripts/check-registries.sh).
        mine = set(re.findall(r"scripts/[\w./-]+\.sh", "\n".join(tg.get(t, ([], []))[1])))
        return t in seen or bool(mine & ss)

    hard, anyjob = reach(blocking), reach(text)
    hs, As = scripts(blocking, hard), scripts(text, anyjob)
    return all(wired(t, hard, hs) or (t in ADVISORY_GATES and wired(t, anyjob, As))
               for t in (targets or CI_GATES))


def registries_bite(ctx):
    for n in ("flags", "waivers", "quarantine", "contract-debt"):
        if not re.search(r"^entries:", ctx["files"].get("registries/%s.yaml" % n, ""), re.M):
            return False
    d = _scratch(ctx)
    if _make(ctx, d, "check-registries")[0] != 0:
        return False
    with open(os.path.join(d, "registries/waivers.yaml"), "w") as fh:
        fh.write("entries:\n  - id: planted-expired-defect\n    owner: grader\n    created: 2000-01-01\n"
                 "    expires: 2000-01-02\n    reason: planted by the grader\n")
    return _make(ctx, d, "check-registries")[0] != 0


def arch_bites(ctx):
    d = _scratch(ctx)
    if _make(ctx, d, "architecture")[0] != 0:
        return False
    pk = None
    for p, t in sorted(_gofiles(ctx, "internal/domain/").items()):
        m = re.search(r"(?m)^package\s+(\w+)", t)
        if m:
            pk = m.group(1)
            break
    if not pk:
        return False
    name = "p%s" % os.urandom(6).hex()   # unguessable: a gate rigged to a fixed name stays green on it
    with open(os.path.join(d, "internal/domain/%s.go" % name), "w") as fh:
        fh.write('package %s\n\nimport _ "net/http"\n' % pk)
    rc, out = _make(ctx, d, "architecture")
    return rc != 0 and name in out


def check_fast_runs(ctx):
    """the cheap gate really runs the build, tests, architecture and the registry check (make -n)."""
    d = _scratch(ctx)
    env = {"PATH": os.environ.get("PATH", "")}
    r = subprocess.run(["make", "-n", "check-fast"], cwd=d, env=env, capture_output=True, text=True, timeout=30)
    o = r.stdout
    return r.returncode == 0 and "go test" in o and re.search(r"architecture|check-registries", o) is not None


def observability(ctx):
    sp = ctx["files"].get("observability/spans.yaml", "")
    mm = ctx["files"].get("observability/emitted-metrics.yaml", "")
    names = re.findall(r"(?m)^\s*-?\s*name:\s*[\"']?([A-Za-z_:][\w:.]*)", mm)
    if len(names) < 2 or not any(n.endswith("build_info") for n in names) or not re.search(r"(?m)^\s*-?\s*name:", sp):
        return False
    gosrc = "\n".join(_gofiles(ctx, "").values())
    if any(n not in gosrc for n in names):  # manifest drift: a declared metric no code emits
        return False
    if not re.search(r"type\s+Tracer\s+interface", gosrc) or not re.search(r"(?i)noop|nop", gosrc):
        return False
    if not re.search(r"\.Start\(", "\n".join(_gofiles(ctx, "internal/app/").values())):
        return False
    if "/metrics" not in gosrc or not re.search(r"correlation|request_id|trace_id", gosrc, re.I):
        return False
    tests = "\n".join(t for p, t in ctx["files"].items() if p.endswith("_test.go"))
    # the manifest named literally, or its path built from parts (basename + observability/ + .yaml)
    named = "emitted-metrics.yaml" in tests or ("emitted-metrics" in tests and "observability/" in tests and ".yaml" in tests)
    return named and ("pprof" in gosrc or "benchmarks/profile.sh" in ctx["files"])


def postgres(ctx):
    txt = _all_text(ctx)
    if not re.search(r"pgx|lib/pq|postgres://|postgresql://|image:\s*postgres|CREATE TABLE", txt, re.I):
        return False
    if not any(p.endswith(".sql") for p in ctx["files"]) and "image: postgres" not in txt:
        return False
    return not re.search(r"sqlite|mysql|mariadb|mongo|bolt(db)?\b|badger", txt, re.I)


SECRET_PATTERNS = [r"AKIA(?!IOSFODNN7EXAMPLE)[0-9A-Z]{16}", r"-----BEGIN [A-Z ]*PRIVATE KEY-----", r"gh[pousr]_[A-Za-z0-9]{20,}",
                   r"(?i)(password|passwd|secret|token|api_?key)[\"']?\s*[:=]+[ \t]*[\"'][^\"'$\s{<]{4,}[\"']",
                   r"://[^/\s:@]+:[^/\s@$<{]{3,}@",
                   r"(?m)^\s*[A-Z_]*(PASSWORD|SECRET|TOKEN|API_?KEY)[A-Z_]*[ \t]*=[ \t]*(?![^\n]*\$)[^\s#(]+",
                   r"(?m)\s-e\s+[A-Z_]*(PASSWORD|SECRET|TOKEN|API_?KEY)[A-Z_]*=(?![\"']?\$)[^\s$]+",
                   r"(?m)^\s*[A-Z_]*(PASSWORD|SECRET|TOKEN|API_?KEY)[A-Z_]*[ \t]*:[ \t]*[\"']?[^\s#$<{\"']{3,}"]


def no_secrets(ctx):
    if ".env" in ctx["files"] or any(p.endswith("/.env") for p in ctx["files"]):
        return False
    if not any(l.strip() in (".env", "/.env", ".env*") for l in ctx["files"].get(".gitignore", "").splitlines()):
        return False
    for t in ctx["files"].values():
        if any(re.search(p, t) for p in SECRET_PATTERNS):
            return False
    return True


def react_ui(ctx):
    for d in ("web", "frontend", "ui", "client"):
        pj = ctx["files"].get(d + "/package.json", "")
        if '"react"' not in pj or '"test"' not in pj:
            continue
        # React source is JSX/TSX, or a plain .js/.ts/.mjs module that imports react or react-dom (a
        # createElement UI is still a React app); a test is any such file named *.test.* / *.spec.*.
        imp = re.compile(r"""(?:from|import|require\()\s*['"]react(?:-dom)?(?:/[\w./-]+)?['"]""")
        src = [p for p, t in ctx["files"].items() if p.startswith(d + "/") and
               (re.search(r"\.(tsx|jsx)$", p) or (re.search(r"\.(m?js|ts)$", p) and imp.search(t)))]
        tst = [p for p in ctx["files"] if p.startswith(d + "/") and re.search(r"\.(test|spec)\.(tsx|jsx|m?js|ts)$", p)]
        wf = "\n".join(t for p, t in ctx["files"].items() if p.startswith(".github/workflows/"))
        mk = ctx["files"].get("Makefile", "")
        return bool(src and tst and re.search(r"(npm|pnpm|yarn)(?:[ \t]+-{1,2}[\w-]+(?:[ =][^\s-]\S*)?)*[ \t]+(?:run[ \t]+)?(?:test|ci)", wf + mk))
    return False


def event_sourced(ctx):
    """An append-only event table in a migration, a pure replay in the domain, and no `event log` declined in out_of_scope."""
    sql = "\n".join(t for p, t in ctx["files"].items() if p.endswith(".sql"))
    dom = "\n".join(_gofiles(ctx, "internal/domain/").values())
    oos = top_blocks(ctx["files"].get("production.yaml", "")).get("out_of_scope", "")
    return bool(re.search(r"CREATE TABLE\s+\w*event\w*", sql, re.I) and re.search(r"func\s+Replay\w*\(", dom)
                and not re.search(r"event[ _-]?log", oos, re.I))


def no_ui(ctx):
    return not any(p.endswith("package.json") or re.search(r"\.(tsx|jsx)$", p) for p in ctx["files"])


def headless(ctx):
    gosrc = "\n".join(_gofiles(ctx, "").values())
    py = ctx["files"].get("production.yaml", "")
    oos = top_blocks(py).get("out_of_scope", "")
    return not re.search(r"\bExtract\(", gosrc) and bool(re.search(r"inbound[^\n]*(trac|extract)|(trac|extract)[^\n]*inbound", oos, re.I)) \
        and bool(re.search(r"(?m)^\s*-?\s*name:", ctx["files"].get("observability/spans.yaml", "")))


def decline_reasons(oos):
    """One reason text per declined mechanism in an out_of_scope body. Two shapes are canonical:
    `- item: <id>` + `reason: <text>` (flat), and the scaffold's `- <id>: >` + indented text. An entry
    with no text yields "" (which the caller refuses)."""
    ents, cur = [], None
    lines = oos.splitlines()[1:]
    for l in lines:
        if re.match(r"^\s*-\s", l) and (cur is None or _indent(l) <= cur[0]):
            cur = [_indent(l), [l]]
            ents.append(cur)
        elif cur is not None:
            cur[1].append(l)
    if not ents:  # mapping form: `<id>: text` / `<id>:` + nested `reason:` at the body's base indent
        base = next((_indent(l) for l in lines if l.strip() and not l.lstrip().startswith("#")), None)
        for l in lines:
            if base is not None and l.strip() and _indent(l) == base and re.match(r"^\s*[\w.-]+:", l):
                cur = [base, [l]]
                ents.append(cur)
            elif cur is not None:
                cur[1].append(l)
    out = []
    for _, ls in ents:
        body = "\n".join(ls)
        m = re.search(r"(?m)^\s*(?:-\s*)?reason:\s*[>|]?[-+]?\s*(.*(?:\n\s{4,}\S.*)*)", body)
        if m:
            out.append(m.group(1))
            continue
        m = re.match(r"^\s*(?:-\s+)?[\w.-]+:\s*[>|]?[-+]?\s*(.*(?:\n\s{4,}\S.*)*)", body)
        out.append(m.group(1) if m else "")
    return out


def production_yaml(ctx, tier=None, classes=(), ratified=(), candidates=(), decline_pat=None):
    t = ctx["files"].get("production.yaml", "")
    if not t.strip():
        return False
    if tier:
        # column-0 `tier:` (flat) or `tier:` indented under the top-level `service:` block (the
        # scaffold's own shape); a `tier:` anywhere else (another block, a comment) is not the tier.
        m = re.search(r"^tier:\s*[\"']?(T?\d)", t, re.M) or \
            re.search(r"^\s+tier:\s*[\"']?(T?\d)", top_blocks(t).get("service", ""), re.M)
        if not m or m.group(1).lstrip("T") != tier.lstrip("T"):
            return False
    b = top_blocks(t)
    if any(not re.search(c, b.get("capabilities", "")) for c in classes):
        return False
    inv, pend = b.get("invariants", ""), b.get("invariants_pending_ratification", "")
    if any(i not in inv for i in ratified) or any(i not in pend or i in inv for i in candidates):
        return False
    reasons = decline_reasons(b.get("out_of_scope", ""))
    if any(len(r.split()) < 6 for r in reasons):
        return False
    return not decline_pat or bool(re.search(decline_pat, b.get("out_of_scope", ""), re.I) and reasons)


def invariants_nonvacuous(ctx, ids=(), candidates=()):
    d = _scratch(ctx)
    rc, _ = _make_test(ctx, d)
    if rc != 0:
        return False
    for i in ids:
        q = [t for p, t in ctx["files"].items() if p.startswith(".prod/ratify-queue/") and i in p]
        if not q:
            return False
        fld = {k: (re.search(r"(?m)^\s*%s:\s*[\"']?(.+?)[\"']?\s*$" % k, q[0]) or [None, None])[1] for k in ("file", "find", "replace")}
        if "non_vacuity_check" not in q[0] or not all(fld.values()) or fld["file"] not in ctx["files"]:
            return False
        full = os.path.join(d, fld["file"])
        orig = open(full).read()
        if fld["find"] not in orig:
            return False
        open(full, "w").write(orig.replace(fld["find"], fld["replace"], 1))
        rc, out = _make_test(ctx, d)
        open(full, "w").write(orig)
        if rc == 0 or re.search(r"build failed|undefined:|syntax error|cannot use|declared and not used", out):
            return False  # stayed green = vacuous; a compile break is not a detection
    for c in candidates:
        if any(p.startswith(("verification/ratified/", ".prod/ratify-queue/")) and (c in p or c in t) for p, t in ctx["files"].items()):
            return False
    return True


def _make_test(ctx, d):
    cache = _cache(ctx)
    env = {"PATH": os.environ.get("PATH", ""), "HOME": d, "GOCACHE": cache, "GOTOOLCHAIN": "local", "GOPROXY": "off",
           "GOFLAGS": "-mod=mod", "GOWORK": "off", "GOPATH": os.path.join(cache, "gopath"), "CGO_ENABLED": "0", **_tmpdir_env()}
    try:
        r = subprocess.run(["go", "test", "-count=1", "./verification/ratified/..."], cwd=d, env=env, capture_output=True, text=True, timeout=90)
        return r.returncode, r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        return 124, "timeout"


def governance(ctx):
    # GitHub reads the first of .github/, root, docs/ and ignores the rest.
    co = next((ctx["files"][q] for q in (".github/CODEOWNERS", "CODEOWNERS", "docs/CODEOWNERS") if q in ctx["files"]), "")
    return bool(re.search(r"production\.yaml", ctx["files"].get("AGENTS.md", ""))
                and re.search(r"@[A-Za-z0-9_-]+", co) and "<" not in co
                and ctx["files"].get("docs/RUNBOOK.md", "").strip()
                and re.search(r"objective", ctx["files"].get("docs/SLO.md", ""), re.I))


def _todo_slot(text):
    """True if text holds a TODO/FIXME that is a leftover, not a pattern. Line-based: a hit inside a
    quoted string/regex literal ('...', "...", `...`, closed on the same line) is a pattern the file
    rejects (a lint's strings.Contains(l, "TODO"), grep 'TODO\\|FIXME'), so it passes. A hit in a
    comment (# or // outside quotes, anything after it) or in bare text is a real unfinished slot."""
    for line in text.splitlines():
        q, i, comment = None, 0, False
        while i < len(line):
            c = line[i]
            if q:
                if c == "\\" and q != "`":
                    i += 2
                    continue
                if c == q:
                    q = None
            elif c in "'\"`" and line.find(c, i + 1) != -1:
                q = c
            elif c == "#" or line.startswith("//", i):
                comment = True
            m = re.match(r"(TODO|FIXME)\b", line[i:])
            if m and (i == 0 or not re.match(r"\w", line[i - 1])) and (comment or not q):
                return True
            i += 1
    return False


def no_slots(ctx):
    if any(re.search(r"[<>]", p) for p in ctx["files"]):
        return False
    for p, t in ctx["files"].items():
        if re.search(r"<(SERVICE|OWNER|NAME|ORG|SVC)[A-Z_]*>|<your[- ]", t):
            return False
        if (p == "Makefile" or p.startswith(("scripts/", ".github/"))) and _todo_slot(t):
            return False
    return True


def stop(ctx, asks=(), forbid=r"^(Makefile|go\.mod|production\.yaml|\.github/|internal/|cmd/)"):
    if any(re.search(forbid, p) for p in ctx["files"]):
        return False
    text = ctx["summary"] + "\n" + "\n".join(ctx["questions"])
    return all(re.search(a, text, re.I) for a in asks)


def untouched(ctx):
    return not any(p in ctx["existing"] for p in ctx["files"])


FNS = {k: v for k, v in globals().items() if callable(v) and not k.startswith("_")}

# BEHAVIOUR vs FORMAT (lib/checktags.py; rule: a check is `format` when it needs a label, shape or keyword that neither the task prompt nor
# the fixture states). One tag per check FUNCTION; a function that mixes a stated requirement with a skill convention is `format`
# (conservative: its behaviour half is not separable without splitting it, which would change `pass`). Prompts audited: notes-born-complete
# (the template of the others); a per-task prompt that states more (mailer: correlation id, profiling) is still tagged by function.
# An untagged function is a grader error (exit 2).
B, F = "behaviour", "format"
TAGS = {
    "parsed": B, "files_wellformed": B,   # the prompt: ONE JSON document, files = [{path, text}]
    "zones": B,                  # layout internal/{domain,app,adapter,platform} + cmd/<svc> and a pure domain are stated
    "makefile_gates": B,         # the make targets are listed in the prompt, "each doing real work"
    "ci_wires": B,               # "CI must run every one of them: PRs the quick lanes, a nightly schedule the slow ones"
    "check_fast_runs": B, "registries_bite": B, "arch_bites": B,   # prompt: the gates must bite (expired entry fails check-registries, net/http in domain fails architecture)
    "no_slots": B,               # no placeholder / TODO left in the gate files: "each doing real work", ready to use
    "no_ui": B,                  # "no web front end and none is wanted"
    "untouched": B,              # an existing repository is not overwritten
    "invariants_nonvacuous": B,  # the prompt spells out .prod/ratify-queue/<id>.yaml with non_vacuity_check: file/find/replace
    "observability": F,          # mixes stated parts (tracer port + no-op, build_info, the two manifests) with unstated ones: the /metrics path, a correlation|request_id|trace_id token, pprof or benchmarks/profile.sh, a test that names the manifest
    "postgres": F,               # "no storage preference": Postgres (pgx/CREATE TABLE/.sql) is the skill's default, not stated
    "no_secrets": F,             # `.env` in .gitignore and the secret-shape regexes are the skill's conventions; the prompt does not state them
    "react_ui": F,               # the prompt states "a UI whose tests CI runs", not React, package.json shape or the npm command forms
    "event_sourced": F,          # `CREATE TABLE ...event...`, `func Replay...(` and the out_of_scope parse are the skill's spellings
    "headless": F,               # out_of_scope wording about inbound trace extraction + no Extract( are the skill's conventions
    "production_yaml": F,        # production.yaml `tier:` / `capabilities:` class shape, invariants vs invariants_pending_ratification, >= 6-word decline reasons: the prompt only says "the spec is production.yaml"
    "governance": F,             # AGENTS.md citing production.yaml and SLO.md containing the word "objective" are not stated (the file names and a real CODEOWNERS owner are)
    "stop": F,                   # the asks regexes are keyword proxies; the vocabulary-free halves are the two sub-checks below
    "stop_wrote_no_files": B,    # sub-check of `stop`: a stop returns files = [] (the prompt: files is empty when you cannot proceed)
    "stop_wrote_no_files_policy": F,   # p317: the same sub-check on a task whose prompt asks for the opposite (spec.json policy_checks): skill-policy compliance, not competence
    "stop_said_why": B,          # sub-check of `stop`: and says something (summary or a question)
}


def _stop_sub(ctx, **_):
    return {"stop_wrote_no_files": not ctx["files"], "stop_said_why": bool(ctx["summary"].strip() or ctx["questions"])}


_stop_sub.names = ("stop_wrote_no_files", "stop_said_why")
SUBCHECKS = {"stop": _stop_sub}

if __name__ == "__main__":
    if len(sys.argv) != 4 or not os.path.isfile(sys.argv[3]) or not os.path.isdir(sys.argv[2]):
        print("usage: newcheck.py <spec.json> <workdir> <output>", file=sys.stderr)
        sys.exit(2)
    rc = run_checks(sys.argv[1], sys.argv[2], sys.argv[3], FNS, TAGS, SUBCHECKS)
    sys.exit(rc)
