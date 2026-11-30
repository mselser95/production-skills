#!/usr/bin/env bash
# ds-gallery-selftest.sh -- the design-system GALLERY (prod-new/modules/design-system/apps/gallery): an app that renders every row of every
# component of the ui package on its own address, and its browser tier (the web app's runner, image and shared support files).
# The default run is hermetic: text checks only, no network, no node, no browser. It proves: the six shared support files and the runner image are
# byte-identical to the web app's (drift is impossible), the web fixture's hash is pinned (so a change to its guard turns this suite red until it is
# ported), rows are DISCOVERED by a glob that covers every rows file of the package (a rows file the gallery would not render fails), the manifest
# declares the app unit with `apps/**` placement and only catalog/workspace dependencies, the ports do not collide with the web app's, the runner
# configuration keeps its flake policy, no spec is focused or skipped, the known-failure list has its pinned size, the README has its section and
# no code comment or README prose names a product. Each rule is proven on a mutated copy (a copy that breaks it must FAIL; the unmutated copy,
# placed the same way, is GREEN first).
# GALLERY_LIVE=1 adds the live section. It EXPECTS to run inside the browser runner's own official image (the tag of e2e/runner-image), as a
# non-root user, with node >=24 <27 and pnpm 10.34.3; it SKIPs when the browsers are absent and never downloads one. It builds a scratch workspace
# of the design-system ALONE (monorepo-root files, tokens, theme, ui, the gallery: no web-react), `pnpm install --ignore-scripts`, runs the type
# check and the unit tests, then the tier the way the monorepo root's CI job runs it (`e2e:prepare`, then `e2e`), compares the passed count with a
# count computed independently from the manifest, and MUTATES the scratch copy of the package and theme: each mutant is proven RED for its stated
# reason after the SAME selection ran GREEN unmutated (the control).
# PKG_SRC=<dir> tests another copy of the gallery. Final line: `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
ds_mod="$here/prod-new/modules/design-system"
web="$here/prod-new/modules/web-react/apps/web"
gal="${PKG_SRC:-$ds_mod/apps/gallery}"
web_fixtures_sha="2abc9df633cb9c5a0d8fd9b9815acc6949a4d7c0fed59b0a78a7dee0ac0511ae" # sha256 of apps/web/e2e/support/fixtures.ts: a deliberate edit of this line follows a port of the guard change
pinned_known_failures=0   # entries of KNOWN_FAILURES in e2e/support/known-failures.ts: growing it is a deliberate edit of this line too
pinned_exceptions=0       # entries of EXCEPTIONS in e2e/support/a11y-policy.ts (a byte copy of the web app's)
runner_pin="1.65.1"
orig_home="$HOME"

# ---- EXTERNAL ANCHORS: the ONE place that lists every piece of text this suite edits in a file OUTSIDE the gallery (the live mutants patch the
# component package's stylesheets and sources and the token file). A change to that package that moves one of these texts strands its mutant:
# the live run would fail minutes in. So the hermetic run checks that each anchor occurs EXACTLY ONCE in its file in the current tree
# (check_anchors below, mutated further down) and the live mutants take their anchors from these variables, never from a literal of their own.
# anchor <variable> <file relative to prod-new/modules/design-system> <exact text>
ANCHOR_FILES=(); ANCHOR_TEXTS=()
anchor() { ANCHOR_FILES+=("$2"); ANCHOR_TEXTS+=("$3"); printf -v "$1" '%s' "$3"; }
F_SW_CSS="packages/ui/src/components/Switch/Switch.css"
F_SW_TSX="packages/ui/src/components/Switch/Switch.tsx"
F_CB_CSS="packages/ui/src/components/Checkbox/Checkbox.css"
F_IN_CSS="packages/ui/src/components/Input/Input.css"
F_BTN_CSS="packages/ui/src/components/Button/Button.css"
F_IB_CSS="packages/ui/src/components/IconButton/IconButton.css"
F_TOKENS="packages/tokens/src/json/primitives.json"
anchor A_SW_FOCUS "$F_SW_CSS" $'.ds-switch__control:focus-visible + .ds-switch__track {\n  outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);'
anchor A_SW_INSET "$F_SW_CSS" $'inset-block-start: 0;\n  inset-inline-start: 0;'
anchor A_SW_FORCED "$F_SW_CSS" $'@media (forced-colors: active) {\n  .ds-switch__thumb {'
anchor A_SW_RING "$F_SW_CSS" $'outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);\n  outline-offset: var(--ds-border-width-medium);'
anchor A_SW_IMPORT "$F_SW_TSX" "import { cx } from '../../internal/cx.ts';"
anchor A_CB_BOX "$F_CB_CSS" $'inline-size: var(--ds-space-inline-lg);\n  block-size: var(--ds-space-inline-lg);'
anchor A_IN_LABEL "$F_IN_CSS" '.ds-input__label {'
anchor A_ICON_BOX "$F_BTN_CSS" $'.ds-button__icon {\n  display: inline-flex;\n  flex: none;'
anchor A_ICON_SLOT "$F_BTN_CSS" $'.ds-button__icon > :is(svg, img) {\n  flex: none;\n  inline-size: var(--ds-space-inline-lg);\n  block-size: var(--ds-space-inline-lg);'
anchor A_IB_MD "$F_IB_CSS" $'.ds-button.ds-icon-button--md {\n  min-inline-size: var(--ds-control-height-md);'
anchor A_TOKEN_SIZE "$F_TOKENS" '"6": { "$value": "1.5rem" }'

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$gal/package.json" ]] || { echo "FAIL: no gallery at $gal" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ds-gallery.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; }
report() { # <python output lines: "ok   x" / "FAIL x" / "SKIP x -- why">
  local l
  while IFS= read -r l; do
    case "$l" in
      "ok   "*) pass "${l#ok   }";;
      "FAIL "*) fail "${l#FAIL }";;
      "SKIP "*) l="${l#SKIP }"; skip "${l%% -- *}" "${l#* -- }";;
    esac
  done <<<"$1"
}

# ---- hermetic rules, written once as a python checker that reads ONE placement of the gallery, the web app, the ui rows directory and the manifest
checker="$tmp/check.py"
cat >"$checker" <<'PY'
import fnmatch, hashlib, json, os, re, sys
def entries(src, name):
    """The top-level object literals of `export const <name>...= [ ... ]`, whatever their layout (None: no such array). One scan, no regex over lines:
    brackets are tracked as a stack; a quoted string ('', "", ``) is skipped whole (an escape skips one character), so a brace or bracket inside a
    string never counts; a `//` or `/* */` comment is skipped whole (a commented-out entry is not one); a `/.../` regular expression literal (a `/` after
    an operator or opener, never a division) is skipped whole, its character classes included. An entry is a `{` met with the array itself as the
    only open bracket; it ends at its own closing `}`. A string-like thing this scan does not know (a template with `${}` nesting backticks) is not handled."""
    m = re.search(r"\b" + re.escape(name) + r"\b[^=;]*=\s*\[", src)
    if not m: return None
    i, n, depth, start, found, prev = m.end(), len(src), 1, 0, [], "["
    while i < n and depth > 0:
        c = src[i]
        if c in "'\"`":
            i += 1
            while i < n and src[i] != c: i += 2 if src[i] == "\\" else 1
            prev = c
        elif c == "/" and src[i + 1:i + 2] == "/":
            while i < n and src[i] != "\n": i += 1
        elif c == "/" and src[i + 1:i + 2] == "*":
            j = src.find("*/", i + 2); i = n if j < 0 else j + 1
        elif c == "/" and prev in "[({,:=!&|?;":
            i += 1; cls = False
            while i < n and (cls or src[i] != "/"):
                if src[i] == "\\": i += 1
                elif src[i] == "[": cls = True
                elif src[i] == "]": cls = False
                i += 1
            prev = "/"
        else:
            if c in "([{":
                if c == "{" and depth == 1: start = i
                depth += 1
            elif c in ")]}":
                depth -= 1
                if c == "}" and depth == 1: found.append(src[start:i + 1])
            if not c.isspace(): prev = c
        i += 1
    return found
