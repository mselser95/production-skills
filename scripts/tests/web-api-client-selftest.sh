#!/usr/bin/env bash
# web-api-client-selftest.sh -- the web-react `api-client` package (prod-new/modules/web-react/packages/api-client).
# The default run is hermetic: static checks only, no network, no install, no node. It proves the manifest stays inside
# the workspace rules (zod the only runtime dependency, every version a `catalog:` entry), the tsconfig inherits the
# strict base, src/ reads a response body in one place and holds no type assertion, float coercion or `any` (a coarse
# grep; the real guard is the lexer-based test/guard.test.ts of the live section), the fixtures are well-formed, every
# test file has a provenance header, the README states what the code has, and nothing generated is committed.
# WEB_API_CLIENT_LIVE=1 (a human, or the opt-in container job that has node >=24, pnpm 10.34.3 and the registry) adds the
# live section: copy the package to a scratch workspace, `pnpm install --ignore-scripts`, typecheck + vitest, then
# MUTATIONS of the source, each proven RED after its unmutated control ran GREEN the same way, the real patches of
# test/controls.json typechecked in one tsc run, and the README's "Adding an endpoint" steps applied literally to the
# scratch copy (a new Transaction resource) with the typecheck and the whole suite green after the last step.
# PKG_SRC=<dir> tests another copy of the package (mutation proofs of this script). Final line:
# `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
pkg="${PKG_SRC:-$here/prod-new/modules/web-react/packages/api-client}"
# The catalog lines this package needs and monorepo-root does not carry yet (a follow-up edit owned by that module).
pending_catalog="fast-check zod"
pending_fast_check="4.10.3"
pending_zod="4.6.7"

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$pkg/package.json" ]] || { echo "FAIL: no package at $pkg" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/web-api-client.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; }

# ---- manifest: allow-list and catalog rules, read from the monorepo-root module's own definitions
py_out="$(python3 -I -B - "$pkg/package.json" "$root_mod" "$pending_catalog" <<'PY'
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
say(d.get("name") == "@ds-scope/api-client", "package name is @ds-scope/api-client (the scope slot literal)")
say(d.get("private") is True and d.get("type") == "module", "private, ESM")
rootpkg = json.load(open(root + "/package.json"))
say(d.get("engines") == rootpkg["engines"] or d.get("engines") == {"node": rootpkg["engines"]["node"]}, "engines match the root's node range")
life = {"preinstall", "install", "postinstall", "prepare", "prepublish", "prepublishOnly", "preprepare", "postprepare"}
say(not (set(d.get("scripts", {})) & life), "no lifecycle script")
say(d.get("scripts") == {"test": "vitest run", "typecheck": "tsc -p tsconfig.json"}, "scripts equal the shipped texts exactly (test: vitest run, typecheck: tsc -p tsconfig.json)")
say(d.get("dependencies") == {"zod": "catalog:"}, "the only runtime dependency is zod, as `catalog:`")
say("peerDependencies" not in d and "optionalDependencies" not in d, "no peerDependencies / optionalDependencies")
dev = d.get("devDependencies", {})
say(all(v == "catalog:" for v in dev.values()) and len(dev) > 0, "every devDependency is `catalog:` (no exact or range version in the manifest)")
cat = open(root + "/pnpm-workspace.yaml").read()
m = re.search(r"^catalog:\n((?:  .*\n)+)", cat, re.M)
names = {re.sub(r"[\"']", "", l.split(":")[0].strip()) for l in m.group(1).splitlines()} if m else set()
for n in sorted(set(dev) | set(d.get("dependencies", {}))):
    if n in names: say(True, "catalog entry exists for " + n)
    elif n in pending: out.append("SKIP catalog entry for %s -- monorepo-root's pnpm-workspace.yaml has no `%s` line yet (a follow-up edit owned by that module)" % (n, n))
    else: say(False, "no catalog entry for " + n)
sys.stdout.write("\n".join(out) + "\n")
PY
)" || { fail "manifest checker did not run" "$py_out"; py_out=""; }
while IFS= read -r l; do
  case "$l" in
    "ok   "*) pass "${l#ok   }";;
    "FAIL "*) fail "${l#FAIL }";;
    "SKIP "*) l="${l#SKIP }"; skip "${l%% -- *}" "${l#* -- }";;
  esac
done <<<"$py_out"
[[ -n "$py_out" ]] || fail "manifest checker produced no output"

# ---- tsconfig: inherits the strict base; the base carries the strict flags; the package may not weaken them
base="$root_mod/tsconfig.base.json"
python3 -I -B - "$pkg/tsconfig.json" "$base" <<'PY' && pass "tsconfig extends the base, sets no compilerOptions, and the base is strict" || fail "tsconfig strictness"
import json, sys
t = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))["compilerOptions"]
assert t.get("extends") == "../../tsconfig.base.json", t.get("extends")
assert "compilerOptions" not in t, "package tsconfig must not override compilerOptions"
assert set(t.get("include", [])) == {"src", "test"}, t.get("include")
assert not b.get("allowJs") and not b.get("checkJs"), "the base must not build JavaScript sources"
for k in ("strict", "noUncheckedIndexedAccess", "exactOptionalPropertyTypes", "noImplicitOverride", "noFallthroughCasesInSwitch", "verbatimModuleSyntax", "isolatedModules", "noImplicitReturns"):
    assert b.get(k) is True, k
PY

# ---- src/: a COARSE hermetic first line (grep, no node). The real guard is the lexer-based test/guard.test.ts, which
# runs in the live section and in `pnpm test`. This grep has no escape marker at all.
#   rule A: float coercion; rule B: a body reader or fetch where it does not belong; rule C: a type assertion or any.
float_rx='\.toFixed\(|\.toPrecision\(|\.toExponential\(|\.toLocaleString\(|\bparseFloat\b|\bparseInt\b|\bNumber([^.A-Za-z0-9_]|$)|\bMath\.'
reader_rx='\.json\(|\.arrayBuffer\(|\.blob\(|\bconsole\.|\blocalStorage\b|\bsessionStorage\b'
assert_rx='[^A-Za-z0-9_.]as (any|unknown|const|[A-Z][A-Za-z0-9_]*)\b|:[[:space:]]*any\b|<any>|[]A-Za-z0-9_)]!(\.|\[|;|,|\))'
src_hits() { # <dir>: offending lines, comment-only lines excluded (no per-line exemption exists)
  { find "$1" -type f \( -name '*.ts' -o -name '*.mts' -o -name '*.cts' -o -name '*.tsx' \) -exec grep -nE -- "$float_rx|$reader_rx|$assert_rx" /dev/null {} + 2>/dev/null || true; } \
    | grep -vE ':[0-9]+:[[:space:]]*(//|/\*|\*)' | grep -vE ':[0-9]+:[[:space:]]*(import |export (\{|\*|type \{))'
}
text_hits() { # <dir>: `.text(` or JSON.parse outside parse.ts, `fetch(` outside request.ts (status 0 when there is a hit)
  {
    find "$1" -type f -name '*.ts' ! -name parse.ts -exec grep -nE -- '\.text\(|JSON\.parse\(' /dev/null {} + 2>/dev/null || true
    find "$1" -type f -name '*.ts' ! -name request.ts -exec grep -nE -- '\bfetch\(' /dev/null {} + 2>/dev/null || true
  } | grep -vE ':[0-9]+:[[:space:]]*(//|/\*|\*)'
}
if hits="$(src_hits "$pkg/src")"; then fail "src/ holds a float coercion, a body reader, a type assertion or any" "$(head -c 240 <<<"$hits")"; else pass "src/ holds no float coercion, .json(), console, storage, type assertion or any"; fi
if hits="$(text_hits "$pkg/src")"; then fail "src/ reads a body or calls fetch outside parse.ts / request.ts" "$(head -c 240 <<<"$hits")"; else pass "src/ has .text( and JSON.parse( only in parse.ts, fetch( only in request.ts"; fi
n_src="$(find "$pkg/src" -type f \( -name '*.ts' -o -name '*.mts' -o -name '*.cts' -o -name '*.tsx' \) | wc -l | tr -d ' ')"
[[ "$n_src" -ge 8 ]] && pass "src/ has $n_src source files (the grep scans something)" || fail "src/ has only $n_src source files"
# the grep bites: a copy with one offending line is caught, the clean copy is not
cp -R "$pkg/src" "$tmp/src-ctl"; cp -R "$pkg/src" "$tmp/src-mut"
src_hits "$tmp/src-ctl" >/dev/null && fail "grep control: the unmutated copy was flagged" || pass "grep control: the unmutated copy is clean"
text_hits "$tmp/src-ctl" >/dev/null && fail "text grep control: the unmutated copy was flagged" || pass "text grep control: the unmutated copy is clean"
probe() { # <label> <file under src> <line> <hits fn>: append the line to a copy, the grep must flag it
  cp "$pkg/src/$2" "$tmp/src-mut/$2"; printf '%s\n' "$3" >> "$tmp/src-mut/$2"
  mo=$ok
  "$4" "$tmp/src-mut" >/dev/null && pass "grep mutant: $1" || fail "grep mutant: $1 went unnoticed"
  if [ "$ok" -gt "$mo" ]; then echo "MUTATION-RED: $1"; fi
  cp "$pkg/src/$2" "$tmp/src-mut/$2"
}
probe "Number(x) appended to a schema file is caught" schemas/account.ts 'export const leak = (x: string): number => Number(x);' src_hits
probe "Number.parseFloat(x) appended to a schema file is caught" schemas/account.ts 'export const leak2 = (x: string): number => Number.parseFloat(x);' src_hits
probe ".map(Number) appended to a schema file is caught" schemas/account.ts 'export const leak3 = (x: string[]): number[] => x.map(Number);' src_hits
probe "res.json() appended to request.ts is caught" request.ts 'export const bad = (r: { json(): string }): string => r.json();' src_hits
probe "x as Account appended to endpoints.ts is caught" endpoints.ts 'export const cast = (x: object) => x as Account;' src_hits
probe "x! appended to url.ts is caught" url.ts 'export const nn = (x: string | null): number => x!.length;' src_hits
probe "console.log appended to errors.ts is caught" errors.ts 'export const log = (): void => console.log(1);' src_hits
probe "a .text() appended to url.ts is caught" url.ts 'export const t = (r: { text(): string }): string => r.text();' text_hits
probe "a fetch( appended to parse.ts is caught" parse.ts 'export const f = (u: string) => fetch(u);' text_hits
mkdir -p "$tmp/src-mut/sub/deep"; printf 'export const leak = (x: string): number => Number(x);\n' > "$tmp/src-mut/sub/deep/x.ts"
mo=$ok
src_hits "$tmp/src-mut" >/dev/null && pass "grep mutant: a Number( in src/sub/deep/x.ts (nested) is caught" || fail "grep: a nested file went unscanned"
if [ "$ok" -gt "$mo" ]; then echo "MUTATION-RED: nested-number"; fi
rm -rf "$tmp/src-mut/sub"
printf 'export const leak = (x: string): number => Number(x); // api-client-guard-allow\n' > "$tmp/src-mut/y.mts"
mo=$ok
src_hits "$tmp/src-mut" >/dev/null && pass "grep mutant: a Number( in src/y.mts carrying an allow marker is still caught (no escape marker)" || fail "grep: an .mts file or an allow marker escaped"
if [ "$ok" -gt "$mo" ]; then echo "MUTATION-RED: allow-marker-number"; fi
rm -f "$tmp/src-mut/y.mts"
grep -rqE 'guard-allow|@ts-ignore|@ts-expect-error|@ts-nocheck|eslint-disable' "$pkg/src" && fail "an escape marker or a directive comment is present in src/" || pass "src/ carries no escape marker, no @ts-* and no eslint-disable"

# ---- files: sources, schemas, fixtures, tests, README; provenance headers; the guard rules are present
for f in src/index.ts src/parse.ts src/request.ts src/url.ts src/errors.ts src/endpoints.ts src/schemas/account.ts src/schemas/page.ts src/schemas/index.ts README.md tsconfig.json package.json test/helpers.ts test/lexer.ts test/schema-walk.ts test/support/variants.ts test/support/targets.ts; do
  [[ -f "$pkg/$f" ]] && pass "$f exists" || fail "$f is missing"
done
for t in parse request replay schemas schema-walk errors properties guard readme endpoints; do
  [[ -f "$pkg/test/$t.test.ts" ]] && pass "required test file test/$t.test.ts exists" || fail "required test file test/$t.test.ts is missing"
