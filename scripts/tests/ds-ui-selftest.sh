#!/usr/bin/env bash
# ds-ui-selftest.sh -- the design-system `ui` package (prod-new/modules/design-system/packages/ui).
# The default run is hermetic: static checks only, no network, no install, no node. It proves the manifest stays inside
# the workspace rules (React is a peer, every version is `catalog:`), the tsconfig inherits the strict base and turns on only
# the JSX and DOM settings, the sources hold no raw colour / length / duration, no server-component directive, no default
# export, every component directory is complete, every test file has a provenance header, the README states what the
# package can and cannot prove, and the catalog lines the README asks for are the lines this suite injects.
# DS_UI_LIVE=1 (a human, or the opt-in container job that has node >=24, pnpm 10.34.3 and the registry) adds the live
# section: copy the package and its theme/tokens siblings to a scratch workspace with the pending catalog lines added in
# the SCRATCH copy only, `pnpm install --ignore-scripts`, typecheck + vitest, the README walk-through (the "Adding a
# component" steps followed literally with the README's own Divider), then MUTATIONS of the package, each proven RED
# after its unmutated control ran GREEN the same way.
# PKG_SRC=<dir> tests another copy of the package (mutation proofs of this script). Final line:
# `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
ds_pkgs="$here/prod-new/modules/design-system/packages"
pkg="${PKG_SRC:-$ds_pkgs/ui}"
# The catalog lines this package needs and monorepo-root does not carry yet. A later task adds them to
# monorepo-root/pnpm-workspace.yaml; until then they are injected into the SCRATCH workspace only. One `name version` per line.
pending_lines='@testing-library/dom 10.4.2
@testing-library/react 16.3.3
@testing-library/user-event 14.6.13
@types/react 19.3.0
@types/react-dom 19.3.0
jsdom 31.0.1
react 19.3.1
react-dom 19.3.1'

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$pkg/package.json" ]] || { echo "FAIL: no package at $pkg" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ds-ui.XXXXXX")" || exit 2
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
py_out="$(python3 -I -B - "$pkg/package.json" "$root_mod" "$pending_lines" <<'PY'
import ast, json, re, sys
pj, root, pending_text = sys.argv[1:4]
pending = dict(l.split(" ") for l in pending_text.splitlines())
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
say(d.get("name") == "@ds-scope/ui", "package name is @ds-scope/ui (the scope slot literal)")
say(d.get("private") is True and d.get("type") == "module", "private, ESM")
rootpkg = json.load(open(root + "/package.json"))
say(d.get("engines") == {"node": rootpkg["engines"]["node"]}, "engines match the root's node range")
life = {"preinstall", "install", "postinstall", "prepare", "prepublish", "prepublishOnly", "preprepare", "postprepare"}
say(not (set(d.get("scripts", {})) & life), "no lifecycle script")
say(d.get("scripts") == {"test": "vitest run", "typecheck": "tsc -p tsconfig.json"}, "scripts equal the sibling packages' texts exactly (test: vitest run, typecheck: tsc -p tsconfig.json)")
say(d.get("exports") == {".": "./src/index.ts"}, "exports is exactly the one entry ./src/index.ts")
say(d.get("sideEffects") == ["**/*.css"], "sideEffects names the stylesheets only (**/*.css), so a bundler keeps the CSS imports and may drop the rest")
say("dependencies" not in d and "optionalDependencies" not in d, "no runtime dependencies: only peers and dev dependencies")
say(d.get("peerDependencies") == {"react": "catalog:", "react-dom": "catalog:"}, "react and react-dom are the peer dependencies, from the catalog (nothing else is a peer)")
dev = d.get("devDependencies", {})
say(len(dev) > 0 and all(v in ("catalog:", "workspace:*") for v in dev.values()), "every devDependency is `catalog:` or `workspace:*` (no exact or range version in the manifest)")
say(dev.get("react") == "catalog:" and dev.get("react-dom") == "catalog:", "react and react-dom are also dev dependencies (the tests render them)")
say(dev.get("@ds-scope/theme") == "workspace:*", "the theme contract is a workspace dev dependency")
say(not any(k in dev for k in ("@vitejs/plugin-react", "happy-dom", "playwright", "@vitest/browser", "@vitest/browser-playwright", "react-aria", "react-aria-components", "styled-components", "@emotion/react", "tailwindcss")), "no browser binary tool, CSS-in-JS runtime, utility framework or second DOM environment is installed")
cat = open(root + "/pnpm-workspace.yaml").read()
m = re.search(r"^catalog:\n((?:  .*\n)+)", cat, re.M)
names = {re.sub(r"[\"']", "", l.split(":")[0].strip()) for l in m.group(1).splitlines()} if m else set()
needed = set(dev) | set(d.get("peerDependencies", {}))
for n in sorted(needed):
    if dev.get(n) == "workspace:*" or d.get("peerDependencies", {}).get(n) == "workspace:*": continue
    if n in names: say(True, "catalog entry exists for " + n)
    elif n in pending: out.append("SKIP catalog entry for %s -- monorepo-root's pnpm-workspace.yaml has no `%s` line yet (a follow-up edit owned by that module; injected into the scratch workspace only)" % (n, n))
    else: say(False, "no catalog entry for " + n + ", and it is not in this suite's pending list")
