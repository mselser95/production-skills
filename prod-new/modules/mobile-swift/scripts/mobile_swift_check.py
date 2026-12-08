#!/usr/bin/env python3
"""mobile-swift module check: static, hermetic, no swift, no docker, no network. `mobile_swift_check.py [MODULE_DIR]` (default: this module).
Reads the module, and a few files of its siblings (the layout `prod-new/modules/<id>`): design-system (the token source) and web-react
(the recorded API answers and the error wording the Swift client must match). Prints `FAIL <rule>: <message>` per finding and a last line
`mobile-swift-check: <rules> rules, <n> findings`; exit 0 clean, 1 findings, 2 cannot run. `--print-tokens [MODULE_DIR]` prints Tokens.swift."""
import json
import os
import re
import sys

ARGS = [a for a in sys.argv[1:] if not a.startswith("--")]
MOD = os.path.abspath(ARGS[0] if ARGS else os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
MODULES = os.path.dirname(MOD)
APP = "apps/mobile-swift"
DS_JSON = os.path.join(MODULES, "design-system", "packages", "tokens", "src", "json")
WR_API = os.path.join(MODULES, "web-react", "packages", "api-client", "fixtures")
WR_NOTICE = os.path.join(MODULES, "web-react", "apps", "web", "src", "ErrorNotice.tsx")
findings = []


def fail(rule, msg):
    findings.append("FAIL %s: %s" % (rule, msg))


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None


def m(rel):
    return read(os.path.join(MOD, rel))


def all_files():
    out = []
    for dp, dn, fn in os.walk(MOD):
        for f in fn:
            out.append(os.path.relpath(os.path.join(dp, f), MOD))
    return sorted(out)


# ---- the token source: resolve, compare, render (the same code makes Tokens.swift and checks it) ------------------------------------
WANTED_COLORS = [
 "color.action.primary.default","color.action.primary.hover","color.action.primary.pressed","color.action.primary.disabled",
 "color.action.secondary.default","color.action.secondary.hover","color.action.secondary.pressed","color.action.secondary.disabled",
 "color.action.destructive.default","color.action.destructive.hover","color.action.destructive.pressed","color.action.destructive.disabled",
 "color.text.primary","color.text.secondary","color.text.onAction","color.text.disabled","color.text.negative",
 "color.border.default","color.border.focus","color.surface.page","color.surface.raised"]
WANTED_DIMS = [
 "space.inset.xs","space.inset.sm","space.inset.md","space.inset.lg","space.inset.xl",
 "space.inline.xs","space.inline.sm","space.inline.md","space.inline.lg",
 "space.stack.xs","space.stack.sm","space.stack.md","space.stack.lg",
 "radius.sm","radius.md","radius.lg","borderWidth.thin","borderWidth.medium",
 "controlHeight.sm","controlHeight.md","controlHeight.lg","controlHeight.xl",
 "fontSize.sm","fontSize.md","fontSize.lg","fontSize.xl","fontSize.2xl","lineHeight.tight","motion.duration.fast"]
def load(src):
    j=lambda n: json.load(open(os.path.join(src,n),encoding="utf-8"))
    return j("primitives.json"), j("color.semantic.json"), j("dimensions.json")
def walk(tree, path):
    node=tree
    for part in path.split("."):
        node=node[part]
    return node["$value"]
def resolve(prim, v):
    while isinstance(v,str) and v.startswith("{"):
        v=walk(prim, v[1:-1]) if v[1:].split(".")[0] in prim else None
    return v
def to_pt(v):
    m=re.fullmatch(r"(-?[0-9.]+)(rem|px)",v)
    n=float(m.group(1))*(16 if m.group(2)=="rem" else 1)
    return n
def expected(src):
    prim,sem,dim=load(src); out={}
    for theme in ("light","dark"):
        for p in WANTED_COLORS:
            v=resolve(prim,walk(sem[theme],p)); out[theme+"."+p]=int(v[1:],16)
    for p in WANTED_DIMS:
        v=walk(dim,p)
        while isinstance(v,str) and v.startswith("{"): v=walk(prim,v[1:-1])
        if p.startswith("motion"): out[p]=float(v[:-2])/1000
        elif p.startswith("lineHeight"): out[p]=float(v)
        else: out[p]=to_pt(v)
    return out
def num(x):
    return repr(int(x)) if float(x)==int(x) else repr(x)
def camel(path):
    parts=path.split(".")
    if parts[0] in("light","dark"): parts=parts[1:]
    if parts[0]=="color": parts=parts[1:]
    s=parts[0]+"".join(x[:1].upper()+x[1:] for x in parts[1:])
    return ("_"+s) if s[0].isdigit() else s
def render(exp):
    L=["// VENDORED from the design system's token source (design-system/packages/tokens/src/json). Do not edit by hand:",
       "// `scripts/mobile-swift-check.sh --print-tokens` prints this file, and the module check fails when any value differs from the source.",
       "// One `// token <path>` marker per value; colours are sRGB 0xRRGGBB, lengths are points (1rem = 16), times are seconds.","",
       "public struct TokenColor: Equatable, Sendable {","  public let hex: Int","  public init(hex: Int) { self.hex = hex }",
       "  public var red: Double { Double((hex >> 16) & 0xFF) / 255 }","  public var green: Double { Double((hex >> 8) & 0xFF) / 255 }",
       "  public var blue: Double { Double(hex & 0xFF) / 255 }","}","","public enum Tokens {"]
    for theme in ("light","dark"):
        L.append("  public enum %s {"%theme.capitalize())
        for p in WANTED_COLORS:
            k=theme+"."+p
            L.append("    public static let %s = TokenColor(hex: 0x%06X)  // token %s"%(camel(k),exp[k],k))
        L.append("  }")
    for grp in ("space","radius","borderWidth","controlHeight","fontSize","lineHeight","motion"):
        L.append("  public enum %s {"%(grp[:1].upper()+grp[1:]))
        for p in [w for w in WANTED_DIMS if w.split(".")[0]==grp]:
            rest=".".join(p.split(".")[1:])
            nm=re.sub(r"\.(\w)",lambda m:m.group(1).upper(),rest)
            if nm[0].isdigit(): nm="_"+nm
            L.append("    public static let %s: Double = %s  // token %s"%(nm,num(exp[p]),p))
        L.append("  }")
    L.append("}"); return "\n".join(L)+"\n"


def strip_swift(text):
    """Blank comments and string contents (newlines kept). Used on the views, where string interpolation is refused, so no code hides in one."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if text.startswith("//", i):
            while i < n and text[i] != "\n":
                out.append(" "); i += 1
        elif text.startswith("/*", i):
            depth = 0
            while i < n:
                if text.startswith("/*", i):
                    depth += 1; out.append("  "); i += 2
                elif text.startswith("*/", i):
                    depth -= 1; out.append("  "); i += 2
                    if depth == 0:
                        break
                else:
                    out.append("\n" if text[i] == "\n" else " "); i += 1
        elif c == '"':
            multi = text.startswith('"""', i)
            q = '"""' if multi else '"'
            out.append(q); i += len(q)
            while i < n and not text.startswith(q, i):
                if text[i] == "\\":
                    out.append("  "); i += 2
                else:
                    out.append("\n" if text[i] == "\n" else " "); i += 1
            out.append(q); i += len(q)
        else:
            out.append(c); i += 1
    return "".join(out)


RULE_NAMES = ("closed-world", "module-json", "pins", "image-pin", "package", "layering", "tokens", "token-sync", "wrapper", "gates", "workflow",
              "no-schedule", "views", "a11y", "security", "privacy", "dependencies", "guard", "fixtures", "wording", "no-skip", "docs", "xcode-shell", "theme", "xcode-products", "availability")


def swift_files(prefix):
    return [f for f in all_files() if f.startswith(APP + "/" + prefix) and f.endswith(".swift")]


def closed_world():
    want = (m("scripts/module-files.txt") or "").split()
    have = all_files()
    for extra in sorted(set(have) - set(want)):
        fail("closed-world", "file %s is not in scripts/module-files.txt (the module is a closed list)" % extra)
    for gone in sorted(set(want) - set(have)):
        fail("closed-world", "required file %s is missing" % gone)
    if sorted(want) != want:
        fail("closed-world", "scripts/module-files.txt is not sorted")
    for bad in have:
        if re.search(r"(^|/)(\.build|\.cache|\.swiftpm|DerivedData|xcuserdata|node_modules)(/|$)|\.xcodeproj(/|$)|\.DS_Store$|(^|/)Package\.resolved$", bad):
            fail("closed-world", "build output, cache, Xcode user data or a lockfile in the module: %s" % bad)


def module_json():
    try:
        d = json.loads(m("module.json") or "")
    except ValueError:
        return fail("module-json", "module.json is not JSON")
    if d.get("id") != "mobile-swift":
        fail("module-json", "id must be mobile-swift")
    if d.get("requires") != ["monorepo-root", "design-system"]:
        fail("module-json", "requires must be exactly monorepo-root, design-system (the tokens are vendored from the design system)")
    if d.get("placement") != {".github/workflows/mobile-swift.yml": "root", "apps/**": "root"}:
        fail("module-json", "placement must be exactly the one workflow and apps/** at the root")
    if d.get("units") != [{"id": "mobile-swift", "kind": "app", "language": "swift", "path": "apps/mobile-swift"}]:
        fail("module-json", "units must be exactly the one app unit mobile-swift (kind app, language swift, path apps/mobile-swift)")
    if set(d.get("exclude", [])) != {"README.md", "scripts/**"}:
        fail("module-json", "exclude must be README.md and scripts/**")
    if d.get("slots") != {}:
        fail("module-json", "the module declares no slot")


def readme_pins():
    r = m("README.md") or ""
    blk = re.search(r"```pins\n(.*?)```", r, re.S)
    out = {}
    for line in (blk.group(1).splitlines() if blk else []):
        k, _, v = line.partition(" ")
        out[k] = v.strip()
    return out


def pins():
    p = readme_pins()
    lock = m(APP + "/image.lock") or ""
    img = re.search(r"^SWIFT_IMAGE=(\S+)$", lock, re.M)
    pkg = m(APP + "/Package.swift") or ""
    if not p:
        return fail("pins", "README.md has no ```pins block")
    if not img or p.get("image") != img.group(1):
        fail("pins", "README pin `image` differs from image.lock")
    tv = re.search(r"^// swift-tools-version: (\S+)$", pkg, re.M)
    if not tv or p.get("tools-version") != tv.group(1):
        fail("pins", "README pin `tools-version` differs from Package.swift")
    if img and not img.group(1).startswith("swift:%s-" % p.get("swift", "?")):
        fail("pins", "the image tag does not carry the pinned toolchain version %s" % p.get("swift"))
    if p.get("language-mode") != "6" or ".v6" not in pkg or "swiftLanguageModes: [.v6]" not in pkg:
        fail("pins", "the language mode must be 6 (README and Package.swift)")
    for rel in ("README.md", APP + "/README.md"):
        if "6.4.3" not in (m(rel) or "") and p.get("swift") == "6.4.3":
            fail("pins", "%s does not name the toolchain version" % rel)


def image_pin():
    lock = m(APP + "/image.lock") or ""
    lines = [l for l in lock.splitlines() if l and not l.startswith("#")]
    if len(lines) != 1 or not re.fullmatch(r"SWIFT_IMAGE=swift:[0-9]+\.[0-9]+\.[0-9]+-noble@sha256:[0-9a-f]{64}", lines[0]):
        fail("image-pin", "image.lock must hold exactly one line: SWIFT_IMAGE=swift:<x.y.z>-noble@sha256:<64 hex> (the official image, a digest, no floating tag)")


def package():
    pkg = m(APP + "/Package.swift") or ""
    if "dependencies: []" not in pkg or re.search(r"\.package\s*\(", pkg):
        fail("package", "Package.swift must declare `dependencies: []` and no .package( (zero third-party packages)")
    if ".treatAllWarnings(as: .error)" not in pkg:
        fail("package", "every target must treat warnings as errors")
    if "unsafeFlags" in pkg:
        fail("package", "unsafeFlags is refused")
    if len(re.findall(r"swiftSettings: strict", pkg)) != 10:
        fail("package", "every one of the 10 targets must carry `swiftSettings: strict` (warnings as errors)")
    got = re.findall(r"\.(target|testTarget)\(\s*name: \"(\w+)\"(?:,\s*dependencies: \[([^\]]*)\])?", pkg)
    graph = {n: sorted(re.findall(r'"(\w+)"', deps)) for _, n, deps in got}
    want = {"Core": [], "DesignTokens": [], "Data": ["Core"], "Presentation": ["Core", "DesignTokens", "Data"], "App": ["DesignTokens", "Presentation"],
            "CoreTests": ["Core"], "DataTests": ["Core", "Data"], "PresentationTests": ["Core", "DesignTokens", "Presentation"],
            "DesignTokensTests": ["DesignTokens"], "GuardTests": []}
    want = {k: sorted(v) for k, v in want.items()}
    if graph != want:
        fail("package", "the target graph is not the layered one: found %r" % graph)
    for t in ("Sources/Core", "Sources/Data", "Sources/Presentation", "Sources/DesignTokens", "Sources/App", "Xcode"):
        if not [f for f in all_files() if f.startswith(APP + "/" + t + "/")]:
            fail("package", "no sources under %s" % t)


ALLOWED_IMPORTS = {"Core": set(), "DesignTokens": set(), "Data": {"Core", "Foundation", "FoundationNetworking"},
                   "Presentation": {"Core", "Data", "DesignTokens"}, "App": {"Presentation", "DesignTokens", "SwiftUI"}}


def layering():
    for f in swift_files("Sources/"):
        target = f.split("/")[3]
        ok = ALLOWED_IMPORTS.get(target)
        if ok is not None and f == APP + "/Sources/App/A11y.swift":
            ok = ok | {"Accessibility"}  # the one system module a platform may need, in the one file that renders accessibility
        if ok is None:
            fail("layering", "%s is not in a known target" % f); continue
        for i, line in enumerate(strip_swift(m(f) or "").splitlines(), 1):
            mm = re.match(r"\s*(?:@\w+\s+)*import\s+(?:\w+\s+)?([A-Za-z_]\w*)", line)
            if mm and mm.group(1) not in ok:
                fail("layering", "%s:%d: %s may not import %s" % (f, i, target, mm.group(1)))


def tokens():
    try:
        exp = expected(DS_JSON)
    except (OSError, KeyError, ValueError, TypeError, AttributeError) as e:
        return fail("tokens", "cannot read the design system's token source (%s)" % type(e).__name__)
    text = m(APP + "/Sources/DesignTokens/Tokens.swift") or ""
    seen = {}
    for mm in re.finditer(r"= (?:TokenColor\(hex: 0x([0-9A-Fa-f]{6})\)|(-?[0-9.]+))  // token (\S+)$", text, re.M):
        seen[mm.group(3)] = int(mm.group(1), 16) if mm.group(1) else float(mm.group(2))
    for k in sorted(set(exp) - set(seen)):
        fail("tokens", "token %s is in the design system's source set and not vendored" % k)
    for k in sorted(set(seen) - set(exp)):
        fail("tokens", "vendored token %s is not in the wanted set" % k)
    for k in sorted(set(exp) & set(seen)):
        if abs(exp[k] - seen[k]) > 1e-9:
            fail("tokens", "token %s drifted: the design system says %s, Tokens.swift has %s" % (k, exp[k], seen[k]))


def token_sync():
    try:
        want = render(expected(DS_JSON))
    except (OSError, KeyError, ValueError, TypeError, AttributeError):
        return
    if (m(APP + "/Sources/DesignTokens/Tokens.swift") or "") != want:
        fail("token-sync", "Tokens.swift is not byte-equal to `mobile-swift-check.sh --print-tokens` (regenerate it; never edit it by hand)")


def wrapper():
    raw = m(APP + "/gates/in-swift.sh") or ""
    t = "\n".join(l for l in raw.splitlines() if not l.lstrip().startswith("#"))
    must = [
        (r'net="\$\{SWIFT_NETWORK:-none\}"', "the network defaults to none"),
        (r'-v "\$unit:/src:ro"', "the sources are mounted read-only"),
        (r'-v "\$build:/build"', "a separate writable build directory"),
        (r"--cidfile \"\$cidd/cid\"", "a cidfile"), (r'cidd="\$\(mktemp -d ', "the cidfile directory is a private mktemp"),
        (r'case "\$\(cd "\$cidd" && pwd -P\)/" in "\$\(cd "\$unit" && pwd -P\)"/\*\)', "a refusal when the cidfile directory is inside the mounted unit"),
        (r"\[\[ \$id =~ \^\[0-9a-f\]\{64\}\$ \]\]", "the 64-hex validation of the container id"),
        (r'docker rm -f "\$id"', "removal by id"), (r"trap 'on_signal 143' TERM", "TERM forwarding"), (r"kill -s TERM \"\$child\"", "TERM forwarded to the client"),
        (r"--cpus 2", "--cpus 2"), (r"--memory 6g", "--memory 6g"), (r"--pids-limit 1024", "--pids-limit 1024"), (r"--cap-drop ALL", "--cap-drop ALL"),
        (r"--security-opt no-new-privileges", "no-new-privileges"), (r'--user "\$\(id -u\):\$\(id -g\)"', "a non-root user"),
        (r"\^\[a-z0-9\]\[a-z0-9\./_:-\]\*@sha256:\[0-9a-f\]\{64\}\$", "the 64-hex digest validation of the image"),
        (r'exit "\$rc"', "the exit code is preserved"), (r"run_fg \"\$\{cmd\[@\]\}\"", "the client runs in the background and is waited for"),
    ]
    for pat, what in must:
        if not re.search(pat, t):
            fail("wrapper", "in-swift.sh lacks %s" % what)
    for bad in (r"--privileged", r"docker\.sock", r"--network[ =]host", r"docker (stop|kill)\b", r"--pid[ =]host", r"-v /:"):
        if re.search(bad, t):
            fail("wrapper", "in-swift.sh contains %s" % bad)
    rms = re.findall(r"docker\s+rm\b[^\n]*", t)
    if len(rms) != 1 or not rms[0].startswith('docker rm -f "$id" >/dev/null 2>&1'):
        fail("wrapper", "the only removal allowed is `docker rm -f \"$id\"` (by validated id, never by name): found %r" % rms)
    if re.search(r"docker rm [^\n]*\$\{?(IN_SWIFT_NAME|name)", t):
        fail("wrapper", "a container is removed by name")
    for rel in all_files():
        if rel.endswith((".md", ".json", ".txt")) or rel.startswith(APP + "/Sources") or rel.startswith(APP + "/Tests"):
            continue
        s = m(rel) or ""
        if re.search(r"\bdocker run\b", s) and rel != APP + "/gates/in-swift.sh" and "--cidfile" not in s and not rel.endswith("selftest.sh"):
            fail("wrapper", "%s runs a container without a cidfile" % rel)


def gates():
    t = m(APP + "/Makefile") or ""
    for pat, what in [(r"SWIFT := gates/in-swift\.sh swift\n", "every gate through the wrapper"),
                      (r"build:\n\ttimeout 590 \$\(SWIFT\) build \$\(SCRATCH\) -Xswiftc -warnings-as-errors\n", "build with warnings as errors"),
                      (r"test:\n\ttimeout 590 \$\(SWIFT\) test \$\(SCRATCH\) -Xswiftc -warnings-as-errors\n", "test with warnings as errors"),
                      (r"lint:\n\ttimeout 110 \$\(SWIFT\) format lint --strict --recursive Sources Tests Xcode Package\.swift\n", "swift format lint --strict over every Swift file"),
                      (r"check-fast: lint build\n", "check-fast = lint + build"), (r"verify: check-fast test\n", "verify = check-fast + test"),
                      (r"gates: verify\n", "the gates target")]:
        if not re.search(pat, t):
            fail("gates", "Makefile lacks %s" % what)
    if "SWIFT_NETWORK" in t or "bridge" in t:
        fail("gates", "no Makefile target may enable the network")


def workflow():
    t = "\n".join(l for l in (m(".github/workflows/mobile-swift.yml") or "").splitlines() if not l.lstrip().startswith("#"))
    if not re.search(r"^permissions:\n  contents: read\n", t, re.M):
        fail("workflow", "permissions must be exactly contents: read at the top")
    for mm in re.finditer(r"uses: (\S+)", t):
        if not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", mm.group(1)):
            fail("workflow", "action %s is not pinned by a 40-hex SHA" % mm.group(1))
    if "persist-credentials: false" not in t:
        fail("workflow", "checkout must not persist credentials")
    if not re.search(r"(?m)^\s+run: make gates$", t) or "working-directory: apps/mobile-swift" not in t:
        fail("workflow", "the job must run `make gates` in apps/mobile-swift")
    if re.search(r"macos|windows|self-hosted", t, re.I):
        fail("workflow", "the workflow runs on Linux only: the macOS lane is documentation")
    if re.search(r"\$\{\{\s*secrets\.", t):
        fail("workflow", "no secrets")


def no_schedule():
    for rel in all_files():
        t = m(rel) or ""
        if rel.endswith((".md", ".py", ".sh")):
            continue
        if re.search(r"(?m)^\s*schedule:|\bcron:", t):
            fail("no-schedule", "%s declares a schedule: the module runs on pull requests and pushes only" % rel)


TOKEN_RX = re.compile(r"[A-Za-z_]\w*|\$\d+|\d+|[-+*/%<>=!&|?^~]+|\.|[(){}\[\],:;@#\\]")
SWIFTUI = {"accessibilityAddTraits", "accessibilityElement", "accessibilityHint", "accessibilityIdentifier", "accessibilityLabel",
           "accessibilityValue", "background", "button", "clipShape", "colorScheme", "contain", "font", "foregroundStyle", "frame",
           "header", "ignore", "infinity", "isButton", "isHeader", "isStaticText", "leading", "overlay", "padding", "post", "stroke",
           "system", "task", "title2", "updatesFrequently", "horizontal", "vertical", "formUnion", "reduce", "Announcement", "red", "green", "blue", "appearance", "disabled", "_viewState", "init"}
BANNED_KW = {"guard", "for", "while", "repeat", "defer", "do", "try", "throw", "catch", "else", "where", "as", "is"}


def declared_names(prefixes):
    names = set()
    for f in all_files():
        if f.endswith(".swift") and any(f.startswith(APP + "/Sources/" + p + "/") for p in prefixes):
            code = strip_swift(m(f) or "")
            names |= set(re.findall(r"\b(?:let|var|func|case|enum|struct|protocol|class|typealias)\s+(\w+)", code))
            for grp in re.findall(r"\bcase\s+([\w, ]+?)\s*(?:\}|\n)", code):
                names |= {x.strip() for x in grp.split(",")}
    return names


def view_tokens(code):
    """Tokens (text, line) of the stripped code; `#if canImport(SwiftUI)` lines are dropped (the one allowed directive)."""
    out = []
    for ln, line in enumerate(code.splitlines(), 1):
        if re.fullmatch(r"\s*#(if canImport\(SwiftUI\)|endif)\s*", line):
            continue
        out += [(t, ln) for t in TOKEN_RX.findall(line)]
    return out


def views():
    api = declared_names(("Presentation", "DesignTokens"))
    allow = m(APP + "/Tests/GuardTests/AppAllowList.swift") or ""
    calls_blk = re.search(r"static let calls: Set<String> = \[(.*?)\]", allow, re.S)
    calls_ok = set(re.findall(r'"(\w+)"', calls_blk.group(1))) if calls_blk else set()
    if not calls_ok:
        fail("views", "AppAllowList.swift has no calls allow list")
    for f in swift_files("Sources/App/"):
        raw = m(f) or ""
        code = strip_swift(raw)
        adapter = f.endswith("/A11y.swift")
        if re.search(r"\\\(", raw):
            fail("views", "%s: no string interpolation in a view (it can hide logic)" % f)
        toks = view_tokens(code)
        local = set(re.findall(r"\b(?:let|var|func)\s+(\w+)", code))
        for i, (t, ln) in enumerate(toks):
            prev = toks[i - 1][0] if i else ""
            nxt = toks[i + 1][0] if i + 1 < len(toks) else ""
            where = "%s:%d" % (f, ln)
            if re.fullmatch(r"[-+*/%<>=!&|?^~]+", t):
                chain = t == "?" and nxt == "." and re.fullmatch(r"\w+|\)|\]", prev or "x") is not None
                opt_type = t == "?" and re.fullmatch(r"\w+|\]", prev or "-") is not None and nxt in (")", ",", "=", "{", "")
                if t not in ("=", "->") and not chain and not opt_type:
                    fail("views", "%s: the operator `%s` is logic; a view may only bind (=), type a function (->) and chain optionals (x?.y)" % (where, t))
            elif t in BANNED_KW and prev not in (".", "#"):
                fail("views", "%s: `%s` is logic; a view reads view-state and calls intents" % (where, t))
            elif t == "if" and prev not in (".", "#") and nxt not in ("let", "case"):
                fail("views", "%s: a plain `if` is logic (only `if let` / `if case`)" % where)
            elif t == "if" and prev not in (".", "#"):
                depth, j = 0, i + 1
                while j < len(toks) and not (toks[j][0] == "{" and depth == 0):
                    depth += toks[j][0] in ("(", "[")
                    depth -= toks[j][0] in (")", "]")
                    if toks[j][0] == "," and depth == 0:
                        fail("views", "%s: an `if` takes exactly ONE clause: a condition list (`,`) decides in the view" % where)
                        break
                    j += 1
            elif t == "switch" and prev != ".":
                j = i + 1
                while j < len(toks) and (re.fullmatch(r"\w+", toks[j][0]) or toks[j][0] == "."):
                    j += 1
                if j >= len(toks) or toks[j][0] != "{" or j == i + 1:
                    fail("views", "%s: a switch subject must be a plain path of names (no tuple, call or expression)" % where)
            elif t == "case" and prev != "if":
                j = i + 1
                pat = []
                while j < len(toks) and toks[j][0] != ":":
                    pat.append(toks[j][0]); j += 1
                if len(pat) != 2 or pat[0] != "." or not re.fullmatch(r"\w+", pat[1]):
                    fail("views", "%s: a case pattern must be exactly `.name:` (no tuple, payload, where or list)" % where)
            elif t == "." and nxt and re.fullmatch(r"[A-Za-z_]\w*", nxt) and (i == 0 or toks[i - 1][0] != "."):
                if nxt not in api and nxt not in SWIFTUI and nxt not in local:
                    fail("views", "%s: `.%s` is neither a Presentation/DesignTokens member nor a SwiftUI name this check knows: a view may not do data work" % (where, nxt))
                if nxt == "reduce" and not adapter:
                    fail("views", "%s: .reduce is data work (only A11y.swift, the renderer of trait data, may)" % where)
            elif t == ".." or (t == "." and nxt == "." ):
                fail("views", "%s: a range" % where)
        for i, (t, ln) in enumerate(toks):
            if re.fullmatch(r"[A-Za-z_]\w*", t) and i + 1 < len(toks) and toks[i + 1][0] == "(" and (i == 0 or toks[i - 1][0] not in (".", "func", "struct", "var", "let")):
                if t not in calls_ok and t not in ("if", "switch", "case", "in"):
                    fail("views", "%s:%d: the call `%s(` is not on the allow list of AppAllowList.swift: a view calls SwiftUI initialisers and the intents only" % (f, ln, t))
        joined = " ".join(t for t, _ in toks)
        for mm in re.finditer(r"\bTask \{(.*?)\}", joined):
            if not re.fullmatch(r" await intents \. \w+ \( \) ", mm.group(1)):
                fail("views", "%s: a Task closure may hold one `await intents.<intent>()` and nothing else" % f)
        if f.endswith("/RootView.swift"):
            want = ". task { model . observe { update in viewState = update . viewState announce ( update . announcement ) } await model . load ( ) }"
            if want not in joined:
                fail("views", "%s: the .task closure must be exactly the observe/announce/load binding" % f)
        if re.search(r"(?<![\w.$])[0-9]", code):
            fail("views", "%s: a numeric literal: every metric is a token" % f)
        if re.search(r"UIColor|NSColor|#colorLiteral|(?<![\w\)\]])\.(yellow|orange|purple|pink|gray|grey|black|white|cyan|mint|teal|indigo|brown|clear)\b|\bColor\.(red|green|blue|yellow|orange|purple|pink|gray|grey|black|white|cyan|mint|teal|indigo|brown|clear|primary|secondary)\b|(?<![\w\)\]])\.(red|green|blue)\b", code):
            fail("views", "%s: a raw colour: colours come from tokens" % f)
        if re.search(r"\.system\(\s*size\b|\.custom\(", code):
            fail("views", "%s: a fixed font size or custom font: text styles only (Dynamic Type)" % f)
        if re.search(r"#if (?!canImport\(SwiftUI\)\n)", raw) or ("#if canImport(SwiftUI)" not in raw):
            fail("views", "%s: the only conditional compilation allowed is #if canImport(SwiftUI), wrapping the whole file" % f)
    pm = m(APP + "/Sources/Presentation/ScreenModel.swift") or ""
    members = set(re.findall(r"\bfunc (\w+)", pm)) | set(re.findall(r"\bvar (\w+)\s*:", pm))
    for f in swift_files("Sources/App/"):
        code = strip_swift(m(f) or "")
        for recv in ("intents", "model"):
            for mem in re.findall(r"\b%s\.(\w+)" % recv, code):
                if mem not in members:
                    fail("views", "%s: %s.%s is not a member of the ScreenIntents / ScreenModel protocols" % (f, recv, mem))
    screen = strip_swift(m(APP + "/Sources/App/AccountScreen.swift") or "")
    vs = strip_swift(m(APP + "/Sources/Presentation/AccountViewState.swift") or "")
    kinds = re.search(r"enum Kind[^{]*\{\s*case ([\w, ]+?)\s*\}", vs)
    for k in [x.strip() for x in (kinds.group(1) if kinds else "").split(",") if x.strip()]:
        if not re.search(r"case \.%s:" % k, screen):
            fail("views", "AccountScreen.swift draws no `case .%s` of the view-state kinds" % k)
    if not kinds:
        fail("views", "AccountViewState.Kind not found")


AVAILABILITY_DENY = (r"String\(\s*validating\s*:", r"\bimport\s+Synchronization\b", r"\bMutex\s*<", r"\bAtomic\s*<", r"\bInlineArray\b", r"\bRawSpan\b", r"\bMutableSpan\b",
                     r"\bSpan\s*<", r"\bMeshGradient\b", r"@Entry\b", r"\bObservations\s*[<{(]", r"\bTask\s*\(\s*name\s*:", r"\.addTask\s*\(\s*name\s*:",
                     r"\bTask\.immediate\b", r"\bisolated\s+deinit\b")


def availability():
    """The package declares iOS 17 / macOS 14. A Linux build has no availability gate, so an API newer than that stays green here and fails
    on a Mac: this deny list names the known post-minimum symbols used near this code. Add one when a review finds one."""
    pkg = m(APP + "/Package.swift") or ""
    if ".iOS(.v17)" not in pkg or ".macOS(.v14)" not in pkg:
        fail("availability", "Package.swift must declare iOS 17 and macOS 14 (the minimum the deny list is written against)")
    for f in all_files():
        if f.endswith(".swift") and (f.startswith(APP + "/Sources/") or f.startswith(APP + "/Xcode/")):
            code = strip_swift(m(f) or "")
            for rx in AVAILABILITY_DENY:
                for mm in re.finditer(rx, code):
                    fail("availability", "%s:%d: `%s` needs an OS newer than the declared iOS 17 / macOS 14" % (f, code.count("\n", 0, mm.start()) + 1, mm.group(0)))


def theme():
    for f in all_files():
        if f.endswith(".swift") and (f.startswith(APP + "/Sources/") or f.startswith(APP + "/Xcode/")):
            if f == APP + "/Sources/Presentation/Palette.swift" or f == APP + "/Sources/DesignTokens/Tokens.swift":
                continue
            for mm in re.finditer(r"\bTokens\s*\.\s*(Light|Dark)\b", strip_swift(m(f) or "")):
                fail("theme", "%s names Tokens.%s: only Palette.swift (Theme.palette) resolves a theme, so a view cannot hard-code one" % (f, mm.group(1)))
    pal = m(APP + "/Sources/Presentation/Palette.swift") or ""
    pairs = re.findall(r"(\w+): Tokens\.(Light|Dark)\.(\w+)", pal)
    light = [n for r, t, n in pairs if t == "Light"]
    dark = [n for r, t, n in pairs if t == "Dark"]
    fields = re.findall(r"public let (\w+): TokenColor", pal)
    if any(r != n for r, t, n in pairs) or light != dark or sorted(light) != sorted(fields) or not fields:
        fail("theme", "Palette.swift must map every colour role to the SAME-named token of Tokens.Light and of Tokens.Dark (found %d light, %d dark, %d roles)" % (len(light), len(dark), len(fields)))
    for f in all_files():
        if f.endswith(".swift") and f.startswith(APP + "/Sources/") and re.search(r"Theme\.palette\(\s*\.(light|dark)\s*\)", strip_swift(m(f) or "")):
            fail("theme", "%s resolves a fixed theme: the appearance is a parameter" % f)
    screen = m(APP + "/Sources/App/AccountScreen.swift") or ""
    bv = m(APP + "/Sources/App/ButtonView.swift") or ""
    for rel, t in (("AccountScreen.swift", screen), ("ButtonView.swift", bv)):
        if "@Environment(\\.colorScheme)" not in t or ".appearance" not in t:
            fail("theme", "%s must read the colour scheme from the environment and map it to Appearance" % rel)
    if "case .dark: return .dark" not in (m(APP + "/Sources/App/A11y.swift") or ""):
        fail("theme", "A11y.swift must hold the one ColorScheme to Appearance mapping")


def xcode_products():
    pkg = m(APP + "/Package.swift") or ""
    products = set(re.findall(r"\.library\(\s*name:\s*\"(\w+)\"", pkg))
    system = {"Foundation", "FoundationNetworking", "SwiftUI", "Security", "UIKit", "Combine", "OSLog"}
    for f in all_files():
        if f.startswith(APP + "/Xcode/") and f.endswith(".swift"):
            for mod in re.findall(r"(?m)^\s*(?:@\w+\s+)?import\s+(\w+)", strip_swift(m(f) or "")):
                if mod not in system and mod not in products:
                    fail("xcode-products", "%s imports %s, which is not a library product of Package.swift (an app target links products only)" % (f, mod))


def a11y():
    ids_src = strip_swift(m(APP + "/Sources/Presentation/AccessibilityID.swift") or "")
    raw = m(APP + "/Sources/Presentation/AccessibilityID.swift") or ""
    names = re.findall(r"static let (\w+) = \"", ids_src)
    values = re.findall(r"static let \w+ = \"([^\"]+)\"", raw)
    if len(set(values)) != len(values):
        fail("a11y", "two AccessibilityID constants share a value")
    tests = "\n".join(m(f) or "" for f in all_files() if f.startswith(APP + "/Tests/PresentationTests/"))
    for n in names:
        if not re.search(r"AccessibilityID\.%s\b" % n, tests):
            fail("a11y", "AccessibilityID.%s is not named by any test in Tests/PresentationTests" % n)
    for f in swift_files("Sources/App/"):
        code = strip_swift(m(f) or "")
        for mm in re.finditer(r"accessibilityIdentifier\s*\(([^)]*)\)", code):
            if not (f.endswith("/A11y.swift") and mm.group(1).strip() == "data.identifier"):
                fail("a11y", "%s: accessibilityIdentifier(%s): only A11y.swift applies one, from `data.identifier`" % (f, mm.group(1)))
    if not names:
        fail("a11y", "no identifier constants found")
    data = strip_swift(m(APP + "/Sources/Presentation/A11y.swift") or "")
    adapter = strip_swift(m(APP + "/Sources/App/A11y.swift") or "")
    fields = re.findall(r"public let (\w+)\s*:", data.split("public struct A11y", 1)[-1])
    if not fields:
        fail("a11y", "no A11y data fields found")
    for fld in fields:
        if not re.search(r"\bdata\.%s\b" % fld, adapter):
            fail("a11y", "the A11y field `%s` is never rendered by Sources/App/A11y.swift: data nobody renders is a promise nobody keeps" % fld)
    if "AccessibilityNotification" not in adapter or "announcement.text" not in adapter:
        fail("a11y", "A11y.swift must post the live announcement (AccessibilityNotification, announcement.text)")
    for f in swift_files("Sources/App/"):
        if not f.endswith("/A11y.swift") and re.search(r"AccessibilityNotification|UIAccessibility", strip_swift(m(f) or "")):
            fail("a11y", "%s posts a notification: only A11y.swift does" % f)


def security():
    info = m(APP + "/Config/Info.plist") or ""
    for key in ("NSAppTransportSecurity", "NSAllowsArbitraryLoads", "NSExceptionDomains", "NSAllowsLocalNetworking", "NSExceptionAllowsInsecureHTTPLoads"):
        if "<key>%s</key>" % key in info:
            fail("security", "Info.plist declares %s: no App Transport Security exception" % key)
    base = re.search(r"<key>ApiBaseURL</key>\s*<string>([^<]*)</string>", info)
    if not base or not base.group(1).startswith("https://"):
        fail("security", "Info.plist ApiBaseURL must be an https:// address")
    for key in ("CFBundleExecutable", "CFBundlePackageType", "CFBundleName"):
        if "<key>%s</key>" % key not in info:
            fail("security", "Info.plist lacks %s (an explicit Info.plist needs it; or generate the plist and say so)" % key)
    if not re.search(r"<key>UIDeviceFamily</key>\s*<array>\s*<integer>1</integer>\s*</array>", info):
        fail("security", "Info.plist must declare UIDeviceFamily [1]: iPhone only, as the portrait-only orientation list assumes")
    if "<key>ITSAppUsesNonExemptEncryption</key>\n\t<false/>" not in info:
        fail("security", "Info.plist must declare ITSAppUsesNonExemptEncryption false (the app uses only the system's HTTPS)")
    for rel in all_files():
        if rel.startswith(APP + "/") and rel.endswith((".swift", ".plist", ".xcprivacy")) and "/Tests/GuardTests/" not in rel:
            t = m(rel) or ""
            if re.search(r"http://", t) and "/Tests/" not in rel:
                fail("security", "%s names an http:// address" % rel)
            if re.search(r"AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pousr]_[A-Za-z0-9]{30,}", t):
                fail("security", "%s holds what looks like a secret" % rel)
            if rel.startswith((APP + "/Sources/", APP + "/Xcode/")):
                code = strip_swift(t)
                if re.search(r"\bUserDefaults\b|@AppStorage|(?<![\w.])(print|NSLog|debugPrint|dump)\s*\(|\btry!|\bas!|\bfatalError\b", code):
                    fail("security", "%s uses UserDefaults, a print-family call, try!, as! or fatalError" % rel)
                if re.search(r"\b(dlopen|dlsym|NSClassFromString|NSSelectorFromString|JSContext|WKWebView|evaluateJavaScript)\b", code):
                    fail("security", "%s loads or evaluates code dynamically" % rel)
    keychain = m(APP + "/Xcode/KeychainTokenStore.swift") or ""
    if "kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly" not in keychain:
        fail("security", "the Keychain adapter must set a ThisDeviceOnly data protection class")


def privacy():
    t = m(APP + "/Config/PrivacyInfo.xcprivacy") or ""
    for key in ("NSPrivacyTracking", "NSPrivacyTrackingDomains", "NSPrivacyCollectedDataTypes", "NSPrivacyAccessedAPITypes"):
        if "<key>%s</key>" % key not in t:
            fail("privacy", "PrivacyInfo.xcprivacy lacks %s" % key)
    if not re.search(r"<key>NSPrivacyTracking</key>\s*<false/>", t):
        fail("privacy", "NSPrivacyTracking must be false")
    code = "\n".join(strip_swift(m(f) or "") for f in all_files() if f.endswith(".swift") and (f.startswith(APP + "/Sources/") or f.startswith(APP + "/Xcode/")))
    cats = {"NSPrivacyAccessedAPICategoryFileTimestamp": r"\b(creationDate|modificationDate|fileModificationDate|fileCreationDate|creationDateKey|contentModificationDateKey|stat|fstat|lstat|getattrlist)\b\s*[(\b]",
            "NSPrivacyAccessedAPICategorySystemBootTime": r"\b(systemUptime|mach_absolute_time|clock_gettime)\b",
            "NSPrivacyAccessedAPICategoryDiskSpace": r"\b(volumeAvailableCapacity\w*|volumeTotalCapacity|systemFreeSize|systemSize|statfs|statvfs)\b",
            "NSPrivacyAccessedAPICategoryActiveKeyboards": r"\bactiveInputModes\b",
            "NSPrivacyAccessedAPICategoryUserDefaults": r"\b(UserDefaults|NSUserDefaults)\b|@AppStorage"}
    declared = set(re.findall(r"<key>NSPrivacyAccessedAPIType</key>\s*<string>(\w+)</string>", t))
    for c, pat in cats.items():
        used = bool(re.search(pat, code))
        if used != (c in declared):
            fail("privacy", "%s is %s by the code and %s in the manifest" % (c, "used" if used else "not used", "declared" if c in declared else "not declared"))


def dependencies():
    for rel in all_files():
        if rel.endswith("Package.resolved"):
            fail("dependencies", "%s: the package has no dependencies, so no lockfile exists; a first dependency is a decision (README, Dependencies)" % rel)
    r = m("README.md") or ""
    if "ZERO third-party packages" not in r.split("## Dependencies", 1)[-1].split("\n## ", 1)[0]:
        fail("dependencies", "README.md must state the zero-dependency policy")


def guard():
    rules = m(APP + "/Tests/GuardTests/Rules.swift") or ""
    tree = m(APP + "/Tests/GuardTests/TreeRules.swift") or ""
    gt = m(APP + "/Tests/GuardTests/GuardTests.swift") or ""
    want = ("secrets", "http-endpoint", "ats", "no-userdefaults", "no-print", "no-force", "no-dynamic-code", "layering", "thin-views", "no-raw-values", "availability", "theme-resolver")
    for r in want:
        if 'name: "%s"' % r not in rules:
            fail("guard", "the Swift guard lost the rule %s" % r)
        if not re.search(r'\bFixture\(\s*rule: "%s",.*?\bbad:.*?\bgood:' % re.escape(r), gt, re.S):
            fail("guard", "the rule %s has no bad/good fixture" % r)
    for r in ("dependencies", "privacy-manifest", "a11y-identifiers", "view-contract", "intents"):
        names = re.search(r"static let names = \[([^\]]*)\]", tree)
        if not names or '"%s"' % r not in names.group(1):
            fail("guard", "the Swift guard lost the tree rule %s" % r)
        if not re.search(r'TreeFixture\(\s*rule: "%s"' % re.escape(r), gt):
            fail("guard", "the tree rule %s has no bad fixture" % r)
    for test in ("noFileRuleFindsAnything", "noTreeRuleFindsAnything", "theTreeIsLargeEnoughToMeanSomething", "everyRuleHasAtLeastOneBadAndOneGoodFixture", "theGoodTreeIsClean"):
        if not re.search(r"func %s\(" % test, gt):
            fail("guard", "GuardTests lost the test %s" % test)


def fixtures():
    fx = m(APP + "/Tests/DataTests/Fixtures.swift") or ""
    for mm in re.finditer(r"// fixture (\S+) (\w+)\n\s*static let \w+ = #\"\"\"\n(.*?)\n\s*\"\"\"#", fx, re.S):
        name, key, body = mm.groups()
        src = read(os.path.join(WR_API, name))
        if src is None:
            fail("fixtures", "web fixture %s not found" % name); continue
        want = json.loads(src)[key]
        body = "\n".join(l.strip() if key == "body" else l for l in body.splitlines())
        try:
            got = json.loads(body) if key == "body" else body.strip()
        except ValueError:
            fail("fixtures", "%s %s is not JSON" % (name, key)); continue
        if got != want:
            fail("fixtures", "%s %s differs from the web clients' fixture" % (name, key))
    if len(re.findall(r"(?m)^\s*// fixture \S+ \w+$", fx)) != 3:
        fail("fixtures", "Fixtures.swift must carry the three recorded answers (200, 404, 502)")


def wording():
    web = read(WR_NOTICE) or ""
    entries = {}
    for mm in re.finditer(r"^\s+'?([\w-]+)'?: \{ title: '([^']*)', detail: '([^']*)' \},$", web, re.M):
        entries[mm.group(1)] = (mm.group(2), mm.group(3))
    sw = m(APP + "/Sources/Presentation/AccountViewState.swift") or ""
    got = {}
    for mm in re.finditer(r"case \.(\w+):\s*return Text\(\s*title: \"([^\"]*)\",\s*detail: \"([^\"]*)\"", sw):
        got[mm.group(1)] = (mm.group(2), mm.group(3))
    camel = lambda k: re.sub(r"-(\w)", lambda x: x.group(1).upper(), k)
    if len(entries) != 10:
        fail("wording", "found %d wording entries in web-react's ErrorNotice.tsx (expected 10)" % len(entries))
    for k, v in entries.items():
        if got.get(camel(k)) != v:
            fail("wording", "error wording %s differs from the web client: %r vs %r" % (k, v, got.get(camel(k))))


def no_skip():
    for f in all_files():
        if f.startswith(APP + "/Tests/") and f.endswith(".swift"):
            t = strip_swift(m(f) or "")
            if re.search(r"\.disabled\(|\.enabled\(if|withKnownIssue|\.bug\(|#if os\(|#if !canImport|XCTSkip", t):
                fail("no-skip", "%s skips or conditions a test (a skip is a finding, not a pass)" % f)


def docs():
    r = m("README.md") or ""
    for h in ("## Use", "## Decisions", "### Pins", "## The Linux gates", "## The macOS lane", "## Not proven", "### Check on a Mac", "## Dependencies", "## Sources"):
        if h not in r:
            fail("docs", "README.md lacks the section `%s`" % h)
    np = r.split("## Not proven", 1)[-1].split("### Check on a Mac", 1)[0]
    for item in ("SwiftUI views compile", "simulator", "VoiceOver", "code signing", "App Store", "Keychain adapter", "`xcodebuild`"):
        if item.lower() not in np.lower():
            fail("docs", "README Not proven does not list: %s" % item)
    cm = r.split("### Check on a Mac", 1)[-1].split("\n## ", 1)[0]
    for item in ("library products", "children: .contain", "built once", "Info.plist", "Button action", "Sendable near-miss", "dark mode", "announcement", "availability", "import Accessibility"):
        if item.lower() not in cm.lower():
            fail("docs", "README `Check on a Mac` does not list: %s" % item)
    ar = m(APP + "/README.md") or ""
    for item in ("xcodebuild", "Not proven", "make gates"):
        if item not in ar:
            fail("docs", "apps/mobile-swift/README.md lacks %s" % item)


def xcode_shell():
    t = m(APP + "/Xcode/MobileSwiftApp.swift") or ""
    if "@main" not in t or "#if canImport(SwiftUI)" not in t:
        fail("xcode-shell", "the Xcode shell must hold the @main entry inside #if canImport(SwiftUI)")
    if re.search(r"@main", "".join(m(f) or "" for f in swift_files("Sources/"))):
        fail("xcode-shell", "@main belongs to the Xcode shell, not to a package target")
    body = t.split("var body", 1)[-1]
    if "makeAccountModel" in body or "makeAccountModel" not in t.split("var body", 1)[0]:
        fail("xcode-shell", "the model must be built once in init, never inside body")
    k = m(APP + "/Xcode/KeychainTokenStore.swift") or ""
    if "#if canImport(Security)" not in k or "TokenStore" not in k:
        fail("xcode-shell", "the Keychain adapter must implement TokenStore inside #if canImport(Security)")
    if "TokenFlow.save" not in k or "TokenFlow.read" not in k:
        fail("xcode-shell", "the Keychain adapter must delegate its decisions to Core.TokenFlow (tested on Linux): it only translates statuses")
    for sym, st in (("errSecItemNotFound", "notFound"), ("errSecDuplicateItem", "duplicate"), ("errSecInteractionNotAllowed", "interactionNotAllowed")):
        if not re.search(r"case %s:\s*return \.%s" % (sym, st), k):
            fail("xcode-shell", "the Keychain adapter must map %s to ItemStatus.%s" % (sym, st))
    if "SecItemDelete" in k.split("func clear", 1)[0]:
        fail("xcode-shell", "SecItemDelete may appear only in clear(): a save never deletes before it replaces")
    flow = m(APP + "/Sources/Core/TokenFlow.swift") or ""
    if not re.search(r"case \.duplicate: return write\(backend\.update\(data\)\)", flow) or not re.search(r"case \.duplicate, \.interactionNotAllowed, \.other:\s*return \.unavailable", flow):
        fail("xcode-shell", "TokenFlow must retry the update once on a duplicate and answer unavailable (never none) for anything it cannot tell")


def main():
    if "--print-tokens" in sys.argv:
        sys.stdout.write(render(expected(DS_JSON)))
        return 0
    if not os.path.isfile(os.path.join(MOD, "module.json")):
        print("mobile-swift-check: no module.json at %s" % MOD, file=sys.stderr)
        return 2
    for rule in (closed_world, module_json, pins, image_pin, package, layering, tokens, token_sync, wrapper, gates, workflow, no_schedule, views, a11y,
                 security, privacy, dependencies, guard, fixtures, wording, no_skip, docs, xcode_shell, theme, xcode_products, availability):
        rule()
    for f in findings:
        print(f)
    print("mobile-swift-check: %d rules, %d findings" % (len(RULE_NAMES), len(findings)))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
