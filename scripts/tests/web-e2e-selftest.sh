#!/usr/bin/env bash
# web-e2e-selftest.sh -- the browser test tier of the web-react `web` application (prod-new/modules/web-react/apps/web/e2e).
# The default run is hermetic: text checks only, no network, no node, no browser. It proves the runner configuration keeps its
# flake and focus policy (forbidOnly, retries 0, failOnFlakyTests, three viewport projects, no reused server), the flow manifest
# and the spec tags agree, no spec is focused or skipped, the `e2e` script and the runner pin have the right shape, the README has
# its section, its steps and no brand name in prose; each rule is proven on a mutated copy (a copy that breaks it must FAIL).
# WEB_E2E_LIVE=1 adds the live section. It EXPECTS to run inside the browser test runner's own official image (the one whose tag
# matches the pinned version), as that image's non-root user, with node >=24 <27 and pnpm 10.34.3: it checks for the browsers and
# SKIPs when they are absent, it never downloads one. It builds a scratch workspace (monorepo-root files, the five sibling
# packages, the app), `pnpm install --ignore-scripts`, then runs the tier the way the monorepo root's CI job does: from the workspace root,
# `pnpm --dir apps/web run e2e:prepare` (the theme stylesheet) and `pnpm --dir apps/web run e2e` (type check + the whole tier);
# it finds the browsers through the image's own path variable, the image's home cache, or the image's directory, as any uid. It also runs the flow-coverage check, performs the README's steps for adding a flow on a seventh
# flow of its own, then MUTATES the app, the fake API, the specs and the guard layers, each proven RED for its stated reason after
# the SAME command ran GREEN unmutated (the control). The accessibility scan is covered the same way: hermetic rules (where the scan
# library may be imported, which builder calls are refused, the tag set, the pinned exception count, the version agreement) and live
# mutants on the real app that must go RED with the rule id, then GREEN again once the scan call is removed (the scan is the owner).
# PKG_SRC=<dir> tests another copy of the app. Final line: `<N> ok, <M> failed[, K skipped]`.
# Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
ds_pkgs="$here/prod-new/modules/design-system/packages"
wr_pkgs="$here/prod-new/modules/web-react/packages"
pkg="${PKG_SRC:-$here/prod-new/modules/web-react/apps/web}"
runner_pin="1.65.1"
scan_pin="4.14.0"
pinned_exceptions=0 # the number of entries of EXCEPTIONS in e2e/support/a11y-policy.ts: growing it is a deliberate edit of this line too
image_tag="v1.65.1-noble"
orig_home="$HOME"

# WEB_E2E_ONLY=flows runs ONLY the spec-flow gate section below (the CLI cases); any other non-empty value is refused, never a silent green
case "${WEB_E2E_ONLY:-}" in ""|flows) ;; *) echo "FAIL: unknown WEB_E2E_ONLY value (the only section is: flows)" >&2; exit 2;; esac
command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$pkg/package.json" ]] || { echo "FAIL: no app at $pkg" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/web-e2e.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0
# E2E_SELFTEST_TIMING=1 prints, to stderr, the seconds each case took (the time since the previous case line, so a case's own setup, control and
# run are all counted in it). Off by default; no process is forked for it (EPOCHREALTIME where bash has it, else whole seconds).
timing="${E2E_SELFTEST_TIMING:-}"; t_last=0
tick() { # <case name>
  [[ -n "$timing" ]] || return 0
  local n="${EPOCHREALTIME:-}"; if [[ -n "$n" ]]; then n="${n/[.,]/}"; else n=$((SECONDS * 1000000)); fi
  if [[ "$t_last" -gt 0 ]]; then local d=$((n - t_last)); printf 'timing %4d.%02d s  %s\n' $((d / 1000000)) $((d % 1000000 / 10000)) "${1:0:110}" >&2; fi
  t_last=$n
}
tick start
pass() { ok=$((ok + 1)); echo "ok   $1"; tick "$1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; tick "FAIL $1"; }
skip() { skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; tick "SKIP $1"; }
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

# ---- the spec <-> flows.yaml <-> tag gate (e2e/support/spec-flow-coverage.ts), run as the real CLI under node over the real spec and manifest.
# The list on stdin is built from the `@flow:` / `@support` tags the real spec files carry, in every project constants.ts declares (what the
# runner's `--list --reporter=json` would print), so no browser is needed. Needs node (the CLI runs as TypeScript); SKIPs, visibly, without it.
# The probe cases also need python3 with PyYAML in the SAME image as node (the probe is python): they SKIP, visibly, without it.
probe_sh="$here/_shared/probes/acceptance-coverage.sh"
fg_list() { # <dir of a copy of the app> -> a runner list on stdout
  python3 -I -B - "$1" <<'PY'
import json, os, re, sys
app = sys.argv[1]
projects = re.findall(r"name: '([a-z-]+)', width:", open(app + "/e2e/support/constants.ts").read())
specs = []
for f in sorted(os.listdir(app + "/e2e")):
    if not f.endswith(".spec.ts"): continue
    for m in re.finditer(r"@(flow:[A-Za-z0-9_-]+|support)", open(app + "/e2e/" + f).read()):
        specs.append({"title": "test " + m.group(1), "tags": [m.group(1)], "tests": [{"projectName": p} for p in projects]})
print(json.dumps({"config": {"projects": [{"name": p} for p in projects]}, "errors": [], "suites": [{"specs": specs}]}))
PY
}
fg_copy() { # <name> -> a scratch copy of the files the CLI reads (the CLI finds flow-coverage.ts beside itself)
  local d="$tmp/fg/$1"; mkdir -p "$d/acceptance"
  cp "$pkg/acceptance/account-summary.yaml" "$d/acceptance/"; cp -R "$pkg/e2e" "$d/e2e"
  echo "$d"
}
fg_patch() { # <dir> <file> <python expression over s (the text)>: rewrite one file of a copy; fails if the text did not change
  python3 -I -B - "$1/$2" "$3" <<'PY'
import re, sys
p, expr = sys.argv[1], sys.argv[2]
s = open(p).read(); t = eval(expr)
if t == s: sys.exit(1)
open(p, "w").write(t)
PY
}
fg_run() { # <dir> [probe] -> output in $o, status in $rc
  local d="$1" args=(acceptance/account-summary.yaml e2e/flows.yaml); [[ -n "${2:-}" ]] && args+=(--probe "$2")
  o="$(fg_list "$d" | (cd "$d" && env -u PROD_UNIT_ROOT timeout 30 node e2e/support/spec-flow-coverage.ts "${args[@]}" 2>&1))"; rc=$?
}
fg_expect() { # <case> <dir> <want rc> <substring of the output> [probe]
  local o rc; fg_run "$2" "${5:-}"
  if [[ $rc -eq $3 && "$o" == *"$4"* ]]; then pass "$1"; else fail "$1" "rc=$rc (want $3), want output containing: $4; got: $(head -c 240 <<<"$o")"; fi
}
# The node gate itself, proven by running THIS script's flows section as a child (FG_NESTED=1 keeps the child from doing it again) with a node
# that is too old (a fake first on PATH) or absent (a PATH of symlinks to the other tools only): under CI the child must FAIL and say why,
# without CI it must SKIP. The same two CI cases run against a copy whose CI branch is replaced by `false`: they must then go RED.
fg_child() { # <script> <fake|none> <ci|noci> -> $o, $rc
  local sc="$1" mode="$2" ci="$3" farm="$tmp/fgfarm" bin="$tmp/fgbin" t
  if [[ ! -d "$farm" ]]; then
    mkdir -p "$farm" "$bin"
    for t in bash sh python3 env mktemp cp mkdir rm chmod dirname grep head sed cat timeout date tr sort ls diff cut uname basename tee; do
      command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$farm/$t"
    done
    printf '#!/bin/sh\necho 20.0.0\n' >"$bin/node"; chmod +x "$bin/node"
  fi
  local path="$farm"; [[ "$mode" == fake ]] && path="$bin:$farm"
  if [[ "$ci" == ci ]]; then
    o="$(env -i PATH="$path" HOME="$tmp/home" TMPDIR="$tmp" CI=true FG_NESTED=1 WEB_E2E_ONLY=flows PKG_SRC="$pkg" bash "$sc" 2>&1)"; rc=$?
  else
    o="$(env -i PATH="$path" HOME="$tmp/home" TMPDIR="$tmp" FG_NESTED=1 WEB_E2E_ONLY=flows PKG_SRC="$pkg" bash "$sc" 2>&1)"; rc=$?
  fi
}
fg_ci_holds() { # <script> -> 0 when both CI cases fail with their reason
  fg_child "$1" fake ci; [[ $rc -ne 0 && "$o" == *"FAIL spec-flow gate"*"under CI: node 20.0.0 cannot run TypeScript"* ]] || return 1
  fg_child "$1" none ci; [[ $rc -ne 0 && "$o" == *"FAIL spec-flow gate"*"under CI: node is not on PATH cannot run TypeScript"* ]] || return 1
}
if [[ -z "${FG_NESTED:-}" ]]; then
  fg_child "$0" fake ci
  if [[ $rc -ne 0 && "$o" == *"FAIL spec-flow gate"*"under CI: node 20.0.0 cannot run TypeScript (needs >= 22.18)"* ]]; then pass "node gate: under CI a node 20 on PATH FAILS the spec-flow section (non-zero, with the reason)"; else fail "node gate: CI with an old node" "rc=$rc $(head -c 200 <<<"$o")"; fi
  fg_child "$0" none ci
  if [[ $rc -ne 0 && "$o" == *"FAIL spec-flow gate"*"under CI: node is not on PATH cannot run TypeScript"* ]]; then pass "node gate: under CI no node on PATH FAILS the spec-flow section (non-zero, with the reason)"; else fail "node gate: CI with no node" "rc=$rc $(head -c 200 <<<"$o")"; fi
  fg_child "$0" fake noci
  if [[ $rc -eq 0 && "$o" == *"SKIP spec-flow gate"*"node 20.0.0 cannot run TypeScript"* && "$o" != *"FAIL "* ]]; then pass "node gate control: without CI the same old node is a visible SKIP, exit 0"; else fail "node gate control: no CI with an old node" "rc=$rc $(head -c 200 <<<"$o")"; fi
  mkdir -p "$tmp/fgm/scripts/tests"
  if python3 -I -B - "$0" "$tmp/fgm/scripts/tests/web-e2e-selftest.sh" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
t, n = re.subn(r'if \[\[ -n "\$\{CI:-\}" \]\]; then fail "spec-flow gate: the real', 'if false; then fail "spec-flow gate: the real', s)
if n != 1: sys.exit(1)
open(sys.argv[2], "w").write(t)
PY
  then
    ok0=$ok
    if grep -q '^  if false; then fail "spec-flow gate: the real' "$tmp/fgm/scripts/tests/web-e2e-selftest.sh" && ! fg_ci_holds "$tmp/fgm/scripts/tests/web-e2e-selftest.sh"; then pass "node gate mutant: the CI branch replaced by false makes the under-CI cases RED (the section no longer fails)"; else fail "node gate mutant: with the CI branch off the under-CI cases still held"; fi
    [[ $ok -gt $ok0 ]] && echo "MUTATION-RED: ci-branch-off"
  else fail "node gate mutant: the CI branch patch did not apply"; fi
fi
# the CLI is TypeScript run by node's type stripping: node >= 22.18 (flag-free). Under CI a missing or older node is a FAIL, never a skip.
node_ok=""
if command -v node >/dev/null 2>&1; then
  nv="$(node -p 'process.versions.node' 2>/dev/null)"; nmaj="${nv%%.*}"; nrest="${nv#*.}"; nmin="${nrest%%.*}"
  [[ "$nmaj" =~ ^[0-9]+$ && "$nmin" =~ ^[0-9]+$ ]] && { [[ $nmaj -gt 22 ]] || { [[ $nmaj -eq 22 && $nmin -ge 18 ]]; }; } && node_ok=1
fi
if [[ -z "$node_ok" ]]; then
  nwhy="node ${nv:-is not on PATH} cannot run TypeScript (needs >= 22.18)"
  if [[ -n "${CI:-}" ]]; then fail "spec-flow gate: the real CLI over the real spec and manifest, and seven mutants" "under CI: $nwhy"
  else skip "spec-flow gate: the real CLI over the real spec and manifest, and seven mutants" "$nwhy"; fi
else
  fgc="$(fg_copy control)"
  fg_expect "spec-flow gate: the real CLI is green over the real spec, flows.yaml and the real spec files' tags (exit 0)" "$fgc" 0 "ok: the spec, flows.yaml and the tagged tests agree"
  fg_mut() { # <name> <file> <expr> <want substring>
    local d; d="$(fg_copy "$1")"
    if ! fg_patch "$d" "$2" "$3"; then fail "spec-flow gate mutant $1: the patch did not apply"; return; fi
    ok0=$ok
    fg_expect "spec-flow gate mutant: $1 is RED (exit 1)" "$d" 1 "$4"
    [[ $ok -gt $ok0 ]] && echo "MUTATION-RED: spec-flow-$1"
  }
  fg_mut "a flow dropped from flows.yaml" e2e/flows.yaml 're.sub(r"  - id: F6\n(?:    .*\n)+", "", s)' "FAIL flow F6 is in the spec and not in flows.yaml"
  fg_mut "a duplicate flow id in flows.yaml" e2e/flows.yaml 's.rstrip("\n") + "\n" + re.search(r"  - id: F1\n(?:    .*\n)+", s).group(0)' "FAIL flows.yaml: flow id F1 appears 2 times"
  fg_mut "a duplicate flow id in the spec" acceptance/account-summary.yaml 's.rstrip("\n") + "\n" + re.search(r"  - id: F1\n(?:    .*\n)+", s).group(0)' "FAIL account-summary.yaml: flow id F1 appears 2 times"
  fg_mut "a @flow tag removed from the spec file" e2e/account-summary.spec.ts 's.replace("{ tag: \x27@flow:F5\x27 }, async", "async", 1)' "FAIL flow F5 has no test in project narrow"
  fg_mut "a screen changed in flows.yaml" e2e/flows.yaml 's.replace("screen: startup error page, route /", "screen: elsewhere", 1)' "FAIL flow F6: screen differs"
  fg_mut "an empty flows block in flows.yaml" e2e/flows.yaml 're.sub(r"^flows:\n(?:  .*\n?)+", "flows:\n", s, flags=re.M)' "FAIL flows.yaml: the flows block lists no flow"
  fg_mut "an empty flows block in the spec" acceptance/account-summary.yaml 're.sub(r"^flows:\n(?:  .*\n?)+", "flows:\n", s, flags=re.M)' "FAIL account-summary.yaml: the flows block lists no flow"
  o="$(cd "$fgc" && node e2e/support/spec-flow-coverage.ts </dev/null 2>&1)"; rc=$?
  if [[ $rc -eq 2 && "$o" == *"usage: spec-flow-coverage.ts"* ]]; then pass "spec-flow gate: the CLI with no path argument exits 2 with its usage line"; else fail "spec-flow gate: the CLI with no argument" "rc=$rc $(head -c 160 <<<"$o")"; fi
  # the package script runs the same CLI the same way and passes the probe from the environment alone
  pj="$(python3 -I -B -c 'import json,sys; print(json.load(open(sys.argv[1]))["scripts"]["flows:check"])' "$pkg/package.json")"
  want='case "${FLOWS_PROBE:-}" in -*) echo "flows:check: FLOWS_PROBE must not start with a dash" >&2; exit 2;; esac; playwright test --list --reporter=json | node e2e/support/spec-flow-coverage.ts acceptance/account-summary.yaml e2e/flows.yaml ${FLOWS_PROBE:+--probe "$FLOWS_PROBE"}'
  if [[ "$pj" == "$want" ]]; then pass "spec-flow gate: the flows:check script is the CLI fed by the runner's list, with the probe from FLOWS_PROBE as one quoted word only when set"; else fail "spec-flow gate: the flows:check script differs" "$pj"; fi
  # a FLOWS_PROBE starting with `-` is refused by the script with a message (exit 2), before the runner or bash sees it (it would read as an option)
  o="$(cd "$fgc" && FLOWS_PROBE=-x sh -c "$pj" </dev/null 2>&1)"; rc=$?
  if [[ $rc -eq 2 && "$o" == "flows:check: FLOWS_PROBE must not start with a dash" ]]; then pass "spec-flow gate: a FLOWS_PROBE starting with - is refused by the flows:check script (exit 2) before anything runs"; else fail "spec-flow gate: a FLOWS_PROBE starting with - was not refused" "rc=$rc $(head -c 160 <<<"$o")"; fi
  # the probe: needs python3 + PyYAML next to node
  if ! python3 -I -c 'import yaml' 2>/dev/null; then
    skip "spec-flow gate: the CLI with --probe (green, and a lane emptied is RED)" "python3 has no PyYAML in this image (the probe needs node AND python3+PyYAML together)"
  elif [[ ! -f "$probe_sh" ]]; then
    skip "spec-flow gate: the CLI with --probe (green, and a lane emptied is RED)" "$probe_sh is not in this tree"
  else
    fg_expect "spec-flow gate: the CLI with --probe _shared/probes/acceptance-coverage.sh is green over the real spec (exit 0)" "$fgc" 0 "ok: the spec, flows.yaml and the tagged tests agree" "$probe_sh"
    d="$(fg_copy lane)"
    if fg_patch "$d" acceptance/account-summary.yaml 's.replace("lane: held_out", "lane: visible")'; then
      fg_expect "spec-flow gate: without --probe a spec whose held_out lane is emptied stays GREEN (the probe is what looks at lanes)" "$d" 0 "ok: the spec, flows.yaml and the tagged tests agree"
      fg_expect "spec-flow gate mutant: the held_out lane emptied is RED through --probe (exit 1)" "$d" 1 "FAIL acceptance-coverage.sh --spec-only exited" "$probe_sh"
    else fail "spec-flow gate mutant: the held_out lane patch did not apply"; fi
    fg_expect "spec-flow gate: a --probe naming a script that is not there is RED, not skipped" "$fgc" 1 "FAIL acceptance-coverage.sh --spec-only exited" "$tmp/no-such-probe.sh"
  fi
fi
if [[ "${WEB_E2E_ONLY:-}" == flows ]]; then
  if [[ $skipped -gt 0 ]]; then echo "$ok ok, $bad failed, $skipped skipped"; else echo "$ok ok, $bad failed"; fi
  [[ $bad -eq 0 ]]; exit
fi

# ---- hermetic rules, written once as a python checker that reads ONE app directory (so a mutated copy can be checked the same way)
checker="$tmp/check.py"
cat >"$checker" <<'PY'
import json, re, sys
app, pin, tag, wsfile, scan_pin, pinned_exceptions = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], int(sys.argv[6])
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
def read(rel):
    try: return open(app + "/" + rel).read()
    except OSError: return ""