say(all(re.fullmatch(r"\d+\.\d+\.\d+", v) for v in pending.values()), "every pending catalog version is an exact x.y.z")
say(set(pending) <= needed, "every pending catalog name is a dependency of the package (no stray line)")
sys.stdout.write("\n".join(out) + "\n")
PY
)" || { fail "manifest checker did not run" "$py_out"; py_out=""; }
report "$py_out"
[[ -n "$py_out" ]] || fail "manifest checker produced no output"

# ---- tsconfig: inherits the strict base; the package turns on JSX and the DOM lib and nothing else
python3 -I -B - "$pkg/tsconfig.json" "$root_mod/tsconfig.base.json" <<'PY' && pass "tsconfig extends the base, sets only jsx=react-jsx and the DOM lib, and the base is strict (strict, noUncheckedIndexedAccess, exactOptionalPropertyTypes, verbatimModuleSyntax, ...)" || fail "tsconfig strictness"
import json, sys
t = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))["compilerOptions"]
assert t.get("extends") == "../../tsconfig.base.json", t.get("extends")
assert t.get("compilerOptions") == {"jsx": "react-jsx", "lib": ["es2023", "dom", "dom.iterable"]}, t.get("compilerOptions")
assert set(t.get("include", [])) == {"src", "test", "vitest.config.ts"}, t.get("include")
assert not b.get("allowJs") and not b.get("checkJs"), "the base must not build JavaScript sources"
for k in ("strict", "noUncheckedIndexedAccess", "exactOptionalPropertyTypes", "noImplicitOverride", "noFallthroughCasesInSwitch", "verbatimModuleSyntax", "isolatedModules", "noImplicitReturns", "erasableSyntaxOnly", "noUncheckedSideEffectImports"):
    assert b.get(k) is True, k
PY
extra_cfg="$(find "$pkg" -maxdepth 1 -iname 'tsconfig*.json' ! -name tsconfig.json -print | head -n 1)"
[[ -z "$extra_cfg" ]] && pass "no tsconfig*.json besides tsconfig.json in the package" || fail "an extra tsconfig file in the package" "$extra_cfg"
grep -q "environment: 'jsdom'" "$pkg/vitest.config.ts" && grep -q "setupFiles" "$pkg/vitest.config.ts" && pass "vitest.config.ts selects the jsdom environment and a setup file" || fail "vitest.config.ts: jsdom environment or setupFiles not found"
for f in package.json tsconfig.json vitest.config.ts README.md src/index.ts src/css.d.ts src/internal/cx.ts src/components/Button/Button.tsx src/components/Button/Button.css src/components/Button/Button.test.tsx test/rules.ts test/guard.test.ts test/css-contract.test.ts test/readme.test.ts test/setup.ts test/support/a11y.ts test/support/a11y.test.tsx; do
  [[ -f "$pkg/$f" ]] && pass "required file $f exists" || fail "required file $f is missing"
done

# ---- nothing generated is shipped or tracked
junk="$(find "$pkg" \( -name node_modules -o -name dist -o -name coverage -o -name 'pnpm-lock.yaml' -o -name 'package-lock.json' -o -name 'yarn.lock' -o -name '*.tsbuildinfo' \) -print 2>/dev/null | head -n 3)"
[[ -z "$junk" ]] && pass "no node_modules / dist / coverage / lockfile / tsbuildinfo in the package" || fail "generated files in the package" "$junk"
if git -C "$here" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git -C "$here" ls-files -- "$pkg" 2>/dev/null | grep -E '(^|/)(node_modules|dist|coverage)/|pnpm-lock\.yaml|package-lock\.json|yarn\.lock' | head -n 3)"
  [[ -z "$tracked" ]] && pass "git tracks no generated file or lockfile under the package" || fail "tracked generated files" "$tracked"
