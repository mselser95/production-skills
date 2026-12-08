#!/usr/bin/env python3
"""web-vue module check: static, hermetic, no network, no node. `web_vue_check.py [MODULE_DIR]` (default: this module).
Reads the module, and a few files of its siblings (the repository layout `prod-new/modules/<id>`): web-react (the files web-vue copies),
design-system (the stylesheet export), monorepo-root (the catalog, the typecheck grammar, the README), and the two architect cards.
Prints `FAIL <rule>: <message>` per finding and a last line `web-vue-check: <rules> rules, <n> findings`; exit 0 clean, 1 findings, 2 cannot run."""
import json
import os
import re
import sys

MOD = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
MODULES = os.path.dirname(MOD)
REPO = os.path.dirname(os.path.dirname(MODULES))
APP = "apps/web-vue"
WR = os.path.join(MODULES, "web-react", "apps", "web")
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


def catalog(root_yaml):
    cat = re.search(r"^catalog:\n((?:  .*\n)+)", root_yaml, re.M)
    out = {}
    for line in (cat.group(1).splitlines() if cat else []):
        k, _, v = line.strip().partition(": ")
        out[k.strip("\"'")] = v.strip()
    ts6 = re.search(r"^catalogs:\n  ts6:\n    typescript: (\S+)\n", root_yaml, re.M)
    return out, (ts6.group(1) if ts6 else None)


def all_files():
    out = []
    for dp, dn, fn in os.walk(MOD):
        for f in fn:
            out.append(os.path.relpath(os.path.join(dp, f), MOD))
    return sorted(out)


# ---- rules ------------------------------------------------------------------------------------------------------------------------
RULE_NAMES = ("closed-world", "module-json", "manifest", "deny-list", "pins", "image-pin", "copy-sync", "ds-consumption", "no-v-html", "no-dynamic-code",
              "lint-config", "csp", "bundle-exposure", "navigation-sink", "budget", "provenance", "no-skip", "guard", "docs", "default-react", "cards", "no-schedule", "tsconfig")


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
        if re.search(r"(^|/)(node_modules|dist|\.e2e-out|\.e2e-report|playwright-report|test-results|coverage)(/|$)|\.tsbuildinfo$|\.DS_Store$", bad):
            fail("closed-world", "build output or cache in the module: %s" % bad)


def module_json():
    try:
        d = json.loads(m("module.json") or "")
    except ValueError:
        return fail("module-json", "module.json is not JSON")
    if d.get("id") != "web-vue":
        fail("module-json", "id must be web-vue")
    if d.get("requires") != ["monorepo-root", "design-system", "web-react"]:
        fail("module-json", "requires must be exactly monorepo-root, design-system, web-react (the shared packages live in web-react)")
    if d.get("placement") != {"apps/**": "root"}:
        fail("module-json", "placement must be exactly {apps/**: root}: the module adds no root file")
    if d.get("units") != [{"id": "web-vue", "kind": "app", "language": "ts", "path": "apps/web-vue"}]:
        fail("module-json", "units must be exactly the one app unit web-vue (kind app, language ts, path apps/web-vue)")
    if set(d.get("exclude", [])) != {"README.md", "scripts/**"}:
        fail("module-json", "exclude must be README.md and scripts/** (the module's own docs and checks are not placed)")
    slot = (d.get("slots") or {}).get("SCOPE")
    if not slot or slot.get("literal") != "ds-scope" or set(d.get("slots", {})) != {"SCOPE"}:
        fail("module-json", "the only slot is SCOPE with the literal ds-scope (the slot the sibling modules declare)")


