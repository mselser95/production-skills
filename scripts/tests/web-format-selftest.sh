#!/usr/bin/env bash
# web-format-selftest.sh -- the web-react `format` package (prod-new/modules/web-react/packages/format).
# The default run is hermetic: static checks only, no network, no install, no node. It proves the manifest stays inside
# the workspace rules, the tsconfig inherits the strict base, the source holds no float-based formatting call, every
# exported function has a test and a provenance header, and nothing generated is committed.
# WEB_FORMAT_LIVE=1 (a human, or the opt-in container job that has node >=24, pnpm 10.34.3 and the registry) adds the
# live section: copy the package to a scratch workspace, `pnpm install --ignore-scripts`, typecheck + vitest, the TZ
# matrix, then MUTATIONS of the source, each proven RED after its unmutated control ran GREEN the same way.
# PKG_SRC=<dir> tests another copy of the package (mutation proofs of this script). Final line:
# `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
pkg="${PKG_SRC:-$here/prod-new/modules/web-react/packages/format}"
# The catalog line this package needs and monorepo-root does not carry yet (see the module hand-back).
pending_catalog="fast-check"
pending_version="4.10.3"

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$pkg/package.json" ]] || { echo "FAIL: no package at $pkg" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/web-format.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; }

# ---- manifest: allow-list and catalog rules, read from the monorepo-root module's own definitions
py_out="$(python3 -I -B - "$pkg/package.json" "$root_mod" "$pending_catalog" <<'PY'
import ast, json, re, sys
pj, root, pending = sys.argv[1:4]
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
d = json.load(open(pj))
src = open(root + "/scripts/monorepo_check.py").read()
vals = {}
for node in ast.parse(src).body:
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        vals[node.targets[0].id] = node.value
dep_fields = ast.literal_eval(vals["DEP_FIELDS"])
ws = vals["WORKSPACE_PKG_KEYS"].args[0]                      # frozenset((... ) + DEP_FIELDS)
allowed = set(ast.literal_eval(ws.left)) | set(dep_fields)
extra = sorted(set(d) - allowed)
say(not extra, "package.json keys are inside the workspace allow-list" + ("" if not extra else ": refused " + ",".join(extra)))
say(re.fullmatch(r"@ds-scope/format", d.get("name", "")) is not None, "package name is @ds-scope/format (the scope slot literal)")
say(d.get("private") is True and d.get("type") == "module", "private, ESM")
rootpkg = json.load(open(root + "/package.json"))
say(d.get("engines") == rootpkg["engines"] or d.get("engines") == {"node": rootpkg["engines"]["node"]}, "engines match the root's node range")
life = {"preinstall", "install", "postinstall", "prepare", "prepublish", "prepublishOnly", "preprepare", "postprepare"}
say(not (set(d.get("scripts", {})) & life), "no lifecycle script")
say(d.get("scripts") == {"test": "vitest run", "typecheck": "tsc -p tsconfig.json"}, "scripts equal the shipped texts exactly (test: vitest run, typecheck: tsc -p tsconfig.json)")
say("dependencies" not in d and "peerDependencies" not in d and "optionalDependencies" not in d, "runtime-dependency-free: no dependencies / peerDependencies / optionalDependencies")
dev = d.get("devDependencies", {})
say(all(v == "catalog:" for v in dev.values()) and len(dev) > 0, "every devDependency is `catalog:` (no exact or range version in the manifest)")
cat = open(root + "/pnpm-workspace.yaml").read()
m = re.search(r"^catalog:\n((?:  .*\n)+)", cat, re.M)
names = {re.sub(r"[\"']", "", l.split(":")[0].strip()) for l in m.group(1).splitlines()} if m else set()
for n in sorted(dev):
    if n in names: say(True, "catalog entry exists for " + n)
    elif n == pending: out.append("SKIP catalog entry for %s -- monorepo-root's pnpm-workspace.yaml has no `%s` line yet (a follow-up edit owned by that module)" % (n, n))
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
python3 -I -B - "$pkg/tsconfig.json" "$base" <<'PY' && pass "tsconfig extends the base, sets no compilerOptions, and the base is strict (strict, noUncheckedIndexedAccess, exactOptionalPropertyTypes, verbatimModuleSyntax, ...)" || fail "tsconfig strictness"
import json, sys
t = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))["compilerOptions"]
assert t.get("extends") == "../../tsconfig.base.json", t.get("extends")
assert "compilerOptions" not in t, "package tsconfig must not override compilerOptions"
assert set(t.get("include", [])) == {"src", "test"}, t.get("include")
assert not b.get("allowJs") and not b.get("checkJs"), "the base must not build JavaScript sources"
for k in ("strict", "noUncheckedIndexedAccess", "exactOptionalPropertyTypes", "noImplicitOverride", "noFallthroughCasesInSwitch", "verbatimModuleSyntax", "isolatedModules", "noImplicitReturns"):
    assert b.get(k) is True, k
PY

