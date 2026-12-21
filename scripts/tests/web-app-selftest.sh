#!/usr/bin/env bash
# web-app-selftest.sh -- the web-react `web` application (prod-new/modules/web-react/apps/web).
# The default run is hermetic: static checks only, no network, no install, no node. It proves the manifest stays inside the
# workspace rules (scripts obey the settings check, every dependency is `catalog:` or `workspace:*`, the dependency set is the
# short list the app is allowed), the tsconfig inherits the strict base, `src/` holds none of the forbidden shapes (a COARSE text
# scan, proven on mutated copies; the real guard is test/guard.test.ts of the live section), every test file has a provenance
# header, the README has its sections and its numbered steps, and the README's catalog block names the pins.
# WEB_APP_LIVE=1 (a human, or the opt-in container job that has node >=24, pnpm 10.34.3 and the registry) adds the live section:
# a scratch workspace made of the monorepo-root files, the four sibling packages (tokens, theme, ui, api-client, format) and the
# app, `pnpm install --ignore-scripts`, typecheck + vitest, a production build (no source map reference, no marker secret from an
# unprefixed environment variable, no exposed-prefix variable that no code names, the declared variable and the theme
# stylesheet present), the README walk-through (the five numbered steps of "Adding a screen" performed with a second screen
# that reads the list endpoint), then MUTATIONS of the app, each proven RED after its unmutated control ran GREEN the same way.
# PKG_SRC=<dir> tests another copy of the app (mutation proofs of this script). Final line: `<N> ok, <M> failed[, K skipped]`.
# Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
ds_pkgs="$here/prod-new/modules/design-system/packages"
wr_pkgs="$here/prod-new/modules/web-react/packages"
pkg="${PKG_SRC:-$here/prod-new/modules/web-react/apps/web}"
# The catalog lines this app needs and monorepo-root does not carry yet (a follow-up edit owned by that module).
pending_catalog="@vitejs/plugin-react vite"
pending_plugin="6.3.0"
pending_vite="8.3.8"

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$pkg/package.json" ]] || { echo "FAIL: no app at $pkg" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/web-app.XXXXXX")" || exit 2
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

# ---- manifest: allow-list and catalog rules, read from the monorepo-root module's own definitions
cat > "$tmp/manifest-check.py" <<'PY'
import ast, json, re, sys
pj, root, pending = sys.argv[1], sys.argv[2], sys.argv[3].split()
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
d = json.load(open(pj))
src = open(root + "/scripts/monorepo_check.py").read()
vals = {}
for node in ast.parse(src).body:
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        vals[node.targets[0].id] = node.value
dep_fields = ast.literal_eval(vals["DEP_FIELDS"])
ws = vals["WORKSPACE_PKG_KEYS"].args[0]
allowed = set(ast.literal_eval(ws.left)) | set(dep_fields)
extra = sorted(set(d) - allowed)
say(not extra, "package.json keys are inside the workspace allow-list" + ("" if not extra else ": refused " + ",".join(extra)))
say(d.get("name") == "@ds-scope/web", "package name is @ds-scope/web (the scope slot literal)")
say(d.get("private") is True and d.get("type") == "module", "private, ESM")
rootpkg = json.load(open(root + "/package.json"))
say(d.get("engines") == {"node": rootpkg["engines"]["node"]}, "engines match the root's node range")
life = {"preinstall", "install", "postinstall", "prepare", "prepublish", "prepublishOnly", "preprepare", "postprepare"}
scripts = d.get("scripts", {})
say(not (set(scripts) & life), "no lifecycle script")
say(set(scripts) == {"dev", "build", "test", "typecheck", "e2e", "e2e:prepare", "flows:check"}, "scripts are exactly dev, build, test, typecheck, e2e, e2e:prepare, flows:check")
say(scripts.get("e2e:prepare") == "pnpm --filter @ds-scope/theme run build", "e2e:prepare is exactly `pnpm --filter @ds-scope/theme run build` (the stylesheet the tier needs, through the scope slot; no `||`, no `;`)")
say(scripts.get("flows:check") == "case \"${FLOWS_PROBE:-}\" in -*) echo \"flows:check: FLOWS_PROBE must not start with a dash\" >&2; exit 2;; esac; playwright test --list --reporter=json | node e2e/support/spec-flow-coverage.ts acceptance/account-summary.yaml e2e/flows.yaml ${FLOWS_PROBE:+--probe \"$FLOWS_PROBE\"}", "flows:check is exactly the CLI fed by the runner's own test list, the probe passed as one quoted argv word only when FLOWS_PROBE is set (no `||`, no `;`)")
say(scripts.get("e2e") == "tsc -p e2e/tsconfig.json && playwright test", "e2e is exactly `tsc -p e2e/tsconfig.json && playwright test` (type check first, then the tier; no `||`, no `;`)")
say(scripts.get("test") == "vitest run" and "||" not in scripts.get("test", "") and ";" not in scripts.get("test", ""), "test is one vitest invocation: no `||`, no `;` (the monorepo settings rule)")
say(scripts.get("typecheck") == "tsc -p tsconfig.json", "typecheck is exactly `tsc -p tsconfig.json` (the monorepo settings rule's grammar)")
say(scripts.get("dev") == "vite" and scripts.get("build") == "vite build", "dev is `vite` and build is `vite build`")
deps, dev = d.get("dependencies", {}), d.get("devDependencies", {})
say(sorted(deps) == ["@ds-scope/api-client", "@ds-scope/format", "@ds-scope/theme", "@ds-scope/ui", "react", "react-dom"], "the runtime dependencies are exactly react, react-dom and the four workspace packages")
say(all(deps.get("@ds-scope/" + n) == "workspace:*" for n in ("api-client", "format", "theme", "ui")), "the four workspace packages are `workspace:*`")
say(len(dev) > 0 and all(v in ("catalog:", "workspace:*") for v in {**deps, **dev}.values()), "every dependency and devDependency is `catalog:` or `workspace:*` (no exact or range version in the manifest)")
say({"vite", "@vitejs/plugin-react"} <= set(dev) and "optionalDependencies" not in d and "peerDependencies" not in d, "the bundler and its React plugin are devDependencies; no optional or peer dependencies")
runner = "@playwright/test"
scan = "@axe-core/playwright"
say(not any(re.search(r"router|query|swr|redux|zustand|jotai|tailwind|styled|emotion|eslint|playwright|cypress|puppeteer|selenium|webdriver|testcafe|nightwatch|storybook|axios|lodash|moment|dayjs|date-fns", k) for k in {**deps, **dev} if k not in (runner, scan)), "no router, data library, CSS framework, linter, other e2e runner or utility library is installed")
say(sorted(k for k in {**deps, **dev} if re.search(r"axe|a11y|accessib|pa11y|lighthouse", k)) == [scan] and dev.get(scan) == "catalog:" and scan not in deps, "the one accessibility-scan package, " + scan + ", is a devDependency spelled `catalog:`; no other scan package is installed")
say(dev.get(runner) == "catalog:" and runner not in deps, "the one browser test runner, " + runner + ", is a devDependency spelled `catalog:` and not a runtime dependency")
cat = open(root + "/pnpm-workspace.yaml").read()
m = re.search(r"^catalog:\n((?:  .*\n)+)", cat, re.M)
names = {re.sub(r"[\"']", "", l.split(":")[0].strip()) for l in m.group(1).splitlines()} if m else set()
for n in sorted(set(deps) | set(dev)):
    if {**deps, **dev}.get(n) == "workspace:*": continue
    if n in names: say(True, "catalog entry exists for " + n)
    elif n in pending: out.append("SKIP catalog entry for %s -- monorepo-root's pnpm-workspace.yaml has no `%s` line yet (a follow-up edit owned by that module)" % (n, n))
    else: say(False, "no catalog entry for " + n)