else skip "git tracked-file check" "not a git work tree"; fi

# ---- source text checks (a COARSE first line: the real guards are test/guard.test.ts and test/css-contract.test.ts,
# which run in the live section and in `pnpm test`). One python process per directory, never one per line.
cat > "$tmp/scan.py" <<'PY'
import os, re, sys
src = sys.argv[1]
hits = []
HEX = re.compile(r"#[0-9a-fA-F]{3,8}\b")
FN = re.compile(r"\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color-mix)\(")
LEN = re.compile(r"(?<![\w.#])(?<!\w-)(\d*\.?\d+)(px|rem|em|ex|ch|vh|vw|vmin|vmax|pt|pc|cm|mm|in)\b")
DUR = re.compile(r"(?<![\w.#])(?<!\w-)(\d*\.?\d+)(ms|s)\b")
for dp, _, files in os.walk(src):
    for f in sorted(files):
        p = os.path.join(dp, f)
        text = open(p, encoding="utf-8").read()
        if f.endswith(".css"):
            body = re.sub(r"/\*.*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
            body = re.sub(r"--[\w-]+", "", body)
            body = re.sub(r"\.[A-Za-z_-][\w-]*", "", body)
            for rx, what in ((HEX, "colour"), (FN, "colour function")):
                for m in rx.finditer(body): hits.append("%s: raw %s %s" % (f, what, m.group(0)))
            for m in LEN.finditer(body):
                if float(m.group(1)) != 0 and m.group(0) != "1px": hits.append("%s: raw length %s" % (f, m.group(0)))
            for m in DUR.finditer(body):
                if float(m.group(1)) != 0: hits.append("%s: raw duration %s" % (f, m.group(0)))
        elif re.search(r"\.tsx?$", f):
            for rx, what in ((r"dangerouslySetInnerHTML", "dangerouslySetInnerHTML"), (r"['\"]use (?:client|server)['\"]", "a server-component directive"), (r"export\s+default\b", "a default export"), (r"\bReact\.FC\b|\bFunctionComponent\b", "React.FC"), (r":\s*any\b|<any>|\bas\s+any\b", "any"), (r"react-server-dom", "react-server-dom"), (r"\bstyle=\{", "an inline style")):
                if re.search(rx, text): hits.append("%s: %s" % (f, what))
sys.stdout.write("\n".join(sorted(hits)) + ("\n" if hits else ""))
PY
scan() { python3 -I -B "$tmp/scan.py" "$1"; }
hits="$(scan "$pkg/src")"
[[ -z "$hits" ]] && pass "src/ holds no raw colour, length or duration, no server-component directive, default export, React.FC, any, inline style or dangerouslySetInnerHTML (text scan)" || fail "src/ text scan" "$(head -c 300 <<<"$hits")"
n_src="$(find "$pkg/src" -type f | wc -l | tr -d ' ')"
[[ "$n_src" -ge 6 ]] && pass "src/ has $n_src files (the scan reads something)" || fail "src/ has only $n_src files"
# the scan bites: each copy with one forbidden line is caught, the clean copy is not
scan_mutant() { # <name> <relative file> <line appended>
  rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"; printf '%s\n' "$3" >> "$tmp/src-mut/$2"
  if [[ -z "$(scan "$tmp/src-mut")" ]]; then fail "scan mutant: $1 went unnoticed"; else pass "scan mutant: $1 is caught"; fi
}
cp -R "$pkg/src" "$tmp/src-ctl"
[[ -z "$(scan "$tmp/src-ctl")" ]] && pass "scan control: the unmutated copy is clean" || fail "scan control: the unmutated copy was flagged"
scan_mutant "a hex colour in the stylesheet" components/Button/Button.css '.x { color: #ffffff; }'
scan_mutant "a 12px length in the stylesheet" components/Button/Button.css '.x { padding: 12px; }'
scan_mutant "a 200ms duration in the stylesheet" components/Button/Button.css '.x { transition: opacity 200ms; }'
scan_mutant "an rgb() colour in the stylesheet" components/Button/Button.css '.x { color: rgb(0 0 0); }'
scan_mutant "a default export" components/Button/Button.tsx 'export default Button;'
scan_mutant "dangerouslySetInnerHTML" components/Button/Button.tsx 'export const x = { dangerouslySetInnerHTML: 1 };'
scan_mutant "a use client directive" components/Button/Button.tsx "'use client';"
scan_mutant "an any annotation" components/Button/Button.tsx 'export const y = (z: any) => z;'
printf '.x { border: 1px solid transparent; margin: 0px; width: 50%%; flex: 1; transform: rotate(360deg); animation-delay: 0s; }\n' >> "$tmp/src-ctl/components/Button/Button.css"
[[ -z "$(scan "$tmp/src-ctl")" ]] && pass "scan exemptions: 0, 0px, 1px, a percentage, a unitless number, an angle and 0s are not findings" || fail "scan exemptions: an exempt value was flagged"

# ---- every test file has a provenance header on line 1
while IFS= read -r t; do
  first="$(head -n 1 "$t")"
  grep -qE '^// provenance: (candidate; ttl: [0-9]{4}-[0-9]{2}-[0-9]{2}|derived; clause: .+); subject: ' <<<"$first" && pass "${t#"$pkg"/} has a provenance header" || fail "${t#"$pkg"/} lacks a provenance header on line 1"
done < <(find "$pkg/src" "$pkg/test" -type f \( -name '*.test.ts' -o -name '*.test.tsx' \) | sort)

# ---- component directories: three files each, an export each, an accessible-name call in every test of an interactive one
cat > "$tmp/struct.py" <<'PY'
import os, re, sys
src = sys.argv[1]
root = os.path.join(src, "components")
index = open(os.path.join(src, "index.ts"), encoding="utf-8").read()
out = []
dirs = sorted(d for d in os.listdir(root) if os.path.isdir(os.path.join(root, d)))
if not dirs: out.append("no component directory")
for n in dirs:
    d = os.path.join(root, n)
    for f in (n + ".tsx", n + ".test.tsx"):
        if not os.path.isfile(os.path.join(d, f)): out.append("%s/%s is missing" % (n, f))
    if not (os.path.isfile(os.path.join(d, n + ".css")) or os.path.isfile(os.path.join(d, n + ".module.css"))): out.append("%s has no stylesheet" % n)
    if not re.search(r"export\s*\{[^}]*\b%s\b[^}]*\}\s*from\s*'\./components/%s/%s\.tsx'" % (n, n, n), index): out.append("%s is not exported from src/index.ts" % n)
    tsx = os.path.join(d, n + ".tsx")
    if os.path.isfile(tsx) and os.path.isfile(os.path.join(d, n + ".test.tsx")):
        s = open(tsx, encoding="utf-8").read()
        if re.search(r"<(button|a|input|select|textarea|summary|details|dialog)\b|\bon(Click|Change|Input|KeyDown)\b|\brole=", s):
            if "expectAccessibleName(" not in open(os.path.join(d, n + ".test.tsx"), encoding="utf-8").read(): out.append("%s is interactive and its test never calls expectAccessibleName(" % n)
for m in re.finditer(r"from\s*'\./components/(\w+)/\1\.tsx'", index):
    if not os.path.isfile(os.path.join(root, m.group(1), m.group(1) + ".test.tsx")): out.append("%s is exported without a test file" % m.group(1))
sys.stdout.write("\n".join(sorted(set(out))) + ("\n" if out else ""))
PY
struct() { python3 -I -B "$tmp/struct.py" "$1"; }
hits="$(struct "$pkg/src")"
[[ -z "$hits" ]] && pass "every component directory has Component.tsx, a stylesheet and Component.test.tsx, an export, and an expectAccessibleName( call when interactive (text scan)" || fail "component directories" "$(head -c 300 <<<"$hits")"
rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"
mkdir -p "$tmp/src-mut/components/Ghost"; printf "import './Ghost.css';\nexport function Ghost() { return null; }\n" > "$tmp/src-mut/components/Ghost/Ghost.tsx"; : > "$tmp/src-mut/components/Ghost/Ghost.css"
printf "export { Ghost } from './components/Ghost/Ghost.tsx';\n" >> "$tmp/src-mut/index.ts"
[[ -n "$(struct "$tmp/src-mut")" ]] && pass "structure mutant: a component exported without a test file is caught (text scan)" || fail "structure mutant: a component without a test went unnoticed"
rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"
python3 -I -B -c 'import sys; p=sys.argv[1]; s=open(p).read(); open(p,"w").write(s.replace("expectAccessibleName(","expectAccessibleNom("))' "$tmp/src-mut/components/Button/Button.test.tsx"
[[ -n "$(struct "$tmp/src-mut")" ]] && pass "structure mutant: an interactive component whose test never calls expectAccessibleName( is caught (text scan)" || fail "structure mutant: a missing accessible-name call went unnoticed"

# ---- README claims that can be checked by text; the README's catalog block is the list this suite injects
py_out="$(python3 -I -B - "$pkg/README.md" "$pending_lines" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
pending = [tuple(l.split(" ")) for l in sys.argv[2].splitlines()]
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
m = re.search(r"ADD to `monorepo-root/pnpm-workspace.yaml`[^`]*\n\n```\n([^`]*)```", text)
block = []
for l in (m.group(1).splitlines() if m else []):
    mm = re.fullmatch(r'  "?([^":]+)"?: (\d+\.\d+\.\d+)', l)
    if mm: block.append((mm.group(1), mm.group(2)))
say(sorted(block) == sorted(pending), "README's catalog block equals the lines this suite injects (%d lines)" % len(pending))
for name, ver in pending:
    say(ver in text and name.split("/")[-1] in text, "README states %s %s" % (name, ver))
for phrase in ("layout and overflow", "real focus ring", "`:focus-visible` heuristics", "pointer versus keyboard modality", "no React Server Components", "PEER dependencies", "`0` with any unit", "`1px` hairline", "Adding a component", "What is tested here, and what is not", "aria-busy", "aria-disabled"):
    say(phrase in text, "README says: " + phrase)
labels = re.findall(r"<!-- (file|append): (\S+) -->\n```\w*\n", text)
say(len(labels) == 4, "README labels 4 blocks for the walk-through (3 files and the index line)")
say(re.search(r"^1\. Create .*\n(?:.*\n)*?6\. Run ", text, re.M) is not None, "README has the numbered steps 1 to 6")
sys.stdout.write("\n".join(out) + "\n")
PY
)" || { fail "README checker did not run"; py_out=""; }
report "$py_out"