SCRIPTS = {
    "dev": "vite",
    "build": "vite build && node scripts/budget.ts dist",
    "test": "eslint . && eslint -c eslint.typed.config.js \"src/**/*.ts\" && vitest run",
    "lint": "eslint . && eslint -c eslint.typed.config.js \"src/**/*.ts\"",
    "typecheck": "vue-tsc -p tsconfig.json",
    "audit": "pnpm audit --prod --audit-level=high",
    "e2e": "vue-tsc -p e2e/tsconfig.json && playwright test && node scripts/budget.ts .e2e-out/main",
    "e2e:prepare": "pnpm --filter @ds-scope/theme run build",
}
DENY = re.compile(r"^(react|react-dom|@types/react|@vitejs/plugin-react|preact|svelte|angular|@angular/.*|pinia|vuex|vue-router|@vue/devtools.*|axios|ky|got|node-fetch|superagent|swr|lodash.*|underscore|ramda|moment.*|dayjs|date-fns|luxon|jquery|tailwind.*|styled-.*|@emotion/.*|sass|less|postcss.*|autoprefixer|bootstrap|vuetify|element-plus|quasar|primevue|naive-ui|ant-design-vue|core-js|babel-.*|@babel/.*|webpack.*|esbuild|rollup|sentry.*|@sentry/.*)$")


def manifest():
    try:
        d = json.loads(m(APP + "/package.json") or "")
    except ValueError:
        return fail("manifest", "package.json is not JSON")
    if d.get("name") != "@ds-scope/web-vue" or d.get("private") is not True or d.get("type") != "module":
        fail("manifest", "name @ds-scope/web-vue, private, type module")
    if d.get("engines") != {"node": ">=24 <27"}:
        fail("manifest", "engines must be the root's node range")
    sc = d.get("scripts", {})
    for k, v in SCRIPTS.items():
        if sc.get(k) != v:
            fail("manifest", "scripts.%s must be exactly `%s`, found %r" % (k, v, sc.get(k)))
    if not str(sc.get("flows:check", "")).startswith('case "${FLOWS_PROBE:-}" in -*)'):
        fail("manifest", "scripts.flows:check is the flow-coverage gate of the sibling")
    if set(sc) - set(SCRIPTS) - {"flows:check"}:
        fail("manifest", "unexpected scripts: %s" % ", ".join(sorted(set(sc) - set(SCRIPTS) - {"flows:check"})))
    for k in sc:
        if re.match(r"^(pre|post)?(install|prepare|publish|prepublishOnly)", k):
            fail("manifest", "lifecycle script %s: no install-time script may run" % k)
    deps, dev = d.get("dependencies", {}), d.get("devDependencies", {})
    if sorted(deps) != ["@ds-scope/api-client", "@ds-scope/format", "@ds-scope/theme", "@ds-scope/ui", "vue"]:
        fail("manifest", "runtime dependencies are exactly vue and the four workspace packages")
    for n in ("api-client", "format", "theme", "ui"):
        if deps.get("@ds-scope/" + n) != "workspace:*":
            fail("manifest", "@ds-scope/%s must be workspace:*" % n)
    for n, v in {**deps, **dev}.items():
        if v not in ("catalog:", "workspace:*", "catalog:ts6"):
            fail("manifest", "%s: %r is not a catalog or workspace reference (every version lives in the root catalog)" % (n, v))
        if v == "catalog:ts6" and n != "typescript":
            fail("manifest", "only typescript may take the ts6 catalog")
        if DENY.match(n):
            fail("deny-list", "dependency %s is on the deny list (a router, store, HTTP, date, utility, styling or React library is a decision, not a default)" % n)
    if dev.get("typescript") != "catalog:ts6":
        fail("manifest", "typescript must be catalog:ts6 (vue-tsc and typescript-eslint need the JS API of TypeScript 6)")
    for k in ("optionalDependencies", "peerDependencies", "overrides", "resolutions", "pnpm"):
        if k in d:
            fail("manifest", "%s is not allowed in the app manifest" % k)
    return d