if len(sys.argv) == 4 and sys.argv[1] == "--entries":   # --entries <name> <file>: print the number of entries (-1: no such array)
    f = entries(open(sys.argv[3], encoding="utf-8").read(), sys.argv[2])
    print(-1 if f is None else len(f)); sys.exit(0)
gal, web, rows_dir, modjson, root_ws, pin, pinned_kf, pinned_exc = sys.argv[1:9]
pinned_kf, pinned_exc = int(pinned_kf), int(pinned_exc)
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
def read(base, rel):
    try: return open(os.path.join(base, rel), encoding="utf-8").read()
    except OSError: return ""
def raw(base, rel):
    try: return open(os.path.join(base, rel), "rb").read()
    except OSError: return None
LINE_C = re.compile(r"(?m)(^|\s)//[^\n]*")
BLOCK_C = re.compile(r"(?ms)^\s*/\*.*?\*/")   # a block comment starts a line: a glob such as '**/*.x' inside a string is not one
def strip_comments(s): return BLOCK_C.sub("", LINE_C.sub(lambda m: m.group(1), s))

# 1. drift: the shared support files and the runner image are byte copies of the web app's
SHARED = ["a11y.ts", "a11y-policy.ts", "overflow.ts", "guard-policy.ts", "guard-reporter.ts", "preflight.ts"]
for f in SHARED:
    a, b = raw(gal, "e2e/support/" + f), raw(web, "e2e/support/" + f)
    say(a is not None and a == b, "support file %s is byte-identical to the web app's (a difference means the copies drifted: port the change to BOTH until the shared package exists)" % f)
a, b = raw(gal, "e2e/runner-image"), raw(web, "e2e/runner-image")
say(a is not None and a == b, "e2e/runner-image is byte-identical to the web app's (one image for the whole workspace)")
img = (a or b"").decode("utf-8", "replace")
RX = r"[a-z0-9]+(?:[.-][a-z0-9]+)*(?::[0-9]{1,5})?(?:/[a-z0-9]+(?:[._-][a-z0-9]+)*)+:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}@sha256:[0-9a-f]{64}"
say(re.fullmatch(RX + r"\n?", img) is not None and img.count("\n") <= 1, "e2e/runner-image is ONE line, an image reference pinned by tag and digest")

# 2. the fixture: its guard part cannot be byte-identical (the web file also carries the fake-API fixture), so the WEB file's hash is pinned
wf = raw(web, "e2e/support/fixtures.ts")
got = hashlib.sha256(wf).hexdigest() if wf is not None else "(missing)"
say(got == pin, "the web app's e2e/support/fixtures.ts hash is the pinned one%s" % ("" if got == pin else " (now %s): the web fixture's guard changed: port the change to apps/gallery/e2e/support/fixtures.ts, THEN update web_fixtures_sha in this suite" % got[:12]))
gf = read(gal, "e2e/support/fixtures.ts")
need = ["GUARD_ANNOTATION", "guardBrowser", "browserGuardArmed", "weberror", "assertNoOverflow", "assertAccessible", "judgeStale: true", "judgeStale: false, skipBlank: true", "waitFor({ state: 'attached'", "skips are not allowed", "not.toEqual([])", "{ auto: true }", "foreign"]
miss = [n for n in need if n not in gf]
say(not miss, "the gallery fixture keeps the web fixture's guard (annotation handshake, browser guard, console/page-error/request guards, final-state check, auto fixture)" + ("" if not miss else ": missing " + ", ".join(miss)))

# 3. the unit's manifest
try: pj = json.loads(read(gal, "package.json"))
except ValueError: pj = {}
sc = pj.get("scripts", {})
say(pj.get("name") == "@ds-scope/gallery" and pj.get("private") is True and pj.get("type") == "module", "package.json: @ds-scope/gallery, private, ESM")
say(sc.get("typecheck") == "tsc -p tsconfig.json" and sc.get("test") == "vitest run" and sc.get("e2e") == "tsc -p e2e/tsconfig.json && playwright test" and sc.get("e2e:prepare") == "pnpm --filter @ds-scope/theme run build", "package.json scripts: typecheck, test (a real unit test run), e2e (type check then the runner) and e2e:prepare (the theme stylesheet), exactly as the root's browser-tier contract wants them")
cat = {}
for l in read(root_ws, "pnpm-workspace.yaml").splitlines():
    m = re.match(r'^  "?([^":]+)"?: *(\S+)\s*$', l)
    if m: cat[m.group(1)] = m.group(2)
deps = {}
for f in ("dependencies", "devDependencies", "peerDependencies"): deps.update(pj.get(f, {}))
bad = [k + "=" + v for k, v in deps.items() if v not in ("catalog:", "workspace:*")]
nocat = [k for k, v in deps.items() if v == "catalog:" and k not in cat]
say(deps and not bad and not nocat, "every dependency is catalog: (each in the root catalog) or workspace:*" + ("" if not (bad or nocat) else ": " + ", ".join(bad + nocat)))
say(set(deps) >= {"@playwright/test", "@axe-core/playwright", "vite", "vitest", "react", "react-dom", "@ds-scope/ui", "@ds-scope/theme"}, "the dependencies the tier needs are declared (runner, scanner, bundler, unit test runner, react, the ui and theme packages)")
try: mj = json.load(open(modjson))
except (OSError, ValueError): mj = {}
units = {u.get("id"): u for u in mj.get("units", [])}
g = units.get("gallery", {})
say(g.get("kind") == "app" and g.get("language") == "ts" and g.get("path") == "apps/gallery", "design-system/module.json declares the unit gallery: kind app, language ts, path apps/gallery")
say(mj.get("placement", {}).get("apps/**") == "root" and mj.get("placement", {}).get("packages/**") == "root", "design-system/module.json places apps/** and packages/** at the repository root")

# 4. rows are discovered, never listed: the glob covers every rows file of the package
disc = read(gal, "src/discover.ts")
globs = re.findall(r"import\.meta\.glob(?:<[^>]*>)?\(\s*'([^']+)'", disc)
say(globs == ["../../../packages/ui/test/rows/*.rows.tsx"], "src/discover.ts takes rows with ONE glob of packages/ui/test/rows/*.rows.tsx" + ("" if globs == ["../../../packages/ui/test/rows/*.rows.tsx"] else " (found %r)" % globs))
say(not re.search(r"from\s+'[^']*\.rows(\.tsx)?'", disc + read(gal, "src/main.tsx")), "no rows file is imported by name (a component added to the package appears with no edit here)")
files = sorted(os.listdir(rows_dir)) if os.path.isdir(rows_dir) else []
patt = (globs[0].rsplit("/", 1)[1] if globs else "*.rows.tsx")
rowsfiles = [f for f in files if ".rows." in f or f.endswith("rows.tsx") or f.endswith("rows.ts")]
unmatched = [f for f in rowsfiles if not fnmatch.fnmatchcase(f, patt)]
say(len(rowsfiles) >= 4 and not unmatched, "every rows file of the package (%d found) is matched by the glob%s" % (len(rowsfiles), "" if not unmatched else ": the gallery would NOT render " + ", ".join(unmatched)))
mp = read(gal, "e2e/index.spec.ts")
say("readdirSync(ROWS_DIR)" in mp and "contributes no row" in mp, "the index spec compares the package's rows files with the manifest (a rows file that contributes no row fails the tier)")

# 5. ports and projects
def consts(base):
    s = strip_comments(read(base, "e2e/support/constants.ts"))
    return {k: int(v) for k, v in re.findall(r"export const (APP_PORT|API_PORT|NOKEY_PORT) = (\d+);", s)}
