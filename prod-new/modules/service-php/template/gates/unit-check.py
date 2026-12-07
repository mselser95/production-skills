#!/usr/bin/env python3
"""service-php-check.py <unit-dir> [--manifest <module-dir>]: hermetic structural check of a PHP service unit.
stdlib only, no PHP, no network. Prints `FAIL <rule>: <why>` per finding. Trust model: guards against MISTAKES
in the unit's own files (a loosened pin, a core import of the shell, a floating image), not against an
adversary editing the gate. Every parse is a PARSE (JSON, INI, Dockerfile instructions, make recipes as argv,
PHP tokens with comments and strings stripped); every allowlist fails closed. Env PHPCHECK_NEUTER=<rule> makes
that rule return nothing while staying registered (used by tests/service-php-neuter.sh)."""
import functools, hashlib, json, os, re, shlex, sys, xml.etree.ElementTree as ET

D = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else "."
RULES = []
FINDINGS = []


def rule(fn):
    RULES.append(fn)
    return fn


NEUTER = os.environ.get("PHPCHECK_NEUTER", "")
RULE_NAMES = ["file-allowlist", "strict-types", "suppressions", "zones", "forbidden-deps", "config-one-place", "config-keys", "composer-json", "plugins-allowlist", "composer-scripts", "composer-lock", "phpstan", "phpstan-level", "deptrac", "quality-configs", "mutation-threshold", "test-lanes", "make-invocations", "dockerfile", "non-root", "image-digest", "gate-pin", "php-ini", "caddyfile", "workflow", "workflow-permissions", "workflow-pins", "workflow-paths", "workflow-hygiene", "pinned-infrastructure", "build-outputs", "observability", "metric-names", "secrets", "manifest"]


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
    ".gitignore", ".php-cs-fixer.dist.php", "Dockerfile", "Makefile", "README.md", "composer.json", "composer.lock",
    "deptrac.yaml", "image.lock", "infection.json5", "phpstan.neon", "phpunit.xml.dist", "production.yaml", "unit.mk",
    ".github/workflows/php-unit.yml", "docker/Caddyfile", "docker/php-prod.ini", "gates/in-php.sh", "gates/image.sh",
    "gates/unit-check.sh", "gates/unit-check.py", "observability/spans.yaml", "observability/emitted-metrics.yaml",
    "stubs/frankenphp.stub",
}
EXEMPT_DIRS = ("scripts", "registries", ".prod", "docs", "verification", "regressions", "benchmarks", "ci", ".git", "vendor", "build", ".phpunit.cache", "node_modules")
BUILDISH = re.compile(r"(?i)^(composer\..*|auth\.json|.*\.neon(\.dist)?|phpstan.*|phpunit.*|deptrac.*|infection.*|\.php-cs-fixer.*|\.php_cs.*|psalm.*|.*\.ini|\.user\.ini|php\.ini.*|dockerfile.*|.*\.dockerfile|makefile|gnumakefile|.*\.mk|image\.lock|\.env.*|caddyfile.*|.*\.ya?ml|\.htaccess|.*\.phar|.*\.so|\.dockerignore|.*\.sh|.*\.py|.*\.stub|.*\.json5?|.*\.xml.*|.*\.lock|\.gitignore|\.gitattributes|.*\.toml|.*\.cnf|.*\.conf|.*\.md)$")


def walk():
    out = []
    for root, dirs, files in os.walk(D):
        rel = os.path.relpath(root, D)
        dirs[:] = sorted(x for x in dirs if not (rel == "." and x in EXEMPT_DIRS) and x not in (".git", "vendor", "build", ".phpunit.cache", "node_modules"))
        for f in sorted(files):
            if f in (".deptrac.cache", ".php-cs-fixer.cache", ".phpunit.result.cache"):
                continue
            out.append(os.path.normpath(os.path.join(rel, f)))
    return out


FILES = walk()
PHPFILES = [f for f in FILES if f.endswith((".php", ".stub"))]