def pins(d):
    root = read(os.path.join(MODULES, "monorepo-root", "pnpm-workspace.yaml")) or ""
    cat, ts6 = catalog(root)
    if ts6 is None or not re.fullmatch(r"\d+\.\d+\.\d+", ts6):
        fail("pins", "monorepo-root pnpm-workspace.yaml has no exact catalogs.ts6.typescript")
    for k, v in cat.items():
        if not re.fullmatch(r"\d+\.\d+\.\d+", v):
            fail("pins", "catalog entry %s is not an exact version: %s" % (k, v))
    want = []
    for n, v in {**d.get("dependencies", {}), **d.get("devDependencies", {})}.items():
        if v == "workspace:*":
            continue
        ver = ts6 if v == "catalog:ts6" else cat.get(n)
        if ver is None:
            fail("pins", "%s has no entry in the root catalog" % n)
        else:
            want.append("%s %s" % (n, ver))
    block = re.search(r"```pins\n(.*?)\n```", m("README.md") or "", re.S)
    have = block.group(1).split("\n") if block else []
    if sorted(want) != have:
        fail("pins", "the README pins block differs from the root catalog: %s" % ", ".join(sorted(set(want) ^ set(have))) if block else "the README has no ```pins block")
    root_mc = read(os.path.join(MODULES, "monorepo-root", "scripts", "monorepo_check.py")) or ""
    if 'toks[0] in ("tsc", "vue-tsc")' not in root_mc:
        fail("pins", "monorepo_check.py does not accept vue-tsc as the typecheck compiler")


def runner_image():
    mine = (m(APP + "/e2e/runner-image") or "").strip()
    theirs = (read(os.path.join(WR, "e2e", "runner-image")) or "").strip()
    if mine != theirs or not re.fullmatch(r"mcr\.microsoft\.com/playwright:v[0-9.]+-[a-z]+@sha256:[0-9a-f]{64}", mine):
        fail("image-pin", "e2e/runner-image must be web-react's (the same Playwright image by digest): %r" % mine)
    ver = re.search(r"playwright:v([0-9.]+)-", mine)
    cat, _ = catalog(read(os.path.join(MODULES, "monorepo-root", "pnpm-workspace.yaml")) or "")
    if ver and cat.get("@playwright/test") != ver.group(1):
        fail("image-pin", "the runner image version %s is not the pinned @playwright/test %s" % (ver.group(1), cat.get("@playwright/test")))


COPIES_EXACT = ["e2e/a11y.spec.ts", "e2e/account-summary.spec.ts", "e2e/flows.yaml", "e2e/guard-policy.spec.ts", "e2e/overflow.spec.ts", "e2e/tsconfig.json",
                "e2e/support/a11y-policy.ts", "e2e/support/a11y.ts", "e2e/support/fake-api.ts", "e2e/support/fixtures.ts", "e2e/support/flow-coverage.ts",
                "e2e/support/guard-policy.ts", "e2e/support/guard-reporter.ts", "e2e/support/overflow.ts", "e2e/support/preflight.ts", "e2e/support/protocol.ts",
                "e2e/support/recorded.ts", "e2e/support/spec-flow-coverage.ts", "acceptance/account-summary.yaml", "playwright.config.ts", "e2e/support/constants.ts", "src/config.ts", "src/openRemote.ts", "src/remote.ts", ".env.example", ".gitignore",
                "src/app.css", "src/appPath.ts", "src/safeTarget.ts", "src/navigation.ts", "test/safeTarget.test.ts", "test/safeTarget.types.test.ts", "test/navigation.test.ts", "src/locale.ts", "src/source.ts", "src/wiring.ts", "test/appPath.test.ts", "test/config.test.ts",
                "test/spec-flow-coverage.test.ts", "test/support/fakes.ts"]


def copies():
    # Byte for byte: the files are identical to web-react's, so there is no comment-stripping tokenizer to fool (a `/*` inside a string once did).
    for rel in COPIES_EXACT:
        a, b = m(APP + "/" + rel), read(os.path.join(WR, rel))
        if a is None or b is None:
            fail("copy-sync", "%s: missing here or in web-react" % rel)
        elif a != b:
            fail("copy-sync", "%s differs from web-react's: the tier and the shared logic are held byte-equal, change both" % rel)