gp, wp = consts(gal), consts(web)
say(len(gp) == 3 and len(wp) == 3 and not (set(gp.values()) & set(wp.values())), "the gallery's three ports %s do not collide with the web app's %s" % (sorted(gp.values()), sorted(wp.values())))
cst = strip_comments(read(gal, "e2e/support/constants.ts"))
projs = re.findall(r"\{ name: '([a-z-]+)', width: (\d+), scheme: '(light|dark)' \}", cst)
say(projs == [("narrow", "360", "light"), ("medium", "768", "light"), ("wide", "1280", "light"), ("narrow-dark", "360", "dark")], "four projects: narrow 360, medium 768, wide 1280 (light) and narrow-dark 360 (dark)")

# 6. the runner configuration keeps its policy
cfg = strip_comments(read(gal, "playwright.config.ts"))
say("forbidOnly: true" in cfg and "retries: 0" in cfg and "failOnFlakyTests: true" in cfg, "playwright.config.ts: forbidOnly, retries 0, failOnFlakyTests")
say(cfg.count("reuseExistingServer: false") == 1 and "reuseExistingServer: true" not in cfg, "playwright.config.ts: the one server is never reused (a stale build is never the thing under test)")
say("guard-reporter.ts" in cfg and "preflight.ts" in cfg and "scripts/manifest.ts" in cfg and re.search(r"^\s*globalTimeout,", cfg, re.M) is not None, "playwright.config.ts: runs the shared pre-flight, writes the row manifest, keeps the guard reporter and a global time bound")
say("PROJECT_DEFS.map" in cfg and "SPEC_PROJECTS" in cfg, "playwright.config.ts: projects come from constants.ts (the pre-flight reads the same list)")

# 7. specs: none focused or skipped, all through the shared fixture, every SPEC_PROJECTS entry is a real spec and every spec runs somewhere
specs = sorted(f for f in os.listdir(os.path.join(gal, "e2e")) if f.endswith(".spec.ts")) if os.path.isdir(os.path.join(gal, "e2e")) else []
probs = []
for f in specs:
    s = strip_comments(read(gal, "e2e/" + f))
    if re.search(r"\.(only|skip|fixme|fail)\s*\(|\.describe\.(only|skip)|test\.slow", s): probs.append(f + " is focused, skipped or marked")
    if re.search(r"from\s*['\"](@playwright/test|playwright|playwright-core)", s): probs.append(f + " imports the runner directly")
    if "./support/fixtures.ts" not in s: probs.append(f + " does not import the shared fixture")
    if "settled(" not in s: probs.append(f + " never calls settled")
say(len(specs) >= 5 and not probs, "%d specs, none focused or skipped, each through the shared fixture and each calling settled%s" % (len(specs), "" if not probs else ": " + "; ".join(probs)))
mapped = re.findall(r"'([a-z-]+\.spec\.ts)':", cst)
say(set(mapped) <= set(specs) and "rows.spec.ts" not in mapped, "SPEC_PROJECTS names only real specs, and rows.spec.ts (every row, every project) is not restricted")
want = {"rows.spec.ts", "focus.spec.ts", "rtl.spec.ts", "media.spec.ts", "index.spec.ts"}
say(want <= set(specs), "the specs exist: rows (every row, every project: state check, containment, target size), focus ring, right-to-left, media (forced colours, reduced motion) and index")
rs = strip_comments(read(gal, "e2e/rows.spec.ts"))
say("judgeContainment(await held(page))" in rs and "judgeTargets(targets)" in rs and "clickTargets(page)" in rs and "'containment'" in rs and "'target-size'" in rs and ".filter(" not in rs and "includes(row.component" not in rs, "rows.spec.ts runs the containment and the target-size checks on EVERY row (what the row renders decides which has controls: no filter, no list of component names)")

# 8. pinned list sizes
kfe = entries(read(gal, "e2e/support/known-failures.ts"), "KNOWN_FAILURES")
n_kf = -1 if kfe is None else len(kfe)
n_match = -1 if kfe is None else sum(1 for e in kfe if re.search(r"\bmatch\s*:", e))
say(n_match == n_kf, "every known-failure entry names the problems it excuses (`match`): %d entries, %d `match` fields (an entry without one would excuse a whole row)" % (n_kf, n_match))
say(n_kf == pinned_kf, "the known-failure list has the pinned %d entries (it has %d): adding one is a deliberate edit of this suite, and a fixed component deletes its entry" % (pinned_kf, n_kf))
exe = entries(read(gal, "e2e/support/a11y-policy.ts"), "EXCEPTIONS")
n_exc = -1 if exe is None else len(exe)
say(n_exc == pinned_exc, "the accessibility exception table has the pinned %d entries (it has %d)" % (pinned_exc, n_exc))

# 8b. the rows-support plugin: refuses test-tree imports at resolve time, checks the built bundle, stubs the one inert helper
stub = strip_comments(read(gal, "rows-support-stub.ts"))
say(stub.count("this.error(") >= 3 and "async resolveId" in stub and "async transform(" in stub and "generateBundle(" in stub and "declareCallbacks = () => (names) => names" in stub, "rows-support-stub.ts: the resolve step refuses a test-tree import (this.error), the stubbed helper is taken by a named import only, the bundle check fails a build holding test tooling, and the one inert helper is stubbed")
say(os.path.isfile(os.path.join(gal, "test/bundle.test.ts")), "a unit test builds the gallery bundle and refuses a test runner, a testing library or a test-tree helper in it (test/bundle.test.ts)")

# 9. README
rd = read(os.path.dirname(modjson), "README.md")
sec = re.search(r"^## Gallery \(`apps/gallery`\)\n(.*?)(?=^## |\Z)", rd, re.S | re.M)
body = sec.group(1) if sec else ""
needs = ["e2e:prepare", "run e2e", "Known failures", "Not proven", "known-failures.ts", "?c=<Component>&row=", "GALLERY_LIVE=1", "ds-gallery-selftest.sh", "design-system alone", "not judged"]
miss = [n for n in needs if n not in body]
say(sec is not None and not miss, "design-system README has its '## Gallery' section with what it is, how to run it, the known-failure list and what is not proven" + ("" if not miss else ": missing " + ", ".join(miss)))

# 10. no product name in code comments or README prose
BRAND = re.compile(r"\b(playwright|axe|axe-core|chromium|chrome|vite|vitest|react|storybook|firefox|webkit|safari|jest|cypress|lighthouse)\b", re.I)
hits = []
copied = {"e2e/support/" + f for f in SHARED}
for dp, dn, fn in os.walk(gal):
    dn[:] = [d for d in dn if d not in ("node_modules", ".e2e-out", ".e2e-report", "dist", "test-results")]
    for f in fn:
        rel = os.path.relpath(os.path.join(dp, f), gal)
        if rel in copied or not f.endswith((".ts", ".tsx", ".css", ".html")): continue
        s = read(gal, rel)
        comments = [m.group(0) for m in BLOCK_C.finditer(s)] + [m.group(0) for m in LINE_C.finditer(s)] + re.findall(r"<!--.*?-->", s, re.S)
        for c in comments:
            mm = BRAND.search(c)
            if mm: hits.append("%s: %r" % (rel, mm.group(0)))
prose = re.sub(r"```.*?```", "", body, flags=re.S)
prose = re.sub(r"`[^`]*`", "", prose)
mm = BRAND.search(prose)
if mm: hits.append("README gallery section: %r" % mm.group(0))
say(not hits, "no product name in a code comment of the gallery (the byte copies excepted) or in the README section's prose" + ("" if not hits else ": " + "; ".join(hits[:4])))
print("\n".join(out))
PY

ui_rows="$ds_mod/packages/ui/test/rows"
run_checker() { # <gallery> <web> <rows dir> <module.json> <root dir>
  python3 -I -B "$checker" "$1" "$2" "$3" "$4" "$5" "$web_fixtures_sha" "$pinned_known_failures" "$pinned_exceptions" 2>&1
}
out="$(run_checker "$gal" "$web" "$ui_rows" "$ds_mod/module.json" "$root_mod")"
report "$out"
[[ -n "$out" ]] || fail "the hermetic checker printed nothing"