@rule
def file_allowlist():
    r = "file-allowlist"
    for f in FILES:
        top = f.split(os.sep)[0]
        if f in EXPECTED:
            continue
        if top == ".github":
            if f.startswith(".github/workflows/") or f in (".github/CODEOWNERS",):
                continue  # other modules' workflows are not this unit's build files
            continue
        if top in SOURCE_DIRS:
            if not f.endswith(".php") or os.path.basename(f).startswith("."):
                fail(r, "%s: only .php files live under %s/" % (f, top))
            continue
        if f in ("AGENTS.md", "CODEOWNERS"):
            continue
        if BUILDISH.match(os.path.basename(f)) or True:
            fail(r, "%s is not in the pinned file set (an extra build, lint or config file changes what the gates do)" % f)
    for e in sorted(EXPECTED):
        if e == WF:
            e = wf_rel()
        if not os.path.isfile(os.path.join(D, e)):
            fail(r, "missing %s" % e)


# ---------------------------------------------------------------- PHP lexing
@functools.lru_cache(maxsize=None)
def strip_php(src, keep_strings=False):
    """-> (code with comments and string contents blanked, [comment texts], [string texts])"""
    out, comments, strings, i, n = [], [], [], 0, len(src)
    while i < n:
        c = src[i]
        two = src[i:i + 2]
        if two == "//" or (c == "#" and src[i:i + 2] != "#["):
            j = src.find("\n", i)
            j = n if j < 0 else j
            comments.append(src[i:j]); out.append(" " * (j - i)); i = j
        elif two == "/*":
            j = src.find("*/", i + 2)
            j = n if j < 0 else j + 2
            comments.append(src[i:j]); out.append(re.sub(r"[^\n]", " ", src[i:j])); i = j
        elif c in "'\"":
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == "\\" else 1
            strings.append(src[i + 1:j]); out.append(src[i:j + 1] if keep_strings else c + re.sub(r"[^\n]", " ", src[i + 1:j]) + c); i = j + 1
        elif src.startswith("<<<", i):
            m = re.match(r"<<<[ \t]*(['\"]?)([A-Za-z_]\w*)\1\r?\n", src[i:])
            if not m:
                out.append(c); i += 1; continue
            end = re.search(r"\n[ \t]*" + m.group(2) + r"\b", src[i + m.end():])
            j = n if not end else i + m.end() + end.end()
            strings.append(src[i:j]); out.append(re.sub(r"[^\n]", " ", src[i:j])); i = j
        else:
            out.append(c); i += 1
    return "".join(out), comments, strings


def zone_of(f):
    p = f.split(os.sep)
    return p[1] if p[0] == "src" and len(p) > 2 else None


@rule
def strict_types():
    for f in PHPFILES:
        s = rd(f)
        code = strip_php(s or "")[0]
        if not re.match(r"\s*<\?php\s+declare\(\s*strict_types\s*=\s*1\s*\)\s*;", code):
            fail("strict-types", "%s does not open with declare(strict_types=1);" % f)
        if re.search(r"strict_types\s*=\s*0", code):
            fail("strict-types", "%s switches strict_types off" % f)
    if sum(1 for f in PHPFILES if f.startswith("src" + os.sep)) < 15:
        fail("strict-types", "fewer than 15 source files found (an empty or unfound tree proves nothing)")


SUPPRESS_C = re.compile(r"(?i)phpstan-?\s*ignore|@phpstan-|psalm-suppress|codeCoverageIgnore|infection-ignore|@noinspection|php-cs-fixer:\s*(ignore|disable)|@formatter|@SuppressWarnings|@codingStandard|@mago")
SUPPRESS_CODE = re.compile(r"(?<![\w$@])@\s*[\\\w$(]|\b(error_reporting|ini_set|set_error_handler|assert_options|ini_restore|set_exception_handler)\s*\(")


@rule
def suppressions():
    for f in PHPFILES:
        code, comments, _ = strip_php(rd(f) or "")
        for c in comments:
            if SUPPRESS_C.search(c):
                fail("suppressions", "%s: a suppression comment: %s" % (f, c.strip()[:60]))
        m = SUPPRESS_CODE.search(code)
        if m:
            fail("suppressions", "%s: `%s` (error silencing or runtime tool control)" % (f, m.group(0).strip()))