def ds_consumption(d):
    ui = read(os.path.join(MODULES, "design-system", "packages", "ui", "package.json")) or ""
    try:
        ex = json.loads(ui).get("exports")
    except ValueError:
        ex = None
    if ex != {".": "./src/index.ts", "./css/*": "./src/components/*/*.css"}:
        fail("ds-consumption", "design-system ui must export exactly . and ./css/* (the stylesheets a non-React app imports)")
    if not os.path.exists(os.path.join(MODULES, "design-system", "packages", "ui", "src", "components", "Button", "Button.css")):
        fail("ds-consumption", "the design-system Button.css this app imports does not exist")
    btn = m(APP + "/src/ui/Button.vue") or ""
    if "defineOptions({ inheritAttrs: false })" not in btn or "ariaOf" not in btn or ":aria-busy=\"ariaOf('aria-busy')\"" not in btn or ":aria-disabled=\"ariaOf('aria-disabled')\"" not in btn or btn.index('v-bind="attrs"') > btn.index(":aria-busy="):
        fail("ds-consumption", "Button.vue: the component's aria-busy and aria-disabled must be bound AFTER the caller's attributes so a loading button never announces itself as enabled")
    if "@ds-scope/ui/css/Button" not in btn or "<style" in btn:
        fail("ds-consumption", "Button.vue must import the design system's stylesheet and carry no style block of its own")
    for rel in all_files():
        if rel.startswith(APP + "/src/") and rel.endswith((".ts", ".vue")):
            t = m(rel) or ""
            for mm in re.finditer(r"""['"]@ds-scope/ui['"]""", t):
                fail("ds-consumption", "%s imports the root of @ds-scope/ui, which is React" % rel)
            for mm in re.finditer(r"<style[^>]*>(.*?)</style>", t, re.S):
                fail("ds-consumption", "%s has a <style> block: the look is the design system's, write a class in app.css from tokens" % rel)
    css = re.sub(r"/\*.*?\*/", "", m(APP + "/src/app.css") or "", flags=re.S)
    bare = re.sub(r"var\(--ds-[a-z0-9-]+\)", "", css)
    if re.search(r"#[0-9a-fA-F]{3,8}\b|\b(rgb|rgba|hsl|hsla|oklch|oklab)\(|(^|[\s:(,])-?\d*\.?\d+(px|rem|em|ms|s)\b", bare):
        fail("ds-consumption", "src/app.css holds a raw colour, length or duration: every value is a token (var(--ds-...))")
    for t in ("src/main.ts",):
        txt = m(APP + "/" + t) or ""
        if "'@ds-scope/theme/css'" not in txt:
            fail("ds-consumption", "%s must import the theme stylesheet @ds-scope/theme/css" % t)