import os
cfg = re.sub(r"//[^\n]*", "", read("playwright.config.ts"))
cst = re.sub(r"//[^\n]*", "", read("e2e/support/constants.ts"))
say("testDir: 'e2e'" in cfg and "testMatch: '**/*.spec.ts'" in cfg, "config: testDir is e2e and testMatch is the spec files")
say(bool(re.search(r"forbidOnly: true,", cfg)), "config: forbidOnly is true, always (not tied to an environment variable)")
say(bool(re.search(r"retries: 0,", cfg)), "config: retries is 0")
say(bool(re.search(r"failOnFlakyTests: true,", cfg)), "config: failOnFlakyTests is true")
say(bool(re.search(r"fullyParallel: true,", cfg)) and bool(re.search(r"workers: 2,", cfg)), "config: fullyParallel with a fixed 2 workers")
say(all(re.search(r"name: '" + n + r"', width: " + w + r"\b", cst) for n, w in (("narrow", "360"), ("medium", "768"), ("wide", "1280"))) and "PROJECT_DEFS.map(" in cfg and cfg.count("browserName:") == 1 and "devices" not in cfg, "config: three viewport classes (360, 768, 1280) of ONE engine, plain viewport sizes, no device descriptors")
n_cmd = len(re.findall(r"^\s*command:", cfg, re.M))
say(n_cmd >= 3 and cfg.count("reuseExistingServer: false") == n_cmd and "reuseExistingServer: true" not in cfg, "config: every webServer (%d) says reuseExistingServer: false" % n_cmd)
say(cfg.count("testIgnore: '**/a11y.spec.ts'") == 1 and "name === 'narrow' ? {} : { testIgnore" in cfg, "config: the scan's self-test (no viewport in it) runs in the narrow project only; the flows, and so the scan, run in all three")
say("trace: 'retain-on-failure'" in cfg and ".e2e-report/results.json" in cfg and "vite build" in cfg and "vite preview" in cfg and "env -u VITE_API_BASE_URL" in cfg, "config: trace retained on failure, the json report in .e2e-report, the production build served by `vite preview`, a second build without the API variable")
say(bool(re.search(r"^\s*globalTimeout,$", cfg, re.M)) and "e2e/support/preflight.ts" in cfg and "['./e2e/support/guard-reporter.ts']" in cfg and "spawnSync" in cfg, "config: a pre-flight (ports free, no direct runner import) runs when the config loads, a global timeout bounds the run, and the guard reporter is registered")
say("name: 'narrow-dark', width: 360, scheme: 'dark'" in cst and cst.count("scheme: 'dark'") == 1 and cst.count("scheme: 'light'") == 3 and "colorScheme: scheme" in cfg and "PROJECT_DEFS.map(" in cfg, "config: ONE extra project, narrow-dark, runs the flows at the narrow width under the dark colour scheme (the width classes run under the light one)")
pv_main = re.search(r"command: previewOnly \? `vite preview --outDir \.e2e-out/main [^`]*` : `vite build --outDir \.e2e-out/main --emptyOutDir && vite preview --outDir \.e2e-out/main --host \$\{HOST\} --port \$\{APP_PORT\} --strictPort`,", cfg)
pv_nokey = re.search(r"command: previewOnly \? `vite preview --outDir \.e2e-out/nokey [^`]*` : `env -u VITE_API_BASE_URL vite build --outDir \.e2e-out/nokey --emptyOutDir && vite preview --outDir \.e2e-out/nokey --host \$\{HOST\} --port \$\{NOKEY_PORT\} --strictPort`,", cfg)
say(bool(pv_main) and bool(pv_nokey) and "const previewOnly = process.env['E2E_PREVIEW_ONLY'] === '1';" in cfg, "config: the default web-server commands are unchanged (both production builds, then `vite preview`); only E2E_PREVIEW_ONLY=1 selects the preview-only form")
say("process.env['CI'] !== undefined && process.env['CI'] !== ''" in cfg and "E2E_PREVIEW_ONLY is not allowed when CI is set" in cfg and 0 <= cfg.find("E2E_PREVIEW_ONLY is not allowed when CI is set") < (cfg.find("E2E_PREVIEW_ONLY is refused") if "E2E_PREVIEW_ONLY is refused" in cfg else 10**9), "config: E2E_PREVIEW_ONLY is refused whenever CI is set (a CI run never serves a build an earlier run left behind), before any other check of it")
say("process.env['E2E_PREVIEW_ONLY'] !== undefined" in cfg and "E2E_PREVIEW_ONLY is refused" in cfg and "e2e-out/${d}/index.html" in cfg and "['main', 'nokey']" in cfg, "config: E2E_PREVIEW_ONLY is refused unless it is 1 and both output directories hold a build")
gi = read(".gitignore").split()
say(all(x in gi for x in (".e2e-out/", ".e2e-report/", "test-results/")), ".gitignore lists the tier's build output and report directories")
try: pj = json.loads(read("package.json"))
except ValueError: pj = {}
sc = pj.get("scripts", {})
say(sc.get("e2e") == "tsc -p e2e/tsconfig.json && playwright test" and "playwright" not in sc.get("test", "") and sc.get("typecheck") == "tsc -p tsconfig.json", "package.json: `e2e` type-checks e2e/ then runs the tier (no `||`, no `;`); `test` and `typecheck` are untouched")
say(sc.get("e2e:prepare") == "pnpm --filter @ds-scope/theme run build" and not any(x in sc.get(k, "") for k in ("e2e", "e2e:prepare") for x in ("||", ";")), "package.json: `e2e:prepare` builds the theme package through a workspace filter (the unit declares what its tier needs; no `||`, no `;`)")
ri_raw = read("e2e/runner-image")
ri_m = re.fullmatch(r"([a-z0-9.-]+(?::[0-9]+)?(?:/[a-z0-9._-]+)+):([A-Za-z0-9._-]+)@sha256:([0-9a-f]{64})\n?", ri_raw)
ref = ri_raw.strip()
say(ri_m is not None, "e2e/runner-image: exactly one line, `<registry>/<path>:<tag>@sha256:<64 hex>` (the digest pins the image the CI job runs in)")
say(ri_m is not None and ri_m.group(2) == tag, "e2e/runner-image: the tag is %s, the tag that matches the pinned runner version" % tag)
say(pj.get("devDependencies", {}).get("@playwright/test") == "catalog:" and "@playwright/test" not in pj.get("dependencies", {}), "package.json: the runner is a devDependency spelled `catalog:`")
readme = read("README.md")
m = re.search(r"<!-- e2e-catalog-line -->\n```\n([^`]*)```", readme)
say(m is not None and m.group(1).strip() == '"@playwright/test": ' + pin, "README: the runner's catalog line is exactly the pinned version %s (exact, no range)" % pin)
say(ri_m is not None and readme.count("mcr.microsoft.com/playwright") == readme.count(ref) >= 1, "README: every mention of the runner image is the exact reference of e2e/runner-image (tag and digest)")
say(readme.count("mcr.microsoft.com/playwright:") == readme.count("mcr.microsoft.com/playwright:" + tag) >= 1 and ("@playwright/test` " + pin) in readme, "README: the container recipe names the image tag %s that matches the pin" % tag)
wsm = re.search(r'^  "?@playwright/test"?: (\S+)\s*$', open(wsfile).read() if os.path.exists(wsfile) else "", re.M)
rm_cat = m.group(1).split(":")[-1].strip() if m else "?"
rm_txt = re.findall(r"@playwright/test` (\S+)", readme)
rm_tags = set(re.findall(r"mcr\.microsoft\.com/playwright:(v[0-9][0-9.]*-[a-z]+)", readme))
vers = {"README catalog line": rm_cat, "README prose": rm_txt[0] if rm_txt else "?", "workspace catalog line": wsm.group(1) if wsm else "?", "suite pin": pin}
tagv = {v[1:].rsplit("-", 1)[0] for v in rm_tags}
ri_tag = ri_m.group(2) if ri_m else "?"
vers["image file tag"] = ri_tag[1:].rsplit("-", 1)[0] if ri_tag.startswith("v") else "?"
agree = len(set(vers.values())) == 1 and tagv == {pin} and rm_tags == {tag} and tag == "v" + pin + "-noble" and ri_tag == tag
say(agree, "runner version agreement: the README catalog line, the README prose, the image tag, the workspace catalog line and the suite all name one version (%s)" % ", ".join("%s=%s" % kv for kv in sorted(vers.items())) + ("" if agree else "; image tags %s" % sorted(rm_tags)))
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
def code(t): return re.sub(r"^[ \t]*//[^\n]*", "", re.sub(r"^[ \t]*/\*.*?\*/", "", t, flags=re.M | re.S), flags=re.M)
RUNNER = r"(?:@playwright/test|playwright|playwright-core)(?:/[^'\"`]*)?"
def direct(t): # a direct take of the runner package in any spelling, `import type` excepted
    t = re.sub(r"\bimport\s+type\s+(?:\*\s+as\s+\w+|\w+|\{[^}]*\})\s*from\s*['\"`]" + RUNNER + r"['\"`]\s*;?", "", code(t))
    return re.findall(r"(?:\bfrom\s*|\brequire\s*\(\s*|\bimport\s*\(\s*|\bimport\s+)['\"`]" + RUNNER + r"['\"`]", t)
two = "import type { Step } from './support/protocol.ts'\nimport { test } from '@playwright/test'"
lazy = re.sub(r"\bimport\s+type\b[^;]*?\bfrom\s*['\"`]" + RUNNER + r"['\"`]\s*;?", "", two)
say(len(direct(two)) == 1 and len(re.findall(r"from\s*['\"]@playwright/test['\"]", lazy)) == 0, "scanner: a type import with no semicolon followed by a direct runner import on the next line is found (the previous lazy pattern swallowed it)")
pol = read("e2e/support/guard-policy.ts")
lm = re.search(r"RAW_RUNNER_SPECS: readonly string\[\] = \[([^\]]*)\]", pol)
raw_list = re.findall(r"'([^']+)'", lm.group(1)) if lm else None
say(raw_list == ["a11y.spec.ts", "guard-policy.spec.ts", "overflow.spec.ts"], "guard policy: the specs that may use the runner's own test are exactly a11y.spec.ts, guard-policy.spec.ts and overflow.spec.ts (pinned here, and again in guard-policy.spec.ts)")
say(raw_list is not None and all("@flow:" not in body.get(f, "@flow:") and "tag: '@support'" in body.get(f, "") for f in raw_list), "guard policy: a spec on that list exists, carries no flow tag and tags its tests @support")
say(raw_list is not None and all(not direct(body[f]) for f in specs if f not in raw_list), "specs: no spec outside the list takes the runner package directly (any quote style, require, dynamic import, re-export; `import type` is fine)" + ("" if raw_list is None else (" (in %s)" % ", ".join(f for f in specs if f not in raw_list and direct(body[f])) if any(direct(body[f]) for f in specs if f not in raw_list) else "")))
flow_specs = [f for f in specs if "@flow:" in body[f]]
say(len(flow_specs) > 0 and all(re.search(r"from\s*['\"]\./support/fixtures\.ts['\"]", body[f]) for f in flow_specs), "specs: a flow spec imports test and expect from the shared fixture")
fx = read("e2e/support/fixtures.ts")
say(all(k in fx for k in ("page: async", "'console'", "'weberror'", "'request'", "requests that left the two local origins", "settled(page, label)", "assertNoOverflow", "after the last settled", "GUARD_ANNOTATION", "auto: true")) and fx.index("after the last settled") < fx.index("states checked with settled"), "fixture: the guarded `page` collects console and page errors and requests, checks the origins, checks the FINAL state once more at teardown, requires a checked state and is backed by an auto fixture")
def at(k): return fx.find(k)
MARK = "annotations.push({ type: GUARD_ANNOTATION"
mark_ok = fx.count(MARK) == 1 and 0 < at("page: async") < at(MARK) < at("await use(page)") < at("guard: [")
say(mark_ok, "fixture: the handshake mark is set by the `page` fixture itself, just before it hands the page over (not by the auto `guard`, which only proves that `guard` ran)")
say("option: true" not in fx and "appOrigin" not in fx and "PINNED_APP_ORIGINS" in fx and "baseURL" in fx and "NOKEY_ORIGIN" in fx, "fixture: the allowed origins come from the pinned constants (the project's baseURL must be one of them), not from an option a spec can set")
say(all(k in fx for k in ("context.on('console'", "context.on('weberror'", "context.on('request'", "context.pages()", "context.route(")), "fixture: events are read at the CONTEXT (every page of it) and the final overflow check covers every page still open")
say(all(k in fx for k in ("guardBrowser", "browserGuardArmed = true;", "scope: 'worker'", "newContext", "newPage")), "fixture: browser.newContext and browser.newPage are refused while a flow test runs")
say("skips are not allowed in flow tests" in fx, "fixture: a test that skips itself fails at teardown with a message that says so")
say(all(k in fx for k in ("FIRST_RENDER_MS = 30_000", "page.goto = async", "PINNED_APP_ORIGINS.includes(new URL(page.url()).origin)", "locator('#root > *').first().waitFor({ state: 'attached', timeout: FIRST_RENDER_MS })")) and at("page.goto = async") < at(MARK) and "expect(" not in fx[fx.index("page.goto = async"):fx.index(MARK)], "fixture: the guarded `goto` also waits, with its own generous bound (FIRST_RENDER_MS), for the app's first render in #root after a navigation to a pinned app origin, asserts nothing, and sits before the handshake mark")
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
rc_m = re.search(r"<!-- e2e-run-commands -->\n```\n(.*?)```", text, re.S)
cmds = [l for l in rc_m.group(1).splitlines() if l.strip()] if rc_m else []
say(len(cmds) >= 4 and cmds[0] == "pnpm e2e" and all(c == "pnpm e2e" or c.startswith("pnpm exec playwright test ") for c in cmds) and any("--list" in c for c in cmds) and any("--project=" in c for c in cmds) and any("--grep @flow:" in c for c in cmds) and any(re.search(r"e2e/[a-z-]+\.spec\.ts", c) for c in cmds) and any("--reporter=list,./e2e/support/guard-reporter.ts" in c for c in cmds), "README: the run commands (the whole tier, one spec, one project with one flow tag and an added reporter, the list) are a fenced block the live section runs literally (%d commands)" % len(cmds))
tail = text[text.find("Not here yet:"):] if "Not here yet:" in text else ""
say(all(k in tail for k in ("other browser engines", "visual comparison", "adversarial data")) and "accessibility scan" not in tail and "gates and CI" not in tail, "README: `Not here yet` lists other engines, visual comparison and adversarial data, and no longer lists the scan or the wiring (both are here)")
say(all(k in text for k in ("the script `e2e:prepare`", "the file `e2e/runner-image`", "the script `e2e`;")) and "never run on the hosting platform" in text, "README: names the three pieces the unit declares (`e2e`, `e2e:prepare`, `e2e/runner-image`) and says the CI job has never run on the hosting platform")
say(all(k in text for k in ("does NOT prove", "other browser engine", "real assistive technology", "visual appearance")), "README: says what the tier does NOT prove")
prose = re.sub(r"```.*?```", "", text + "\n" + manifest, flags=re.S)
prose = re.sub(r"`[^`\n]*`", "", prose)
hits = sorted(set(w.lower() for w in re.findall(r"\b(playwright|chromium|firefox|webkit|microsoft|docker|cypress|selenium|puppeteer|axe|deque)\b", prose, re.I)))
say(not hits, "no brand or vendor product name in the README section's prose or the manifest" + ("" if not hits else " (found: %s)" % ", ".join(hits)))
# ---- the accessibility scan: where it is built, what it may call, which tags, how many exceptions, which version
scan = "@axe-core/playwright"
say(pj.get("devDependencies", {}).get(scan) == "catalog:" and scan not in pj.get("dependencies", {}), "package.json: the scan library is a devDependency spelled `catalog:`")
wtext = open(wsfile).read() if os.path.exists(wsfile) else ""
wss = re.search(r'^  "?@axe-core/playwright"?: (\S+)\s*$', wtext, re.M)
sm = re.search(r"<!-- e2e-scan-catalog-line -->\n```\n([^`]*)```", readme)
sprose = re.findall(r"`@axe-core/playwright` ([0-9][0-9.]*)\s+\(published", readme)
svers = {"README catalog line": sm.group(1).split(":")[-1].strip() if sm else "?", "README prose": sprose[0] if sprose else "?", "workspace catalog line": wss.group(1) if wss else "?", "suite pin": scan_pin}
say(len(set(svers.values())) == 1, "scan version agreement: the README catalog line, the README prose, the workspace catalog line and the suite name one exact version (%s)" % ", ".join("%s=%s" % kv for kv in sorted(svers.items())))
def scan_direct(t): # the scan library taken in any spelling (an `import type` included)
    return re.findall(r"(?:\bfrom\s*|\brequire\s*\(\s*|\bimport\s*\(\s*|\bimport\s+(?:type\s+)?)['\"`](?:@axe-core/[A-Za-z0-9._-]+|axe-core|axe-playwright)(?:/[^'\"`]*)?['\"`]", code(t))