# ---- no float-based formatting in src/: a COARSE hermetic first line (grep, no node). The real guard is the lexer-based
# test/guard.test.ts (comments, strings and template code handled by state; unary plus, arithmetic and an exact
# allow-list as data), which runs in the live section and in `pnpm test`. This grep has no escape marker at all.
forbidden_rx='\.toFixed\(|\.toPrecision\(|\.toExponential\(|\.toLocaleString\(|\bparseFloat\(|\bparseInt\(|\bNumber\(|\bMath\.round\('
forbidden_hits() { # <dir>: offending lines that do not start with a comment opener (no per-line exemption exists)
  find "$1" -type f \( -name '*.ts' -o -name '*.mts' -o -name '*.cts' -o -name '*.tsx' \) -exec grep -nE -- "$forbidden_rx" /dev/null {} + 2>/dev/null | grep -vE ':[0-9]+:[[:space:]]*(//|/\*)'
}
if hits="$(forbidden_hits "$pkg/src")"; then fail "src/ holds a forbidden float-based call" "$(head -c 240 <<<"$hits")"; else pass "src/ holds no toFixed / toPrecision / toExponential / toLocaleString / parseFloat / parseInt / Number( / Math.round("; fi
n_src="$(find "$pkg/src" -type f \( -name '*.ts' -o -name '*.mts' -o -name '*.cts' -o -name '*.tsx' \) | wc -l | tr -d ' ')"
[[ "$n_src" -ge 8 ]] && pass "src/ has $n_src source files (the grep scans something)" || fail "src/ has only $n_src source files"
# the grep bites: a copy with one forbidden line is caught, the clean copy is not
cp -R "$pkg/src" "$tmp/src-ctl"; cp -R "$pkg/src" "$tmp/src-mut"
printf 'export const leak = (x: string): string => (0.1).toFixed(2) + x;\n' >> "$tmp/src-mut/types.ts"
forbidden_hits "$tmp/src-ctl" >/dev/null && fail "grep control: the unmutated copy was flagged" || pass "grep control: the unmutated copy is clean"
forbidden_hits "$tmp/src-mut" >/dev/null && pass "grep mutant: a toFixed line appended to src is caught" || fail "grep mutant: a toFixed line went unnoticed"
forbidden_hits "$tmp/src-mut" >/dev/null && echo "MUTATION-RED: toFixed-appended"
printf 'export const ok2 = (x: string): string => x.concat("a").toFixed(2); // format-guard-allow: test\n' > "$tmp/src-mut/types.ts"
forbidden_hits "$tmp/src-mut" >/dev/null && pass "grep: a line carrying the old allow marker is STILL flagged (no escape marker exists)" || fail "grep: an allow-marked line was exempt"
forbidden_hits "$tmp/src-mut" >/dev/null && echo "MUTATION-RED: old-allow-marker"
# the grep reaches nested directories and every TypeScript extension, like the guard test and the compiler
mkdir -p "$tmp/src-mut/sub/deep"; cp "$pkg/src/types.ts" "$tmp/src-mut/types.ts"
forbidden_hits "$tmp/src-mut" >/dev/null && fail "grep control: the restored copy is flagged" || pass "grep control: the restored copy (no nested file) is clean"
printf 'export const leak = (x: string): string => (0.1).toFixed(2) + x;\n' > "$tmp/src-mut/sub/deep/x.ts"
forbidden_hits "$tmp/src-mut" >/dev/null && pass "grep mutant: a toFixed in src/sub/deep/x.ts (nested) is caught" || fail "grep: a nested file went unscanned"
forbidden_hits "$tmp/src-mut" >/dev/null && echo "MUTATION-RED: nested-toFixed"
rm -f "$tmp/src-mut/sub/deep/x.ts"
printf 'export const leak = (x: string): string => (0.1).toFixed(2) + x;\n' > "$tmp/src-mut/y.mts"
forbidden_hits "$tmp/src-mut" >/dev/null && pass "grep mutant: a toFixed in src/y.mts is caught" || fail "grep: a .mts file went unscanned"
forbidden_hits "$tmp/src-mut" >/dev/null && echo "MUTATION-RED: mts-toFixed"
rm -f "$tmp/src-mut/y.mts"
grep -rq 'format-guard-allow' "$pkg/src" && fail "an escape marker is present in src/" || pass "src/ carries no format-guard-allow marker"