def security():
    for rel in all_files():
        if rel.startswith(APP + "/src/") and rel.endswith((".ts", ".vue")):
            t = re.sub(r"<!--.*?-->|/\*.*?\*/", "", m(rel) or "", flags=re.S)
            if re.search(r"\bv-html\b|\binnerHTML\b|\bouterHTML\b|\binsertAdjacentHTML\b|\bdocument\.write\b", t):
                fail("no-v-html", "%s renders raw HTML (v-html or a DOM spelling of it)" % rel)
            if re.search(r"\beval\s*\(|\bnew\s+Function\b", t):
                fail("no-dynamic-code", "%s evaluates code from a string" % rel)
    es = m(APP + "/eslint.config.js") or ""
    if not re.search(r"'vue/no-v-html':\s*'error'", es) or not re.search(r"noInlineConfig:\s*true", es):
        fail("lint-config", "eslint.config.js must set vue/no-v-html to error and noInlineConfig to true")
    if "['error', ...NO_DYNAMIC, NO_OBJECT_BIND, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY]" not in es or "['error', ...NO_DYNAMIC, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY] } }" not in es or "VElement[name='component']" not in es:
        fail("lint-config", "eslint.config.js must refuse v-bind=object, a dynamic argument and <component :is> in app code")
    if "pluginVue.configs['flat/essential']" not in es or "vueTsConfigs.recommended" not in es:
        fail("lint-config", "eslint.config.js must extend the official Vue and Vue TypeScript presets")
    html = m(APP + "/index.html") or ""
    metas = re.findall(r'<meta http-equiv="Content-Security-Policy" content="([^"]*)"', html)
    if len(metas) != 1:
        fail("csp", "index.html must carry exactly one Content-Security-Policy meta")
    else:
        pol = metas[0]
        for need in ("default-src 'none'", "script-src 'self'", "style-src 'self'", "connect-src 'self' __CSP_CONNECT_ORIGIN__", "base-uri 'none'", "form-action 'none'"):
            if need not in pol:
                fail("csp", "the policy lacks `%s`" % need)
        if re.search(r"unsafe-|\*|data:|blob:|https?://", pol):
            fail("csp", "the policy names an unsafe or foreign source")
    if re.search(r"http-equiv\s*=\s*[\"']?refresh", re.sub(r"<!--.*?-->", "", html, flags=re.S), re.I):
        fail("csp", "index.html has a meta refresh: the page must not navigate by itself")
    if re.search(r"<script(?![^>]*\bsrc=)|<style|\sstyle=|\son[a-z]+=", re.sub(r"<!--.*?-->", "", html, flags=re.S)):
        fail("csp", "index.html has an inline script, style or event handler")
    vc = re.sub(r"//[^\n]*", "", m(APP + "/vite.config.ts") or "")
    if "apply: 'serve'" not in vc or "Content-Security-Policy" not in vc:
        fail("csp", "vite.config.ts must drop the policy from the DEV page only (apply: 'serve'): the dev server's own <style> tags are blocked by style-src 'self'")
    if re.search(r"\benvPrefix\b|\bdefine\s*:|sourcemap\s*:\s*(true|['\"])", vc) or "sourcemap: false" not in vc:
        fail("bundle-exposure", "vite.config.ts must keep the default env prefix, define nothing and ship no source map")
    env = m(APP + "/.env.example") or ""
    if re.findall(r"^([A-Z_]+)=", env, re.M) != ["VITE_API_BASE_URL"]:
        fail("bundle-exposure", ".env.example must declare exactly VITE_API_BASE_URL")
    for rel in all_files():
        if rel.startswith(APP + "/src/") and rel.endswith((".ts", ".vue")):
            for mm in re.finditer(r"import\.meta\.env(\.\w+|\b)", re.sub(r"//[^\n]*", "", re.sub(r"/\*.*?\*/", "", m(rel) or "", flags=re.S))):
                if not (rel == APP + "/src/main.ts" and mm.group(1) == ".VITE_API_BASE_URL"):
                    fail("bundle-exposure", "%s reads the build environment other than by the one name in main.ts" % rel)