done
for t in "$pkg"/test/*.test.ts; do
  first="$(head -n 1 "$t")"
  grep -qE '^// provenance: (candidate; ttl: [0-9]{4}-[0-9]{2}-[0-9]{2}|derived; clause: .+); subject: ' <<<"$first" && pass "$(basename "$t") has a provenance header" || fail "$(basename "$t") lacks a provenance header on line 1"
done
grep -q "from 'fast-check'" "$pkg/test/properties.test.ts" 2>/dev/null && grep -qE 'SEED = [0-9]+' "$pkg/test/properties.test.ts" && grep -q 'seed: SEED' "$pkg/test/properties.test.ts" && pass "properties.test.ts uses fast-check with a fixed seed" || fail "properties.test.ts: fast-check with a fixed seed not found"
# the guard test carries each rule the task pins (a missing rule would pass `pnpm test` unnoticed)
for r in "'zod-member'" "'zod-import'" "destructuredBodyKeys" "'schema-use'" "'schema-form'" "'schema-import'" "'schema-import-outside'" "'schema-write'" "schemaImportOk" "'zod-value'" "intoSchemas" "'fetch-outside'" "'json-call'" "'text-call'" "'assertion-as'" "'assertion-angle'" "'non-null'" "'any'" "'float'" "'ambient'" "'zod-loose'" "'import-bare'" "'import-outside-src'" "'fetch-count'" "'json-parse-count'" "manifestProblems" "tsconfigProblems" "missingRequired" "'self-barrel-import'" "'pinned-name'" "pinnedNameUses" "callOpen" "isSelfBarrel" "destructuringMemberTargets"; do
  grep -qF -- "$r" "$pkg/test/guard.test.ts" && pass "guard.test.ts carries the rule $r" || fail "guard.test.ts lacks the rule $r"
done
python3 -I -B - "$pkg/test/controls.json" <<'PY' && pass "test/controls.json holds the real patches: findings and ordinary samples, each with a declared tsc status" || fail "test/controls.json is malformed"
import json, sys
c = json.load(open(sys.argv[1]))["controls"]
assert len({x["name"] for x in c}) == len(c)
for x in c:
    assert x["kind"] in ("finding", "ordinary") and x["tsc"] in ("ok", "error") and isinstance(x["rules"], list) and x["code"], x["name"]
    assert (x["kind"] == "ordinary") == (x["rules"] == []), x["name"]
assert sum(x["kind"] == "finding" for x in c) >= 25 and sum(x["kind"] == "ordinary" for x in c) >= 10
PY
extra_cfg="$(find "$pkg" -maxdepth 1 -iname 'tsconfig*.json' ! -name tsconfig.json -print | head -n 1)"
[[ -z "$extra_cfg" ]] && pass "no tsconfig*.json besides tsconfig.json in the package" || fail "an extra tsconfig file in the package" "$extra_cfg"

# ---- fixtures: valid JSON with status, headers, request and exactly one of body / bodyText; one error fixture at least
fx_out="$(python3 -I -B - "$pkg/fixtures" <<'PY'
import json, os, sys
d = sys.argv[1]
names = sorted(os.listdir(d))
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
say(len(names) >= 5 and all(n.endswith(".json") for n in names), "fixtures/ holds several JSON files and nothing else")
errs = 0; goods = 0; bad = []
for n in names:
    try:
        f = json.load(open(os.path.join(d, n)))
        assert set(f) - {"body", "bodyText"} == {"description", "request", "status", "headers"}, "keys"
        assert ("body" in f) != ("bodyText" in f), "exactly one of body / bodyText"
        assert isinstance(f["status"], int) and isinstance(f["headers"], dict) and all(isinstance(v, str) for v in f["headers"].values())
        assert f["request"].keys() == {"method", "path"}
        if f["status"] >= 400: errs += 1
        else: goods += 1
    except Exception as e:
        bad.append(n + ": " + str(e))
say(not bad, "every fixture is well-formed" + ("" if not bad else ": " + "; ".join(bad)))
say(errs >= 1 and goods >= 3, "fixtures include at least one error response and at least three good ones")
sys.stdout.write("\n".join(out) + "\n")
PY
)" || fail "fixture checker did not run"
while IFS= read -r l; do
  case "$l" in "ok   "*) pass "${l#ok   }";; "FAIL "*) fail "${l#FAIL }";; esac
done <<<"$fx_out"
[[ -n "$fx_out" ]] || fail "fixture checker produced no output"

# ---- decimal seam with packages/format: the same length limit and the same grammar, read from both source files
fmt_src="$here/prod-new/modules/web-react/packages/format/src"
if [[ -f "$fmt_src/types.ts" && -f "$fmt_src/grammar.ts" ]]; then
  seam_out="$(python3 -I -B - "$fmt_src" "$pkg/src/schemas/account.ts" <<'PY'
import re, sys
fmt, acct = sys.argv[1], sys.argv[2]
types = open(fmt + "/types.ts").read(); grammar = open(fmt + "/grammar.ts").read(); account = open(acct).read()
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
a = re.search(r"export const MAX_INPUT_LENGTH = (\d+);", types)
b = re.search(r"export const MAX_DECIMAL_LENGTH = (\d+);", account)
say(bool(a and b and a.group(1) == b.group(1)),
    "decimal seam: format's MAX_INPUT_LENGTH (%s, packages/format/src/types.ts) equals api-client's MAX_DECIMAL_LENGTH (%s, packages/api-client/src/schemas/account.ts)" % (a.group(1) if a else "missing", b.group(1) if b else "missing"))
fr = re.search(r"const DECIMAL = /(\^.*\$)/;", grammar)
ar = re.search(r"export const DECIMAL_PATTERN = /(\^.*\$)/;", account)
say(bool(fr and ar), "decimal seam: both decimal grammars are found (format's DECIMAL in grammar.ts, api-client's DECIMAL_PATTERN in schemas/account.ts)")
if fr and ar:
    f = re.compile(fr.group(1)); g = re.compile(ar.group(1))
    probes = ["0", "-0", "1", "10.50", "-0.05", "1234567.8900", "01", "00", "-", "", ".5", "5.", "1.", "+1", "1e5", "1,5", " 1", "1 ", "NaN", "Infinity", "0x10", "1.2.3", "--1", "-.5", "0.0", "-1.0", "9" * 128, "9" * 129, "1.2\n", "١"]
    same = [p for p in probes if bool(f.fullmatch(p)) != bool(g.fullmatch(p))]
    say(not same, "decimal seam: format's grammar and api-client's accept the same %d probe strings%s" % (len(probes), "" if not same else "; they differ on " + repr(same)))
sys.stdout.write("\n".join(out) + "\n")
PY
)" || { fail "decimal seam checker did not run"; seam_out=""; }
  while IFS= read -r l; do
    case "$l" in "ok   "*) pass "${l#ok   }";; "FAIL "*) fail "${l#FAIL }";; esac
  done <<<"$seam_out"
  [[ -n "$seam_out" ]] || fail "decimal seam checker produced no output"
else skip "decimal seam with packages/format" "the format package is not beside this one"; fi

# ---- README claims that can be checked by text
readme="$pkg/README.md"
for k in schema body http network request; do
  grep -qE "^\| \`$k\` \|" "$readme" && pass "README has an error-kind row for \`$k\`" || fail "README lacks an error-kind row for \`$k\`"
done
for s in "Validation library" "What it guarantees" "What it does not guarantee" "Adding an endpoint" "Lint rule for a consuming app"; do
  grep -qE "^## $s" "$readme" && pass "README has the section: $s" || fail "README lacks the section: $s"
done
grep -qE "^  zod: $pending_zod\$" "$readme" && grep -qF "Zod $pending_zod, pinned exactly" "$readme" && pass "README names the catalog line 'zod: $pending_zod' and the same pinned version" || fail "README catalog line or pinned version is not zod $pending_zod"
grep -qF "no-restricted-syntax" "$readme" && grep -qF "TSAsExpression" "$readme" && grep -qF "callee.property.name='json'" "$readme" && grep -qF "NOT VALIDATED" "$readme" && pass "README documents the ESLint selectors and says they are NOT VALIDATED" || fail "README lacks the ESLint selectors or the NOT VALIDATED statement"
grep -qE '\b[0-9]+ (tests|fixtures|variants|fields|schemas|kinds|mutants)\b' "$readme" && fail "README makes a count claim no test checks" || pass "README makes no count claim of tests / fixtures / variants"
LC_ALL=C grep -qP '[^\x09\x0a\x20-\x7e]' "$readme" 2>/dev/null && fail "README holds a non-ASCII character" || pass "README is plain ASCII"
grep -qF 'a coercing <kind>' "$readme" && grep -qF 'a coercing ${def.type}' "$pkg/test/schema-walk.ts" && pass "README quotes the walk's coercion message ('a coercing <kind>'), which test/schema-walk.ts prints" || fail "README and test/schema-walk.ts disagree on the coercion message"
grep -qF 'PageOf<Account>' "$readme" && grep -qF 'PageOf }' "$pkg/src/index.ts" && grep -qF 'PageOf }' "$pkg/src/schemas/index.ts" && pass "README types a list endpoint as PageOf<Account>, exported by src/index.ts and the schemas barrel" || fail "PageOf is not exported where the README says"
grep -qF '$.items[].note' "$readme" && grep -qF 'Headers on every call' "$readme" && grep -qF 'withTrace' "$readme" && grep -qF 'step 8' "$pkg/test/endpoints.test.ts" && pass "README documents the [] path grammar, the config helper for headers and step 8 (the ENDPOINTS row)" || fail "README lacks the path grammar, the config helper or step 8"

# ---- nothing generated is shipped or tracked
junk="$(find "$pkg" \( -name node_modules -o -name dist -o -name coverage -o -name 'pnpm-lock.yaml' -o -name 'package-lock.json' -o -name 'yarn.lock' -o -name '*.tsbuildinfo' -o -name 'vitest.config.*' \) -print 2>/dev/null | head -n 3)"
[[ -z "$junk" ]] && pass "no node_modules / dist / coverage / lockfile / tsbuildinfo / vitest config in the package" || fail "generated or config files in the package" "$junk"
if git -C "$here" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git -C "$here" ls-files -- "$pkg" 2>/dev/null | grep -E '(^|/)(node_modules|dist|coverage)/|pnpm-lock\.yaml|package-lock\.json|yarn\.lock' | head -n 3)"
  [[ -z "$tracked" ]] && pass "git tracks no generated file or lockfile under the package" || fail "tracked generated files" "$tracked"
else skip "git tracked-file check" "not a git work tree"; fi

# ---- live: scratch workspace, install, typecheck, vitest, then mutations
if [[ -z "${WEB_API_CLIENT_LIVE:-}" ]]; then
  skip "live section (install, typecheck, vitest, mutations)" "WEB_API_CLIENT_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
else
  ws="$tmp/ws"; mkdir -p "$ws/packages" "$tmp/pnpmhome"
  export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
  cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$ws/"
  # inject, in scratch only, the catalog lines monorepo-root does not carry yet (a line it already carries is kept as is)
  missing=""
  for n in $pending_catalog; do
    grep -qE "^  ${n}:" "$root_mod/pnpm-workspace.yaml" && continue
    case "$n" in fast-check) missing+="  fast-check: $pending_fast_check"$'\n';; zod) missing+="  zod: $pending_zod"$'\n';; esac
  done
  INS="$missing" awk '{ print } /^catalog:$/ { printf "%s", ENVIRON["INS"] }' "$root_mod/pnpm-workspace.yaml" > "$ws/pnpm-workspace.yaml"
  cp -R "$pkg" "$ws/packages/api-client"; pk="$ws/packages/api-client"
  ins="$(cd "$ws" && timeout 200 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
  if [[ ! -d "$pk/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
  else
    pass "live: pnpm install --ignore-scripts into a scratch workspace"
    pm() { (cd "$pk" && timeout 90 pnpm exec "$@" 2>&1); }
    out="$(pm tsc -p tsconfig.json)" && pass "live: typecheck (tsc -p tsconfig.json) is clean" || fail "live: typecheck" "$(head -c 300 <<<"$out")"
    out="$(pm vitest run)"; rc=$?
    summary_line="$(grep -E 'Tests +[0-9]+' <<<"$out" | head -n 1 | sed 's/^ *//')"
    [[ $rc -eq 0 ]] && pass "live: vitest run is green ($summary_line)" || fail "live: vitest run" "$(grep -E 'FAIL|Error' <<<"$out" | head -n 3 | head -c 300)"

    # the debug listing of the pass-through probe: which leaves it substituted and which it skipped, for each row and fixture
    out="$(API_CLIENT_PROBE_LIST=1 pm vitest run test/endpoints.test.ts -t 'string.leaf' --reporter=verbose)"
    n_list="$(grep -c 'probe .* substituted \[' <<<"$out")"
    [[ "$n_list" -ge 1 ]] && grep -q 'skipped \[' <<<"$out" && pass "live: the pass-through probe lists its substituted and skipped leaves ($n_list lines; first: $(grep -m1 -o 'probe .*' <<<"$out" | head -c 150))" || fail "live: the pass-through probe prints no substituted / skipped listing" "$(head -c 200 <<<"$out")"

    # mutate <name> <file under the package> <test args> <failing-test regex> <old> <new> [<old2> <new2> [<old3> <new3>]]
    # Every <old> must occur exactly once. `EXPECT=green mutate ...` is for a mutant that ANOTHER layer must still catch:
    # it passes only when the tests stay GREEN (its RED sibling, with the other layer removed too, follows it).
    mutate() {
      local name="$1" file="$pk/$2" tests="$3" must="$4" c m; shift 4
      cp "$file" "$tmp/orig.bak"
      c="$(pm vitest run $tests)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      if ! python3 -I -B -c 'import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
pairs = sys.argv[2:]
for i in range(0, len(pairs), 2):
    if s.count(pairs[i]) != 1: sys.exit(3)
    s = s.replace(pairs[i], pairs[i + 1])
open(p, "w", encoding="utf-8").write(s)' "$file" "$@"; then
        fail "mutant $name: the patch did not apply exactly once"; cp "$tmp/orig.bak" "$file"; return
      fi
      if cmp -s "$file" "$tmp/orig.bak"; then fail "mutant $name: the patch did not change the file"; return; fi
      m="$(pm vitest run $tests)"; mrc=$?
      cp "$tmp/orig.bak" "$file"
      [[ "${EXPECT:-red}" != green && $mrc -ne 0 ]] && grep -Eq -- "(FAIL|×).*($must)" <<<"$m" && echo "MUTATION-RED: $name"
      if [[ "${EXPECT:-red}" == green ]]; then
        if [[ $mrc -eq 0 ]]; then pass "mutant $name: control GREEN, mutant stays GREEN (another layer catches it)"
        else fail "mutant $name: expected GREEN, went RED" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"; fi
      elif [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/ ($(grep -cE '^ *(FAIL|×)' <<<"$m") failing lines)"; fi
    }
    # mutate_tsc <name> <file> <old> <new>: the typecheck is the test; control GREEN first
    mutate_tsc() {
      local name="$1" file="$pk/$2" old="$3" new="$4" c m
      cp "$file" "$tmp/orig.bak"
      c="$(pm tsc -p tsconfig.json)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (typecheck of the unmutated tree) is not green" "$(head -c 200 <<<"$c")"; return; fi
      if ! python3 -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if s.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, new))' "$file" "$old" "$new"; then
        fail "mutant $name: the patch did not apply exactly once"; cp "$tmp/orig.bak" "$file"; return
      fi
      if cmp -s "$file" "$tmp/orig.bak"; then fail "mutant $name: the patch did not change the file"; return; fi
      m="$(pm tsc -p tsconfig.json)"; mrc=$?
      cp "$tmp/orig.bak" "$file"
      [[ $mrc -ne 0 ]] && grep -q 'error TS' <<<"$m" && echo "MUTATION-RED: $name"
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: typecheck still GREEN"
      elif ! grep -q 'error TS' <<<"$m"; then fail "mutant $name: typecheck failed without a TS error" "$(head -c 200 <<<"$m")"
      else pass "mutant $name: typecheck control GREEN, mutant RED ($(grep -c 'error TS' <<<"$m") TS errors, in $(grep -oE '^[a-z/.]+\.ts' <<<"$m" | sort -u | tr '\n' ' '))"; fi
    }
    # ---- the eight properties of the brief
    mutate "strictness dropped on the nested balance schema" src/schemas/account.ts "test/replay.test.ts test/schemas.test.ts" "unknown field added at each object level|loose object" \
      "  balance: z.strictObject({" \
      "  balance: z.object({"
    mutate "parseResponse returns the raw body on a schema failure" src/parse.ts "test/parse.test.ts test/replay.test.ts" "names the failing path|each field removed" \
      "if (!parsed.success) return fail({ kind: 'schema', endpoint, requestId, issues: issuesOf(parsed.error) });" \
      "if (!parsed.success) return { ok: true, value: raw };"
    mutate "guard: a Number() on the balance amount" src/schemas/account.ts "test/guard.test.ts" "every finding in src" \
      "export type Account = z.output<typeof AccountSchema>;" \
      "export type Account = z.output<typeof AccountSchema>;
export const balanceNumber = (a: string): number => Number(a);"
    mutate "guard: a second .json() in request.ts bypasses parseResponse" src/request.ts "test/guard.test.ts" "every finding in src" \
      "    return await parseResponse(spec.schema, response, { endpoint, signal, expectStatus: spec.status ?? 200 });" \
      "    const bypass = await response.json();
    void bypass;
    return await parseResponse(spec.schema, response, { endpoint, signal, expectStatus: spec.status ?? 200 });"
    mutate "SchemaError carries the offending value" src/parse.ts "test/parse.test.ts" "hold no response values" \
      "issues: issuesOf(parsed.error) });" \
      "issues: issuesOf(parsed.error), sample: JSON.stringify(raw) });"
    mutate "a path parameter is concatenated without encoding" src/url.ts "test/request.test.ts" "never changes the path structure" \
      "const encoded = encodeURIComponent(text);" \
      "const encoded = text;"
    mutate "the timeout is removed" src/request.ts "test/request.test.ts" "the timeout fires" \
      "const timer = setTimeout(() => deadlineSignal.abort(new DOMException('The operation timed out.', 'TimeoutError')), config.timeoutMs);" \
      "const timer = setTimeout(() => undefined, config.timeoutMs);"
    mutate_tsc "an error kind is added without handling in the exhaustive switch" src/errors.ts \
      "export type ApiError = SchemaError | HttpError | NetworkError | BodyError | RequestError;" \
      "export type ApiError = SchemaError | HttpError | NetworkError | BodyError | RequestError | { readonly kind: 'rate-limited'; readonly endpoint: string };"
    # ---- schemas, parse and replay
    mutate "the content-type check is removed" src/parse.ts "test/parse.test.ts test/replay.test.ts" "wrong or missing content type" \
      "if (typeof contentType !== 'string' || !JSON_TYPE.test(contentType.trim().toLowerCase())) return bodyFail('content-type');" \
      "void contentType;"
    mutate "a 4xx and 5xx response is treated as success" src/parse.ts "test/parse.test.ts test/replay.test.ts" "treats 1xx|every non-2xx status" \
      "status >= 300) {
      return fail({ kind: 'http', endpoint, requestId, status: Number.isInteger(status) ? status : 0 });
    }
    if (status === 204 || status === 205) return bodyFail('empty');" \
      "status >= 600) {
      return fail({ kind: 'http', endpoint, requestId, status: Number.isInteger(status) ? status : 0 });
    }
    if (status === 204 || status === 205) return bodyFail('empty');"
    mutate "an unknown key reports a generic code" src/parse.ts "test/replay.test.ts" "unknown field added at each object level" \
      "    case 'unrecognized_keys':" \
      "    case 'unrecognized_keys_renamed':"
    mutate "ids accept any number, not only safe integers" src/schemas/account.ts "test/schemas.test.ts" "ids and counts are safe integers" \
      "  id: z.int().positive()," \
      "  id: z.number().positive(),"
    mutate "money amount accepts any string" src/schemas/account.ts "test/schemas.test.ts test/replay.test.ts" "decimal STRING" \
      "export const DecimalString = z.string().max(MAX_DECIMAL_LENGTH).regex(DECIMAL_PATTERN);" \
      "export const DecimalString = z.string();"
    mutate "recorded fixture: the id flips from number to string" fixtures/account-get.200.json "test/replay.test.ts test/parse.test.ts" "every good fixture parses|parses to the schema value" \
      '"id": 4821,' \
      '"id": "4821",'
    # ---- the guard and the README are themselves tested
    mutate "guard: the .json() rule removed" test/guard.test.ts "test/guard.test.ts" "the body is read in one place" \
      "if (afterDot && BODY_MEMBERS.has(name)) {" \
      "if (afterDot && BODY_MEMBERS.has(name) && name !== 'json') {"
    mutate "guard: the assertion-as rule removed" test/guard.test.ts "test/guard.test.ts" "no type assertions" \
      "if (name === 'as' && !afterDot && !inModuleStmt && next?.kind !== 'punct') add('assertion-as', tok, 'as');" \
      "void next;"
    mutate "guard: the tree walk stops descending" test/guard.test.ts "test/guard.test.ts" "tree walk" \
      "else if (e.isDirectory()) visit(key);" \
      "else if (e.isDirectory()) void key;"
    mutate "the runtime dependency is a range, not the catalog" package.json "test/guard.test.ts" "only runtime dependency" \
      '"zod": "catalog:"' \
      '"zod": "^4.6.7"'
    mutate "README: a lint selector no longer matches the tested list" README.md "test/readme.test.ts" "shows the lint selectors|exactly the tested list" \
      "callee.property.name='json'" \
      "callee.property.name='jsonx'"
    # ---- the second review: allow-lists, the URL invariant, the deadline race, the schemas, the pinned counts
    # the reviewer's three float coercions, each inserted into src: tsc and the old guard passed all three
    for coercion in 'Number.parseFloat(a)' 'Number.parseInt(a, 10)' '[a].map(Number)[0]'; do
      mutate "guard src scan: $coercion on the balance amount" src/schemas/account.ts "test/guard.test.ts" "every finding in src" \
        "export type Account = z.output<typeof AccountSchema>;" \
        "export type Account = z.output<typeof AccountSchema>;
