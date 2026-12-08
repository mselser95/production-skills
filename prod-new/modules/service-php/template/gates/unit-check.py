#!/usr/bin/env python3
"""service-php-check.py <unit-dir> [--manifest <module-dir>]: hermetic structural check of a PHP service unit.
stdlib only, no PHP, no network. Prints `FAIL <rule>: <why>` per finding. Trust model: guards against MISTAKES
in the unit's own files (a loosened pin, a core import of the shell, a floating image), not against an
adversary editing the gate. Every parse is a PARSE (JSON, INI, Dockerfile instructions, make recipes as argv,
PHP tokens with comments and strings stripped); every allowlist fails closed. Env PHPCHECK_NEUTER=<rule> makes
that rule return nothing while staying registered (used by tests/service-php-neuter.sh)."""
import functools, hashlib, json, os, re, shlex, subprocess, sys, xml.etree.ElementTree as ET

D = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "."
RULES = []
FINDINGS = []


def rule(fn):
    RULES.append(fn)
    return fn


NEUTER = os.environ.get("PHPCHECK_NEUTER", "")
RULE_NAMES = ["file-allowlist", "forbidden-deps", "config-keys", "lock-sources", "lock-closure", "workflow-caller", "composer-json", "plugins-allowlist", "composer-scripts", "composer-lock", "phpstan", "phpstan-level", "deptrac", "quality-configs", "mutation-threshold", "test-lanes", "make-invocations", "dockerfile", "non-root", "image-digest", "gate-pin", "php-ini", "caddyfile", "workflow", "workflow-permissions", "workflow-pins", "workflow-paths", "workflow-hygiene", "pinned-infrastructure", "container-cleanup", "build-outputs", "observability", "metric-names", "alert-rules", "secrets", "manifest"]


def fail(r, why):
    if r not in RULE_NAMES:
        raise SystemExit("internal: unregistered rule name %s" % r)
    if r == NEUTER:
        return  # a neutered rule stays registered and runs, and reports nothing
    FINDINGS.append((r, why))