def navigation_sink():
    """The navigation-sink policy: ONE validator with a branded result (src/safeTarget.ts), ONE wrapper file that touches the sinks (src/navigation.ts), type
    proofs that a plain string does not compile, ESLint that refuses the sink names everywhere else, and a guard rule that does the same on text."""
    st = m(APP + "/src/safeTarget.ts") or ""
    for need in ("export function safeTarget(", "declare const BRAND: unique symbol", "export type SafeTarget = string & { readonly [BRAND]: true }", "form.startsWith('//')",
                 "form.includes('\\\\')", "FORBIDDEN_DECODED).test(form)", "name !== 'https' && name !== 'mailto'", "url.username !== ''", "allowed.includes(url.origin)", "MAX_DECODES",
                 "canonical.startsWith('//')", "MAILTO_PARAMS: readonly string[] = ['subject', 'body']", "export function appTarget(", "export function linkTarget("):
        if need not in st:
            fail("navigation-sink", "src/safeTarget.ts lost `%s`: the validator must brand its result and refuse protocol-relative and backslash forms, control characters, decoded forms, credentials, mailto parameters and unlisted origins" % need)
    if st.count("as SafeTarget") != 1 or "const brand = (value: string): SafeTarget => value as SafeTarget;" not in st:
        fail("navigation-sink", "src/safeTarget.ts must mint the brand in exactly ONE place, the private `brand()` (found %d casts to SafeTarget)" % st.count("as SafeTarget"))
    nav = m(APP + "/src/navigation.ts") or ""
    exports = re.findall(r"^export (\w+) ", nav, re.M)
    if not nav or "function" not in exports or any(e not in ("function", "type") for e in exports):
        fail("navigation-sink", "src/navigation.ts must exist and export only functions (and the Navigator type)")
    if "type NotAny<T> = 0 extends 1 & T ? never : T;" not in nav:
        fail("navigation-sink", "src/navigation.ts lost NotAny: an `any` (JSON.parse, response.json()) would be assignable to a SafeTarget parameter")
    for fn in re.findall(r"^export function \w+(.*)$", nav, re.M):
        if not fn.startswith("<T extends SafeTarget>(target: T & NotAny<T>"):
            fail("navigation-sink", "src/navigation.ts: an exported function whose signature is not `<T extends SafeTarget>(target: T & NotAny<T>, ...)` (%s)" % fn[:50])
    t = m(APP + "/test/safeTarget.test.ts") or ""
    if t.count("\n  it(") < 12 or "//evil.test" not in t or "%2Fevil" not in t or "JaVaScRiPt" not in t or "?cc=" not in t or "/..//evil" not in t:
        fail("navigation-sink", "test/safeTarget.test.ts must cover //evil, an encoded prefix, a mixed-case scheme, mailto parameters and a path that canonicalises to //")
    tt = m(APP + "/test/safeTarget.types.test.ts") or ""
    if tt.count("// @ts-expect-error") < 8 or "export function typeProofs" not in tt:
        fail("navigation-sink", "test/safeTarget.types.test.ts must hold at least 8 @ts-expect-error proofs in typeProofs (a plain string, a concatenation, ?? x, a cast do not compile)")
    if not m(APP + "/test/navigation.test.ts"):
        fail("navigation-sink", "test/navigation.test.ts (the wrappers) is missing")
    es = m(APP + "/eslint.config.js") or ""
    if "'no-restricted-globals': ['error', ...SINK_GLOBALS]" not in es or "ignores: ['src/navigation.ts', 'src/wiring.ts', 'src/main.ts', 'src/safeTarget.ts', 'src/env.d.ts', 'src/shims.d.ts']" not in es or "const NO_BRAND_QUERY = {" not in es or es.count("NO_BRAND_QUERY") < 7 or "{ files: ['src/env.d.ts', 'src/shims.d.ts']" not in es or "const SINK_SYNTAX" not in es:
        fail("navigation-sink", "eslint.config.js must refuse every navigation sink name in app code except src/navigation.ts (SINK_GLOBALS, SINK_SYNTAX)")
    if es.count("...CAST_SYNTAX") < 6 or es.count("NO_BRAND_NAME") < 6 or "const NO_BRAND_NAME = {" not in es or "selector: \"TSAsExpression:not([typeAnnotation.typeName.name='const'])\"" not in es or "selector: 'TSDeclareFunction'" not in es or "selector: 'TSModuleDeclaration'" not in es or "group: ['**/navigation.ts']" not in es or "{ files: ['src/navigation.ts'], rules: { 'no-restricted-syntax': ['error', ...CAST_SYNTAX] } }" not in es or "ignores: ['src/navigation.ts', 'src/wiring.ts', 'src/main.ts', 'src/safeTarget.ts', 'src/env.d.ts', 'src/shims.d.ts']" not in es or "const NO_BRAND_QUERY = {" not in es or es.count("NO_BRAND_QUERY") < 7 or "{ files: ['src/env.d.ts', 'src/shims.d.ts']" not in es:
        fail("navigation-sink", "eslint.config.js must refuse a cast to SafeTarget (and through any/unknown/never, a predicate, an alias) in every src file but the validator (CAST_SYNTAX)")
    for rel in all_files():
        if rel.startswith(APP + "/src/") and re.search(r"\.(?:js|mjs|cjs)$", rel):
            fail("navigation-sink", "%s: a script file under src (app code is TypeScript or Vue)" % rel)
        if rel.startswith(APP + "/src/") and rel.endswith(".d.ts") and rel not in (APP + "/src/env.d.ts", APP + "/src/shims.d.ts"):
            fail("navigation-sink", "%s: only src/env.d.ts and src/shims.d.ts (an exact list) may be ambient declaration files" % rel)
    ty = m(APP + "/eslint.typed.config.js") or ""
    if "'@typescript-eslint/no-unsafe-argument': 'error'" not in ty or any("'@typescript-eslint/%s': 'error'" % r not in ty for r in ("no-unsafe-return", "no-unsafe-call", "no-unsafe-member-access", "no-unsafe-assignment")) or "projectService: true" not in ty or "files: ['src/**/*.ts']" not in ty:
        fail("navigation-sink", "eslint.typed.config.js must run no-unsafe-argument with type information over src/**/*.ts (an `any` may not flow into a SafeTarget parameter)")
    rules = m(APP + "/test/support/rules.ts") or ""
    if "'navigation-sink': (f) =>" not in rules or "'navigation-wrapper': (f) =>" not in rules or "const CHECKED_BINDING = /^(?:linkTarget|appTarget)" not in rules or "export const AMBIENT_FILES: readonly string[] = ['src/env.d.ts', 'src/shims.d.ts'];" not in rules:
        fail("navigation-sink", "test/support/rules.ts lost the navigation-sink or navigation-wrapper rule or the anchored linkTarget/appTarget binding")


