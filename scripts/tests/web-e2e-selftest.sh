#!/usr/bin/env bash
# web-e2e-selftest.sh -- the browser test tier of the web-react `web` application (prod-new/modules/web-react/apps/web/e2e).
# The default run is hermetic: text checks only, no network, no node, no browser. It proves the runner configuration keeps its
# flake and focus policy (forbidOnly, retries 0, failOnFlakyTests, three viewport projects, no reused server), the flow manifest
# and the spec tags agree, no spec is focused or skipped, the `e2e` script and the runner pin have the right shape, the README has
# its section, its steps and no brand name in prose; each rule is proven on a mutated copy (a copy that breaks it must FAIL).
# WEB_E2E_LIVE=1 adds the live section. It EXPECTS to run inside the browser test runner's own official image (the one whose tag
# matches the pinned version), as that image's non-root user, with node >=24 <27 and pnpm 10.34.3: it checks for the browsers and
# SKIPs when they are absent, it never downloads one. It builds a scratch workspace (monorepo-root files, the five sibling
# packages, the app), injects the runner's catalog line in scratch, `pnpm install --ignore-scripts`, builds the theme, runs
# `pnpm e2e` (type check + the whole tier) and the flow-coverage check, then MUTATES the app, the fake API and the specs, each
# proven RED for its stated reason after the SAME command ran GREEN unmutated (the control).
# PKG_SRC=<dir> tests another copy of the app. Final line: `<N> ok, <M> failed[, K skipped]`.
# Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
ds_pkgs="$here/prod-new/modules/design-system/packages"
wr_pkgs="$here/prod-new/modules/web-react/packages"
pkg="${PKG_SRC:-$here/prod-new/modules/web-react/apps/web}"
runner_pin="1.65.1"
image_tag="v1.65.1-noble"
orig_home="$HOME"

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$pkg/package.json" ]] || { echo "FAIL: no app at $pkg" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/web-e2e.XXXXXX")" || exit 2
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

# ---- hermetic rules, written once as a python checker that reads ONE app directory (so a mutated copy can be checked the same way)
checker="$tmp/check.py"
cat >"$checker" <<'PY'
import json, re, sys
app, pin, tag = sys.argv[1], sys.argv[2], sys.argv[3]
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
def read(rel):
    try: return open(app + "/" + rel).read()
    except OSError: return ""