# ---- every exported function has a test file and a re-export; every test file has a provenance header
fns="$(grep -hoE '^export function [A-Za-z0-9_]+' "$pkg"/src/*.ts | awk '{print $3}' | sort -u)"
for f in formatDecimal formatMoney formatPercent formatNum formatDate formatCalendarDate orPlaceholder; do
  if ! grep -qx "$f" <<<"$fns"; then fail "$f is not an exported function of src/"
  elif grep -qE "\b$f\b" "$pkg/src/index.ts" && grep -lE "\b$f\(" "$pkg"/test/*.test.ts >/dev/null 2>&1; then pass "$f is re-exported by index.ts and called in a test file"
  else fail "$f lacks a re-export or a test"; fi
done
for t in "$pkg"/test/*.test.ts; do
  first="$(head -n 1 "$t")"
  grep -qE '^// provenance: (candidate; ttl: [0-9]{4}-[0-9]{2}-[0-9]{2}|derived; clause: .+); subject: ' <<<"$first" && pass "$(basename "$t") has a provenance header" || fail "$(basename "$t") lacks a provenance header on line 1"
done
for t in readme ownoptions guard options mingrouping robust rtl contract optionchecks; do
  [[ -f "$pkg/test/$t.test.ts" ]] && pass "required test file test/$t.test.ts exists" || fail "required test file test/$t.test.ts is missing"
done
extra_cfg="$(find "$pkg" -maxdepth 1 -iname 'tsconfig*.json' ! -name tsconfig.json -print | head -n 1)"
[[ -z "$extra_cfg" ]] && pass "no tsconfig*.json besides tsconfig.json in the package" || fail "an extra tsconfig file in the package" "$extra_cfg"
grep -l 'fast-check' "$pkg"/test/properties.test.ts >/dev/null 2>&1 && grep -qE 'SEED = [0-9]+' "$pkg/test/properties.test.ts" && grep -q 'seed: SEED' "$pkg/test/properties.test.ts" && pass "properties.test.ts uses fast-check with a fixed seed" || fail "properties.test.ts: fast-check with a fixed seed not found"

# ---- nothing generated is shipped or tracked
junk="$(find "$pkg" \( -name node_modules -o -name dist -o -name coverage -o -name 'pnpm-lock.yaml' -o -name 'package-lock.json' -o -name 'yarn.lock' -o -name '*.tsbuildinfo' -o -name 'vitest.config.*' \) -print 2>/dev/null | head -n 3)"
[[ -z "$junk" ]] && pass "no node_modules / dist / coverage / lockfile / tsbuildinfo / vitest config in the package" || fail "generated or config files in the package" "$junk"
if git -C "$here" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git -C "$here" ls-files -- "$pkg" 2>/dev/null | grep -E '(^|/)(node_modules|dist|coverage)/|pnpm-lock\.yaml|package-lock\.json|yarn\.lock' | head -n 3)"
  [[ -z "$tracked" ]] && pass "git tracks no generated file or lockfile under the package" || fail "tracked generated files" "$tracked"
else skip "git tracked-file check" "not a git work tree"; fi

# ---- live: scratch workspace, install, typecheck, vitest, TZ matrix, mutations
if [[ -z "${WEB_FORMAT_LIVE:-}" ]]; then
  skip "live section (install, typecheck, vitest, TZ matrix, mutations)" "WEB_FORMAT_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
else
  ws="$tmp/ws"; mkdir -p "$ws/packages" "$tmp/pnpmhome"
  export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
  cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$ws/"
  if grep -qE "^  ${pending_catalog}:" "$root_mod/pnpm-workspace.yaml"; then cp "$root_mod/pnpm-workspace.yaml" "$ws/"
  else sed "s/^catalog:\$/catalog:\n  ${pending_catalog}: ${pending_version}/" "$root_mod/pnpm-workspace.yaml" > "$ws/pnpm-workspace.yaml"; fi
  cp -R "$pkg" "$ws/packages/format"; pk="$ws/packages/format"
  ins="$(cd "$ws" && timeout 200 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
  if [[ ! -d "$pk/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
  else
    pass "live: pnpm install --ignore-scripts into a scratch workspace"
    pm() { (cd "$pk" && timeout 90 pnpm exec "$@" 2>&1); }
    out="$(pm tsc -p tsconfig.json)" && pass "live: typecheck (tsc -p tsconfig.json) is clean" || fail "live: typecheck" "$(head -c 300 <<<"$out")"
    out="$(pm vitest run)"; rc=$?
    summary_line="$(grep -E 'Tests +[0-9]+' <<<"$out" | head -n 1 | sed 's/^ *//')"
    [[ $rc -eq 0 ]] && pass "live: vitest run is green ($summary_line)" || fail "live: vitest run" "$(grep -E 'FAIL|Error' <<<"$out" | head -n 3 | head -c 300)"
    for z in America/Argentina/Buenos_Aires Asia/Kolkata UTC; do
      out="$(cd "$pk" && TZ="$z" timeout 90 pnpm exec vitest run test/date.test.ts 2>&1)" && pass "live: date tests green under TZ=$z" || fail "live: date tests under TZ=$z" "$(head -c 200 <<<"$out")"
    done

    # mutate <name> <file under the package> <test files> <failing-test regex> <old> <new>
    mutate() {
      local name="$1" file="$pk/$2" tests="$3" must="$4" old="$5" new="$6" c m
      cp "$file" "$tmp/orig.bak"
      c="$(pm vitest run $tests)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      if ! python3 -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if s.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, new))' "$file" "$old" "$new"; then
        fail "mutant $name: the patch did not apply exactly once"; cp "$tmp/orig.bak" "$file"; return
      fi
      if cmp -s "$file" "$tmp/orig.bak"; then fail "mutant $name: the patch did not change the file"; return; fi
      m="$(pm vitest run $tests)"; mrc=$?
      cp "$tmp/orig.bak" "$file"
      [[ $mrc -ne 0 ]] && grep -Eq -- "(FAIL|×).*($must)" <<<"$m" && echo "MUTATION-RED: $name"
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/ ($(grep -cE '^ *(FAIL|×)' <<<"$m") failing lines)"; fi
    }
    mutate "rounding through Number().toFixed" src/round.ts "test/properties.test.ts" "2\\. digits round-trip" \
      "  if (frac.length <= maxFrac) return { int, frac };" \
      "  { const s = Number(int + '.' + frac).toFixed(maxFrac); const dot = s.indexOf('.'); return dot < 0 ? { int: s, frac: '' } : { int: s.slice(0, dot), frac: s.slice(dot + 1) }; }"
    mutate "exponent accepted by the grammar" src/grammar.ts "test/decimal.test.ts" "1e5" \
      "const DECIMAL = /^(-?)(0|[1-9][0-9]*)(?:\\.([0-9]+))?\$/;" \
      "const DECIMAL = /^(-?)(0|[1-9][0-9]*)(?:\\.([0-9]+))?(?:[eE][+-]?[0-9]+)?\$/;"
    mutate "half-even and half-up swapped" src/round.ts "test/decimal.test.ts test/properties.test.ts" "half-even|half-up|4\\. the result equals" \
      "  return mode === 'half-up' ? true : lastKept % 2 === 1;" \
      "  return mode === 'half-up' ? lastKept % 2 === 1 : true;"
    mutate "grouping size hard-coded to 3" src/locale.ts "test/decimal.test.ts" "en-IN" \
      "const secondary = pieces.length >= 3 ? (pieces[pieces.length - 2] ?? primary) : primary;" \
      "const secondary = 3;"
    mutate "timeZone defaults to the ambient zone" src/date.ts "test/date.test.ts" "outputs do not depend on it" \
      "const o: Intl.DateTimeFormatOptions = { timeZone: options.timeZone };" \
      "const o: Intl.DateTimeFormatOptions = {};"
    mutate "currency fraction digits hard-coded to 2" src/money.ts "test/money.test.ts" "USD 2, JPY 0, KWD 3" \
      "const digits = resolved.maximumFractionDigits;" \
      "const digits = 2;"
    mutate "negative zero keeps its minus" src/number.ts "test/decimal.test.ts" "negative zero" \
      "  if (body.zero) return 'none';" \
      "  if (false) return 'none';"
    mutate "carry through all nines dropped" src/round.ts "test/decimal.test.ts" "carry" \
      "  if (i === 0) return '1' + '0'.repeat(d.length);" \
      "  if (i === 0) return '0'.repeat(d.length);"
    mutate "money borrows the plain-number separators" src/money.ts "test/money.test.ts" "fr-CH CHF" \
      "numberSymbols(options.locale, style), true)" \
      "numberSymbols(options.locale), true)"
    mutate "decimal sign loses its bidi mark" src/locale.ts "test/rtl.test.ts" "ar-EG" \
      "prefix: join(parts.slice(0, Math.max(first, 0))), suffix" \
      "prefix: join(parts.slice(0, Math.max(first, 0))).replace(/[\u200e\u200f\u061c]/g, ''), suffix"
    mutate "orPlaceholder throws on null again" src/types.ts "test/robust.test.ts" "orPlaceholder" \
      "  try {
    if (typeof result === 'object' && result !== null && result.ok === true && typeof result.text === 'string') return result.text;
  } catch {
    // a hostile object (a getter that throws) is not a result: fall through to the placeholder
  }
  return typeof placeholder === 'string' ? placeholder : PLACEHOLDER;" \
      "  return result.ok ? result.text : placeholder;"
    mutate "an option getter that throws propagates" src/types.ts "test/robust.test.ts" "formatDecimal|formatMoney|cannot be read" \
      "  } catch {
    return undefined;" \
      "  } catch (e) {
    throw e;"
    mutate "guard: an added (+digits).toString() path" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (s: string): string => (+s).toString();"
    mutate "guard: a toFixed on a new line" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (s: string): string => s
  .toFixed(2);"
    mutate "guard: an extra allow entry without bumping the count" test/guard.test.ts "test/guard.test.ts" "exactly the expected number" \
      "why: 'parity of one ASCII digit (half-even)' }," \
      "why: 'parity of one ASCII digit (half-even)' },
  { file: 'round.ts', kind: 'math', text: 'Math.round', line: 'x', why: 'mutant' },"
    # ---- second review (T29b): percent symbols and minimum grouping, the Intl rule, options
    mutate "percent borrows the plain-number grouping" src/percent.ts "test/percent.test.ts" "mr-IN" \
      "numberSymbols(options.locale, style), true)" \
      "numberSymbols(options.locale), true)"
    mutate "minimum grouping learned from the 1000 sample" src/locale.ts "test/percent.test.ts" "es-ES" \
      "hasGroup(percent ? auto.formatToParts(10) : auto.formatToParts(1000))" \
      "hasGroup(auto.formatToParts(1000))"
    mutate "guard: formatMoney hands the amount to Intl" src/money.ts "test/guard.test.ts" "every finding in src" \
      "  return okText(applyTemplate(learnTemplates(options.locale, style), p.value, body, r.sign));" \
      "  return okText(new Intl.NumberFormat(options.locale, style).format(amount as never));"
    mutate "guard: a formatToParts(value) added in number.ts" src/number.ts "test/guard.test.ts" "every finding in src" \
      "const SIGNS: readonly string[] = ['auto', 'always'];" \
      "const SIGNS: readonly string[] = ['auto', 'always'];
export const leak = (nf: Intl.NumberFormat, v: string): Intl.NumberFormatPart[] => nf.formatToParts(v as never);"
    mutate "guard: an allowed token swapped for the same token on another line" src/number.ts "test/guard.test.ts" "every finding in src" \
      "const min = gmin ?? Math.min(defMin, gmax ?? defMax);" \
      "const min = gmin ?? Math.min(defMax, gmax ?? defMax);"
    mutate "guard: x | 0 added" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (n: number): number => n | 0;"
    # ---- the allow-list rule for the globals (a deny-list of spellings let the first three through in review of the sibling)
    mutate "guard: Number.parseFloat added to src" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (s: string): number => Number.parseFloat(s);"
    mutate "guard: Number.parseInt added to src" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (s: string): number => Number.parseInt(s, 10);"
    mutate "guard: xs.map(Number) added to src" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (xs: string[]): number[] => xs.map(Number);"
    mutate "guard: JSON.parse added to src" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (s: string): unknown => JSON.parse(s);"
    mutate "guard: BigInt(s) added to src" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (s: string): bigint => BigInt(s);"
    mutate "guard: the allow-list replaced by the old deny-list (.map(Number) passes again)" test/guard.test.ts "test/guard.test.ts" "allow-list of globals" \
      "if (!isMember && (tok.text === 'Number' || tok.text === 'String' || tok.text === 'JSON') && !(tok.text !== 'JSON' && callNext)) {" \
      "if (!isMember && tok.text === 'Number' && dotNext && /^parse/.test(member)) {"
    mutate "an option is read twice" src/types.ts "test/options.test.ts" "reads every option once" \
      "      out[k] = v;" \
      "      out[k] = (options as Record<string, unknown>)[k];"
    mutate "an unknown option key is ignored" src/types.ts "test/options.test.ts" "unknown option key|typo or a foreign key" \
      "    if (Object.keys(options).some((k) => !keys.includes(k))) return undefined;" \
      "    void keys;"
    mutate "formatNum without options is bad-locale again" src/number.ts "test/options.test.ts test/num.test.ts" "formatNum without an options|locales and sign display" \
      "readOptions<NumOptions>(options, { locale: checkedLater, signDisplay: SIGN_CHECK, grouping: isBoolean });" \
      "readOptions<NumOptions>(options ?? {}, { locale: checkedLater, signDisplay: SIGN_CHECK, grouping: isBoolean });"
    # ---- third review (T29b): the five Intl method names are reserved identifiers, minimum grouping 3
    mutate "guard: a destructured bound format escapes the dot rule" src/locale.ts "test/guard.test.ts" "every finding in src" \
      "const hasGroup = (parts: Intl.NumberFormatPart[]): boolean => parts.some((p) => p.type === 'group');" \
      "const hasGroup = (parts: Intl.NumberFormatPart[]): boolean => parts.some((p) => p.type === 'group');
export const bound = (nf: Intl.NumberFormat): ((v: never) => string) => { const { format } = nf; return format; };"
    mutate "guard: a computed nf['format'] access added" src/money.ts "test/guard.test.ts" "every finding in src" \
      "  const resolved = new Intl.NumberFormat(options.locale, style).resolvedOptions();" \
      "  const resolved = new Intl.NumberFormat(options.locale, style).resolvedOptions();
  void (new Intl.NumberFormat(options.locale, style) as unknown as Record<string, () => string>)['format'];"
    mutate "guard: the identifier rule reverted to after-a-dot only" test/guard.test.ts "test/guard.test.ts" "reserved identifiers" \
      "if (!dotBefore && INTL_MEMBERS.has(tok.text)) add('intlname'" \
      "if (false && INTL_MEMBERS.has(tok.text)) add('intlname'"
    mutate "guard: the exact-string rule removed" test/guard.test.ts "test/guard.test.ts" "reserved identifiers" \
      "(tok.kind === 'str' || tok.kind === 'tpl') && INTL_MEMBERS.has(tok.raw ?? '')" \
      "(tok.kind === 'str' || tok.kind === 'tpl') && false"
    mutate "minimum grouping 3 becomes 2" src/locale.ts "test/mingrouping.test.ts" "ee" \
      "  return 3;
}" \
      "  return 2;
}"
    # ---- fourth review (T29b): the guard scans what the compiler builds; the README counts; own-only options
    mutate "guard: the walk back to the top level of src only" test/guard.test.ts "test/guard.test.ts" "tree walk" \
      "else if (e.isDirectory()) visit(key);" \
      "else if (e.isDirectory()) void key;"
    mutate "guard: .mts dropped from the extension set" test/guard.test.ts "test/guard.test.ts" "tree walk" \
      "['.ts', '.mts', '.cts', '.tsx']" \
      "['.ts', '.cts', '.tsx']"
    mutate "guard: JavaScript sources no longer refused" test/guard.test.ts "test/guard.test.ts" "tree walk" \
      "REFUSED_EXT.some((x) => e.name.toLowerCase().endsWith(x))" \
      "false"
    mutate "guard: symlinks followed instead of refused" test/guard.test.ts "test/guard.test.ts" "tree walk" \
      "if (e.isSymbolicLink()) refused.push" \
      "if (false) refused.push"
    mutate "the owned README line money matrix is wrong" README.md "test/readme.test.ts" "owned line" \
      "money 33 locales" \
      "money 34 locales"
    mutate "an inherited option key is honoured again" src/types.ts "test/ownoptions.test.ts" "inherited maxFractionDigits" \
      "      if (v === undefined || !Object.prototype.hasOwnProperty.call(options, k)) continue;" \
      "      if (v === undefined) continue;"
    # ---- fifth review (T29b): an import that leaves src/, the pinned tsconfig/scripts, the owned README line
    mutate "guard: money.ts imports ../extra/fast.ts" src/money.ts "test/guard.test.ts" "every finding in src" \
      "import { parseDecimal } from './grammar.ts';" \
      "import { fast } from '../extra/fast.ts';