def budget():
    try:
        b = json.loads(m(APP + "/scripts/budget.json") or "")
    except ValueError:
        return fail("budget", "scripts/budget.json is not JSON")
    if set(b) != {"js", "css", "html"} or not all(isinstance(v, int) and not isinstance(v, bool) and v > 0 for v in b.values()):
        fail("budget", "scripts/budget.json must hold a positive integer byte budget for js, css and html")
    try:
        sc = json.loads(m(APP + "/package.json") or "").get("scripts", {})
    except ValueError:
        sc = {}
    if not str(sc.get("e2e", "")).endswith("&& node scripts/budget.ts .e2e-out/main"):
        fail("budget", "the e2e script (the one thing the root's CI runs for this app besides typecheck and test) must end with the size budget on the build it served: && node scripts/budget.ts .e2e-out/main")
    if not str(sc.get("build", "")).endswith("&& node scripts/budget.ts dist"):
        fail("budget", "the build script must end with && node scripts/budget.ts dist")
    bs = m(APP + "/scripts/budget.ts") or ""
    if "process.exit(bad === 0 ? 0 : 1)" not in bs or "has no budget" not in bs:
        fail("budget", "scripts/budget.ts must exit 1 on an over-budget or unbudgeted file class")


def tests_discipline():
    for rel in all_files():
        if rel.startswith(APP + "/test/") and rel.endswith(".test.ts"):
            t = m(rel) or ""
            if not t.startswith("// provenance: "):
                fail("provenance", "%s: line 1 must be a provenance header" % rel)
            if re.search(r"\b(it|test|describe)\.(skip|todo|only|skipIf|fails)\b|\b(xit|xdescribe|fit)\(", t) and rel != APP + "/test/guard.test.ts":
                fail("no-skip", "%s skips or focuses a test" % rel)
    vt = m(APP + "/vitest.config.ts") or ""
    if "allowOnly: false" not in vt or "passWithNoTests" in vt:
        fail("no-skip", "vitest.config.ts must set allowOnly: false and must not pass with no tests")
    pw = m(APP + "/playwright.config.ts") or ""
    if "forbidOnly: true" not in pw or "retries: 0" not in pw:
        fail("no-skip", "playwright.config.ts must forbid .only and allow no retry")
    guard = m(APP + "/test/guard.test.ts") or ""
    rules = re.findall(r"^  (?:'([a-z-]+)'|([a-z]+)): \(f\) =>", m(APP + "/test/support/rules.ts") or "", re.M)
    names = sorted(a or b for a, b in rules)
    if len(names) < 25:
        fail("guard", "test/support/rules.ts lists %d rules, the guard has at least 25" % len(names))
    for n in names:
        if ("'%s':" % n not in guard) and (("  %s: {" % n) not in guard):
            fail("guard", "rule %s has no bad/good fixture in test/guard.test.ts" % n)
    for fx in ("navigation-sink", "navigation-wrapper"):
        if "'%s': { bad:" % fx not in guard:
            fail("guard", "rule %s has no bad/good fixture in FIXTURES of test/guard.test.ts" % fx)
    for must in ("dangerous-html", "dynamic-code", "inline-style", "raw-css", "url-binding", "import-specifier", "no-skip", "fetch-reference", "import-meta", "v-bind-object", "dynamic-component", "navigation-sink", "navigation-wrapper"):
        if must not in names:
            fail("guard", "the guard lost the rule %s" % must)