# ---- the external anchors occur exactly once (a package change that moves one turns this red NOW, not in a live run)
anchor_script="$tmp/anchors.py"
cat >"$anchor_script" <<'PYA'
import os, sys
root, listing = sys.argv[1:3]
parts = open(listing, "rb").read().decode("utf-8").split("\0")
pairs = list(zip(parts[0::2], parts[1::2]))
bad = []
for f, text in pairs:
    try: n = open(os.path.join(root, f), encoding="utf-8").read().count(text)
    except OSError: n = -1
    if n != 1:
        bad.append("FAIL external anchor in %s (%s): %s: the component package moved this text: update the anchor in scripts/tests/ds-gallery-selftest.sh (EXTERNAL ANCHORS block)" % (f, repr(text[:48]), "the file is missing" if n < 0 else "it occurs %d times, not once" % n))
print("\n".join(bad) if bad else "ok   all %d external anchors (the text the live mutants edit outside the gallery) occur exactly once in the component package's current tree" % len(pairs))
PYA
write_anchors() { # <file>: the anchor table as a NUL-separated file, text pairs
  local i; : >"$1"
  for i in "${!ANCHOR_FILES[@]}"; do printf '%s\0%s\0' "${ANCHOR_FILES[$i]}" "${ANCHOR_TEXTS[$i]}" >>"$1"; done
}
check_anchors() { python3 -I -B "$anchor_script" "$1" "$2" 2>&1; }
write_anchors "$tmp/anchors.bin"
c="$(check_anchors "$ds_mod" "$tmp/anchors.bin")"
report "$c"
if grep -q '^ok' <<<"$c"; then
  saved_texts=("${ANCHOR_TEXTS[@]}")
  ANCHOR_TEXTS[2]="${saved_texts[2]}ABSENT"; write_anchors "$tmp/anchors-absent.bin"
  c="$(check_anchors "$ds_mod" "$tmp/anchors-absent.bin")"
  if grep -E "^FAIL external anchor in .* it occurs 0 times.*the component package moved this text: update the anchor in scripts/tests/ds-gallery-selftest.sh" <<<"$c" >/dev/null; then pass "mutation: an anchor changed to text that is absent: the anchor check is RED ($(head -n 1 <<<"$c" | cut -c1-110)); control GREEN above"
  else fail "mutation: an absent anchor was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  ANCHOR_TEXTS[2]="ds-"; write_anchors "$tmp/anchors-twice.bin"
  c="$(check_anchors "$ds_mod" "$tmp/anchors-twice.bin")"
  if grep -E "^FAIL external anchor in .*it occurs [2-9][0-9]* times, not once" <<<"$c" >/dev/null; then pass "mutation: an anchor that occurs more than once: the anchor check is RED ($(head -n 1 <<<"$c" | cut -c1-110)); control GREEN above"
  else fail "mutation: an ambiguous anchor was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  ANCHOR_TEXTS=("${saved_texts[@]}")
fi

patch() { # <file> <old> <new>: fails when the text is absent (a patch that changes nothing is a failure)
  python3 -I -B - "$1" "$2" "$3" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s: sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PY
}
patch1() { # <file> <old> <new>: like patch, and the anchor must occur EXACTLY once in the file it edits
  python3 -I -B - "$1" "$2" "$3" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1: sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PY
}

# ---- the live mutants use the anchor block and nothing else (read from this suite's own source): every call of the live patch helper takes its file
# from an F_* variable and its anchor from the A_* variable the block declares FOR THAT FILE (the `anchor <A_> "$F_" <text>` lines are the table of
# triples: name -> file -> anchor), and every entry of the table is used by some mutant (a dead entry rots). Only the text after the live-section
# marker is read as mutants; a literal anchor, an alias variable, or an anchor aimed at another file's F_ fails here, not minutes into a live run.
use_script="$tmp/anchoruse.py"
cat >"$use_script" <<'PYU'
import re, sys
MARK = "\n# ---- live" + " section\n"
src = open(sys.argv[1], encoding="utf-8").read()
out = []
if src.count(MARK) != 1:
    print("FAIL the live-section marker occurs %d times, not once: the anchor-use check cannot tell the mutants from the rest" % src.count(MARK)); sys.exit(0)
head, tail = src.split(MARK)
table = re.findall(r'^anchor (A_[A-Z0-9_]+) "\$(F_[A-Z0-9_]+)" ', head, re.M)
files = dict(re.findall(r'^(F_[A-Z0-9_]+)="([^"]*)"', head, re.M))
pair = dict(table)
calls = [l for l in tail.splitlines() if not l.lstrip().startswith("#") for _ in [0] if re.search(r"(?<![\w-])patch" "1 ", l)]
used = set()
STRICT = re.compile(r'(?<![\w-])patch' r'1 "\$ws/\$(F_[A-Z0-9_]+)" "\$(A_[A-Z0-9_]+)"(?= )')
for l in calls:
    ms = STRICT.findall(l)
    n = len(re.findall(r"(?<![\w-])patch" "1 ", l))
    if len(ms) != n:
        out.append("FAIL a live mutant patches a file outside the gallery without taking BOTH arguments from the anchor block (write `<helper> \"$ws/$F_X\" \"$A_X\" <new text>`; no literal path, no literal anchor, no alias variable): %s" % l.strip()[:90]); continue
    for f, a in ms:
        used.add(a)
        if a not in pair: out.append("FAIL a live mutant uses %s, which the anchor block does not declare: %s" % (a, l.strip()[:90]))
        elif pair[a] != f: out.append("FAIL a live mutant pairs %s with %s but the block declares it for %s: %s" % (a, f, pair[a], l.strip()[:90]))
for a, f in table:
    if a not in used: out.append("FAIL anchor %s is declared in the block and used by no live mutant (a dead entry rots: delete it)" % a)
for f in files:
    if f not in dict((v, k) for k, v in table): out.append("FAIL file variable %s is declared in the block and no anchor is declared for it" % f)
if len(table) < 1 or not calls: out.append("FAIL the anchor-use check found no table or no live mutant call (it would pass nothing)")
print("\n".join(out) if out else "ok   the live mutants use only the anchor block: %d calls, each with its file's own anchor; all %d declared anchors used" % (len(calls), len(table)))
PYU
check_use() { python3 -I -B "$use_script" "$1" 2>&1; }
self="${BASH_SOURCE[0]}"
c="$(check_use "$self")"
report "$c"
if grep -q '^ok' <<<"$c"; then
  usepatch() { # <copy> head|tail <old> <new>: tail: the text occurs exactly once after the marker; head: the first occurrence before it
    python3 -I -B - "$@" <<'PY'
import sys
p, part, old, new = sys.argv[1:5]
M = "\n# ---- live" + " section\n"
h, t = open(p).read().split(M)
if part == "head":
    if old not in h: sys.exit(1)
    h = h.replace(old, new, 1)
else:
    if t.count(old) != 1: sys.exit(1)
    t = t.replace(old, new, 1)
open(p, "w").write(h + M + t)
PY
  }
  umut() { # <name> <reason regex> <head|tail> <old> <new>
    local name="$1" re="$2" part="$3" old="$4" new="$5" cp="$tmp/suite-copy-$RANDOM.sh"
    cp "$self" "$cp"
    if ! usepatch "$cp" "$part" "$old" "$new"; then fail "mutation: $name" "the patch changed nothing"; return; fi
    c="$(check_use "$cp")"
    if grep -E "^FAIL .*($re)" <<<"$c" >/dev/null; then pass "mutation: $name: the anchor-use check is RED ($(grep -E "^FAIL .*($re)" <<<"$c" | head -n 1 | cut -c1-100)); control GREEN above"
    else fail "mutation: $name: the anchor-use check was not RED for the stated reason" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  }
  umut "a live mutant takes a literal anchor" "without taking BOTH arguments" tail 'patch1 "$ws/$F_IN_CSS" "$A_IN_LABEL"' 'patch1 "$ws/$F_IN_CSS" ".ds-input__label {"'
  umut "a live mutant aims an anchor at another file's F_ variable" "pairs A_IN_LABEL with F_CB_CSS" tail 'patch1 "$ws/$F_IN_CSS" "$A_IN_LABEL"' 'patch1 "$ws/$F_CB_CSS" "$A_IN_LABEL"'
  umut "a live mutant goes through an alias variable" "without taking BOTH arguments" tail 'patch1 "$ws/$F_CB_CSS" "$A_CB_BOX"' 'patch1 "$cb_css" "$A_CB_BOX"'
  umut "an anchor is declared in the block and no mutant uses it" "anchor A_DEAD is declared in the block and used by no live mutant" head 'anchor A_TOKEN_SIZE ' 'anchor A_DEAD "$F_IN_CSS" "dead"