import { parseDecimal } from './grammar.ts';"
    mutate "guard: index.ts re-exports from ../extra/fast.ts" src/index.ts "test/guard.test.ts" "every finding in src" \
      "export { formatMoney } from './money.ts';" \
      "export { formatMoney } from './money.ts';
export { fast } from '../extra/fast.ts';"
    mutate "guard: money.ts imports ../test/helper.ts" src/money.ts "test/guard.test.ts" "every finding in src" \
      "import { parseDecimal } from './grammar.ts';" \
      "import { helper } from '../test/helper.ts';
import { parseDecimal } from './grammar.ts';"
    mutate "guard: the specifier rule removed" test/guard.test.ts "test/guard.test.ts" "specifiers: relative inside|reviewer's patch" \
      "if (kind !== null) out.push({ kind, text: s, line });" \
      "void kind;"
    mutate "guard: the bare-import rule removed" test/guard.test.ts "test/guard.test.ts" "specifiers: relative inside" \
      "return BARE_ALLOW.includes(spec) ? null : 'import-bare';" \
      "return null;"
    mutate "guard: the export * fix reverted" test/guard.test.ts "test/guard.test.ts" "specifiers: relative inside" \
      "['function', 'yield', 'async', 'export', 'import']" \
      "['function', 'yield', 'async']"
    mutate "guard: a climb above src/ is allowed when it re-enters" test/guard.test.ts "test/guard.test.ts" "specifiers: relative inside" \
      "if (stack.length === 0) return 'import-outside-src';" \
      "if (stack.length === 0) continue;"
    mutate "guard: the tsconfig extends pin removed" test/guard.test.ts "test/guard.test.ts" "tsconfig check refuses" \
      "if (t.extends !== TSCONFIG_EXTENDS) out.push" \
      "if (false) out.push"
    mutate "the package tsconfig extends another base" tsconfig.json "test/guard.test.ts" "tsconfig builds only" \
      "../../tsconfig.base.json" \
      "../../tsconfig.base"
    mutate "the typecheck script text is widened" package.json "test/guard.test.ts" "scripts equal the shipped" \
      "tsc -p tsconfig.json" \
      "tsc -p tsconfig.build.json"
    mutate "a README count outside the owned line" README.md "test/readme.test.ts" "anywhere else a number" \
      "the locales listed in \`test/percent.test.ts\` x integer" \
      "the 65 locales listed in \`test/percent.test.ts\` x integer"
    mutate "a spelled-out README count outside the owned line" README.md "test/readme.test.ts" "anywhere else a number" \
      "money over the locales, currencies" \
      "money over sixty-five locales, currencies"
    mutate "the owned README line is wrong" README.md "test/readme.test.ts" "owned line" \
      "percent 65 locales." \
      "percent 66 locales."
    mutate "the owned README line is gone" README.md "test/readme.test.ts" "owned line" \
      "Cross-check sizes: money" \
      "Sizes of the cross-check: money"
    # ---- sixth review (T29b): template substitutions, the count rule, member calls, the two pins
    mutate "guard: a unary + first inside a template substitution (money.ts)" src/money.ts "test/guard.test.ts" "every finding in src" \
      "  return okText(applyTemplate(learnTemplates(options.locale, style), p.value, body, r.sign));" \
      '  return okText(`${+amount}`);'
    mutate "guard: a template head is a value again (the opener fix reverted)" test/guard.test.ts "test/guard.test.ts" "scanner finds each rule" \
      "return x.kind !== 'tpl' || x.opens !== true;" \
      "return true;"
    mutate "guard: a template head allows a regex again" test/guard.test.ts "test/guard.test.ts" "scanner finds each rule" \
      "if (p.kind === 'tpl') return p.opens === true;" \
      "if (p.kind === 'tpl') return false;"
    mutate "guard: x.require(...) is flagged as an import again" test/guard.test.ts "test/guard.test.ts" "specifiers: relative inside" \
      "if (memberCall) return;" \
      "void memberCall;"
    mutate "guard: the scripts pin body emptied" test/guard.test.ts "test/guard.test.ts" "scripts check refuses" \
      "for (const [k, v] of Object.entries(SHIPPED_SCRIPTS)) if (have[k] !== v) out.push" \
      "for (const [k, v] of Object.entries(SHIPPED_SCRIPTS)) if (false) out.push"
    mutate "guard: the extra-script pin removed" test/guard.test.ts "test/guard.test.ts" "scripts check refuses" \
      "if (!(k in SHIPPED_SCRIPTS)) out.push" \
      "if (false) out.push"
    mutate "guard: the required-files check body emptied" test/guard.test.ts "test/guard.test.ts" "required-files check names" \
      "return REQUIRED_TESTS.filter((n) => !have.includes(n));" \
      "return [];"
    mutate "README rule: the window narrowed to two words" test/readme.test.ts "test/readme.test.ts" "claim detector sees" \
      "export const WINDOW = 4;" \
      "export const WINDOW = 2;"
    mutate "README rule: a version counts as a number again" test/readme.test.ts "test/readme.test.ts" "claim detector sees" \
      "w.replace(/\\d+(?:\\.\\d+)+/g, '')" \
      "w"
    mutate "README rule: dozen removed from the number words" test/readme.test.ts "test/readme.test.ts" "claim detector sees" \
      "'hundred', 'dozen', 'dozens', 'score'" \
      "'hundred'"
    # ---- T29b warnings: the keyword list, the postfix `!`, the control-statement head, declarations named import/require,
    # the alias after a template head, the README pin and the decimal-version rule
    mutate "guard: await removed from the expression-position keywords" test/guard.test.ts "test/guard.test.ts" "sign after an expression-position keyword" \
      "'else', 'do', 'await', 'yield']" \
      "'else', 'do', 'yield']"
    mutate "guard: a postfix non-null ! is an opener again" test/guard.test.ts "test/guard.test.ts" "sign after an expression-position keyword" \
      "x.text === '!' ? endsValue(k - 1) : CLOSERS" \
      "x.text === '!' ? false : CLOSERS"
    mutate "guard: the if/while/for/with head is not tracked" test/guard.test.ts "test/guard.test.ts" "sign after an expression-position keyword" \
      "if (head && t[o - 2]?.text !== '.' && t[o - 2]?.text !== '?.') headClose.add(k);" \
      "void head;"
    mutate "guard: a declaration named import/require is flagged again" test/guard.test.ts "test/guard.test.ts" "specifiers: relative inside" \
      "if (typed && [':', '{'].includes(t[close + 1]?.text ?? '')) return;" \
      "void typed;"
    mutate "guard: the alias after a template head is not flagged" test/guard.test.ts "test/guard.test.ts" "value handed to Intl is a finding" \
      "|| prev?.opens === true) add('intl', chain, tok.line);" \
      ") add('intl', chain, tok.line);"
    mutate "README pin: the displayed-digits phrase is wrong" README.md "test/readme.test.ts" "owned line" \
      "integer parts of 1 to 9 digits as shown on screen" \
      "integer parts of 1 to 8 digits as shown on screen"
    mutate "README rule: a decimal before a stem is a version again" test/readme.test.ts "test/readme.test.ts" "claim detector sees" \
      "return after !== undefined && isStemWord(after) && !isName;" \
      "return false;"
    mutate "README rule: a name before a decimal no longer makes it a version" test/readme.test.ts "test/readme.test.ts" "claim detector sees" \
      "return after !== undefined && isStemWord(after) && !isName;" \
      "return after !== undefined && isStemWord(after);"
    # addfile <name> <path under the package> <content>: a NEW source file, control GREEN first, removed afterwards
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
    addfile "a nested src/sub/x.ts hands a value to Intl" src/sub/x.ts "export const viaIntl = (l: string, v: string): string => new Intl.NumberFormat(l).format(v);"
    addfile "a src/y.mts hands a value to Intl" src/y.mts "export const viaIntl = (l: string, v: string): string => new Intl.NumberFormat(l).format(v);"
    addfile "an extra tsconfig.build.json beside tsconfig.json" tsconfig.build.json '{ "extends": "../../tsconfig.base.json", "include": ["src", "../other"] }' "scripts equal the shipped"
    addfile "a src file takes a value past the type checker with an any assertion" src/cast-any.ts "export const isZero = (x: unknown): boolean => (x as any) == 0;"
    addfile "a src file builds a typed array from a double assertion" src/cast-double.ts "export const arr = (x: string): Float64Array => new Float64Array([x] as unknown as number[]);"
    addfile "a src file reads a date string with Date.parse" src/date-parse.ts "export const ms = (s: string): number => Date.parse(s);"
    # ---- review close: the README's new-member steps, the member list, the optional-call text, the cast rule
    mutate "guard: the README list of allowed members swaps one member" README.md "test/guard.test.ts" "README list of allowed global members" \
      '`Number.isNaN`, `String.fromCharCode`' \
      '`Number.isFinite`, `String.fromCharCode`'
    mutate "guard: the only use of Number.isNaN is removed from src" src/date.ts "test/guard.test.ts" "GLOBAL_MEMBERS entry is still used" \
      "if (Number.isNaN(instant.getTime())) return failWith('bad-instant');" \
      "if (instant.getTime() !== instant.getTime()) return failWith('bad-instant');"
    mutate "guard: Name?.member is no member access again (only the ?. path decides)" test/guard.test.ts "test/guard.test.ts" "optional call or index" \
      "const dotNext = (next?.text === '.' || next?.text === '?.') && t[i + 2]?.kind === 'id';" \
      "const dotNext = next?.text === '.' && t[i + 2]?.kind === 'id';"
    mutate "guard: Number?.(x) prints a half member again" test/guard.test.ts "test/guard.test.ts" "optional call or index" \
      "const dotNext = (next?.text === '.' || next?.text === '?.') && t[i + 2]?.kind === 'id';" \
      "const dotNext = next?.text === '.' || next?.text === '?.';"
    mutate "guard: JSON( is reported twice again (the dead line restored)" test/guard.test.ts "test/guard.test.ts" "optional call or index" \
      "      // \`Date.parse\` / \`Date.UTC\` read a string" \
      "      if (!isMember && tok.text === 'JSON' && callNext) add('global', 'JSON', tok.line);
      // \`Date.parse\` / \`Date.UTC\` read a string"
    mutate "guard: the any rule removed" test/guard.test.ts "test/guard.test.ts" "a cast that hides a type" \
      "if (!dotBefore && tok.text === 'any' && !key) add('cast', 'any', tok.line);" \
      "void dotBefore;"
    mutate "guard: the assertion allow-list removed (any other as T passes)" test/guard.test.ts "test/guard.test.ts" "ALLOW-LIST of assertions" \
      "if (tok.text === 'as' && !dotBefore && next?.text !== 'const'" \
      "if (false && tok.text === 'as' && !dotBefore && next?.text !== 'const'"
    mutate "guard: the comment-directive rule removed" test/guard.test.ts "test/guard.test.ts" "ALLOW-LIST of assertions" \
      "if (m) add('directive', m[0], c.line);" \
      "void m;"
    mutate "guard: the type-guard rule removed" test/guard.test.ts "test/guard.test.ts" "ALLOW-LIST of assertions" \
      "if (tok.text === 'is' && prev?.kind === 'id'" \
      "if (false && tok.text === 'is' && prev?.kind === 'id'"
    mutate "guard: the angle-bracket assertion rule removed" test/guard.test.ts "test/guard.test.ts" "ALLOW-LIST of assertions" \
      "if (tok.text === '<' && next?.text !== 'any'" \
      "if (false && tok.text === '<' && next?.text !== 'any'"
    mutate "guard: an import rename counted as an assertion" test/guard.test.ts "test/guard.test.ts" "ALLOW-LIST of assertions" \
      "&& prev?.text !== '*' && !key && !inClause(i)) add(" \
      "&& prev?.text !== '*' && !key) add("
    mutate "guard: an object key named any counted as the type" test/guard.test.ts "test/guard.test.ts" "the identifier" \
      "const key = (prev?.text === '{'" \
      "const key = false && (prev?.text === '{'"
    mutate "guard: the double-assertion rule removed" test/guard.test.ts "test/guard.test.ts" "a cast that hides a type" \
      "if (tok.text === 'as' && next?.text === 'unknown' && t[i + 2]?.text === 'as') add('cast', 'as unknown as', tok.line);" \
      "void next;"
    mutate "guard: the Date.parse rule removed" test/guard.test.ts "test/guard.test.ts" "a cast that hides a type" \
      "(member === 'parse' || member === 'UTC')) add(" \
      "(false)) add("
    # ---- third review (format guard): every option of every formatter is checked; Array / Reflect; a key named as; nested >>
    mutate "option grouping unchecked in formatDecimal (a wrong value is read as the default)" src/number.ts "test/optionchecks.test.ts" "grouping" \
      "{ ...FRACTION_CHECKS, grouping: isBoolean }" \
      "{ ...FRACTION_CHECKS, grouping: checkedLater }"
    mutate "option grouping unchecked in formatNum" src/number.ts "test/optionchecks.test.ts" "grouping" \
      "signDisplay: SIGN_CHECK, grouping: isBoolean }" \
      "signDisplay: SIGN_CHECK, grouping: checkedLater }"
    mutate "a null option is read as absent (the default) again" src/types.ts "test/optionchecks.test.ts" "wrong-typed pool" \
      "      if (v === undefined || !Object.prototype.hasOwnProperty.call(options, k)) continue;" \
      "      if (v === undefined || v === null || !Object.prototype.hasOwnProperty.call(options, k)) continue;"
    mutate "option currencyDisplay unchecked in formatMoney (null reads as the default)" src/money.ts "test/optionchecks.test.ts" "currencyDisplay" \
      "currencyDisplay: oneOf(DISPLAYS) })" \
      "currencyDisplay: checkedLater })"
    mutate "option dateStyle unchecked in formatCalendarDate" src/date.ts "test/optionchecks.test.ts" "dateStyle" \
      "{ locale: checkedLater, dateStyle: oneOf(STYLES) })" \
      "{ locale: checkedLater, dateStyle: checkedLater })"
    mutate "guard: an Array.isArray(v) && v[0] > 0 added to src" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (v: unknown): boolean => Array.isArray(v) && v[0] > 0;"
    mutate "guard: a Reflect.get(o, 'k') > 0 added to src" src/types.ts "test/guard.test.ts" "every finding in src" \
      "export const PLACEHOLDER = '\u2014';" \
      "export const PLACEHOLDER = '\u2014';