import os
cfg = re.sub(r"//[^\n]*", "", read("playwright.config.ts"))
say("testDir: 'e2e'" in cfg and "testMatch: '**/*.spec.ts'" in cfg, "config: testDir is e2e and testMatch is the spec files")
say(bool(re.search(r"forbidOnly: true,", cfg)), "config: forbidOnly is true, always (not tied to an environment variable)")
say(bool(re.search(r"retries: 0,", cfg)), "config: retries is 0")
say(bool(re.search(r"failOnFlakyTests: true,", cfg)), "config: failOnFlakyTests is true")
say(bool(re.search(r"fullyParallel: true,", cfg)) and bool(re.search(r"workers: 2,", cfg)), "config: fullyParallel with a fixed 2 workers")
say(all(re.search(n + r": " + w + r"\b", cfg) for n, w in (("narrow", "360"), ("medium", "768"), ("wide", "1280"))) and cfg.count("browserName:") == 1 and "devices" not in cfg, "config: three viewport classes (360, 768, 1280) of ONE engine, plain viewport sizes, no device descriptors")
n_cmd = len(re.findall(r"^\s*command:", cfg, re.M))
say(n_cmd >= 3 and cfg.count("reuseExistingServer: false") == n_cmd and "reuseExistingServer: true" not in cfg, "config: every webServer (%d) says reuseExistingServer: false" % n_cmd)
say("trace: 'retain-on-failure'" in cfg and ".e2e-report/results.json" in cfg and "vite build" in cfg and "vite preview" in cfg and "env -u VITE_API_BASE_URL" in cfg, "config: trace retained on failure, the json report in .e2e-report, the production build served by `vite preview`, a second build without the API variable")
gi = read(".gitignore").split()
say(all(x in gi for x in (".e2e-out/", ".e2e-report/", "test-results/")), ".gitignore lists the tier's build output and report directories")
try: pj = json.loads(read("package.json"))
except ValueError: pj = {}
sc = pj.get("scripts", {})
say(sc.get("e2e") == "tsc -p e2e/tsconfig.json && playwright test" and "playwright" not in sc.get("test", "") and sc.get("typecheck") == "tsc -p tsconfig.json", "package.json: `e2e` type-checks e2e/ then runs the tier (no `||`, no `;`); `test` and `typecheck` are untouched")
say(pj.get("devDependencies", {}).get("@playwright/test") == "catalog:" and "@playwright/test" not in pj.get("dependencies", {}), "package.json: the runner is a devDependency spelled `catalog:`")
readme = read("README.md")
m = re.search(r"<!-- e2e-catalog-line -->\n```\n([^`]*)```", readme)
say(m is not None and m.group(1).strip() == '"@playwright/test": ' + pin, "README: the runner's catalog line is exactly the pinned version %s (exact, no range)" % pin)
say(readme.count("mcr.microsoft.com/playwright:") == readme.count("mcr.microsoft.com/playwright:" + tag) >= 1 and ("@playwright/test` " + pin) in readme, "README: the container recipe names the image tag %s that matches the pin" % tag)
specs = sorted(f for f in os.listdir(app + "/e2e") if f.endswith(".spec.ts")) if os.path.isdir(app + "/e2e") else []
manifest = read("e2e/flows.yaml")
ids = re.findall(r"^  - id: (\S+)\s*$", manifest, re.M)
body = {f: read("e2e/" + f) for f in specs}
tags = [t for f in specs for t in re.findall(r"@flow:([A-Za-z0-9_-]+)", re.sub(r"^//[^\n]*", "", body[f], flags=re.M))]
say(len(ids) >= 6 and len(set(ids)) == len(ids), "manifest: %d distinct flow ids" % len(ids))
say(all(i in tags for i in ids), "manifest: every flow id has a spec tagged with it" + ("" if all(i in tags for i in ids) else " (missing: %s)" % ", ".join(i for i in ids if i not in tags)))
say(all(t in ids for t in tags), "specs: every @flow tag names a flow of the manifest" + ("" if all(t in ids for t in tags) else " (unknown: %s)" % ", ".join(sorted(set(t for t in tags if t not in ids)))))
calls = sum(len(re.findall(r"^\s*test\(", re.sub(r"^//[^\n]*", "", b, flags=re.M), re.M)) for b in body.values())
tagged = sum(len(re.findall(r"\{ tag: '@(?:flow:[A-Za-z0-9_-]+|support)' \}", b)) for b in body.values())
say(calls > 0 and calls == tagged, "specs: every test() call carries a tag (%d calls, %d tagged)" % (calls, tagged))
bad = [f for f, b in body.items() if re.search(r"\.(only|skip|fixme|fail|slow)\b|\btest\.describe\.(only|skip)\b", re.sub(r"//[^\n]*", "", b))]
say(not bad, "specs: no .only / .skip / .fixme / .fail / .slow" + ("" if not bad else " (in %s)" % ", ".join(bad)))
flow_specs = [f for f in specs if "@flow:" in body[f]]
say(len(flow_specs) > 0 and all("from './support/fixtures.ts'" in body[f] and "from '@playwright/test'" not in body[f] for f in flow_specs), "specs: a flow spec imports test and expect from the shared fixture, never from the runner directly")
fx = read("e2e/support/fixtures.ts")
say(all(k in fx for k in ("page: async", "'console'", "'pageerror'", "'request'", "requests that left the two local origins", "settled(page, label)", "assertNoOverflow")), "fixture: the guarded `page` collects console and page errors and requests, checks the origins, and requires a checked state")
fk = read("e2e/support/fake-api.ts")
imports = re.findall(r"^import [^\n]*? from '([^']+)'", fk, re.M)
say(len(imports) >= 3 and all(i.startswith("node:") or i.startswith("./") for i in imports) and not re.search(r"JSON\.stringify\(\{", fk) and "loadRecorded" in fk, "fake API: node built-ins only, answers come from the recorded fixtures (no payload literal)")
ov = read("e2e/support/overflow.ts")
say(all(k in ov for k in ("scrollWidth", "clientWidth", "getBoundingClientRect", "data-scrollable", "document.fonts.ready")) and "export async function assertNoOverflow" in ov and "assertNoOverflow" in body.get("overflow.spec.ts", "") and "2000px" in body.get("overflow.spec.ts", ""), "overflow helper: page, box and clip checks, and a self-test with a 2000px element")
tc = read("e2e/tsconfig.json")
say('"extends": "../tsconfig.json"' in tc and "../playwright.config.ts" in tc, "e2e/tsconfig.json extends the app's and covers the config")
sec = re.search(r"^## Browser tests\n(.*?)(?=^## )", readme, re.M | re.S)
say(sec is not None, "README has a `## Browser tests` section")
text = sec.group(1) if sec else ""
steps = re.search(r"Adding a flow:\n\n(.*?)\n\nNot here yet", text, re.S)
st = re.findall(r"^\d+\. .*?(?=^\d+\. |\Z)", steps.group(1) + "\n", re.M | re.S) if steps else []
say(len(st) >= 5 and all("Checked by:" in s for s in st), "README: the steps for adding a flow are numbered and each says `Checked by:` (%d steps)" % len(st))
say(all(("| %s |" % i) in text for i in ids), "README: the flows table has every manifest id")
tail = text[text.find("Not here yet:"):] if "Not here yet:" in text else ""
say(all(k in tail for k in ("accessibility scan", "other browser engines", "visual comparison", "adversarial data", "gates and CI")), "README: `Not here yet` lists the scan, other engines, visual comparison, adversarial data and the wiring")
say(all(k in text for k in ("does NOT prove", "other browser engine", "real assistive technology", "visual appearance")), "README: says what the tier does NOT prove")
prose = re.sub(r"```.*?```", "", text + "\n" + manifest, flags=re.S)
prose = re.sub(r"`[^`\n]*`", "", prose)
hits = sorted(set(w.lower() for w in re.findall(r"\b(playwright|chromium|firefox|webkit|microsoft|docker|cypress|selenium|puppeteer|axe)\b", prose, re.I)))
say(not hits, "no brand or vendor product name in the README section's prose or the manifest" + ("" if not hits else " (found: %s)" % ", ".join(hits)))
junk = [r for r, d, f in os.walk(app + "/e2e") if any(x in (r + "/").split("/") for x in ("node_modules", "dist", "test-results"))]
say(not junk, "no generated directory inside e2e/")
print("\n".join(out))
PY