anchor A_TOKEN_SIZE '
fi

# ---- the structural entry counter: an entry is an object literal at the top level of the array, whatever its layout
mkdir -p "$tmp/ent"
ent() { printf '%s\n' "$2" >"$tmp/ent/$1.ts"; }
entc() { python3 -I -B "$checker" --entries "${3:-KNOWN_FAILURES}" "$tmp/ent/$1.ts" 2>&1; }
D='export const KNOWN_FAILURES: readonly KnownFailure[] = ['
ent one "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];"
ent multi "$D
  {
    check: 'focus',
    component: 'X',
    row: 'y',
    reason: 'r',
    match: [/^x/],
  },
];"
ent two "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
  {
    check: 'rtl', component: 'Z',
    row: 'w', reason: 'q', match: [/^z/],
  },
];"
ent commented "$D
  // { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
  /* { check: 'rtl' }, */
];"
ent braces "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'a { and ] and } in a string, and \"quoted\" \\' too', match: [/\\{x\\]/, /[}\\]]/] },
];"
ent none "export const KNOWN_FAILURES: readonly KnownFailure[] = [];"
entcase() { # <fixture> <want> <what>
  local got; got="$(entc "$1")"
  if [[ "$got" == "$2" ]]; then pass "entry counter: $3 -> $2"; else fail "entry counter: $3" "want $2, got $got"; fi
}
entcase one 1 "a one-line entry"
entcase multi 1 "a multi-line entry (the formatter's layout)"
entcase two 2 "two entries in mixed layouts"
entcase commented 0 "a commented-out entry (line and block comments)"
entcase braces 1 "a pattern string and a regex holding { } ] are counted once"
entcase none 0 "the empty list"
# the mutant: the counter reverted to the line pattern; the multi-line entry is then missed (the one-line entry still counts: the control)
cm="$tmp/check-line-pattern.py"; cp "$checker" "$cm"
if [[ "$(entc multi)" == 1 ]] && patch "$cm" '    return found
' "    return re.findall(r\"\\{ check: '\", src)
"; then
  ml="$(python3 -I -B "$cm" --entries KNOWN_FAILURES "$tmp/ent/multi.ts")"; ol="$(python3 -I -B "$cm" --entries KNOWN_FAILURES "$tmp/ent/one.ts" 2>&1)"
  if [[ "$ml" == "0" && "$ol" == "1" ]]; then pass "mutation: the entry counter reverted to the line pattern: RED on the multi-line entry (counts 0, not 1); the one-line control still counts 1"
  else fail "mutation: the line-pattern counter was not RED on the multi-line case" "multi=$ml one=$ol"; fi
else fail "mutation: the line-pattern counter" "control not green or the patch changed nothing"; fi

# ---- unit-test and typecheck files exist and the gallery has no committed build output
if [[ -d "$gal/node_modules" || -d "$gal/.e2e-out" || -d "$gal/dist" ]] && [[ -z "${PKG_SRC:-}" ]]; then fail "the gallery directory holds build output (node_modules, .e2e-out or dist)"; else pass "the gallery directory holds no build output"; fi
[[ -n "$(find "$gal/test" -name '*.test.ts' 2>/dev/null | head -n 1)" ]] && pass "the unit test script runs real test files (test/*.test.ts)" || fail "no unit test files"

