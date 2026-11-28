#!/usr/bin/env bash
# web-api-client-selftest.sh -- the web-react `api-client` package (prod-new/modules/web-react/packages/api-client).
# The default run is hermetic: static checks only, no network, no install, no node. It proves the manifest stays inside
# the workspace rules (zod the only runtime dependency, every version a `catalog:` entry), the tsconfig inherits the
# strict base, src/ reads a response body in one place and holds no type assertion, float coercion or `any` (a coarse
# grep; the real guard is the lexer-based test/guard.test.ts of the live section), the fixtures are well-formed, every
# test file has a provenance header, the README states what the code has, and nothing generated is committed.
# WEB_API_CLIENT_LIVE=1 (a human, or the opt-in container job that has node >=24, pnpm 10.34.3 and the registry) adds the
# live section: copy the package to a scratch workspace, `pnpm install --ignore-scripts`, typecheck + vitest, then
# MUTATIONS of the source, each proven RED after its unmutated control ran GREEN the same way.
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
  "$4" "$tmp/src-mut" >/dev/null && pass "grep mutant: $1" || fail "grep mutant: $1 went unnoticed"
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
src_hits "$tmp/src-mut" >/dev/null && pass "grep mutant: a Number( in src/sub/deep/x.ts (nested) is caught" || fail "grep: a nested file went unscanned"
rm -rf "$tmp/src-mut/sub"
printf 'export const leak = (x: string): number => Number(x); // api-client-guard-allow\n' > "$tmp/src-mut/y.mts"
src_hits "$tmp/src-mut" >/dev/null && pass "grep mutant: a Number( in src/y.mts carrying an allow marker is still caught (no escape marker)" || fail "grep: an .mts file or an allow marker escaped"
rm -f "$tmp/src-mut/y.mts"
grep -rqE 'guard-allow|@ts-ignore|@ts-expect-error|@ts-nocheck|eslint-disable' "$pkg/src" && fail "an escape marker or a directive comment is present in src/" || pass "src/ carries no escape marker, no @ts-* and no eslint-disable"

# ---- files: sources, schemas, fixtures, tests, README; provenance headers; the guard rules are present
for f in src/index.ts src/parse.ts src/request.ts src/url.ts src/errors.ts src/endpoints.ts src/schemas/account.ts src/schemas/page.ts src/schemas/index.ts README.md tsconfig.json package.json test/helpers.ts test/lexer.ts test/schema-walk.ts; do
  [[ -f "$pkg/$f" ]] && pass "$f exists" || fail "$f is missing"
done
for t in parse request replay schemas schema-walk errors properties guard readme; do
  [[ -f "$pkg/test/$t.test.ts" ]] && pass "required test file test/$t.test.ts exists" || fail "required test file test/$t.test.ts is missing"