sys.stdout.write("\n".join(out) + "\n")
PY
manifest_check() { python3 -I -B "$tmp/manifest-check.py" "$1" "$root_mod" "$pending_catalog"; } # <package.json>
py_out="$(manifest_check "$pkg/package.json")" || { fail "manifest checker did not run" "$py_out"; py_out=""; }
report "$py_out"
[[ -n "$py_out" ]] || fail "manifest checker produced no output"
# hermetic mutants of the manifest: a copy that breaks one rule must FAIL that rule's line; the control copy is checked first
mkdir -p "$tmp/mm"
manifest_mutant() { # <name> <python expression editing the dict d> <expected FAIL substring>
  local f="$tmp/mm/$1.json" o
  if ! python3 -I -B - "$pkg/package.json" "$f" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
exec(sys.argv[3])
json.dump(d, open(sys.argv[2], "w"))
PY
  then fail "manifest mutant $1: the patch did not apply"; return; fi
  o="$(manifest_check "$f" | grep '^FAIL ')"
  [[ "$o" == *"$3"* ]] && echo "MUTATION-RED: manifest-$1"
  if [[ "$o" == *"$3"* ]]; then pass "manifest mutant: $1 is caught"; else fail "manifest mutant: $1 went unnoticed" "expected a FAIL naming: $3"; fi
}
cp "$pkg/package.json" "$tmp/mm/control.json"
mc_out="$(manifest_check "$tmp/mm/control.json")"
if grep -q '^FAIL ' <<<"$mc_out"; then fail "manifest control: a copy of the manifest has failing lines"; else pass "manifest control: an unmutated copy of the manifest passes every rule"; fi
manifest_mutant "a script outside the seven" 'd["scripts"]["lint"] = "eslint ."' "scripts are exactly dev, build, test, typecheck, e2e, e2e:prepare, flows:check"
manifest_mutant "e2e:prepare made a no-op" 'd["scripts"]["e2e:prepare"] = "true"' "e2e:prepare is exactly"
manifest_mutant "e2e:prepare with ||" 'd["scripts"]["e2e:prepare"] = "pnpm --filter @ds-scope/theme run build || true"' "e2e:prepare is exactly"
manifest_mutant "flows:check made a no-op" 'd["scripts"]["flows:check"] = "true"' "flows:check is exactly"
manifest_mutant "flows:check with an unquoted probe" 'd["scripts"]["flows:check"] = d["scripts"]["flows:check"].replace("\"$FLOWS_PROBE\"", "$FLOWS_PROBE")' "flows:check is exactly"
manifest_mutant "the e2e script with ||" 'd["scripts"]["e2e"] = "playwright test || true"' "e2e is exactly"
manifest_mutant "the e2e script without the type check" 'd["scripts"]["e2e"] = "playwright test"' "e2e is exactly"
manifest_mutant "a second e2e runner" 'd["devDependencies"]["cypress"] = "catalog:"' "no router, data library"
manifest_mutant "a second browser test package" 'd["devDependencies"]["puppeteer"] = "catalog:"' "no router, data library"
manifest_mutant "the runner moved to dependencies" 'd["dependencies"]["@playwright/test"] = d["devDependencies"].pop("@playwright/test")' "the one browser test runner"
manifest_mutant "the runner as an exact version" 'd["devDependencies"]["@playwright/test"] = "1.65.1"' "the one browser test runner"
manifest_mutant "the runner removed" 'del d["devDependencies"]["@playwright/test"]' "the one browser test runner"
manifest_mutant "the scan package moved to dependencies" 'd["dependencies"]["@axe-core/playwright"] = d["devDependencies"].pop("@axe-core/playwright")' "the one accessibility-scan package"
manifest_mutant "the scan package as a range" 'd["devDependencies"]["@axe-core/playwright"] = "^4.14.0"' "the one accessibility-scan package"
manifest_mutant "the scan package removed" 'del d["devDependencies"]["@axe-core/playwright"]' "the one accessibility-scan package"
manifest_mutant "a second scan package" 'd["devDependencies"]["axe-core"] = "catalog:"' "the one accessibility-scan package"
manifest_mutant "a scan package for another runner" 'd["devDependencies"]["@axe-core/webdriverio"] = "catalog:"' "no router, data library"

# ---- tsconfig: inherits the strict base; the app turns on JSX and the DOM lib and nothing else
python3 -I -B - "$pkg/tsconfig.json" "$root_mod/tsconfig.base.json" <<'PY' && pass "tsconfig extends the base, sets only jsx=react-jsx and the DOM lib, and the base is strict" || fail "tsconfig strictness"
import json, sys
t = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))["compilerOptions"]
assert t.get("extends") == "../../tsconfig.base.json", t.get("extends")
assert t.get("compilerOptions") == {"jsx": "react-jsx", "lib": ["es2023", "dom", "dom.iterable"]}, t.get("compilerOptions")
assert set(t.get("include", [])) == {"src", "test", "vite.config.ts", "vitest.config.ts"}, t.get("include")
assert not b.get("allowJs") and not b.get("checkJs")
for k in ("strict", "noUncheckedIndexedAccess", "exactOptionalPropertyTypes", "noImplicitOverride", "noFallthroughCasesInSwitch", "verbatimModuleSyntax", "isolatedModules", "noImplicitReturns", "erasableSyntaxOnly", "noUncheckedSideEffectImports"):
    assert b.get(k) is True, k
PY
extra_cfg="$(find "$pkg" -maxdepth 1 -iname 'tsconfig*.json' ! -name tsconfig.json -print | head -n 1)"
[[ -z "$extra_cfg" ]] && pass "no tsconfig*.json besides tsconfig.json in the app" || fail "an extra tsconfig file in the app" "$extra_cfg"
vcfg="$(cat "$pkg/vitest.config.ts" 2>/dev/null)"
[[ "$vcfg" == *"environment: 'jsdom'"* && "$vcfg" == *"setupFiles"* ]] && pass "vitest.config.ts selects the jsdom environment and a setup file" || fail "vitest.config.ts: jsdom environment or setupFiles not found"
for f in package.json tsconfig.json vite.config.ts vitest.config.ts index.html .env.example .gitignore README.md src/main.tsx src/App.tsx src/config.ts src/wiring.ts src/source.ts src/useRemote.ts src/remote.ts src/openRemote.ts src/DataView.tsx src/ErrorNotice.tsx src/StartupError.tsx src/screens/AccountSummary.tsx src/app.css src/css.d.ts src/env.d.ts test/setup.ts test/support/lexer.ts test/support/rules.ts test/support/fakes.ts test/guard.test.ts test/readme.test.ts test/config.test.ts test/useRemote.test.tsx test/DataView.test.tsx test/opaque.test.tsx test/bugview.test.tsx test/useRemoteThrow.test.tsx test/AccountSummary.test.tsx test/App.test.tsx; do
  [[ -f "$pkg/$f" ]] && pass "required file $f exists" || fail "required file $f is missing"
done

# ---- nothing generated is shipped or tracked
junk="$(find "$pkg" \( -name node_modules -o -name dist -o -name coverage -o -name 'pnpm-lock.yaml' -o -name 'package-lock.json' -o -name 'yarn.lock' -o -name '*.tsbuildinfo' -o -name '*.map' \) -print 2>/dev/null | head -n 3)"
[[ -z "$junk" ]] && pass "no node_modules / dist / coverage / lockfile / tsbuildinfo / source map in the app" || fail "generated files in the app" "$junk"
if git -C "$here" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git -C "$here" ls-files -- "$pkg" 2>/dev/null | grep -E '(^|/)(node_modules|dist|coverage)/|pnpm-lock\.yaml|package-lock\.json|yarn\.lock' | head -n 3)"
  [[ -z "$tracked" ]] && pass "git tracks no generated file or lockfile under the app" || fail "tracked generated files" "$tracked"
else skip "git tracked-file check" "not a git work tree"; fi
envfiles="$(find "$pkg" -maxdepth 1 -name '.env*' ! -name '.env.example' -print | head -n 1)"
[[ -z "$envfiles" ]] && pass "the only environment file in the app is .env.example" || fail "an environment file other than .env.example is in the app" "$envfiles"