all_ts = {}
for r, dd, ff in os.walk(app + "/e2e"):
    for f in ff:
        if f.endswith(".ts"): all_ts[os.path.relpath(r + "/" + f, app + "/e2e")] = open(r + "/" + f).read()
who = sorted(f for f, t in all_ts.items() if scan_direct(t))
say(who == ["support/a11y.ts"], "scan: the scan library is imported by support/a11y.ts and by no other file of e2e/" + ("" if who == ["support/a11y.ts"] else " (found in: %s)" % ", ".join(who)))
BUILDER = r"\.(include|exclude|disableRules|withRules|withTags|disableFrame)\s*\("
refused = sorted(f for f, t in all_ts.items() if re.search(BUILDER, code(t)) or (f != "support/a11y.ts" and re.search(r"\.(setLegacyMode|options)\s*\(", code(t))))
say(not refused, "scan: no file of e2e/ calls the builder's include, exclude, disableRules, withRules, withTags or disableFrame, and only support/a11y.ts may call options or setLegacyMode (exceptions live in the policy table, applied after the scan)" + ("" if not refused else " (in: %s)" % ", ".join(refused)))
a11y = all_ts.get("support/a11y.ts", "")
OPT = "new AxeBuilder({ page }).options({ runOnly: { type: 'tag', values: [...WCAG_TAGS] }, resultTypes: ['violations', 'incomplete'] });"
say(code(a11y).count(OPT) == 1 and code(a11y).count("new AxeBuilder(") == 1 and len(re.findall(r"\.options\(", code(a11y))) == 1 and len(re.findall(r"runOnly", "\n".join(code(t) for t in all_ts.values()))) == 1 and len(re.findall(r"setLegacyMode\(", a11y)) <= 1 and (not re.search(r"setLegacyMode\(", a11y) or "if (page.frames().length === 1) builder.setLegacyMode(true);" in a11y), "scan: the builder is made once, in support/a11y.ts, run only on exactly the policy's tag set and keeping the violations and incomplete results, and the single-document mode is used only for a page with no child frame")
apol = all_ts.get("support/a11y-policy.ts", "")
tm = re.search(r"WCAG_TAGS: readonly string\[\] = \[([^\]]*)\]", apol)
say(tm is not None and re.findall(r"'([^']+)'", tm.group(1)) == ["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa"], "scan: the tag set is exactly wcag2a, wcag2aa, wcag21a, wcag21aa, wcag22aa")
em = re.search(r"EXCEPTIONS: readonly Exception\[\] = \[(.*?)\n?\];", apol, re.S)
ex_n = len(re.findall(r"\brule: '", em.group(1))) if em else -1
ex_reasons = len(re.findall(r"\breason: '[^']{20,}'", em.group(1))) if em else -1
say(ex_n == pinned_exceptions and ex_reasons == ex_n, "scan: the exception table holds %d entr%s, the pinned count (%d), each with a reason of 20 characters or more" % (ex_n, "y" if ex_n == 1 else "ies", pinned_exceptions))
say("['violation', results.violations], ['incomplete', results.incomplete]" in apol and "got !== e.nodes" in apol and "ctx.judgeStale" in apol and "e.selector === sel" in apol, "scan: the policy fails on violations AND incomplete results, matches by rule, kind, state, selector and exact count, and judges a stale entry")
fa = [m.start() for m in re.finditer(r"await assertAccessible\(", fx)]
say(len(fa) == 2 and 0 < at("export async function settled") < fa[0] < at("const PINNED_APP_ORIGINS") < at("for (const p of context.pages())") < fa[1] < at("after the last settled") and "judgeStale: true" in fx[fa[0]:fa[0] + 120], "fixture: the scan runs in `settled` (judging stale entries) and in the teardown's final-state loop, and nowhere else")
asp = body.get("a11y.spec.ts", "")
say(all(("rule: '%s', id: '" % r) in asp for r in ("image-alt", "label", "color-contrast", "button-name", "duplicate-id-aria", "aria-hidden-focus", "target-size")) and all(r in asp for r in ("incomplete", "stale exception")) and "tag: '@support'" in asp, "scan: its self-test names a page for each of image-alt, label, color-contrast, button-name, duplicate-id-aria, aria-hidden-focus and target-size, the undecided case and the stale exception")
say(all(k in text for k in ("wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa", "cannot detect all types of WCAG violations", "EXCEPTIONS", "FAILS as stale", "`incomplete`", "e2e/support/a11y-policy.ts", "What stays manual", "narrow-dark", "E2E_PREVIEW_ONLY", "(1.4.11)", "(2.4.7)", "(4.1.3;", "(1.4.10;", "(2.4.3)", "(2.4.11)", "checked when the config loads", "NOT catch", "(width, scheme) pair", "pinned in that ONE place", "TEXT search", "dead state")), "README: names the scan's tag set, its `incomplete` handling, the library's own caveat that automated testing cannot detect all violations, what stays manual, and where and how to add an exception (and that a stale one fails)")
say("EXCEPTIONS" not in asp, "scan: the exception count is pinned in ONE place (this suite's pinned_exceptions); the scan's self-test does not pin it a second time")
rep_t = all_ts.get("support/guard-reporter.ts", "")
say(all(k not in code(rep_t) for k in ("EXCEPTIONS", "EXCEPTION_ANNOTATION", "config.grep", "this.whole", "readdirSync", "matched")) and all(("onMatch" not in code(t) and "EXCEPTION_ANNOTATION" not in code(t)) for t in all_ts.values()), "guard: the reporter makes no end-of-run judgement of the exception table, and no accepted element is recorded anywhere (nothing depends on which tests ran: the table's coordinates are checked when the config loads)")
pre_t = code(all_ts.get("support/preflight.ts", ""))
say("problems.push(...validateExceptions(EXCEPTIONS, PROJECT_DEFS));" in pre_t and "findSettledLabels" not in pre_t and "PROJECT_DEFS" in pre_t, "preflight: the exception table's states, widths and schemes are validated when the config loads, against the declared STATES and the configured projects as (width, scheme) pairs")
say(apol.count("export function validateExceptions") == 1 and "import { STATES } from './constants.ts';" in apol and "list('states', e.states, STATES)" in apol and "list('widths', e.widths, widths)" in apol and "list('schemes', e.schemes, schemes)" in apol, "scan: validateExceptions checks every state, width and scheme an entry names, and an empty list")
say("applicable.length === 0" in apol and "applicable.some((p) => p.width === w)" in apol and "applicable.some((p) => p.scheme === sc)" in apol, "scan: validateExceptions applies the pair rule (an entry applies to at least one project; each named width and scheme appears in a project it applies to)")
cons = read("e2e/support/constants.ts")
sm = re.search(r"export const STATES = \[([^\]]*)\] as const;", cons)
states = re.findall(r"'([^']+)'", sm.group(1)) if sm else None
say(bool(states) and len(set(states)) == len(states) and "export type StateLabel = (typeof STATES)[number];" in cons, "states: the state labels are ONE closed `as const` list in constants.ts (distinct) and the StateLabel type is derived from it")
say("export async function settled(page: Page, label: StateLabel)" in fx, "fixture: settled takes `label: StateLabel` (the type check of the e2e script refuses an unknown label wherever and however settled is called)")
say("(STATES as readonly string[]).includes(label)" in fx and "valid states:" in fx, "fixture: settled also checks the label's membership in STATES at run time (a cast or a JS caller could pass anything) and names the valid states")
flow_text = "\n".join(body[f] for f in flow_specs)
dead = [l for l in (states or []) if ("'%s'" % l) not in flow_text and ('"%s"' % l) not in flow_text]
say(states is not None and not dead, "states: every label of STATES appears as a quoted string in at least one flow spec (a TEXT search: it cannot tell a call to settled from any other quoted string)" + ("" if not dead else " (in no flow spec: %s)" % ", ".join(dead)))
say(not any(("findSettledLabels" in t or "function lex" in t) for t in all_ts.values()), "scan: no source scanner of settled labels is left (the set of states is declared, not read from spec text)")
say(len(re.findall(r"\bprojects:", cfg)) == 1 and bool(re.search(r"projects: PROJECT_DEFS\.map\(\(\{ name, width, scheme \}\) => \(\{.*?\}\)\),\s*webServer:", cfg, re.S)) and not re.search(r"\bname:", cfg) and cfg.count("viewport:") == 1, "config: `projects` is EXACTLY the list built from PROJECT_DEFS (no project literal beside the builder, so every project is inside the exception validation)")
say(apol.count("export const EXCEPTIONS: readonly Exception[] = [") == 1, "scan: the exception table is opened exactly once (the selftest's own mutants anchor on that opening, which exists whether the table is empty or not)")
junk = [r for r, d, f in os.walk(app + "/e2e") if any(x in (r + "/").split("/") for x in ("node_modules", "dist", "test-results"))]
say(not junk, "no generated directory inside e2e/")
print("\n".join(out))
PY

check() { python3 -I -B "$checker" "$1" "$runner_pin" "$image_tag" "${2:-$root_mod/pnpm-workspace.yaml}" "$scan_pin" "$pinned_exceptions"; }
out="$(check "$pkg")"; report "$out"

# ---- hermetic mutants: a copy that breaks one rule must FAIL that rule's line (the control copy must be all ok first)
mk_copy() { # <name> -> dir
  local d="$tmp/hm/$1"; mkdir -p "$d"
  cp "$pkg/playwright.config.ts" "$pkg/package.json" "$pkg/README.md" "$pkg/.gitignore" "$root_mod/pnpm-workspace.yaml" "$d/"
  cp -R "$pkg/e2e" "$d/e2e"
  echo "$d"
}
control_dir="$(mk_copy control)"
cout="$(check "$control_dir" "$control_dir/pnpm-workspace.yaml")"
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
  local o fails; o="$(check "$d" "$d/pnpm-workspace.yaml")"; fails="$(grep '^FAIL ' <<<"$o")"
  if [[ "$fails" == *"$5"* ]]; then pass "hermetic mutant: $1 is caught"; else fail "hermetic mutant: $1 went unnoticed" "expected a FAIL naming: $5"; fi
  [[ "$fails" == *"$5"* ]] && echo "MUTATION-RED: hermetic-$1"
}
hmut "forbidOnly false" playwright.config.ts "forbidOnly: true," "forbidOnly: false," "forbidOnly"
hmut "forbidOnly tied to CI" playwright.config.ts "forbidOnly: true," "forbidOnly: !!process.env['CI']," "forbidOnly"
hmut "retries 1" playwright.config.ts "retries: 0," "retries: 1," "retries is 0"
hmut "failOnFlakyTests removed" playwright.config.ts "failOnFlakyTests: true," "" "failOnFlakyTests"
hmut "reused server" playwright.config.ts "reuseExistingServer: false," "reuseExistingServer: true," "reuseExistingServer"
hmut "the scan self-test ignored in no project" playwright.config.ts "...(name === 'narrow' ? {} : { testIgnore: '**/a11y.spec.ts' })," "" "the scan's self-test (no viewport in it) runs in the narrow project only"
hmut "a flow spec ignored in a project" playwright.config.ts "{ testIgnore: '**/a11y.spec.ts' }" "{ testIgnore: '**/account-summary.spec.ts' }" "the scan's self-test (no viewport in it) runs in the narrow project only"
hmut "a viewport class dropped" e2e/support/constants.ts "name: 'medium', width: 768" "name: 'medium', width: 1024" "three viewport classes"
hmut "a second engine" playwright.config.ts "browserName: 'chromium' as const," "browserName: 'chromium' as const, extra: { browserName: 'x' }," "three viewport classes"
hmut "a focused test" e2e/account-summary.spec.ts "test('a dropped" "test.only('a dropped" ".only"
hmut "a skipped test" e2e/account-summary.spec.ts "test('404 says" "test.skip('404 says" ".only"
hmut "an untagged test" e2e/account-summary.spec.ts "{ tag: '@flow:F5' }, async" "async" "carries a tag"
hmut "a tag naming an unknown flow" e2e/account-summary.spec.ts "@flow:F6" "@flow:F9" "unknown: F9"
hmut "a flow with no spec" e2e/flows.yaml "states: [startup-error]" "states: [startup-error]
  - id: F999-mutant
    title: nothing tests this
    screen: nowhere
    states: [none]" "missing: F999-mutant"