export const balanceNumber = (a: string): number => $coercion;"
    done
    mutate "guard src scan: a body read by getReader in request.ts" src/request.ts "test/guard.test.ts" "every finding in src" \
      "    return await parseResponse(spec.schema, response, { endpoint, signal, expectStatus: spec.status ?? 200 });" \
      "    const reader = response.body?.getReader();
    void reader;
    return await parseResponse(spec.schema, response, { endpoint, signal, expectStatus: spec.status ?? 200 });"
    mutate "guard src scan: z.coerce.number() in a schema" src/schemas/account.ts "test/guard.test.ts" "every finding in src" \
      "export type Account = z.output<typeof AccountSchema>;" \
      "export type Account = z.output<typeof AccountSchema>;
export const Loose = z.coerce.number();"
    mutate "guard: the Number member allow-list becomes any Number.x" test/guard.test.ts "test/guard.test.ts" "every coercion spelling" \
      "isP(next, '.') && !NUMBER_MEMBERS.has(t[k + 2]?.text ?? '')" \
      "isP(next, '.') && false"
    mutate "guard: the bare-value rule for Number is removed" test/guard.test.ts "test/guard.test.ts" "every coercion spelling" \
      "name === 'Number' && !isMember && !isP(next, '.')" \
      "false"
    mutate "guard: the zod allow-list becomes a deny-list of any only" test/guard.test.ts "test/guard.test.ts" "every banned form is a finding" \
      "} else if (!ZOD_MEMBERS.has(member.text)) out.push(" \
      "} else if (member.text === 'any') out.push("
    mutate "guard: the body member rule is limited to calls" test/guard.test.ts "test/guard.test.ts" "every other road to the body" \
      "if (afterDot && BODY_MEMBERS.has(name)) {" \
      "if (afterDot && BODY_MEMBERS.has(name) && isP(next, '(')) {"
    mutate "typeof rule removed from scalar(): an array is stringified" src/url.ts "test/request.test.ts" "typeof-table" \
      "  return null;
}