check() { python3 -I -B "$checker" "$1" "$runner_pin" "$image_tag"; }
out="$(check "$pkg")"; report "$out"

# ---- hermetic mutants: a copy that breaks one rule must FAIL that rule's line (the control copy must be all ok first)
mk_copy() { # <name> -> dir
  local d="$tmp/hm/$1"; mkdir -p "$d"
  cp "$pkg/playwright.config.ts" "$pkg/package.json" "$pkg/README.md" "$pkg/.gitignore" "$d/"
  cp -R "$pkg/e2e" "$d/e2e"
  echo "$d"
}
control_dir="$(mk_copy control)"
cout="$(check "$control_dir")"
if grep -q '^FAIL ' <<<"$cout"; then fail "hermetic control: the unmutated copy has failing lines" "$(grep '^FAIL ' <<<"$cout" | head -n 2 | head -c 240)"; else pass "hermetic control: an unmutated copy of the tier passes every rule"; fi
hmut() { # <name> <file> <old> <new> <expected FAIL substring>
  local d; d="$(mk_copy "$1")"
  if ! python3 -I -B - "$d/$2" "$3" "$4" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s: sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PY
  then fail "hermetic mutant $1: the patch did not apply"; return; fi
  local o fails; o="$(check "$d")"; fails="$(grep '^FAIL ' <<<"$o")"
  if [[ "$fails" == *"$5"* ]]; then pass "hermetic mutant: $1 is caught"; else fail "hermetic mutant: $1 went unnoticed" "expected a FAIL naming: $5"; fi
}
hmut "forbidOnly false" playwright.config.ts "forbidOnly: true," "forbidOnly: false," "forbidOnly"
hmut "forbidOnly tied to CI" playwright.config.ts "forbidOnly: true," "forbidOnly: !!process.env['CI']," "forbidOnly"
hmut "retries 1" playwright.config.ts "retries: 0," "retries: 1," "retries is 0"
hmut "failOnFlakyTests removed" playwright.config.ts "failOnFlakyTests: true," "" "failOnFlakyTests"
hmut "reused server" playwright.config.ts "reuseExistingServer: false," "reuseExistingServer: true," "reuseExistingServer"
hmut "a viewport class dropped" playwright.config.ts "medium: 768" "medium: 1024" "three viewport classes"
hmut "a second engine" playwright.config.ts "browserName: 'chromium' as const," "browserName: 'chromium' as const, extra: { browserName: 'x' }," "three viewport classes"
hmut "a focused test" e2e/account-summary.spec.ts "test('a dropped" "test.only('a dropped" ".only"
hmut "a skipped test" e2e/account-summary.spec.ts "test('404 says" "test.skip('404 says" ".only"
hmut "an untagged test" e2e/account-summary.spec.ts "{ tag: '@flow:F5' }, async" "async" "carries a tag"
hmut "a tag naming an unknown flow" e2e/account-summary.spec.ts "@flow:F6" "@flow:F9" "unknown: F9"
hmut "a flow with no spec" e2e/flows.yaml "states: [startup-error]" "states: [startup-error]
  - id: F7
    title: nothing tests this
    screen: nowhere
    states: [none]" "missing: F7"