USE = re.compile(r"\buse\s+(?:function\s+|const\s+)?([^;(]+);")
QNAME = re.compile(r"(?<![\w$>:])\\?[A-Za-z_]\w*(?:\\[A-Za-z_]\w*)+")
DYNAMIC = re.compile(r"\b(Reflection\w*|class_exists|interface_exists|enum_exists|method_exists|property_exists|call_user_func(?:_array)?|eval|include(?:_once)?|require(?:_once)?|unserialize|constant|extract|get_class_methods|array_map|usort|spl_autoload_register|class_alias|getenv|putenv|ini_get|get_cfg_var|file_get_contents|fopen|fwrite|time|microtime|hrtime|date|rand|mt_rand|random_int|random_bytes|uniqid|sleep|usleep|curl_\w+|header|error_log)\s*\(|\bnew\s+\$|\$\w+\s*::|\$\w+\s*\(|\$(_ENV|_SERVER|GLOBALS|_GET|_POST|_COOKIE|_FILES)\b|\bnamespace\s*\\|\bfloat\b|\bdouble\b|\b\d+\.\d+\b|\bstatic\s+\$|\bglobal\s+\$")
ALLOWED = {"Core": ("App\\Core",), "Orchestration": ("App\\Core", "App\\Orchestration"), "Shell": ("App\\Core", "App\\Orchestration", "App\\Shell", "Psr", "OpenTelemetry", "Nyholm")}


def pre(name, prefixes):
    return any(name == p or name.startswith(p + "\\") for p in prefixes)


def deps(code):
    """every class-like name a file refers to, resolved: use imports (groups, aliases) + FQNs + namespace-relative"""
    ns = re.search(r"\bnamespace\s+([\w\\]+)\s*;", code)
    ns = ns.group(1) if ns else ""
    body = re.sub(r"\bnamespace\s+[\w\\]+\s*;", "", code)
    alias, names = {}, set()
    for u in USE.findall(body):
        u = u.strip()
        g = re.match(r"([\w\\]+)\\\{(.*)\}\s*$", u, re.S)
        items = [(g.group(1) + "\\" + x.strip(), None) for x in g.group(2).split(",")] if g else [(x.strip(), None) for x in u.split(",")]
        for it, _ in items:
            m = re.match(r"\\?([\w\\]+)(?:\s+as\s+(\w+))?$", it)
            if not m:
                names.add("?" + it); continue
            full = m.group(1)
            alias[m.group(2) or full.split("\\")[-1]] = full
            names.add(full)
    body = USE.sub(" ", body)
    for q in QNAME.findall(body):
        if q.startswith("\\"):
            names.add(q[1:])
        else:
            first = q.split("\\")[0]
            names.add(alias[first] + q[len(first):] if first in alias else (ns + "\\" + q if ns else q))
    return ns, names


@rule
def zones():
    r = "zones"
    tops = {f.split(os.sep)[1] for f in PHPFILES if f.startswith("src" + os.sep) and len(f.split(os.sep)) > 2}
    rootfiles = [f for f in PHPFILES if f.startswith("src" + os.sep) and len(f.split(os.sep)) == 2]
    if tops != {"Core", "Orchestration", "Shell"} or rootfiles:
        fail(r, "src/ must hold exactly the zones Core, Orchestration, Shell (found %s, loose files %s)" % (sorted(tops), rootfiles))
    for f in PHPFILES:
        z = zone_of(f)
        if z not in ALLOWED:
            continue
        code = strip_php(rd(f) or "")[0]
        ns, names = deps(code)
        want = "App\\" + z + "".join("\\" + p for p in f.split(os.sep)[2:-1])
        if ns != want:
            fail(r, "%s: namespace %r does not follow its path (%r)" % (f, ns, want))
        for nme in sorted(names):
            if nme.startswith("?") or ("\\" in nme and not pre(nme, ALLOWED[z])):
                fail(r, "%s (%s zone) depends on %s" % (f, z, nme))
        if z in ("Core", "Orchestration"):
            for s in strip_php(rd(f) or "")[2]:
                if re.search(r"\b(App|Psr|OpenTelemetry|Nyholm)\\", s):
                    fail(r, "%s: a class name in a string literal (loading by name): %s" % (f, s[:40]))
            m = DYNAMIC.search(code)
            if m and not (z == "Core" and False):
                fail(r, "%s (%s zone): `%s` is dynamic, impure, a float or reads the environment" % (f, z, m.group(0).strip()[:30]))
    if not any(zone_of(f) == "Core" for f in PHPFILES):
        fail(r, "no Core files found")