export const leak = (o: object): boolean => Reflect.get(o, 'k') > 0;"
    mutate "guard: the Array / Reflect rule removed" test/guard.test.ts "test/guard.test.ts" "Array and Reflect hand back" \
      "if (!isMember && (tok.text === 'Reflect' ||" \
      "if (false && !isMember && (tok.text === 'Reflect' ||"
    mutate "guard: a key named as counted as the keyword again" test/guard.test.ts "test/guard.test.ts" "ALLOW-LIST of assertions" \
      "&& !key && !inClause(i)) add(" \
      "&& !inClause(i)) add("
    mutate "guard: a nested >> in type arguments read as a shift again" test/guard.test.ts "test/guard.test.ts" "nested type arguments" \
      "if (BITWISE.has(tok.text) && !typeClose.has(i)) add(" \
      "if (BITWISE.has(tok.text)) add("
    # the compile-time coverage: an option added to an options type without a check (and a table row) is a type error, not a silent gap
    pm tsc -p tsconfig.json >/dev/null && tsc_ok=1 || tsc_ok=0
    cp "$pk/src/number.ts" "$tmp/number.bak"
    python3 -I -B -c 'import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
a = "  readonly signDisplay?: SignDisplay;\n}\nexport interface DecimalOptions"
if s.count(a) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(a, "  readonly signDisplay?: SignDisplay;\n  readonly zzNew?: boolean;\n}\nexport interface DecimalOptions"))' "$pk/src/number.ts" || tsc_ok=0
    out="$(pm tsc -p tsconfig.json)"; trc=$?
    cp "$tmp/number.bak" "$pk/src/number.ts"
    if [[ $tsc_ok -ne 1 ]]; then fail "mutant option added without a check: control (typecheck) is not green or the patch did not apply"
    elif [[ $trc -eq 0 ]]; then fail "mutant option added without a check: typecheck stayed GREEN"
    elif ! grep -q 'optionchecks.test.ts' <<<"$out" || ! grep -q 'src/number.ts' <<<"$out"; then fail "mutant option added without a check: RED, but not in both the checks record and the test table" "$(head -c 240 <<<"$out")"
    else pass "mutant option added without a check: typecheck control GREEN, mutant RED in src/number.ts and test/optionchecks.test.ts"; fi
    [[ $tsc_ok -eq 1 && $trc -ne 0 ]] && grep -q 'optionchecks.test.ts' <<<"$out" && grep -q 'src/number.ts' <<<"$out" && echo "MUTATION-RED: option-added-without-check"
    # followdoc: the README's "new member" steps, followed literally on the scratch copy. A use of Number.MAX_SAFE_INTEGER is a
    # finding; the ALLOW entry's file, kind, text and line are PARSED from the finding the test prints (not typed here); the
    # four states: bare RED in the finding test, entry without the count bump RED in the count test, entry plus bump GREEN,
    # count bump without the entry RED in the finding test again
    followdoc() {
      local f="$pk/src/limits.ts" g="$pk/test/guard.test.ts" line c m1 m2 m3 m4 r1 r2 r3 r4
      line='export const top = Number.MAX_SAFE_INTEGER;'
      c="$(pm vitest run test/guard.test.ts)"; crc=$?
      if [[ $crc -ne 0 ]]; then fail "README steps: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"$c" | head -n 2 | head -c 200)"; return; fi
      cp "$g" "$tmp/guard.bak"
      printf '%s\n' "$line" > "$f"
      m1="$(pm vitest run test/guard.test.ts)"; r1=$?
      # edit_allow entry <vitest output>: append the entry copied from the printed finding; edit_allow count: bump ALLOW_COUNT
      edit_allow() { python3 -I -B -c 'import json, re, sys
p, mode, out = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if mode == "entry":
    out = re.sub(r"\x1b\[[0-9;]*m", "", out)
    m = re.search(r"^[^\"\n]*(\"limits\.ts:[0-9]+ .*\"),?[ \t\r]*$", out, re.M)
    if m is None: sys.exit(3)
    f = re.match(r"^(\S+?):[0-9]+ (\S+) \"(.*)\" \| (.*)$", json.loads(m.group(1)), re.S)
    if f is None: sys.exit(3)
    file, kind, text, src = f.groups()
    q = lambda x: "\x27" + x.replace("\\", "\\\\").replace("\x27", "\\\x27") + "\x27"
    a = "];\nexport const ALLOW_COUNT = "
    if s.count(a) != 1: sys.exit(3)
    s = s.replace(a, "  { file: %s, kind: %s, text: %s, line: %s, why: %s },\n" % (q(file), q(kind), q(text), q(src), q("a documented one-off")) + a)
else:
    m = re.search(r"export const ALLOW_COUNT = ([0-9]+);", s)
    if m is None: sys.exit(3)
    s = s.replace(m.group(0), "export const ALLOW_COUNT = " + str(int(m.group(1)) + 1) + ";")
open(p, "w", encoding="utf-8").write(s)' "$g" "$1" "$m1"; }
      edit_allow entry || { fail "README steps: the ALLOW entry could not be taken from the printed finding" "$(printf '%s' "$m1" | grep -n 'limits' | head -5 | cat -v | cut -c1-300)"; cp "$tmp/guard.bak" "$g"; rm -f "$f"; return; }
      m3="$(pm vitest run test/guard.test.ts)"; r3=$?
      edit_allow count || { fail "README steps: the count bump did not apply"; cp "$tmp/guard.bak" "$g"; rm -f "$f"; return; }
      m2="$(pm vitest run test/guard.test.ts)"; r2=$?
      cp "$tmp/guard.bak" "$g"
      edit_allow count || { fail "README steps: the count bump did not apply"; cp "$tmp/guard.bak" "$g"; rm -f "$f"; return; }
      m4="$(pm vitest run test/guard.test.ts)"; r4=$?
      cp "$tmp/guard.bak" "$g"; rm -f "$f"
      if [[ $r1 -eq 0 ]]; then fail "README steps: a use of Number.MAX_SAFE_INTEGER is not a finding"
      elif ! grep -Eq -- "(FAIL|×).*every finding in src" <<<"$m1"; then fail "README steps: the bare use is RED, but not in the finding test"
      elif [[ $r3 -eq 0 ]]; then fail "README steps: the entry without the count bump stayed GREEN"
      elif ! grep -Eq -- "(FAIL|×).*ALLOW has exactly" <<<"$m3"; then fail "README steps: the entry without the bump is RED, but not in the count test"
      elif [[ $r2 -ne 0 ]]; then fail "README steps: the entry plus the count bump is not green" "$(grep -E 'FAIL|×' <<<"$m2" | head -n 2 | head -c 240)"
      elif [[ $r4 -eq 0 ]]; then fail "README steps: the count bump without the entry stayed GREEN"
      elif ! grep -Eq -- "(FAIL|×).*every finding in src" <<<"$m4"; then fail "README steps: the bump without the entry is RED, but not in the finding test"
      else pass "README steps: entry parsed from the printed finding; RED bare, RED with no bump, GREEN with entry and bump, RED with the bump and no entry"; fi
    }
    followdoc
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
    dropfile "test/readme.test.ts deleted" readme.test.ts
    # typecheck bites: a type error in src is RED, the clean tree was GREEN above
    printf "export const bad: number = 'a';\n" > "$pk/src/zz-type-error.ts"
    out="$(pm tsc -p tsconfig.json)" && fail "mutant type error: typecheck stayed GREEN" || pass "mutant type error in src: typecheck control GREEN, mutant RED"
    grep -q 'error TS' <<<"$out" && echo "MUTATION-RED: type-error-in-src"
    rm -f "$pk/src/zz-type-error.ts"
  fi
fi

summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"; echo "$summary"
[[ $((ok + bad)) -gt 0 ]] || exit 2
[[ $bad -eq 0 ]]