hmut "a flow missing from the README table" README.md "| F6 | a build" "| F6x | a build" "the flows table has every manifest id"
hmut "a spec taking the runner with double quotes" e2e/account-summary.spec.ts "import { expect, settled, test } from './support/fixtures.ts';" "import { expect, settled, test } from './support/fixtures.ts';
import { test as raw } from \"@playwright/test\";" "no spec outside the list takes the runner package directly"
hmut "a spec taking the runner with require" e2e/account-summary.spec.ts "import { expect, settled, test } from './support/fixtures.ts';" "import { expect, settled, test } from './support/fixtures.ts';
const raw = require('@playwright/test');" "no spec outside the list takes the runner package directly"
hmut "a spec taking the runner with a dynamic import" e2e/account-summary.spec.ts "import { expect, settled, test } from './support/fixtures.ts';" "import { expect, settled, test } from './support/fixtures.ts';
const raw = await import('@playwright/test');" "no spec outside the list takes the runner package directly"
hmut "a spec taking only the type from the runner" e2e/account-summary.spec.ts "import type { Page } from '@playwright/test';" "import type { Page } from \"@playwright/test\";
import { test as raw } from 'playwright-core';" "no spec outside the list takes the runner package directly"
hmut "the exemption list widened" e2e/support/guard-policy.ts "['a11y.spec.ts', 'guard-policy.spec.ts', 'overflow.spec.ts']" "['a11y.spec.ts', 'guard-policy.spec.ts', 'overflow.spec.ts', 'account-summary.spec.ts']" "exactly a11y.spec.ts, guard-policy.spec.ts and overflow.spec.ts"
hmut "the guard reporter dropped from the config" playwright.config.ts "['./e2e/support/guard-reporter.ts']" "['dot']" "guard reporter is registered"
hmut "the global timeout dropped" playwright.config.ts "  globalTimeout,
" "" "a global timeout bounds the run"
hmut "the teardown final-state check dropped" e2e/support/fixtures.ts "after the last settled" "after the last step" "checks the FINAL state"
hmut "the handshake mark taken out of the page fixture" e2e/support/fixtures.ts "    testInfo.annotations.push({ type: GUARD_ANNOTATION, description: 'page' });
    browserGuardArmed = true;" "    browserGuardArmed = true;" "handshake mark is set by the"