# ---- the repo's own brand gate, with the neutral example list (the user's real list is not in this repo): it must run and find nothing
if [[ -x "$here/_shared/probes/brand-strings.sh" || -f "$here/_shared/probes/brand-strings.sh" ]] && [[ -f "$here/_shared/brand-denylist.example.txt" ]]; then
  bs="$(bash "$here/_shared/probes/brand-strings.sh" "$pkg" --denylist "$here/_shared/brand-denylist.example.txt" 2>&1)" && pass "brand-strings.sh finds nothing in the package (example denylist; the real list is the user's)" || fail "brand-strings.sh" "$(tail -n 2 <<<"$bs" | head -c 200)"
else skip "brand-strings.sh run" "probe or example denylist not found"; fi

# ---- live: scratch workspace, install, typecheck, vitest, README walk-through, mutations
if [[ -z "${DS_UI_LIVE:-}" ]]; then
  skip "live section (install, typecheck, vitest, README walk-through, mutations)" "DS_UI_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
else
  ws="$tmp/ws"; mkdir -p "$ws/packages" "$tmp/pnpmhome"
  export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
  cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$ws/"
  # inject the pending catalog lines in the scratch copy only (a line the root already carries is left alone)
  python3 -I -B - "$root_mod/pnpm-workspace.yaml" "$ws/pnpm-workspace.yaml" "$pending_lines" <<'PY' || { echo "FAIL: cannot write the scratch workspace file" >&2; exit 2; }