export interface Base" \
      "  return \`\${value}\`;
}

export interface Base"
    # the invariant alone: with the typeof rule AND the dot-segment check gone, the final-URL check still refuses a dot
    # segment (GREEN); with it gone too, the dot segment escapes (RED)
    EXPECT=green mutate "typeof rule and dot check removed, final URL invariant kept" src/url.ts "test/request.test.ts -t url-invariant-dots" "url-invariant-dots" \
      "  return null;
}

export interface Base" \
      "  return \`\${value}\`;
}

export interface Base" \
      "if (text === null || text === '' || text === '.' || text === '..') return { ok: false, reason: 'bad-path-param' };" \
      "if (text === null) return { ok: false, reason: 'bad-path-param' };"
    mutate "typeof rule, dot check and final URL invariant all removed" src/url.ts "test/request.test.ts -t url-invariant-dots" "url-invariant-dots" \
      "  return null;
}

export interface Base" \
      "  return \`\${value}\`;
}

export interface Base" \
      "if (text === null || text === '' || text === '.' || text === '..') return { ok: false, reason: 'bad-path-param' };" \
      "if (text === null) return { ok: false, reason: 'bad-path-param' };" \
      "if (urlProblem(base, url, segments, pairs.length)) return { ok: false, reason: 'url-escaped' };" \
      ""
    mutate "the base URL scheme check is removed" src/url.ts "test/request.test.ts" "base-table" \
      "if (u.protocol !== 'https:' && u.protocol !== 'http:') return null;" \
      ""
    mutate "the base URL credentials check is removed" src/url.ts "test/request.test.ts" "base-table" \
      "u.username !== '' || u.password !== '' || " \
      ""
    mutate "the timeout upper bound is removed" src/request.ts "test/request.test.ts" "the bounds" \
      " || config.timeoutMs > MAX_TIMEOUT_MS" \
      ""
    mutate "the deadline race is removed (the exchange alone)" src/request.ts "test/request.test.ts" "race-timeout|race-abort|race-body" \
      "return await Promise.race([exchange(), deadline]);" \
      "return await exchange();"
    mutate "the amount length bound is removed" src/schemas/account.ts "test/schemas.test.ts" "decimal seam" \
      ".max(MAX_DECIMAL_LENGTH)" \
      ""
    mutate "the page cross-field checks are removed" src/schemas/page.ts "test/schemas.test.ts test/replay.test.ts" "page cross-field|numbers disagree" \
      "if (envelope.items.length > envelope.page.total)" \
      "if (false)"
    mutate "replay: a status variant is dropped (the pinned count)" test/replay.test.ts "test/replay.test.ts" "every non-2xx status" \
      "[301, 400, 401, 403, 404, 409, 422, 429, 500, 502, 503]" \
      "[301, 400, 401, 403, 404, 409, 422, 429, 500, 502]"
    mutate "replay: the unknown-field variants are dropped (the pinned count)" test/support/variants.ts "test/replay.test.ts" "unknown field added at each object level" \
      "nodes(body).filter((n) => isObj(n.value)).map(" \
      "nodes(body).filter((n) => isObj(n.value) && n.path.length > 0).map("
    # ---- zod: a chain on a NAMED schema, both layers. The reviewer's `.catch('0')` and `.loose()` patches go into the real
    # schema file twice: the guard's src scan alone (RED in 'every finding in src'), and the RUNTIME walk alone (the guard
    # test is not run: the same as the guard rule disabled; RED in 'every exported schema').
    CATCH_OLD="export const DecimalString = z.string().max(MAX_DECIMAL_LENGTH).regex(DECIMAL_PATTERN);"
    CATCH_NEW="const DecimalBase = z.string().max(MAX_DECIMAL_LENGTH).regex(DECIMAL_PATTERN);
export const DecimalString = DecimalBase.catch('0');"
    mutate "guard src scan: DecimalString.catch('0') in a schema file" src/schemas/account.ts "test/guard.test.ts" "every finding in src" "$CATCH_OLD" "$CATCH_NEW"
    mutate "runtime walk alone (guard not run): an exported schema holds .catch('0')" src/schemas/account.ts "test/schema-walk.test.ts" "every export of every schema file" "$CATCH_OLD" "$CATCH_NEW"
    LOOSE_OLD="  updatedAt: IsoTimestamp,
});"
    LOOSE_NEW="  updatedAt: IsoTimestamp,
}).loose();"
    mutate "guard src scan: AccountSchema made .loose()" src/schemas/account.ts "test/guard.test.ts" "every finding in src" "$LOOSE_OLD" "$LOOSE_NEW"
    mutate "runtime walk alone (guard not run): AccountSchema made .loose()" src/schemas/account.ts "test/schema-walk.test.ts" "every export of every schema file" "$LOOSE_OLD" "$LOOSE_NEW"
    mutate "guard: the member rule limited to chains that start with z. again" test/guard.test.ts "test/guard.test.ts" "each of the seven forms" \
      "if (afterDot && !zRooted && !ZOD_METHODS.has(name)) {" \
      "if (afterDot && zRooted && false) {"
    mutate "guard: import * as z accepted again" test/guard.test.ts "test/guard.test.ts" "a namespace import" \
      "['import { z }', 'import type { z }'].includes(clause)" \
      "['import { z }', 'import type { z }', 'import * as z'].includes(clause)"
    mutate "guard: a destructured body member is not seen" test/guard.test.ts "test/guard.test.ts" "destructured response member" \
      "BODY_MEMBERS.has(key.text) && (isP(t[j - 1], '{')" \
      "false && BODY_MEMBERS.has(key.text) && (isP(t[j - 1], '{')"
    mutate "runtime walk: the strictness check removed" test/schema-walk.ts "test/schema-walk.test.ts" "a relaxed schema fails the walk" \
      "if (def.catchall === undefined || defOf(def.catchall).type !== 'never') here(" \
      "if (false) here("
    mutate "runtime walk: a nullable off the (path, reason) list is allowed" test/schema-walk.ts "test/schema-walk.test.ts" "a relaxed schema fails the walk|the allow-list is used" \
      "} else if (def.type === 'nullable' && allowed.some((a) => a.path === path && a.kind === 'nullable')) {" \
      "} else if (def.type === 'nullable') {"
    # ---- no-content, the abort-first check, the timer, the URL credentials
    mutate "no-content: any 2xx is accepted (the status check removed)" src/parse.ts "test/replay.test.ts test/request.test.ts" "generated bad variants|a 205 is ok too" \
      "if (status !== 204 && status !== 205) return bodyFail('unexpected-body');" \
      ""
    mutate "no-content: a body on a 204 is ignored" src/parse.ts "test/replay.test.ts test/request.test.ts" "not an empty 204|generated bad variants|a 205 is ok too" \
      "return read.content === '' ? { ok: true, value: undefined } : bodyFail('unexpected-body');" \
      "return { ok: true, value: undefined };"
    mutate "no-content: the zero-bytes rule goes back to trimming (a whitespace-only 204 body is accepted)" src/parse.ts "test/replay.test.ts test/request.test.ts" "every recorded empty answer|generated bad variants" \
      "return read.content === '' ? { ok: true, value: undefined } : bodyFail('unexpected-body');" \
      "return read.content.trim() === '' ? { ok: true, value: undefined } : bodyFail('unexpected-body');"
    mutate "request: an already-aborted caller signal still calls fetch" src/request.ts "test/request.test.ts" "ZERO times" \
      "      if (signal.aborted) return { ok: false, error: { kind: 'network', endpoint, reason: classifyAbort(signal) ?? 'abort' } };" \
      ""
    mutate "request: the deadline timer is unref'd (a silent process exit)" src/request.ts "test/request.test.ts" "never settles and holds no handle" \
      "config.timeoutMs);
    const signal =" \
      "config.timeoutMs);
    timer.unref();
    const signal ="
    mutate "request: the deadline timer is never cleared" src/request.ts "test/request.test.ts" "answer in time ends the process" \
      "      clearTimeout(timer);
" \
      ""
    mutate "url: a username or password on the built URL is not flagged" src/url.ts "test/request.test.ts" "urlProblem pins the invariant" \
      "u.hash !== '' || u.username !== '' || u.password !== '';" \
      "u.hash !== '';"
    # ---- the third review: schemas are built in src/schemas/ ONLY (R1, R2, R3) and the walk reads the directory
    # mutate_files <name> <tests> <must> <red|green> <file> <old> <new> [<file> <old> <new> ...]: several patches applied together;
    # control (unmutated tree) GREEN first; `red` needs RED in /must/, `green` needs the mutated tree to stay GREEN
    mutate_files() {
      local name="$1" tests="$2" must="$3" want="$4" c m i j n; shift 4
      local -a a=("$@")
      c="$(pm vitest run $tests)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      n=$(( ${#a[@]} / 3 ))
      for ((i = 0; i < n; i++)); do cp "$pk/${a[i*3]}" "$tmp/bak.$i"; done
      for ((i = 0; i < n; i++)); do
        if ! python3 -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if s.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, new))' "$pk/${a[i*3]}" "${a[i*3+1]}" "${a[i*3+2]}"; then
          fail "mutant $name: patch $((i + 1)) did not apply exactly once"; for ((j = n - 1; j >= 0; j--)); do cp "$tmp/bak.$j" "$pk/${a[j*3]}"; done; return
        fi
      done
      m="$(pm vitest run $tests)"; mrc=$?
      for ((i = n - 1; i >= 0; i--)); do cp "$tmp/bak.$i" "$pk/${a[i*3]}"; done
      [[ "$want" != green && $mrc -ne 0 ]] && grep -Eq -- "(FAIL|×).*($must)" <<<"$m" && echo "MUTATION-RED: $name"
      if [[ "$want" == green ]]; then
        if [[ $mrc -eq 0 ]]; then pass "mutant $name: control GREEN, mutant stays GREEN (the guard is blind to it)"
        else fail "mutant $name: expected GREEN, went RED" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"; fi
      elif [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/"; fi
    }
    # addfile_t <name> <path under the package> <content> <tests> <must> <red|green>: a NEW file, control GREEN first, removed afterwards
    addfile_t() {
      local name="$1" file="$pk/$2" content="$3" tests="$4" must="$5" want="$6" c m
      c="$(pm vitest run $tests)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      mkdir -p "$(dirname "$file")"; printf '%s\n' "$content" > "$file"
      m="$(pm vitest run $tests)"; mrc=$?
      rm -f "$file"; rmdir "$pk/src/schemas/deep/er" "$pk/src/schemas/deep" 2>/dev/null || true
      [[ "$want" != green && $mrc -ne 0 ]] && grep -Eq -- "(FAIL|×).*($must)" <<<"$m" && echo "MUTATION-RED: $name"
      if [[ "$want" == green ]]; then
        [[ $mrc -eq 0 ]] && pass "mutant $name: control GREEN, the new file keeps the suite GREEN with no list edited" || fail "mutant $name: expected GREEN, went RED" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      elif [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/"; fi
    }
    # scenario <name> <tests> <must> <red|green> <n new files> [<path> <content>]... [<file> <old> <new>]...: NEW files and patches applied
    # together, control (unmutated tree) GREEN first, everything put back afterwards (a new file is moved into the scratch
    # directory, which the exit trap removes); `red` needs RED in /must/, `green` needs the mutated tree to stay GREEN
    scenario() {
      local name="$1" tests="$2" must="$3" want="$4" nn="$5" c m i j n; shift 5
      local -a nf=("${@:1:$((nn * 2))}"); shift $((nn * 2))
      local -a a=("$@")
      c="$(pm vitest run $tests)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      n=$(( ${#a[@]} / 3 ))
      for ((i = 0; i < n; i++)); do cp "$pk/${a[i*3]}" "$tmp/sc.$i"; done
      for ((i = 0; i < nn; i++)); do mkdir -p "$(dirname "$pk/${nf[i*2]}")"; printf '%s\n' "${nf[i*2+1]}" > "$pk/${nf[i*2]}"; done
      for ((i = 0; i < n; i++)); do
        if ! python3 -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if s.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, new))' "$pk/${a[i*3]}" "${a[i*3+1]}" "${a[i*3+2]}"; then
          fail "mutant $name: patch $((i + 1)) did not apply exactly once"
          for ((j = n - 1; j >= 0; j--)); do cp "$tmp/sc.$j" "$pk/${a[j*3]}"; done
          for ((j = 0; j < nn; j++)); do mv -f "$pk/${nf[j*2]}" "$tmp/gone.$j"; done; return
        fi
      done
      m="$(pm vitest run $tests)"; mrc=$?
      for ((i = n - 1; i >= 0; i--)); do cp "$tmp/sc.$i" "$pk/${a[i*3]}"; done
      [[ "$want" != green && $mrc -ne 0 ]] && grep -Eq -- "(FAIL|×).*($must)" <<<"$m" && echo "MUTATION-RED: $name"
      for ((i = 0; i < nn; i++)); do mv -f "$pk/${nf[i*2]}" "$tmp/gone.$i"; done
      if [[ "$want" == green ]]; then
        if [[ $mrc -eq 0 ]]; then pass "mutant $name: control GREEN, the layer is blind to it (stays GREEN)"
        else fail "mutant $name: expected GREEN, went RED" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"; fi
      elif [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/"; fi
    }
    # the real patches of test/controls.json, each as src/ctl-NN.ts, in ONE tsc run: the declared status must be the real one
    cat > "$tmp/ctl.py" <<'PY'
import json, re, sys
mode, pk = sys.argv[1], sys.argv[2]
ctl = json.load(open(pk + "/test/controls.json"))["controls"]
if mode == "write":
    for i, x in enumerate(ctl): open("%s/src/ctl-%02d.ts" % (pk, i), "w").write("\n".join(x["code"]) + "\n")
else:
    out = open(sys.argv[3]).read()
    errs = {int(m.group(1)) for m in re.finditer(r"^src/ctl-(\d+)\.ts\(\d+,\d+\): error TS", out, re.M)}
    other = [l for l in out.splitlines() if re.match(r"^\S+\(\d+,\d+\): error TS", l) and not l.startswith("src/ctl-")]
    bad = ["%s: declared %s, tsc %s" % (x["name"], x["tsc"], "error" if i in errs else "ok") for i, x in enumerate(ctl) if (i in errs) != (x["tsc"] == "error")]
    bad += other[:2]
    n_err = sum(x["tsc"] == "error" for x in ctl)
    print(("FAIL " + "; ".join(bad)) if bad else "ok   the %d real patches and samples typecheck as declared (%d ok, %d compile errors, in one tsc run)" % (len(ctl), len(ctl) - n_err, n_err))
PY
    python3 -I -B "$tmp/ctl.py" write "$pk"; ctl_out="$(pm tsc -p tsconfig.json)"; printf '%s\n' "$ctl_out" > "$tmp/ctl.tsc"; rm -f "$pk"/src/ctl-*.ts
    l="$(python3 -I -B "$tmp/ctl.py" check "$pk" "$tmp/ctl.tsc" 2>&1)"
    case "$l" in "ok   "*) pass "live: ${l#ok   }";; *) fail "live: controls typecheck" "$(head -c 300 <<<"$l")";; esac
    ENDP_IMP_OLD="import type { Account, PageOf } from './schemas/index.ts';"
    ENDP_FN_OLD="/** An endpoint with no content"
    REVIEWER_FN="export function getAccountCurrency(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<string>> {
  return request(config, { method: 'GET', route: '/accounts/{accountId}/currency', params: { accountId: id }, schema: CurrencyCode.toLowerCase(), signal: options.signal });
}

$ENDP_FN_OLD"
    REVIEWER_IMP="$ENDP_IMP_OLD
import { CurrencyCode } from './schemas/account.ts';"
    mutate "the reviewer's patch (getAccountCurrency, schema: CurrencyCode.toLowerCase()) is a guard finding" src/endpoints.ts "test/guard.test.ts" "every finding in src" \
      "$ENDP_IMP_OLD" "$REVIEWER_IMP" "$ENDP_FN_OLD" "$REVIEWER_FN"
    EXPECT=green mutate "the reviewer's patch: the runtime walk alone stays GREEN (an inline schema is never exported: that is why R2 and R3 exist)" src/endpoints.ts "test/schema-walk.test.ts" "every export" \
      "$ENDP_IMP_OLD" "$REVIEWER_IMP" "$ENDP_FN_OLD" "$REVIEWER_FN"
    G_R2='if (!isBinding(tok) || skip.has(k) ||'
    G_R3="const r3 = (tok: Token | undefined, text: string): void => find('schema-form', tok, text);"
    mutate_files "R2 removed alone: the reviewer's patch is still a finding (R3 sees the member form)" test/guard.test.ts "every finding in src" red \
      src/endpoints.ts "$ENDP_IMP_OLD" "$REVIEWER_IMP" src/endpoints.ts "$ENDP_FN_OLD" "$REVIEWER_FN" test/guard.test.ts "$G_R2" "if (true || skip.has(k) ||"
    mutate_files "R3 removed alone: the reviewer's patch is still a finding (R2 sees the binding used as a receiver)" test/guard.test.ts "every finding in src" red \
      src/endpoints.ts "$ENDP_IMP_OLD" "$REVIEWER_IMP" src/endpoints.ts "$ENDP_FN_OLD" "$REVIEWER_FN" test/guard.test.ts "$G_R3" "const r3 = (tok: Token | undefined, text: string): void => void [tok, text];"
    mutate_files "R2 AND R3 removed: the reviewer's patch passes the guard" "test/guard.test.ts -t every.finding.in.src" "every finding in src" green \
      src/endpoints.ts "$ENDP_IMP_OLD" "$REVIEWER_IMP" src/endpoints.ts "$ENDP_FN_OLD" "$REVIEWER_FN" test/guard.test.ts "$G_R2" "if (true || skip.has(k) ||" test/guard.test.ts "$G_R3" "const r3 = (tok: Token | undefined, text: string): void => void [tok, text];"
    mutate "R2 removed: a binding assigned, passed on or used as a receiver is no longer a finding" test/guard.test.ts "test/guard.test.ts" "R2: outside" "$G_R2" "if (true || skip.has(k) ||"
    mutate "R3 removed: a member, a call, a parameter or a local as the schema: value is no longer a finding" test/guard.test.ts "test/guard.test.ts" "R3: outside" "$G_R3" "const r3 = (tok: Token | undefined, text: string): void => void [tok, text];"
    mutate "R2: the namespace-import ban removed" test/guard.test.ts "test/guard.test.ts" "R2: outside" \
      "if (isP(t[x], '*')) find('schema-import', t[x]," "if (false) find('schema-import', t[x],"
    mutate "R2: the dynamic-import ban removed" test/guard.test.ts "test/guard.test.ts" "R2: outside" \
      "if (isP(n1, '(') && t[k + 2]?.kind === 'str' && intoSchemas(file, t[k + 2]?.raw ?? '')) find(" "if (false) find("
    mutate "R1: the value-import rule removed" test/guard.test.ts "test/guard.test.ts" "R1: outside" \
      "else if (!inSchemas && clause !== 'import type { z }') add('zod-value'" "else if (false) add('zod-value'"
    mutate "R1: the member rule (z.strictObject outside src/schemas/) removed" test/guard.test.ts "test/guard.test.ts" "R1: outside" \
      "if (member?.kind !== 'id' || !ZOD_TYPE_MEMBERS.has(member.text)) out.push(" "if (false) out.push("
    Z_PATCH_IMP="import { z } from 'zod';
$ENDP_IMP_OLD"
    Z_PATCH_FN="export function getInline(config: ClientConfig, options: CallOptions = {}): Promise<ParseResult<{ readonly id: string }>> {
  return request(config, { method: 'GET', route: '/inline', schema: z.strictObject({ id: z.string() }), signal: options.signal });
}

$ENDP_FN_OLD"
    mutate "a value import of zod and z.strictObject(...) in an endpoint is a guard finding" src/endpoints.ts "test/guard.test.ts" "every finding in src" \
      "$ENDP_IMP_OLD" "$Z_PATCH_IMP" "$ENDP_FN_OLD" "$Z_PATCH_FN"
    mutate_files "R1 loosened (a value import and z.<member> allowed in endpoints) alone: z.strictObject(...) is still a finding (R3)" test/guard.test.ts "every finding in src" red \
      src/endpoints.ts "$ENDP_IMP_OLD" "$Z_PATCH_IMP" src/endpoints.ts "$ENDP_FN_OLD" "$Z_PATCH_FN" \
      test/guard.test.ts "else if (!inSchemas && clause !== 'import type { z }') add('zod-value'" "else if (false) add('zod-value'" \
      test/guard.test.ts "if (member?.kind !== 'id' || !ZOD_TYPE_MEMBERS.has(member.text)) out.push(" "if (false) out.push("
    mutate_files "R1 loosened AND R3 removed AND the shape rule removed: schema: z.strictObject(...) in an endpoint passes the guard (R3 is the layer; the shape rule is a second one)" "test/guard.test.ts -t every.finding.in.src" "every finding in src" green \
      src/endpoints.ts "$ENDP_IMP_OLD" "$Z_PATCH_IMP" src/endpoints.ts "$ENDP_FN_OLD" "$Z_PATCH_FN" \
      test/guard.test.ts "else if (!inSchemas && clause !== 'import type { z }') add('zod-value'" "else if (false) add('zod-value'" \
      test/guard.test.ts "if (member?.kind !== 'id' || !ZOD_TYPE_MEMBERS.has(member.text)) out.push(" "if (false) out.push(" \
      test/guard.test.ts "$G_R3" "const r3 = (tok: Token | undefined, text: string): void => void [tok, text];" \
      test/guard.test.ts "  for (const u of shapes.uses) add('endpoint-shape', u.tok, u.text);" "  void shapes;"
    # the walk: discovery by directory, the unknown-export rule, the factory declaration
    mutate "walk: discovery limited to the files an index re-exports" test/schema-walk.ts "test/schema-walk.test.ts" "discovery reads the directory|listSchemaFiles lists" \
      "else if (e.name.endsWith('.ts')) out.push(key);" "else if (e.name.endsWith('.ts') && ['index.ts', 'account.ts', 'page.ts'].includes(key)) out.push(key);"
    mutate "walk: the unknown-export rule removed" test/schema-walk.ts "test/schema-walk.test.ts" "neither a schema, a declared factory" \
      "      } else problems.push(\`\${label}: an export that is neither" "      } else void (\`\${label}: an export that is neither"
    mutate "walk: an exported function need not be a declared factory" test/schema-walk.ts "test/schema-walk.test.ts" "neither a schema, a declared factory" \
      "if (!declared.has(value)) problems.push(" "if (false) problems.push("
    mutate "walk: a declared factory is not applied to its example" test/schema-walk.ts "test/schema-walk.test.ts" "declared factory is applied" \
      "check(\`\${label}[\${f.factory.name}(example)]\`, f.factory(f.example));" "void f;"
    TX_LOOSE="import { AccountSchema } from './account.ts';
export const TxSchema = AccountSchema.loose();"
    addfile_t "a new src/schemas/tx.ts (not re-exported from the index) exports a loose schema: the walk finds it by the directory" src/schemas/tx.ts "$TX_LOOSE" "test/schema-walk.test.ts" "every export of every schema file" red
    addfile_t "a new src/schemas/tx.ts exports a strict schema (no list edited)" src/schemas/tx.ts "import { z } from 'zod';
export const TxSchema = z.strictObject({ id: z.int().positive() });" "test/schema-walk.test.ts test/guard.test.ts test/schemas.test.ts" "-" green
    addfile_t "a new src/schemas/tx.ts exports a plain object" src/schemas/tx.ts "export const settings = { a: 1 };" "test/schema-walk.test.ts" "every export of every schema file" red
    addfile_t "a new src/schemas/tx.ts exports a function that is not a declared factory" src/schemas/tx.ts "export function helper(): number {
  return 1;
}" "test/schema-walk.test.ts" "every export of every schema file" red
    addfile_t "a new nested src/schemas/deep/er/tx.ts exports a loose schema" src/schemas/deep/er/tx.ts "import { AccountSchema } from '../../account.ts';
export const TxSchema = AccountSchema.loose();" "test/schema-walk.test.ts" "every export of every schema file" red
    # discovery limited to the index AND a loose tx.ts: the walk is blind to it (the unmutated discovery sees it: RED just above)
    cp "$pk/test/schema-walk.ts" "$tmp/walk.bak"; printf '%s\n' "$TX_LOOSE" > "$pk/src/schemas/tx.ts"
    python3 -I -B -c 'import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = "else if (e.name.endsWith(\x27.ts\x27)) out.push(key);"
if s.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, "else if (e.name.endsWith(\x27.ts\x27) && [\x27index.ts\x27, \x27account.ts\x27, \x27page.ts\x27].includes(key)) out.push(key);"))' "$pk/test/schema-walk.ts"
    cmp -s "$pk/test/schema-walk.ts" "$tmp/walk.bak" && fail "mutant walk limited to the re-exported files: the patch did not change the file"
    out="$(pm vitest run test/schema-walk.test.ts -t every.export.of.every.schema.file)"; rc=$?
    cp "$tmp/walk.bak" "$pk/test/schema-walk.ts"; rm -f "$pk/src/schemas/tx.ts"
    [[ $rc -eq 0 ]] && pass "mutant walk limited to the re-exported files, an unexported loose tx.ts: the walk passes it (blind), where the unmutated discovery turned RED just above" || fail "mutant walk limited to the re-exported files: expected GREEN, went RED" "$(grep -E 'FAIL|×' <<<"$out" | head -n 2 | head -c 200)"
    # ---- the fourth review: a recorded answer that is not a 200, R3 scoped to the spec literal, the helper road, strict leaves
    PIN_OLD='expect(success, `${t.fixture}: a good fixture carries a status the package accepts with a body`).toContain(f.status);'
    mutate "replay: a good fixture's status pinned to === 200 again (the shipped 201 fixture fails)" test/replay.test.ts "test/replay.test.ts" "every good fixture parses" \
      "$PIN_OLD" "expect(f.status).toBe(200);"
    mutate "replay: the list of no-content fixtures shrinks back to one" test/replay.test.ts "test/replay.test.ts" "every fixture file is either|every recorded empty answer" \
      "['account-delete.204.json', 'account-delete.205.json']" "['account-delete.204.json']"
    mutate "guard: R3 widened back to EVERY schema: token (the ordinary controls become findings)" test/guard.test.ts "test/guard.test.ts" "ordinary code that merely|every ordinary sample" \
      "    const afterDotHere = isP(t[k - 1], '.') || isP(t[k - 1], '?.');" \
      "    const afterDotHere = isP(t[k - 1], '.') || isP(t[k - 1], '?.');
    if (!forwarder && isIdent(tok, 'schema') && !afterDotHere) r3(tok, 'x');"
    mutate "guard: R3's rule that the spec of request( must be a literal removed" test/guard.test.ts "test/guard.test.ts" "must BE an object literal|every real patch" \
      "if (!isP(t[j], ',') || !isP(t[start], '{')) { r3(at, specMsg); return; }" "if (!isP(t[start], '{')) return;"
    mutate "guard: a spread inside the spec literal is no longer a finding" test/guard.test.ts "test/guard.test.ts" "inside the literal|every real patch" \
      "if (isP(p, '...')) r3(p," "if (false) r3(p,"
    mutate "guard: the member-assignment rule for schema files removed" test/guard.test.ts "test/guard.test.ts" "the same callback written INSIDE" \
      "if (inSchemas && ASSIGN_OPS.has(p) && memberBefore) add(" "if (false) add("
    mutate "guard: z.boolean removed from the zod allow-list" test/guard.test.ts "test/guard.test.ts" "every shipped form is clean" \
      "  'boolean', // flags: strict, no coercion (\"true\", 1 and null are refused)
" ""
    # the helper road (the reviewer's): a callback that writes lives OUTSIDE src/schemas/, a schema file imports it and wraps AccountSchema
    RELAX_TS="import type { z } from 'zod';

export function relax<T extends { balance: { currency: string } }>(s: z.ZodType<T>): z.ZodType<T> {
  return s.refine((a) => {
    a.balance.currency = a.balance.currency.toLowerCase();
    return true;
  });
}"
    ACC_IMP_OLD="import { z } from 'zod';
"
    ACC_IMP_NEW="import { z } from 'zod';
import { relax } from '../relax.ts';
"
    ACC_OPEN_OLD="export const AccountSchema = z.strictObject({"
    ACC_OPEN_NEW="export const AccountSchema = relax(z.strictObject({"
    ACC_CLOSE_NEW="  updatedAt: IsoTimestamp,
}));"
    G_IMPORT_OLD="!schemaImportOk(file, spec)) add('schema-import-outside'"
    G_IMPORT_NEW="false) add('schema-import-outside'"
    scenario "helper road: relax() in src/relax.ts, imported by a schema file, is a guard finding (schema-import-outside)" "test/guard.test.ts" "every finding in src" red 1 \
      src/relax.ts "$RELAX_TS" src/schemas/account.ts "$ACC_IMP_OLD" "$ACC_IMP_NEW" src/schemas/account.ts "$ACC_OPEN_OLD" "$ACC_OPEN_NEW" src/schemas/account.ts "$LOOSE_OLD" "$ACC_CLOSE_NEW"
    scenario "helper road with the schema-file import rule removed: the guard's src scan is blind to it" "test/guard.test.ts -t every.finding.in.src" "every finding in src" green 1 \
      src/relax.ts "$RELAX_TS" src/schemas/account.ts "$ACC_IMP_OLD" "$ACC_IMP_NEW" src/schemas/account.ts "$ACC_OPEN_OLD" "$ACC_OPEN_NEW" src/schemas/account.ts "$LOOSE_OLD" "$ACC_CLOSE_NEW" \
      test/guard.test.ts "$G_IMPORT_OLD" "$G_IMPORT_NEW"
    scenario "helper road with the import rule removed: the replay's output-equals-input test is still RED (the second layer)" "test/replay.test.ts" "the schema never transforms" red 1 \
      src/relax.ts "$RELAX_TS" src/schemas/account.ts "$ACC_IMP_OLD" "$ACC_IMP_NEW" src/schemas/account.ts "$ACC_OPEN_OLD" "$ACC_OPEN_NEW" src/schemas/account.ts "$LOOSE_OLD" "$ACC_CLOSE_NEW" \
      test/guard.test.ts "$G_IMPORT_OLD" "$G_IMPORT_NEW"
    XFORM_OLD="if (!isDeepEqual(r.data, pristine) || JSON.stringify(r.data) !== JSON.stringify(pristine)) out.push("
    scenario "helper road with the output-equals-input check removed from the replay test: blind (the check is what bites)" "test/replay.test.ts -t the.schema.never.transforms" "the schema never transforms" green 1 \
      src/relax.ts "$RELAX_TS" src/schemas/account.ts "$ACC_IMP_OLD" "$ACC_IMP_NEW" src/schemas/account.ts "$ACC_OPEN_OLD" "$ACC_OPEN_NEW" src/schemas/account.ts "$LOOSE_OLD" "$ACC_CLOSE_NEW" \
      test/replay.test.ts "$XFORM_OLD" "if (false) out.push("
    mutate "replay: the output-equals-input check removed (its own control of a rewriting schema goes RED)" test/replay.test.ts "test/replay.test.ts" "a schema that rewrites a value on the way out" \
      "$XFORM_OLD" "if (false) out.push("
    # a relaxed sibling exported from the barrel with no TARGETS row
    LEDGER_TS="import { z } from 'zod';
export const LedgerSchema = z.strictObject({ id: z.int().positive() });"
    LEDGER_IDX_OLD="export { AccountSchema } from './account.ts';"
    LEDGER_IDX_NEW="export { AccountSchema } from './account.ts';
export { LedgerSchema } from './ledger.ts';"
    COV_OLD="if (isSchema(value) && !targets.some((t) => t.schema === value)) missing.push("
    scenario "a barrel schema export with no TARGETS row fails the coverage check" "test/replay.test.ts" "schemas barrel exports" red 1 \
      src/schemas/ledger.ts "$LEDGER_TS" src/schemas/index.ts "$LEDGER_IDX_OLD" "$LEDGER_IDX_NEW"
    scenario "the same export with the TARGETS-coverage check removed: blind" "test/replay.test.ts -t schemas.barrel.exports" "schemas barrel exports" green 1 \
      src/schemas/ledger.ts "$LEDGER_TS" src/schemas/index.ts "$LEDGER_IDX_OLD" "$LEDGER_IDX_NEW" test/replay.test.ts "$COV_OLD" "if (false) missing.push("
    mutate "replay: the TARGETS-coverage check removed (its own control of an uncovered export goes RED)" test/replay.test.ts "test/replay.test.ts" "an exported schema no target uses" \
      "$COV_OLD" "if (false) missing.push("
    # a stale ALLOWED entry
    ALLOWED_OLD="reason: 'the last page has no cursor: the one nullable field of the envelope' },
"
    scenario "a stale ALLOWED entry (a path no schema has) is a walk failure naming it" "test/schema-walk.test.ts" "a stale ALLOWED entry" red 0 \
      test/schema-walk.test.ts "$ALLOWED_OLD" "$ALLOWED_OLD  { path: '\$.gone', kind: 'nullable', reason: 'a field that was renamed' },
"
    mutate "walk: the stale-ALLOWED check removed (its own control of a stale entry goes RED)" test/schema-walk.ts "test/schema-walk.test.ts" "a stale ALLOWED entry" \
      ".filter((a) => !used.includes(a.path))" ".filter(() => false)"
    mutate "walk: a nullable that is used no longer counts as used (the shipped list looks stale)" test/schema-walk.ts "test/schema-walk.test.ts" "a stale ALLOWED entry|every walked ALLOWED path" \
      "    used?.add(path);
" ""
    # a no-op refinement on a shipped schema must NOT break an unrelated control (the controls build their own variants)
    EXPECT=green mutate "a no-op superRefine on the shipped AccountSchema leaves the walk's controls and every other test GREEN" src/schemas/account.ts "test/schema-walk.test.ts test/schemas.test.ts test/replay.test.ts test/guard.test.ts" "-" \
      "$LOOSE_OLD" "  updatedAt: IsoTimestamp,
}).superRefine(() => undefined);"
    # the strict leaves: the replay generator flips a boolean and an enum, and the walk checks them
    mutate "replay: a boolean is no longer flipped to a string / 0 / null (the generated variants are counted)" test/support/variants.ts "test/replay.test.ts" "type-flip" \
      "typeof v === 'boolean' ? [\`\${v}\`, 0, null] : " ""
    mutate "replay: an enum is no longer given a value outside its set" test/support/variants.ts "test/replay.test.ts" "type-flip" \
      "    if (closed === 'enum') flips.push('not-a-member-of-the-set');
" ""
    mutate "walk: a coercing boolean is no longer a problem" test/schema-walk.ts "test/schema-walk.test.ts" "STRICT leaves" \
      "    if (def.coerce === true) here(" "    if (false) here("
    mutate "walk: a literal of null is no longer a problem" test/schema-walk.ts "test/schema-walk.test.ts" "STRICT leaves" \
      "!def.values.every(isPrimitiveLiteral)" "false"
    mutate "walk: an enum of non-strings is no longer a problem" test/schema-walk.ts "test/schema-walk.test.ts" "STRICT leaves" \
      "!Object.values(def.entries).every((v) => typeof v === 'string')" "false"
    # ---- the fifth review: an ENDPOINT test that does not read the source, two text holes, the path grammar, the leaf-kind proof
    # the reviewer's src/reports.ts: AccountSchema through the package's OWN barrel, request<typeof AccountSchema>(...), .loose(), exported
    IFS= read -r -d '' REP_TS <<'EOF' || true
import { AccountSchema } from './index.ts';
import { request } from './request.ts';
import type { ClientConfig } from './request.ts';

export function getReport(config: ClientConfig, id: number) {
  return request<typeof AccountSchema>(config, { method: 'GET', route: '/accounts/{accountId}/report', params: { accountId: id }, schema: AccountSchema.loose() });
}
EOF
    REP_PARTIAL_TS="${REP_TS//AccountSchema.loose()/AccountSchema.partial()}"
    IFS= read -r -d '' REP_COERCE_TS <<'EOF' || true
import { z } from 'zod';
import { request } from './request.ts';
import type { ClientConfig } from './request.ts';

const Coerced = z.strictObject({ id: z.coerce.number(), displayName: z.string(), balance: z.strictObject({ amount: z.string(), currency: z.string() }), updatedAt: z.string() });

export function getReport(config: ClientConfig, id: number) {
  return request(config, { method: 'GET', route: '/accounts/{accountId}/report', params: { accountId: id }, schema: Coerced });
}
EOF
    REP_IDX_OLD="export { describeError } from './errors.ts';"
    REP_IDX_NEW="export { describeError } from './errors.ts';
export { getReport } from './reports.ts';"
    IFS= read -r -d '' ROW_ANCHOR <<'EOF' || true
  { name: 'deleteAccount', args: (c, o) => [c, 43, o], fixture: 'account-delete.205.json', method: 'DELETE', url: `${BASE}/accounts/43`, noContent: true },
EOF
    IFS= read -r -d '' ROW_NEW <<'EOF' || true
  { name: 'deleteAccount', args: (c, o) => [c, 43, o], fixture: 'account-delete.205.json', method: 'DELETE', url: `${BASE}/accounts/43`, noContent: true },
  { name: 'getReport', args: (c, o) => [c, 4821, o], fixture: 'account-get.200.json', method: 'GET', url: `${BASE}/accounts/4821/report`, schema: pkg.AccountSchema },
EOF
    IFS= read -r -d '' UK_OLD <<'EOF' || true
      for (const v of variants) {
        const label = `${labelOf(row)} extra key at ${v.at}`;
EOF
    IFS= read -r -d '' UK_NEW <<'EOF' || true
      for (const v of variants.slice(0, 0)) {
        const label = `${labelOf(row)} extra key at ${v.at}`;
EOF
    # Layer 1: the endpoint test. The reviewer's patch with no row: the coverage check is RED; with a row: the unknown-key cases are RED
    scenario "endpoints: the reviewer's src/reports.ts (a new exported function, no row) fails the coverage check" "test/endpoints.test.ts" "every exported function is a row" red 1 \
      src/reports.ts "$REP_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW"
    scenario "endpoints: the reviewer's patch WITH its row: the unknown-key case is RED (AccountSchema.loose() accepts the extra key)" "test/endpoints.test.ts" "an unknown key at every object level" red 1 \
      src/reports.ts "$REP_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" test/endpoints.test.ts "$ROW_ANCHOR" "$ROW_NEW"
    scenario "endpoints: the same with .partial(): the removed-field case is RED" "test/endpoints.test.ts" "each field removed" red 1 \
      src/reports.ts "$REP_PARTIAL_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" test/endpoints.test.ts "$ROW_ANCHOR" "$ROW_NEW"
    scenario "endpoints: an inline schema with z.coerce.number() for the id (a value import of zod): the type-flip case is RED" "test/endpoints.test.ts" "type-flipped" red 1 \
      src/reports.ts "$REP_COERCE_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" test/endpoints.test.ts "$ROW_ANCHOR" "$ROW_NEW"
    # THE LAYER THAT PROTECTS: the reviewer's patch and its row, with the unknown-key cases removed from the endpoint test, passes it
    scenario "endpoints: the reviewer's patch with the unknown-key cases removed from the endpoint test passes it (those cases are what bite)" "test/endpoints.test.ts -t an.unknown.key.at.every.object.level" "-" green 1 \
      src/reports.ts "$REP_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" test/endpoints.test.ts "$ROW_ANCHOR" "$ROW_NEW" test/endpoints.test.ts "$UK_OLD" "$UK_NEW"
    scenario "the reviewer's patch is also a guard finding (self-barrel-import and the schema form), whatever the endpoint test says" "test/guard.test.ts" "every finding in src" red 1 \
      src/reports.ts "$REP_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW"
    mutate "endpoints: the coverage check removed (its own control of a new exported function goes RED)" test/endpoints.test.ts "test/endpoints.test.ts" "a new exported function with no row is named" \
      "for (const name of fnNames) if (!notEndpoints.has(name) && !rows.some((r) => r.name === name)) out.push(" "for (const name of fnNames) if (false) out.push("
    mutate "endpoints: a row pointing at the wrong URL fails (a row cannot name the wrong request silently)" test/endpoints.test.ts "test/endpoints.test.ts" "the good fixture: ok, a value that STRICT-EQUALS|the method and URL a row says" \
      'method: '"'GET'"', url: `${BASE}/accounts/4821`, schema: pkg.AccountSchema },' 'method: '"'GET'"', url: `${BASE}/accounts/4822`, schema: pkg.AccountSchema },'
    # ---- the sixth review: a family of the endpoint test, each shown to BITE: a bad endpoint is RED in the family's own test with
    # the unmutated test, and GREEN when ONLY that family is emptied (or, where a pin guards the family, the emptied family is RED)
    ET="test/endpoints.test.ts"
    GA_OLD="export function getAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  return request(config, { method: 'GET', route: '/accounts/{accountId}', params: { accountId: id }, schema: AccountSchema, signal: options.signal });
}"
    GA_UPPER="export async function getAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  const r = await request(config, { method: 'GET', route: '/accounts/{accountId}', params: { accountId: id }, schema: AccountSchema, signal: options.signal });
  return r.ok ? { ok: true, value: { ...r.value, displayName: r.value.displayName.toUpperCase() } } : r;
}"
    GA_REORDER="export async function getAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  const r = await request(config, { method: 'GET', route: '/accounts/{accountId}', params: { accountId: id }, schema: AccountSchema, signal: options.signal });
  return r.ok ? { ok: true, value: { updatedAt: r.value.updatedAt, balance: r.value.balance, displayName: r.value.displayName, id: r.value.id } } : r;
}"
    LIST_OLD="  return request(config, { method: 'GET', route: '/accounts', query: { limit: query.limit, cursor: query.cursor }, schema: AccountPageSchema, signal: options.signal });"
    LIST_FN_OLD="export function listAccounts("
    LIST_FN_NEW="export async function listAccounts("
    LIST_BLANK="  const r = await request(config, { method: 'GET', route: '/accounts', query: { limit: query.limit, cursor: query.cursor }, schema: AccountPageSchema, signal: options.signal });
  return r.ok ? { ok: true, value: { ...r.value, page: { ...r.value.page, nextCursor: r.value.page.nextCursor ?? '' } } } : r;"
    LIST_EMPTYPAGE="  const r = await request(config, { method: 'GET', route: '/accounts', query: { limit: query.limit, cursor: query.cursor }, schema: AccountPageSchema, signal: options.signal });
  return r.ok ? r : { ok: true, value: { items: [], page: { limit: query.limit, total: 0, nextCursor: null } } };"
    DEL_OLD="  return request(config, { method: 'DELETE', route: '/accounts/{accountId}', params: { accountId: id }, expect: 'no-content', signal: options.signal });"
    DEL_FN_OLD="export function deleteAccount("
    DEL_FN_NEW="export async function deleteAccount("
    DEL_LENIENT="  const r = await request(config, { method: 'DELETE', route: '/accounts/{accountId}', params: { accountId: id }, expect: 'no-content', signal: options.signal });
  return !r.ok && r.error.kind === 'body' && r.error.reason === 'unexpected-body' ? { ok: true, value: undefined } : r;"
    REN_OLD="  return request(config, { method: 'PATCH', route: '/accounts/{accountId}', params: { accountId: id }, body: { displayName }, schema: AccountSchema, signal: options.signal });"
    REN_FN_OLD="export function renameAccount("
    REN_FN_NEW="export async function renameAccount("
    REN_TRIM="  const r = await request(config, { method: 'PATCH', route: '/accounts/{accountId}', params: { accountId: id }, body: { displayName }, schema: AccountSchema, signal: options.signal });
  return r.ok ? { ok: true, value: { ...r.value, displayName: r.value.displayName.trim() } } : r;"
    SAME_OLD='    expect(res.value, label).toStrictEqual(body);
    expect(JSON.stringify(res.value), `${label}: key order`).toBe(JSON.stringify(body));'
    KEYORD_OLD='    expect(JSON.stringify(res.value), `${label}: key order`).toBe(JSON.stringify(body));'
    NULLCMP_OLD='            expect(res.value, `${label}: the null must come back as null, not a blank or a default`).toStrictEqual(v.body);
            expect(JSON.stringify(res.value), `${label}: key order`).toBe(JSON.stringify(v.body));'
    RM_OLD='      for (const v of variants) {
        const label = `${labelOf(row)} remove ${v.at}`;'
    RM_NEW='      for (const v of variants.slice(0, 0)) {
        const label = `${labelOf(row)} remove ${v.at}`;'
    FLIP_OLD='      for (const v of variants) {
        const label = `${labelOf(row)} flip ${v.at} -> ${JSON.stringify(v.flip)}`;'
    FLIP_NEW='      for (const v of variants.slice(0, 0)) {
        const label = `${labelOf(row)} flip ${v.at} -> ${JSON.stringify(v.flip)}`;'
    TABLE_OLD="    ...[401, 403, 404, 429, 500].map("
    TABLE_NEW="    ...[].map("
    NC1_OLD="for (const text of ['{}', 'null', 'x', ' ']) {"
    NC1_NEW="for (const text of []) {"
    NC2_OLD="for (const status of [200, 201, 202]) {
        for (const text of ['', '{\"deleted\":true}'])"
    NC2_NEW="for (const status of []) {
        for (const text of ['', '{\"deleted\":true}'])"
    IDX_ACC="export { describeError } from './errors.ts';
export const accounts = { sub: () => 1 };"
    TIDY_TS="export function tidy(x: number): number { return x + 1; }"
    # F1 strict-equal: an endpoint that upper-cases a field is RED; with the strict-equal and key-order checks removed it is GREEN
    scenario "endpoints F1: an endpoint that upper-cases displayName is RED in the good-answer test (toStrictEqual)" "$ET -t each.row,.the.good.fixture|every.other.fixture" "STRICT-EQUALS|every other fixture" red 0 \
      src/endpoints.ts "$GA_OLD" "$GA_UPPER"
    scenario "endpoints F1: the same with the strict-equal checks removed (good answer, other fixtures, null flips) is GREEN: that check is what bites" "$ET -t each.row,.the.good.fixture|every.other.fixture" "-" green 0 \
      src/endpoints.ts "$GA_OLD" "$GA_UPPER" $ET "$SAME_OLD" ""
    # F2 key order: the same keys in another order are RED with the check, GREEN without it
    scenario "endpoints F2: an endpoint that rebuilds the account with its keys in another order is RED (key order)" "$ET -t each.row,.the.good.fixture" "STRICT-EQUALS" red 0 \
      src/endpoints.ts "$GA_OLD" "$GA_REORDER"
    scenario "endpoints F2: the same with the key-order check removed is GREEN" "$ET -t each.row,.the.good.fixture" "-" green 0 \
      src/endpoints.ts "$GA_OLD" "$GA_REORDER" $ET "$KEYORD_OLD" ""
    # F4 removed-field family: .partial() accepts a removed field: RED; family emptied: GREEN
    scenario "endpoints F4: the reviewer's .partial() endpoint with its row is RED in the removed-field case" "$ET -t each.field.removed" "each field removed" red 1 \
      src/reports.ts "$REP_PARTIAL_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" $ET "$ROW_ANCHOR" "$ROW_NEW"
    scenario "endpoints F4: the same with the removed-field family emptied is GREEN" "$ET -t each.field.removed" "-" green 1 \
      src/reports.ts "$REP_PARTIAL_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" $ET "$ROW_ANCHOR" "$ROW_NEW" $ET "$RM_OLD" "$RM_NEW"
    # F5 flip family: z.coerce.number() accepts a number flipped to its text: RED; family emptied: GREEN
    scenario "endpoints F5: the coercing endpoint with its row is RED in the type-flip case" "$ET -t type-flipped" "type-flipped" red 1 \
      src/reports.ts "$REP_COERCE_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" $ET "$ROW_ANCHOR" "$ROW_NEW"
    scenario "endpoints F5: the same with the flip family emptied is GREEN" "$ET -t type-flipped" "-" green 1 \
      src/reports.ts "$REP_COERCE_TS" src/index.ts "$REP_IDX_OLD" "$REP_IDX_NEW" $ET "$ROW_ANCHOR" "$ROW_NEW" $ET "$FLIP_OLD" "$FLIP_NEW"
    # F6 the error table: a list endpoint that turns a failure into an empty page is RED; the table emptied is RED too (its pin and count)
    scenario "endpoints F6: a list endpoint that turns a network error or a 403 into an empty page is RED in the error table" "$ET -t the.error.table" "error table" red 0 \
      src/endpoints.ts "$LIST_OLD" "$LIST_EMPTYPAGE" src/endpoints.ts "$LIST_FN_OLD" "$LIST_FN_NEW"
    mutate "endpoints F6: the error table emptied (the 401 / 403 / 404 / 429 / 500 statuses removed): its own pin and count go RED" $ET "$ET -t the.error.table" "error table" "$TABLE_OLD" "$TABLE_NEW"
    # F7 the nullable VALUE comparison: nextCursor ?? '' is RED; with the comparison removed it is GREEN
    scenario "endpoints F7: a list endpoint that returns nextCursor ?? '' is RED in the flip case (the null must come back as null)" "$ET -t type-flipped" "type-flipped" red 0 \
      src/endpoints.ts "$LIST_OLD" "$LIST_BLANK" src/endpoints.ts "$LIST_FN_OLD" "$LIST_FN_NEW"
    scenario "endpoints F7: the same with the nullable-value comparison removed is GREEN" "$ET -t type-flipped" "-" green 0 \
      src/endpoints.ts "$LIST_OLD" "$LIST_BLANK" src/endpoints.ts "$LIST_FN_OLD" "$LIST_FN_NEW" $ET "$NULLCMP_OLD" ""
    # F8 the no-content block: an endpoint that takes an unexpected body for a success is RED; the block emptied is GREEN
    scenario "endpoints F8: a DELETE endpoint that maps unexpected-body to ok is RED in the no-content block" "$ET -t a.no-content.endpoint" "no-content endpoint" red 0 \
      src/endpoints.ts "$DEL_OLD" "$DEL_LENIENT" src/endpoints.ts "$DEL_FN_OLD" "$DEL_FN_NEW"
    scenario "endpoints F8: the same with the no-content block emptied is GREEN" "$ET -t a.no-content.endpoint" "-" green 0 \
      src/endpoints.ts "$DEL_OLD" "$DEL_LENIENT" src/endpoints.ts "$DEL_FN_OLD" "$DEL_FN_NEW" $ET "$NC1_OLD" "$NC1_NEW" $ET "$NC2_OLD" "$NC2_NEW"
    # F9 NOT_ENDPOINTS pin and proof: a harmless new entry is RED on the pin and GREEN with the pin removed; a fetching one is RED on the proof
    scenario "endpoints F9: a new NOT_ENDPOINTS entry (a pure function tidy) is RED on the pinned list" "$ET -t NOT_ENDPOINTS.is.PINNED" "is PINNED" red 1 \
      src/tidy.ts "$TIDY_TS" src/index.ts "$REP_IDX_OLD" "export { describeError } from './errors.ts';
export { tidy } from './tidy.ts';" $ET "  ['pageOf', {" "  ['tidy', { reason: 'adds one', args: () => [1] }],
  ['pageOf', {"
    scenario "endpoints F9: the same with the NOT_ENDPOINTS pin removed is GREEN" "$ET -t NOT_ENDPOINTS.is.PINNED" "-" green 1 \
      src/tidy.ts "$TIDY_TS" src/index.ts "$REP_IDX_OLD" "export { describeError } from './errors.ts';
export { tidy } from './tidy.ts';" $ET "  ['pageOf', {" "  ['tidy', { reason: 'adds one', args: () => [1] }],
  ['pageOf', {" $ET "    expect([...NOT_ENDPOINTS.keys()].sort(), pins).toEqual([...PINNED_NOT_ENDPOINTS]);" ""
    scenario "endpoints F9: a listed helper that calls request (and so fetch) is RED on the proof" "$ET -t every.NOT_ENDPOINTS.entry.is.PROVEN" "is PROVEN" red 1 \
      src/helper.ts "import { AccountSchema } from './schemas/index.ts';
import { request } from './request.ts';
import type { ClientConfig } from './request.ts';
export function helper(config: ClientConfig) { return request(config, { method: 'GET', route: '/h', schema: AccountSchema }); }" src/index.ts "$REP_IDX_OLD" "export { describeError } from './errors.ts';
export { helper } from './helper.ts';" $ET "  ['pageOf', {" "  ['helper', { reason: 'a helper', args: (c) => [c] }],
  ['pageOf', {"
    mutate "endpoints F9: the NOT_ENDPOINTS proof removed (the entries are no longer called): its control of a fetching entry goes RED" $ET "$ET -t control:.an.entry.that.fetches" "an entry that fetches" \
      "      try { await Reflect.apply(fn, undefined, e.args(config)); }" "      try { void e.args(config); }"
    # F10 the index surface and the exports map: an exported object is RED, and green with the pin removed; a sub-path export likewise
    scenario "endpoints F10: an object exported from src/index.ts is RED (nothing callable hides in a value)" "$ET -t src/index.ts.exports.no.object" "exports no object" red 0 \
      src/index.ts "$REP_IDX_OLD" "$IDX_ACC"
    scenario "endpoints F10: the same with the exports pin removed is GREEN" "$ET -t src/index.ts.exports.no.object" "-" green 0 \
      src/index.ts "$REP_IDX_OLD" "$IDX_ACC" $ET "    else if (!pinned.includes(name)) out.push(" "    else if (false) out.push("
    scenario "endpoints F10: a sub-path in the package.json exports map is RED" "$ET -t exports.map" "exports map" red 0 \
      package.json '".": "./src/index.ts"' '".": "./src/index.ts", "./endpoints": "./src/endpoints.ts"'
    scenario "endpoints F10: the same with the exports-map pin removed is GREEN" "$ET -t exports.map" "-" green 0 \
      package.json '".": "./src/index.ts"' '".": "./src/index.ts", "./endpoints": "./src/endpoints.ts"' $ET "    expect(isObj(manifest as Json) ? (manifest as { exports?: unknown }).exports : undefined).toEqual({ '.': './src/index.ts' });" ""
    # B2 the row-schema binding: an endpoint that hands request a schema other than its row's is RED on identity
    scenario "endpoints B2: getAccount handing request AccountSchema.loose() (not the row's schema object) is RED on the identity check" "$ET -t the.schema.the.function.hands" "hands to .request. IS the row" red 0 \
      src/endpoints.ts "$GA_OLD" "${GA_OLD//schema: AccountSchema,/schema: AccountSchema.loose(),}"
    # F11 the shape rule: the reviewer's (a), (c), (d). Each is RED in the guard; with the rule removed the guard is blind, and (d) is
    # GREEN in the endpoint test as well (the fixture has no whitespace to trim)
    # BOTH layers of the source rules removed: the shape rule and `src-content` (what a source file may contain), the two lines of scan()
    SHAPE_OLD="  for (const u of shapes.uses) add('endpoint-shape', u.tok, u.text);"$'\n'"  for (const u of srcContentUses(file, t, endpoints ?? new Set(shapes.endpoints.map((e) => e.name)), shapes.endpoints)) add('src-content', u.tok, u.text);"
    SHAPE_NEW="  void shapes; void endpoints;"
    ACC_OBJ="export const accounts = { async get(config: ClientConfig) { const r = await request(config, { method: 'GET', route: '/accounts/{accountId}', params: { accountId: 1 }, schema: AccountSchema }); return r.ok ? r : { ok: true, value: null }; } };

/** An endpoint with no content"
    scenario "guard F11 (a): an endpoint inside an exported object is a finding (endpoint-shape)" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/endpoints.ts "$ENDP_FN_OLD" "$ACC_OBJ"
    scenario "guard F11 (a): the same, exported from the index, is RED in the endpoint test too (an object export)" "$ET -t src/index.ts.exports.no.object" "exports no object" red 0 \
      src/endpoints.ts "$ENDP_FN_OLD" "$ACC_OBJ" src/index.ts "export { deleteAccount, getAccount, listAccounts, renameAccount } from './endpoints.ts';" "export { accounts, deleteAccount, getAccount, listAccounts, renameAccount } from './endpoints.ts';"
    scenario "guard F11 (c): a list endpoint that returns nextCursor ?? '' is a finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/endpoints.ts "$LIST_OLD" "$LIST_BLANK" src/endpoints.ts "$LIST_FN_OLD" "$LIST_FN_NEW"
    scenario "guard F11 (c): the same with the shape rule removed: the guard is blind" "test/guard.test.ts -t every.finding.in.src" "-" green 0 \
      src/endpoints.ts "$LIST_OLD" "$LIST_BLANK" src/endpoints.ts "$LIST_FN_OLD" "$LIST_FN_NEW" test/guard.test.ts "$SHAPE_OLD" "$SHAPE_NEW"
    scenario "guard F11 (d): a displayName.trim() after the parse is a finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/endpoints.ts "$REN_OLD" "$REN_TRIM" src/endpoints.ts "$REN_FN_OLD" "$REN_FN_NEW"
    scenario "guard F11 (d): the same is RED in the endpoint test too, in the pass-through probe (no fixture shows whitespace; the probe serves a marker with spaces, mixed case and a non-ASCII character)" "$ET" "each string leaf" red 0 \
      src/endpoints.ts "$REN_OLD" "$REN_TRIM" src/endpoints.ts "$REN_FN_OLD" "$REN_FN_NEW"
    scenario "guard F11 (d): with the shape rule removed the guard is blind to it as well" "test/guard.test.ts -t every.finding.in.src" "-" green 0 \
      src/endpoints.ts "$REN_OLD" "$REN_TRIM" src/endpoints.ts "$REN_FN_OLD" "$REN_FN_NEW" test/guard.test.ts "$SHAPE_OLD" "$SHAPE_NEW"
    mutate "guard F11: the shape rule removed (its own samples of (a), (c), (d) go RED)" test/guard.test.ts "test/guard.test.ts" "the reviewer's four functions|await, .then" "$SHAPE_OLD" "$SHAPE_NEW"
    # ---- the seventh review: what src/ may contain, routes as constants, the union of fixtures, optional keys, the pass-through probe
    # The reviewer's one-hop wrapper: getAccount becomes a function that calls ANOTHER endpoint and trims what comes back.
    HOP_RENAME="export function getAccountBase(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  return request(config, { method: 'GET', route: '/accounts/{accountId}', params: { accountId: id }, schema: AccountSchema, signal: options.signal });
}"
    HOP_THEN="${HOP_RENAME}

export function getAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  return getAccountBase(config, id, options).then((r) => (r.ok ? { ok: true, value: { ...r.value, displayName: r.value.displayName.trim() } } : r));
}"
    HOP_ASYNC="${HOP_RENAME}

export async function getAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  const r = await getAccountBase(config, id, options);
  return r.ok ? { ok: true, value: { ...r.value, displayName: r.value.displayName.trim() } } : r;
}"
    scenario "src-content: a one-hop wrapper that calls another endpoint and trims the result (.then) is a guard finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/endpoints.ts "$GA_OLD" "$HOP_THEN"
    scenario "src-content: the same wrapper written with async / await is a guard finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/endpoints.ts "$GA_OLD" "$HOP_ASYNC"
    scenario "src-content: the wrapper with the shape rule AND src-content removed: the guard is blind" "test/guard.test.ts -t every.finding.in.src" "-" green 0 \
      src/endpoints.ts "$GA_OLD" "$HOP_THEN" test/guard.test.ts "$SHAPE_OLD" "$SHAPE_NEW"
    scenario "src-content: the same wrapper, guard off, is RED in the endpoint test's pass-through probe (no fixture shows whitespace)" "$ET" "each string leaf" red 0 \
      src/endpoints.ts "$GA_OLD" "$HOP_THEN"
    scenario "src-content: a function written in src/index.ts is a guard finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/index.ts "$REP_IDX_OLD" "${REP_IDX_OLD}
export function stamp(n: number): number { return n + 1; }"
    mutate "src-content: index.ts is no longer read (its own sample goes RED)" test/guard.test.ts "test/guard.test.ts" "the same wrapper written in src/index.ts" \
      "  if (file === 'index.ts') {
    let k = 0;" "  if (file === 'index.ts') { return out;
    let k = 0;"
    # the ninth review: the endpoint-REFERENCE branch of src-content is anchored on the import (an ordinary word is never a finding)
    REF_OLD="if (bound.has(tok.text) && !isIdent(t[k - 1], 'typeof'))"
    REF_NEW="if (false)"
    OWN_OLD="else if (own.some((e) => e.name === tok.text) && !decl.has(k) && !isIdent(t[k - 1], 'function') && callOpen(t, k) >= 0)"
    REF_ALL="if (endpoints.has(tok.text) && !decl.has(k))"
    REEXPORT_TS="import { getAccount } from './endpoints.ts';
import type { ClientConfig } from './request.ts';

export const fetchAccount = (config: ClientConfig, id: number) => {
  return getAccount(config, id);
};"
    scenario "src-content: a wrapper that only imports an endpoint and calls it (no .then, no await) is a guard finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 1 \
      src/reexport.ts "$REEXPORT_TS"
    scenario "src-content: the same wrapper with the reference branch removed: the guard is blind to it (no .then, no await)" "test/guard.test.ts -t every.finding.in.src" "-" green 1 \
      src/reexport.ts "$REEXPORT_TS" test/guard.test.ts "$REF_OLD" "$REF_NEW"
    mutate "src-content: the import-anchored reference branch removed (its own wrapper sample goes RED)" test/guard.test.ts "test/guard.test.ts" "one-hop wrapper that imports an endpoint" \
      "$REF_OLD" "$REF_NEW"
    mutate "src-content: the same-file call branch removed (its own sample goes RED)" test/guard.test.ts "test/guard.test.ts" "declared in the file may not be called" \
      "$OWN_OLD" "else if (false)"
    mutate "src-content: the branch widened back to every identifier named like an endpoint (the over-blocked forms and the eleven names go RED)" test/guard.test.ts "test/guard.test.ts" "over-blocked forms are clean|makes no finding in the shipped src files" \
      "$REF_OLD" "$REF_ALL"
    # request.ts and parse.ts: the pinned export lists
    scenario "export-pin: a new exported function written in src/request.ts is a guard finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/request.ts "export function request(config: ClientConfig, spec: NoContentSpec): Promise<ParseResult<undefined>>;" "export function tidy(n: number): number { return n + 1; }
export function request(config: ClientConfig, spec: NoContentSpec): Promise<ParseResult<undefined>>;"
    mutate "export-pin: the pinned list of request.ts grows silently (the stale-pin test goes RED)" test/guard.test.ts "test/guard.test.ts" "the pins are the names the shipped files export" \
      "'request.ts': ['ClientConfig'," "'request.ts': ['Tidy', 'ClientConfig',"
    mutate "export-pin: the rule is removed (its own samples go RED)" test/guard.test.ts "test/guard.test.ts" "may export only the names they export today" \
      "  if (pin === undefined) return [];" "  return [];"
    # the pass-through probe: the ladder of markers and the bounded integers
    mutate "pass-through probe: the ladder is cut back to the first marker (a string bounded under it is skipped again)" test/endpoints.test.ts "$ET" "string bounded under the marker" \
      "chosen = MARKERS.find(accepts);" "chosen = [MARKER].find(accepts);"
    mutate "pass-through probe: no search for a bounded integer (the control of a bounded count goes RED)" test/endpoints.test.ts "$ET" "string bounded under the marker" \
      "if (chosen === undefined && Number.isSafeInteger(v)) {" "if (false) {"
    # showsProblems is the UNION of the fixtures; a per-fixture check is RED on the nullable-object / empty-array pair
    mutate "showsProblems: the union of fixtures turned back into a per-fixture check (the nullable-object / empty-array pair goes RED)" test/support/targets.ts "test/replay.test.ts test/endpoints.test.ts" "a nullable nested object and an array|show it whole TOGETHER|show it whole|each row" \
      "  if (own.length === 0) return ['no target has this schema'];" "  if (own.length === 0) return ['no target has this schema'];
  if (own.length > 1) return own.flatMap((t) => showsProblems(schema, [t]));"
    # coverageOfVariants: a path SHOWN by a fixture whose generator gave it no variant (the count stays right: another path is doubled)
    COV_GEN_OLD="  return nodes(body).filter((n) => typeof n.path[n.path.length - 1] === 'string').map((n) => ({ path: n.path, at: fmt(n.path), body: replaceAt(body, n.path, () => undefined) }));"
    COV_GEN_NEW="  return nodes(body).filter((n) => typeof n.path[n.path.length - 1] === 'string').map((n) => (gram(n.path) === '\$.lines[].sku' ? (nodes(body).find((m) => gram(m.path) === '\$.lines[].qty') ?? n) : n)).map((n) => ({ path: n.path, at: fmt(n.path), body: replaceAt(body, n.path, () => undefined) }));"
    COV_A_OLD="    expect(coverageOfVariants(both, removedVariants, (x) => x.field, 'removed')).toEqual([]);"
    COV_B_OLD="    expect(coverageOfVariants(TARGETS, removedVariants, (x) => x.field, 'removed')).toEqual([]);"
    scenario "coverageOfVariants: a generator that doubles one path and skips another (same count) is RED in the coverage check alone" "test/replay.test.ts" "each field removed" red 0 \
      test/support/variants.ts "$COV_GEN_OLD" "$COV_GEN_NEW"
    scenario "coverageOfVariants: the same generator with the two coverage checks removed is GREEN (nothing else sees it: showsProblems reads the fixtures, the count is unchanged)" "test/replay.test.ts" "-" green 0 \
      test/support/variants.ts "$COV_GEN_OLD" "$COV_GEN_NEW" test/replay.test.ts "$COV_A_OLD" "" test/replay.test.ts "$COV_B_OLD" ""
    mutate "pass-through probe: it replaces no leaf (a probe that changes nothing is RED on its own count)" test/endpoints.test.ts "$ET" "each string leaf|control: the probe changes" \
      "chosen = MARKERS.find(accepts);" "chosen = undefined;"
    # routes are constants
    scenario "route-literal: a template route (no params) is a guard finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/endpoints.ts "$GA_OLD" "export function getAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  return request(config, { method: 'GET', route: \`/accounts/\${id}\`, schema: AccountSchema, signal: options.signal });
}"
    scenario "route-literal: a placeholder with no params key is a guard finding" "test/guard.test.ts -t every.finding.in.src" "every finding in src" red 0 \
      src/endpoints.ts "$GA_OLD" "${GA_OLD//accountId: id/other: id}"
    mutate "url: a path parameter is no longer percent-encoded" src/url.ts "test/request.test.ts" "route is a constant|never changes the path structure|exact encoded" \
      "const encoded = encodeURIComponent(text);" "const encoded = text;"
    mutate "guard: a brace in the return type is read as the body again" test/guard.test.ts "test/guard.test.ts" "a brace in the return type" \
      "      if (!typeLiteral) return x;" "      return x;"
    # the union of the fixtures of a schema, and the variants of every path
    mutate "fixtures: no fixture of the statement shows billing.name (billing null in both)" fixtures/statement-get.200.json "test/replay.test.ts" "every schema path is shown by SOME" \
      '"billing": { "name": "Northwind Traders" }' '"billing": null'
    mutate "fixtures: no fixture of the statement shows a line (lines empty in both)" fixtures/statement-get.200.json "test/replay.test.ts" "every schema path is shown by SOME" \
      '"lines": [{ "sku": "WID-100", "qty": 3 }, { "sku": "GAD-7", "qty": 12 }]' '"lines": []'
    mutate "variants: the removed-field generator skips nested paths (a path loses its variants)" test/support/variants.ts "test/replay.test.ts" "each field removed" \
      "filter((n) => typeof n.path[n.path.length - 1] === 'string').map((n) => ({ path: n.path, at: fmt(n.path), body: replaceAt(body, n.path, () => undefined) }))" "filter((n) => typeof n.path[n.path.length - 1] === 'string' && n.path.length < 2).map((n) => ({ path: n.path, at: fmt(n.path), body: replaceAt(body, n.path, () => undefined) }))"
    # optional keys are refused, with the instruction
    mutate "an optional key on the nullable nested object of the statement is refused by the guard and the walk" src/schemas/statement.ts "test/guard.test.ts test/schema-walk.test.ts" "every finding in src|every export of every schema file" \
      "z.strictObject({ name: z.string().min(1).max(200) }).nullable()," "z.strictObject({ name: z.string().min(1).max(200) }).nullable().optional(),"
    # the status declared per endpoint: a 202 to a create is an http error, not a result
    mutate "request: the declared success status is no longer checked (a wrong 2xx is accepted)" src/parse.ts "test/endpoints.test.ts" "the error table" \
      "if (context.expectStatus !== undefined && status !== context.expectStatus) return fail(" "if (false) return fail("
    mutate_tsc "PageOf<T> drifts from the output of pageOf(...) (the nullable cursor loses its null)" src/schemas/page.ts \
      "page: { limit: number; total: number; nextCursor: string | null };" "page: { limit: number; total: number; nextCursor: string };"
    # Layer 2: the two text holes, each rule removed alone (its own tests go RED) and each real form from the review
    mutate "guard: the self-barrel-import rule removed" test/guard.test.ts "test/guard.test.ts" "every spelling of the barrel" \
      "if ((viaFrom || viaBare || viaCall) && isSelfBarrel(file, spec)) add(" "if (false) add("
    mutate "guard: the pinned-name rule removed" test/guard.test.ts "test/guard.test.ts" "every other position is a finding|an alias is a finding" \
      "for (const u of pinnedNameUses(file, t)) add('pinned-name', u.tok, u.text);" "void pinnedNameUses;"
    mutate "guard: callOpen no longer skips type arguments" test/guard.test.ts "test/guard.test.ts" "callOpen reads balanced|reviewer's three" \
      "if (!isP(t[k + 1], '<')) return -1;" "if (!isP(t[k + 1], '<') || true) return -1;"
    mutate "guard: the balanced skip counts one > per token (a >>> closes only one level)" test/guard.test.ts "test/guard.test.ts" "callOpen reads balanced" \
      "depth -= p.text.length;" "depth -= 1;"
    mutate "guard: the destructuring-target rule removed" test/guard.test.ts "test/guard.test.ts" "three forms of the reviewer" \
      "if (inSchemas) for (const tk of destructuringMemberTargets(t)) add(" "if (inSchemas) for (const tk of destructuringMemberTargets(t).slice(0, 0)) add("
    A9C_TS="import { request as send } from './request.ts';
import type { ClientConfig } from './request.ts';
import { AccountSchema } from './schemas/index.ts';

export function getReport(config: ClientConfig) {
  return send(config, { method: 'GET', route: '/report', schema: AccountSchema.loose() });
}"
    A10B_TS="import { request } from './request.ts';
import type { ClientConfig } from './request.ts';
import { AccountSchema } from './schemas/index.ts';

export function getReport(config: ClientConfig) {
  return request<typeof AccountSchema>(config, { method: 'GET', route: '/report', schema: AccountSchema.loose() });
}"
    A7C_TS="import { parseResponse } from './parse.ts';
import type { ResponseLike } from './parse.ts';
import { AccountSchema } from './schemas/index.ts';

export function read(res: ResponseLike) {
  return parseResponse<typeof AccountSchema>(AccountSchema.loose(), res, { endpoint: 'GET /report' });
}"
    OK_TS="import { request } from './request.ts';
import type { ClientConfig } from './request.ts';
import { AccountSchema } from './schemas/index.ts';

export function ok(config: ClientConfig) {
  return request<typeof AccountSchema>(config, { method: 'GET', route: '/ok', schema: AccountSchema });
}"
    scenario "the reviewer's alias (request as send) with schema: AccountSchema.loose() is a guard finding" "test/guard.test.ts" "every finding in src" red 1 src/reports.ts "$A9C_TS"
    scenario "the same alias with R2 removed: pinned-name alone still finds it (the alias is the finding)" "test/guard.test.ts" "every finding in src" red 1 src/reports.ts "$A9C_TS" test/guard.test.ts "$G_R2" "if (true || skip.has(k) ||"
    scenario "the same alias with R2 AND pinned-name removed: the guard's src scan is blind to it" "test/guard.test.ts -t every.finding.in.src" "every finding in src" green 1 src/reports.ts "$A9C_TS" \
      test/guard.test.ts "$G_R2" "if (true || skip.has(k) ||" test/guard.test.ts "for (const u of pinnedNameUses(file, t)) add('pinned-name', u.tok, u.text);" "void pinnedNameUses;"
    scenario "the reviewer's request<typeof AccountSchema>(..., AccountSchema.loose()) is a guard finding" "test/guard.test.ts" "every finding in src" red 1 src/reports.ts "$A10B_TS"
    scenario "the reviewer's parseResponse<typeof AccountSchema>(AccountSchema.loose(), ...) is a guard finding" "test/guard.test.ts" "every finding in src" red 1 src/reports.ts "$A7C_TS"
    scenario "an ordinary request<typeof AccountSchema>(config, { ..., schema: AccountSchema }) in a new file keeps the guard GREEN" "test/guard.test.ts" "-" green 1 src/ok.ts "$OK_TS"
    mutate "guard: a member as a destructuring target in a schema file (the reviewer's [b.currency] = ...) is a finding" src/schemas/account.ts "test/guard.test.ts" "every finding in src" \
      "export type Account = z.output<typeof AccountSchema>;" "export type Account = z.output<typeof AccountSchema>;
const b = { currency: 'EUR' };
[b.currency] = ['gbp'];"
    # the path grammar: `[]` is every array element in the replay list too
    mutate "replay: the nullable list compared by index again (\$.items[0].note) instead of the shared grammar" test/replay.test.ts "test/replay.test.ts" "type-flipped|each field type-flipped" \
      "const acceptedNull = v.flip === null && t.nullable.includes(gram(v.path));" "const acceptedNull = v.flip === null && t.nullable.includes(fmt(v.path));"
    # the README's steps, followed literally, keep the suite green; a step left out is not green (the steps are needed)
    cat > "$tmp/walkthrough.py" <<'PY'
# Applies the README's "Adding an endpoint" steps, literally, for a new Transaction resource, to the package at argv[1].
# STEP_SKIP=<n> leaves step n out (the selftest shows the suite is then not green).
# LEAF=uuid|null adds one field of that leaf kind to the resource; ED=zod,leaf says which of the README's two lists are edited
# (with the pin line next to each): ZOD_MEMBERS in test/guard.test.ts ("zod"), LEAF_KINDS in test/schema-walk.ts ("leaf").
import json, os, sys
pk = sys.argv[1]
skip = os.environ.get('STEP_SKIP', 'none')
leaf = os.environ.get('LEAF', 'none')
edits = os.environ.get('ED', '').split(',')
EXTRA = {'none': ('', None, None), 'uuid': ("  ref: z.uuid(),\n", 'ref', '6f1c1d84-2b0e-4a43-9a8d-0f3c5a7e9b21'), 'null': ("  gone: z.null(),\n", 'gone', None)}[leaf]
def on(n): return skip != str(n)
def rd(p): return open(os.path.join(pk, p), encoding='utf-8').read()
def wr(p, s): open(os.path.join(pk, p), 'w', encoding='utf-8').write(s)
def sub(p, old, new):
    s = rd(p)
    if s.count(old) != 1: sys.exit('step does not apply to %s: %r' % (p, old[:60]))
    wr(p, s.replace(old, new))
def withx(o):
    if EXTRA[1]: o[EXTRA[1]] = EXTRA[2]
    return o
def fx(name, method, path, status, desc, body):
    f = {"description": desc, "request": {"method": method, "path": path}, "status": status, "headers": {"content-type": "application/json", "x-request-id": "req-9c1d2e3f40a5"}, "body": body}
    wr('fixtures/' + name, json.dumps(f, indent=2) + '\n')
if on(1):  # 1. a NEW schema file: a strict resource with one nullable field, and the page schema a list endpoint names
    wr('src/schemas/transaction.ts', """import { z } from 'zod';
import { CurrencyCode, DecimalString } from './account.ts';
import { pageOf } from './page.ts';

export const TransactionSchema = z.strictObject({
  id: z.int().positive(),
  amount: DecimalString,
  currency: CurrencyCode,
  settled: z.boolean(),
  status: z.enum(['pending', 'booked']),
  memo: z.string().min(1).nullable(),
  payer: z.strictObject({ name: z.string().min(1) }).nullable(),
  lines: z.array(z.strictObject({ sku: z.string().min(1), qty: z.int().positive() })),
""" + EXTRA[0] + """});
export type Transaction = z.output<typeof TransactionSchema>;
export const TransactionPageSchema = pageOf(TransactionSchema);
""")
if on(2):  # 2. export the schemas and the type from src/schemas/index.ts
    sub('src/schemas/index.ts', "export type { AccountPage, PageOf } from './page.ts';\n", "export type { AccountPage, PageOf } from './page.ts';\nexport { TransactionPageSchema, TransactionSchema } from './transaction.ts';\nexport type { Transaction } from './transaction.ts';\n")
if on(3):  # 3. the nullable fields go on ALLOWED in test/schema-walk.test.ts
    sub('test/schema-walk.test.ts', "reason: 'the last page has no cursor: the one nullable field of the envelope' },\n", "reason: 'the last page has no cursor: the one nullable field of the envelope' },\n  { path: '$.memo', kind: 'nullable', reason: 'a transaction may have no memo' },\n  { path: '$.items[].memo', kind: 'nullable', reason: 'a transaction in a list may have no memo' },\n  { path: '$.payer', kind: 'nullable', reason: 'a transaction may have no payer' },\n  { path: '$.items[].payer', kind: 'nullable', reason: 'a transaction in a list may have no payer party' },\n")
if on(4):  # 4. fixtures whose bodies show every field: a GET (memo null), a POST recorded as a 201, two pages, a 204
    BILL, LINES = {"name": "Acme Ltd"}, [{"sku": "A-1", "qty": 2}]
    tx = lambda i, memo, st='booked', se=True, bill=BILL, lines=LINES: withx({"id": i, "amount": "-120.50", "currency": "USD", "settled": se, "status": st, "memo": memo, "payer": bill, "lines": lines})
    fx('transaction-get.200.json', 'GET', '/transactions/9', 200, 'GET /transactions/9: one transaction, no memo', tx(9, None))
    fx('transaction-create.201.json', 'POST', '/transactions', 201, 'POST /transactions: created, a 201 carrying the new transaction', tx(10, 'rent', 'pending', False, None, []))
    fx('transaction-list.200.json', 'GET', '/transactions?limit=2', 200, 'GET /transactions?limit=2: a first page', {"items": [tx(9, None), tx(10, 'rent', 'booked', True, None, [])], "page": {"limit": 2, "total": 3, "nextCursor": "c2"}})
    fx('transaction-list-last.200.json', 'GET', '/transactions?limit=2&cursor=c2', 200, 'the last page', {"items": [tx(11, 'fee')], "page": {"limit": 2, "total": 3, "nextCursor": None}})
    wr('fixtures/transaction-delete.204.json', json.dumps({"description": "DELETE /transactions/9: gone, a 204 with no body", "request": {"method": "DELETE", "path": "/transactions/9"}, "status": 204, "headers": {"x-request-id": "req-0a7d41c2e9b4"}, "bodyText": ""}, indent=2) + '\n')
if on(5):  # 5. the schemas in the import of test/support/targets.ts, one TARGETS row per fixture; the 204 in NO_CONTENT_GOOD
    sub('test/support/targets.ts', "import { AccountPageSchema, AccountSchema } from '../../src/index.ts';", "import { AccountPageSchema, AccountSchema, TransactionPageSchema, TransactionSchema } from '../../src/index.ts';")
    sub('test/support/targets.ts', "  { fixture: 'accounts-list-last.200.json', schema: AccountPageSchema, nullable: ['$.page.nextCursor'] },\n", "  { fixture: 'accounts-list-last.200.json', schema: AccountPageSchema, nullable: ['$.page.nextCursor'] },\n  { fixture: 'transaction-get.200.json', schema: TransactionSchema, nullable: ['$.memo', '$.payer'] },\n  { fixture: 'transaction-create.201.json', schema: TransactionSchema, nullable: ['$.memo', '$.payer'] },\n  { fixture: 'transaction-list.200.json', schema: TransactionPageSchema, nullable: ['$.page.nextCursor', '$.items[].memo', '$.items[].payer'] },\n  { fixture: 'transaction-list-last.200.json', schema: TransactionPageSchema, nullable: ['$.page.nextCursor', '$.items[].memo', '$.items[].payer'] },\n")
    sub('test/replay.test.ts', "['account-delete.204.json', 'account-delete.205.json'];", "['account-delete.204.json', 'account-delete.205.json', 'transaction-delete.204.json'];")
if on(6):  # 6. endpoint functions: the whole body is `return request(...)`; a list names its page schema, a create its 201
    sub('src/endpoints.ts', "import { AccountPageSchema, AccountSchema } from './schemas/index.ts';\nimport type { Account, PageOf } from './schemas/index.ts';", "import { AccountPageSchema, AccountSchema, TransactionPageSchema, TransactionSchema } from './schemas/index.ts';\nimport type { Account, PageOf, Transaction } from './schemas/index.ts';")
    sub('src/endpoints.ts', "/** An endpoint with no content", """export function listTransactions(config: ClientConfig, query: { readonly limit: number; readonly cursor?: string | undefined }, options: CallOptions = {}): Promise<ParseResult<PageOf<Transaction>>> {
  return request(config, { method: 'GET', route: '/transactions', query: { limit: query.limit, cursor: query.cursor }, schema: TransactionPageSchema, signal: options.signal });
}

export function createTransaction(config: ClientConfig, input: { readonly amount: string; readonly currency: string }, options: CallOptions = {}): Promise<ParseResult<Transaction>> {
  return request(config, { method: 'POST', route: '/transactions', body: { amount: input.amount, currency: input.currency }, schema: TransactionSchema, status: 201, signal: options.signal });
}

export function deleteTransaction(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<undefined>> {
  return request(config, { method: 'DELETE', route: '/transactions/{transactionId}', params: { transactionId: id }, expect: 'no-content', signal: options.signal });
}

/** An endpoint with no content""")
if on(7):  # 7. export the functions and the types from src/index.ts
    sub('src/index.ts', "export { deleteAccount, getAccount, listAccounts, renameAccount } from './endpoints.ts';", "export { createTransaction, deleteAccount, deleteTransaction, getAccount, listAccounts, listTransactions, renameAccount } from './endpoints.ts';")
    sub('src/index.ts', "export { AccountPageSchema, AccountSchema, pageOf } from './schemas/index.ts';\nexport type { Account, AccountPage, PageOf } from './schemas/index.ts';", "export { AccountPageSchema, AccountSchema, TransactionPageSchema, TransactionSchema, pageOf } from './schemas/index.ts';\nexport type { Account, AccountPage, PageOf, Transaction } from './schemas/index.ts';")
if on(8):  # 8. the rows of ENDPOINTS, and the new schema values in PINNED_VALUES
    sub('test/endpoints.test.ts', "['AccountPageSchema', 'AccountSchema', 'MAX_TIMEOUT_MS'];", "['AccountPageSchema', 'AccountSchema', 'MAX_TIMEOUT_MS', 'TransactionPageSchema', 'TransactionSchema'];")
    sub('test/endpoints.test.ts', "noContent: true },\n];", """noContent: true },
  { name: 'listTransactions', args: (c, o) => [c, { limit: 2 }, o], fixture: 'transaction-list.200.json', method: 'GET', url: `${BASE}/transactions?limit=2`, schema: pkg.TransactionPageSchema, nullable: ['$.page.nextCursor', '$.items[].memo', '$.items[].payer'] },
  { name: 'listTransactions', args: (c, o) => [c, { limit: 2, cursor: 'c2' }, o], fixture: 'transaction-list-last.200.json', method: 'GET', url: `${BASE}/transactions?limit=2&cursor=c2`, schema: pkg.TransactionPageSchema, nullable: ['$.page.nextCursor', '$.items[].memo', '$.items[].payer'] },
  { name: 'createTransaction', args: (c, o) => [c, { amount: '35.00', currency: 'EUR' }, o], fixture: 'transaction-create.201.json', method: 'POST', url: `${BASE}/transactions`, body: '{"amount":"35.00","currency":"EUR"}', schema: pkg.TransactionSchema, nullable: ['$.memo', '$.payer'] },
  { name: 'deleteTransaction', args: (c, o) => [c, 9, o], fixture: 'transaction-delete.204.json', method: 'DELETE', url: `${BASE}/transactions/9`, noContent: true },
];""")
if leaf != 'none':  # the README's "Leaf kinds": the lists a new kind needs, each with the pin line next to it
    kind = 'uuid' if leaf == 'uuid' else 'null'
    if 'zod' in edits:
        sub('test/guard.test.ts', "  'iso', // namespace: only z.iso.datetime (ZOD_ISO)\n", "  '%s', // a new leaf kind\n  'iso', // namespace: only z.iso.datetime (ZOD_ISO)\n" % kind)
        if kind == 'uuid': sub('test/guard.test.ts', "'strictObject', 'string']);", "'strictObject', 'string', 'uuid']);")
        else: sub('test/guard.test.ts', "'literal', 'output', 'strictObject'", "'literal', 'null', 'output', 'strictObject'")
    if 'leaf' in edits:
        sub('test/schema-walk.ts', "['string', 'number', 'boolean', 'literal', 'enum'];", "['string', 'number', 'boolean', 'literal', 'enum', 'null'];")
        sub('test/schema-walk.test.ts', "toEqual(['string', 'number', 'boolean', 'literal', 'enum']);", "toEqual(['string', 'number', 'boolean', 'literal', 'enum', 'null']);")
PY
    walkthrough() { # <skipped step or none> [<leaf: none|uuid|null> <edited lists: zod,leaf>]: apply the README steps to the scratch copy, typecheck + the whole suite, restore
      local skipstep="$1" w_ok=1 tsc_out vt_out vt_rc
      local -a touched=(src/schemas/index.ts src/endpoints.ts src/index.ts test/schema-walk.test.ts test/replay.test.ts test/endpoints.test.ts test/guard.test.ts test/schema-walk.ts test/support/targets.ts)
      for f in ${touched[@]+"${touched[@]}"}; do cp "$pk/$f" "$tmp/wt.${f//\//_}"; done
      STEP_SKIP="$skipstep" LEAF="${2:-none}" ED="${3:-}" python3 -I -B "$tmp/walkthrough.py" "$pk" || w_ok=0
      tsc_out="$(pm tsc -p tsconfig.json)" || w_ok=0
      vt_out="$(pm vitest run)"; vt_rc=$?
      for f in ${touched[@]+"${touched[@]}"}; do cp "$tmp/wt.${f//\//_}" "$pk/$f"; done
      mkdir -p "$tmp/trash"
      for f in src/schemas/transaction.ts fixtures/transaction-get.200.json fixtures/transaction-create.201.json fixtures/transaction-list.200.json fixtures/transaction-list-last.200.json fixtures/transaction-delete.204.json; do [[ -f "$pk/$f" ]] && mv -f "$pk/$f" "$tmp/trash/"; done
      printf '%s\n' "$vt_out" > "$tmp/wt.last"
      if [[ $vt_rc -eq 0 && $w_ok -eq 1 ]]; then echo "green $(grep -E 'Tests +[0-9]+' <<<"$vt_out" | head -n 1 | sed 's/^ *//')"; else echo "red $(head -c 100 <<<"$tsc_out" | tr '\n' ' ') $(grep -E 'FAIL' <<<"$vt_out" | head -n 1 | head -c 140)"; fi
    }
    r="$(walkthrough none)"
    case "$r" in green*) pass "live: the README's steps, followed literally (a new Transaction resource with a boolean, an enum, a nullable, a nullable nested object and an array that is empty in one fixture: a list endpoint, a POST answered 201 and a DELETE answered 204; schema file with its page schema, index export, nullable allow-list entries, fixtures, TARGETS rows, endpoints, public exports, ENDPOINTS rows and PINNED_VALUES), keep the typecheck and the whole suite green (${r#green })";; *) fail "live: the README's steps do not keep the suite green" "$r";; esac
    for k in 2 3 5 6 7 8; do
      r="$(walkthrough $k)"
      case "$r" in red*) pass "live: the README's steps with step $k left out are NOT green (the step is needed)";; *) fail "live: the README's steps with step $k left out stayed green";; esac
    done
    # README "Leaf kinds": the lists a new kind needs, proved on the walk-through resource. A string format (z.uuid()) is a string node:
    # ONE list (ZOD_MEMBERS, with its pin line). A kind with a node type of its own (z.null()) needs BOTH (with LEAF_KINDS and its pin line).
    # Each with a list left out is RED, and the message names the other list.
    r="$(walkthrough none uuid zod)"
    case "$r" in green*) pass "live: a new leaf kind z.uuid() (a string format), ZOD_MEMBERS and its pin line edited, used in the walk-through resource: the typecheck and the whole suite stay green (${r#green })";; *) fail "live: z.uuid() with ZOD_MEMBERS edited is not green" "$r";; esac
    r="$(walkthrough none uuid '')"
    case "$r" in red*) grep -q "ZOD_MEMBERS" "$tmp/wt.last" && pass "live: z.uuid() with NO list edited is RED and the message names ZOD_MEMBERS" || fail "live: z.uuid() with no list edited: RED, but the message does not name ZOD_MEMBERS";; *) fail "live: z.uuid() with no list edited stayed green";; esac
    r="$(walkthrough none null zod,leaf)"
    case "$r" in green*) pass "live: a new leaf kind z.null() (its own node type), BOTH lists (ZOD_MEMBERS, LEAF_KINDS) and their pin lines edited, used in the walk-through resource: the typecheck and the whole suite stay green (${r#green })";; *) fail "live: z.null() with both lists edited is not green" "$r";; esac
    r="$(walkthrough none null zod)"
    case "$r" in red*) grep -q "LEAF_KINDS" "$tmp/wt.last" && pass "live: z.null() with only ZOD_MEMBERS edited is RED and the walk's message names LEAF_KINDS" || fail "live: z.null() with only ZOD_MEMBERS: RED, but the message does not name LEAF_KINDS";; *) fail "live: z.null() with only ZOD_MEMBERS edited stayed green";; esac
    r="$(walkthrough none null leaf)"
    case "$r" in red*) grep -q "ZOD_MEMBERS" "$tmp/wt.last" && pass "live: z.null() with only LEAF_KINDS edited is RED and the guard's message names ZOD_MEMBERS" || fail "live: z.null() with only LEAF_KINDS: RED, but the message does not name ZOD_MEMBERS";; *) fail "live: z.null() with only LEAF_KINDS edited stayed green";; esac
    # the walk-through resource has a boolean and an enum: take `boolean` off the walk's leaf kinds (and off the test that lists them)
    # and ONLY the walk of the new schema can go red, naming the boolean node
    cp "$pk/test/schema-walk.ts" "$tmp/leaf.walk.bak"; cp "$pk/test/schema-walk.test.ts" "$tmp/leaf.test.bak"
    python3 -I -B -c 'import sys
for p, old, new in ((sys.argv[1], "[\x27string\x27, \x27number\x27, \x27boolean\x27, \x27literal\x27, \x27enum\x27];", "[\x27string\x27, \x27number\x27, \x27literal\x27, \x27enum\x27];"), (sys.argv[2], "toEqual([\x27string\x27, \x27number\x27, \x27boolean\x27, \x27literal\x27, \x27enum\x27]);", "toEqual([\x27string\x27, \x27number\x27, \x27literal\x27, \x27enum\x27]);")):
    s = open(p, encoding="utf-8").read()
    if s.count(old) != 1: sys.exit(3)
    open(p, "w", encoding="utf-8").write(s.replace(old, new))' "$pk/test/schema-walk.ts" "$pk/test/schema-walk.test.ts" || fail "mutant boolean off the walk's leaves: the patch did not apply exactly once"
    cmp -s "$pk/test/schema-walk.ts" "$tmp/leaf.walk.bak" && fail "mutant boolean off the walk's leaves: the patch did not change the file"
    r="$(walkthrough none)"
    cp "$tmp/leaf.walk.bak" "$pk/test/schema-walk.ts"; cp "$tmp/leaf.test.bak" "$pk/test/schema-walk.test.ts"
    case "$r" in red*) grep -q "'boolean' node" "$tmp/wt.last" && pass "mutant boolean off the walk's leaves: the README walk-through control GREEN (above), mutant RED, in the walk of the new schema (a 'boolean' node)" || fail "mutant boolean off the walk's leaves: RED, but not in the walk of the boolean node";; *) fail "mutant boolean off the walk's leaves: the walk-through stayed green";; esac
    case "$r" in red*) grep -q "'boolean' node" "$tmp/wt.last" && echo "MUTATION-RED: boolean-off-walk-leaves" ;; esac
    # addfile <name> <path under the package> <content> [must]: a NEW source file, control GREEN first, removed afterwards
    addfile() {
      local name="$1" file="$pk/$2" content="$3" must="${4:-every finding in src}" c m
      c="$(pm vitest run test/guard.test.ts)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      mkdir -p "$(dirname "$file")"; printf '%s\n' "$content" > "$file"
      m="$(pm vitest run test/guard.test.ts)"; mrc=$?
      rm -f "$file"; rmdir "$(dirname "$file")" 2>/dev/null || true
      [[ $mrc -ne 0 ]] && grep -Eq -- "(FAIL|×).*($must)" <<<"$m" && echo "MUTATION-RED: $name"
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/"; fi
    }
    addfile "a new src/net.ts calls fetch directly" src/net.ts "export const get = (u: string): Promise<Response> => fetch(u);"
    addfile "a nested src/sub/x.ts uses any" src/sub/x.ts "export const a: any = 1;"
    addfile "a src/y.mts imports a package that is not pinned" src/y.mts "import { x } from 'axios'; export const y = x;"
    addfile "an extra tsconfig.build.json beside tsconfig.json" tsconfig.build.json '{ "extends": "../../tsconfig.base.json", "include": ["src", "../other"] }' "tsconfig builds only"
    # dropfile <name> <test file>: a required test file deleted, control GREEN first, restored afterwards
    dropfile() {
      local name="$1" file="$pk/test/$2" c m
      c="$(pm vitest run test/guard.test.ts)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      mv "$file" "$tmp/dropped.bak"
      m="$(pm vitest run test/guard.test.ts)"; mrc=$?
      mv "$tmp/dropped.bak" "$file"
      [[ $mrc -ne 0 ]] && grep -Eq -- "(FAIL|×).*test files that pin" <<<"$m" && echo "MUTATION-RED: $name"
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*test files that pin" <<<"$m"; then fail "mutant $name: RED, but not in the expected test" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /test files that pin/"; fi
    }
    dropfile "test/replay.test.ts deleted" replay.test.ts
    # typecheck bites: a type error in src is RED, the clean tree was GREEN above
    printf "export const bad: number = 'a';\n" > "$pk/src/zz-type-error.ts"
    out="$(pm tsc -p tsconfig.json)" && fail "mutant type error: typecheck stayed GREEN" || pass "mutant type error in src: typecheck control GREEN, mutant RED"
    grep -q 'error TS' <<<"$out" && echo "MUTATION-RED: type-error-in-src"
    rm -f "$pk/src/zz-type-error.ts"
    # the final tree is the unmutated tree again (every mutant restored its file)
    if diff -r -q "$pkg/src" "$pk/src" >/dev/null && diff -r -q "$pkg/test" "$pk/test" >/dev/null && diff -r -q "$pkg/fixtures" "$pk/fixtures" >/dev/null && cmp -s "$pkg/README.md" "$pk/README.md" && cmp -s "$pkg/package.json" "$pk/package.json"; then pass "live: every mutant restored its file (the scratch tree equals the package again)"
    else fail "live: the scratch tree differs from the package after the mutants"; fi
  fi
fi

summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"; echo "$summary"
[[ $((ok + bad)) -gt 0 ]] || exit 2
[[ $bad -eq 0 ]]