hmut "the runner as a range" package.json '"@playwright/test": "catalog:"' '"@playwright/test": "^1.65.1"' "devDependency spelled"
hmut "the e2e script with ||" package.json "tsc -p e2e/tsconfig.json && playwright test" "playwright test || true" "package.json: \`e2e\`"
hmut "a brand name in the README prose" README.md "## Browser tests

" "## Browser tests

The Playwright tier. " "no brand"
hmut "a pin that drifted from the image tag" README.md "playwright:$image_tag" "playwright:v1.64.1-noble" "image tag"
hmut "the fake API importing a dependency" e2e/support/fake-api.ts "import { createServer } from 'node:http';" "import { createServer } from 'node:http';
import express from 'express';" "fake API"

# ---- live: scratch workspace, install, tier, flow coverage, mutants (inside the official image only)
if [[ -z "${WEB_E2E_LIVE:-}" ]]; then
  skip "live section (install, type check, the tier, flow coverage, mutants)" "WEB_E2E_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
elif [[ "$(id -u)" == "0" ]]; then
  skip "live section" "running as root: the browser must run as a non-root user (the official image provides one)"
else
  browsers="${PLAYWRIGHT_BROWSERS_PATH:-$orig_home/.cache/ms-playwright}"
  if [[ -z "$(find "$browsers" -maxdepth 1 -name 'chromium*' 2>/dev/null | head -n 1)" ]]; then
    skip "live section" "no browser build under $browsers: run this inside the official image (tag $image_tag); the suite never downloads a browser"
  else
    export PLAYWRIGHT_BROWSERS_PATH="$browsers" PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
    ws="$tmp/ws"; mkdir -p "$ws/packages" "$ws/apps" "$tmp/pnpmhome"
    export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
    live_start=$SECONDS
    cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$ws/"
    # the runner's catalog line is injected in scratch only (the workspace file does not carry it yet); a line it carries is kept
    if grep -qE '^  "?@playwright/test"?:' "$root_mod/pnpm-workspace.yaml"; then cp "$root_mod/pnpm-workspace.yaml" "$ws/pnpm-workspace.yaml"
    else awk -v pin="$runner_pin" '{ print } /^catalog:$/ { printf "  \"@playwright/test\": %s\n", pin }' "$root_mod/pnpm-workspace.yaml" >"$ws/pnpm-workspace.yaml"; fi
    for p in tokens theme ui; do cp -R "$ds_pkgs/$p" "$ws/packages/$p"; done
    for p in api-client format; do cp -R "$wr_pkgs/$p" "$ws/packages/$p"; done
    cp -R "$pkg" "$ws/apps/web"; pk="$ws/apps/web"
    ins="$(cd "$ws" && NODE_OPTIONS="--dns-result-order=ipv4first --no-network-family-autoselection" timeout 250 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
    if [[ ! -d "$pk/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
    else
      pass "live: pnpm install --ignore-scripts into a scratch workspace (strict catalog, minimumReleaseAge, strict peers), the runner from the injected catalog line"
      installed="$(cd "$pk" && timeout 60 pnpm exec playwright --version 2>&1 | tail -n 1)"
      [[ "$installed" == "Version $runner_pin" ]] && pass "live: the installed runner is $runner_pin (the version the image tag $image_tag carries)" || fail "live: installed runner version" "$installed"
      out="$(cd "$ws/packages/theme" && timeout 60 pnpm exec node scripts/build.ts 2>&1)" && [[ -f "$ws/packages/theme/dist/theme.css" ]] && pass "live: the theme package builds its stylesheet (the app imports it)" || fail "live: theme build" "$(head -c 200 <<<"$out")"

      tier() { (cd "$pk" && timeout 200 pnpm exec playwright test --reporter=list "$@" 2>&1); }
      e2e_script() { (cd "$pk" && timeout 200 pnpm e2e --reporter=list "$@" 2>&1); }
      coverage() { (cd "$pk" && timeout 60 pnpm exec playwright test --list --reporter=json 2>/dev/null | node e2e/support/flow-coverage.ts e2e/flows.yaml 2>&1); }
      tsc_e2e() { (cd "$pk" && timeout 90 pnpm exec tsc -p e2e/tsconfig.json 2>&1); }

      t0=$SECONDS
      out="$(cd "$pk" && timeout 280 pnpm e2e 2>&1)"; rc=$?
      tier_secs=$((SECONDS - t0))
      summary="$(grep -E '^ *[0-9]+ passed' <<<"$out" | tail -n 1 | sed 's/^ *//')"
      if [[ $rc -eq 0 && "$summary" =~ ^33\ passed ]]; then pass "live: pnpm e2e (type check, then the tier) is green: $summary; ${tier_secs}s wall including both builds"
      else fail "live: pnpm e2e" "rc=$rc; $(grep -E 'failed|Error|error TS' <<<"$out" | head -n 3 | head -c 300)"; fi
      out="$(coverage)"; rc=$?
      [[ $rc -eq 0 ]] && pass "live: flow coverage is green ($(tail -n 1 <<<"$out"))" || fail "live: flow coverage" "$(head -c 240 <<<"$out")"

      # pristine copies of everything a mutant touches, restored after each mutant and compared with the app's own files at the end
      tar -C "$ws" -cf "$tmp/pristine.tar" apps/web/e2e apps/web/src apps/web/index.html packages/format/src
      restore() { tar -C "$ws" -xf "$tmp/pristine.tar"; }
      patch() { # <file> <old> <new>: fails when the text is absent (a patch that changes nothing is a failure)
        python3 -I -B - "$1" "$2" "$3" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s: sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PY
      }
      controls=" "
      mutant() { # <name> <patcher function> <reason regex> <command...>: control GREEN, then the mutant RED for the stated reason
        local name="$1" patcher="$2" reason="$3"; shift 3
        local key="$*" o rc
        restore
        if [[ "$controls" != *"|$key|"* ]]; then
          o="$("$@")"; rc=$?
          if [[ $rc -ne 0 ]]; then fail "live mutant $name: its control (the same command, unmutated) is not green" "$(grep -E 'failed|Error|error TS' <<<"$o" | head -n 2 | head -c 240)"; return; fi
          controls="$controls|$key|"
        fi
        if ! "$patcher"; then restore; fail "live mutant $name: the patch did not apply"; return; fi
        o="$("$@")"; rc=$?
        restore
        if [[ $rc -eq 0 ]]; then fail "live mutant $name: stayed GREEN"
        elif grep -Eq -- "$reason" <<<"$o"; then pass "live mutant: $name is RED for its stated reason (/$reason/), after a green control"
        else fail "live mutant $name: RED, but not for the stated reason /$reason/" "$(grep -E 'Error|error|✘' <<<"$o" | head -n 3 | head -c 300)"; fi
      }
      p_money() { patch "$ws/packages/format/src/money.ts" "options.currencyDisplay ?? 'symbol'" "options.currencyDisplay ?? 'code'"; }
      p_wide() { patch "$pk/src/screens/AccountSummary.tsx" '<h2 id="account-summary-title">Account</h2>' '<h2 id="account-summary-title">Account</h2><div style={{ width: 2000, height: 4 }} />'; }
      p_rawbody() {
        patch "$pk/src/wiring.ts" "fetch: globalThis.fetch.bind(globalThis)," "fetch: async (u: string, i: never) => { const r = await globalThis.fetch(u, i); (globalThis as unknown as { __raw: string }).__raw = await r.clone().text(); return r; }," &&
        patch "$pk/src/ErrorNotice.tsx" "<p>{wording.detail}</p>" "<p>{wording.detail}</p><pre>{(globalThis as unknown as { __raw?: string }).__raw ?? ''}</pre>"
      }
      p_noretry() { patch "$pk/src/ErrorNotice.tsx" "info.retry === undefined ? null : (" "true ? null : ("; }
      p_validbody() { patch "$pk/e2e/support/fake-api.ts" "delete body.balance['currency'];" "void body;"; }
      p_only() { patch "$pk/e2e/account-summary.spec.ts" 'test(`${row.fixture} renders' 'test.only(`${row.fixture} renders'; }
      p_flow7() { printf '  - id: F7\n    title: nothing tests this\n    screen: nowhere\n    states: [none]\n' >>"$pk/e2e/flows.yaml"; }
      p_unknown_tag() { patch "$pk/e2e/account-summary.spec.ts" "tag: '@flow:F1'" "tag: '@flow:F9'"; }
      p_noop_overflow() { patch "$pk/e2e/support/overflow.ts" "return page.evaluate((): Finding[] => {" "if (Date.now() > 0) return [];
  return page.evaluate((): Finding[] => {"; }
      p_third_party() { patch "$pk/index.html" '<div id="root"></div>' '<div id="root"></div><img src="http://localhost:4176/pixel.png" alt="" width="1" height="1" />'; }
      p_type_error() { printf "\nconst notANumber: number = 'x';\nvoid notANumber;\n" >>"$pk/e2e/account-summary.spec.ts"; }
      p_console_error() { patch "$pk/src/main.tsx" "const host = document.getElementById('root');" "console.error('boom');
const host = document.getElementById('root');"; }
      p_no_settled() { patch "$pk/e2e/account-summary.spec.ts" "    await settled(page, 'startup-error');
" ""; }

      mutant "the money formatter drops the currency symbol" p_money '1,234,567\.89' tier --project=narrow --grep '@flow:F1'
      mutant "a 2000 px element in the screen (overflow at 360 px)" p_wide 'state "ready" at 360 px: overflow' tier --project=narrow --grep '@flow:F1'
      mutant "the error branch renders the raw body" p_rawbody 'must not contain' tier --project=narrow --grep '@flow:F4'
      mutant "the retry control removed" p_noretry 'reachable with Tab' tier --project=narrow --grep '@flow:F2'
      mutant "the fake API answers the valid body instead of the invalid one" p_validbody "getByRole\('alert'\)" tier --project=narrow --grep '@flow:F4'
      mutant "a test.only added" p_only "forbidOnly" tier --project=wide --grep '@flow:F1'
      mutant "a flow in the manifest with no spec" p_flow7 'flow F7 has no test' coverage
      mutant "a spec tag naming an unknown flow" p_unknown_tag 'flow "F9" that is not in the manifest' coverage
      mutant "the overflow helper turned into a no-op" p_noop_overflow 'resolved instead of rejected' tier --project=narrow --grep '@support'
      mutant "a third-party request added to the app" p_third_party 'left the two local origins' tier --project=narrow --grep '@flow:F1'
      mutant "a type error in a spec (the e2e script type-checks first)" p_type_error 'error TS2322' e2e_script --project=narrow --grep '@flow:F6'
      mutant "a console error at startup" p_console_error 'console errors' tier --project=narrow --grep '@flow:F1'
      mutant "a spec that never checks a state" p_no_settled 'states checked with settled' tier --project=narrow --grep '@flow:F6'
      restore
      diffs="$(diff -rq "$pkg/e2e" "$pk/e2e" 2>&1; diff -rq "$pkg/src" "$pk/src" 2>&1; diff -q "$pkg/index.html" "$pk/index.html" 2>&1; diff -rq "$wr_pkgs/format/src" "$ws/packages/format/src" 2>&1)"
      [[ -z "$diffs" ]] && pass "live: the scratch sources equal the app's own files after the mutants" || fail "live: the scratch sources differ after the mutants" "$(head -c 300 <<<"$diffs")"
    fi
    echo "live section wall time: $((SECONDS - live_start))s"
  fi
fi

if [[ $skipped -gt 0 ]]; then echo "$ok ok, $bad failed, $skipped skipped"; else echo "$ok ok, $bad failed"; fi
[[ $bad -eq 0 ]]