hmut "an overridable app origin option" e2e/support/fixtures.ts "  api: async ({}, use) => {" "  appOrigin: [APP_ORIGIN, { option: true }],
  api: async ({}, use) => {" "allowed origins come from the pinned constants"
hmut "page errors read from the page, not the context" e2e/support/fixtures.ts "context.on('weberror', (w)" "page.on('weberror', (w)" "events are read at the CONTEXT"
hmut "the browser refusal disarmed" e2e/support/fixtures.ts "browserGuardArmed = true;" "browserGuardArmed = false;" "browser.newContext and browser.newPage are refused"
hmut "the first-render wait's bound dropped" e2e/support/fixtures.ts "waitFor({ state: 'attached', timeout: FIRST_RENDER_MS })" "waitFor({ state: 'attached' })" "guarded \`goto\` also waits"
hmut "the first-render wait turned into an assertion" e2e/support/fixtures.ts "await page.locator('#root > *').first().waitFor({ state: 'attached', timeout: FIRST_RENDER_MS });" "await expect(page.locator('#root > *').first()).toBeAttached();" "guarded \`goto\` also waits"
hmut "the skip message dropped" e2e/support/fixtures.ts "skips are not allowed in flow tests" "skips are fine" "skips itself fails at teardown"
hmut "a type import without a semicolon hiding the next line's runner import" e2e/account-summary.spec.ts "import type { Page } from '@playwright/test';" "import type { Page } from './support/protocol.ts'
import { test as raw } from '@playwright/test'" "no spec outside the list takes the runner package directly"
hmut "the run list dropped from the README" README.md "<!-- e2e-run-commands -->" "" "README: the run commands"
hmut "the README catalog line drifted" README.md '"@playwright/test": 1.65.1' '"@playwright/test": 1.64.1' "runner version agreement"
hmut "the image tag drifted from the version" README.md "playwright:$image_tag" "playwright:v1.64.1-noble" "runner version agreement"
hmut "the workspace catalog line drifted" pnpm-workspace.yaml '"@playwright/test": 1.65.1' '"@playwright/test": 1.64.1' "runner version agreement"
hmut "the README prose pin drifted" README.md '`@playwright/test` 1.65.1' '`@playwright/test` 1.64.1' "runner version agreement"
hmut "the image file tag drifted from the version" e2e/runner-image "playwright:v1.65.1-noble@" "playwright:v1.64.1-noble@" "runner version agreement"
hmut "the image file without a digest" e2e/runner-image "@sha256:1507cbfc550a63a6b7396791ca4f00df17beb56342d2447b3f106c306f525579" "" "exactly one line"
hmut "the image file with a short digest" e2e/runner-image "sha256:1507cbfc550a63a6b7396791ca4f00df17beb56342d2447b3f106c306f525579" "sha256:1507cbfc" "exactly one line"
hmut "the image file with a second line" e2e/runner-image "@sha256:1507" "
mcr.microsoft.com/playwright:v1.65.1-noble@sha256:1507" "exactly one line"
hmut "the README recipe names another digest than the file" README.md "sha256:1507cbfc550a" "sha256:1507cbfc550b" "every mention of the runner image is the exact reference"
hmut "the README recipe names the tag without the digest" README.md "-noble@sha256:1507cbfc550a63a6b7396791ca4f00df17beb56342d2447b3f106c306f525579 sleep" "-noble sleep" "every mention of the runner image is the exact reference"
hmut "e2e:prepare made a no-op" package.json '"e2e:prepare": "pnpm --filter @ds-scope/theme run build"' '"e2e:prepare": "true"' "e2e:prepare"
hmut "e2e:prepare with a tail that hides a failure" package.json '"e2e:prepare": "pnpm --filter @ds-scope/theme run build"' '"e2e:prepare": "pnpm --filter @ds-scope/theme run build || true"' "e2e:prepare"
hmut "the README no longer names the prepare script" README.md 'the script `e2e:prepare`' 'the prepare script' "names the three pieces"
hmut "the README no longer names the image file" README.md 'the file `e2e/runner-image`' 'the image file' "names the three pieces"
hmut "the README claims the job already ran" README.md 'The CI job has never run on the hosting platform' 'The CI job runs on the hosting platform' "names the three pieces"
hmut "the README lists the wiring as missing again" README.md "and a first run of the declared CI job on the hosting platform" "and wiring this tier into the monorepo's gates and CI" "no longer lists the scan or the wiring"
hmut "the runner as a range" package.json '"@playwright/test": "catalog:"' '"@playwright/test": "^1.65.1"' "devDependency spelled"
hmut "the e2e script with ||" package.json "tsc -p e2e/tsconfig.json && playwright test" "playwright test || true" "package.json: \`e2e\`"
hmut "a brand name in the README prose" README.md "## Browser tests

" "## Browser tests

The Playwright tier. " "no brand"
hmut "a pin that drifted from the image tag" README.md "playwright:$image_tag" "playwright:v1.64.1-noble" "image tag"
hmut "the README lists the scan as missing again" README.md "Not here yet: other browser engines" "Not here yet: an accessibility scan, other browser engines" "no longer lists the scan or the wiring"
hmut "the scan dropped from settled" e2e/support/fixtures.ts "    await assertAccessible(page, label, { state: label, judgeStale: true });
" "" "the scan runs in \`settled\`"
hmut "the scan dropped from the final-state loop" e2e/support/fixtures.ts "        await assertAccessible(p, 'final', { state: settledLabels.get(p)?.at(-1), judgeStale: false, skipBlank: true });
" "" "the scan runs in \`settled\`"
hmut "a third scan call in the fixture" e2e/support/fixtures.ts "    const served = await api.served();" "    await assertAccessible(page, 'extra', { state: undefined, judgeStale: false });
    const served = await api.served();" "the scan runs in \`settled\`"
hmut "a wcag tag dropped from the scan" e2e/support/a11y-policy.ts "'wcag21aa', 'wcag22aa'];" "'wcag21aa'];" "the tag set is exactly"
hmut "a rule-set tag added to the scan" e2e/support/a11y-policy.ts "'wcag21aa', 'wcag22aa'];" "'wcag21aa', 'wcag22aa', 'best-practice'];" "the tag set is exactly"
hmut "an exception added without the pinned count" e2e/support/a11y-policy.ts "export const EXCEPTIONS: readonly Exception[] = [" "export const EXCEPTIONS: readonly Exception[] = [
  { rule: 'color-contrast', kind: 'violation', reason: 'a long enough reason for the table', states: ['ready'], selector: '.a', nodes: 1 }," "the exception table holds"
hmut "an exception without a reason" e2e/support/a11y-policy.ts "export const EXCEPTIONS: readonly Exception[] = [" "export const EXCEPTIONS: readonly Exception[] = [
  { rule: 'color-contrast', kind: 'violation', reason: 'x', states: ['ready'], selector: '.a', nodes: 1 }," "each with a reason"
hmut "a spec importing the scan library" e2e/account-summary.spec.ts "import { expect, settled, test } from './support/fixtures.ts';" "import { expect, settled, test } from './support/fixtures.ts';
import AxeBuilder from '@axe-core/playwright';" "imported by support/a11y.ts and by no other file"
hmut "a support file importing the scan library by require" e2e/support/overflow.ts "import type { Page } from '@playwright/test';" "import type { Page } from '@playwright/test';
const A = require('axe-core');" "imported by support/a11y.ts and by no other file"
hmut "the scan library no longer imported where it is built" e2e/support/a11y.ts "import AxeBuilder from '@axe-core/playwright';" "import { AxeBuilder } from './fake.ts';" "imported by support/a11y.ts and by no other file"
hmut "a rule disabled in the builder" e2e/support/a11y.ts "const r = await builder.analyze();" "const r = await builder.disableRules(['color-contrast']).analyze();" "no file of e2e/ calls the builder"
hmut "the builder run on a narrower tag set" e2e/support/a11y.ts "values: [...WCAG_TAGS] }" "values: ['wcag2a'] }" "run only on exactly the policy's tag set"
hmut "the builder dropping the incomplete results" e2e/support/a11y.ts "resultTypes: ['violations', 'incomplete'] }" "resultTypes: ['violations'] }" "run only on exactly the policy's tag set"
hmut "a rule set switched on with withTags in the scan file" e2e/support/a11y.ts "const r = await builder.analyze();" "const r = await builder.withTags(['best-practice']).analyze();" "no file of e2e/ calls the builder"
hmut "an element excluded in a spec" e2e/account-summary.spec.ts "const region = (page: Page) =>" "const skipIt = (b: { exclude(s: string): unknown }) => b.exclude('.web-error');
const region = (page: Page) =>" "no file of e2e/ calls the builder"
hmut "builder options set in the policy file" e2e/support/a11y-policy.ts "const MAX_LISTED = 8;" "const MAX_LISTED = 8;
const off = (b: { options(o: unknown): unknown }) => b.options({ rules: { 'target-size': { enabled: false } } });" "no file of e2e/ calls the builder"
hmut "the single-document mode used for every page, frames included" e2e/support/a11y.ts "if (page.frames().length === 1) builder.setLegacyMode(true);" "builder.setLegacyMode(true);" "the single-document mode is used only for a page with no child frame"
hmut "the single-document mode set in a spec helper" e2e/support/overflow.ts "export async function assertNoOverflow" "const legacy = (b: { setLegacyMode(v: boolean): unknown }) => b.setLegacyMode(true);
export async function assertNoOverflow" "only support/a11y.ts may call options or setLegacyMode"
hmut "a second builder configuration in a spec helper" e2e/support/overflow.ts "export async function assertNoOverflow" "const other = (b: { options(o: unknown): unknown }) => b.options({ runOnly: { type: 'tag', values: ['wcag2a'] } });
export async function assertNoOverflow" "only support/a11y.ts may call options"
hmut "the incomplete results ignored by the policy" e2e/support/a11y-policy.ts "['incomplete', results.incomplete]" "['incomplete', [] as readonly RawRule[]]" "AND incomplete results"
hmut "the stale check dropped from the policy" e2e/support/a11y-policy.ts "if (got !== e.nodes)" "if (got < 0)" "judges a stale entry"
hmut "the exception count not exact" e2e/support/a11y-policy.ts "if (got !== e.nodes)" "if (got === 0)" "judges a stale entry"
hmut "the dark project removed" e2e/support/constants.ts "  { name: 'narrow-dark', width: 360, scheme: 'dark' },
" "" "narrow-dark, runs the flows"
hmut "the default web-server command made preview-only" playwright.config.ts "command: previewOnly ? \`vite preview --outDir .e2e-out/main" "command: true ? \`vite preview --outDir .e2e-out/main" "default web-server commands are unchanged"
hmut "the second default build changed" playwright.config.ts ": \`env -u VITE_API_BASE_URL vite build" ": \`vite build" "default web-server commands are unchanged"
hmut "the preview-only refusal removed" playwright.config.ts "E2E_PREVIEW_ONLY is refused" "E2E_PREVIEW_ONLY is allowed" "E2E_PREVIEW_ONLY is refused unless it is 1"
hmut "the preview-only switch allowed under CI" playwright.config.ts "process.env['CI'] !== undefined && process.env['CI'] !== ''" "false" "E2E_PREVIEW_ONLY is refused whenever CI is set"
hmut "the validation of the exception table removed from the pre-flight" e2e/support/preflight.ts "problems.push(...validateExceptions(EXCEPTIONS, PROJECT_DEFS));" "" "the exception table's states, widths and schemes are validated when the config loads"
hmut "widths no longer validated" e2e/support/a11y-policy.ts "list('widths', e.widths, widths)" "true" "validateExceptions checks every state, width and scheme"
hmut "schemes no longer validated" e2e/support/a11y-policy.ts "list('schemes', e.schemes, schemes)" "true" "validateExceptions checks every state, width and scheme"
hmut "states no longer validated" e2e/support/a11y-policy.ts "list('states', e.states, STATES)" "true" "validateExceptions checks every state, width and scheme"
hmut "the no-project-runs-this-combination refusal removed (the entry is still refused, by the dead-width and dead-scheme checks, with another message)" e2e/support/a11y-policy.ts "if (applicable.length === 0) {" "if (applicable.length < 0) {" "validateExceptions applies the pair rule"
hmut "the dead-scheme check removed" e2e/support/a11y-policy.ts "!applicable.some((p) => p.scheme === sc)" "false" "validateExceptions applies the pair rule"
hmut "validateExceptions no longer reading the declared list of states" e2e/support/a11y-policy.ts "list('states', e.states, STATES)" "list('states', e.states, e.states)" "validateExceptions checks every state, width and scheme"
hmut "the run-time membership check removed from settled" e2e/support/fixtures.ts "if (!(STATES as readonly string[]).includes(label)) throw new Error(" "if (false) throw new Error(" "also checks the label's membership in STATES at run time"
hmut "the label parameter of settled widened to string" e2e/support/fixtures.ts "export async function settled(page: Page, label: StateLabel)" "export async function settled(page: Page, label: string)" "settled takes \`label: StateLabel\`"
hmut "a state label declared and used by no flow spec (a dead state)" e2e/support/constants.ts "export const STATES = [" "export const STATES = ['ghost-state', " "every label of STATES appears as a quoted string in at least one flow spec"
hmut "a source scanner of settled labels brought back" e2e/support/guard-policy.ts "export function isExempt(" "export function findSettledLabels(source: string): string[] { return source.match(/settled/g) ?? []; }
export function isExempt(" "no source scanner of settled labels is left"
hmut "the dead-width check removed" e2e/support/a11y-policy.ts "!applicable.some((p) => p.width === w)" "false" "validateExceptions applies the pair rule"
hmut "a project written by hand beside the builder" playwright.config.ts "  })),
  webServer: [" "  })).concat([{ name: 'tablet', use: { viewport: { width: 1024, height: 800 } } }]),
  webServer: [" "projects\` is EXACTLY the list built from PROJECT_DEFS"
hmut "the end-of-run judgement of the table brought back into the reporter" e2e/support/guard-reporter.ts "import { E2E_DIR, GUARD_ANNOTATION, isExempt } from './guard-policy.ts';" "import { EXCEPTIONS } from './a11y-policy.ts';
import { E2E_DIR, GUARD_ANNOTATION, isExempt } from './guard-policy.ts';
void EXCEPTIONS;" "the reporter makes no end-of-run judgement of the exception table"
hmut "the README without the static-validation rule" README.md "Every coordinate of an entry must exist, and that is checked when the config loads" "Every coordinate of an entry is checked at the end of a whole run" "where and how to add an exception"
hmut "the README without the pair rule" README.md "(width, scheme) pair" "width and scheme" "where and how to add an exception"
hmut "the README without what is not caught" README.md "What this does NOT catch" "What this catches" "where and how to add an exception"
hmut "the exception count pinned a second time in the scan self-test" e2e/a11y.spec.ts "  test('policy: no exception applies to a state with no label" "  test('pin', { tag: '@support' }, () => { void EXCEPTIONS.length; });
  test('policy: no exception applies to a state with no label" "pinned in ONE place"
hmut "the README loses the focus-not-obscured criterion" README.md "(2.4.11)" "(2.4.12)" "README: names the scan's tag set"
hmut "the scan self-test without the contrast case" e2e/a11y.spec.ts "rule: 'color-contrast', id: 'c-pale'" "rule: 'colour-contrast', id: 'c-pale'" "its self-test names a page for each"
hmut "the scan version drifted in the workspace file" pnpm-workspace.yaml '"@axe-core/playwright": 4.14.0' '"@axe-core/playwright": 4.13.0' "scan version agreement"
hmut "the scan version drifted in the README line" README.md '"@axe-core/playwright": 4.14.0' '"@axe-core/playwright": 4.13.0' "scan version agreement"
hmut "the scan version drifted in the README prose" README.md '`@axe-core/playwright` 4.14.0' '`@axe-core/playwright` 4.13.0' "scan version agreement"
hmut "the scan library as a range" package.json '"@axe-core/playwright": "catalog:"' '"@axe-core/playwright": "^4.14.0"' "the scan library is a devDependency spelled"
hmut "the README without the library's own caveat" README.md "cannot detect all types of WCAG violations" "cannot detect some violations" "the library's own caveat"
hmut "the README without the stale-exception rule" README.md "FAILS as stale at that state's" "is reported at that state's" "where and how to add an exception"
hmut "a brand name in the scan paragraph" README.md "The accessibility scan. \`settled(page, label)\` runs it" "The accessibility scan, a Deque product. \`settled(page, label)\` runs it" "no brand"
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
  # the official image sets the browsers path for every user; a user without that variable (or without the image's home) falls back
  # to the home cache, then to the image's own directory
  browsers="${PLAYWRIGHT_BROWSERS_PATH:-}"
  if [[ -z "$browsers" ]]; then
    for browsers in "$orig_home/.cache/ms-playwright" /ms-playwright; do [[ -d "$browsers" ]] && break; done
  fi
  if [[ -z "$(find "$browsers" -maxdepth 1 -name 'chromium*' 2>/dev/null | head -n 1)" ]]; then
    skip "live section" "no browser build under $browsers: run this inside the official image (tag $image_tag); the suite never downloads a browser"
  else
    export PLAYWRIGHT_BROWSERS_PATH="$browsers" PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
    ws="$tmp/ws"; mkdir -p "$ws/packages" "$ws/apps" "$tmp/pnpmhome"
    export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
    live_start=$SECONDS
    cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$ws/"
    # the workspace file carries the runner's catalog line (the hermetic section checks it agrees with the pin); a workspace file
    # without it (an older copy of the monorepo root) gets the line injected in scratch only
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
      # the tier is run THE WAY THE ROOT'S CI JOB RUNS IT: from the workspace root, the unit's own prepare script, then its own e2e script
      out="$(cd "$ws" && timeout 60 pnpm --dir apps/web run e2e:prepare 2>&1)" && [[ -f "$ws/packages/theme/dist/theme.css" ]] && pass "live: e2e:prepare (run from the workspace root) builds the theme stylesheet (the app imports it)" || fail "live: e2e:prepare" "$(head -c 200 <<<"$out")"

      gr="./e2e/support/guard-reporter.ts" # a command line that replaces the reporters must name the guard reporter (the config refuses otherwise)
      # the runner is called through the app's own .bin on PATH (what `pnpm exec` does, minus a package-manager start-up per call: the web servers' `vite` commands resolve there too)
      pw_path="$pk/node_modules/.bin:$PATH"
      tier() { (cd "$pk" && PATH="$pw_path" timeout 200 playwright test --reporter=list,"$gr" "$@" 2>&1); }
      e2e_script() { (cd "$pk" && timeout 200 pnpm e2e --reporter=list,"$gr" "$@" 2>&1); }
      coverage() { (cd "$pk" && PATH="$pw_path" timeout 60 playwright test --list --reporter=json 2>/dev/null | node e2e/support/flow-coverage.ts e2e/flows.yaml 2>&1); }
      # E2E_PREVIEW_ONLY=1 serves the two outputs the first run built (the config refuses it without them): for every mutant that touches only e2e/
      tier_fast() { CI='' E2E_PREVIEW_ONLY=1 tier "$@"; } # the config refuses the switch while CI is set: this suite runs under CI and empties it for the one process that uses the switch
      e2e_script_fast() { CI='' E2E_PREVIEW_ONLY=1 e2e_script "$@"; }
      # a mutant that changes the APP (src/, index.html, the theme or the formatter, all bundled into the app) needs ONE output rebuilt, the one the selection visits (.e2e-out/main: the
      # flows other than F6 never open the no-key output, and the e2e-only mutants never needed either): the same command the config runs (`vite build --outDir .e2e-out/main
      # --emptyOutDir` with VITE_API_BASE_URL set to the fake API), then the tier on the preview-only path. It refuses a mutation that did not reach the built output (a stale
      # output would make a GREEN-expected vacuity case pass for nothing).
      api_origin="$(cd "$pk" && node -e "import('./e2e/support/constants.ts').then((m) => console.log(m.API_ORIGIN))" 2>/dev/null)"
      rebuild_main() { [[ -n "$api_origin" ]] && (cd "$pk" && PATH="$pw_path" VITE_API_BASE_URL="$api_origin" timeout 80 vite build --outDir .e2e-out/main --emptyOutDir >"$tmp/build-main.log" 2>&1); }
      build_main() {
        rebuild_main || return 1
        ! diff -rq "$tmp/pristine-main" "$pk/.e2e-out/main" >/dev/null 2>&1
      }
      # the narrowest selections that can go red (a mutant proven RED on ONE test, after the same selection ran green, is a proof; the whole tier ran green above): the F1 tests differ
      # only in their recorded answer, so ONE of the four stands for the flow, and the JPY one is named where the zero-decimal currency is what the mutant breaks
      f1a='account-get\.200 .*@flow:F1'
      f1j='accounts-list-last\.200 .*@flow:F1'
      tier_app() { build_main || { echo "tier_app: the mutated app did not build, or its output equals the unmutated one: $(tail -n 3 "$tmp/build-main.log" | head -c 300)"; return 97; }; tier_fast "$@"; }
      tsc_e2e() { (cd "$pk" && timeout 90 pnpm exec tsc -p e2e/tsconfig.json 2>&1); }

      # E2E_PREVIEW_ONLY (the speed switch of the mutants below) is refused while no output exists yet, and for any value but 1: this runs BEFORE the first build
      o="$(cd "$pk" && CI='' E2E_PREVIEW_ONLY=1 PATH="$pw_path" timeout 60 playwright test --list 2>&1)"; rc=$?
      if [[ $rc -ne 0 && "$o" == *"E2E_PREVIEW_ONLY is refused: no built output in .e2e-out/main, .e2e-out/nokey"* ]]; then pass "live: E2E_PREVIEW_ONLY=1 is refused while no build output exists (the preview-only server never starts on nothing)"; else fail "live: E2E_PREVIEW_ONLY=1 with no output was not refused" "rc=$rc $(head -c 200 <<<"$o")"; fi
      o="$(cd "$pk" && CI='' E2E_PREVIEW_ONLY=true PATH="$pw_path" timeout 60 playwright test --list 2>&1)"; rc=$?
      if [[ $rc -ne 0 && "$o" == *"the only accepted value is 1"* ]]; then pass "live: any E2E_PREVIEW_ONLY value other than 1 is refused"; else fail "live: E2E_PREVIEW_ONLY=true was not refused" "rc=$rc $(head -c 200 <<<"$o")"; fi

      o="$(cd "$pk" && CI=true E2E_PREVIEW_ONLY=1 PATH="$pw_path" timeout 60 playwright test --list 2>&1)"; rc=$?
      if [[ $rc -ne 0 && "$o" == *"E2E_PREVIEW_ONLY is not allowed when CI is set"* ]]; then pass "live: E2E_PREVIEW_ONLY=1 is refused while CI is set (before any other check of it)"; else fail "live: E2E_PREVIEW_ONLY=1 under CI was not refused" "rc=$rc $(head -c 200 <<<"$o")"; fi

      expected_tests=96 # 21 flow and support tests in each of the four projects (three widths and narrow-dark), and the scan's self-tests in the narrow project only
      t0=$SECONDS
      root_tier() { (cd "$ws" && timeout 60 pnpm --dir apps/web run e2e:prepare 2>&1 && timeout 250 pnpm --dir apps/web run e2e 2>&1); }
      out="$(root_tier)"; rc=$?
      tier_secs=$((SECONDS - t0))
      summary="$(grep -E '^ *[0-9]+ passed' <<<"$out" | tail -n 1 | sed 's/^ *//')"
      if [[ $rc -eq 0 && "$summary" =~ ^$expected_tests\ passed ]]; then pass "live: pnpm --dir apps/web run e2e:prepare then run e2e (type check, then the tier), as the root runs them, is green: $summary; ${tier_secs}s wall including the stylesheet build and both app builds"
      else fail "live: pnpm e2e" "rc=$rc; $(grep -E 'failed|Error|error TS' <<<"$out" | head -n 3 | head -c 300)"; fi
      out="$(coverage)"; rc=$?
      [[ $rc -eq 0 ]] && pass "live: flow coverage is green ($(tail -n 1 <<<"$out"))" || fail "live: flow coverage" "$(head -c 240 <<<"$out")"

      # pristine copies of everything a mutant touches, restored after each mutant and compared with the app's own files at the end
      cp -R "$pk/.e2e-out/main" "$tmp/pristine-main"
      tar -C "$ws" -cf "$tmp/pristine.tar" apps/web/e2e apps/web/src apps/web/index.html apps/web/README.md apps/web/playwright.config.ts apps/web/package.json apps/web/.e2e-out packages/format/src packages/theme/dist
      restore() { rm -f "$pk"/e2e/zz-mutant-* "$pk"/e2e/support/zz-mutant-* "$pk"/zz-mutant-*; rm -rf "$pk/.e2e-out"; tar -C "$ws" -xf "$tmp/pristine.tar"; }
      patch() { # <file> <old> <new>: fails when the text is absent (a patch that changes nothing is a failure)
        python3 -I -B - "$1" "$2" "$3" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s: sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PY
      }
      controls=" |root_tier|" # the root-style run above is the green control of the prepare mutant below
      mutant() { # <name> <patcher function> <reason regex> <command...>: control GREEN, then the mutant RED for the stated reason
        local name="$1" patcher="$2" reason="$3"; shift 3
        local ctl=("$@") o rc
        [[ "$1" == tier_app ]] && ctl[0]=tier_fast # the control of an app mutant is the same selection on the unmutated outputs (restored below, equal to a fresh build)
        local key="${ctl[*]}"
        case "$1" in tier_fast|tier_app|e2e_script_fast) key="tier_fast";; esac # one control for the runs on the preview-only path: see `fast_control` below
        restore
        if [[ "$controls" != *"|$key|"* ]]; then
          o="$(${ctl[@]+"${ctl[@]}"})"; rc=$?
          if [[ $rc -ne 0 ]]; then fail "live mutant $name: its control (the same command, unmutated) is not green" "$(grep -E 'failed|Error|error TS' <<<"$o" | head -n 2 | head -c 240)"; return; fi
          controls="$controls|$key|"
        fi
        if ! "$patcher"; then restore; fail "live mutant $name: the patch did not apply"; return; fi
        o="$("$@")"; rc=$?
        restore
        [[ $rc -ne 0 ]] && grep -Eq -- "$reason" <<<"$o" && echo "MUTATION-RED: live-$name"
        if [[ $rc -eq 0 ]]; then fail "live mutant $name: stayed GREEN"
        elif grep -Eq -- "$reason" <<<"$o"; then pass "live mutant: $name is RED for its stated reason (/$reason/), after a green control"
        else fail "live mutant $name: RED, but not for the stated reason /$reason/" "$(grep -E 'Error|error|✘' <<<"$o" | head -n 3 | head -c 300)"; fi
      }
      p_noprepare() { patch "$pk/package.json" '"e2e:prepare": "pnpm --filter @ds-scope/theme run build"' '"e2e:prepare": "true"' && rm -rf "$ws/packages/theme/dist"; }
      mutant "e2e:prepare made a no-op, with no stylesheet built (the tier needs the theme package)" p_noprepare 'failed to resolve import "@ds-scope/theme/css"' root_tier
      (cd "$ws" && timeout 60 pnpm --dir apps/web run e2e:prepare >/dev/null 2>&1) # the mutant removed the stylesheet: build it again for the cases below
      p_money() { patch "$ws/packages/format/src/money.ts" "options.currencyDisplay ?? 'symbol'" "options.currencyDisplay ?? 'code'"; }
      p_wide() { patch "$pk/src/screens/AccountSummary.tsx" '<h2 id="account-summary-title">Account</h2>' '<h2 id="account-summary-title">Account</h2><div style={{ width: 2000, height: 4 }} />'; }
      p_rawbody() {
        patch "$pk/src/wiring.ts" "fetch: globalThis.fetch.bind(globalThis)," "fetch: async (u: string, i: never) => { const r = await globalThis.fetch(u, i); (globalThis as unknown as { __raw: string }).__raw = await r.clone().text(); return r; }," &&
        patch "$pk/src/ErrorNotice.tsx" "<p>{wording.detail}</p>" "<p>{wording.detail}</p><pre>{(globalThis as unknown as { __raw?: string }).__raw ?? ''}</pre>"
      }
      p_noretry() { patch "$pk/src/ErrorNotice.tsx" "info.retry === undefined ? null : (" "true ? null : ("; }
      p_validbody() { patch "$pk/e2e/support/fake-api.ts" "delete body.balance['currency'];" "void body;"; }
      p_only() { patch "$pk/e2e/account-summary.spec.ts" 'test(`${row.label} renders' 'test.only(`${row.label} renders'; }
      p_flow_nospec() { printf '  - id: F999-mutant\n    title: nothing tests this\n    screen: nowhere\n    states: [none]\n' >>"$pk/e2e/flows.yaml"; }
      p_unknown_tag() { patch "$pk/e2e/account-summary.spec.ts" "tag: '@flow:F1'" "tag: '@flow:F9'"; }
      p_noop_overflow() { patch "$pk/e2e/support/overflow.ts" "return page.evaluate((): Finding[] => {" "if (Date.now() > 0) return [];
  return page.evaluate((): Finding[] => {"; }
      p_third_party() { patch "$pk/index.html" '<div id="root"></div>' '<div id="root"></div><img src="http://localhost:4176/pixel.png" alt="" width="1" height="1" />'; }
      p_type_error() { printf "\nconst notANumber: number = 'x';\nvoid notANumber;\n" >>"$pk/e2e/account-summary.spec.ts"; }
      p_console_error() { patch "$pk/src/main.tsx" "const host = document.getElementById('root');" "console.error('boom');
const host = document.getElementById('root');"; }
      p_no_settled() { patch "$pk/e2e/account-summary.spec.ts" "    await settled(page, 'startup-error');
" ""; }

      p_late() { cat >"$pk/e2e/zz-mutant-late.spec.ts" <<'TS'
import { expect, settled, test } from './support/fixtures.ts';
test('state changed after the last settled', { tag: '@flow:F1' }, async ({ page, api }) => {
  await api.script({ kind: 'fixture', fixture: 'account-get.200' });
  await page.goto('/');
  await expect(page.locator('dl.web-summary dd')).toHaveText(['Operating account', '€1,234,567.89']);
  await settled(page, 'ready');
  await page.evaluate(() => {
    const d = document.createElement('div');
    d.style.cssText = 'width:2000px;height:10px';
    document.body.append(d);
  });
});
TS
      }
      p_raw_dq() { cat >"$pk/e2e/zz-mutant-raw.spec.ts" <<'TS'
import { test as raw } from "@playwright/test";
raw('raw test, no guard', { tag: '@flow:F1' }, async ({ page }) => {
  await page.goto('/');
  await page.evaluate(() => {
    console.error('boom');
    const d = document.createElement('div');
    d.style.cssText = 'width:2000px;height:10px';
    document.body.append(d);
  });
});
TS
      }
      p_raw_reexport() {
        printf "export { test } from '@playwright/test';\n" >"$pk/e2e/support/zz-mutant-raw.ts"
        cat >"$pk/e2e/zz-mutant-raw.spec.ts" <<'TS'
import { test } from './support/zz-mutant-raw.ts';
test('raw test through a re-export, no guard', { tag: '@flow:F1' }, async ({ page }) => {
  await page.goto('/');
  await page.evaluate(() => {
    console.error('boom');
    const d = document.createElement('div');
    d.style.cssText = 'width:2000px;height:10px';
    document.body.append(d);
  });
});
TS
      }
      p_no_final() { patch "$pk/e2e/support/fixtures.ts" "for (const p of context.pages()) {" "for (const p of [] as Page[]) {"; }
      p_no_reporter() { patch "$pk/playwright.config.ts" "['./e2e/support/guard-reporter.ts']" "['dot']"; }
      p_no_scan() { patch "$pk/playwright.config.ts" "if (process.env['TEST_WORKER_INDEX'] === undefined) {" "if (false as boolean) {"; }
      p_widen() { patch "$pk/e2e/support/guard-policy.ts" "['a11y.spec.ts', 'guard-policy.spec.ts', 'overflow.spec.ts']" "['a11y.spec.ts', 'guard-policy.spec.ts', 'overflow.spec.ts', 'account-summary.spec.ts']"; }
      p_jpy_digits() { patch "$ws/packages/format/src/money.ts" "const digits = resolved.maximumFractionDigits;" "const digits = 2;"; }
      p_hidden_ignored() { patch "$pk/e2e/support/overflow.ts" "if (inHiddenLabel(el)) continue;" ""; }
      p_hidden_any() { patch "$pk/e2e/support/overflow.ts" "r.height <= 1 && st.overflowX === 'hidden' && st.overflowY === 'hidden' && clipped;" "r.height <= 1 && st.overflowX === 'hidden' && st.overflowY === 'hidden';"; }
      # THE control of every mutant that runs the tier on the preview-only path (tier_fast, tier_app, e2e_script_fast): ONE real run of an unmutated selection on that path (the F1 test
      # of the first recorded answer, narrow project), green. Every other selection those mutants use is a subset of the whole tier (a subset of the run above: the same unmutated
      # sources, the same projects, the same fixtures, `retries: 0`), which ran green above through the type check and both builds; running each selection alone again before
      # its mutant only repeated that. When this run is not green nothing is registered, and every mutant runs its own control and says so.
      restore
      o="$(tier_fast --project=narrow --grep "$f1a")"; rc=$?
      if [[ $rc -eq 0 ]]; then controls="$controls|tier_fast|"; else fail "live control: the preview-only path is not green on an unmutated F1 test" "$(grep -E 'failed|Error' <<<"$o" | head -n 2 | head -c 240)"; fi
      mutant "the money formatter drops the currency symbol" p_money '1,234,567\.89' tier_app --project=narrow --grep "$f1a"
      mutant "a 2000 px element in the screen (overflow at 360 px)" p_wide 'state "ready" at 360 px: overflow' tier_app --project=narrow --grep "$f1a"
      mutant "the error branch renders the raw body" p_rawbody 'must not contain' tier_app --project=narrow --grep '@flow:F4'
      mutant "the retry control removed" p_noretry 'reachable with Tab' tier_app --project=narrow --grep '@flow:F2'
      mutant "the fake API answers the valid body instead of the invalid one" p_validbody "getByRole\('alert'\)" tier_fast --project=narrow --grep '@flow:F4'
      mutant "a test.only added" p_only "forbidOnly" tier_fast --project=wide --grep "$f1a"
      mutant "a flow in the manifest with no spec" p_flow_nospec 'flow F999-mutant has no test' coverage
      mutant "a spec tag naming an unknown flow" p_unknown_tag 'flow "F9" that is not in the manifest' coverage
      mutant "the overflow helper turned into a no-op" p_noop_overflow 'resolved instead of rejected' tier_fast --project=narrow e2e/overflow.spec.ts --grep '2000 px element'
      mutant "a third-party request added to the app" p_third_party 'left the two local origins' tier_app --project=narrow --grep "$f1a"
      mutant "a type error in a spec (the e2e script type-checks first)" p_type_error 'error TS2322' e2e_script_fast --project=narrow --grep '@flow:F6'
      mutant "a console error at startup" p_console_error 'console errors' tier_app --project=narrow --grep "$f1a"
      mutant "a spec that never checks a state" p_no_settled 'states checked with settled' tier_fast --project=narrow --grep '@flow:F6'
      mutant "the zero-decimal currency shown with two decimals" p_jpy_digits '¥0\.00' tier_app --project=narrow --grep "$f1j"
      mutant "a state changed after the last settled (a 2000 px element)" p_late 'after the last settled' tier_fast --project=narrow --grep "state changed after the last settled|$f1a"
      mutant "a spec taking the runner's own test, double-quoted import" p_raw_dq 'imports the runner package directly' tier_fast --project=narrow --grep "$f1a"
      mutant "a spec taking the runner's own test through a re-export" p_raw_reexport 'did not go through the guarded fixture' tier_fast --project=narrow --grep "raw test through a re-export|$f1a"
      mutant "the exemption list widened to a flow spec" p_widen 'exemption list is exactly' tier_fast --project=narrow e2e/guard-policy.spec.ts --grep 'exemption list is exactly'
      mutant "the visually-hidden label reported again" p_hidden_ignored 'visually-hidden label' tier_fast --project=narrow e2e/overflow.spec.ts --grep 'visually-hidden'
      mutant "any 1 px box treated as visually hidden (no clip needed)" p_hidden_any 'visually-hidden label' tier_fast --project=narrow e2e/overflow.spec.ts --grep 'visually-hidden'
      # the accessibility scan on the REAL app: a broken screen must go RED with the rule id, and GREEN once the scan call is removed
      p_noname() { patch "$pk/src/ErrorNotice.tsx" "          Try again
        </Button>" "          <span aria-hidden=\"true\">Try again</span>
        </Button>"; }
      p_contrast() { patch "$ws/packages/theme/dist/theme.css" "--ds-color-text-primary: #1b2028;" "--ds-color-text-primary: #c8ccd2;"; }
      p_region() { patch "$pk/src/DataView.tsx" 'aria-live="polite" aria-busy' 'aria-live="loud" aria-busy'; }
      mutant "the retry button loses its accessible name (scan: button-name)" p_noname 'button-name \((critical|serious|moderate|minor), violation\) at' tier_app --project=narrow --grep '@flow:F2'
      mutant "the body text colour is almost the page colour (scan: color-contrast)" p_contrast 'color-contrast \((critical|serious|moderate|minor), violation\) at' tier_app --project=narrow --grep "$f1a"
      mutant "the live region gets an invalid aria-live value (scan: aria-valid-attr-value)" p_region 'aria-valid-attr-value \((critical|serious|moderate|minor), violation\) at' tier_app --project=narrow --grep "$f1a"
      # the scan message names the state, the viewport and the rule (read once, from the contrast mutant at the widest viewport)
      p_contrast_wide() { p_contrast; }
      mutant "the same contrast break, read at 1280 px: the message names the state and the width" p_contrast_wide 'state "ready" at 1280 px: accessibility: [0-9]+ finding' tier_app --project=wide --grep "$f1a"
      # the policy table on the real app: an exception that matches nothing fails as stale at its own state; a real entry silences exactly its element
      p_stale() { patch "$pk/e2e/support/a11y-policy.ts" "export const EXCEPTIONS: readonly Exception[] = [" "export const EXCEPTIONS: readonly Exception[] = [
  { rule: 'color-contrast', kind: 'violation', reason: 'a reason long enough for the table', states: ['ready'], selector: '.nothing', nodes: 1 },"; }
      mutant "an exception that matches nothing in a state it names (stale)" p_stale 'stale exception: color-contrast \(violation\) at \.nothing says 1 element\(s\) in this state and 0 matched' tier_fast --project=narrow --grep "$f1a"
      p_scan_import() { printf "import AxeBuilder from '@axe-core/playwright';\nimport { test } from './support/fixtures.ts';\ntest('a spec building its own scan', { tag: '@flow:F1' }, async ({ page }) => {\n  void AxeBuilder;\n  await page.goto('/');\n});\n" >"$pk/e2e/zz-mutant-scan.spec.ts"; }
      mutant "a spec importing the scan library (refused when the config loads)" p_scan_import 'zz-mutant-scan\.spec\.ts:1 imports the accessibility scan library directly' tier_fast --project=narrow --grep "$f1a"
      # vacuity: with the scan call removed from `settled` and from the final-state loop, the SAME broken screens go GREEN, so the scan is what catches them
      p_noscan_settled() { patch "$pk/e2e/support/fixtures.ts" "    await assertAccessible(page, label, { state: label, judgeStale: true });
" ""; }
      p_noscan_final() { patch "$pk/e2e/support/fixtures.ts" "        await assertAccessible(p, 'final', { state: settledLabels.get(p)?.at(-1), judgeStale: false, skipBlank: true });
" ""; }
      unscanned() { # <name> <screen patcher> <grep>
        local name="$1" broke="$2" g="$3"
        restore; "$broke" || { restore; fail "live vacuity $name: the screen mutation did not apply"; return; }
        p_noscan_settled && p_noscan_final || { restore; fail "live vacuity $name: the scan removal did not apply"; return; }
        local o rc; o="$(tier_app --project=narrow --grep "$g")"; rc=$?
        restore
        if [[ $rc -eq 0 ]]; then pass "live vacuity: $name goes GREEN once the scan call is removed from settled and from the final-state loop (so the scan is what catches it)"; else fail "live vacuity $name: still RED without the scan" "$(grep -E 'Error|error' <<<"$o" | head -n 2 | head -c 240)"; fi
      }
      unscanned "the nameless retry button" p_noname '@flow:F2'
      unscanned "the low-contrast body text" p_contrast "$f1a"
      unscanned "the invalid live-region value" p_region "$f1a"

      # the dark scheme: ONE project runs the flows under it. A break that exists only in the dark palette is RED there (control green above) and GREEN in the light project
      p_dark() { patch "$ws/packages/theme/dist/theme.css" "    --ds-color-text-primary: #f8f9fa;" "    --ds-color-text-primary: #2a313b;"; }
      mutant "the dark palette's body text is almost the page colour (scan: color-contrast, in narrow-dark)" p_dark 'color-contrast \((critical|serious|moderate|minor), violation\) at' tier_app --project=narrow-dark --grep "$f1a"
      restore; p_dark; o="$(tier_app --project=narrow --grep "$f1a")"; rc=$?; restore
      if [[ $rc -eq 0 ]]; then pass "live vacuity: the same dark-palette break is GREEN in the light narrow project (so the dark project is what sees it)"; else fail "live vacuity: the dark-palette break is RED in the light project too" "$(grep -E 'Error|error' <<<"$o" | head -n 2 | head -c 240)"; fi

      # an exception that names a coordinate that does not exist (here a width no project has) is a STATIC fact: refused when the config loads, whatever runs
      # (the whole tier, a listing, a grep, one project with one spec file). The same entry goes GREEN once the validation is removed (so the validation is what refuses it).
      p_unreached() { patch "$pk/e2e/support/a11y-policy.ts" "export const EXCEPTIONS: readonly Exception[] = [" "export const EXCEPTIONS: readonly Exception[] = [
  { rule: 'color-contrast', kind: 'violation', reason: 'a reason long enough for the table', states: ['ready'], selector: '.nothing', nodes: 1, widths: [999] },"; }
      p_unreached_nocheck() { p_unreached && patch "$pk/e2e/support/preflight.ts" "problems.push(...validateExceptions(EXCEPTIONS, PROJECT_DEFS));" ""; }
      unk='exception #0 \(color-contrast, violation, at \.nothing\): unknown width 999; valid widths: 360, 768, 1280'
      mutant "an exception that names a width no project has (refused when the config loads: the whole run)" p_unreached "$unk" tier_fast
      mutant "the same entry, listing the tests (--list)" p_unreached "$unk" tier_fast --list
      mutant "the same entry, one grep (--grep)" p_unreached "$unk" tier_fast --project=narrow --grep "$f1a"
      mutant "the same entry, one project and one spec file" p_unreached "$unk" tier_fast --project=narrow e2e/account-summary.spec.ts --grep '@flow:F6'
      restore; p_unreached_nocheck; o="$(tier_fast --project=narrow --grep "$f1a")"; rc=$?; restore
      if [[ $rc -eq 0 ]]; then pass "live vacuity: the same unknown-width entry goes GREEN once the validation is removed from the pre-flight (so the validation is what refuses it)"; else fail "live vacuity: the unknown-width entry is refused without the validation" "$(grep -E 'unknown|Error' <<<"$o" | head -n 2 | head -c 240)"; fi
      p_dead_pair() { patch "$pk/e2e/support/a11y-policy.ts" "export const EXCEPTIONS: readonly Exception[] = [" "export const EXCEPTIONS: readonly Exception[] = [
  { rule: 'color-contrast', kind: 'violation', reason: 'a reason long enough for the table', states: ['offline'], selector: '.nothing', nodes: 1, widths: [768], schemes: ['dark'] },"; }
      pair='exception #0 \(color-contrast, violation, at \.nothing\): no project runs this combination of widths and schemes.*768 px light \(medium\).*360 px dark \(narrow-dark\)'
      mutant "an exception for 768 px under the dark scheme, which no project runs (the pair rule, a whole run)" p_dead_pair "$pair" tier_fast
      mutant "the same 768 px dark entry, listing the tests (--list)" p_dead_pair "$pair" tier_fast --list
      p_unreached_state() { patch "$pk/e2e/support/a11y-policy.ts" "export const EXCEPTIONS: readonly Exception[] = [" "export const EXCEPTIONS: readonly Exception[] = [
  { rule: 'color-contrast', kind: 'violation', reason: 'a reason long enough for the table', states: ['raedy'], selector: '.nothing', nodes: 1 },"; }
      mutant "an exception that names a state outside the declared list (named, with the valid states)" p_unreached_state 'exception #0 \(color-contrast, violation, at \.nothing\): unknown state "raedy"; valid states: .*"ready"' tier_fast --list

      # the declared list of states: the type check refuses an unknown label however settled is reached, and settled re-checks at run time
      scratch_spec() { printf "import type { Page } from '@playwright/test';\nimport { settled, test } from './support/fixtures.ts';\n%s\n" "$1" >"$pk/e2e/zz-mutant-state.spec.ts"; }
      p_state_plain() { scratch_spec "test('unknown label', async ({ page }) => { await settled(page, 'no-such-state'); });"; }
      p_state_alias() { printf "import { settled as s, test } from './support/fixtures.ts';\ntest('unknown label, aliased', async ({ page }) => { await s(page, 'no-such-state'); });\n" >"$pk/e2e/zz-mutant-state.spec.ts"; }
      p_state_wrap_string() { scratch_spec "const wrap = (p: Page, l: string) => settled(p, l);
test('wrapper typed string', async ({ page }) => { await wrap(page, 'ready'); });"; }
      p_state_wrap_label() { scratch_spec "import type { StateLabel } from './support/constants.ts';
const wrap = (p: Page, l: StateLabel) => settled(p, l);
test('wrapper typed StateLabel', async ({ page }) => { await wrap(page, 'ready'); });"; }
      p_state_cast() { patch "$pk/e2e/account-summary.spec.ts" "await settled(page, 'startup-error');" "await settled(page, 'x' as never);"; }
      p_state_widen() { patch "$pk/e2e/support/fixtures.ts" "export async function settled(page: Page, label: StateLabel)" "export async function settled(page: Page, label: string)" && p_state_plain; }
      mutant "an unknown state label passed to settled (the type check names it)" p_state_plain 'TS2345.*no-such-state' e2e_script_fast --project=narrow --grep '@flow:F6'
      mutant "an unknown state label passed through an aliased import of settled (the type check names it)" p_state_alias 'TS2345.*no-such-state' e2e_script_fast --project=narrow --grep '@flow:F6'
      mutant "a wrapper of settled typed (label: string) (does not compile)" p_state_wrap_string "TS2345: Argument of type 'string' is not assignable" e2e_script_fast --project=narrow --grep '@flow:F6'
      mutant "a label cast past the type check (settled fails the test at run time, naming the valid states)" p_state_cast 'settled: unknown state "x"; valid states: ready, ' tier_fast --project=narrow --grep '@flow:F6'
      restore; p_state_wrap_label; o="$(tsc_e2e)"; rc=$?; restore
      if [[ $rc -eq 0 ]]; then pass "live: a wrapper of settled typed (label: StateLabel) compiles"; else fail "live: a wrapper typed StateLabel does not compile" "$(head -c 240 <<<"$o")"; fi
      restore; p_state_widen; o="$(tsc_e2e)"; rc=$?; restore
      if [[ $rc -eq 0 ]]; then pass "live vacuity: with the label parameter widened to string the unknown-label spec compiles (so the StateLabel type is what refuses it)"; else fail "live vacuity: the unknown-label spec still fails to compile with a string parameter" "$(head -c 240 <<<"$o")"; fi
      # a regular expression literal before a settled call is irrelevant by construction (no source scanner): the spec is listed and an exception for its state is accepted
      p_regex_spec() {
        cat >"$pk/e2e/zz-mutant-regex.spec.ts" <<'TS'
import { expect, settled, test } from './support/fixtures.ts';
test('regex literal before settled', { tag: '@flow:F1' }, async ({ page }) => {
  await page.goto('/');
  await expect(page).toHaveURL(/\/accounts\/*$/);
  await settled(page, 'ready');
});
TS
        patch "$pk/e2e/support/a11y-policy.ts" "export const EXCEPTIONS: readonly Exception[] = [" "export const EXCEPTIONS: readonly Exception[] = [
  { rule: 'color-contrast', kind: 'violation', reason: 'a reason long enough for the table', states: ['ready'], selector: '.nothing', nodes: 1 },"
      }
      restore; p_regex_spec; o="$(tier_fast --list)"; rc=$?; restore
      if [[ $rc -eq 0 && "$o" == *zz-mutant-regex.spec.ts* ]]; then pass "live: a flow spec with a regular expression literal (/\\/accounts\\/*\$/) before a settled call is listed, and an exception for its state is accepted"; else fail "live: the regex-literal spec" "rc=$rc $(head -c 240 <<<"$o")"; fi

      # E2E_PREVIEW_ONLY under CI: refused (control above, RED); the same run with the refusal removed from the config is GREEN (so the clause is what refuses it)
      restore; patch "$pk/playwright.config.ts" "process.env['CI'] !== undefined && process.env['CI'] !== ''" "false" || fail "live vacuity: the CI refusal removal did not apply"
      o="$(cd "$pk" && CI=true E2E_PREVIEW_ONLY=1 PATH="$pw_path" timeout 60 playwright test --list 2>&1)"; rc=$?; restore
      if [[ $rc -eq 0 ]]; then pass "live vacuity: E2E_PREVIEW_ONLY=1 under CI goes GREEN once the CI clause is removed from the config (so the clause is what refuses it)"; else fail "live vacuity: E2E_PREVIEW_ONLY=1 under CI is refused without the clause" "$(head -c 200 <<<"$o")"; fi

      # the README's steps for adding an exception, performed literally on a scratch copy (the retry button loses its name, so the scan reports a button-name finding in the F2
      # error state; the entry is copied from the failure message; the pinned count is raised; the F2 flow is green; the WHOLE hermetic selftest, on a copy of this suite whose
      # pinned count is raised, passes on the copy that holds the entry; a run that leaves the entry's state out, and a listing, are green; the button gets its name back; F2 is RED
      # with the stale message). Only F2 is run green: flow F3 locates the same button by the removed name, so the whole tier is NOT green in the walk.
      walk_self() { # <entries>: this suite, whole (hermetic), with the pinned count raised to <entries>, against the scratch app that holds the entries
        local d="$tmp/walkself-$1"; mkdir -p "$d/scripts/tests"; ln -s "$here/prod-new" "$d/prod-new"
        sed "s/^pinned_exceptions=0 /pinned_exceptions=$1 /" "$here/scripts/tests/web-e2e-selftest.sh" >"$d/scripts/tests/web-e2e-selftest.sh"
        (cd "$d" && env -u WEB_E2E_LIVE PKG_SRC="$pk" timeout 85 bash scripts/tests/web-e2e-selftest.sh 2>&1)
      }
      add_entry() { python3 -I -B - "$pk/e2e/support/a11y-policy.ts" "$1" <<'PY'
import re, sys
p, msg = sys.argv[1:3]
msg = msg.split("[cause]")[0] # the runner prints the error once more under its cause
st = re.search(r'state "([^"]+)" at \d+ px', msg)
fd = re.findall(r"^\s+(\S+) \(\w+, violation\) at (.+)$", msg, re.M)
if not st or not fd: sys.exit(1)
rule, sel = fd[0]
nodes = sum(1 for f in fd if f == (rule, sel))
entry = "  { rule: '%s', kind: 'violation', reason: 'accepted for the walk-through of the README steps', states: ['%s'], selector: '%s', nodes: %d },\n" % (rule, st.group(1), sel, nodes)
s = open(p).read()
m = re.search(r"export const EXCEPTIONS: readonly Exception\[\] = \[(.*?)\n?\];", s, re.S)
have = m.group(1).strip("\n")
open(p, "w").write(s[:m.start()] + "export const EXCEPTIONS: readonly Exception[] = [\n" + (have + "\n" if have else "") + entry + "];" + s[m.end():])
PY
      }
      check_n() { python3 -I -B "$checker" "$1" "$runner_pin" "$image_tag" "$2" "$scan_pin" "$3"; }
      p_name_back() { patch "$pk/src/ErrorNotice.tsx" '          <span aria-hidden="true">Try again</span>
        </Button>' '          Try again
        </Button>'; }
      restore
      if p_noname; then
        o="$(tier_app --project=narrow --grep '@flow:F2')"; rc=$?; added=0
        while [[ $rc -ne 0 && $added -lt 4 ]]; do add_entry "$o" || break; added=$((added + 1)); o="$(tier_fast --project=narrow --grep '@flow:F2')"; rc=$?; done
        chk_n="$(check_n "$pk" "$ws/pnpm-workspace.yaml" "$added")"; chk_old="$(check "$pk" "$ws/pnpm-workspace.yaml")"
        if [[ $added -ge 1 && $rc -eq 0 ]] && ! grep -q '^FAIL ' <<<"$chk_n" && grep -q "^FAIL scan: the exception table holds $added " <<<"$chk_old"; then
          pass "live: the README's steps for adding an exception (copy rule, state and selector from the failure, write the entry, raise the pinned count) end GREEN: $added entr$([[ $added -eq 1 ]] && echo y || echo ies), the tier green, every hermetic rule green at the raised count and RED at the old one"
        else fail "live: the README's add-an-exception steps do not end green" "entries=$added tier rc=$rc; $(grep '^FAIL ' <<<"$chk_n" | head -n 2 | head -c 200); $(grep -E 'finding|Error' <<<"$o" | head -n 2 | head -c 200)"; fi
        walked="$(walk_self "$added")"; wrc=$?; wfinal="$(tail -n 1 <<<"$walked")"
        if [[ $added -ge 1 && $wrc -eq 0 && "$wfinal" =~ ^[0-9]+\ ok,\ 0\ failed ]]; then pass "live: the whole hermetic selftest on the walked copy (entry added, pinned count raised to $added) ends: $wfinal"
        else fail "live: the whole hermetic selftest does not pass on the walked copy" "rc=$wrc final=$wfinal $(grep '^FAIL ' <<<"$walked" | head -n 2 | head -c 240)"; fi
        o="$(tier_fast --project=narrow --grep "$f1a|@flow:F4|@flow:F6" --grep-invert '@flow:F2|@flow:F3')"; rc=$?
        if [[ $added -ge 1 && $rc -eq 0 ]]; then pass "live: with the entry in the table, a run that leaves its state out (--grep-invert of F2 and F3) is GREEN: nothing but what ran is judged"; else fail "live: a filtered run that leaves the entry's state out is not green" "rc=$rc $(grep -E 'matched|Error|failed' <<<"$o" | head -n 2 | head -c 240)"; fi
        o="$(tier_fast --list)"; rc=$?
        if [[ $added -ge 1 && $rc -eq 0 ]]; then pass "live: with the entry in the table, listing the tests (--list) is GREEN"; else fail "live: --list with the entry in the table is not green" "rc=$rc $(head -c 240 <<<"$o")"; fi
        p_name_back && rebuild_main && o="$(tier_fast --project=narrow --grep '@flow:F2')"; rc=$?
        if [[ $rc -ne 0 && "$o" == *"stale exception: button-name (violation) at .web-error > button says 1 element(s) in this state and 0 matched"* ]]; then pass "live: with the button's name restored, the entry is stale and the tier is RED with the stale message (the table can only shrink honestly)"
        else fail "live: the restored button did not turn the stale entry red" "rc=$rc $(grep -E 'stale|Error' <<<"$o" | head -n 2 | head -c 240)"; fi
      else fail "live: the add-an-exception walk: the button mutation did not apply"; fi
      restore

      # vacuity: with the guard layer REMOVED the same bad spec goes GREEN, so the layer is what turns it red
      unguarded() { # <name> <selection> <bad-spec patcher> <guard remover patcher...>
        local name="$1" sel="$2" badspec="$3"; shift 3
        restore; "$badspec" || { restore; fail "live vacuity $name: the bad spec did not apply"; return; }
        local r; for r in "$@"; do "$r" || { restore; fail "live vacuity $name: the guard removal did not apply"; return; }; done
        local o rc; o="$(cd "$pk" && CI='' E2E_PREVIEW_ONLY=1 PATH="$pw_path" timeout 200 playwright test --project=narrow --grep "$sel" 2>&1)"; rc=$? # no --reporter: the config's own reporters (the CLI list would bring the guard reporter back)
        restore
        if [[ $rc -eq 0 ]]; then pass "live vacuity: $name goes GREEN once the guard layer is removed (so the layer is what catches it)"; else fail "live vacuity $name: still RED without the guard" "$(grep -E 'Error|error|guard' <<<"$o" | head -n 2 | head -c 240)"; fi
      }
      unguarded "the state-changed-after-settled spec" "state changed after the last settled|$f1a" p_late p_no_final
      unguarded "the raw-test spec (double-quoted import)" "raw test, no guard|$f1a" p_raw_dq p_no_scan p_no_reporter
      unguarded "the raw-test spec (re-export, invisible to the import scan)" "raw test through a re-export|$f1a" p_raw_reexport p_no_reporter

      # ---- round two: the handshake sits in the guarded `page`, a second page is watched, the origins are pinned, a skip is named
      # One batch of bad specs, one run: each must fail for ITS OWN reason (read per failing test), then the same batch with every
      # one of those guards switched off must go GREEN (vacuity), except the two tests that fail by design in both runs.
      p_batch() {
        cat >"$pk/e2e/zz-mutant-override.spec.ts" <<'TS'
import { settled, test as guarded } from './support/fixtures.ts';
// a spec that overrides `page` on top of the guarded test: the guarded page never runs
const test = guarded.extend({
  page: async ({ context }, use) => {
    await use(await context.newPage());
  },
});
test('override page: an error and a 2000 px element go unnoticed', { tag: '@zz' }, async ({ page, api }) => {
  await api.script({ kind: 'fixture', fixture: 'account-get.200' });
  await page.goto('/');
  await settled(page, 'ready');
  await page.evaluate(() => {
    console.error('boom');
    const d = document.createElement('div');
    d.style.cssText = 'width:2000px;height:10px';
    document.body.append(d);
  });
});
TS
        cat >"$pk/e2e/zz-mutant-second.spec.ts" <<'TS'
import type { Page } from '@playwright/test';
import { expect, settled, test } from './support/fixtures.ts';
import type { Api } from './support/fixtures.ts';
const open = async (page: Page, api: Api): Promise<void> => {
  await api.script({ kind: 'fixture', fixture: 'account-get.200' });
  await page.goto('/');
  await expect(page.locator('dl.web-summary dd')).toHaveText(['Operating account', '€1,234,567.89']);
  await settled(page, 'ready');
};
test('second page: a console error', { tag: '@zz' }, async ({ page, context, api }) => {
  await open(page, api);
  const other = await context.newPage();
  await other.evaluate(() => console.error('second-page-boom'));
});
test('second page: a request to a foreign origin', { tag: '@zz' }, async ({ page, context, api }) => {
  await open(page, api);
  await context.route('http://127.0.0.1:4998/**', (r) => r.fulfill({ status: 200, headers: { 'access-control-allow-origin': '*' }, body: 'ok' }));
  const other = await context.newPage();
  await other.evaluate(() => fetch('http://127.0.0.1:4998/x').then((r) => r.text()));
});
test('second page: a 2000 px element at the end', { tag: '@zz' }, async ({ page, context, api }) => {
  await open(page, api);
  const other = await context.newPage();
  await other.setContent('<div style="width:2000px;height:10px"></div>');
});
test('second page: opened and left clean', { tag: '@zz' }, async ({ page, context, api }) => {
  await open(page, api);
  const other = await context.newPage();
  await other.setContent('<!doctype html><html lang="en"><head><title>clean</title></head><body><main><p>clean</p></main></body></html>');
});
TS
        cat >"$pk/e2e/zz-mutant-browser.spec.ts" <<'TS'
import { expect, settled, test } from './support/fixtures.ts';
for (const via of ['newPage', 'newContext'] as const) {
  test(`browser.${via} inside a flow test`, { tag: '@zz' }, async ({ page, browser, api }) => {
    await api.script({ kind: 'fixture', fixture: 'account-get.200' });
    await page.goto('/');
    await expect(page.locator('dl.web-summary dd')).toHaveText(['Operating account', '€1,234,567.89']);
    await settled(page, 'ready');
    if (via === 'newPage') await (await browser.newPage()).close();
    else await (await browser.newContext()).close();
  });
}
TS
        cat >"$pk/e2e/zz-mutant-origin.spec.ts" <<'TS'
import { settled, test } from './support/fixtures.ts';
// a spec that points its project's baseURL at an origin the pinned constants do not name
test.use({ baseURL: 'http://127.0.0.1:4999' });
test('baseURL overridden to an unpinned origin', { tag: '@zz' }, async ({ page }) => {
  await page.route('http://127.0.0.1:4999/**', (r) => r.fulfill({ status: 200, contentType: 'text/html', body: '<!doctype html><html lang="en"><head><title>x</title></head><body><main><p>x</p></main></body></html>' }));
  await page.goto('/');
  await settled(page, 'ready');
});
TS
        cat >"$pk/e2e/zz-mutant-skip.spec.ts" <<'TS'
import { test } from './support/fixtures.ts';
test('skip inside the body', { tag: '@zzs' }, async ({ page }) => {
  test.skip(page.viewportSize() !== null, 'a conditional skip');
});
test('request only, never the page', { tag: '@zzs' }, async ({ request }) => {
  void request;
});
TS
      }
      p_vac_all() { # every round-two guard switched off, each by one small edit of fixtures.ts
        local f="$pk/e2e/support/fixtures.ts"
        patch "$f" "    testInfo.annotations.push({ type: GUARD_ANNOTATION, description: 'page' });
    browserGuardArmed = true;" "    browserGuardArmed = false;" &&
        patch "$f" "async ({ page: _page }, use) => {
      await use();" "async ({ page: _page }, use, testInfo) => {
      testInfo.annotations.push({ type: GUARD_ANNOTATION, description: 'page' });
      await use();" &&
        patch "$f" "context.on('console', (m) =>" "page.on('console', (m) =>" &&
        patch "$f" "context.on('weberror', (w) => pageErrors.push(w.error().message));" "page.on('pageerror', (e) => pageErrors.push(e.message));" &&
        patch "$f" "context.on('request', (r) =>" "page.on('request', (r) =>" &&
        patch "$f" "for (const p of context.pages()) {" "for (const p of [page]) {" &&
        patch "$f" "if (!PINNED_APP_ORIGINS.includes(app)) {" "if (false as boolean) {" &&
        patch "$f" "if (testInfo.status === 'skipped' || testInfo.expectedStatus === 'skipped') {" "if (false as boolean) {"
      }
      cat >"$tmp/batch.py" <<'PY'
import re, sys
out = open(sys.argv[1]).read()
mode = sys.argv[2]
head = re.split(r"^\s+\d+ (?:failed|flaky|passed|skipped|did not run)", out, maxsplit=1, flags=re.M)[0]
parts = re.split(r"^\s+\d+\) \[", head, flags=re.M)[1:]
blocks = {re.sub(r"\s+@\w+\s*$", "", re.sub(r"\s*─+\s*$", "", p.split("\n", 1)[0]).split(" › ", 2)[-1]): p for p in parts}
def say(ok, msg): print(("ok   " if ok else "FAIL ") + msg)
def block(title, rx):
    k = [t for t in blocks if t.startswith(title)]
    return bool(k) and re.search(rx, blocks[k[0]]) is not None
reporter = re.search(r"did not go through the guarded fixture", out) is not None
def listed(rx): return re.search(r"^\s+zz-mutant-" + rx, out, re.M) is not None
if mode == "red":
    cases = [
        ("a spec that overrides `page` is caught by the reporter, naming it", reporter and listed(r"override\.spec\.ts:[0-9]+ \[narrow\] override page")),
        ("a console error on a SECOND page fails the test", block("second page: a console error", r"second-page-boom")),
        ("a request to a foreign origin from a SECOND page fails the test", block("second page: a request to a foreign origin", r"127\.0\.0\.1:4998")),
        ("a 2000 px element on a SECOND page at the end fails the test", block("second page: a 2000 px element", r"final state of a second page")),
        ("browser.newPage() inside a flow test is refused", block("browser.newPage inside", r"browser\.newPage\(\) opens a page outside the context")),
        ("browser.newContext() inside a flow test is refused", block("browser.newContext inside", r"browser\.newContext\(\) opens a page outside the context")),
        ("a baseURL that is not a pinned origin is refused", block("baseURL overridden", r"is not one of the pinned local app origins")),
        ("a conditional test.skip in a body fails and says that skips are not allowed", block("skip inside the body", r"skips are not allowed in flow tests: \"skip inside the body\"")),
        ("a test that never names `page` still gets the guarded one and fails for checking no state", block("request only", r"states checked with settled")),
        ("a second page left clean passes, and nothing else fails (no false positive)", "second page: opened and left clean" not in blocks and len(blocks) == 8),
    ]
else:
    cases = [
        ("with the guards off, every spec of the batch except the two designed failures is GREEN", sorted(blocks) == ["request only, never the page", "skip inside the body"] and not reporter),
        ("with the skip check off the skip is reported with the old, misleading message (so the new message is what names it)", block("skip inside the body", r"states checked with settled") and not block("skip inside the body", r"skips are not allowed")),
    ]
for m, ok in cases: say(ok, "live mutant: " + m if mode == "red" else "live vacuity: " + m)
PY
      batch_run() { tier_fast --project=narrow --grep "$f1a|@zz|@zzs"; }
      restore
      if [[ "$controls" == *"|tier_fast|"* ]]; then rc=0; else o="$(tier_fast --project=narrow --grep "$f1a")"; rc=$?; fi # the control: the F1 selection without the bad specs (already run green by the mutants above)
      if [[ $rc -eq 0 ]]; then
        p_batch; o="$(batch_run)"; rc=$?; printf '%s\n' "$o" >"$tmp/batch-red.txt"; restore
        if [[ $rc -eq 0 ]]; then fail "live mutants (round two): the batch of bad specs stayed GREEN"; else report "$(python3 -I -B "$tmp/batch.py" "$tmp/batch-red.txt" red)"; fi
        p_batch; p_vac_all || fail "live vacuity (round two): a guard removal did not apply"
        o="$(batch_run)"; printf '%s\n' "$o" >"$tmp/batch-vac.txt"; restore
        report "$(python3 -I -B "$tmp/batch.py" "$tmp/batch-vac.txt" vac)"
      else fail "live control (round two): the F1 flow tests are not green unmutated" "$(grep -E 'failed|Error' <<<"$o" | head -n 2 | head -c 240)"; fi

      # the two-line type import: the exact input of the review, refused at config load, naming file and line (control: the same F1 command ran green above)
      p_twoline() { cat >"$pk/e2e/zz-mutant-twoline.spec.ts" <<'TS'
import type { Step } from './support/protocol.ts'
import { test as raw } from '@playwright/test'
raw('raw test behind a type import with no semicolon', { tag: '@flow:F1' }, async ({ page }) => {
  await page.goto('/');
  await page.evaluate(() => {
    console.error('boom');
  });
});
TS
      }
      p_lazy_type() { patch "$pk/e2e/support/guard-policy.ts" '(?:\*\s+as\s+\w+|\w+|\{[^}]*\})' '[^;]*?'; }
      p_lazy_twoline() { p_twoline && p_lazy_type; }
      mutant "a type import with no semicolon followed by a direct runner import (two lines)" p_twoline 'zz-mutant-twoline\.spec\.ts:2 imports the runner package directly' tier_fast --project=narrow --grep "raw test behind a type import|$f1a"
      # vacuity: with the previous lazy pattern the config-load scan lets the same input through, and only the reporter is left to catch it
      mutant "the previous lazy type-only pattern lets the two-line input past the config-load scan (the reporter still names it)" p_lazy_twoline 'zz-mutant-twoline\.spec\.ts:[0-9]+ \[narrow\] raw test behind' tier_fast --project=narrow --grep "raw test behind a type import|$f1a"

      # globalTimeout, measured: the bound shortened to 5 s (the environment may only shorten it), a spec that takes far longer
      p_gt_files() {
        cat >"$pk/zz-mutant-gt.config.ts" <<'TS'
import base from './playwright.config.ts';
// the app's own config with only the fake API as a server and only the slow spec
export default { ...base, testMatch: '**/zz-mutant-slow.spec.ts', webServer: [(base.webServer as unknown as Array<Record<string, unknown>>)[0]] };
TS
        cat >"$pk/e2e/zz-mutant-slow.spec.ts" <<'TS'
import { settled, test } from './support/fixtures.ts';
test('a spec that takes SLOW_MS', { tag: '@zz' }, async ({ page }) => {
  await new Promise((r) => setTimeout(r, Number(process.env['SLOW_MS'])));
  await page.setContent('<!doctype html><html lang="en"><head><title>x</title></head><body><main><p>x</p></main></body></html>');
  await settled(page, 'ready');
});
TS
      }
      gt_run() { (cd "$pk" && SLOW_MS="$1" E2E_GLOBAL_TIMEOUT_MS=5000 PATH="$pw_path" timeout 60 playwright test -c zz-mutant-gt.config.ts --reporter=list,"$gr" --project=narrow 2>&1); }
      restore; p_gt_files
      o="$(gt_run 300)"; rc=$?
      if [[ $rc -ne 0 ]]; then fail "live global timeout control: the fast spec is not green under the 5 s bound" "$(grep -E 'Timed out|Error' <<<"$o" | head -n 2 | head -c 200)"
      else
        pass "live global timeout control: a 0.3 s spec is green under the bound shortened to 5 s"
        t1=$SECONDS; o="$(gt_run 60000)"; rc=$?; el=$((SECONDS - t1))
        ok0=$ok
        if [[ $rc -ne 0 && "$o" == *"Timed out waiting 5s for the test suite to run"* && $el -le 20 ]]; then pass "live mutant: a 60 s spec is cut by globalTimeout after ${el}s (bound shortened to 5 s; the test's own timeout is 30 s)"
        else fail "live mutant: globalTimeout did not cut a slow spec" "rc=$rc after ${el}s: $(head -c 200 <<<"$o")"; fi
        [[ $ok -gt $ok0 ]] && echo "MUTATION-RED: global-timeout-cuts-slow-spec"
        patch "$pk/playwright.config.ts" "  globalTimeout,
" "" >/dev/null
        o="$(gt_run 7000)"; rc=$?
        if [[ $rc -eq 0 ]]; then pass "live vacuity: a 7 s spec under the same 5 s bound is green once globalTimeout is removed from the config (so the config line is what cuts it)"
        else fail "live vacuity: the slow spec is still cut without globalTimeout" "$(grep -E 'Timed out|Error' <<<"$o" | head -n 2 | head -c 200)"; fi
      fi
      restore

      # the README's run commands, performed literally (the first is the whole tier, run above); a command that does not run is caught
      readme_cmds() { # prints the first failing command and returns 1
        local cmds line o rc
        cmds="$(python3 -I -B - "$pk/README.md" <<'PY'
import re, sys
m = re.search(r"<!-- e2e-run-commands -->\n```\n(.*?)```", open(sys.argv[1]).read(), re.S)
print("\n".join(l for l in m.group(1).splitlines() if l.strip()) if m else "")
PY
)"
        [[ -n "$cmds" ]] || { echo "no run commands found"; return 1; }
        while IFS= read -r line; do
          [[ "$line" == "pnpm e2e" ]] && continue
          o="$(cd "$pk" && CI='' E2E_PREVIEW_ONLY=1 timeout 120 bash -c "$line" 2>&1)"; rc=$? # the outputs the green run built are served (no third and fourth build)
          if [[ $rc -ne 0 || ! "$o" =~ (passed|Total:) ]]; then echo "README command failed (rc=$rc): $line"; return 1; fi
        done <<<"$cmds"
        echo "every README run command ran"
      }
      restore
      t1=$SECONDS; o="$(readme_cmds)"; rc=$?
      if [[ $rc -eq 0 ]]; then
        pass "live: every command of the README's run list ran literally and passed ($((SECONDS - t1))s; \`pnpm e2e\` itself ran above)"
        controls="$controls|readme_cmds|"
        p_readme_bad() { patch "$pk/README.md" "pnpm exec playwright test e2e/overflow.spec.ts" "pnpm exec playwright test e2e/overflow.spec.ts --no-such-flag"; }
        mutant "a README run command that does not run (an unknown flag)" p_readme_bad 'README command failed' readme_cmds
      else fail "live: a README run command did not run" "$(head -c 240 <<<"$o")"; fi

      # the run itself: a command line that drops the guard reporter is refused (before any server starts)
      restore
      t1=$SECONDS
      o="$(cd "$pk" && PATH="$pw_path" timeout 60 playwright test --reporter=list --project=narrow --grep '@flow:F6' 2>&1)"; rc=$?
      if [[ $rc -ne 0 && "$o" == *"drops the guard reporter"* ]]; then pass "live: --reporter without the guard reporter is refused, in $((SECONDS - t1))s (the tier's own command with it ran green above)"; else fail "live: a command line replacing the reporters was not refused" "rc=$rc $(head -c 200 <<<"$o")"; fi

      # ports: a listener that accepts connections and never speaks must fail the run fast with the port named (control: another port held)
      hold="$tmp/hold.cjs"
      cat >"$hold" <<'JS'
const net = require('node:net');
const { spawn } = require('node:child_process');
const [port, cmd, ...args] = process.argv.slice(2);
const socks = [];
const srv = net.createServer((sock) => socks.push(sock));
srv.listen(Number(port), '127.0.0.1', () => {
  const c = spawn(cmd, args, { stdio: 'inherit' });
  c.on('exit', (code) => { for (const sock of socks) sock.destroy(); srv.close(() => process.exit(code === null ? 1 : code)); });
});
JS
      held() { node "$hold" "$@"; } # <port> <cmd...>: hold the port with a silent listener while cmd runs
      o="$(held 4190 bash -c "cd '$pk' && PATH='$pw_path' CI='' E2E_PREVIEW_ONLY=1 timeout 200 playwright test --reporter=list,$gr --project=narrow --grep '@flow:F6' 2>&1")"; rc=$?
      if [[ $rc -ne 0 ]]; then fail "live port control: the tier is not green with an unrelated port held" "$(grep -E 'Error|failed' <<<"$o" | head -n 2 | head -c 200)"
      else
        pass "live port control: the tier is green while an unrelated port is held by a silent listener"
        for port in 4173 4174 4175; do
          t1=$SECONDS
          o="$(held "$port" bash -c "cd '$pk' && PATH='$pw_path' timeout 200 playwright test --reporter=list,$gr --project=narrow --grep '@flow:F6' 2>&1")"; rc=$?
          ok0=$ok
          if [[ $rc -ne 0 && "$o" == *"port $port is in use"* && $((SECONDS - t1)) -le 20 ]]; then pass "live mutant: port $port held by a silent listener fails the run in $((SECONDS - t1))s naming the port, after a green control"
          else fail "live mutant: port $port held by a silent listener" "rc=$rc after $((SECONDS - t1))s: $(head -c 200 <<<"$o")"; fi
          [[ $ok -gt $ok0 ]] && echo "MUTATION-RED: port-$port-held"
        done
        # the global timeout is what bounds a hang when the pre-flight is absent (the environment may only shorten the bound)
        p_no_scan >/dev/null; t1=$SECONDS
        o="$(E2E_GLOBAL_TIMEOUT_MS=6000 held 4174 bash -c "cd '$pk' && PATH='$pw_path' CI='' E2E_PREVIEW_ONLY=1 timeout 100 playwright test --reporter=list,$gr --project=narrow --grep '@flow:F6' 2>&1")"; rc=$?
        restore
        ok0=$ok
        if [[ $rc -ne 0 && "$o" == *"Timed out waiting 6s"* && $((SECONDS - t1)) -le 60 ]]; then pass "live mutant: with the pre-flight removed, a silent listener on a port is cut by the global timeout after $((SECONDS - t1))s (bound set to 6s for the proof)"
        else fail "live mutant: the global timeout did not bound a hang" "rc=$rc after $((SECONDS - t1))s: $(head -c 200 <<<"$o")"; fi
        [[ $ok -gt $ok0 ]] && echo "MUTATION-RED: preflight-removed-global-timeout"
      fi

      # the README's steps for adding a flow, performed literally with a seventh flow of our own
      walk_spec() { cat >"$pk/e2e/zz-mutant-walkthrough.spec.ts" <<'TS'
import { expect, settled, test } from './support/fixtures.ts';

test.describe('F7 a second look at the same account', () => {
  test('the recorded account renders its name and its exact balance', { tag: '@flow:F7' }, async ({ page, api }) => {
    await api.script({ kind: 'fixture', fixture: 'account-get.200' });
    await page.goto('/');
    await expect(page.locator('dl.web-summary dd')).toHaveText(['Operating account', '€1,234,567.89']);
    await settled(page, 'ready');
  });
});
TS
      }
      walk_manifest() { printf '  - id: F7\n    title: A second look at the same account\n    screen: account summary, route /\n    states: [ready]\n' >>"$pk/e2e/flows.yaml"; } # step 1
      walk_row() { python3 -I -B - "$pk/README.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
anchor = [l for l in s.splitlines() if l.startswith("| F6 |")][0]
open(p, "w").write(s.replace(anchor, anchor + "\n| F7 | a second look at the same account | ready |", 1)) # step 2
PY
      }
      restore
      walk_manifest; walk_row; walk_spec # steps 1, 2, 3 to 5
      o="$(tier_fast --grep '@flow:F7')"; rc=$?; sm="$(grep -E '^ *[0-9]+ passed' <<<"$o" | tail -n 1 | sed 's/^ *//')"
      cov="$(coverage)"; crc=$?
      chk="$(check "$pk" "$ws/pnpm-workspace.yaml")"
      if [[ $rc -eq 0 && "$sm" =~ ^4\ passed && $crc -eq 0 && "$cov" == *"7 flows"* ]] && ! grep -q '^FAIL ' <<<"$chk"; then pass "live: adding a seventh flow by the README's steps (manifest block, table row, spec) is green: its 4 tests (one per project), flow coverage over 7 flows, and every hermetic rule on the scratch app"
      else fail "live: the README's add-a-flow steps on a seventh flow" "tier rc=$rc '$sm'; coverage rc=$crc '$(tail -n 1 <<<"$cov")'; $(grep '^FAIL ' <<<"$chk" | head -n 2 | head -c 240)"; fi
      restore
      walk_manifest; walk_spec # the same walk without step 2: the hermetic table rule must say so
      chk="$(check "$pk" "$ws/pnpm-workspace.yaml")"
      if grep -q '^FAIL .*flows table' <<<"$chk"; then pass "live mutant: the add-a-flow walk without the README table row is caught by the table rule"; else fail "live mutant: a seventh flow without its README row went unnoticed"; fi
      grep -q '^FAIL .*flows table' <<<"$chk" && echo "MUTATION-RED: add-flow-without-table-row"
      restore
      diffs="$(diff -rq "$pkg/e2e" "$pk/e2e" 2>&1; diff -rq "$pkg/src" "$pk/src" 2>&1; diff -q "$pkg/index.html" "$pk/index.html" 2>&1; diff -q "$pkg/README.md" "$pk/README.md" 2>&1; diff -q "$pkg/playwright.config.ts" "$pk/playwright.config.ts" 2>&1; diff -rq "$wr_pkgs/format/src" "$ws/packages/format/src" 2>&1)"
      [[ -z "$diffs" ]] && pass "live: the scratch sources equal the app's own files after the mutants" || fail "live: the scratch sources differ after the mutants" "$(head -c 300 <<<"$diffs")"
    fi
    echo "live section wall time: $((SECONDS - live_start))s"
  fi
fi

if [[ $skipped -gt 0 ]]; then echo "$ok ok, $bad failed, $skipped skipped"; else echo "$ok ok, $bad failed"; fi
[[ $bad -eq 0 ]]