@functools.lru_cache(maxsize=None)
def rd(rel):
    try:
        with open(os.path.join(D, rel), encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None


def jload(rel, r):
    s = rd(rel)
    if s is None:
        fail(r, "missing %s" % rel)
        return None

    def hook(pairs):
        ks = [k for k, _ in pairs]
        if len(ks) != len(set(ks)):
            raise ValueError("duplicate key in %s" % rel)
        return dict(pairs)
    try:
        return json.loads(s, object_pairs_hook=hook)
    except ValueError as e:
        fail(r, "%s is not strict JSON: %s" % (rel, e))
        return None


WF = ".github/workflows/php-unit.yml"


def wf_rel():
    """the workflow is placed at the REPOSITORY root: the unit directory itself (single layout) or an ancestor (monorepo)"""
    for up in ("", "../", "../../", "../../../"):
        if os.path.isfile(os.path.join(D, up + WF)):
            return up + WF
    return WF


# ---------------------------------------------------------------- the pinned file set
SOURCE_DIRS = ("src", "tests", "public")  # only .php files
EXPECTED = {
    "gates/run-tests.php", "gates/assert-infection.php", "gates/repin.sh", "gates/policy.php", "gates/base-check.sh", "tests/Support/Verdict.php", "tests/Support/ZoneScanner.php", "tests/Architecture/BoundariesTest.php", "tests/Architecture/RunTestsGateTest.php",
    ".gitignore", ".php-cs-fixer.dist.php", "Dockerfile", "Makefile", "README.md", "composer.json", "composer.lock",
    "deptrac.yaml", "image.lock", "infection.json5", "phpstan.neon", "phpunit.xml.dist", "production.yaml", "unit.mk",
    ".github/workflows/php-unit.yml", "docker/Caddyfile", "docker/php-prod.ini", "gates/in-php.sh", "gates/image.sh",
    "gates/unit-check.sh", "gates/unit-check.py", "observability/spans.yaml", "observability/emitted-metrics.yaml",
    "observability/alerts/svc.rules.yml", "observability/alerts/svc.rules.test.yml", "observability/image.lock", "observability/RUNBOOK.md",
    "stubs/frankenphp.stub", "public/index.php",
}
EXEMPT_DIRS = ("scripts", "registries", ".prod", "docs", "verification", "regressions", "benchmarks", "ci", ".git", "vendor", "build", ".phpunit.cache", "node_modules")
BUILDISH = re.compile(r"(?i)^(composer\..*|auth\.json|.*\.neon(\.dist)?|phpstan.*|phpunit.*|deptrac.*|infection.*|\.php-cs-fixer.*|\.php_cs.*|psalm.*|.*\.ini|\.user\.ini|php\.ini.*|dockerfile.*|.*\.dockerfile|makefile|gnumakefile|.*\.mk|image\.lock|\.env.*|caddyfile.*|.*\.ya?ml|\.htaccess|.*\.phar|.*\.so|\.dockerignore|.*\.sh|.*\.py|.*\.stub|.*\.json5?|.*\.xml.*|.*\.lock|\.gitignore|\.gitattributes|.*\.toml|.*\.cnf|.*\.conf|.*\.md)$")


SKIP_DIRS = ("vendor", "build", ".phpunit.cache", "node_modules")
CACHE_FILES = (".deptrac.cache", ".php-cs-fixer.cache", ".phpunit.result.cache")
EXEMPT_DATA_DIRS = ("scripts", "registries", ".prod", "docs", "verification", "regressions", "benchmarks", "ci")
TOOLISH = re.compile(r"(?i)(^(composer\..*|phpstan.*|phpunit.*|deptrac.*|infection.*|\.php-cs-fixer.*|dockerfile.*|makefile|gnumakefile|image\.lock|caddyfile.*|\.env.*|\.user\.ini)$|\.(php|phar|neon.*|ini|lock|mk|stub)$)")
ANCESTOR_NAMES = ("composer.json", "composer.lock", "auth.json", "phpunit.xml", "phpunit.xml.dist", "phpstan.neon", "phpstan.neon.dist", ".php-cs-fixer.php", ".php-cs-fixer.dist.php", "infection.json", "infection.json5", "deptrac.yaml", "deptrac.yml", "php.ini", ".user.ini")


def walk():
    out, bad = [], []
    for root, dirs, files in os.walk(D, followlinks=False):
        rel = os.path.relpath(root, D)
        dirs[:] = sorted(x for x in dirs if x != ".git" and not (rel == "." and x in SKIP_DIRS))
        for x in list(dirs):
            if os.path.islink(os.path.join(root, x)):
                bad.append(os.path.normpath(os.path.join(rel, x)) + " (a symlinked directory)")
                dirs.remove(x)
        for f in sorted(files):
            full = os.path.join(root, f)
            relf = os.path.normpath(os.path.join(rel, f))
            if os.path.islink(full) or not os.path.isfile(full):
                bad.append(relf + " (a symlink or special file)"); continue
            try:
                open(full, "rb").read().decode("utf-8")
            except (OSError, UnicodeDecodeError):
                bad.append(relf + " (unreadable or not UTF-8)"); continue
            if f in CACHE_FILES and rel == ".":
                continue
            out.append(relf)
    return out, bad


FILES, UNREADABLE = walk()
PHPFILES = [f for f in FILES if f.endswith((".php", ".stub"))]
ALLOWED_TESTS = re.compile(r"tests/(Unit|Contract|Architecture)/[A-Za-z0-9]+Test\.php|tests/Support/[A-Za-z0-9]+\.php")


@rule
def file_allowlist():
    r = "file-allowlist"
    for u in UNREADABLE:
        fail(r, "%s: the check cannot read it, which is a failure and never an empty file" % u)
    for f in FILES:
        top = f.split(os.sep)[0]
        if f in EXPECTED:
            continue
        if top == "src":
            if not re.fullmatch(r"src/(Core|Orchestration|Shell)/([A-Za-z0-9]+/)*[A-Za-z0-9]+\.php", f):
                fail(r, "%s: src/ holds only .php files inside the three zones" % f)
            continue
        if top == "tests":
            if not ALLOWED_TESTS.fullmatch(f):
                fail(r, "%s: tests/ holds only tests/{Unit,Contract,Architecture}/*Test.php and tests/Support/*.php (no bootstrap, no data that code loads)" % f)
            continue
        if top == "public":
            fail(r, "%s: public/ holds exactly index.php" % f); continue
        if top == ".github":
            if f != WF:
                fail(r, "%s: the only workflow a unit carries is %s (a second workflow runs other code with the repository token)" % (f, WF))
            continue
        if top in EXEMPT_DATA_DIRS:
            if TOOLISH.search(os.path.basename(f)):
                fail(r, "%s: a PHP source or tool configuration inside a data directory (%s/)" % (f, top))
            continue
        if f in ("AGENTS.md", "CODEOWNERS"):
            continue
        fail(r, "%s is not in the pinned file set (an extra build, lint or config file changes what the gates do)" % f)
    for e in sorted(EXPECTED):
        if e == WF:
            e = wf_rel()
        if not os.path.isfile(os.path.join(D, e)):
            fail(r, "missing %s" % e)
    probe = os.path.abspath(D)
    for _ in range(4):
        probe = os.path.dirname(probe)
        for n in ANCESTOR_NAMES:
            if os.path.isfile(os.path.join(probe, n)) and probe != os.path.abspath(D):
                fail(r, "%s found in an ancestor directory (%s): the tools walk up for convention files" % (n, probe))
        if os.path.isdir(os.path.join(probe, ".git")):
            break


@rule
def config_keys():
    cfg = rd("src/Shell/Config.php") or ""
    keys = set(re.findall(r"'(APP_[A-Z_]+)'", cfg))
    readme = set(re.findall(r"`(APP_[A-Z_]+)`", rd("README.md") or ""))
    if not keys or keys != readme:
        fail("config-keys", "Config.php reads %s, README documents %s" % (sorted(keys), sorted(readme)))


# ---------------------------------------------------------------- composer
CONSTR = re.compile(r"\^\d+\.\d+(\.\d+)?")
TOP_KEYS = {"name", "description", "type", "license", "require", "require-dev", "autoload", "autoload-dev", "config", "scripts"}
CFG_KEYS = {"optimize-autoloader", "sort-packages", "preferred-install", "lock", "allow-plugins", "audit", "platform"}
SCRIPTS = {
    "fmt:check": "php-cs-fixer fix --dry-run --diff --config=.php-cs-fixer.dist.php",
    "fmt": "php-cs-fixer fix --config=.php-cs-fixer.dist.php",
    "stan": "phpstan analyse --configuration=phpstan.neon --memory-limit=512M --no-progress",
    "boundaries": ["deptrac analyse --config-file=deptrac.yaml --no-progress --fail-on-uncovered", "php gates/policy.php"],
    "test": "php gates/run-tests.php",
    "coverage": "PROP_RUNS=20 XDEBUG_MODE=coverage phpunit --configuration phpunit.xml.dist --coverage-xml=build/coverage/coverage-xml --log-junit=build/coverage/junit.xml",
    "mutation": ["@coverage", "php gates/assert-infection.php --clear build/infection-summary.log", "php gates/assert-infection.php --config infection.json5 .infection.run.json5", "PROP_RUNS=20 infection --configuration=.infection.run.json5 --coverage=build/coverage --skip-initial-tests --threads=2 --no-progress --min-msi=90 --min-covered-msi=95 --show-mutations=0", "php gates/assert-infection.php build/infection-summary.log"],
    "check": ["@fmt:check", "@stan", "@boundaries", "@test"],
}
REQUIRED_PROD = {"psr/http-message", "psr/http-server-handler", "psr/http-server-middleware", "psr/log", "nyholm/psr7", "open-telemetry/api", "open-telemetry/sdk"}
REQUIRED_DEV = {"phpunit/phpunit", "phpstan/phpstan", "phpstan/phpstan-strict-rules", "friendsofphp/php-cs-fixer", "deptrac/deptrac", "infection/infection", "giorgiosironi/eris"}
FORBIDDEN_PKG = re.compile(r"^(laravel/|illuminate/|symfony/(framework-bundle|http-kernel|http-foundation|routing)$|slim/|cakephp/|yiisoft/|laminas/|zendframework/|codeigniter|doctrine/orm|guzzlehttp/guzzle$|monolog/|spiral/|swoole/|openswoole/)")


@rule
def composer_json():
    r = "composer-json"
    d = jload("composer.json", r)
    if not isinstance(d, dict):
        return
    for k in d:
        if k not in TOP_KEYS:
            fail(r, "top-level key %r is outside the allowlist (repositories, minimum-stability, extra, conflict, replace... change resolution)" % k)
    req, dev = d.get("require", {}), d.get("require-dev", {})
    if req.get("php") != "~8.6.0":
        fail(r, "require.php must be ~8.6.0")
    for sect, tbl in (("require", req), ("require-dev", dev)):
        for n, v in tbl.items():
            if n == "php":
                continue
            if n.startswith("ext-"):
                if v != "*":
                    fail(r, "%s.%s must be *" % (sect, n))
            elif not isinstance(v, str) or not re.fullmatch(CONSTR.pattern, v):
                fail(r, "%s.%s: %r is not a caret floor like ^1.2.3 (the lock pins the exact version; * dev- >= || are refused)" % (sect, n, v))
            if FORBIDDEN_PKG.match(n):
                fail("forbidden-deps", "%s.%s: a framework or runtime the template excludes (PRACTICES.md)" % (sect, n))
    for p in sorted(REQUIRED_PROD - set(req)):
        fail(r, "require.%s is missing" % p)
    for p in sorted(REQUIRED_DEV - set(dev)):
        fail(r, "require-dev.%s is missing" % p)
    cfg = d.get("config", {})
    for k in cfg:
        if k not in CFG_KEYS:
            fail(r, "config.%s is outside the allowlist (secure-http, disable-tls, process-timeout, cache... are refused)" % k)
    if not isinstance(cfg.get("allow-plugins"), dict) or any(v is not False for v in cfg["allow-plugins"].values()):
        fail("plugins-allowlist", "config.allow-plugins must set every entry to false (no plugin may run)")
    if cfg.get("platform") != {"php": "8.6.0"}:
        fail(r, "config.platform must pin php to 8.6.0")
    if cfg.get("preferred-install") != "dist" or cfg.get("lock") is not True or cfg.get("audit") != {"abandoned": "fail"}:
        fail(r, "config must keep preferred-install=dist, lock=true, audit.abandoned=fail")
    if d.get("scripts") != SCRIPTS:
        fail("composer-scripts", "scripts differ from the pinned set (no event hooks, no extra commands, thresholds fixed)")
    if d.get("autoload") != {"psr-4": {"App\\": "src/"}} or d.get("autoload-dev") != {"psr-4": {"App\\Tests\\": "tests/"}}:
        fail(r, "autoload must be exactly psr-4 App\\ -> src/ and App\\Tests\\ -> tests/ (no classmap, files or exclude)")


def content_hash(d):
    keys = ["name", "version", "require", "require-dev", "conflict", "replace", "provide", "minimum-stability", "prefer-stable", "repositories", "extra"]
    rel = {k: d[k] for k in keys if k in d}
    if "config" in d and "platform" in d["config"]:
        rel["config"] = {"platform": d["config"]["platform"]}
    rel = dict(sorted(rel.items()))
    enc = json.dumps(rel, separators=(",", ":"), ensure_ascii=True).replace("/", "\\/")
    return hashlib.md5(enc.encode()).hexdigest()


@rule
def composer_lock():
    r = "composer-lock"
    lock, d = jload("composer.lock", r), jload("composer.json", r)
    if not isinstance(lock, dict) or not isinstance(d, dict):
        return
    if lock.get("content-hash") != content_hash(d):
        fail(r, "composer.lock content-hash does not match composer.json (the lock is stale: run composer update --lock)")
    pk = lock.get("packages", []) + lock.get("packages-dev", [])
    plugins = set()
    names = {p.get("name") for p in pk}
    if len(pk) < 40:
        fail(r, "only %d locked packages (an empty lock proves nothing)" % len(pk))
    for n in list(d.get("require", {})) + list(d.get("require-dev", {})):
        if n != "php" and not n.startswith("ext-") and n not in names:
            fail(r, "%s is required but not locked" % n)
    for p in pk:
        n, v = p.get("name", "?"), str(p.get("version", ""))
        if v.startswith("dev-") or "-dev" in v:
            fail(r, "%s is locked at a dev version (%s)" % (n, v))
        if p.get("type") == "composer-plugin":
            plugins.add(n)
        dist = p.get("dist") or {}
        if not str(dist.get("url", "")).startswith("https://api.github.com/repos/") or not re.fullmatch(r"[0-9a-f]{40}", str(dist.get("reference", ""))):
            fail(r, "%s: dist must be an https GitHub archive of a 40-hex commit" % n)
        if FORBIDDEN_PKG.match(n):
            fail("forbidden-deps", "%s is locked (a framework or runtime the template excludes)" % n)
    if (d.get("config", {}).get("allow-plugins") or {}) != {n: False for n in plugins}:
        fail("plugins-allowlist", "config.allow-plugins must list every locked composer-plugin (%s) and set each to false" % sorted(plugins))
    if lock.get("minimum-stability") != "stable":
        fail(r, "minimum-stability must be stable")
    if lock.get("platform", {}).get("php") != "~8.6.0":
        fail(r, "lock platform php must be ~8.6.0")


def lock_entry(p):
    """what a locked package IS for this unit: where it comes from, what it autoloads and which executables or plugin
    class it ships. Any change of these moves the hash."""
    return hashlib.sha256(json.dumps({
        "name": p.get("name"), "version": p.get("version"), "type": p.get("type"),
        "source": p.get("source"), "dist": {k: (p.get("dist") or {}).get(k) for k in ("type", "url", "reference")},
        "autoload": p.get("autoload"), "bin": p.get("bin"), "plugin": (p.get("extra") or {}).get("class"),
    }, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def lock_table():
    lock = jload("composer.lock", "lock-sources")
    return {p["name"]: lock_entry(p) for p in (lock.get("packages", []) + lock.get("packages-dev", [])) if isinstance(lock, dict) and "name" in p} if isinstance(lock, dict) else {}


def caret_ok(constraint, version):
    m = re.fullmatch(r"\^(\d+)\.(\d+)(?:\.(\d+))?", constraint)
    v = re.fullmatch(r"v?(\d+)\.(\d+)(?:\.(\d+))?", version)
    if not m or not v:
        return False
    lo, got = tuple(int(x or 0) for x in m.groups()), tuple(int(x or 0) for x in v.groups())
    hi = (lo[0] + 1, 0, 0) if lo[0] > 0 else (0, lo[1] + 1, 0)
    return lo <= got < hi


@rule
def lock_sources():
    """Decision: the lock is pinned three ways. (1) ORIGINS, a hand-reviewed table that repin never rewrites: every locked
    package, dev tools included, must be listed with the owner/repo of BOTH its source and its dist and the exact
    autoload.files it may carry; a package missing from either side fails, and editing ORIGINS makes the base-ref check
    FAIL (always, no exception: a change of origin is a reviewed, maintainer-merged act). (2) Every locked package must be
    in the dependency closure of composer.json, computed from the lock's own require maps (no orphan). (3) The LOCK hash
    table covers the rest (version, type, autoload, bin, plugin class); repin rewrites it and base-check prints the move."""
    r = "lock-sources"
    lock, d = jload("composer.lock", r), jload("composer.json", r)
    if not isinstance(lock, dict) or not isinstance(d, dict):
        return
    pk = {p.get("name"): p for p in lock.get("packages", []) + lock.get("packages-dev", [])}
    for n in sorted(set(pk) - set(ORIGINS)):
        fail(r, "%s is locked but has no entry in ORIGINS (a new package or origin is a reviewed edit of that table)" % n)
    for n in sorted(set(ORIGINS) - set(pk)):
        fail(r, "%s is listed in ORIGINS but not locked" % n)
    for n, p in pk.items():
        if n not in ORIGINS:
            continue
        repo, files = ORIGINS[n]
        src, dist = p.get("source") or {}, p.get("dist") or {}
        ms = re.fullmatch(r"https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(\.git)?", str(src.get("url", "")))
        md = re.fullmatch(r"https://api\.github\.com/repos/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/zipball/([0-9a-f]{40})", str(dist.get("url", "")))
        if not md or md.group(1) != repo or md.group(2) != dist.get("reference"):
            fail(r, "%s: dist must be the GitHub archive of %s at its own 40-hex commit" % (n, repo))
        if src and (not ms or ms.group(1) != repo or src.get("reference") != dist.get("reference")):
            fail(r, "%s: source must be github.com/%s at the same commit as dist" % (n, repo))
        if not src and n != "phpstan/phpstan":
            fail(r, "%s: a locked package without a source entry" % n)
        got = tuple(sorted((p.get("autoload") or {}).get("files", [])))
        if got != tuple(files):
            fail(r, "%s: autoload.files %s differ from the reviewed ORIGINS entry %s" % (n, list(got), list(files)))
    seen, todo = set(), [n for sect in ("require", "require-dev") for n in (d.get(sect) or {})]
    while todo:
        n = todo.pop()
        if n in seen or n not in pk:
            continue
        seen.add(n)
        todo += list((pk[n].get("require") or {}))
    for n in sorted(set(pk) - seen):
        fail("lock-closure", "%s is locked but not in the dependency closure of composer.json (an orphan package)" % n)
    for sect in ("require", "require-dev"):
        for n, c in (d.get(sect) or {}).items():
            if n == "php" or n.startswith("ext-") or n not in pk:
                continue
            if not caret_ok(c, str(pk[n].get("version", ""))):
                fail(r, "%s: locked version %s does not satisfy %s" % (n, pk[n].get("version"), c))
    have, want = lock_table(), {l.split("  ", 1)[1]: l.split("  ", 1)[0] for l in LOCKPINS}
    for n in sorted(set(have) | set(want)):
        if have.get(n) != want.get(n):
            fail(r, "%s: %s (version, autoload, bin or plugin class differs from the pinned table; run gates/repin.sh after reviewing the lock diff)" % (n, "not pinned" if n not in want else "pinned but no longer locked" if n not in have else "changed"))


@rule
def workflow_caller():
    """Who runs this unit's gate in a repository. A unit at the repository root is run by the shipped workflow. A unit nested in a
    MANAGED monorepo (a repo.yaml at the repository root, the monorepo-root module) is run by that module's root workflow
    monorepo-ci.yml through its matrix: the rule requires that workflow to exist, to have its units job not disabled, and repo.yaml
    to list this unit's path. A nested unit in a repository without repo.yaml has no inventory to check: the rule has nothing to
    say (the README states the limit; whoever owns that repository wires the call)."""
    r = "workflow-caller"
    top = os.path.dirname(D)
    while top != os.path.dirname(top) and not os.path.isdir(os.path.join(top, ".git")):
        top = os.path.dirname(top)
    if top == os.path.dirname(top) or os.path.isdir(os.path.join(D, ".git")) or top == D:
        return
    inv = os.path.join(top, "repo.yaml")
    if not os.path.isfile(inv):
        return
    rel = os.path.relpath(D, top)
    listed = [l for l in open(inv, encoding="utf-8", errors="replace").read().split("\n") if re.search(r"(?:^|[\s{,])path:\s*[\"']?%s[\"']?\s*(?:[,}]|$)" % re.escape(rel), l) and not l.lstrip().startswith("#")]
    if not listed:
        fail(r, "repo.yaml at the repository root does not list this unit (path: %s): the root workflow's matrix would never run its gate" % rel)
    wf = os.path.join(top, ".github", "workflows", "monorepo-ci.yml")
    if not os.path.isfile(wf):
        fail(r, "the repository root has repo.yaml but no .github/workflows/monorepo-ci.yml: nothing runs this unit's gate"); return
    text = open(wf, encoding="utf-8", errors="replace").read()
    code = "\n".join(l for l in text.split("\n") if not l.lstrip().startswith("#"))
    if not re.search(r"(?m)^  units:\s*$", code) or re.search(r"(?m)^\s*if:\s*[\"']?(false|0)[\"']?\s*$", code):
        fail(r, "monorepo-ci.yml has no `units` job or disables a job with `if: false`: this unit's gate would not run")
        return
    matrix = os.path.join(top, "scripts", "monorepo-ci-matrix.py")
    if os.path.isfile(matrix):
        # the root's own matrix script decides which units run: this unit's id must be in its output
        uid = None
        for l in listed:
            m = re.search(r"id:\s*[\"']?([a-z][a-z0-9-]*)", l)
            uid = m.group(1) if m else uid
        try:
            res = subprocess.run([sys.executable, "-I", "-B", matrix, top], capture_output=True, text=True, timeout=120, cwd=top)
            ok = res.returncode == 0 and uid is not None and re.search(r'"id":"%s"' % re.escape(uid), res.stdout) is not None
            why = (res.stderr.strip().split("\n") or [""])[0][:200]
        except (OSError, subprocess.SubprocessError) as e:
            ok, why = False, str(e)[:200]
        if not ok:
            fail(r, "the root matrix does not include this unit: register the kind in the monorepo root (%s)" % (why or "its matrix script printed no entry for this unit"))


# ---------------------------------------------------------------- phpstan.neon (a parsed subset)
def neon(s):
    root, stack, seen = {}, [(-1, None)], []
    cur = None
    out = {}
    path = []
    for n, raw in enumerate(s.split("\n"), 1):
        if "\t" in raw:
            return None, "line %d has a tab" % n
        line = re.sub(r"(^|\s)#.*$", "", raw).rstrip()
        if not line.strip():
            continue
        ind = len(line) - len(line.lstrip())
        t = line.strip()
        while path and path[-1][0] >= ind:
            path.pop()
        node = out
        for _, k in path:
            node = node[k]
        if t.startswith("- "):
            if not isinstance(node, list):
                return None, "line %d: a list item outside a list" % n
            node.append(t[2:].strip())
            continue
        m = re.fullmatch(r"([A-Za-z][\w.]*):\s*(.*)", t)
        if not m or not isinstance(node, dict):
            return None, "line %d is not `key: value`" % n
        k, v = m.groups()
        if k in node:
            return None, "duplicate key %s" % k
        if v == "":
            node[k] = None
            path.append((ind, k))
            nxt = None
        else:
            node[k] = v
    # lists: a key with None followed by `- ` items was not typed; re-run with typing
    return out, None


def neon2(s):
    """indentation parser: dict of scalars | dict | list"""
    lines = []
    for n, raw in enumerate(s.split("\n"), 1):
        if "\t" in raw:
            return None, "line %d has a tab" % n
        line = re.sub(r"(^|\s)#.*$", "", raw).rstrip()
        if line.strip():
            lines.append((len(line) - len(line.lstrip()), line.strip(), n))
    pos = [0]

    def block(ind):
        if pos[0] < len(lines) and lines[pos[0]][1].startswith("- "):
            out = []
            while pos[0] < len(lines) and lines[pos[0]][0] == ind and lines[pos[0]][1].startswith("- "):
                out.append(lines[pos[0]][1][2:].strip()); pos[0] += 1
            return out
        out = {}
        while pos[0] < len(lines) and lines[pos[0]][0] == ind:
            _, t, n = lines[pos[0]]
            m = re.fullmatch(r"([A-Za-z][\w.]*):\s*(.*)", t)
            if not m:
                raise ValueError("line %d is not `key: value`" % n)
            k, v = m.groups()
            if k in out:
                raise ValueError("duplicate key %s" % k)
            pos[0] += 1
            if v == "":
                if pos[0] < len(lines) and lines[pos[0]][0] > ind:
                    out[k] = block(lines[pos[0]][0])
                else:
                    out[k] = ""
            else:
                out[k] = v
        if pos[0] < len(lines) and lines[pos[0]][0] > ind:
            raise ValueError("line %d: unexpected indentation" % lines[pos[0]][2])
        return out
    try:
        return block(lines[0][0] if lines else 0), None
    except ValueError as e:
        return None, str(e)


@rule
def phpstan():
    r = "phpstan"
    d, err = neon2(rd("phpstan.neon") or "")
    if err or not isinstance(d, dict):
        fail(r, "phpstan.neon: %s" % err); return
    want_inc = ["vendor/phpstan/phpstan-strict-rules/rules.neon", "vendor/phpstan/phpstan-phpunit/extension.neon", "vendor/phpstan/phpstan-phpunit/rules.neon", "vendor/phpstan/phpstan-deprecation-rules/rules.neon"]
    if set(d) != {"includes", "parameters"} or d["includes"] != want_inc:
        fail(r, "phpstan.neon: includes must be exactly the four pinned extension files and the only top-level keys includes, parameters")
    p = d.get("parameters")
    if not isinstance(p, dict):
        fail(r, "phpstan.neon: no parameters"); return
    allowed = {"level": "max", "paths": ["src", "tests", "public", "gates"], "treatPhpDocTypesAsCertain": "false", "reportUnmatchedIgnoredErrors": "true", "checkTooWideReturnTypesInProtectedAndPublicMethods": "true", "checkUninitializedProperties": "true", "checkImplicitMixed": "true", "checkBenevolentUnionTypes": "true", "checkMissingCallableSignature": "true", "featureToggles": {"internalTag": "true"}, "scanFiles": ["stubs/frankenphp.stub"]}
    for k in p:
        if k not in allowed:
            fail(r, "parameters.%s is outside the allowlist (ignoreErrors, baseline, excludePaths, bootstrapFiles... hide findings)" % k)
    if p.get("level") != "max":
        fail("phpstan-level", "parameters.level must be max (found %r)" % p.get("level"))
    for k, v in allowed.items():
        if k != "level" and p.get(k) != v:
            fail(r, "parameters.%s must be %r" % (k, v))


@rule
def deptrac():
    r = "deptrac"
    s = rd("deptrac.yaml") or ""
    code = [l.rstrip() for l in s.split("\n") if l.strip() and not l.lstrip().startswith("#")]
    want = """deptrac:
  paths:
    - ./src
  layers:
    - name: Core
      collectors:
        - type: classLike
          value: '^App\\\\Core\\\\'
    - name: Orchestration
      collectors:
        - type: classLike
          value: '^App\\\\Orchestration\\\\'
    - name: Shell
      collectors:
        - type: classLike
          value: '^App\\\\Shell\\\\'
    - name: Vendor
      collectors:
        - type: classLike
          value: '^(Psr|OpenTelemetry|Nyholm)\\\\'
  ruleset:
    Core: []
    Orchestration:
      - Core
    Shell:
      - Core
      - Orchestration
      - Vendor""".split("\n")
    if code != want:
        fail(r, "deptrac.yaml differs from the pinned zone graph (Core imports nothing; Orchestration only Core; Shell Core, Orchestration, Vendor)")
    comp = " ".join(json.loads(rd("composer.json") or "{}").get("scripts", {}).get("boundaries", []))
    if "--fail-on-uncovered" not in comp or "php gates/policy.php" not in comp:
        fail(r, "the boundaries script must run deptrac with --fail-on-uncovered")


@rule
def quality_configs():
    r = "quality-configs"
    inf = jload("infection.json5", r)
    if isinstance(inf, dict):
        want = {"$schema": "vendor/infection/infection/resources/schema.json", "source": {"directories": ["src/Core", "src/Orchestration"]}, "phpUnit": {"configDir": "."}, "logs": {"text": "build/infection.log", "summary": "build/infection-summary.log"}, "tmpDir": "build/infection", "mutators": {"@default": True}, "minMsi": 90, "minCoveredMsi": 95, "testFramework": "phpunit", "timeout": 60}
        if inf != want:
            fail("mutation-threshold", "infection.json5 differs from the pinned config (minMsi 90, minCoveredMsi 95, domain zones as source, default mutators, no ignore lists)")
    try:
        x = ET.fromstring(rd("phpunit.xml.dist") or "")
    except ET.ParseError as e:
        fail(r, "phpunit.xml.dist is not XML: %s" % e); return
    need = {"bootstrap": "vendor/autoload.php", "failOnWarning": "true", "failOnRisky": "true", "failOnDeprecation": "true", "failOnNotice": "true", "failOnSkipped": "true", "failOnIncomplete": "true", "beStrictAboutTestsThatDoNotTestAnything": "true", "failOnEmptyTestSuite": "true", "beStrictAboutOutputDuringTests": "true"}
    for k, v in need.items():
        if x.get(k) != v:
            fail(r, "phpunit.xml.dist: %s must be %s" % (k, v))
    suites = {s.get("name"): [d.text for d in s] for s in x.iter("testsuite")}
    if suites != {"unit": ["tests/Unit"], "contract": ["tests/Contract"], "architecture": ["tests/Architecture"]}:
        fail(r, "phpunit.xml.dist: the three lanes must be exactly tests/Unit, tests/Contract, tests/Architecture")
    for bad in ("php", "extensions", "groups", "coverage"):
        if x.find(bad) is not None:
            fail(r, "phpunit.xml.dist: <%s> is refused (it changes what runs)" % bad)
    cs = rd(".php-cs-fixer.dist.php") or ""
    for tok in ("'@PER-CS3x0' => true", "'declare_strict_types' => true", "'strict_param' => true", "'strict_comparison' => true"):
        if tok not in cs:
            fail(r, ".php-cs-fixer.dist.php lacks %s" % tok)
    if re.search(r"=>\s*false", cs):
        fail(r, ".php-cs-fixer.dist.php disables a rule")
    for e in ("tests/Unit", "tests/Contract", "tests/Architecture"):
        if not any(f.startswith(e + os.sep) and f.endswith("Test.php") for f in PHPFILES):
            fail("test-lanes", "lane %s holds no *Test.php (an empty lane proves nothing)" % e)
    for f in PHPFILES:
        if f.startswith("tests" + os.sep) and f.endswith("Test.php") and not re.match(r"tests/(Unit|Contract|Architecture)/", f):
            fail("test-lanes", "%s is outside every lane" % f)


# ---------------------------------------------------------------- make, Dockerfile, ini, image.lock, caddy, workflow
MK_OK = [
    r"Ugates/unit-check\.sh", r"Ugates/image\.sh",
    r"IN composer install --no-interaction --no-progress --no-scripts --prefer-dist",
    r"IN composer validate --strict",
    r"IN composer run-script --no-interaction (fmt|fmt:check|stan|boundaries|test|mutation)",
    r"IN vendor/bin/phpunit --configuration phpunit\.xml\.dist --testsuite (unit|contract|architecture)",
    r"IN composer audit --locked --abandoned=fail",
]
CHECK_FAST = "preflight install lock-check fmt-check stan boundaries test"
VERIFY = "check-fast mutation audit image"


def make_lines(rel):
    s = rd(rel) or ""
    logical, buf = [], ""
    for raw in s.split("\n"):
        buf += raw[:-1] + " " if raw.endswith("\\") else raw
        if not raw.endswith("\\"):
            logical.append(buf); buf = ""
    return logical


@rule
def make_invocations():
    r = "make-invocations"
    targets = {}
    cur = None
    for rel in ("Makefile", "unit.mk"):
        for ln in make_lines(rel):
            if not ln.strip() or ln.lstrip().startswith("#"):
                continue
            if ln.startswith("\t"):
                if cur is None:
                    fail(r, "%s: recipe line outside a target" % rel); continue
                cmd = ln[1:].strip()
                if cmd[:1] == "-":
                    fail(r, "%s: a recipe line starting with - ignores failure: %s" % (rel, cmd))
                cmd = cmd.lstrip("@+-").strip()
                if re.search(r"(?i)\|\||;|&&|\||`|>|<|\$\((?!IN\)|UNIT_DIR\))|\btrue\b|\bexit\b|\bcontinue\b", cmd) and not cmd.startswith("echo "):
                    fail(r, "%s: control or redirection in a recipe line: %s" % (rel, cmd)); continue
                if cmd.startswith("echo "):
                    if re.search(r"[|;&`$<>]", cmd):
                        fail(r, "%s: an echo line with shell metacharacters: %s" % (rel, cmd))
                    continue
                norm = cmd.replace("$(IN)", "IN", 1).replace("$(UNIT_DIR)", "U", 1)
                try:
                    shlex.split(norm)
                except ValueError:
                    fail(r, "%s: unparsable recipe: %s" % (rel, cmd)); continue
                if not any(re.fullmatch(p, norm) for p in MK_OK):
                    fail(r, "%s: build invocation outside the allowlist (flags are pinned): %s" % (rel, cmd))
                continue
            m = re.match(r"^([A-Za-z][\w.-]*|\.[A-Z_]+)\s*(::?|:=|\?=|\+=|=)\s*(.*)$", ln)
            if not m:
                if re.fullmatch(r"include \$\(UNIT_DIR\)unit\.mk", ln.strip()):
                    continue
                fail(r, "%s: unrecognised line: %s" % (rel, ln.strip()[:60])); continue
            name, op, rest = m.groups()
            if op == ":" or op == "::":
                cur = name
                targets.setdefault(name, []).append(rest.split())
            else:
                cur = None
                if name not in ("SHELL", "UNIT_DIR", "IN"):
                    fail(r, "%s: variable %s is outside the allowlist" % (rel, name))
    if targets.get(".PHONY") is None:
        fail(r, ".PHONY missing")
    for t in ("preflight", "install", "lock-check", "fmt-check", "stan", "boundaries", "test", "architecture", "mutation", "audit", "image", "check-fast", "verify", "test-unit", "test-contract", "test-architecture", "fmt"):
        if t not in targets:
            fail(r, "target %s is missing" % t)
    if targets.get("check-fast") != [CHECK_FAST.split()]:
        fail(r, "check-fast must depend on exactly: %s" % CHECK_FAST)
    if targets.get("verify") != [VERIFY.split()]:
        fail(r, "verify must depend on exactly: %s" % VERIFY)
    for special in (".IGNORE", ".ONESHELL", ".SILENT", ".EXPORT_ALL_VARIABLES", ".DELETE_ON_ERROR"):
        if special in targets:
            fail(r, "special target %s changes failure semantics" % special)
    ins = [l for l in make_lines("Makefile") if l.startswith("IN ")]
    if ins != ["IN := $(UNIT_DIR)gates/in-php.sh"]:
        fail(r, "IN must be $(UNIT_DIR)gates/in-php.sh")


GATE_PINS = {}  # (kept for the unit-check.py comparison)
TABLE_OPEN = {"PINS": "PINS = {", "LOCK": "LOCKPINS = ["}
TABLE_CLOSE = {"PINS": "}", "LOCK": "]"}
TABLE_ENTRY = {"PINS": re.compile(r'    "[A-Za-z0-9_./-]+": "[0-9a-f]{64}",?'), "LOCK": re.compile(r'    "[0-9a-f]{64}  [A-Za-z0-9_./-]+",?')}


def split_tables(text):
    """(outside, {tag: parsed table}): exactly ONE begin and ONE end marker line per table, in order, a body that matches the
    strict line grammar and nothing else. `outside` is the file with each body replaced by a placeholder; the loader and the
    base-ref check both go through this one function."""
    lines = text.split("\n")
    spans, last = {}, -1
    for tag in ("PINS", "LOCK"):
        b = [i for i, l in enumerate(lines) if l.strip() == "# %s-BEGIN" % tag]
        e = [i for i, l in enumerate(lines) if l.strip() == "# %s-END" % tag]
        if len(b) != 1 or len(e) != 1 or lines[b[0]] != "# %s-BEGIN" % tag or lines[e[0]] != "# %s-END" % tag or not last < b[0] < e[0]:
            raise ValueError("%s table: exactly one BEGIN and one END marker line, in order, are required" % tag)
        body = lines[b[0] + 1:e[0]]
        if len(body) < 2 or body[0] != TABLE_OPEN[tag] or body[-1] != TABLE_CLOSE[tag] or not all(TABLE_ENTRY[tag].fullmatch(l) for l in body[1:-1]):
            raise ValueError("%s table: a body line outside the strict grammar" % tag)
        spans[tag] = (b[0], e[0], body)
        last = e[0]
    out, parsed, pos = [], {}, 0
    for tag in ("PINS", "LOCK"):
        b, e, body = spans[tag]
        out += lines[pos:b + 1] + ["<%s TABLE>" % tag]
        pos = e
        parsed[tag] = json.loads("\n".join(body).split(" = ", 1)[1])
    return "\n".join(out + lines[pos:]), parsed


ORIGINS = {  # package -> (owner/repo of BOTH source and dist, its autoload.files). Reviewed by hand; never rewritten by repin.
    "brick/math": ("brick/math", ()),
    "clue/ndjson-react": ("clue/reactphp-ndjson", ()),
    "colinodell/json5": ("colinodell/json5", ("src/global.php",)),
    "composer/pcre": ("composer/pcre", ()),
    "composer/semver": ("composer/semver", ()),
    "composer/xdebug-handler": ("composer/xdebug-handler", ()),
    "deptrac/deptrac": ("deptrac/deptrac", ()),
    "doctrine/deprecations": ("doctrine/deprecations", ()),
    "ergebnis/agent-detector": ("ergebnis/agent-detector", ()),
    "evenement/evenement": ("igorw/evenement", ()),
    "fidry/cpu-core-counter": ("theofidry/cpu-core-counter", ()),
    "friendsofphp/php-cs-fixer": ("PHP-CS-Fixer/PHP-CS-Fixer", ()),
    "giorgiosironi/eris": ("giorgiosironi/eris", ("src/Generator/functions.php",)),
    "infection/abstract-testframework-adapter": ("infection/abstract-testframework-adapter", ()),
    "infection/extension-installer": ("infection/extension-installer", ()),
    "infection/include-interceptor": ("infection/include-interceptor", ()),
    "infection/infection": ("infection/infection", ()),
    "infection/mutator": ("infection/mutator", ()),
    "jetbrains/phpstorm-stubs": ("JetBrains/phpstorm-stubs", ("PhpStormStubsMap.php",)),
    "justinrainbow/json-schema": ("jsonrainbow/json-schema", ()),
    "marc-mabe/php-enum": ("marc-mabe/php-enum", ()),
    "myclabs/deep-copy": ("myclabs/DeepCopy", ("src/DeepCopy/deep_copy.php",)),
    "nikic/php-parser": ("nikic/PHP-Parser", ()),
    "nyholm/psr7": ("Nyholm/psr7", ()),
    "nyholm/psr7-server": ("Nyholm/psr7-server", ()),
    "ondram/ci-detector": ("OndraM/ci-detector", ()),
    "open-telemetry/api": ("opentelemetry-php/api", ("Trace/functions.php",)),
    "open-telemetry/context": ("opentelemetry-php/context", ("fiber/initialize_fiber_handler.php",)),
    "open-telemetry/sdk": ("opentelemetry-php/sdk", ("Common/Dev/Compatibility/_load.php", "Common/Util/functions.php", "_autoload.php", "_register.php",)),
    "open-telemetry/sem-conv": ("opentelemetry-php/sem-conv", ()),
    "phar-io/manifest": ("phar-io/manifest", ()),
    "phar-io/version": ("phar-io/version", ()),
    "php-http/discovery": ("php-http/discovery", ()),
    "phpdocumentor/graphviz": ("phpDocumentor/GraphViz", ()),
    "phpdocumentor/reflection-common": ("phpDocumentor/ReflectionCommon", ()),
    "phpdocumentor/type-resolver": ("phpDocumentor/TypeResolver", ()),
    "phpstan/phpdoc-parser": ("phpstan/phpdoc-parser", ()),
    "phpstan/phpstan": ("phpstan/phpstan", ("bootstrap.php",)),
    "phpstan/phpstan-deprecation-rules": ("phpstan/phpstan-deprecation-rules", ()),
    "phpstan/phpstan-phpunit": ("phpstan/phpstan-phpunit", ()),
    "phpstan/phpstan-strict-rules": ("phpstan/phpstan-strict-rules", ()),
    "phpunit/php-code-coverage": ("sebastianbergmann/php-code-coverage", ()),
    "phpunit/php-file-iterator": ("sebastianbergmann/php-file-iterator", ()),
    "phpunit/php-invoker": ("sebastianbergmann/php-invoker", ()),
    "phpunit/php-text-template": ("sebastianbergmann/php-text-template", ()),
    "phpunit/php-timer": ("sebastianbergmann/php-timer", ()),
    "phpunit/phpunit": ("sebastianbergmann/phpunit", ("src/Framework/Assert/Functions.php",)),
    "psr/clock": ("php-fig/clock", ()),
    "psr/container": ("php-fig/container", ()),
    "psr/event-dispatcher": ("php-fig/event-dispatcher", ()),
    "psr/http-client": ("php-fig/http-client", ()),
    "psr/http-factory": ("php-fig/http-factory", ()),
    "psr/http-message": ("php-fig/http-message", ()),
    "psr/http-server-handler": ("php-fig/http-server-handler", ()),
    "psr/http-server-middleware": ("php-fig/http-server-middleware", ()),
    "psr/log": ("php-fig/log", ()),
    "ramsey/collection": ("ramsey/collection", ()),
    "ramsey/uuid": ("ramsey/uuid", ("src/functions.php",)),
    "react/cache": ("reactphp/cache", ()),
    "react/child-process": ("reactphp/child-process", ()),
    "react/dns": ("reactphp/dns", ()),
    "react/event-loop": ("reactphp/event-loop", ()),
    "react/promise": ("reactphp/promise", ("src/functions_include.php",)),
    "react/socket": ("reactphp/socket", ()),
    "react/stream": ("reactphp/stream", ()),
    "sanmai/di-container": ("sanmai/di-container", ()),
    "sanmai/duoclock": ("sanmai/DuoClock", ()),
    "sanmai/later": ("sanmai/later", ("src/functions.php",)),
    "sanmai/pipeline": ("sanmai/pipeline", ("src/functions.php",)),
    "sebastian/cli-parser": ("sebastianbergmann/cli-parser", ()),
    "sebastian/comparator": ("sebastianbergmann/comparator", ()),
    "sebastian/complexity": ("sebastianbergmann/complexity", ()),
    "sebastian/diff": ("sebastianbergmann/diff", ()),
    "sebastian/environment": ("sebastianbergmann/environment", ()),
    "sebastian/exporter": ("sebastianbergmann/exporter", ()),
    "sebastian/global-state": ("sebastianbergmann/global-state", ()),
    "sebastian/lines-of-code": ("sebastianbergmann/lines-of-code", ()),
    "sebastian/object-enumerator": ("sebastianbergmann/object-enumerator", ()),
    "sebastian/object-reflector": ("sebastianbergmann/object-reflector", ()),
    "sebastian/recursion-context": ("sebastianbergmann/recursion-context", ()),
    "sebastian/type": ("sebastianbergmann/type", ()),
    "sebastian/version": ("sebastianbergmann/version", ()),
    "staabm/side-effects-detector": ("staabm/side-effects-detector", ()),
    "symfony/config": ("symfony/config", ()),
    "symfony/console": ("symfony/console", ()),
    "symfony/dependency-injection": ("symfony/dependency-injection", ()),
    "symfony/deprecation-contracts": ("symfony/deprecation-contracts", ("function.php",)),
    "symfony/event-dispatcher": ("symfony/event-dispatcher", ()),
    "symfony/event-dispatcher-contracts": ("symfony/event-dispatcher-contracts", ()),
    "symfony/filesystem": ("symfony/filesystem", ()),
    "symfony/finder": ("symfony/finder", ()),
    "symfony/options-resolver": ("symfony/options-resolver", ()),
    "symfony/polyfill-ctype": ("symfony/polyfill-ctype", ("bootstrap.php",)),
    "symfony/polyfill-deepclone": ("symfony/polyfill-deepclone", ("bootstrap.php",)),
    "symfony/polyfill-intl-grapheme": ("symfony/polyfill-intl-grapheme", ("bootstrap.php",)),
    "symfony/polyfill-intl-normalizer": ("symfony/polyfill-intl-normalizer", ("bootstrap.php",)),
    "symfony/polyfill-mbstring": ("symfony/polyfill-mbstring", ("bootstrap.php",)),
    "symfony/polyfill-php80": ("symfony/polyfill-php80", ("bootstrap.php",)),
    "symfony/polyfill-php81": ("symfony/polyfill-php81", ("bootstrap.php",)),
    "symfony/polyfill-php84": ("symfony/polyfill-php84", ("bootstrap.php",)),
    "symfony/polyfill-php85": ("symfony/polyfill-php85", ("bootstrap.php",)),
    "symfony/process": ("symfony/process", ()),
    "symfony/service-contracts": ("symfony/service-contracts", ()),
    "symfony/stopwatch": ("symfony/stopwatch", ()),
    "symfony/string": ("symfony/string", ("Resources/functions.php",)),
    "symfony/var-exporter": ("symfony/var-exporter", ()),
    "symfony/yaml": ("symfony/yaml", ()),
    "tbachert/spi": ("Nevay/spi", ()),
    "thecodingmachine/safe": ("thecodingmachine/safe", ("generated/apache.php", "generated/apcu.php", "generated/array.php", "generated/bzip2.php", "generated/calendar.php", "generated/classobj.php", "generated/com.php", "generated/cubrid.php", "generated/curl.php", "generated/datetime.php", "generated/dir.php", "generated/eio.php", "generated/errorfunc.php", "generated/exec.php", "generated/fileinfo.php", "generated/filesystem.php", "generated/filter.php", "generated/fpm.php", "generated/ftp.php", "generated/funchand.php", "generated/gettext.php", "generated/gmp.php", "generated/gnupg.php", "generated/hash.php", "generated/ibase.php", "generated/ibmDb2.php", "generated/iconv.php", "generated/image.php", "generated/imap.php", "generated/info.php", "generated/inotify.php", "generated/json.php", "generated/ldap.php", "generated/libxml.php", "generated/litespeed.php", "generated/lzf.php", "generated/mailparse.php", "generated/mbstring.php", "generated/misc.php", "generated/mysql.php", "generated/mysqli.php", "generated/network.php", "generated/oci8.php", "generated/opcache.php", "generated/openssl.php", "generated/outcontrol.php", "generated/pcntl.php", "generated/pcre.php", "generated/pgsql.php", "generated/posix.php", "generated/ps.php", "generated/pspell.php", "generated/readline.php", "generated/rnp.php", "generated/rpminfo.php", "generated/rrd.php", "generated/sem.php", "generated/session.php", "generated/shmop.php", "generated/sockets.php", "generated/sodium.php", "generated/solr.php", "generated/spl.php", "generated/sqlsrv.php", "generated/ssdeep.php", "generated/ssh2.php", "generated/stream.php", "generated/strings.php", "generated/swoole.php", "generated/uodbc.php", "generated/uopz.php", "generated/url.php", "generated/var.php", "generated/xdiff.php", "generated/xml.php", "generated/xmlrpc.php", "generated/yaml.php", "generated/yaz.php", "generated/zip.php", "generated/zlib.php", "lib/special_cases.php",)),
    "theseer/tokenizer": ("theseer/tokenizer", ()),
    "webmozart/assert": ("webmozarts/assert", ()),
}

# PINS-BEGIN
PINS = {
    ".github/workflows/php-unit.yml": "a4e8be5680c10fe352c2715787faf651b5cc5f1ad9a433dd6dc425a45a6e78c9",
    ".gitignore": "cf5befb95f23afb75272cb7a4ce09d4c44557c1486d22f4d6a8b38de6d719ba9",
    ".php-cs-fixer.dist.php": "e5ab3daee04b33496223ad4228380729d71dc642edad49b7e0c9bcc7785a6623",
    "Dockerfile": "1349b99ee8736237c0dfe90bb108c34952278263d5c80c0eb423bcc5f1860af1",
    "Makefile": "c5803a4f1d3f640b61b0656d088cf20c7ee865501da660d4c640ace2d46535a2",
    "deptrac.yaml": "71491aa602f7fc6c43c20fc02f50ba54aa8342eb18915c8a4ffe783c6eb361ef",
    "docker/Caddyfile": "6bf1eb5a3c9d27c1b1192537926e3a6d6d0621e35c2ce9121ddac3d7c7a14370",
    "docker/php-prod.ini": "f1c3b7aca7d79a0c7bf3efe3d7a63af4778136987c19fe0c6641ad56409c51a1",
    "gates/assert-infection.php": "de94dac7226fb02ebcfa46f7a11a81227cb0ec298fcbdf5ca7ebb1ad14be61dd",
    "gates/base-check.sh": "ffda5867325151b65cab2234cfbfaf47e6a6a1b2e50b8b9d8cab5c79a3b25b42",
    "gates/image.sh": "b9cdddccfbebee326882439c60b62fcde19e6d280a4ef6fa388dd5787866a297",
    "gates/in-php.sh": "91cfe92af41fad0bc5a4b81bd04fa9d91c52c620ea71a9bac44a3ee700c4a3e0",
    "gates/policy.php": "9a8fef6833a251ff165bc2e5bd3770e319d6ebd269586e18b9f33164ddda4b2d",
    "gates/repin.sh": "ef557b5c615a166bb9b37ac0cef9a7c03694adb77b6fa51a87390b3cd62db9ee",
    "gates/run-tests.php": "f0e29d276db347260a414f0cb04e8d593f7f0e315f26f1eb87205dd6c789af55",
    "gates/unit-check.sh": "c800cd0aee24574ca9d03a4e4e5ed68fa0a1776837d9bf815501cecfa69c9f32",
    "image.lock": "ab8793bdb47aee7661dce0dbac73cc5bebe6b15a18794298c8d132d71a2e11c9",
    "infection.json5": "4b1c30b76a7310ac8f05b0e139a1c6f1b323f242f5972f10667ea78f24948486",
    "phpstan.neon": "c5831f232850b2194abcd9dbb5655ae59ea94777c77dbe7f720e94bcb5655f47",
    "phpunit.xml.dist": "c8de55d737f3a07fcc82bdaf5de50ecf63c39778063df106238344f1c4df0967",
    "stubs/frankenphp.stub": "8e8e8f1f881f30b52c4e12da9d1cf9d8ca5c0f34eab0a67e89860c333e6f09c7",
    "tests/Architecture/BoundariesTest.php": "986e1328a11c30a11bf6e869148a8af918108a82c55ae4c981eec08f0148e2bb",
    "tests/Architecture/RunTestsGateTest.php": "754f30e97556591b31873c030e889f729633e83f1f9ec7965cc93f9b41e28ba9",
    "tests/Support/Discovery.php": "06d75671d6f61787ffc1dc5de3b04aa849c11470a1aa1b97de196c807e7006ff",
    "tests/Support/TempFiles.php": "f2397dca79b2b2f2c767a910fb327a9813ff06bf5197f4218547254a26722c08",
    "tests/Support/Verdict.php": "4293a3f29191537cd3b77fb4689d60b35e05968763c60397a3022bea47c92079",
    "tests/Support/ZoneScanner.php": "9847fbfff4963246f5ab3de6fb31567b093d983446f51c3113874566c6e72483",
    "unit.mk": "e7e89636ecb01e78a60c81209eaeaa8d1bc1ce0f540214384a6f653d618c5876"
}
# PINS-END
# LOCK-BEGIN
LOCKPINS = [
    "01e12e8dcc8d40204d54781a040dec73d81ac1397bd3b2f5a758dc479786473c  symfony/polyfill-php85",
    "05921e939ff41bd124683025989ad8db1f14e97ec33ba520bd774d04b299472c  infection/mutator",
    "07b2aa04efa82b62f9d2e2312aef2240f279ee461cb284ddbb976687c18fbced  webmozart/assert",
    "093fff11f906f87d185ef1abe136a68d0617f697d909c6cf59ed8f0f97834ab2  symfony/event-dispatcher-contracts",
    "0abad46c3ac8c4d93bd0c34d539a64d3a06a246f400f04b43b4e08ef0ad9d813  react/stream",
    "0ac0ad44de9eb86207c5336deca2950ba23d0ea380cf620c2ddf2c35cb658287  phar-io/manifest",
    "0b60ca093f8f3b326e072bb11f6f5629417725163faad426eb89a3161995165b  phpstan/phpstan",
    "0f34f2a4e54e440665e2e3a3c76eebbb44a9f3e793aa792848619eea9bce2afe  sebastian/recursion-context",
    "0fb92617952ec781d80d6cf422b8548ca25bbd489ee4e4a1b831d2dafea84a15  marc-mabe/php-enum",
    "10f5e121c3a8f9e39014dd10bd9df650731cb66c6d7d47bad725f83adac5433d  phpunit/php-timer",
    "11f77b926ac676fd19081089c30085aff78d8560479fe5537b15712affe6a10d  phpstan/phpstan-phpunit",
    "169e4b0472d196513d845de381b2ca6fe703bdd80e77a14892a7f4f0a7b395d3  sanmai/di-container",
    "19a7e795c22cf68cb208aa88d79128071c9dedcb1c82a5877e2e61752dda28b9  nyholm/psr7-server",
    "19b1b06680dca8957144cdb54de12b0ea388a4d6ce2bf26388be0868912b2736  sebastian/environment",
    "1d313c778dced25405e073d84434d36089f7299810b70bfd497a80b0de4f0034  symfony/stopwatch",
    "1ef678ff7108bf0c1187c41aa1410e314ec108820997a893cb7c7d92bf4a0ae3  thecodingmachine/safe",
    "1fda3058cd8a6c20e82346180faa294c2ee7c26583429032e41832082c3ae791  infection/extension-installer",
    "26c352ecb701442d4759177862101ecfa4a5fb23ce827a0e1972d26c2729f463  ramsey/collection",
    "294fffa494311b61a032ba7713f724846ed6282db5e19b30f25f33e1743ef791  symfony/process",
    "35a0d224dea155f68181bdf6d27002d4555681e32cd5627120fe750456fdae19  psr/container",
    "35b06d3efc4cb3b0700f94ed43db1b52fcdbdf3b56398b61b214cb7777155478  myclabs/deep-copy",
    "363089b8bea5e897de659603c737281c19b0ea34ead609dcd6be6b91bb7afd2f  composer/pcre",
    "3765f444831cdf506a6ad9a3c6c9db318970128579ae20d9f4f497e9a1c880d2  sebastian/cli-parser",
    "38ad1e930caae50ce8ad9bb82e13d8409502ee51b5ddad06fe86f91e06bc2eee  sanmai/duoclock",
    "38ecd573a8da1a3e0badd776bacab2396465e7b4650f1002c5bb58e6a2f865be  nikic/php-parser",
    "3a2b481e5f50f29abf8d3ec9265ff9b51b5eeae96a5b9662c94b825606f0de8a  staabm/side-effects-detector",
    "3bb5a36ffd5aa60b6772b2f95475085ba360e67b19c35316caf5a13a4b852467  symfony/polyfill-intl-grapheme",
    "3d62e98e66fd2db93b42fd014bce58fc50b72ff33153d3890cc0f37d05c59269  open-telemetry/sem-conv",
    "3e31110d441af4c406074cbdce534d380490e57419b5cf8249297e3066a819bd  react/socket",
    "429b5268a304a60e8180bbe519806f7333d6e80557cd41b1ea353b2523082414  sebastian/complexity",
    "43a36997cbe68be99b17b57f48645ac2d95068a059a6eaacb8612b50b1542197  symfony/event-dispatcher",
    "4815e2bbf2337de182fe735b78390ded218f699349f6141529749928a1500720  sebastian/exporter",
    "4c7d900c59373ac1ce03dffae15652690d94713aa05511b71d33889a7e9c137e  php-http/discovery",
    "4ff1b8987335099bf93f23c879d5c6300defa4281bcdecca495a6d7d338426e6  psr/event-dispatcher",
    "515816a4729bb3a6a85a04e66cb8c1f334357ad8bf01ffc2f624d0d93be6cdca  psr/http-factory",
    "525cfb57867973053eba4e33eb8bb19c63a347ce615985343241adc884d4b2b0  symfony/finder",
    "539888e02f872daeda0dd8c6a5477dd226fe6ec7eff2fe3879c249a888aab84e  sebastian/diff",
    "581b8aa82d480764667ec345e8338db20982652d20f3bd91dd7244714e919db1  symfony/polyfill-intl-normalizer",
    "5ab0fa0461c6375e419eb32f49c9fc62f8054a6027501d2cce349fffe9a5d525  clue/ndjson-react",
    "5b436b0b62ef2762f874adcd6e0c2403c65b19a16c29b356e8792ed095d09b39  friendsofphp/php-cs-fixer",
    "6050f26cfd848897eff80077abd3b1603b0620cea6201a76e7096c2abb27bc2c  composer/semver",
    "65d975993ac1a1dedf405cc1f89a19b08bc7136f8db413fbab64e3ec13bad74f  psr/http-server-handler",
    "6711a27c621132e5f2c2bed96b12e5020aa4f961c878bf5f998c56f3aa5b36ab  sebastian/type",
    "673833e6892eaf3784554e8080e3af6de0bcc1b9e1e132df33fcd468117d507b  symfony/yaml",
    "6774073e1ce4e679edfdd6ce5082971f7ebbe91ffc3922805b6258c0abd44a2a  justinrainbow/json-schema",
    "68478fec0cc5d149559197888495aad830c010faaa3f085bf2bb46b77a088a63  fidry/cpu-core-counter",
    "6bf5ab1b2eba813e9d2cd0aefa26e3f79075b04397bd04791dcab38c603a4fff  ramsey/uuid",
    "6d30ed30d15c912a56b2cec491dde782dce398ec6c458774d94143a08c47333a  sebastian/version",
    "6f5c69d2d19886ca26f58a84a35a0c170a614b1a6ac3dbba6238313013f1d99d  phpunit/php-code-coverage",
    "6f97a4de1e7b6620b1047f343974e7c9d52f81af29d9ef3b5f7039ec6ea602af  colinodell/json5",
    "744c909d521bf40010ce3a7d4c87b2f3457e6fb881e16a84d171e26cde364d59  sebastian/lines-of-code",
    "74aada9a9e8d89e152cb1cf9bb5feaa99d4a6a070b9aeb1be0112da36cbed2cf  symfony/polyfill-deepclone",
    "7b80ad736072a5e6d5c9a25f95fe55be4a3eed0d2fbef750fc7a293007387f7d  phpunit/phpunit",
    "7bfbf293ba31335f43d6e9163fd418c526c4801b8cb71762495b5027d5a0f08e  symfony/polyfill-php80",
    "7c6a136ab8aa6e864c3e0ca256e94a6e0c4b5a3bfca6542d3632ce518bcb4049  react/dns",
    "7df416f99d596b96674cff19ba3054e0458577781ba3d3e31084376c24290f35  psr/clock",
    "810a596e4e2c52a4ee23e74183f4feb133dad13d909c525f140839e83b4e1c4d  react/event-loop",
    "81e62cb7022880d43b12e9c7a686e8e6eca76118ba70ae8c76c92c27ab7d6c5e  brick/math",
    "82caa92dfa6c7cdd27da753f2bcf21acfdcce4842a048726cc1a641afada4d8a  open-telemetry/context",
    "85d00fe60650f6abf0d89f1167e0326040d4d42397a2f32644aca2ff6aa8549d  ondram/ci-detector",
    "8636b71eab1980e42e20d51d7074086aeccb591b3f0eb3958656206d912d962f  symfony/polyfill-php81",
    "86670279b109a9452515aa8da32e0069f4386e40d0b0300c0e9ac8d7c806c566  jetbrains/phpstorm-stubs",
    "88e4775af6a06632e7297bee3f7bb60ad895b6fd785afe37ae40986f314493a9  phpunit/php-invoker",
    "8920040e7d3586b1c52d5f498a83468683f2bd69ef55cb22f0eea0ab7d0fa6fe  react/child-process",
    "8a9e29c772ecd4601c50c6d836f8081f35da0063f6526f660942645b2dff1ecf  phpstan/phpstan-deprecation-rules",
    "8d3fa910face2848b1199d7f1405cf1b5b5a4c1d3c732eaf1cf50a0092015674  symfony/console",
    "937c6f61cb3dd5f0943872b97f07f96b2a25a1d867b8becd642a19948d698be6  evenement/evenement",
    "953cdf8be21ad7e8a0204cbaf2b96a8769fe9e63a765b6b3dc6dc495543d4caf  composer/xdebug-handler",
    "9931f4f35de273a262358ad8c2d1c283bba00edcac42db949cdf167bee2773fa  phpstan/phpdoc-parser",
    "9a54edc487fd711a9b95c8fb79f5a3e300d4407da59b3986c282e3570d788414  infection/abstract-testframework-adapter",
    "9f03a4e79d862efb7370cc4224d8e92646fbd23e5fdc65244ef34654b30d2100  sebastian/object-enumerator",
    "a355952ccf99fac0073e24719dd0432c3c93b9c5b000083b70328be342eac575  infection/infection",
    "a47f90062fda99d91020aa65853ed5c8e33b228586eccd11f6d5618a629bd608  symfony/string",
    "a9f3517499ead78746ca215e5535dc4e459a61a07b3b085fea089a7c6122a9cd  open-telemetry/api",
    "a9f91b972169670d2a222fead7c69f78aa047c780ddde92432f907c4efcb809a  psr/log",
    "ac079f1ef6ffe1c38990380cf942388518974a098cd3276ec5747baaafd85b31  symfony/service-contracts",
    "ac764b8508a8dbc51f5bfb4e753beb0bbdb0693a05a56be74c94348342080d3f  phpdocumentor/reflection-common",
    "ae16302daf36e72c50f3a19dae2c54ba0a0e8c7f65081d7d324d467664599b1b  symfony/config",
    "af17cd97e7318d973eeb37aa6e6741d2f1590ff736dc8d5a7e07c5de36e403b6  theseer/tokenizer",
    "b5b7df5934fb8f2b844aca56d865b0832622cc0e9140f8ca1a17fbba685acb6f  psr/http-client",
    "b64b825b0b90be6c03f155d3350910edb3b8382d93d6e91abe12b1ffeabbc08f  phpstan/phpstan-strict-rules",
    "b6791663d5eaff094f135764e7210f464f384491511dd9a98cac88822023ee78  symfony/deprecation-contracts",
    "b6a0977bdede763466d5a8cb90888b9f85297e4835a291c4eef7fec508da6079  sebastian/global-state",
    "b6b7a4f83d901779f7edde7e603a595702fcb83e8ecc9e8ebc091d6edff37552  tbachert/spi",
    "babb0e2911064a3870934fdc8c4957c9b14ccce1488a49fa204bf0939b7ba909  deptrac/deptrac",
    "c21b267a84835b78e9d287649556752c7ef62bf16c31238e4ec5bdba915e47e5  symfony/polyfill-ctype",
    "c3d2ba923d46450e12152960247f548934f85d6a19a613fc23a48beb058e5b98  giorgiosironi/eris",
    "c4a7394bbf67e420043f8105339d751ffa22821b52da54607437dcef53d04827  symfony/polyfill-php84",
    "c5927ae1fd92e7a5f77fe0c12094915db9df0e6277b13ce63adb1f5dc75d6961  sebastian/object-reflector",
    "c85c5118c0148099374e473cbc42c7625e0d172365514c040410b14c3d4fe445  react/promise",
    "ca572050f27537a3fdac251129f2c7d778c78232f09b44472328b86eb72b9a1b  psr/http-message",
    "d6c1c3048df51e7421ed2fcc7598b12256e9ba9705e523ab7cb4f6aca3861be4  symfony/dependency-injection",
    "db4554cd3daebee7b6c5e50ae9ff8d733c5a39b3b8492332d8599f57f4495739  infection/include-interceptor",
    "dc911a4a6d19de21ec648d6d1899f0c1160f4e689ea093c3a6f13ddb6a811871  react/cache",
    "dead984332c79681aa4a96a313917d2b107f2b5ba740aa6554c8452d02c27eb4  doctrine/deprecations",
    "e5900bc3cf7c27c91335ea35b57d6acd6d988d8041ac084eaac792a810bfdb6e  phpdocumentor/graphviz",
    "e8afe49781427b6d2ad949f758c739be4a52f826e30ebb6ca0853434c210fc47  nyholm/psr7",
    "e9f17b63e0aab387f7341fc6c6016fad57458b5ac5f1e816969f3fa081d12a44  psr/http-server-middleware",
    "eabbc55911ad7c6251932c2f86204177bbc3c6b366d863c4f873a308132c56b8  symfony/var-exporter",
    "eb1a97a8e41c2e399dc1cafcb8f276891e065c2f22b6cf13c72630481b342eae  sebastian/comparator",
    "f214579db27629e3bf4e5f67587561b8593877d2d64635014d12f062aed3a02b  sanmai/later",
    "f29d726cf3d18846b1fcbc4ff752bc06f1531ad20500a6a8eac903d3957000a7  phpunit/php-file-iterator",
    "f45b72708296a668c729c99ed1ba6c0649364b45a03ced858e28ded808b03cfd  symfony/polyfill-mbstring",
    "f5d1f09280af4c71988af99062f07b3d9ab5ff83c521938bd70ca1900add34dc  sanmai/pipeline",
    "f6149837686cfd957102e168b8a5b12e48e9dc1546f4228a23b29e482fb21fa5  symfony/options-resolver",
    "f9a1eb40df5667e48d1da519a3ba217dfeba8cee74b4a4137f7bcb4cb564ca85  phar-io/version",
    "fa486ccf3ee8213c9672cb78a6758acf7a06bf08e7ef7a5e7c2d51d42cca3288  phpdocumentor/type-resolver",
    "fae052a3dc0c133e9e672114ca98782f0327aecf1b8c1c4bf930120e45011237  ergebnis/agent-detector",
    "fb8cf0340ef338052dedba93516db5808aadf8d6b479c07d5745d0f32e429b35  open-telemetry/sdk",
    "fdcf759b3ad2672cbd1e57d5c0db88e495eaea2296b2154b7d657beaee2a861c  symfony/filesystem",
    "ff89108782f1fd39e60ea53c4dd022de76dbceec71d326aa7fd9006294bfd61e  phpunit/php-text-template"
]
# LOCK-END
if os.environ.get("PHPCHECK_PINS_FROM"):  # the base-ref run: this code, the pull request's tables (same parser)
    _t = split_tables(open(os.environ["PHPCHECK_PINS_FROM"], encoding="utf-8").read())[1]
    PINS, LOCKPINS = _t["PINS"], _t["LOCK"]

XDEBUG_ARG1 = r"ARG XDEBUG_COMMIT=[0-9a-f]{40}"
XDEBUG_ARG2 = r"ARG XDEBUG_SHA256=[0-9a-f]{64}"
XDEBUG_RUN = r'RUN wget -qO /tmp/xdebug\.tgz "https://codeload\.github\.com/xdebug/xdebug/tar\.gz/\$\{XDEBUG_COMMIT\}" && echo "\$\{XDEBUG_SHA256\} /tmp/xdebug\.tgz" \| sha256sum -c - && rm /tmp/xdebug\.tgz && install-php-extensions mbstring xdebug/xdebug@\$\{XDEBUG_COMMIT\}'
DF_OK = [
    r"ARG (PHP_IMAGE|COMPOSER_IMAGE)",
    r"FROM \$\{COMPOSER_IMAGE\} AS composer", r"FROM \$\{PHP_IMAGE\} AS (dev|vendor|runtime)",
    XDEBUG_ARG1, XDEBUG_ARG2, XDEBUG_RUN,
    r"ENV XDEBUG_MODE=off", r"RUN echo \"memory_limit=512M\" > /usr/local/etc/php/conf.d/zz-dev\.ini", r"COPY --from=composer /usr/bin/composer /usr/local/bin/composer",
    r"ENV COMPOSER_ALLOW_SUPERUSER=0 COMPOSER_NO_INTERACTION=1 COMPOSER_HOME=/tmp/composer",
    r"WORKDIR /app", r"COPY composer\.json composer\.lock \./", r"COPY src \./src",
    r"RUN composer install --no-dev --no-interaction --no-progress --no-scripts --prefer-dist --classmap-authoritative",
    r"RUN addgroup -S -g 10001 app && adduser -S -u 10001 -G app -h /nonexistent -s /sbin/nologin app && setcap -r /usr/local/bin/frankenphp && mkdir -p /data/caddy /config/caddy && chown -R app:app /data /config",
    r"COPY docker/php-prod\.ini /usr/local/etc/php/conf\.d/zz-prod\.ini", r"COPY docker/Caddyfile /etc/frankenphp/Caddyfile",
    r"COPY --from=vendor --chown=root:root /app/vendor \./vendor", r"COPY --chown=root:root composer\.json \./",
    r"COPY --chown=root:root src \./src", r"COPY --chown=root:root public \./public",
    r"ENV SERVER_NAME=:8080 XDG_DATA_HOME=/data XDG_CONFIG_HOME=/config",
    r"USER app", r"EXPOSE 8080", r"STOPSIGNAL SIGTERM",
    r'HEALTHCHECK --interval=15s --timeout=3s --start-period=5s CMD \["php","-r","exit\(@file_get_contents\(\'http://127\.0\.0\.1:8080/healthz\'\)===false\?1:0\);"\]',
    r'CMD \["frankenphp","run","--config","/etc/frankenphp/Caddyfile"\]',
]


@rule
def dockerfile():
    r = "dockerfile"
    s = rd("Dockerfile")
    if s is None:
        return
    ins, buf = [], ""
    for raw in s.split("\n"):
        if raw.lstrip().startswith("#") and not buf:
            continue
        buf += raw[:-1] + " " if raw.endswith("\\") else raw
        if not raw.endswith("\\"):
            if buf.strip():
                ins.append(re.sub(r"\s+", " ", buf.strip()))
            buf = ""
    stages, user_after, final = [], None, None
    for i in ins:
        if not any(re.fullmatch(p, i) for p in DF_OK):
            fail(r, "instruction outside the allowlist: %s" % i[:90])
        m = re.fullmatch(r"FROM \$\{(\w+)\} AS (\w+)", i)
        if m:
            stages.append(m.group(2)); final = m.group(2); user_after = None
        if i.startswith("USER "):
            user_after = i
        if (re.search(r"(?i)\blatest\b|curl|wget|\| ?sh|--privileged", i) and not re.fullmatch(XDEBUG_RUN, i)) or i.startswith("ADD "):
            fail(r, "a floating tag, download or privileged flag: %s" % i[:60])
    if stages != ["composer", "dev", "vendor", "runtime"] or final != "runtime":
        fail(r, "stages must be composer, dev, vendor, runtime (final = runtime), found %s" % stages)
    if user_after != "USER app":
        fail("non-root", "the runtime stage must end with USER app (uid 10001), no root after it")
    last_run = max((k for k, i in enumerate(ins) if i.startswith("RUN ")), default=-1)
    u = ins.index("USER app") if "USER app" in ins else -1
    if u < last_run:
        fail("non-root", "a RUN after USER app would run as the unprivileged user or hide a re-escalation")
    lock = rd("image.lock") or ""
    for k, repo in (("PHP_IMAGE", "dunglas/frankenphp"), ("COMPOSER_IMAGE", "composer")):
        ms = re.findall(r"(?m)^%s=(.*)$" % k, lock)
        if len(ms) != 1 or not re.fullmatch(re.escape(repo) + r":[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}", ms[0]):
            fail("image-digest", "image.lock %s must be exactly %s:<tag>@sha256:<64 hex> (once)" % (k, repo))
    if len([l for l in lock.split("\n") if l.strip() and not l.startswith("#")]) != 2:
        fail("image-digest", "image.lock holds more than the two pinned images")
    for rel, pin in GATE_PINS.items():
        h = hashlib.sha256((rd(rel) or "").encode()).hexdigest()
        if h != pin:
            fail("gate-pin", "%s changed (sha256 %s...): a gate script edit is deliberate; update the pin in the check" % (rel, h[:12]))
    if rd("gates/unit-check.py") != rd("scripts/service-php-check.py") and os.path.isfile(os.path.join(D, "scripts/service-php-check.py")):
        fail("gate-pin", "gates/unit-check.py differs from scripts/service-php-check.py")


PHP_INI = {"expose_php": "0", "display_errors": "0", "display_startup_errors": "0", "log_errors": "1", "error_log": "/dev/stderr", "error_reporting": "E_ALL", "html_errors": "0", "memory_limit": "128M", "max_execution_time": "30", "zend.assertions": "-1", "assert.exception": "1", "allow_url_fopen": "0", "allow_url_include": "0", "register_argc_argv": "0", "session.auto_start": "0", "opcache.enable": "1", "opcache.validate_timestamps": "0", "opcache.memory_consumption": "64", "opcache.interned_strings_buffer": "8", "opcache.max_accelerated_files": "4000", "opcache.jit": "disable", "opcache.preload": ""}
DISABLED = {"exec", "passthru", "shell_exec", "system", "proc_open", "popen", "pcntl_exec", "show_source", "highlight_file", "phpinfo", "dl"}


@rule
def php_ini():
    r = "php-ini"
    seen = {}
    for n, raw in enumerate((rd("docker/php-prod.ini") or "").split("\n"), 1):
        line = raw.strip()
        if not line or line.startswith(";"):
            continue
        m = re.fullmatch(r"([a-z_.]+)\s*=\s*(.*)", line)
        if not m or m.group(1) in seen or line.startswith("["):
            fail(r, "line %d: not a single `key = value` (sections and duplicates are refused: PHP takes the last)" % n); continue
        seen[m.group(1)] = m.group(2).strip()
    df = seen.pop("disable_functions", None)
    if df is None or not DISABLED <= set(df.split(",")):
        fail(r, "disable_functions must include %s" % sorted(DISABLED))
    for k, v in seen.items():
        if k not in PHP_INI:
            fail(r, "directive %s is outside the allowlist" % k)
    for k, v in PHP_INI.items():
        if seen.get(k) != v:
            fail(r, "%s must be %r (found %r)" % (k, v, seen.get(k)))


CADDY_OK = [r"\{", r"\}", r"skip_install_trust", r"auto_https off", r"admin localhost:2019", r"frankenphp \{", r"num_threads 2", r"max_threads 3", r"worker \{", r"file /app/public/index\.php", r"num 1", r"servers \{", r"timeouts \{", r"read_header 5s", r"read_body 10s", r"idle 30s", r"max_header_size 16KB", r"grace_period 10s", r":8080 \{", r"root \* /app/public", r"encode zstd gzip", r"php_server"]


@rule
def caddy():
    for n, raw in enumerate((rd("docker/Caddyfile") or "").split("\n"), 1):
        t = raw.strip()
        if t and not t.startswith("#") and not any(re.fullmatch(p, t) for p in CADDY_OK):
            fail("caddyfile", "line %d outside the allowlist (admin must stay on localhost, no TLS, one worker): %s" % (n, t))


# ---------------------------------------------------------------- mini YAML (workflow, manifests)
def yaml(s):
    lines = []
    for n, raw in enumerate(s.split("\n"), 1):
        if "\t" in raw:
            raise ValueError("line %d has a tab" % n)
        lines.append((n, raw))
    pos = [0]

    def clean(t):
        out, q = "", None
        for i, c in enumerate(t):
            if q:
                out += c; q = None if c == q else q
            elif c in "'\"":
                q = c; out += c
            elif c == "#" and (i == 0 or t[i - 1] == " "):
                break
            else:
                out += c
        return out.rstrip()

    def scalar(v):
        v = v.strip()
        if re.match(r"^[&*!]|^<<", v):
            raise ValueError("anchors, aliases and tags are refused: %s" % v)
        if v.startswith("[") and v.endswith("]"):
            return [x.strip().strip("'\"") for x in v[1:-1].split(",") if x.strip()]
        if v.startswith("{"):
            raise ValueError("flow mappings are refused")
        if len(v) > 1 and v[0] == v[-1] and v[0] in "'\"":
            return v[1:-1]
        return v

    def peek():
        while pos[0] < len(lines) and not clean(lines[pos[0]][1]).strip():
            pos[0] += 1
        return lines[pos[0]] if pos[0] < len(lines) else None

    def block(ind):
        p = peek()
        if p is None:
            return None
        if clean(p[1]).strip().startswith("- ") or clean(p[1]).strip() == "-":
            out = []
            while True:
                p = peek()
                if p is None or len(p[1]) - len(p[1].lstrip()) != ind or not clean(p[1]).strip().startswith("-"):
                    break
                t = clean(p[1]).strip()[1:].strip()
                pos[0] += 1
                if re.match(r"^[\w.-]+:(\s|$)", t):
                    lines.insert(pos[0], (p[0], " " * (ind + 2) + t)); out.append(block(ind + 2))
                else:
                    out.append(scalar(t))
            return out
        out = {}
        while True:
            p = peek()
            if p is None or len(p[1]) - len(p[1].lstrip()) != ind:
                break
            t = clean(p[1]).strip()
            m = re.fullmatch(r"([\w.-]+|'[^']*'|\"[^\"]*\"):(?:\s+(.*))?", t)
            if not m:
                raise ValueError("line %d is not `key: value`" % p[0])
            k, v = m.group(1).strip("'\""), m.group(2) or ""
            if k in out:
                raise ValueError("duplicate key %s (line %d)" % (k, p[0]))
            pos[0] += 1
            if v in ("|", ">", "|-", ">-"):
                body = []
                while pos[0] < len(lines) and (not lines[pos[0]][1].strip() or len(lines[pos[0]][1]) - len(lines[pos[0]][1].lstrip()) > ind):
                    body.append(lines[pos[0]][1].strip()); pos[0] += 1
                out[k] = "\n".join(body).strip()
            elif v == "":
                q = peek()
                if q is not None and (len(q[1]) - len(q[1].lstrip()) > ind or (clean(q[1]).strip().startswith("-") and len(q[1]) - len(q[1].lstrip()) == ind)):
                    out[k] = block(len(q[1]) - len(q[1].lstrip()))
                else:
                    out[k] = ""
            else:
                out[k] = scalar(v)
        return out
    r = block(0)
    if peek() is not None:
        raise ValueError("line %d: unparsed content" % peek()[0])
    return r


def derived_paths():
    out = set()
    for e in EXPECTED:
        if e in ("README.md", ".gitignore"):
            continue
        out.add(e.split("/")[0] + "/**" if "/" in e and not e.startswith(".github") else e)
    for d in SOURCE_DIRS:
        out.add(d + "/**")
    return sorted(out)


BASE_RUN = 'p="$(git rev-parse --show-prefix)"; if git show "$BASE_SHA:${p}gates/base-check.sh" > "$RUNNER_TEMP/base-check.sh" 2>/dev/null; then bash "$RUNNER_TEMP/base-check.sh" "$BASE_SHA"; else echo "::notice::no base-check.sh at the base ref (first adoption of the unit)"; fi'
GUARD = 'if [ -n "$UNIT_DIR" ] && [ "$UNIT_DIR" != "." ]; then echo "unit=true" >> "$GITHUB_OUTPUT"; elif [ -f composer.json ] && [ -f image.lock ] && [ -f Dockerfile ]; then echo "unit=true" >> "$GITHUB_OUTPUT"; else echo "::error::no PHP unit here: composer.json, image.lock and Dockerfile are missing and no working-directory was given"; exit 1; fi'


@rule
def workflow():
    r = "workflow"
    s = rd(wf_rel())
    if s is None:
        return
    try:
        w = yaml(s)
    except ValueError as e:
        fail(r, "not parseable YAML (strict subset): %s" % e); return
    if not isinstance(w, dict) or set(w) != {"name", "on", "permissions", "concurrency", "jobs"}:
        fail(r, "top-level keys must be exactly name, on, permissions, concurrency, jobs"); return
    if w["permissions"] != {"contents": "read"}:
        fail("workflow-permissions", "top-level permissions must be exactly contents: read")
    on = w["on"]
    if not isinstance(on, dict) or not set(on) <= {"pull_request", "push", "schedule", "workflow_call"}:
        fail(r, "on: triggers outside pull_request, push, schedule, workflow_call (pull_request_target is refused)")
    else:
        want = derived_paths()
        for ev in ("pull_request", "push"):
            got = (on.get(ev) or {}).get("paths")
            if sorted(got or []) != want:
                fail("workflow-paths", "on.%s.paths must equal the pinned file list %s (found %s)" % (ev, want, got))
    text = re.sub(r"(?m)(^|\s)#.*$", "", s).lower()
    if re.search(r"secrets|continue-on-error|pull_request_target|github_token|--no-verify|permissions:\s*write", text):
        fail("workflow-hygiene", "the workflow mentions secrets, continue-on-error, pull_request_target or a token")
    jobs = w["jobs"]
    if not isinstance(jobs, dict) or set(jobs) != {"check-fast", "verify"}:
        fail(r, "jobs must be exactly check-fast and verify"); return
    for jn, j in jobs.items():
        if not isinstance(j, dict) or "permissions" in j or "env" in j or "container" in j or "services" in j:
            fail("workflow-permissions", "job %s sets permissions/env/container/services" % jn); continue
        for st in j.get("steps", []):
            if "uses" in st and not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", st["uses"]):
                fail("workflow-pins", "job %s: `uses: %s` is not pinned to a 40-hex SHA" % (jn, st["uses"]))
            if "run" in st:
                run = " ".join(st["run"].split())
                if run not in (GUARD, BASE_RUN, "make check-fast", "make verify"):
                    fail(r, "job %s: run step outside the allowlist: %s" % (jn, run[:70]))
        runs = [" ".join(st.get("run", "").split()) for st in j.get("steps", [])]
        if jn == "check-fast":
            bs = [st for st in j.get("steps", []) if " ".join(st.get("run", "").split()) == BASE_RUN]
            co = [st for st in j.get("steps", []) if str(st.get("uses", "")).startswith("actions/checkout@")]
            if len(bs) != 1 or bs[0].get("if") != "github.event_name == 'pull_request'" or bs[0].get("env") != {"BASE_SHA": "${{ github.event.pull_request.base.sha }}"}:
                fail("workflow", "check-fast must carry the base-ref check step, on pull_request, with BASE_SHA from the event")
            if len(co) != 1 or (co[0].get("with") or {}).get("fetch-depth") != "0":
                fail("workflow", "check-fast must check out with fetch-depth 0 (the base commit must be readable)")
        if ("make check-fast" if jn == "check-fast" else "make verify") not in runs:
            fail(r, "job %s does not run its make target" % jn)


@rule
def observability():
    r = "observability"
    for rel, keys in (("observability/emitted-metrics.yaml", {"name", "type", "labels", "note"}), ("observability/spans.yaml", {"name", "emitted_by", "attrs", "note"})):
        try:
            d = yaml(rd(rel) or "")
        except ValueError as e:
            fail(r, "%s: %s" % (rel, e)); continue
        if not isinstance(d, list) or not d:
            fail(r, "%s is not a non-empty list" % rel); continue
        names = set()
        for e in d:
            if not isinstance(e, dict) or set(e) != keys:
                fail(r, "%s: an entry has keys %s, want %s" % (rel, sorted(e) if isinstance(e, dict) else e, sorted(keys))); continue
            if e["name"] in names:
                fail(r, "%s: duplicate %s" % (rel, e["name"]))
            names.add(e["name"])
            if "metrics" in rel and (not re.fullmatch(r"svc_[a-z][a-z0-9_]*", e["name"]) or e["type"] not in ("counter", "gauge")):
                fail("metric-names", "%s: %s must be svc_<snake> and counter|gauge" % (rel, e["name"]))


@rule
def alert_rules():
    """the alert set is closed AND consistent: every alert has a runbook annotation naming its own anchor, a `## <AlertName>` heading in
    the runbook, a firing and a quiet case in the test file, and the lock carries one pinned prometheus image (sha256 + 64 hex)"""
    r = "alert-rules"
    rules, tests, lock, book = (rd("observability/alerts/svc.rules.yml"), rd("observability/alerts/svc.rules.test.yml"), rd("observability/image.lock"), rd("observability/RUNBOOK.md"))
    if rules is None:
        fail(r, "observability/alerts/svc.rules.yml is missing or unreadable"); return
    if tests is None:
        fail(r, "observability/alerts/svc.rules.test.yml is missing: every alert needs its promtool cases")
    if book is None:
        fail(r, "observability/RUNBOOK.md is missing: every alert needs its section")
    # rule items: the list items after `rules:` at the first item's indent; `alert:` is found anywhere in its item, not only first
    blocks, item, ind = [], None, None
    after = re.split(r"(?m)^\s*rules:\s*$", rules, maxsplit=1)
    for ln in (after[1].split("\n") if len(after) == 2 else []):
        mi = re.match(r"^(\s*)- ", ln)
        if mi and ind is None:
            ind = len(mi.group(1))
        if mi and len(mi.group(1)) == ind:
            item = [ln]; blocks.append(item)
        elif item is not None:
            item.append(ln)
    blocks = ["\n".join(x) for x in blocks]
    blocks = [x for x in blocks if re.search(r"(?m)^\s*(?:-\s+)?alert:", x)]
    if not blocks:
        fail(r, "svc.rules.yml defines no alert")
    # the runbook's headings, outside code fences (a heading inside a fence is not a heading)
    nofence = re.sub(r"(?ms)^(```|~~~).*?^\1[^\n]*$", "", book or "")
    anchors = set()
    for h in re.findall(r"(?m)^## (.+?)\s*$", nofence):
        anchors.add(re.sub(r"[^a-z0-9 -]", "", h.lower()).replace(" ", "-"))
    # per alertname: the promtool cases that expect an alert and the ones that expect none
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
    fires, quiet, undecl = {}, {}, {}
    for an_, st_ in alert_cases(tests or ""):
        d_ = {"fire": fires, "quiet": quiet, "undecl": undecl}[st_]
        d_[an_] = d_.get(an_, 0) + 1
    seen = set()
    for b in blocks:
        name = re.search(r"(?m)^\s*(?:-\s+)?alert:\s*(.*)$", b).group(1).strip().strip("'\"")
        if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", name) or name in seen:
            fail(r, "alert name %r is not a unique identifier" % name); continue
        seen.add(name)
        want = name.lower()
        m = re.search(r"(?m)^\s*runbook:\s*[\"']?RUNBOOK\.md#([a-z0-9-]+)[\"']?\s*$", b)
        if not m:
            fail(r, "%s has no runbook annotation of the form RUNBOOK.md#<anchor>" % name)
        elif m.group(1) != want:
            fail(r, "%s: runbook annotation points at #%s, want #%s" % (name, m.group(1), want))
        if book is not None and want not in anchors:
            fail(r, "%s has no `## %s` heading in observability/RUNBOOK.md" % (name, name))
        if tests is not None and undecl.get(name):
            fail(r, "%s: %d alert_rule_test case(s) with no exp_alerts value in svc.rules.test.yml (omitted, bare, null and ~ all read as []): add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)" % (name, undecl[name]))
        if tests is not None and (fires.get(name, 0) < 1 or quiet.get(name, 0) < 1):
            fail(r, "%s needs at least one firing case (non-empty exp_alerts) and one quiet case (empty) in svc.rules.test.yml" % name)
        if not re.search(r"(?m)^([ \t]*)labels:[ \t]*(\{[^}\n]*\bseverity\s*:\s*\S|\n(?:\1[ \t]+\S[^\n]*\n)*?\1[ \t]+severity\s*:\s*\S)", b):
            fail(r, "%s has no severity under its labels" % name)
        for key in ("summary", "description"):
            if not re.search(r"(?m)^\s*%s:\s*\S" % key, b):
                fail(r, "%s has no %s annotation" % (name, key))
    if lock is not None:
        vals = {}
        for k in ("image", "tag", "digest"):
            hits = re.findall(r"(?m)^prometheus\.%s\s*=\s*(\S+)\s*$" % k, lock)
            if len(hits) != 1:
                fail(r, "observability/image.lock must carry prometheus.%s exactly once, has %d" % (k, len(hits)))
            else:
                vals[k] = hits[0]
        if "tag" in vals and not re.fullmatch(r"v?[0-9][A-Za-z0-9._-]*", vals["tag"]):
            fail(r, "observability/image.lock: prometheus.tag %s must be a version, never latest" % vals["tag"])
        if "digest" in vals and not re.fullmatch(r"sha256:[0-9a-f]{64}", vals["digest"]):
            fail(r, "observability/image.lock: prometheus.digest must be sha256: plus 64 hex digits")
    else:
        fail(r, "observability/image.lock is missing: the promtool image must be pinned by digest")


PIN_FILES = ["tests/Support/Discovery.php", "tests/Support/TempFiles.php", "gates/policy.php", "gates/run-tests.php", "tests/Support/Verdict.php", "gates/assert-infection.php", "gates/repin.sh", "gates/base-check.sh", "tests/Support/ZoneScanner.php", "tests/Architecture/BoundariesTest.php", "tests/Architecture/RunTestsGateTest.php", "Makefile", "unit.mk", "Dockerfile", "image.lock", ".gitignore", "gates/in-php.sh", "gates/image.sh", "gates/unit-check.sh", ".github/workflows/php-unit.yml", "docker/php-prod.ini", "docker/Caddyfile", "phpstan.neon", "deptrac.yaml", "infection.json5", "phpunit.xml.dist", ".php-cs-fixer.dist.php", "stubs/frankenphp.stub"]


def norm(rel):
    """slot tokens normalised: none of the pinned files carries one (the assembler replaces <SERVICE> and <OWNER>
    literally, and these files never name them), so the hash is the file's bytes with CRLF folded"""
    return hashlib.sha256((rd(wf_rel() if rel == WF else rel) or "").replace("\r\n", "\n").encode()).hexdigest()


# ---- container-cleanup: every wrapper that runs `docker run` removes only the container IT created -------------------------------------
# A timeout or a signal above the wrapper kills only the docker CLIENT; the container would live on. The wrapper removes it by ID from
# --cidfile (never by name: a name can belong to someone else's container), from a private `mktemp -d` that no -v mounts (code in a
# container could otherwise write another container's id there), after validating the id as 64 lowercase hex, on EXIT, INT and TERM.
# The container CLI as a command word: docker, podman, or a variable-held binary ("$DOCKER", ${DOCKER_BIN}); `run` may follow `container`, and a line
# continuation between the words is joined before matching.
_DK = r"""(?:\bdocker(?:-compose)?|\bpodman|\bnerdctl|"?\$\{?DOCKER\w*\}?"?)"""
_RUN = _DK + r"\s+(?:(?:container|compose)\s+)?(?:run|create)\b"

def cleanup_problems(txt):
    code = [l for l in txt.splitlines() if not l.lstrip().startswith("#")]
    body = re.sub(r"\\\n[ \t]*", " ", "\n".join(code))
    runs = len(re.findall(_RUN + r"|\(run ", body))
    if runs == 0:
        return []
    bad = []
    if any("compose" in x.group(0) for x in re.finditer(_RUN, body)):
        bad.append("a `docker compose run` can never comply: it has no way to record its container id, so nothing could remove it by id; use `docker run --cidfile`")
    if len(re.findall(r"--cidfile\b", body)) < runs:
        bad.append("a `docker run` has no --cidfile (%d runs, %d --cidfile)" % (runs, len(re.findall(r"--cidfile\b", body))))
    mounts = set(re.findall(r"-v\s+\"?\$\{?(\w+)", body))
    for v in re.findall(r"--cidfile\s+\"?\$\{?(\w+)", body):
        if v in mounts or v != "cidd":
            bad.append("--cidfile under $%s, not the private $cidd (a mounted directory would let a container write another container's id)" % v)
    if not re.search(r"""^\s*cidd="\$\(mktemp -d\s""", body, re.M):
        bad.append("$cidd is not a private `mktemp -d`")
    for m in re.finditer(_DK + r"\s+(?:container\s+)?rm\b([^\n;&|)>]*)", body):
        if m.group(1).strip() != '-f "$id"':
            bad.append("`docker rm%s`: only `docker rm -f \"$id\"` (the validated cidfile id) is allowed" % m.group(1).rstrip())
    if re.search(_DK + r"\s+(?:container\s+)?(rm|kill|stop)\b[^\n]*(--name|\$name|\$\{name)", body):
        bad.append("a container is removed or stopped by name")
    if re.search(_DK + r"\s+(?:container\s+)?rm\b", body) and not re.search(r"\$id\s*=~\s*\^\[0-9a-f\]\{64\}\$", body):
        bad.append("the cidfile id is not validated as 64 lowercase hex before `docker rm`")
    for m in re.finditer(_DK + r"\s+(?:image\s+rm|rmi)\b([^\n;&|)>]*)", body):
        if m.group(1).strip() != '"$img"':
            bad.append("`docker rmi%s`: only an image id this run's build wrote (\"$img\", validated) may be removed, never a name or tag" % m.group(1).rstrip())
    if re.search(_DK + r"\s+(?:image\s+rm|rmi)\b", body) and not re.search(r"\$img\s*=~\s*\^sha256:\[0-9a-f\]\{64\}\$", body):
        bad.append("the image id is not validated as sha256:<64 hex> before `docker rmi`")
    if re.search(_DK + r"\s+(?:\w+\s+)*prune\b|" + _DK + r"\s+(?:volume|network)\s+rm\b", body):
        bad.append("a prune or a volume/network removal can remove what this run did not create")
    for m in re.finditer(r"(?<![\w-])rm\s+-\w*r\w*\s+([^\n;&|]*)", body):
        if m.group(1).split("2>")[0].strip() != '"$cidd"':
            bad.append("`rm -rf %s`: only the wrapper's own mktemp path \"$cidd\" may be removed" % m.group(1).strip()[:40])
    if re.search(_DK + r"\s+(?:container\s+)?rm\b|" + _DK + r"\s+(?:image\s+rm|rmi)\b", body):
        for sig in ("EXIT", "INT", "TERM"):
            if not re.search(r"^\s*trap\s+\S.*\s%s\s*$" % sig, body, re.M):
                bad.append("no trap on %s" % sig)
    elif not re.search(r"^\s*trap\s", body, re.M):
        bad.append("no exit trap removes the container")
    return bad


@rule
def container_cleanup():
    for f in sorted(FILES):
        if f.startswith("gates" + os.sep) and f.endswith(".sh") and f != os.path.join("gates", "unit-check.sh"):
            for why in cleanup_problems(rd(f) or ""):
                fail("container-cleanup", "%s: %s" % (f, why))


@rule
def pinned_infrastructure():
    try:
        split_tables(open(os.path.abspath(__file__), encoding="utf-8").read())
    except (OSError, ValueError) as e:
        fail("gate-pin", "the check's own pin tables are malformed: %s" % e)
    for rel in PIN_FILES:
        if norm(rel) != PINS.get(rel):
            fail("pinned-infrastructure", "%s: pinned infrastructure: change the template and update the pin in the same change (scripts/service-php-repin.sh)" % rel)
    if sorted(PINS) != sorted(PIN_FILES):
        fail("pinned-infrastructure", "the pin table and the pinned file list differ")


@rule
def build_outputs():
    import subprocess
    try:
        tracked = subprocess.run(["git", "-C", D, "ls-files", "--", "vendor", "build", ".phpunit.cache", ".php-cs-fixer.cache", ".deptrac.cache", ".phpunit.result.cache"], capture_output=True, text=True, timeout=20).stdout.split()
    except (OSError, subprocess.SubprocessError):
        tracked = []
    for f in tracked:
        fail("build-outputs", "%s is tracked: vendor/ and tool caches are build outputs and never committed" % f)
    for f in FILES:
        if re.search(r"(^|/)(phpstan-baseline[^/]*|\.phpstan\.cache|psalm-baseline\.xml|baseline\.neon)$", f):
            fail("build-outputs", "%s is an analyser baseline (an escape hatch)" % f)


@rule
def secrets():
    pem = "-----BEGIN " + "(RSA |EC |OPENSSH |DSA |)PRIVATE KEY"
    pats = [re.compile(pem), re.compile(r"AKIA[0-9A-Z]{16}"), re.compile(r"(?i)(password|secret|token)\s*[=:]\s*['\"][^'\"\s]{12,}['\"]"), re.compile(r"ghp_[A-Za-z0-9]{30,}")]
    for f in FILES:
        s = rd(f)
        if s is None or f.endswith("composer.lock"):
            continue
        for p in pats:
            m = p.search(s)
            if m and not (f.startswith("tests" + os.sep) and "token" in m.group(0).lower()):
                fail("secrets", "%s matches a credential pattern" % f)


def manifest():
    d = os.path.abspath(sys.argv[sys.argv.index("--manifest") + 1])
    try:
        m = json.load(open(os.path.join(d, "module.json")))
    except (OSError, ValueError) as e:
        fail("manifest", "module.json: %s" % e); return
    if m.get("id") != "service-php" or m.get("unit_kind") != "service" or m.get("unit") != {"kind": "service", "language": "php"}:
        fail("manifest", "module.json id/unit_kind/unit are not service-php / service / php")
    if "SERVICE" not in m.get("slots", {}) or "OWNER" not in m.get("slots", {}):
        fail("manifest", "slots must declare SERVICE and OWNER")
    pl = m.get("placement", {})
    if pl.get(".github/workflows/php-unit.yml") != "root":
        fail("manifest", "the workflow must be placed at the root")
    for e in EXPECTED:
        top = e.split("/")[0]
        if not any(__import__("fnmatch").fnmatch(e, g) for g in pl):
            fail("manifest", "%s is not covered by a placement glob (the assembler would refuse it)" % e)


def main():
    if "--split" in sys.argv or "--table" in sys.argv:
        try:
            out, tabs = split_tables(open(sys.argv[2], encoding="utf-8").read())
        except (OSError, ValueError) as e:
            print("split: %s" % e, file=sys.stderr); return 1
        print(out if sys.argv[1] == "--split" else json.dumps(tabs, indent=1, sort_keys=True))
        return 0
    if "--print-pins" in sys.argv:
        print(json.dumps({"files": {r: norm(r) for r in PIN_FILES}, "lock": sorted("%s  %s" % (h, n) for n, h in lock_table().items())}, indent=4, sort_keys=True)); return 0
    if "--list-rules" in sys.argv:
        print("\n".join(RULE_NAMES)); return 0
    for fn in RULES:
        fn()
    if "--manifest" in sys.argv:
        manifest()
    for r, w in FINDINGS:
        print("FAIL %s: %s" % (r, w))
    print("service-php-check: ok" if not FINDINGS else "service-php-check: FAIL %d" % len(FINDINGS))
    return 1 if FINDINGS else 0


if __name__ == "__main__":
    sys.exit(main())