done
for t in "$pkg"/test/*.test.ts; do
  first="$(head -n 1 "$t")"
  grep -qE '^// provenance: (candidate; ttl: [0-9]{4}-[0-9]{2}-[0-9]{2}|derived; clause: .+); subject: ' <<<"$first" && pass "$(basename "$t") has a provenance header" || fail "$(basename "$t") lacks a provenance header on line 1"
done
grep -q "from 'fast-check'" "$pkg/test/properties.test.ts" 2>/dev/null && grep -qE 'SEED = [0-9]+' "$pkg/test/properties.test.ts" && grep -q 'seed: SEED' "$pkg/test/properties.test.ts" && pass "properties.test.ts uses fast-check with a fixed seed" || fail "properties.test.ts: fast-check with a fixed seed not found"
# the guard test carries each rule the task pins (a missing rule would pass `pnpm test` unnoticed)
for r in "'zod-member'" "'zod-import'" "destructuredBodyKeys" "ZOD_SCHEMA_NAMES" "'fetch-outside'" "'json-call'" "'text-call'" "'assertion-as'" "'assertion-angle'" "'non-null'" "'any'" "'float'" "'ambient'" "'zod-loose'" "'import-bare'" "'import-outside-src'" "'fetch-count'" "'json-parse-count'" "manifestProblems" "tsconfigProblems" "missingRequired"; do
  grep -qF -- "$r" "$pkg/test/guard.test.ts" && pass "guard.test.ts carries the rule $r" || fail "guard.test.ts lacks the rule $r"
done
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
      "    return await parseResponse(spec.schema, response, { endpoint, signal });" \
      "    const bypass = await response.json();
    void bypass;
    return await parseResponse(spec.schema, response, { endpoint, signal });"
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
      "    return await parseResponse(spec.schema, response, { endpoint, signal });" \
      "    const reader = response.body?.getReader();
    void reader;
    return await parseResponse(spec.schema, response, { endpoint, signal });"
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
    mutate "replay: the unknown-field variants are dropped (the pinned count)" test/replay.test.ts "test/replay.test.ts" "unknown field added at each object level" \
      "if (!isObj(node.value)) continue;" \
      "if (!isObj(node.value) || node.path.length > 0) continue;"
    # ---- zod: a chain on a NAMED schema, both layers. The reviewer's `.catch('0')` and `.loose()` patches go into the real
    # schema file twice: the guard's src scan alone (RED in 'every finding in src'), and the RUNTIME walk alone (the guard
    # test is not run: the same as the guard rule disabled; RED in 'every exported schema').
    CATCH_OLD="export const DecimalString = z.string().max(MAX_DECIMAL_LENGTH).regex(DECIMAL_PATTERN);"
    CATCH_NEW="const DecimalBase = z.string().max(MAX_DECIMAL_LENGTH).regex(DECIMAL_PATTERN);
export const DecimalString = DecimalBase.catch('0');"
    mutate "guard src scan: DecimalString.catch('0') in a schema file" src/schemas/account.ts "test/guard.test.ts" "every finding in src" "$CATCH_OLD" "$CATCH_NEW"
    mutate "runtime walk alone (guard not run): an exported schema holds .catch('0')" src/schemas/account.ts "test/schema-walk.test.ts" "every exported schema|finds the schemas the package exports" "$CATCH_OLD" "$CATCH_NEW"
    LOOSE_OLD="  updatedAt: IsoTimestamp,
});"
    LOOSE_NEW="  updatedAt: IsoTimestamp,
}).loose();"
    mutate "guard src scan: AccountSchema made .loose()" src/schemas/account.ts "test/guard.test.ts" "every finding in src" "$LOOSE_OLD" "$LOOSE_NEW"
    mutate "runtime walk alone (guard not run): AccountSchema made .loose()" src/schemas/account.ts "test/schema-walk.test.ts" "every exported schema" "$LOOSE_OLD" "$LOOSE_NEW"
    mutate "guard: the member rule limited to chains that start with z. again" test/guard.test.ts "test/guard.test.ts" "each of the seven forms" \
      "if (afterDot && !zRooted && !ZOD_METHODS.has(name)) {" \
      "if (afterDot && zRooted && false) {"
    mutate "guard: the member rule outside src/schemas/ removed" test/guard.test.ts "test/guard.test.ts" "inline in an endpoint" \
      "} else if (ZOD_SCHEMA_NAMES.has(name) && !OUTSIDE_SCHEMA_OK.has(name)) add(" \
      "} else if (false) add("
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
      "return read.content.trim() === '' ? { ok: true, value: undefined } : bodyFail('unexpected-body');" \
      "return { ok: true, value: undefined };"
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
    # addfile <name> <path under the package> <content> [must]: a NEW source file, control GREEN first, removed afterwards
    addfile() {
      local name="$1" file="$pk/$2" content="$3" must="${4:-every finding in src}" c m
      c="$(pm vitest run test/guard.test.ts)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      mkdir -p "$(dirname "$file")"; printf '%s\n' "$content" > "$file"
      m="$(pm vitest run test/guard.test.ts)"; mrc=$?
      rm -f "$file"; rmdir "$(dirname "$file")" 2>/dev/null || true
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
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*test files that pin" <<<"$m"; then fail "mutant $name: RED, but not in the expected test" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /test files that pin/"; fi
    }
    dropfile "test/replay.test.ts deleted" replay.test.ts
    # typecheck bites: a type error in src is RED, the clean tree was GREEN above
    printf "export const bad: number = 'a';\n" > "$pk/src/zz-type-error.ts"
    out="$(pm tsc -p tsconfig.json)" && fail "mutant type error: typecheck stayed GREEN" || pass "mutant type error in src: typecheck control GREEN, mutant RED"
    rm -f "$pk/src/zz-type-error.ts"
    # the final tree is the unmutated tree again (every mutant restored its file)
    if diff -r -q "$pkg/src" "$pk/src" >/dev/null && diff -r -q "$pkg/test" "$pk/test" >/dev/null && diff -r -q "$pkg/fixtures" "$pk/fixtures" >/dev/null && cmp -s "$pkg/README.md" "$pk/README.md" && cmp -s "$pkg/package.json" "$pk/package.json"; then pass "live: every mutant restored its file (the scratch tree equals the package again)"
    else fail "live: the scratch tree differs from the package after the mutants"; fi
  fi
fi

summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"; echo "$summary"
[[ $((ok + bad)) -gt 0 ]] || exit 2
[[ $bad -eq 0 ]]