@rule
def config_one_place():
    hits = []
    for f in PHPFILES:
        if not f.startswith(("src" + os.sep, "public" + os.sep)):
            continue
        code = strip_php(rd(f) or "")[0]
        if re.search(r"\b(getenv|putenv|ini_get|get_cfg_var)\s*\(|\$(_ENV|_SERVER|GLOBALS)\b", code):
            hits.append(f)
    if hits != ["src/Shell/Config.php"]:
        fail("config-one-place", "the process environment may be read in src/Shell/Config.php only (found in %s)" % hits)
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
    "boundaries": "deptrac analyse --config-file=deptrac.yaml --no-progress --fail-on-uncovered",
    "test": "phpunit --configuration phpunit.xml.dist",
    "coverage": "PROP_RUNS=20 XDEBUG_MODE=coverage phpunit --configuration phpunit.xml.dist --coverage-xml=build/coverage/coverage-xml --log-junit=build/coverage/junit.xml",
    "mutation": ["@coverage", "PROP_RUNS=20 infection --configuration=infection.json5 --coverage=build/coverage --skip-initial-tests --threads=2 --no-progress --min-msi=90 --min-covered-msi=95 --show-mutations=0"],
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
        for k in ("scripts",):
            if k in p and n not in ("phpstan/phpstan",):
                pass
    if (d.get("config", {}).get("allow-plugins") or {}) != {n: False for n in plugins}:
        fail("plugins-allowlist", "config.allow-plugins must list every locked composer-plugin (%s) and set each to false" % sorted(plugins))
    if lock.get("minimum-stability") != "stable" or lock.get("prefer-stable") not in (False, None) and False:
        fail(r, "minimum-stability must be stable")
    if lock.get("platform", {}).get("php") != "~8.6.0":
        fail(r, "lock platform php must be ~8.6.0")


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
    allowed = {"level": "max", "paths": ["src", "tests", "public"], "treatPhpDocTypesAsCertain": "false", "reportUnmatchedIgnoredErrors": "true", "checkTooWideReturnTypesInProtectedAndPublicMethods": "true", "checkUninitializedProperties": "true", "checkImplicitMixed": "true", "checkBenevolentUnionTypes": "true", "checkMissingCallableSignature": "true", "featureToggles": {"internalTag": "true"}, "scanFiles": ["stubs/frankenphp.stub"]}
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
    comp = json.loads(rd("composer.json") or "{}").get("scripts", {}).get("boundaries", "")
    if "--fail-on-uncovered" not in comp:
        fail(r, "the boundaries script must run deptrac with --fail-on-uncovered")