# ---- source text scan (a COARSE first line: the real guard is test/guard.test.ts, which runs in the live section and in `pnpm test`).
# One python process per directory, never one per line. Comments are removed first; the ONE allowed fetch reference is removed
# from wiring.ts and counted.
cat > "$tmp/scan.py" <<'PY'
import os, re, sys
src = sys.argv[1]
hits = []
FORBIDDEN = [
    (r"\bfetch\b", "fetch"), (r"\bXMLHttpRequest\b|\bWebSocket\b|\bEventSource\b|sendBeacon", "a network API"),
    (r"\bIntl\b|toLocaleString|toLocaleDateString|toFixed|toPrecision|toExponential", "an Intl or number formatting call"),
    (r"\bNumber\s*\(|parseFloat|parseInt|\bMath\b", "a float coercion"),
    (r"dangerouslySetInnerHTML|innerHTML|outerHTML|insertAdjacentHTML", "an HTML sink"),
    (r"\beval\s*\(|new\s+Function\b", "dynamic code"),
    (r"localStorage|sessionStorage|document\.cookie|indexedDB", "browser storage"),
    (r"\bstyle\s*=\s*\{|\.style\b", "an inline style"),
    (r"\b[A-Z][A-Z0-9_]*(?:KEY|SECRET|TOKEN|PASSWORD)[A-Z0-9_]*\b", "a secret-looking name"),
    (r"\bprocess\.env\b|\brequire\s*\(|import\s*\(", "process.env, require or a dynamic import"),
    (r"https?://(?!localhost|127\.0\.0\.1)", "a URL literal"),
    (r"['\"]use (?:client|server)['\"]|export\s+default\b|:\s*any\b|\bas\s+any\b|@ts-(?:ignore|nocheck|expect-error)", "a directive, default export, any or ts directive"),
]
ALLOWED = ("react", "react-dom", "react-dom/client", "@ds-scope/ui", "@ds-scope/theme", "@ds-scope/theme/css", "@ds-scope/api-client", "@ds-scope/format")
REF = "globalThis.fetch.bind(globalThis)"
HEX = re.compile(r"#[0-9a-fA-F]{3,8}\b")
FN = re.compile(r"\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color-mix)\(")
LEN = re.compile(r"(?<![\w.#])(?<!\w-)(\d*\.?\d+)(px|rem|em|ex|ch|vh|vw|vmin|vmax|pt|pc|cm|mm|ms|s)\b")
refs = 0
for dp, _, files in os.walk(src):
    for f in sorted(files):
        p = os.path.join(dp, f)
        rel = os.path.relpath(p, src)
        text = open(p, encoding="utf-8").read()
        if f.endswith(".css"):
            body = re.sub(r"/\*.*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
            body = re.sub(r"--[\w-]+", "", body)
            body = re.sub(r"\.[A-Za-z_-][\w-]*", "", body)
            for rx, what in ((HEX, "colour"), (FN, "colour function")):
                for m in rx.finditer(body): hits.append("%s: raw %s %s" % (rel, what, m.group(0)))
            for m in LEN.finditer(body):
                if float(m.group(1)) != 0: hits.append("%s: raw length or duration %s" % (rel, m.group(0)))
        elif re.search(r"\.tsx?$", f):
            body = re.sub(r"/\*.*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
            body = re.sub(r"(?m)^\s*//.*$", "", body)
            body = re.sub(r"(?m)(?<![:'\"`])//[^'\"`\n]*$", "", body)
            if rel == "wiring.ts":
                refs += body.count(REF)
                body = body.replace(REF, "")
                body = body.replace("fetch:", "")
            if rel.endswith(".d.ts"): continue
            for rx, what in FORBIDDEN:
                if re.search(rx, body): hits.append("%s: %s" % (rel, what))
            for m in re.finditer(r"(?:from|import)\s+'([^']+)'", body):
                s = m.group(1)
                if s.startswith("./") or s.startswith("../"):
                    if not re.search(r"\.(ts|tsx|css)$", s): hits.append("%s: relative import without extension %s" % (rel, s))
                elif s not in ALLOWED: hits.append("%s: import of %s" % (rel, s))
if refs != 1: hits.append("wiring.ts: %d globalThis.fetch.bind(globalThis) references, exactly one expected" % refs)
sys.stdout.write("\n".join(sorted(hits)) + ("\n" if hits else ""))
PY
scan() { python3 -I -B "$tmp/scan.py" "$1"; }
hits="$(scan "$pkg/src")"
[[ -z "$hits" ]] && pass "src/ holds no fetch call, network API, Intl or number formatting, float coercion, HTML sink, eval, storage, inline style, secret-looking name, URL literal, raw colour or length, unlisted import (text scan)" || fail "src/ text scan" "$(head -c 300 <<<"$hits")"
n_src="$(find "$pkg/src" -type f | wc -l | tr -d ' ')"
[[ "$n_src" -ge 12 ]] && pass "src/ has $n_src files (the scan reads something)" || fail "src/ has only $n_src files"
scan_mutant() { # <name> <relative file> <line appended>
  rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"; printf '%s\n' "$3" >> "$tmp/src-mut/$2"
  mo=$ok
  if [[ -z "$(scan "$tmp/src-mut")" ]]; then fail "scan mutant: $1 went unnoticed"; else pass "scan mutant: $1 is caught"; fi
  if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: scan-$1"; fi
}
cp -R "$pkg/src" "$tmp/src-ctl"
[[ -z "$(scan "$tmp/src-ctl")" ]] && pass "scan control: the unmutated copy is clean" || fail "scan control: the unmutated copy was flagged"
scan_mutant "a fetch call" App.tsx "export const a = () => fetch('/x');"
scan_mutant "an Intl.NumberFormat" App.tsx "export const b = new Intl.NumberFormat('en-US');"
scan_mutant "Number(balance)" App.tsx 'export const c = (x: string) => Number(x);'
scan_mutant "toFixed" App.tsx 'export const d = (x: number) => x.toFixed(2);'
scan_mutant "dangerouslySetInnerHTML" App.tsx 'export const e = { dangerouslySetInnerHTML: 1 };'
scan_mutant "eval" App.tsx "export const f = () => eval('1');"
scan_mutant "localStorage" App.tsx "export const g = () => localStorage.getItem('a');"
scan_mutant "an inline style" App.tsx 'export const h = <p style={{ margin: 0 }} />;'
scan_mutant "an import of an unlisted package" App.tsx "import { z } from 'zod';"
scan_mutant "a secret-looking environment name" config.ts 'export const k = 1; export const API_TOKEN = 2;'
scan_mutant "a default URL" config.ts "export const u = 'https://api.example.test';"
scan_mutant "a hex colour in the stylesheet" app.css '.x { color: #ffffff; }'
scan_mutant "a 12px length in the stylesheet" app.css '.x { padding: 12px; }'
scan_mutant "a second fetch reference in wiring.ts" wiring.ts 'export const f2 = globalThis.fetch.bind(globalThis);'
printf '.x { margin: 0; border-width: 0px; }\n' >> "$tmp/src-ctl/app.css"
[[ -z "$(scan "$tmp/src-ctl")" ]] && pass "scan exemptions: a zero length is not a finding" || fail "scan exemptions: an exempt value was flagged"

# ---- every test file has a provenance header on line 1
while IFS= read -r t; do
  first="$(head -n 1 "$t")"
  [[ "$first" =~ ^//\ provenance:\ (candidate\;\ ttl:\ [0-9]{4}-[0-9]{2}-[0-9]{2}|derived\;\ clause:\ .+)\;\ subject:\  ]] && pass "${t#"$pkg"/} has a provenance header" || fail "${t#"$pkg"/} lacks a provenance header on line 1"
done < <(find "$pkg/test" -type f \( -name '*.test.ts' -o -name '*.test.tsx' \) | sort)

# ---- README: sections, numbered steps, labelled blocks, catalog block, no brand names
cat > "$tmp/readme-check.py" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
cat = open(sys.argv[2], encoding="utf-8").read()
pending = sys.argv[3].split(); pins = {"@vitejs/plugin-react": sys.argv[4], "vite": sys.argv[5]}
cm = re.search(r"^catalog:\n((?:  .*\n)+)", cat, re.M)
root_cat = {}
for l in (cm.group(1).splitlines() if cm else []):
    mm = re.fullmatch(r'  "?([^":]+)"?: (\d+\.\d+\.\d+)', l)
    if mm: root_cat[mm.group(1)] = mm.group(2)
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
m = re.search(r"<!-- catalog-block -->\n```\n([^`]*)```", text)
block = {}
for l in (m.group(1).splitlines() if m else []):
    mm = re.fullmatch(r'  "?([^":]+)"?: (\d+\.\d+\.\d+)', l)
    if mm: block[mm.group(1)] = mm.group(2)
say(block == {n: pins[n] for n in pending}, "README's catalog block is exactly the two pins this suite injects (%s)" % ", ".join("%s %s" % kv for kv in sorted(block.items())))
for n in pending:
    if n in root_cat: say(root_cat[n] == pins[n], "the workspace file's %s line equals the pin %s" % (n, pins[n]))
for phrase in ("## The layer rule: who may do what", "## The seam", "## Data loading", "Why no server-state library", "WHAT WOULD TRIGGER ONE", "## Accessibility", "## Configuration", "NO SECRET IS EVER IN THE BUNDLE", "## When the guard refuses something legitimate", "## Adding a screen", "## What a DOM emulation cannot prove", "NOT VALIDATED here: a real browser", "## Not here yet", "Twenty-seven rules", "SIX are ALLOW-LISTS", "a COPY of the api-client"):
    say(phrase in text, "README says: " + phrase)
labels = re.findall(r"<!-- (file|append): (\S+) step: (\d+) -->\n```\w*\n", text)
say(len(labels) == 6, "README labels 6 blocks for the walk-through (Source, wiring, fake; the screen; its test; the App), each with its step")
sec = re.search(r"## Adding a screen\n(.*?)\n## ", text, re.S)
steps = [int(x) for x in re.findall(r"^(\d+)\. ", sec.group(1), re.M)] if sec else []
say(steps == [1, 2, 3, 4, 5], "README has the numbered steps 1 to 5 in Adding a screen")
say(len(re.findall(r"\*Checked by:\s[^*]+\*", sec.group(1) if sec else "")) == 5, "every numbered step ends in how it is checked")
for phrase in ("A PAGED LIST IS NOT SUPPORTED", "IMPORTABLE", "HOW TO CHOOSE THE KEY", "NOT CAUGHT, review by hand", "WHAT IS GUARANTEED", "A screen that reads something new"):
    say(phrase in text, "README says: " + phrase)
nl = re.search(r"## Not here yet\n(.*?)\n## ", text, re.S)
for word in ("router", "server-state library", "lint tool", "CSS framework"):
    say(bool(nl) and word in nl.group(1), "Not here yet lists: " + word)
say(bool(nl) and not re.search(r"end-to-end|e2e|browser test(s| runner)?\b(?! tier \(next section\) is here)", nl.group(1)), "Not here yet no longer lists the browser test tier (it is a section of its own)")
bt = re.search(r"## Browser tests\n(.*?)\n## ", text, re.S)
tail = bt.group(1)[bt.group(1).rfind("Not here yet:"):] if bt and "Not here yet:" in bt.group(1) else ""
for word in ("other browser engines", "visual comparison", "adversarial data", "a first run of the declared CI job"):
    say(word in re.sub(r"\s+", " ", tail), "Browser tests lists as not here yet: " + word)
say("accessibility scan" not in re.sub(r"\s+", " ", tail), "Browser tests no longer lists as not here yet: the accessibility scan (it is a part of the tier now)")
sys.stdout.write("\n".join(out) + "\n")
PY
readme_check() { python3 -I -B "$tmp/readme-check.py" "$1" "$root_mod/pnpm-workspace.yaml" "$pending_catalog" "$pending_plugin" "$pending_vite"; } # <README.md>
py_out="$(readme_check "$pkg/README.md")" || { fail "README checker did not run"; py_out=""; }
report "$py_out"
# hermetic mutants of the README: a copy that breaks one rule must FAIL that rule's line
mkdir -p "$tmp/rm"
readme_mutant() { # <name> <old> <new> <expected FAIL substring>
  local f="$tmp/rm/$1.md" o
  if ! python3 -I -B - "$pkg/README.md" "$f" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
if sys.argv[3] not in s: sys.exit(1)
open(sys.argv[2], "w", encoding="utf-8").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  then fail "README mutant $1: the patch did not apply"; return; fi
  o="$(readme_check "$f" | grep '^FAIL ')"
  [[ "$o" == *"$4"* ]] && echo "MUTATION-RED: README-$1"
  if [[ "$o" == *"$4"* ]]; then pass "README mutant: $1 is caught"; else fail "README mutant: $1 went unnoticed" "expected a FAIL naming: $4"; fi
}
cp "$pkg/README.md" "$tmp/rm/control.md"
rc_out="$(readme_check "$tmp/rm/control.md")"
if grep -q '^FAIL ' <<<"$rc_out"; then fail "README control: a copy of the README has failing lines"; else pass "README control: an unmutated copy of the README passes every rule"; fi
readme_mutant "the end-to-end runner listed again under Not here yet" "a lint tool, visual tests," "a lint tool, an end-to-end runner and visual tests," "no longer lists the browser test tier"
readme_mutant "the browser test tier listed again under Not here yet" "a service worker. The browser test tier" "a service worker, a browser test tier. The browser test tier" "no longer lists the browser test tier"
readme_mutant "the accessibility scan listed as not here yet again" "Not here yet: other browser engines" "Not here yet: an accessibility scan, other browser engines" "no longer lists as not here yet: the accessibility scan"
readme_mutant "the first CI run dropped from the tier's own list" "and a first run of the declared CI job on the hosting platform" "and nothing else" "a first run of the declared CI job"
if [[ -f "$here/_shared/probes/brand-strings.sh" && -f "$here/_shared/brand-denylist.example.txt" ]]; then
  bs="$(bash "$here/_shared/probes/brand-strings.sh" "$pkg" --denylist "$here/_shared/brand-denylist.example.txt" 2>&1)" && pass "brand-strings.sh finds nothing in the app (example denylist; the real list is the user's)" || fail "brand-strings.sh" "$(tail -n 2 <<<"$bs" | head -c 200)"
else skip "brand-strings.sh run" "probe or example denylist not found"; fi

# ---- live: scratch workspace, install, typecheck, vitest, build, README walk-through, mutations
if [[ -z "${WEB_APP_LIVE:-}" ]]; then
  skip "live section (install, typecheck, vitest, build, README walk-through, mutations)" "WEB_APP_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
else
  ws="$tmp/ws"; mkdir -p "$ws/packages" "$ws/apps" "$tmp/pnpmhome"
  export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
  cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$ws/"
  # inject, in scratch only, the catalog lines monorepo-root does not carry yet (a line it already carries is kept as is)
  missing=""
  for n in $pending_catalog; do
    grep -qE "^  \"?${n}\"?:" "$root_mod/pnpm-workspace.yaml" && continue
    case "$n" in
      @vitejs/plugin-react) missing+="  \"@vitejs/plugin-react\": $pending_plugin"$'\n';;
      vite) missing+="  vite: $pending_vite"$'\n';;
    esac
  done
  INS="$missing" awk '{ print } /^catalog:$/ { printf "%s", ENVIRON["INS"] }' "$root_mod/pnpm-workspace.yaml" > "$ws/pnpm-workspace.yaml"
  for p in tokens theme ui; do cp -R "$ds_pkgs/$p" "$ws/packages/$p"; done
  for p in api-client format; do cp -R "$wr_pkgs/$p" "$ws/packages/$p"; done
  cp -R "$pkg" "$ws/apps/web"; pk="$ws/apps/web"
  ins="$(cd "$ws" && NODE_OPTIONS="--dns-result-order=ipv4first --no-network-family-autoselection" timeout 250 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
  if [[ ! -d "$pk/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
  else
    pass "live: pnpm install --ignore-scripts into a scratch workspace (strict catalog, minimumReleaseAge, strict peers) with the app and its four sibling packages"
    pm() { (cd "$pk" && timeout 90 pnpm exec "$@" 2>&1); }
    out="$(cd "$ws/packages/theme" && timeout 60 pnpm exec node scripts/build.ts 2>&1)" && [[ -f "$ws/packages/theme/dist/theme.css" ]] && pass "live: the theme package builds its stylesheet (the app imports it)" || fail "live: theme build" "$(head -c 200 <<<"$out")"
    out="$(pm tsc -p tsconfig.json)" && pass "live: typecheck (tsc -p tsconfig.json) is clean, including the @ts-expect-error lines that prove a missing render prop does not compile" || fail "live: typecheck" "$(head -c 300 <<<"$out")"
    out="$(pm vitest run)"; rc=$?
    summary_line="$(grep -E 'Tests +[0-9]+' <<<"$out" | head -n 1 | sed 's/^ *//')"
    [[ $rc -eq 0 ]] && pass "live: vitest run is green ($summary_line)" || fail "live: vitest run" "$(grep -E 'FAIL|Error' <<<"$out" | head -n 3 | head -c 300)"

    # the production build: output assertions. The marker lives in an environment variable WITHOUT the exposure prefix; the
    # exposed variable and the theme stylesheet must be present (so the assertions are not vacuous).
    marker="zq-marker-secret-$$-$RANDOM"
    unref="zq-marker-unreferenced-$$-$RANDOM"
    build_why=""
    build_check() { # <app dir> -> 0 when the build succeeds and every output assertion holds; build_why names the failure
      local d="$1" o found
      rm -rf "$d/dist"
      o="$(cd "$d" && env WEB_APP_MARKER_SECRET="$marker" VITE_WEB_APP_UNREFERENCED="$unref" VITE_API_BASE_URL="https://api.example.test/v1" timeout 90 pnpm run build 2>&1)" || { build_why="the build failed: $(tail -n 2 <<<"$o" | head -c 160)"; return 1; }
      [[ -n "$(find "$d/dist/assets" -name '*.js' 2>/dev/null | head -n 1)" ]] || { build_why="no JavaScript in dist/assets"; return 1; }
      found="$(grep -rlF -- "$marker" "$d/dist" 2>/dev/null | head -n 1)"
      [[ -z "$found" ]] || { build_why="the marker secret is in the bundle ($found)"; return 1; }
      found="$(grep -rlF -- "$unref" "$d/dist" 2>/dev/null | head -n 1)"
      [[ -z "$found" ]] || { build_why="an exposed-prefix variable that no code names is in the bundle ($found): the whole environment is being inlined"; return 1; }
      found="$(grep -rl 'sourceMappingURL' "$d/dist" 2>/dev/null | head -n 1)"
      [[ -z "$found" ]] || { build_why="a sourceMappingURL reference is in the output ($found)"; return 1; }
      found="$(find "$d/dist" -name '*.map' | head -n 1)"
      [[ -z "$found" ]] || { build_why="a source map file is in the output ($found)"; return 1; }
      [[ -n "$(grep -rlF -- 'api.example.test/v1' "$d/dist" 2>/dev/null | head -n 1)" ]] || { build_why="the exposed VITE_ variable is not in the bundle (the build did not read it)"; return 1; }
      [[ -n "$(grep -rlF -- '--ds-color-text-primary' "$d/dist" 2>/dev/null | head -n 1)" ]] || { build_why="the theme stylesheet is not in the output"; return 1; }
      return 0
    }
    build_check "$pk" && pass "live: production build with three planted variables: the unprefixed one is absent, the exposed one that no code names is absent, the declared one is present; no source map reference; the theme stylesheet is present" || fail "live: production build" "$build_why"
    rm -rf "$pk/dist"

    # the README walk-through: write the labelled blocks of a README into the app, then typecheck + the whole vitest run. The steps
    # the README numbers and the steps the walk performs (the blocks' `step:` labels, plus 4 for the typecheck and test run) must be
    # the same set. Restores the app.
    walk_n=0
    walk() { # <readme> -> 0 when green. The app's src/ and test/ are saved first and put back after, by moving (never removing).
      local readme="$1" w rc2
      walk_n=$((walk_n + 1))
      mkdir -p "$tmp/walk.$walk_n"; cp -R "$pk/src" "$tmp/walk.$walk_n/src"; cp -R "$pk/test" "$tmp/walk.$walk_n/test"
      python3 -I -B - "$readme" "$pk" <<'PY' || { walk_out="the README's numbered steps and the steps the walk-through performs differ, or the blocks are not 6"; walk_restore; return 3; }
import os, re, sys
text = open(sys.argv[1], encoding="utf-8").read(); root = sys.argv[2]
blocks = re.findall(r"<!-- (file|append): (\S+) step: (\d+) -->\n```\w*\n(.*?)```", text, re.S)
assert len(blocks) == 6, len(blocks)
sec = re.search(r"## Adding a screen\n(.*?)\n## ", text, re.S)
readme_steps = {int(x) for x in re.findall(r"^(\d+)\. ", sec.group(1), re.M)} if sec else set()
performed = {int(step) for _, _, step, _ in blocks} | {5}
assert readme_steps == performed, (sorted(readme_steps), sorted(performed))
# the second screen reads an endpoint the first does not: the walk must really add the list endpoint
assert any("listAccounts" in body for _, path, _, body in blocks if path == "src/wiring.ts")
for kind, path, _, body in blocks:
    target = os.path.join(root, path)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "a" if kind == "append" else "w", encoding="utf-8") as fh: fh.write(body)
PY
      w="$(pm tsc -p tsconfig.json)"; rc2=$?
      if [[ $rc2 -eq 0 ]]; then w="$(pm vitest run)"; rc2=$?; fi
      walk_restore
      walk_out="$w"
      return $rc2
    }
    walk_restore() { # put the saved src/ and test/ back (the walked copies are moved into the scratch, not removed)
      mv "$pk/src" "$tmp/walk.$walk_n/walked-src"; mv "$pk/test" "$tmp/walk.$walk_n/walked-test"
      cp -R "$tmp/walk.$walk_n/src" "$pk/src"; cp -R "$tmp/walk.$walk_n/test" "$pk/test"
    }
    if walk "$pk/README.md"; then
      pass "live: README walk-through (the five numbered steps of Adding a screen: a new Source method, its wiring and fake, then AccountList over the list endpoint, its test, mounted in App) is green: typecheck, vitest, the guard over the new screen, the page-structure tests with two screens"; walk_ok=1
    else walk_ok=0; fail "live: README walk-through" "$(grep -E 'FAIL|error|differ' <<<"${walk_out:-}" | head -n 3 | head -c 300)"; fi
    [[ ! -e "$pk/src/screens/AccountList.tsx" && ! -e "$pk/test/AccountList.test.tsx" ]] && diff -rq "$pkg/src" "$pk/src" >/dev/null 2>&1 && diff -rq "$pkg/test" "$pk/test" >/dev/null 2>&1 && pass "live: the walk-through left the app as it was" || fail "live: the walk-through left files behind"
    readme_mutant() { # <name> <sed script> : the README with one edit must make the walk RED (control above was GREEN)
      local name="$1"
      local nred0=$nred
      sed "$2" "$pk/README.md" > "$tmp/README.mut"
      if cmp -s "$pk/README.md" "$tmp/README.mut"; then fail "README mutant $name: the patch did not change the README"
      elif [[ $walk_ok -ne 1 ]]; then fail "README mutant $name: the control walk-through was not green"
      elif walk "$tmp/README.mut" >/dev/null 2>&1; then fail "README mutant $name: still GREEN (the walk-through does not bite)"
      else pass "README mutant $name: control walk-through GREEN, the mutated README is RED"; nred=$((nred + 1)); fi
      if [[ $nred -gt $nred0 ]]; then echo "MUTATION-RED: README-walk-$name"; fi
    }
    nred=0
    readme_mutant "a wrong import line in the screen block" 's#from '"'"'../DataView.tsx'"'"';#from '"'"'../DataVew.tsx'"'"';#'
    readme_mutant "the App block is no longer a block" 's#^<!-- file: src/App.tsx step: 4 -->#<!-- note: src/App.tsx -->#'
    readme_mutant "prose step 5 is no longer a numbered step" 's#^5\. Run #- Run #'
    readme_mutant "the App block lost the import of the new screen" 's#^import { AccountList } from '"'"'./screens/AccountList.tsx'"'"';$##'
    readme_mutant "the wiring block lost the mapping of the new endpoint" 's#^    listAccounts: (query, signal) => listAccounts(client, query, { signal }),$##'
    readme_mutant "the fakes block lost the fake of the new endpoint" 's#^    listAccounts: (query, signal) => new Promise.*$##'
    readme_mutant "the step that adds the endpoint is no longer a numbered step" 's#^1\. A screen that reads something new#- A screen that reads something new#'

    # patch <file> <old> <new> [<old> <new> ...]: every old must occur exactly once
    patch() {
      python3 -I -B - "$@" <<'PY'
import sys
p = sys.argv[1]; rest = sys.argv[2:]
s = open(p, encoding="utf-8").read()
for old, new in zip(rest[0::2], rest[1::2]):
    if s.count(old) != 1: sys.exit(3)
    s = s.replace(old, new)
open(p, "w", encoding="utf-8").write(s)
PY
    }
    control_ok() { # <mode>: the unmutated tree is GREEN for this mode (memoised); mode is `tsc` or a list of test files
      local key c
      key="$tmp/ctl.$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
      [[ -f "$key" ]] && return 0
      if [[ "$1" == "tsc" ]]; then c="$(pm tsc -p tsconfig.json)" || { ctl_out="$c"; return 1; }
      else
        # shellcheck disable=SC2086
        c="$(pm vitest run $1)" || { ctl_out="$c"; return 1; }
      fi
      : > "$key"
    }
    verdict() { # <name> <mrc> <output> <regex> <mode>
      local name="$1" mrc="$2" m="$3" must="$4" mode="$5"
      local nred0=$nred
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (nothing bites)"
      elif [[ "$mode" == "tsc" ]]; then
        if [[ "$m" =~ $must ]]; then pass "mutant $name: control GREEN, mutant RED in tsc ($must)"; nred=$((nred + 1))
        else fail "mutant $name: tsc RED, but not with the expected error /$must/" "$(head -c 240 <<<"$m")"; fi
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/"; nred=$((nred + 1)); fi
      if [[ $nred -gt $nred0 ]]; then echo "MUTATION-RED: $name"; fi
    }
    # mutate <name> <file under the app> <mode: tsc | test files> <failing-test regex | tsc error regex> <old> <new> [<old> <new> ...]
    mutate() {
      local name="$1" file="$pk/$2" mode="$3" must="$4" m mrc; shift 4
      cp "$file" "$tmp/orig.bak"
      control_ok "$mode" || { fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL|error' <<<"${ctl_out:-}" | head -n 2 | head -c 200)"; return; }
      if ! patch "$file" "$@"; then fail "mutant $name: the patch did not apply exactly as written"; cp "$tmp/orig.bak" "$file"; return; fi
      if cmp -s "$file" "$tmp/orig.bak"; then fail "mutant $name: the patch did not change the file"; return; fi
      if [[ "$mode" == "tsc" ]]; then m="$(pm tsc -p tsconfig.json)"; mrc=$?
      else
        # shellcheck disable=SC2086
        m="$(pm vitest run $mode)"; mrc=$?
      fi
      cp "$tmp/orig.bak" "$file"
      verdict "$name" "$mrc" "$m" "$must" "$mode"
    }
    G=test/guard.test.ts; AS=test/AccountSummary.test.tsx; AT=test/App.test.tsx; UR=test/useRemote.test.tsx; DV=test/DataView.test.tsx; CF=test/config.test.ts; BV=test/bugview.test.tsx; TH=test/useRemoteThrow.test.tsx
    S=src/screens/AccountSummary.tsx
    # ---- the data boundary and formatting
    mutate "a fetch( call in the app" src/App.tsx "$G" "src/ holds no finding" \
      "export function App(" "export const probe = () => fetch('/x');
export function App("
    mutate "an Intl.NumberFormat in the app" $S "$G" "src/ holds no finding" \
      "export function AccountSummary(" "export const nf = new Intl.NumberFormat('en-US');
export function AccountSummary("
    mutate "Number(balance) shown instead of the formatted money" $S "$G $AS" "src/ holds no finding|ready: the name" \
      "{orPlaceholder(formatMoney(account.balance.amount, account.balance.currency, { locale: LOCALE }))}" "{String(Number(account.balance.amount))}"
    mutate "toFixed on the balance" $S "$G" "src/ holds no finding" \
      "export function AccountSummary(" "export const tf = (x: number) => x.toFixed(2);
export function AccountSummary("
    mutate "the fetch reference of wiring.ts turned into a call" src/wiring.ts "$G" "src/ holds no finding" \
      "    fetch: globalThis.fetch.bind(globalThis)," "    fetch: (url, init) => globalThis.fetch(url, init),"
    mutate "an endpoint function imported outside wiring.ts" $S "$G" "src/ holds no finding" \
      "import { formatMoney, orPlaceholder } from '@ds-scope/format';" "import { formatMoney, orPlaceholder } from '@ds-scope/format';
import { listAccounts } from '@ds-scope/api-client';
export const lister = listAccounts;"
    # ---- DataView and the error texts
    mutate "a DataView use that omits the empty render prop" $S tsc "TS2741|TS2322" \
      "        empty={() => <p>There is no account to show.</p>}
" ""
    mutate "a retry is offered for every error (a schema error too)" src/DataView.tsx "$DV $AS" "a retry is offered|schema error" \
      "const retry = view.retryable" "const retry = true"
    mutate "focus is not moved to the live region on retry" src/DataView.tsx "$DV $AS" "moves focus|network failure" \
      "          region.current?.focus();
" ""
    mutate "the live region lost aria-live" src/DataView.tsx "$DV $AT" "loading renders only|structure|live region|page structure" \
      ' aria-live="polite"' ""
    mutate "the alert role removed from the error notice" src/ErrorNotice.tsx "$AT $AS" "error: the same structure|network failure|an alert exists" \
      '<div role="alert" className="web-error">' '<div className="web-error">'
    mutate "the h1 removed from the page" src/App.tsx "$AT" "loading: one main|h1" \
      "<h1>Account summary</h1>" "<p>Account summary</p>"
    # ---- the hook
    mutate "the abort removed from the hook" src/useRemote.ts "$UR" "aborts the request on unmount|aborts the previous request" \
      "      controller.abort();
" ""
    mutate "the stale-response check removed from the recording" src/useRemote.ts "$UR" "ignores a stale response" \
      "      if (current) setRecorded({ stamp, state });" "      setRecorded({ stamp, state });"
    # ---- security
    mutate "dangerouslySetInnerHTML for the display name" $S "$G $AS" "src/ holds no finding|text, never markup" \
      "<dd>{account.displayName}</dd>" "<dd dangerouslySetInnerHTML={{ __html: account.displayName }} />"
    mutate "an import of an unlisted package" src/App.tsx "$G" "src/ holds no finding" \
      "import type { Source } from './source.ts';" "import type { Source } from './source.ts';
import { z } from 'zod';
export const zed = z;"
    mutate "an inline style in the page frame" src/App.tsx "$G" "src/ holds no finding" \
      '<main className="web-app">' '<main className="web-app" style={{ padding: 0 }}>'
    mutate "the config falls back to a default URL when the variable is missing" src/config.ts "$CF $G" "problem is|src/ holds no finding" \
      "return { ok: false, problem: 'api-base-url-missing' };" "return { ok: true, value: { apiBaseUrl: 'https://api.example.test' } };"
    mutate "a secret-looking environment name read in src/" src/config.ts "$G" "src/ holds no finding" \
      "  const raw = env.VITE_API_BASE_URL;" "  const raw = env.VITE_API_BASE_URL;
  const leak = env.VITE_API_KEY;"
    # ---- blocker 1: every exposed variable ships in the bundle (the read-by-name shape)
    mutate "the whole import.meta.env object passed to readConfig (the guard)" src/main.tsx "$G" "src/ holds no finding" \
      "readConfig({ VITE_API_BASE_URL: import.meta.env.VITE_API_BASE_URL })" "readConfig(import.meta.env)"
    mutate "env.d.ts declares a variable that is not on the pinned list" src/env.d.ts "$G" "env.d.ts declares exactly" \
      "  readonly VITE_API_BASE_URL?: string | undefined;" "  readonly VITE_API_BASE_URL?: string | undefined;
  readonly VITE_OTHER?: string | undefined;"
    mutate "the pinned list of variable names grows without env.d.ts" test/support/rules.ts "$G" "env.d.ts declares exactly" \
      "export const ENV_NAMES = ['VITE_API_BASE_URL'] as const;" "export const ENV_NAMES = ['VITE_API_BASE_URL', 'VITE_OTHER'] as const;"
    # ---- blocker 2: the opaque handle
    mutate "a Remote that exposes its value again (the bypass compiles)" src/remote.ts tsc "TS2578" \
      "  readonly reload: () => void;
  readonly [SLOT]: RemoteState<T>;" "  readonly reload: () => void;
  readonly value?: T | undefined;
  readonly [SLOT]: RemoteState<T>;"
    mutate "ErrorInfo that carries the error object again" src/DataView.tsx tsc "TS2578" \
      "  readonly retry: (() => void) | undefined;" "  readonly retry: (() => void) | undefined;
  readonly error?: unknown;"
    mutate "a screen reading remote.value outside DataView" $S tsc "TS2339" \
      "      <DataView" "      <p>{remote.value}</p>
      <DataView"
    mutate "a screen importing openRemote" $S "$G" "src/ holds no finding" \
      "import { useRemote } from '../useRemote.ts';" "import { useRemote } from '../useRemote.ts';
import { openRemote } from '../openRemote.ts';
export const opener = openRemote;"
    # ---- the hook: key, sync throw, stale value for a new key, rejection
    mutate "the effect re-runs when the function identity changes (inline arrow loops)" src/useRemote.ts "$UR" "an inline arrow" \
      "  }, [stamp]);" "  }, [stamp, fetcher]);"
    mutate "a synchronous throw escapes the hook" src/useRemote.ts "$TH $BV" "THROWS synchronously|synchronous throw" \
      "    } catch {
      record({ status: 'error', error: UNEXPECTED });
    }" "    } catch (e) {
      throw e;
    }"
    mutate "the old value is shown for one render after the key changes" src/useRemote.ts "$UR" "no frame shows the old value|very next render" \
      "recorded !== null && recorded.stamp === stamp ? recorded.state : LOADING" "recorded !== null ? recorded.state : LOADING"
    mutate "a rejection no longer reaches the bug view" src/useRemote.ts "$UR $BV" "rejects into an error state|rejection reaches the bug view" \
      "        () => record({ status: 'error', error: UNEXPECTED })," "        () => undefined,"
    # ---- configuration and startup
    mutate "index.html loses its lang attribute" index.html "$G" "index.html declares the page language" \
      '<html lang="en">' '<html>'
    mutate "plain http to a public host is accepted" src/config.ts "$CF" "as insecure" \
      "if (!base.origin.startsWith('https:') && !local)" "if (false)"
    mutate "a credentialed base URL is accepted" src/config.ts "$CF" "credentials in the URL" \
      "const base = parseBase(raw);" "const base = parseBase(raw.replace(/\\/\\/[^@/]*@/, '//'));"
    mutate "a config problem echoes the refused value" src/config.ts "$CF" "never echoes" \
      "if (base === null) return { ok: false, problem: 'api-base-url-invalid' };" "if (base === null) return { ok: false, problem: 'api-base-url-invalid', value: raw };"
    mutate "StartupError echoes a value it was handed" src/StartupError.tsx "$BV" "a value passed alongside is never rendered" \
      "export function StartupError({ problem }: { readonly problem: ConfigProblem }) {" "export function StartupError({ problem, value }: { readonly problem: ConfigProblem; readonly value?: string }) {" \
      '<p role="alert">{TEXT[problem]}</p>' '<p role="alert">{TEXT[problem]}{value}</p>'
    # ---- the new guard rules, on the real src/ and on the checker itself
    mutate "a call to open() (not on the app's list of globals)" src/App.tsx "$G" "src/ holds no finding" \
      "export function App(" "export const popup = () => open('p');
export function App("
    mutate "console.log in the app" src/App.tsx "$G" "src/ holds no finding" \
      "export function App(" "export const noisy = (v: string) => console.log(v);
export function App("
    mutate "unary plus on a value" src/App.tsx "$G" "src/ holds no finding" \
      "export function App(" "export const coerce = (x: string) => +x > 0;
export function App("
    mutate "target=_blank without rel=noopener" src/App.tsx "$G" "src/ holds no finding" \
      "<h1>Account summary</h1>" '<h1>Account summary</h1><a href="#top" target="_blank">top</a>'
    mutate "an href from an expression" src/App.tsx "$G" "src/ holds no finding" \
      "<h1>Account summary</h1>" '<h1>Account summary</h1><a href={source.toString()}>x</a>'
    mutate "an iframe with srcDoc" src/App.tsx "$G" "src/ holds no finding" \
      "<h1>Account summary</h1>" '<h1>Account summary</h1><iframe title="t" srcDoc="x" />'
    mutate "the checker forgets srcDoc (camel case)" test/support/rules.ts "$G" "dangerous-html refuses in Screen.tsx: const e = <iframe srcDoc" \
      "insertAdjacentHTML srcdoc srcDoc dangerouslySetInnerHTML" "insertAdjacentHTML srcdoc dangerouslySetInnerHTML"
    ALLOW_TAIL=$'];\nexport const MIN_WHY_LENGTH'
    ALLOW_NEW=$'  { file: \'pager.ts\', rule: \'float-coercion\', text: \'export const cap = (n: number): number => Math.min(n, 100);\', why: \'a page size, never money\' },\n];\nexport const MIN_WHY_LENGTH'
    mutate "an ALLOW entry added without bumping ALLOW_COUNT (a pinned count in a second place)" test/support/rules.ts "$G" "ALLOW has exactly ALLOW_COUNT" \
      "$ALLOW_TAIL" "$ALLOW_NEW"
    mutate "the stale-entry check of applyAllow removed" test/support/rules.ts "$G" "an entry that matches nothing is STALE" \
      "stale: allow.filter((_, n) => !used.has(n))," "stale: [],"
    mutate "the reason check of applyAllow removed" test/support/rules.ts "$G" "an entry without a reason" \
      "unreasoned: allow.filter((e) => whyProblem(e.why) !== null)" "unreasoned: []"
    mutate "the three-word rule of a reason removed (arbitrary characters pass)" test/support/rules.ts "$G" "arbitrary characters" \
      "if (words.length < 3) return" "if (words.length < 0) return"
    mutate "the matching of an ALLOW entry ignores the file" test/support/rules.ts "$G" "an entry that matches nothing is STALE" \
      "e.file === f.file && e.rule === f.rule" "e.rule === f.rule"
    mutate "the lexer reads JSX text as code again" test/support/lexer.ts "$G" "the lexer tokenises JSX|reviewer's four snippets|arithmetic: .a - b. in JSX text" \
      "if (c === '<' && startsElement()) {" "if (c === '<' && startsElement() && c !== '<') {"
    # the two failures of the lexer: a type read as JSX (code hidden as text) and a file the guard cannot read (silence)
    mutate "OPPOSITE FAILURE: no JSX inside a type statement is no longer tracked (a call signature in a type is read as an element, the code after it is text)" test/support/lexer.ts "$G" "five planted violations after" \
      "if (!jsx || typeStmt !== null || !prevAllowsJsx()) return false;" "if (!jsx || !prevAllowsJsx()) return false;"
    mutate "OPPOSITE FAILURE: a generic arrow type after an opener is no longer told from an element" test/support/lexer.ts "$G" "five planted violations after" \
      "if (c === '>' && followedByArrowParams(k + 1)) return false;" "if (c === '>' && followedByArrowParams(k + 1) && c !== '>') return false;"
    mutate "FAIL CLOSED: the end of the file inside JSX emits no token (the mis-read is silent again)" test/support/lexer.ts "$G" "an unrecoverable construct|ends inside JSX" \
      "if (open !== undefined) out.push(" "if (open !== undefined && open.line < 0) out.push("
    mutate "a statement keyword in JSX text no longer closes the open elements (the rest of the file stays text)" test/support/lexer.ts "$G" "after a mis-opened element" \
      "if (STATEMENT_AT_LINE_START.test(src.slice(i, i + 120))) { statement = true; break; }" "if (STATEMENT_AT_LINE_START.test(src.slice(i, i + 120)) && i < 0) { statement = true; break; }"
    mutate "the statement patterns are reduced to bare leading keywords (ordinary prose that starts with a keyword fires again)" test/support/lexer.ts "$G" "prose on a continuation line of a multi-line <p> is clean" \
      "    ].join('|') +" "    ].slice(0, 0).concat(['(?:import|export|function|const|type|interface|class)\\\\b']).join('|') +"
    mutate "the return-type extension of the generic-arrow rule is removed (a generic arrow with a return type is read as an element)" test/support/lexer.ts "$G" "a generic arrow with a return type is read as code" \
      "    if (src[j] === ':') { // an optional return type" "    if (src[j] === ':' && j < 0) { // an optional return type"
    mutate "the mismatched-closing-tag check is removed" test/support/lexer.ts "$G" "a mismatched closing tag is a finding|a mismatch is reported" \
      "if (open.name !== top.name) out.push(" "if (open.name !== top.name && top.line < 0) out.push("
    mutate "a literal path of appPath starting with // is accepted again" test/support/rules.ts "$G" "url-expression refuses in Screen.tsx: const e = <a href=\{appPath\('//evil" \
      "&& !(body[2].raw ?? '').startsWith('//')" ""
    mutate "remote-open compares the basename again" test/support/rules.ts "$G" "remote-open refuses in screens/x/DataView.tsx" \
      "!(REMOTE_OPENERS as readonly string[]).includes(file)" "!(REMOTE_OPENERS as readonly string[]).includes(file.split('/').pop() ?? file)"
    mutate "APP_GLOBALS grows silently (a list pinned in a second place)" test/support/rules.ts "$G" "APP_GLOBALS: exactly these names" \
      "  encodeURIComponent: 'appPath.ts encodes each parameter of an in-app path'," "  encodeURIComponent: 'appPath.ts encodes each parameter of an in-app path',
  setTimeout: 'a timer for something else',"
    mutate "a URL helper call may be followed by more expression" test/support/rules.ts "$G" "url-expression refuses in Screen.tsx: const e = <a href=\{appPath" \
      "helper = close === body.length - 1;" "helper = close >= 0;"
    mutate "the finding for float-coercion no longer names the way forward" test/support/rules.ts "$G" "without an entry the line is refused" \
      "for a page size use a \`<select>\` over fixed values, or a string compared against a fixed list: no number is needed" "for a page size, think again"
    mutate "enum members are reported again" test/support/rules.ts "$G" "ambient-global accepts in Screen.tsx: export enum Color" \
      "if (depth === 1 && u.kind === 'id' && (isP(toks[j - 1], '{') || isP(toks[j - 1], ','))) d.add(u.text);" "void u;"
    mutate "appPath stops encoding a parameter" src/appPath.ts "test/appPath.test.ts" "keeps a slash inside its one segment" \
      "return encodeURIComponent(value);" "return value;"
    mutate "appPath accepts a dot segment as a value" src/appPath.ts "test/appPath.test.ts" "refuses a double dot as a parameter value" \
      "value === '' || value === '.' || value === '..'" "value === ''"
    mutate "the entry-file matcher forgets main" test/support/rules.ts "$G" "the entry-or-wiring matcher" \
      "(?:wiring|main)" "(?:wiring)"
    # ---- the README section "When the guard refuses something legitimate", PERFORMED on the live app: a refused line is a finding;
    # with the documented change (an ALLOW entry plus the bumped count, an APP_GLOBALS entry plus its pin, an origin plus its pin)
    # it is green; each half of a change alone is RED. The unmutated tree was green (control_ok), and a GREEN case shares the file
    # of its RED case, so a RED never comes from the new file alone.
    legit_n=0
    legit() { # <name> <red|green> <failing-test regex> then triples <file> <old or -> <new>: "-" creates the file with <new>
      local name="$1" want="$2" must="$3" out2 rc2 snap
      shift 3
      legit_n=$((legit_n + 1)); snap="$tmp/legit.$legit_n"; mkdir -p "$snap"
      control_ok "$G" || { fail "legit $name: control (unmutated) is not green"; return; }
      cp -R "$pk/src" "$snap/src"; cp "$pk/test/support/rules.ts" "$snap/rules.ts"; cp "$pk/test/guard.test.ts" "$snap/guard.test.ts"
      if ! python3 -I -B - "$pk" "$@" <<'PY2'
import os, sys
root = sys.argv[1]; rest = sys.argv[2:]
for f, old, new in zip(rest[0::3], rest[1::3], rest[2::3]):
    p = os.path.join(root, f)
    if old == "-":
        os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, "w", encoding="utf-8").write(new)
        continue
    t = open(p, encoding="utf-8").read()
    if t.count(old) != 1: sys.exit(3)
    open(p, "w", encoding="utf-8").write(t.replace(old, new))
PY2
      then fail "legit $name: the edit did not apply exactly as written"
      else
        out2="$(pm vitest run "$G")"; rc2=$?
        if [[ "$want" == green ]]; then
          [[ $rc2 -eq 0 ]] && pass "legit: $name is GREEN" || fail "legit $name: expected GREEN" "$(grep -E 'FAIL|×' <<<"$out2" | head -n 2 | head -c 240)"
        elif [[ $rc2 -eq 0 ]]; then fail "legit $name: expected RED, was GREEN"
        elif grep -Eq -- "(FAIL|×).*($must)" <<<"$out2"; then pass "legit: $name is RED in /$must/"
        else fail "legit $name: RED, but not in /$must/" "$(grep -E 'FAIL|×' <<<"$out2" | head -n 2 | head -c 240)"; fi
      fi
      mv "$pk/src" "$snap/after-src"; cp -R "$snap/src" "$pk/src"; cp "$snap/rules.ts" "$pk/test/support/rules.ts"; cp "$snap/guard.test.ts" "$pk/test/guard.test.ts"
    }
    PAGER='export const cap = (n: number): number => Math.min(n, 100);
'
    TIMER='export const later = (go: () => void): void => { setTimeout(go, 5); };
'
    DOCS='export const Help = () => <a href="https://docs.example.org/help" rel="noopener">help</a>;
'
    legit "Math.min on a page size (no entry)" red "src/ holds no finding" src/pager.ts - "$PAGER"
    legit "Math.min on a page size with its ALLOW entry and the bumped count" green "" src/pager.ts - "$PAGER" test/support/rules.ts "$ALLOW_TAIL" "$ALLOW_NEW" test/guard.test.ts "const ALLOW_COUNT = 1;" "const ALLOW_COUNT = 2;"
    legit "the ALLOW entry without the bump" red "ALLOW has exactly ALLOW_COUNT" src/pager.ts - "$PAGER" test/support/rules.ts "$ALLOW_TAIL" "$ALLOW_NEW"
    legit "the bump without an ALLOW entry" red "ALLOW has exactly ALLOW_COUNT" src/pager.ts - "$PAGER" test/guard.test.ts "const ALLOW_COUNT = 1;" "const ALLOW_COUNT = 2;"
    legit "an ALLOW entry for a line that is not there (stale), with the bump" red "src/ holds no finding" test/support/rules.ts "$ALLOW_TAIL" "$ALLOW_NEW" test/guard.test.ts "const ALLOW_COUNT = 1;" "const ALLOW_COUNT = 2;"
    legit "setTimeout in a file (not on APP_GLOBALS)" red "src/ holds no finding" src/timer.ts - "$TIMER"
    legit "setTimeout with its APP_GLOBALS entry and the pin" green "" src/timer.ts - "$TIMER" \
      test/support/rules.ts "  encodeURIComponent: 'appPath.ts encodes each parameter of an in-app path'," "  encodeURIComponent: 'appPath.ts encodes each parameter of an in-app path',
  setTimeout: 'a timer in a file that needs one'," \
      test/guard.test.ts "'encodeURIComponent', 'undefined']" "'encodeURIComponent', 'setTimeout', 'undefined']"
    legit "an external documentation link (origin not on URL_LITERALS)" red "src/ holds no finding" src/docsLink.tsx - "$DOCS"
    legit "an external link with its origin on URL_LITERALS and the pin" green "" src/docsLink.tsx - "$DOCS" \
      test/support/rules.ts "export const URL_LITERALS = ['http://localhost', 'http://127.0.0.1'] as const;" "export const URL_LITERALS = ['http://localhost', 'http://127.0.0.1', 'https://docs.example.org'] as const;" \
      test/guard.test.ts "expect([...URL_LITERALS]).toEqual(['http://localhost', 'http://127.0.0.1']);" "expect([...URL_LITERALS]).toEqual(['http://localhost', 'http://127.0.0.1', 'https://docs.example.org']);"
    # ---- the production build: each mutated build config must make the output assertions RED (the unmutated build above was GREEN)
    build_mutant() { # <name> then one or more <file under the app> <old> <new> triples: the build assertions must go RED (the unmutated build was GREEN)
      local name="$1" n=0 f; shift
      local nred0=$nred
      local -a files=()
      while [[ $# -ge 3 ]]; do
        f="$pk/$1"; n=$((n + 1)); cp "$f" "$tmp/build.bak.$n"; files+=("$f")
        if ! patch "$f" "$2" "$3" || cmp -s "$f" "$tmp/build.bak.$n"; then fail "build mutant $name: the patch did not apply"; for ((n = 1; n <= ${#files[@]}; n++)); do cp "$tmp/build.bak.$n" "${files[n-1]}"; done; return; fi
        shift 3
      done
      if build_check "$pk"; then fail "build mutant $name: the build assertions stayed GREEN"
      else pass "build mutant $name: control build GREEN, the mutated build is RED ($(head -c 90 <<<"$build_why"))"; nred=$((nred + 1)); fi
      if [[ $nred -gt $nred0 ]]; then echo "MUTATION-RED: build-$name"; fi
      for ((n = 1; n <= ${#files[@]}; n++)); do cp "$tmp/build.bak.$n" "${files[n-1]}"; done
      rm -rf "$pk/dist"
    }
    build_mutant "source maps switched on" vite.config.ts "build: { sourcemap: false }," "build: { sourcemap: true },"
    build_mutant "a second envPrefix AND the whole environment read: the unprefixed marker secret is inlined" vite.config.ts "plugins: [react()]," "plugins: [react()],
  envPrefix: ['VITE_', 'WEB_APP_']," src/main.tsx "readConfig({ VITE_API_BASE_URL: import.meta.env.VITE_API_BASE_URL })" "readConfig(import.meta.env)"
    build_mutant "the whole import.meta.env object passed to readConfig: every exposed variable is inlined" src/main.tsx "readConfig({ VITE_API_BASE_URL: import.meta.env.VITE_API_BASE_URL })" "readConfig(import.meta.env)"
    mutate "vite.config.ts with an extra envPrefix (the guard test config check)" vite.config.ts "$G" "vite.config.ts exposes no extra prefix" \
      "plugins: [react()]," "plugins: [react()],
  envPrefix: ['VITE_', 'WEB_APP_'],"
    # a type error is RED for the typechecker, and the clean tree was GREEN above
    printf "export const bad: number = 'a';\n" > "$pk/src/zz-type-error.ts"
    nred0=$nred
    out="$(pm tsc -p tsconfig.json)" && fail "mutant type error: typecheck stayed GREEN" || { pass "mutant type error in src: typecheck control GREEN, mutant RED"; nred=$((nred + 1)); }
    if [[ $nred -gt $nred0 ]]; then echo "MUTATION-RED: type-error-in-src"; fi
    mv -f "$pk/src/zz-type-error.ts" "$tmp/gone.zz-type-error.ts"
    # the final tree is the control tree: everything is green again, and the app files equal the originals
    out="$(pm vitest run)" && pass "live: after every mutant was reverted, the whole vitest run is green again" || fail "live: the tree is not clean after the mutants" "$(grep -E 'FAIL' <<<"$out" | head -n 2 | head -c 200)"
    diffs="$(diff -rq "$pkg/src" "$pk/src" 2>&1 | head -n 2)"
    [[ -z "$diffs" ]] && pass "live: src/ in the scratch workspace equals the app's src/ after the mutants" || fail "live: src/ differs after the mutants" "$diffs"
    echo "mutants: $nred RED with green controls"
  fi
fi

summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"; echo "$summary"
[[ $((ok + bad)) -gt 0 ]] || exit 2
[[ $bad -eq 0 ]]