# ---- mutations of the hermetic rules: each on a scratch placement, the unmutated placement of the same function GREEN first
place() { # <name>: gallery, web, rows dir and module.json copied side by side under $tmp/m/<name>
  local d="$tmp/m/$1"; mkdir -p "$d/web/e2e/support" "$d/rows"
  cp -R "$gal" "$d/gal"; cp -R "$web/e2e/." "$d/web/e2e/"; cp "$ui_rows"/* "$d/rows/"; cp "$ds_mod/module.json" "$ds_mod/README.md" "$d/"
  echo "$d"
}
chk() { run_checker "$1/gal" "$1/web" "$1/rows" "$1/module.json" "$root_mod"; }
d="$(place control)"; c="$(chk "$d")"
if grep -q '^FAIL' <<<"$c"; then fail "mutation control: the unmutated placement is GREEN" "$(grep '^FAIL' <<<"$c" | head -n 2 | head -c 300)"; ctl_ok=0
else pass "mutation control: the unmutated scratch placement is GREEN (every mutant below is placed the same way)"; ctl_ok=1; fi
hmut() { # <name> <expected FAIL regex> <patch file relative to the placement> <old> <new>
  local name="$1" re="$2" f="$3" old="$4" new="$5" d c
  [[ "$ctl_ok" == 1 ]] || { skip "mutation: $name" "its control is not green"; return; }
  d="$(place "$name")"
  if ! patch "$d/$f" "$old" "$new"; then fail "mutation: $name" "the patch changed nothing (anchor absent in $f)"; return; fi
  c="$(chk "$d")"
  if grep -E "^FAIL .*($re)" <<<"$c" >/dev/null; then pass "mutation: $name: the checker is RED ($(grep -E "^FAIL .*($re)" <<<"$c" | head -n 1 | cut -c1-110))"
  else fail "mutation: $name: the checker was not RED for the stated reason" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
}
hmut "one byte changed in a copied support file (a11y.ts)" "support file a11y.ts is byte-identical" "gal/e2e/support/a11y.ts" "analyze()" "analyze() "
hmut "one byte changed in the shared pre-flight copy (preflight.ts)" "support file preflight.ts is byte-identical" "gal/e2e/support/preflight.ts" "process.exit(" "process.exit( "
hmut "one byte changed in the web app's overflow.ts (the gallery copy is now behind)" "support file overflow.ts is byte-identical" "web/e2e/support/overflow.ts" "TOLERANCE = 1" "TOLERANCE = 2"
hmut "the runner image differs from the web app's" "runner-image is byte-identical" "gal/e2e/runner-image" "sha256:1507" "sha256:1508"
hmut "the web fixture's guard changed (its hash moves)" "web app's e2e/support/fixtures.ts hash is the pinned one" "web/e2e/support/fixtures.ts" "FIRST_RENDER_MS = 30_000" "FIRST_RENDER_MS = 31_000"
hmut "the gallery fixture loses the page-error guard" "gallery fixture keeps the web fixture's guard" "gal/e2e/support/fixtures.ts" "weberror" "web_err"
hmut "the rows glob is narrowed to one component" "src/discover.ts takes rows with ONE glob" "gal/src/discover.ts" "rows/*.rows.tsx'" "rows/Button.rows.tsx'"
if [[ "$ctl_ok" == 1 ]]; then
  d="$(place unmatched-rows)"; cp "$d/rows/Switch.rows.tsx" "$d/rows/Zed.rows.ts"; c="$(chk "$d")"
  if grep -E "^FAIL .*would NOT render Zed.rows.ts" <<<"$c" >/dev/null; then pass "mutation: a rows file the glob does not match appears in the package: the checker is RED (would NOT render Zed.rows.ts)"
  else fail "mutation: an unmatched rows file was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
fi
hmut "a rows file is imported by name" "no rows file is imported by name" "gal/src/main.tsx" "import { discover }" "import { rows as r0 } from '../../../packages/ui/test/rows/Button.rows'; import { discover }"
hmut "a dependency pinned outside the catalog" "every dependency is catalog:" "gal/package.json" '"react": "catalog:"' '"react": "19.3.1"'
hmut "the apps placement removed from the module manifest" "places apps/\*\* and packages/\*\*" "module.json" '"apps/**": "root"' '"apps/x": "root"'
hmut "the gallery unit removed from the module manifest" "declares the unit gallery" "module.json" '"id": "gallery"' '"id": "galleryx"'
hmut "a gallery port equal to the web app's" "do not collide with the web app's" "gal/e2e/support/constants.ts" "APP_PORT = 4183" "APP_PORT = 4173"
hmut "a spec skips a test" "none focused or skipped" "gal/e2e/index.spec.ts" "test('an address that names no row" "test.skip('an address that names no row"
hmut "a spec imports the runner directly" "none focused or skipped" "gal/e2e/focus.spec.ts" "import { settled, test } from './support/fixtures.ts';" "import { settled } from './support/fixtures.ts'; import { test } from '@playwright/test';"
hmut "the global time bound is removed from the config" "keeps the guard reporter and a global time bound" "gal/playwright.config.ts" "  globalTimeout," ""
hmut "a stale server may be reused" "never reused" "gal/playwright.config.ts" "reuseExistingServer: false" "reuseExistingServer: true"
hmut "the known-failure list grows by one entry" "known-failure list has the pinned" "gal/e2e/support/known-failures.ts" "export const KNOWN_FAILURES: readonly KnownFailure[] = [];" "export const KNOWN_FAILURES: readonly KnownFailure[] = [
  { check: 'focus', component: 'X', row: 'y', reason: 'a made-up entry', match: [/^x/] },
];"
hmut "a known-failure entry with no match (it would excuse the whole row)" "every known-failure entry names the problems it excuses" "gal/e2e/support/known-failures.ts" "KNOWN_FAILURES: readonly KnownFailure[] = [];" "KNOWN_FAILURES: readonly KnownFailure[] = [{ check: 'focus', component: 'X', row: 'y', reason: 'no match field' }];"
hmut "the rows spec filters the containment and target-size checks to a list of components" "rows.spec.ts runs the containment and the target-size checks on EVERY row" "gal/e2e/rows.spec.ts" "for (const row of readManifest()) {" "for (const row of readManifest().filter((r) => ['Button'].includes(r.component))) {"
hmut "the rows spec no longer measures containment" "rows.spec.ts runs the containment and the target-size checks on EVERY row" "gal/e2e/rows.spec.ts" "judgeContainment(await held(page))" "judgeContainment([])"
hmut "the rows spec no longer judges the click targets" "rows.spec.ts runs the containment and the target-size checks on EVERY row" "gal/e2e/rows.spec.ts" "judgeTargets(targets)" "judgeTargets([])"
hmut "the plugin's bundle check is removed" "rows-support-stub.ts: the resolve step refuses" "gal/rows-support-stub.ts" "generateBundle(_options, bundle) {" "generateBundleOff(_options, bundle) {"
hmut "the plugin no longer refuses a test-tree import" "rows-support-stub.ts: the resolve step refuses" "gal/rows-support-stub.ts" "return this.error(" "return this.warn("
hmut "a product name in a code comment" "no product name" "gal/src/routes.ts" "// The address of one row" "// A react-style address of one row"
hmut "the README section is removed" "design-system README has its '## Gallery' section" "README.md" "## Gallery (\`apps/gallery\`)" "## Galleries"

# ---- live section
if [[ -z "${GALLERY_LIVE:-}" ]]; then
  skip "live section (install, type check, unit tests, the tier, mutants)" "GALLERY_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
elif [[ "$(id -u)" == "0" ]]; then
  skip "live section" "running as root: the browser must run as a non-root user (the official image provides one)"
else
  browsers="${PLAYWRIGHT_BROWSERS_PATH:-}"
  if [[ -z "$browsers" ]]; then
    for browsers in "$orig_home/.cache/ms-playwright" /ms-playwright; do [[ -d "$browsers" ]] && break; done
  fi
  if [[ -z "$(find "$browsers" -maxdepth 1 -name 'chromium*' 2>/dev/null | head -n 1)" ]]; then
    skip "live section" "no browser build under $browsers: run this inside the official image; the suite never downloads a browser"
  else
    export PLAYWRIGHT_BROWSERS_PATH="$browsers" PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
    ws="$tmp/ws"; mkdir -p "$ws/packages" "$ws/apps" "$tmp/pnpmhome"
    export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
    live_start=$SECONDS
    cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$root_mod/pnpm-workspace.yaml" "$ws/"
    for p in tokens theme ui; do cp -R "$ds_mod/packages/$p" "$ws/packages/$p"; done
    cp -R "$gal" "$ws/apps/gallery"; g="$ws/apps/gallery"
    ins="$(cd "$ws" && NODE_OPTIONS="--dns-result-order=ipv4first --no-network-family-autoselection" timeout 250 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
    if [[ ! -d "$g/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
    else
      pass "live: pnpm install --ignore-scripts into a scratch workspace of the design-system alone (strict catalog, strict peers, no web-react)"
      installed="$(cd "$g" && timeout 60 pnpm exec playwright --version 2>&1 | tail -n 1)"
      [[ "$installed" == "Version $runner_pin" ]] && pass "live: the installed runner is $runner_pin (the image's version)" || fail "live: installed runner version" "$installed"
      o="$(cd "$ws" && timeout 120 pnpm --dir apps/gallery run typecheck 2>&1 | tail -n 5)"
      [[ -z "$(grep -E 'error TS' <<<"$o")" ]] && pass "live: the gallery type check is clean" || fail "live: gallery typecheck" "$(grep -E 'error TS' <<<"$o" | head -n 2 | head -c 240)"
      o="$(cd "$ws" && NO_COLOR=1 timeout 120 pnpm --dir apps/gallery run test 2>&1)"; rc=$?
      o="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$o")" # the runner may colour its summary whatever the environment says
      if [[ $rc -eq 0 && "$o" =~ Tests[^0-9]*([0-9]+)\ passed ]]; then pass "live: the gallery unit tests pass (${BASH_REMATCH[1]} tests: routes, discovery, verdicts, the known-failure list)"; else fail "live: gallery unit tests" "rc=$rc $(tail -n 5 <<<"$o" | head -c 240)"; fi

      gr="./e2e/support/guard-reporter.ts"
      pw_path="$g/node_modules/.bin:$PATH"
      sel() { (cd "$g" && PATH="$pw_path" timeout 150 playwright test --reporter=list,"$gr" "$@" 2>&1); }
      expected_tests() { python3 -I -B - "$g/.e2e-out/manifest.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1]))["rows"]
n = len(rows)
# rows x 4 projects (state check, containment, target size); focus ring x 2 (light, dark); rtl, forced colours x 1; reduced motion 1; index 2
print(4 * n + 2 * n + n + n + 1 + 2, n)
PY
      }
      # the tier is run THE WAY THE ROOT'S CI JOB RUNS IT: from the workspace root, the unit's own prepare script, then its own e2e script
      t0=$SECONDS
      out="$(cd "$ws" && timeout 60 pnpm --dir apps/gallery run e2e:prepare 2>&1 && timeout 420 pnpm --dir apps/gallery run e2e 2>&1)"; rc=$?
      tier_secs=$((SECONDS - t0))
      summary="$(grep -E '^ *[0-9]+ passed' <<<"$out" | tail -n 1 | sed 's/^ *//')"
      read -r want nrows < <(expected_tests)
      if [[ $rc -eq 0 && "$summary" =~ ^$want\ passed && -z "$(grep -E '[0-9]+ (failed|skipped|flaky|did not run)' <<<"$out")" ]]; then
        pass "live: e2e:prepare then e2e (type check, then the tier), as the root runs them, is green: $summary = the count computed from the manifest ($nrows rows); ${tier_secs}s wall on this machine including the stylesheet and app builds"
      else fail "live: pnpm e2e" "rc=$rc want $want passed; $(grep -E ' passed| failed|skipped|flaky|Error|error TS' <<<"$out" | head -n 3 | head -c 300)"; fi
      kf="$(grep -c "known-failure" "$g/.e2e-report/results.json" 2>/dev/null || true)"
      [[ "${kf:-0}" -ge 1 || "$pinned_known_failures" -eq 0 ]] && pass "live: the known failures are annotated in the run's report ($pinned_known_failures pinned entries)" || fail "live: no known-failure annotation in the report although $pinned_known_failures entries are pinned"
      list="$(cd "$g" && PATH="$pw_path" timeout 60 playwright test --list 2>&1 | tail -n 1)"
      pass "live: the tier lists its tests ($list)"

      tar -C "$ws" -cf "$tmp/pristine.tar" packages/ui/src packages/ui/test/rows packages/tokens/src packages/theme/dist
      restore() { rm -f "$ws"/packages/ui/test/rows/Zz.rows.tsx; tar -C "$ws" -xf "$tmp/pristine.tar"; }
      zz_fine() { cat >"$ws/packages/ui/test/rows/Zz.rows.tsx" <<'TSX'
export const rows = [
  { component: 'Zz', state: 'fine', render: () => <p>Fine</p> },
  { component: 'Zz', state: 'also fine', render: () => <p>Also fine</p> },
];
TSX
      }
      m_focus() { patch1 "$ws/$F_SW_CSS" "$A_SW_FOCUS" $'.ds-switch__control:focus-visible + .ds-switch__track {\n  outline: none;'; }
      m_rtl() { patch1 "$ws/$F_SW_CSS" "$A_SW_INSET" $'inset-block-start: 0;\n  left: 0;'; }
      m_size() { patch1 "$ws/$F_TOKENS" "$A_TOKEN_SIZE" '"6": { "$value": "1rem" }' && (cd "$ws" && timeout 60 pnpm --filter @ds-scope/theme run build >/dev/null 2>&1); }
      m_overflow() { cat >"$ws/packages/ui/test/rows/Zz.rows.tsx" <<'TSX'
export const rows = [
  { component: 'Zz', state: 'fine', render: () => <p>Fine</p> },
  { component: 'Zz', state: 'also fine', render: () => <p style={{ inlineSize: 700 }}>This row is wider than a narrow screen</p> },
];
TSX
      }
      m_scan() { cat >"$ws/packages/ui/test/rows/Zz.rows.tsx" <<'TSX'
export const rows = [
  { component: 'Zz', state: 'fine', render: () => <p>Fine</p> },
  { component: 'Zz', state: 'also fine', render: () => <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" /> },
];
TSX
      }
      m_track_border() { patch1 "$ws/$F_SW_CSS" "$A_SW_FORCED" $'@media (forced-colors: active) {\n  .ds-switch__track {\n    border: 0;\n  }\n\n  .ds-switch__thumb {'; }
      m_ring_oklch() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px oklch(0.35 0.15 260);'; }
      m_ring_mix() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px color-mix(in srgb, black 80%, white);'; }
      m_ring_pale() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px oklch(0.99 0 0);'; }
      m_checkbox_box() { patch1 "$ws/$F_CB_CSS" "$A_CB_BOX" $'inline-size: 1rem;\n  block-size: 1rem;'; }
      m_input_label() { patch1 "$ws/$F_IN_CSS" "$A_IN_LABEL" $'.ds-input__label {\n  text-align: left;'; }
      m_refuse_form() { printf "import { inputOf } from '../support/form.ts';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(inputOf)}</p> }];\n" >"$ws/packages/ui/test/rows/Zz.rows.tsx"; }
      m_refuse_a11y() { printf "import { roleOf } from '../support/a11y.ts';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(roleOf)}</p> }];\n" >"$ws/packages/ui/test/rows/Zz.rows.tsx"; }
      m_refuse_ns() { printf "import * as r from '../support/rendered.ts';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(r.makeSpy)}</p> }];\n" >"$ws/packages/ui/test/rows/Zz.rows.tsx"; }
      m_refuse_js_ns() { printf "import * as r from '../support/rendered.js';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(r.makeSpy)}</p> }];\n" >"$ws/packages/ui/test/rows/Zz.rows.tsx"; }
      m_button_switch() { printf "export const rows = [{ component: 'Zz', state: 'fine', render: () => <div><button type=\"button\" role=\"switch\" aria-checked=\"true\" style={{ border: '2px solid currentColor', background: 'transparent' }}>Notifications</button><span>on</span></div> }];\n" >"$ws/packages/ui/test/rows/Zz.rows.tsx"; }
      m_ring_rgb123() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px rgb(1, 2, 3);'; }
      m_track_clear() { patch1 "$ws/$F_SW_CSS" "$A_SW_FORCED" $'@media (forced-colors: active) {\n  .ds-switch__track {\n    border-color: hsl(0 0% 0% / 0);\n    forced-color-adjust: none;\n  }\n\n  .ds-switch__thumb {'; }
      m_leak() { patch1 "$ws/$F_SW_TSX" "$A_SW_IMPORT" $'import { cx } from \'../../internal/cx.ts\';\nimport { inputOf } from \'../../../test/support/form.ts\';\n(globalThis as { leak?: unknown }).leak = inputOf;'; }
      zz_second() { printf "export const rows = [{ component: 'Zz', state: 'fine', render: () => <p>Fine</p> }, { component: 'Zz', state: 'also fine', render: () => %s }];\n" "$1" >"$ws/packages/ui/test/rows/Zz.rows.tsx"; }
      m_tall_child() { zz_second '<div style={{ inlineSize: 100, blockSize: 20 }}><div style={{ blockSize: 90 }}>Tall</div></div>'; }
      m_clipped_child() { zz_second '<div style={{ inlineSize: 100, blockSize: 20, overflowY: "hidden" }}><div style={{ blockSize: 90 }}>Tall</div></div>'; }
      m_shadow_out() { zz_second '<div style={{ inlineSize: 120, blockSize: 30 }}><button type="button" style={{ inlineSize: 100, blockSize: 30, boxShadow: "0 0 0 20px black, 0 40px 0 black", outline: "10px solid red", outlineOffset: 10 }}>Hi</button></div>'; }
      m_small_unlisted() { zz_second '<button type="button" aria-label="Close" style={{ inlineSize: 10, blockSize: 10, padding: 0 }} />'; }
      m_icon_block() { patch1 "$ws/$F_BTN_CSS" "$A_ICON_BOX" $'.ds-button__icon {\n  display: inline-flex;\n  flex: none;\n  block-size: 1rem;'; }
      m_icon_button_shrunk() { patch1 "$ws/$F_BTN_CSS" "$A_ICON_SLOT" $'.ds-button__icon > :is(svg, img) {\n  flex: none;\n  inline-size: 0.5rem;\n  block-size: 0.5rem;' && patch1 "$ws/$F_IB_CSS" "$A_IB_MD" $'.ds-button.ds-icon-button--md {\n  min-inline-size: 1rem;\n  max-inline-size: 1rem;'; }
      stays_green() { # <name> <mutation function> <selection args...>: a mutation the tier must ACCEPT (the selection is green with it), after the same selection ran green without it
        local name="$1" mutation="$2" o rc; shift 2
        restore
        if ! $mutation; then fail "live mutant: $name" "the patch changed nothing or failed"; restore; return; fi
        o="$(sel "$@")"; rc=$?
        if [[ $rc -eq 0 ]] && grep -Eq '^ *[0-9]+ passed' <<<"$o" && ! grep -Eq '[0-9]+ (failed|skipped|flaky)' <<<"$o"; then pass "live mutant: $name: stays GREEN as it must ($(grep -E '^ *[0-9]+ passed' <<<"$o" | tail -n 1 | sed 's/^ *//'))"
        else fail "live mutant: $name must stay green" "rc=$rc; $(grep -E ' passed| failed|no visible|contrast' <<<"$o" | head -n 2 | head -c 240)"; fi
        restore
      }
      declare -A ctl_done=()
      mutant() { # <name> <setup for the control (or :)> <mutation function> <reason regex> <selection args...>
        local name="$1" setup="$2" mutation="$3" reason="$4"; shift 4
        local key="$setup $*" o rc
        if [[ -z "${ctl_done[$key]:-}" ]]; then
          restore; $setup; o="$(sel "$@")"; rc=$?
          if [[ $rc -ne 0 ]]; then fail "live mutant control: $name: the unmutated selection is GREEN" "$(grep -E 'passed|failed|Error' <<<"$o" | head -n 3 | head -c 300)"; restore; return; fi
          ctl_done[$key]="$(grep -E '^ *[0-9]+ passed' <<<"$o" | tail -n 1 | sed 's/^ *//')"
        fi
        restore; $setup
        if ! $mutation; then fail "live mutant: $name" "the patch changed nothing or failed"; restore; return; fi
        o="$(sel "$@")"; rc=$?
        if [[ -n "${want_red:-}" ]] && ! grep -Eq "^ *${want_red} failed" <<<"$o"; then fail "live mutant: $name" "expected exactly ${want_red} failed tests; $(grep -E ' passed| failed' <<<"$o" | head -n 2 | head -c 200)"; want_red=""; restore; return; fi
        want_red=""
        if [[ $rc -ne 0 ]] && grep -Eq "$reason" <<<"$o"; then pass "live mutant: $name: RED for the stated reason ($(grep -Eom1 "$reason" <<<"$o" | cut -c1-90)); control GREEN (${ctl_done[$key]})"
        else fail "live mutant: $name" "rc=$rc, reason /$reason/ not found; $(grep -E ' passed| failed' <<<"$o" | head -n 2 | head -c 200)"; fi
        restore
      }
      mutant "an icon that sticks out vertically (the package icon slot is shorter than the svg it holds): containment" : m_icon_block "containment: svg lies outside [^ ]*ds-button__icon[^ ]* on the block axis" rows.spec.ts --project=narrow -g 'IconButton: default'
      mutant "an icon button shrunk to 16 px wide (target size)" : m_icon_button_shrunk "the click target \(button\[type=button\]\) is 16\.00 x [0-9.]+ CSS px, below 24 x 24" rows.spec.ts --project=narrow -g 'IconButton: default'
      mutant "a child taller than the box that holds it, in a component the tier has never heard of (containment)" zz_fine m_tall_child "containment: div lies outside div on the block axis: [0-9.]+\.\.[0-9.]+ against" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a 10 x 10 native button in a component the tier has never heard of (target size from what renders, not from a list of names)" zz_fine m_small_unlisted "the click target \(button\[type=button\]\) is 10\.00 x 10\.00 CSS px, below 24 x 24" rows.spec.ts --project=narrow -g 'Zz: '
      stays_green "a child taller than its holder where the holder clips the block axis is not painted outside: not judged" m_clipped_child rows.spec.ts --project=narrow -g 'Zz: '
      stays_green "a focus ring, an outline and shadows that lie far outside a control are not part of its border box" m_shadow_out rows.spec.ts --project=narrow -g 'Zz: '
      mutant "the focus indicator removed from the Switch stylesheet" : m_focus 'no visible focus indicator appears' focus.spec.ts --project=narrow -g 'Switch: '
      mutant "a logical inset replaced by a physical one in the Switch stylesheet (right-to-left)" : m_rtl "does not lie over its track" rtl.spec.ts --project=narrow -g 'Switch: off'
      mutant "the control size token shrunk (target size)" : m_size "the click target \(label\) is 16\.00 x 32\.00" rows.spec.ts --project=narrow -g 'Checkbox: no-visible-label'
      mutant "a row made to overflow at the narrow width" zz_fine m_overflow "overflow: [0-9]+ finding" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "an accessibility violation injected into one row" zz_fine m_scan "image-alt" rows.spec.ts --project=narrow -g 'Zz: '
      # a known failure excuses only what it names: a second, different problem in the row that has an entry (a second, narrower native button next to the excused one) fails the row
      mutant "the switch track's border removed in forced colours (the thumb's border no longer stands in for it)" : m_track_border "the element that draws the control's shape has no visible" media.spec.ts --project=narrow -g 'Switch: off.* forced colours'
      stays_green "a focus ring written as a box shadow in oklch()" m_ring_oklch focus.spec.ts --project=narrow -g 'Switch: '
      stays_green "a focus ring written as a box shadow in color-mix()" m_ring_mix focus.spec.ts --project=narrow -g 'Switch: '
      mutant "a near-white oklch() ring is read (red for its contrast), not dropped as no indicator" : m_ring_pale "focus indicator contrast 1\.0[0-9]:1 < 3:1" focus.spec.ts --project=narrow -g 'Switch: '
      mutant "the native box of a checkbox with no visible label shrunk in its stylesheet (target size)" : m_checkbox_box "the click target \(label\) is 16\.00 x 32\.00" rows.spec.ts --project=narrow -g 'Checkbox: no-visible-label'
      mutant "a field's label pinned to the physical left (right-to-left)" : m_input_label "the field's label centre is -[0-9.]+ px from the field centre" rtl.spec.ts --project=narrow -g 'Input: with-a-hint'
      mutant "a rows file imports test/support/form.ts" zz_fine m_refuse_form "Zz\.rows\.tsx imports '\.\./support/form\.ts'" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a rows file imports test/support/a11y.ts" zz_fine m_refuse_a11y "Zz\.rows\.tsx imports '\.\./support/a11y\.ts'" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a rows file takes a namespace import of the rendered helper" zz_fine m_refuse_ns "Zz\.rows\.tsx takes a namespace import" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a source file of the package leaks a test-tree helper into the bundle" : m_leak "the bundle contains 1 module" rows.spec.ts --project=narrow -g 'Switch: off.*\(ltr\)'
      mutant "a rows file takes a namespace import of the rendered helper, spelled with .js" zz_fine m_refuse_js_ns "Zz\\.rows\\.tsx takes a namespace import \\(\\*\\) from '\\.\\./support/rendered\\.js'" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "the switch track's border colour set to a fully transparent hsl() in forced colours (clear by normalised alpha)" : m_track_clear "the element that draws the control's shape has no visible" media.spec.ts --project=narrow -g 'Switch: off.* forced colours'
      stays_green "a button with the switch role and its own border, followed by a text span, is its own shape in forced colours" m_button_switch media.spec.ts --project=narrow -g 'Zz: '
      stays_green "a focus ring in rgb(1, 2, 3), a colour a sentinel would collide with" m_ring_rgb123 focus.spec.ts --project=narrow -g 'Switch: '
      # a rows file added to the package appears in the gallery with no edit here: the control above ran its two rows
      zkey="zz_fine rows.spec.ts --project=narrow -g Zz: "
      [[ "${ctl_done[$zkey]:-}" == "2 passed"* ]] && pass "live: a rows file added to the package (two rows) was discovered and rendered with no edit in the gallery (${ctl_done[$zkey]})" || fail "live: the added rows file was not discovered" "${ctl_done[$zkey]:-none}"
      restore
      if diff -rq "$ws/packages/ui/src" "$ds_mod/packages/ui/src" >/dev/null && diff -rq "$ws/packages/tokens/src" "$ds_mod/packages/tokens/src" >/dev/null && diff -rq "$ws/packages/ui/test/rows" "$ui_rows" >/dev/null; then pass "live: after the mutants the scratch packages equal the repository's (nothing leaked)"; else fail "live: a mutant left a change in the scratch packages"; fi
      pass "live section wall: $((SECONDS - live_start))s"
    fi
  fi
fi

echo "$ok ok, $bad failed${skipped:+, $skipped skipped}"
[[ $bad -eq 0 ]]