@rule
def quality_configs():
    r = "quality-configs"
    inf = jload("infection.json5", r)
    if isinstance(inf, dict):
        want = {"$schema": "vendor/infection/infection/resources/schema.json", "source": {"directories": ["src/Core", "src/Orchestration"]}, "phpUnit": {"configDir": "."}, "logs": {"text": "build/infection.log"}, "tmpDir": "build/infection", "mutators": {"@default": True}, "minMsi": 90, "minCoveredMsi": 95, "testFramework": "phpunit", "timeout": 10}
        if inf != want:
            fail("mutation-threshold", "infection.json5 differs from the pinned config (minMsi 90, minCoveredMsi 95, domain zones as source, default mutators, no ignore lists)")
    try:
        x = ET.fromstring(rd("phpunit.xml.dist") or "")
    except ET.ParseError as e:
        fail(r, "phpunit.xml.dist is not XML: %s" % e); return
    need = {"bootstrap": "vendor/autoload.php", "failOnWarning": "true", "failOnRisky": "true", "failOnDeprecation": "true", "failOnNotice": "true", "failOnEmptyTestSuite": "true", "beStrictAboutOutputDuringTests": "true"}
    for k, v in need.items():
        if x.get(k) != v:
            fail(r, "phpunit.xml.dist: %s must be %s" % (k, v))
    suites = {s.get("name"): [d.text for d in s] for s in x.iter("testsuite")}
    if suites != {"unit": ["tests/Unit"], "contract": ["tests/Contract"], "architecture": ["tests/Architecture"]}:
        fail(r, "phpunit.xml.dist: the three lanes must be exactly tests/Unit, tests/Contract, tests/Architecture")
    for bad in ("php", "extensions", "groups", "coverage"):
        if x.find(bad) is not None:
            fail(r, "phpunit.xml.dist: <%s> is refused (it changes what runs)" % bad)
    cs = strip_php(rd(".php-cs-fixer.dist.php") or "", True)[0]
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
# PINS-BEGIN
PINS = {
    ".github/workflows/php-unit.yml": "6fdee1f381b122454fca6b398b0790f9f7fb9b056b72b8667c7c2d23b2bd4002",
    ".gitignore": "7687dd92804852c195060ceea18edecb58b4130ae6449dc6b363f9e4ca08634e",
    ".php-cs-fixer.dist.php": "bfe131ed35f1384814f60e0ee991fef620d56a6d84e3c0b06badee1968a9d887",
    "Dockerfile": "36d45f602c45b13b059041da0df5de5ffc2870f9839b05fa082c8e8ff02956e0",
    "Makefile": "c5803a4f1d3f640b61b0656d088cf20c7ee865501da660d4c640ace2d46535a2",
    "deptrac.yaml": "71491aa602f7fc6c43c20fc02f50ba54aa8342eb18915c8a4ffe783c6eb361ef",
    "docker/Caddyfile": "6bf1eb5a3c9d27c1b1192537926e3a6d6d0621e35c2ce9121ddac3d7c7a14370",
    "docker/php-prod.ini": "f1c3b7aca7d79a0c7bf3efe3d7a63af4778136987c19fe0c6641ad56409c51a1",
    "gates/image.sh": "1fb86480a7f159dc3efb16ec7d1ae5c72406c458fe5fc71556f474711f743d82",
    "gates/in-php.sh": "6172423bf418d7a63b8b3c25e4ee7086c9a64cc1781bf2eb109d99e3a5755c5f",
    "gates/unit-check.sh": "c800cd0aee24574ca9d03a4e4e5ed68fa0a1776837d9bf815501cecfa69c9f32",
    "image.lock": "ab8793bdb47aee7661dce0dbac73cc5bebe6b15a18794298c8d132d71a2e11c9",
    "infection.json5": "5ec7d277a023279b3e62d99c07c0cf10e0b3e8bf473df2d658f2d92a457c2e6d",
    "phpstan.neon": "55fd5910e0b239e37ad6b281cc35ab6641eccffc01da27c88c5decb5de201e47",
    "phpunit.xml.dist": "8e8ff7cda4884ebdea66fe814f308c2c3492aec37d5e71f7222103972fde6a89",
    "stubs/frankenphp.stub": "8e8e8f1f881f30b52c4e12da9d1cf9d8ca5c0f34eab0a67e89860c333e6f09c7",
    "unit.mk": "e7e89636ecb01e78a60c81209eaeaa8d1bc1ce0f540214384a6f653d618c5876"
}
# PINS-END

DF_OK = [
    r"ARG (PHP_IMAGE|COMPOSER_IMAGE)",
    r"FROM \$\{COMPOSER_IMAGE\} AS composer", r"FROM \$\{PHP_IMAGE\} AS (dev|vendor|runtime)",
    r"RUN apk add --no-cache bash && install-php-extensions mbstring xdebug/xdebug@[0-9a-f]{40}",
    r"ENV XDEBUG_MODE=off", r"COPY --from=composer /usr/bin/composer /usr/local/bin/composer",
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
        if re.search(r"(?i)\blatest\b|curl|wget|\| ?sh|--privileged", i) or i.startswith("ADD "):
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
                if run not in (GUARD, "make check-fast", "make verify"):
                    fail(r, "job %s: run step outside the allowlist: %s" % (jn, run[:70]))
        runs = [" ".join(st.get("run", "").split()) for st in j.get("steps", [])]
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


PIN_FILES = ["Makefile", "unit.mk", "Dockerfile", "image.lock", ".gitignore", "gates/in-php.sh", "gates/image.sh", "gates/unit-check.sh", ".github/workflows/php-unit.yml", "docker/php-prod.ini", "docker/Caddyfile", "phpstan.neon", "deptrac.yaml", "infection.json5", "phpunit.xml.dist", ".php-cs-fixer.dist.php", "stubs/frankenphp.stub"]


def norm(rel):
    """slot tokens normalised: none of the pinned files carries one (the assembler replaces <SERVICE> and <OWNER>
    literally, and these files never name them), so the hash is the file's bytes with CRLF folded"""
    return hashlib.sha256((rd(wf_rel() if rel == WF else rel) or "").replace("\r\n", "\n").encode()).hexdigest()


@rule
def pinned_infrastructure():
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
    if "--print-pins" in sys.argv:
        print(json.dumps({r: norm(r) for r in PIN_FILES}, indent=4, sort_keys=True)); return 0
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