def docs():
    r = m("README.md") or ""
    for h in ("## Use", "## Decisions", "### Pins", "### Parity table", "## What a team gives up", "## Not proven"):
        if h not in r:
            fail("docs", "README.md lacks the section `%s`" % h)
    if "**The default frontend of a new repository is still React (`web-react`).**" not in r:
        fail("default-react", "README.md must say React stays the default frontend")
    if not re.search(r"\| Aspect \| React `Button` \| Vue `Button`", r) or r.count("| Variants |") != 1:
        fail("docs", "README.md lacks the design-system parity table")
    root_readme = read(os.path.join(MODULES, "monorepo-root", "README.md")) or ""
    if "React (`web-react`) remains the default frontend" not in root_readme:
        fail("default-react", "monorepo-root README must say web-react remains the default frontend")
    for card in ("ui-rendering-model-choice", "local-first-client-data"):
        t = read(os.path.join(REPO, "prod-architect", "cards", card + ".md")) or ""
        if not re.search(r"^tools: .*\bweb-vue\b", t, re.M):
            fail("cards", "architect card %s must list web-vue in tools" % card)
    if not re.search(r"React stays the default", read(os.path.join(REPO, "prod-architect", "cards", "ui-rendering-model-choice.md")) or ""):
        fail("default-react", "the ui-rendering card must say React stays the default")
    ar = m(APP + "/README.md") or ""
    if "this app is the alternative." not in ar:
        fail("docs", "apps/web-vue/README.md must say the app is the alternative")


def no_schedule():
    for rel in all_files():
        t = m(rel) or ""
        if re.search(r"(?m)^\s*(on:|schedule:)|\bcron:", t) and not rel.endswith((".md",)) and not rel.startswith("scripts/"):
            fail("no-schedule", "%s looks like a workflow trigger: this module ships no workflow and no schedule" % rel)
        if rel.startswith(".github/"):
            fail("no-schedule", "%s: the module has no .github directory (the root's workflow runs the unit)" % rel)


def tsconfig():
    t = m(APP + "/tsconfig.json") or ""
    if '"extends": "../../tsconfig.base.json"' not in t:
        fail("tsconfig", "tsconfig.json must extend the root's strict base")
    if re.search(r'"strict"\s*:\s*false|"noImplicitAny"\s*:\s*false|"allowJs"\s*:\s*true', t):
        fail("tsconfig", "tsconfig.json weakens the strict base")
    ec = m(APP + "/e2e/tsconfig.json") or ""
    if '"extends": "../tsconfig.json"' not in ec:
        fail("tsconfig", "e2e/tsconfig.json must extend the app's")




def main():
    if not os.path.isfile(os.path.join(MOD, "module.json")):
        print("web-vue-check: no module.json at %s" % MOD, file=sys.stderr)
        return 2
    closed_world()
    module_json()
    d = manifest()
    if isinstance(d, dict):
        pins(d)
    runner_image()
    copies()
    ds_consumption(d if isinstance(d, dict) else {})
    security()
    navigation_sink()
    budget()
    tests_discipline()
    docs()
    no_schedule()
    tsconfig()
    for f in findings:
        print(f)
    print("web-vue-check: %d rules, %d findings" % (len(RULE_NAMES), len(findings)))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