import re, sys
src, dst, pending = sys.argv[1:4]
s = open(src).read()
have = {re.sub(r"[\"']", "", l.split(":")[0].strip()) for l in re.search(r"^catalog:\n((?:  .*\n)+)", s, re.M).group(1).splitlines()}
add = "".join('  "%s": %s\n' % tuple(l.split(" ")) for l in pending.splitlines() if l.split(" ")[0] not in have)
assert s.count("catalog:\n") == 1
open(dst, "w").write(s.replace("catalog:\n", "catalog:\n" + add))
PY
  cp -R "$ds_pkgs/tokens" "$ws/packages/tokens"; cp -R "$ds_pkgs/theme" "$ws/packages/theme"; cp -R "$pkg" "$ws/packages/ui"; pk="$ws/packages/ui"
  ins="$(cd "$ws" && timeout 200 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
  if [[ ! -d "$pk/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
  else
    pass "live: pnpm install --ignore-scripts into a scratch workspace (strict catalog, minimumReleaseAge, strict peers)"
    pm() { (cd "$pk" && timeout 90 pnpm exec "$@" 2>&1); }
    out="$(pm tsc -p tsconfig.json)" && pass "live: typecheck (tsc -p tsconfig.json) is clean" || fail "live: typecheck" "$(head -c 300 <<<"$out")"
    out="$(pm vitest run)"; rc=$?
    summary_line="$(grep -E 'Tests +[0-9]+' <<<"$out" | head -n 1 | sed 's/^ *//')"
    [[ $rc -eq 0 ]] && pass "live: vitest run is green ($summary_line)" || fail "live: vitest run" "$(grep -E 'FAIL|Error' <<<"$out" | head -n 3 | head -c 300)"

    # the README walk-through: write the labelled blocks of a README into the package, then typecheck + the whole vitest run
    # (which runs the guards over the new component). Restores the package afterwards.
    walk() { # <readme> -> 0 when green
      local readme="$1" w rc2
      cp "$pk/src/index.ts" "$tmp/index.bak"
      python3 -I -B - "$readme" "$pk" <<'PY' || return 3
import os, re, sys
text = open(sys.argv[1], encoding="utf-8").read(); root = sys.argv[2]
blocks = re.findall(r"<!-- (file|append): (\S+) -->\n```\w*\n(.*?)```", text, re.S)
assert len(blocks) == 4, len(blocks)
for kind, path, body in blocks:
    target = os.path.join(root, path)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "a" if kind == "append" else "w", encoding="utf-8") as fh: fh.write(body)
PY
      w="$(pm tsc -p tsconfig.json)"; rc2=$?
      if [[ $rc2 -eq 0 ]]; then w="$(pm vitest run)"; rc2=$?; fi
      rm -rf "$pk/src/components/Divider"; cp "$tmp/index.bak" "$pk/src/index.ts"
      walk_out="$w"
      return $rc2
    }
    walk "$pk/README.md" && pass "live: README walk-through (the Adding-a-component steps, literally, with Divider) is green: typecheck, vitest and the guards" || fail "live: README walk-through" "$(grep -E 'FAIL|error' <<<"${walk_out:-}" | head -n 3 | head -c 300)"
    [[ ! -e "$pk/src/components/Divider" ]] && cmp -s "$tmp/index.bak" "$pk/src/index.ts" && pass "live: the walk-through left the package as it was" || fail "live: the walk-through left files behind"
    sed 's#from '"'"'./components/Divider/Divider.tsx'"'"';#from '"'"'./components/Divider/Divid.tsx'"'"';#' "$pk/README.md" > "$tmp/README.bad"
    cmp -s "$pk/README.md" "$tmp/README.bad" && fail "README mutant: the patch did not change the README" || {
      walk "$tmp/README.bad" && fail "README mutant: a wrong index line in the README is still GREEN (the walk-through does not bite)" || pass "README mutant: control walk-through GREEN, a README whose index line is wrong is RED"; }
    sed 's#^<!-- file: src/components/Divider/Divider.test.tsx -->#<!-- note: src/components/Divider/Divider.test.tsx -->#' "$pk/README.md" > "$tmp/README.bad2"
    walk "$tmp/README.bad2" >/dev/null 2>&1 && fail "README mutant: a README without the test file block is still GREEN" || pass "README mutant: a README that no longer yields the test file is RED (walk-through stops)"

    # patch <file> <old> <new> [<old> <new> ...]: every old must occur exactly once (or `@all:` for every occurrence)
    patch() {
      python3 -I -B - "$@" <<'PY'
import sys
p = sys.argv[1]; rest = sys.argv[2:]
s = open(p, encoding="utf-8").read()
for old, new in zip(rest[0::2], rest[1::2]):
    if old.startswith("@all:"):
        old = old[5:]
        if s.count(old) < 1: sys.exit(3)
    elif s.count(old) != 1: sys.exit(3)
    s = s.replace(old, new)
open(p, "w", encoding="utf-8").write(s)
PY
    }
    control_ok() { # <test files>: the unmutated tree is GREEN for them (memoised per test set)
      local key c
      key="$tmp/ctl.$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
      [[ -f "$key" ]] && return 0
      # shellcheck disable=SC2086
      c="$(pm vitest run $1)" || { ctl_out="$c"; return 1; }
      : > "$key"
    }
    verdict() { # <name> <mrc> <output> <regex> <control-tests>
      local name="$1" mrc="$2" m="$3" must="$4"
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/"; nred=$((nred + 1)); fi
    }
    nred=0
    # mutate <name> <file under the package> <test files> <failing-test regex> <old> <new> [<old> <new> ...]
    mutate() {
      local name="$1" file="$pk/$2" tests="$3" must="$4" m mrc; shift 4
      cp "$file" "$tmp/orig.bak"
      control_ok "$tests" || { fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"${ctl_out:-}" | head -n 2 | head -c 200)"; return; }
      if ! patch "$file" "$@"; then fail "mutant $name: the patch did not apply exactly as written"; cp "$tmp/orig.bak" "$file"; return; fi
      if cmp -s "$file" "$tmp/orig.bak"; then fail "mutant $name: the patch did not change the file"; return; fi
      # shellcheck disable=SC2086
      m="$(pm vitest run $tests)"; mrc=$?
      cp "$tmp/orig.bak" "$file"
      verdict "$name" "$mrc" "$m" "$must"
    }
    B=src/components/Button/Button.tsx; BC=src/components/Button/Button.css; BT=src/components/Button/Button.test.tsx
    G=test/guard.test.ts; CC=test/css-contract.test.ts
    # ---- behaviour of Button
    mutate "<button> replaced by <div role=button>" $B "$BT" "renders a real" "    <button
      {...rest}" "    <div
      role=\"button\"
      {...rest}" "    </button>" "    </div>"
    mutate "default type removed" $B "$BT" "renders a real" "  type = 'button'," "  type,"
    mutate "type hard-coded to button (submit does not pass through)" $B "$BT" "passes type" "      type={type}" "      type=\"button\""
    mutate "onClick called twice per activation" $B "$BT" "fire onClick exactly once" "    onClick?.(event);" "    onClick?.(event);
    onClick?.(event);"
    mutate "disabled forced off" $B "$BT" "disabled button fires nothing" "      ref={ref}
      type={type}" "      ref={ref}
      disabled={false}
      type={type}"
    mutate "loading no longer blocks onClick" $B "$BT" "stays focusable|does not submit" "    if (loading) {" "    if (loading && false) {"
    mutate "loading no longer prevents the form submit" $B "$BT" "does not submit its form" "      event.preventDefault();
" ""
    mutate "aria-busy removed" $B "$BT" "announces aria-busy" "      aria-busy={loading ? true : rest['aria-busy']}
" ""
    mutate "loading uses native disabled instead of aria-disabled" $B "$BT" "announces aria-busy|stays focusable" "      aria-disabled={loading ? true : rest['aria-disabled']}" "      disabled={loading}"
    mutate "label hidden from assistive technology (no accessible name)" $B "$BT" "renders a real|takes the name" "<span className=\"ds-button__label\">" "<span className=\"ds-button__label\" aria-hidden=\"true\">"
    mutate "unknown props no longer reach the element" $B "$BT" "unknown and native|icon-only" "    <button
      {...rest}
" "    <button
"
    mutate "ref not forwarded" $B "$BT" "forwards ref" "      ref={ref}
" ""
    mutate "inline style written (test and guard)" $B "$BT $G" "writes no inline style|every finding in src" "      ref={ref}
" "      ref={ref}
      style={{ padding: '12px' }}
"
    mutate "class names renamed (class contract)" $B "$BT" "class contract" "\`ds-button--\${variant}\`" "\`ds-btn--\${variant}\`"
    mutate "a variant the tokens cannot express (ghost)" $B "$BT" "one variant per color.action" "['primary', 'secondary', 'destructive']" "['primary', 'secondary', 'destructive', 'ghost']"
    mutate "icons exposed to assistive technology" $B "$BT" "icons are decorative" "<span className=\"ds-button__icon\" aria-hidden=\"true\">
          {leadingIcon}" "<span className=\"ds-button__icon\">
          {leadingIcon}"
    # ---- the shared test helper bites
    mutate "expectAccessibleName no longer checks anything" test/support/a11y.ts "test/support/a11y.test.tsx" "fails an icon-only|fails an empty" ".toContain(element)" ".toBeDefined()"
    # ---- guards: values and constructs
    mutate "guard: a raw hex colour in the stylesheet" $BC "$G" "no stylesheet has a finding" "  background-color: var(--ds-color-action-primary-default);
  color: var(--ds-color-text-on-action);" "  background-color: var(--ds-color-action-primary-default);
  color: #ffffff;"
    mutate "guard: a raw 12px in the stylesheet" $BC "$G" "no stylesheet has a finding" "  padding-block: var(--ds-space-inset-xs);" "  padding-block: 12px;"
    mutate "guard: a raw 200ms in the stylesheet" $BC "$G" "no stylesheet has a finding" "transition: background-color var(--ds-motion-duration-fast)" "transition: background-color 200ms"
    mutate "guard: a variable the contract does not offer" $BC "$G" "no stylesheet has a finding" "solid var(--ds-color-border-focus);" "solid var(--ds-color-border-focuss);"
    mutate "guard: a default export" $B "$G" "no TypeScript source has a finding" "export type ButtonSize = (typeof BUTTON_SIZES)[number];" "export type ButtonSize = (typeof BUTTON_SIZES)[number];
export default BUTTON_SIZES;"
    mutate "guard: dangerouslySetInnerHTML" $B "$G" "no TypeScript source has a finding" "      onClick={handleClick}
" "      onClick={handleClick}
      dangerouslySetInnerHTML={{ __html: '' }}
"
    mutate "guard: window read at module scope" $B "$G" "no TypeScript source has a finding" "export type ButtonSize = (typeof BUTTON_SIZES)[number];" "export type ButtonSize = (typeof BUTTON_SIZES)[number];
export const viewport = window.innerWidth;"
    mutate "guard: a type assertion" $B "$G" "no TypeScript source has a finding" "export type ButtonSize = (typeof BUTTON_SIZES)[number];" "export type ButtonSize = (typeof BUTTON_SIZES)[number];
export const total = BUTTON_SIZES.length as number;"
    mutate "guard: React.FC" $B "$G" "no TypeScript source has a finding" "import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';" "import type { ComponentPropsWithRef, FC, MouseEvent, ReactNode } from 'react';"
    mutate "guard: a use client directive" $B "$G" "no TypeScript source has a finding" "import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';" "'use client';
import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';"
    mutate "guard: the stylesheet loses its focus ring" $BC "$CC" "draws its focus ring" "  outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);" "  outline: none;"
    mutate "guard: the spinner is no longer switched off under reduced motion" $BC "$CC" "switched off under prefers-reduced-motion" "@media (prefers-reduced-motion: reduce)" "@media (prefers-contrast: more)"
    mutate "guard: a test that does not call expectAccessibleName" $BT "$G" "every component directory" "@all:expectAccessibleName(" "expectAccessibleNom("
    # a component directory added by hand: files written, control GREEN first, removed afterwards
    ghost() { # <name> <files...> : a Ghost component exported from index.ts
      local name="$1" f d="$pk/src/components/Ghost" idx_bak="$tmp/idx.bak" c m mrc; shift
      control_ok "$G" || { fail "mutant $name: control (unmutated) is not green"; return; }
      cp "$pk/src/index.ts" "$idx_bak"; mkdir -p "$d"
      for f in "$@"; do
        case "$f" in
          tsx) printf "import './Ghost.css';\nexport function Ghost() { return <hr />; }\n" > "$d/Ghost.tsx";;
          css) printf '.ds-ghost { margin: 0; }\n' > "$d/Ghost.css";;
          test) printf '// provenance: candidate; ttl: 2027-06-30; subject: ghost\nexport const ghost = 1;\n' > "$d/Ghost.test.tsx";;
        esac
      done
      printf "export { Ghost } from './components/Ghost/Ghost.tsx';\n" >> "$pk/src/index.ts"
      m="$(pm vitest run "$G")"; mrc=$?
      rm -rf "$pk/src/components/Ghost"; cp "$idx_bak" "$pk/src/index.ts"
      verdict "$name" "$mrc" "$m" "every component directory"
    }
    ghost "a component exported without a test file" tsx css
    ghost "a component without a stylesheet" tsx test
    # a type error is RED for the typechecker, and the clean tree was GREEN above
    printf "export const bad: number = 'a';\n" > "$pk/src/zz-type-error.ts"
    out="$(pm tsc -p tsconfig.json)" && fail "mutant type error: typecheck stayed GREEN" || { pass "mutant type error in src: typecheck control GREEN, mutant RED"; nred=$((nred + 1)); }
    rm -f "$pk/src/zz-type-error.ts"
    # the final tree is the control tree: everything is green again
    out="$(pm vitest run)" && pass "live: after every mutant was reverted, the whole vitest run is green again" || fail "live: the tree is not clean after the mutants" "$(grep -E 'FAIL' <<<"$out" | head -n 2 | head -c 200)"
    echo "mutants: $nred RED with green controls"
  fi
fi

summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"; echo "$summary"
[[ $((ok + bad)) -gt 0 ]] || exit 2
[[ $bad -eq 0 ]]
