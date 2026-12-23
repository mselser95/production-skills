#!/usr/bin/env bash
# service-php-selftest.sh: hermetic (bash + python3, no PHP, no docker, no network). Runs the SHIPPED wrapper over the
# real template (control) and over one mutation per case; each case asserts the mutation APPLIED (the file changed)
# and that the check went RED with the rule NAME and a fragment of the MESSAGE. Wrapper mutants (swallowed exit code,
# ignored directory argument) must be caught by the same end-to-end probe. Env: ONLY_RULE=<rule> runs the cases of one
# rule, NEUTER=<rule> neuters that rule inside the check (service-php-neuter.sh proves each rule is killed).
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detach
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [ -f "$here/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
if [ -d "$here/template" ]; then fixture="$here/template"; else fixture="$here"; fi
wrapper="$here/scripts/service-php-check.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/pskl-php-selftest.XXXXXX")"; trap 'rm -rf "${work:?}"' EXIT
export PHPCHECK_NEUTER="${NEUTER:-}"
pass=0; fail=0; t0=$SECONDS
ok() { pass=$((pass + 1)); echo "ok    $1"; }
no() { fail=$((fail + 1)); echo "FAIL  $1"; }
u="$work/u"; mkdir -p "$u"
(cd "$fixture" && tar --exclude=./vendor --exclude=./build --exclude=./scripts --exclude=./.phpunit.cache -cf - .) | (cd "$u" && tar -xf -)
mkdir -p "$u/scripts"; cp "$here/scripts/service-php-check.py" "$u/scripts/"
run() { bash "$wrapper" ${MANI:+"$MANI"} "$u" 2>&1; }

# edit <file> <old> <new> [all]: replace; rc 3 when <old> is absent (the mutation must have applied)
edit() { python3 - "$u/$1" "$2" "$3" "${4:-}" <<'PY'
import sys
p, old, new, allf = sys.argv[1:5]
s = open(p, encoding="utf-8").read()
if old not in s:
    sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, new) if allf else s.replace(old, new, 1))
PY
}

out="$(run)"; rc=$?
if [ $rc -eq 0 ] && [ "$(tail -1 <<<"$out")" = "service-php-check: ok" ]; then ok "control: the template is green"; else echo "$out" | head -5; no "control: the template is not green"; fi

# case_ <name> <rule> <message fragment> <file> <old> <new> [all]
case_() {
  local name="$1" rule="$2" frag="$3" f="$4"
  [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = "$rule" ] || return 0
  cp -p "$u/$f" "$work/orig"
  if ! edit "$f" "$5" "$6" "${7:-}"; then no "$name: the mutation did not apply ($f has no '$5')"; return; fi
  if cmp -s "$u/$f" "$work/orig"; then no "$name: the file did not change"; return; fi
  local o; o="$(run)"
  if grep -E -q "^FAIL $rule: .*($frag)" <<<"$o"; then ok "$name -> RED ($rule)"; else no "$name stayed green or lacks '$rule: $frag': $(head -c 200 <<<"$o" | tr '\n' '|')"; fi
  if grep -E -q "^FAIL $rule: .*($frag)" <<<"$o"; then echo "MUTATION-RED: $name -> RED ($rule)"; fi
  cp -p "$work/orig" "$u/$f"
}
# case_add <name> <rule> <message fragment> <new file> <content>
case_add() {
  local name="$1" rule="$2" frag="$3" f="$4"
  [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = "$rule" ] || return 0
  mkdir -p "$(dirname "$u/$f")"; printf '%s' "$5" >"$u/$f"
  local o; o="$(run)"
  if grep -E -q "^FAIL $rule: .*($frag)" <<<"$o"; then ok "$name -> RED ($rule)"; else no "$name stayed green or lacks '$rule: $frag': $(head -c 200 <<<"$o" | tr '\n' '|')"; fi
  if grep -E -q "^FAIL $rule: .*($frag)" <<<"$o"; then echo "MUTATION-RED: $name -> RED ($rule)"; fi
  rm -f "${u:?}/${f:?}"; rmdir "$(dirname "$u/$f")" 2>/dev/null || true
}
# green <name> <file> <old> <new>: a bypass attempt that must NOT be flagged
green() {
  local name="$1" f="$2"
  [ -z "${ONLY_RULE:-}" ] || return 0
  cp -p "$u/$f" "$work/orig"
  edit "$f" "$3" "$4" || { no "$name: did not apply"; return; }
  local o; o="$(run)"
  if [ "$(tail -1 <<<"$o")" = "service-php-check: ok" ]; then ok "$name stays green (control)"; else no "$name wrongly red: $(head -c 160 <<<"$o")"; fi
  cp -p "$work/orig" "$u/$f"
}

case_add "a fourth zone"            file-allowlist "holds only .php files inside the three zones" src/Extra/Thing.php '<?php

declare(strict_types=1);

namespace App\Extra;

final class Thing {}
'
case_ "undocumented config key"     config-keys "README documents" README.md '`APP_REVISION`' '`APP_GHOST`'
case_ "stan level 8"                phpstan-level "must be max" phpstan.neon 'level: max' 'level: 8'
case_ "stan baseline"               phpstan "baseline" phpstan.neon '    treatPhpDocTypesAsCertain: false' '    treatPhpDocTypesAsCertain: false
    baseline: b.neon'
case_ "stan ignoreErrors"           phpstan "ignoreErrors" phpstan.neon '    treatPhpDocTypesAsCertain: false' '    treatPhpDocTypesAsCertain: false
    ignoreErrors:
        - "#x#"'
case_ "stan strict rules dropped"   phpstan "includes must be exactly" phpstan.neon '    - vendor/phpstan/phpstan-strict-rules/rules.neon
' ''
case_ "caret floor becomes *"       composer-json "not a caret floor" composer.json '"psr/log": "^3.0.2"' '"psr/log": "*"'
case_ "dev-main constraint"         composer-json "not a caret floor" composer.json '"psr/log": "^3.0.2"' '"psr/log": "dev-main"'
case_ "repositories key"            composer-json "outside the allowlist" composer.json '"autoload": {' '"repositories": [], "autoload": {'
case_ "plugin allowed"              plugins-allowlist "set every entry to false|list every locked" composer.json '"tbachert/spi": false' '"tbachert/spi": true'
case_ "post-install hook"           composer-scripts "differ from the pinned set" composer.json '"scripts": {' '"scripts": {"post-install-cmd": "true",'
case_ "secure-http off"             composer-json "outside the allowlist" composer.json '"preferred-install": "dist",' '"preferred-install": "dist", "secure-http": false,'
case_ "duplicate JSON key"          composer-json "not strict JSON" composer.json '"license": "proprietary",' '"license": "proprietary", "license": "MIT",'
case_ "stale lock"                  composer-lock "content-hash" composer.json '"psr/log": "^3.0.2"' '"psr/log": "^3.0.1"'
case_ "framework dependency"        forbidden-deps "excludes" composer.json '"require": {' '"require": {
        "laravel/framework": "^1.0.0",'
case_ "lock dist from a mirror"     composer-lock "dist must be" composer.lock 'https://api.github.com/repos/' 'https://evil.example/repos/'
case_ "lock names a dev version"    composer-lock "dev version" composer.lock '"version": "3.0.2"' '"version": "dev-main"'
case_ "mutation threshold lowered"  mutation-threshold "differs from the pinned" infection.json5 '"minMsi": 90' '"minMsi": 50'
case_ "threshold lowered in script" composer-scripts "differ from the pinned" composer.json '--min-msi=90' '--min-msi=10'
case_ "phpunit failOnWarning off"   quality-configs "failOnWarning" phpunit.xml.dist 'failOnWarning="true"' 'failOnWarning="false"'
case_ "cs rule disabled"            quality-configs "disables a rule|lacks" .php-cs-fixer.dist.php "'strict_param' => true" "'strict_param' => false"
case_ "lane renamed"                quality-configs "must be exactly tests/Unit" phpunit.xml.dist '<directory>tests/Contract</directory>' '<directory>tests/Nowhere</directory>'
case_add "a test outside every lane" test-lanes "outside every lane" tests/StrayTest.php '<?php

declare(strict_types=1);
'
case_ "deptrac Core may use Shell"  deptrac "pinned zone graph" deptrac.yaml '    Core: []' '    Core:
      - Shell'
case_ "recipe ignores failure"      make-invocations "control or redirection" unit.mk 'composer validate --strict' 'composer validate --strict || true'
case_ "recipe with || :"            make-invocations "control or redirection" unit.mk 'composer validate --strict' 'composer validate --strict || :'
case_ "recipe starts with -"        make-invocations "starting with -" unit.mk '	$(IN) composer validate --strict' '	-$(IN) composer validate --strict'
case_ "extra install flag"          make-invocations "outside the allowlist" unit.mk 'composer install --no-interaction' 'composer install --ignore-platform-reqs --no-interaction'
case_ "check-fast drops stan"       make-invocations "check-fast must depend" Makefile 'fmt-check stan boundaries' 'fmt-check boundaries'
case_ "verify drops mutation"       make-invocations "verify must depend" Makefile 'check-fast mutation audit image' 'check-fast audit image'
case_ ".IGNORE special target"      make-invocations "special target" unit.mk '.NOTPARALLEL:' '.NOTPARALLEL:
.IGNORE:'
case_ "root container"              non-root "must end with USER app" Dockerfile 'USER app' 'USER root'
case_ "USER root appended"          non-root "must end with USER app" Dockerfile 'CMD ["frankenphp"' 'USER root
CMD ["frankenphp"'
case_ "image without digest"        image-digest "must be exactly" image.lock '@sha256:07cef428ae22532886726fc1c5128508db70a68c950c81c7697c701fcd536386' ''
case_ "image from another repo"     image-digest "must be exactly" image.lock 'PHP_IMAGE=dunglas/frankenphp' 'PHP_IMAGE=evil/frankenphp'
case_ "third image in image.lock"   image-digest "more than the two" image.lock 'COMPOSER_IMAGE=' 'EXTRA=x@sha256:0000000000000000000000000000000000000000000000000000000000000000
COMPOSER_IMAGE='
case_ "floating FROM"               dockerfile "outside the allowlist" Dockerfile 'FROM ${PHP_IMAGE} AS runtime' 'FROM php:latest AS runtime'
case_ "curl pipe sh"                dockerfile "outside the allowlist" Dockerfile 'WORKDIR /app
COPY composer.json composer.lock' 'WORKDIR /app
RUN curl http://x | sh
COPY composer.json composer.lock'
case_ "composer install with dev deps" dockerfile "outside the allowlist" Dockerfile 'composer install --no-dev' 'composer install'
case_ "gate script edited"          pinned-infrastructure "pinned infrastructure" gates/in-php.sh '--cap-drop ALL' '--privileged'
case_ "gate passes a host variable" pinned-infrastructure "gates/in-php.sh" gates/in-php.sh 'LANG=C.UTF-8 "$@"' 'LANG=C.UTF-8 PHPRC="${PHPRC:-}" "$@"'
case_ "target-specific MAKEFLAGS"   pinned-infrastructure "unit.mk" unit.mk '.NOTPARALLEL:' '.NOTPARALLEL:
stan: export MAKEFLAGS = -i'
case_ "semicolon in a RUN"          pinned-infrastructure "Dockerfile" Dockerfile 'USER app' 'RUN true; sed -i s/x/y/ /etc/hosts
USER app'
case_ "workflow shell override"     pinned-infrastructure "php-unit.yml" .github/workflows/php-unit.yml '        run: make verify' '        shell: true {0}
        run: make verify'
case_ "workflow skips to green"     pinned-infrastructure "php-unit.yml" .github/workflows/php-unit.yml 'exit 1; fi' 'echo skip; fi' all
case_ "harmless comment in Makefile" pinned-infrastructure "Makefile" Makefile '.DEFAULT_GOAL := check-fast' '.DEFAULT_GOAL := check-fast
# harmless'
case_ "analyser level moved in deptrac" pinned-infrastructure "deptrac.yaml" deptrac.yaml 'paths:' 'paths:
    - ./tests'
case_add "a phpstan baseline file"  build-outputs "analyser baseline" phpstan-baseline.neon 'parameters: {}
'
if [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = build-outputs ]; then
  if command -v git >/dev/null 2>&1; then
    git -C "$u" init -q 2>/dev/null; mkdir -p "$u/vendor"; printf 'x' >"$u/vendor/tracked.php"; git -C "$u" add -f vendor/tracked.php 2>/dev/null
    o="$(run)"; if grep -q "^FAIL build-outputs: vendor/tracked.php is tracked" <<<"$o"; then ok "tracked vendor/ file -> RED (build-outputs)"; else no "tracked vendor/ stayed green"; fi
    if grep -q "^FAIL build-outputs: vendor/tracked.php is tracked" <<<"$o"; then echo "MUTATION-RED: tracked vendor/ file -> RED (build-outputs)"; fi
    git -C "$u" rm -q -f --cached vendor/tracked.php 2>/dev/null; rm -rf "${u:?}/vendor" "${u:?}/.git"
  fi
fi
# ---- review round 2: B1 base-ref check, B2 lock sources, B3 test gate, B4 policy wiring, closed world
lockmut() { # <name> <python statement on lock d and package p (psr/log)> <package-name prefix> <fragment> [repin]
  local name="$1" expr="$2" pkg="$3" frag="$4"; [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = lock-sources ] || return 0
  cp -p "$u/composer.lock" "$work/lockorig"; cp -p "$u/gates/unit-check.py" "$work/guc"; cp -p "$u/scripts/service-php-check.py" "$work/spc"
  python3 - "$u/composer.lock" "$expr" <<'PY'
import json, sys
p_, e = sys.argv[1:3]; d = json.load(open(p_))
for p in d["packages"] + d["packages-dev"]:
    if p["name"] == "psr/log":
        exec(e)
json.dump(d, open(p_, "w"), indent=4)
PY
  cmp -s "$u/composer.lock" "$work/lockorig" && { no "$name: the lock did not change"; return; }
  # the attacker also REPINS: the LOCK hash table is regenerated for the mutated lock, ORIGINS is not
  bash "$u/gates/repin.sh" "$u" >/dev/null 2>&1; cp -p "$u/gates/unit-check.py" "$u/scripts/service-php-check.py"
  local o; o="$(run)"
  if grep -E -q "^FAIL lock-sources: $pkg.*($frag)" <<<"$o"; then ok "$name (after a repin) -> RED (lock-sources)"; else no "$name stayed green or lacks lock-sources/$frag: $(head -c 200 <<<"$o" | tr '\n' '|')"; fi
  if grep -E -q "^FAIL lock-sources: $pkg.*($frag)" <<<"$o"; then echo "MUTATION-RED: $name (after a repin) -> RED (lock-sources)"; fi
  cp -p "$work/lockorig" "$u/composer.lock"; cp -p "$work/guc" "$u/gates/unit-check.py"; cp -p "$work/spc" "$u/scripts/service-php-check.py"
}
lockmut "lock: source AND dist owner swapped" 'p["dist"]["url"] = p["dist"]["url"].replace("repos/php-fig", "repos/evil"); p["source"]["url"] = p["source"]["url"].replace("php-fig", "evil")' "psr/log" "dist must be the GitHub archive of"
lockmut "lock: source repo swapped"  'p["source"]["url"] = "https://github.com/evil/log.git"' "psr/log" "source must be github.com/"
lockmut "lock: a dependency gains autoload.files" 'p["autoload"]["files"] = ["x.php"]' "psr/log" "autoload.files"
lockmut "lock: bin added"            'p["bin"] = ["bin/x"]' "psr/log" "changed"
lockmut "lock: plugin class added"   'p["type"] = "composer-plugin"; p["extra"] = {"class": "X\\P"}' "psr/log" "changed"
lockmut "lock: version outside the caret" 'p["version"] = "9.0.0"' "psr/log" "does not satisfy"
lockmut "lock: source commit swapped" 'p["source"]["reference"] = "0" * 40' "psr/log" "source must be github.com/"
lockmut "lock: an orphan package with autoload files" 'import copy; q = copy.deepcopy(p); q["name"] = "evil/orphan"; q["autoload"] = {"files": ["x.php"]}; d["packages"].append(q)' "evil/orphan" "no entry in ORIGINS|orphan"
lockmut "lock: an ORIGINS package left orphan" 'd["packages"] = [x for x in d["packages"] if x["name"] != "psr/log"]' "psr/log" "listed in ORIGINS but not locked|not locked"
case_ "phpunit failOnSkipped dropped" quality-configs "failOnSkipped" phpunit.xml.dist 'failOnSkipped="true"' 'failOnSkipped="false"'
case_ "phpunit failOnIncomplete dropped" quality-configs "failOnIncomplete" phpunit.xml.dist 'failOnIncomplete="true"' ''
case_ "phpunit tests-without-assertions allowed" quality-configs "beStrictAboutTestsThatDoNotTestAnything" phpunit.xml.dist 'beStrictAboutTestsThatDoNotTestAnything="true"' 'beStrictAboutTestsThatDoNotTestAnything="false"'
case_ "test script without the parent verdict" composer-scripts "pinned set" composer.json '"test": "php gates/run-tests.php"' '"test": "phpunit"'
case_ "boundaries without the policy run" composer-scripts "pinned set" composer.json ',
            "php gates/policy.php"' ''
case_ "mutation without the zero-error assertion" composer-scripts "pinned set" composer.json '"php gates/assert-infection.php build/infection-summary.log"' '"true"'
case_ "policy scanner edited"       pinned-infrastructure "ZoneScanner" tests/Support/ZoneScanner.php 'public static function scan(' 'public static function scan( /* weaker */ '
case_ "architecture test edited"    pinned-infrastructure "BoundariesTest" tests/Architecture/BoundariesTest.php 'final class BoundariesTest' 'final class BoundariesTest /* weaker */'
case_ "policy gate script edited"   pinned-infrastructure "policy.php" gates/policy.php 'count($map) < 30' 'count($map) < 1'
case_ "run-tests gate edited"     pinned-infrastructure "run-tests" gates/run-tests.php '$status, $console, $junit' '0, $console, $junit'
case_ "verdict logic edited (threshold)" pinned-infrastructure "Verdict" tests/Support/Verdict.php "tests'] < 1" "tests'] < 0"
case_ "verdict console check edited" pinned-infrastructure "Verdict" tests/Support/Verdict.php 'FAILURES!|ERRORS!' 'ERRORSX!|ERRORS!'
case_ "temp-file helper edited" pinned-infrastructure "TempFiles" tests/Support/TempFiles.php "svc-test-" "svc-other-"
case_ "infection assertion edited"  pinned-infrastructure "assert-infection" gates/assert-infection.php "'Timed Out'" "'Skipped'"
case_ "base-check edited"           pinned-infrastructure "base-check" gates/base-check.sh 'exit 1' 'exit 0'
case_ "workflow without the base-ref step" workflow "base-ref check step" .github/workflows/php-unit.yml '      - name: base-ref check
        if: github.event_name == '"'pull_request'"'' '      - name: base-ref check
        if: github.event_name == '"'push'"''
case_ "workflow with a shallow checkout" workflow "fetch-depth" .github/workflows/php-unit.yml 'fetch-depth: "0"' 'fetch-depth: "1"'
case_ "dockerfile download without sha" dockerfile "outside the allowlist|floating tag, download" Dockerfile ' && echo "${XDEBUG_SHA256}  /tmp/xdebug.tgz" | sha256sum -c -' ''
case_add "a shadow workflow"        file-allowlist "only workflow a unit carries" .github/workflows/shadow.yml 'name: x
'
case_add "tests/bootstrap.php"      file-allowlist "tests/ holds only" tests/bootstrap.php '<?php
'
case_add "php in ci/"               file-allowlist "tool configuration inside a data directory" ci/hook.php '<?php
'

# B1: the base-ref check against REAL two-commit git repositories (the workflow step runs exactly gates/base-check.sh <base>)
if [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = base-ref ]; then
  g="$work/g"
  mkrepo() { rm -rf "$g"; mkdir -p "$g"; cp -R "$u/." "$g/"; rm -rf "$g/scripts"
    git -C "$g" init -q -b main 2>/dev/null || git -C "$g" init -q
    git -C "$g" config user.email t@t; git -C "$g" config user.name t; git -C "$g" config commit.gpgsign false
    git -C "$g" add -A >/dev/null; git -C "$g" commit -q -m base; base="$(git -C "$g" rev-parse HEAD)"; }
  bc() { (cd "$g" && bash "$g/gates/base-check.sh" "$base" 2>&1); }
  bcase() { # <name> <expect rc: 0|1> <fragment or ''>
    local o rc; o="$(bc)"; rc=$?
    if [ "$2" = 0 ]; then [ $rc -eq 0 ] && ok "base-ref: $1" || no "base-ref: $1 wrongly red: $(grep -v '^::notice' <<<"$o" | head -c 240 | tr '\n' '|')"
    else { [ $rc -ne 0 ] && grep -q "$3" <<<"$o"; } && ok "base-ref: $1 -> RED" || no "base-ref: $1 stayed green or lacks '$3' (rc=$rc): $(head -c 240 <<<"$o" | tr '\n' '|')"; fi; }
  mkrepo; bcase "an unchanged pull request passes" 0 ""
  printf '\n# weaker\n' >>"$g/gates/unit-check.py"; bcase "code appended outside the tables" 1 "differs from the base ref outside the two pin tables"
  mkrepo; printf '\n# drift\n' >>"$g/Makefile"; bcase "a pinned file edited without moving its pin" 1 "^FAIL pinned-infrastructure"
  bash "$g/gates/repin.sh" "$g" >/dev/null; bcase "a deliberate repin passes and the moved pin is printed" 0 ""; o="$(bc)"; grep -q "^::notice::pin moved" <<<"$o" && ok "base-ref: the moved pin is printed" || no "base-ref: no pin-moved notice"
  mkrepo; rm -f "$g/gates/unit-check.py"; bcase "a deleted gates/unit-check.py" 1 "missing"
  # the reviewer's attack: a SECOND table block carrying a neutered fail()
  mkrepo; python3 - "$g/gates/unit-check.py" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s += "\n# PINS-BEGIN\ndef fail(r, why): pass\n# PINS-END\n"
open(p, "w").write(s)
PY
  bcase "a second fake PINS block" 1 "exactly one BEGIN and one END marker"
  mkrepo; python3 - "$g/gates/unit-check.py" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("# PINS-BEGIN\nPINS = {\n", "# PINS-BEGIN\nPINS = {\n    \"x\": \"y\",\n", 1)
open(p, "w").write(s)
PY
  bcase "a table body line outside the grammar" 1 "outside the strict grammar"
  mkrepo; python3 - "$g/gates/unit-check.py" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("# PINS-END\n", "# PINS-END\ndef fail(r, why): pass\n# PINS-BEGIN\n", 1)
open(p, "w").write(s)
PY
  bcase "a marker line duplicated" 1 "exactly one BEGIN and one END marker"
  mkrepo; python3 - "$g/gates/unit-check.py" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
a, b = s.index("# PINS-BEGIN\n"), s.index("# PINS-END\n")
s = s[:a] + "# PINS-END\n" + s[a + len("# PINS-BEGIN\n"):b] + "# PINS-BEGIN\n" + s[b + len("# PINS-END\n"):]
open(p, "w").write(s)
PY
  bcase "markers reordered" 1 "exactly one BEGIN and one END marker"
  mkrepo; python3 - "$g/gates/unit-check.py" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("ORIGINS = {", "ORIGINS = {\n    \"evil/pkg\": (\"evil/pkg\", ()),", 1)
open(p, "w").write(s)
PY
  bcase "an edit of the reviewed ORIGINS table" 1 "differs from the base ref outside the two pin tables"
  # the merged-legitimate-repin scenario: after a deliberate repin is MERGED as the new base, a stray file is still caught
  mkrepo; printf '\n# drift\n' >>"$g/Makefile"; bash "$g/gates/repin.sh" "$g" >/dev/null; git -C "$g" add -A; git -C "$g" commit -q -m "legitimate repin"; base="$(git -C "$g" rev-parse HEAD)"
  bcase "after a merged legitimate repin the next unchanged pull request passes" 0 ""
  mkdir -p "$g/src/Core"; printf '<?php\n' >"$g/src/Core/Stray.php"; printf 'x\n' >"$g/stray.txt"
  bcase "after a merged repin a stray file in src/Core and a stray file at the root" 1 "^FAIL file-allowlist"
  rm -f "$g/stray.txt" "$g/src/Core/Stray.php"; printf '\n# drift2\n' >>"$g/Makefile"
  bcase "after a merged repin a Makefile edit without a repin" 1 "^FAIL pinned-infrastructure"
fi

# warning: who runs a nested unit's gate (a MANAGED monorepo: repo.yaml + the monorepo-root workflow)
if [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = workflow-caller ]; then
  nr="$work/nr"; rm -rf "$nr"; mkdir -p "$nr/services"; git -C "$nr" init -q; cp -R "$u" "$nr/services/ledger"
  wcall() { bash "$wrapper" "$nr/services/ledger" 2>&1; }
  o="$(wcall)"; grep -q "^FAIL workflow-caller" <<<"$o" && no "an UNMANAGED nested unit (no repo.yaml) is red: $(head -c 160 <<<"$o")" || ok "a nested unit in a repository without repo.yaml (a fresh assembly) is green"
  printf 'version: v2\nrepo:\n  name: x\n  layout: monorepo\nunits: []\n' >"$nr/repo.yaml"
  o="$(wcall)"; grep -q "^FAIL workflow-caller: repo.yaml .* does not list this unit" <<<"$o" && ok "a managed monorepo whose repo.yaml omits the unit -> RED (workflow-caller)" || no "unlisted unit stayed green: $(head -c 200 <<<"$o")"
  printf 'version: v2\nrepo:\n  name: x\n  layout: monorepo\nunits:\n  - { id: ledger, kind: service, language: php, path: services/ledger }\n' >"$nr/repo.yaml"
  o="$(wcall)"; grep -q "^FAIL workflow-caller: .*no .github/workflows/monorepo-ci.yml" <<<"$o" && ok "a listed unit with no root monorepo-ci.yml -> RED (workflow-caller)" || no "missing root workflow stayed green: $(head -c 200 <<<"$o")"
  mkdir -p "$nr/.github/workflows"; printf 'name: monorepo-ci\non:\n  pull_request:\njobs:\n  units:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make check-fast\n' >"$nr/.github/workflows/monorepo-ci.yml"
  o="$(wcall)"; grep -q "^FAIL workflow-caller" <<<"$o" && no "a listed unit with an enabled root workflow is red: $(head -c 200 <<<"$o")" || ok "a listed unit with the root monorepo-ci.yml units job -> workflow-caller satisfied"
  # the root's own matrix script: unpatched (php not a registered language) -> RED; patched the way registration will patch it -> green
  rootmod="$here/../monorepo-root"
  # the root matrix script parses repo.yaml with PyYAML and exits "PARSER: PyYAML is not importable" without it: the RED case would then
  # pass for that reason and the registered case fail with a misleading "does not include this unit" -- name the missing capability instead
  if ! python3 -I -B -c 'import yaml' 2>/dev/null; then
    no "prerequisite: python3 with PyYAML is required for the root-matrix cases (pip install PyYAML; CI installs it hash-pinned from ci/pyyaml-requirements.txt): without it the root matrix script cannot parse repo.yaml and these cases prove nothing"
  elif [ -d "$rootmod/scripts" ]; then
    mkdir -p "$nr/scripts"; cp "$rootmod"/scripts/*.py "$nr/scripts/"
    # the root module may already carry the registration: strip php from the copy, so the "unregistered" case stays meaningful
    sed -i.b -e 's/, "php"//' "$nr/scripts/monorepo_check.py" "$nr/scripts/monorepo-ci-matrix.py"
    o="$(wcall)"; grep -q "^FAIL workflow-caller: the root matrix does not include this unit: register the kind" <<<"$o" && ok "the root matrix script refusing a php unit -> RED (workflow-caller names the missing registration)" || no "unregistered kind stayed green: $(head -c 240 <<<"$o")"
    # the exact change registration must make: php is an allowed service language, and its verify runs check-fast
    cp "$nr/scripts/monorepo_check.py" "$nr/mc.pre"; cp "$nr/scripts/monorepo-ci-matrix.py" "$nr/mx.pre"
    sed -i.b -e 's/("go", "rust", "python", "node"/&, "php"/' "$nr/scripts/monorepo_check.py"
    sed -i.b -e 's/^VERIFY_RUNS_CHECK_FAST = ("go", /VERIFY_RUNS_CHECK_FAST = ("go", "php", /' "$nr/scripts/monorepo-ci-matrix.py"
    if cmp -s "$nr/mc.pre" "$nr/scripts/monorepo_check.py" || cmp -s "$nr/mx.pre" "$nr/scripts/monorepo-ci-matrix.py"; then no "precondition: the registration patch of the temp root scripts did not apply (the list literals moved)"; fi
    o="$(wcall)"; grep -q "^FAIL workflow-caller" <<<"$o" && no "a registered root matrix that lists the unit is red: $(head -c 240 <<<"$o")" || ok "the root matrix script, patched as registration will patch it, lists the unit -> workflow-caller satisfied"
    rm -rf "$nr/scripts"
  elif [ -n "$MANI" ]; then   # the module tree (module.json present) always has its sibling root module; an assembled repository has none
    no "precondition: the root module's scripts ($rootmod/scripts) are absent, so the root-matrix cases (unregistered -> RED, registered -> green) cannot run"
  fi
  printf 'name: monorepo-ci\non:\n  pull_request:\njobs:\n  units:\n    if: false\n    runs-on: ubuntu-latest\n    steps:\n      - run: make check-fast\n' >"$nr/.github/workflows/monorepo-ci.yml"
  o="$(wcall)"; grep -q "^FAIL workflow-caller: monorepo-ci.yml .*if: false" <<<"$o" && ok "a root workflow whose units job is disabled -> RED (workflow-caller)" || no "disabled root workflow stayed green: $(head -c 200 <<<"$o")"
  printf 'name: monorepo-ci\non:\n  pull_request:\njobs:\n  other:\n    runs-on: ubuntu-latest\n' >"$nr/.github/workflows/monorepo-ci.yml"
  o="$(wcall)"; grep -q "^FAIL workflow-caller: monorepo-ci.yml has no .units. job" <<<"$o" && ok "a root workflow without a units job -> RED (workflow-caller)" || no "no-units root workflow stayed green: $(head -c 200 <<<"$o")"
fi

case_ "orphan: a root requirement dropped leaves locked packages outside the closure" lock-closure "not in the dependency closure" composer.json '"nyholm/psr7": ' '"nyholm/psr7-x": '
case_ "unit-check.py drift"         gate-pin "differs" gates/unit-check.py '"""service-php-check.py' '"""service-php-check.py (drift)'
case_ "expose_php on"               php-ini "expose_php" docker/php-prod.ini 'expose_php = 0' 'expose_php = 1'
case_ "validate_timestamps on"      php-ini "validate_timestamps" docker/php-prod.ini 'opcache.validate_timestamps = 0' 'opcache.validate_timestamps = 1'
case_ "duplicate ini key"           php-ini "duplicates" docker/php-prod.ini 'expose_php = 0' 'expose_php = 0
expose_php = 1'
case_ "exec no longer disabled"     php-ini "disable_functions" docker/php-prod.ini 'exec,passthru' 'passthru'
case_ "unknown ini directive"       php-ini "outside the allowlist" docker/php-prod.ini 'opcache.preload =' 'auto_prepend_file = /x
opcache.preload ='
case_ "admin on all interfaces"     caddyfile "outside the allowlist" docker/Caddyfile 'admin localhost:2019' 'admin 0.0.0.0:2019'
case_ "four workers"                caddyfile "outside the allowlist" docker/Caddyfile 'num 1' 'num 4'
case_ "unpinned action"             workflow-pins "40-hex SHA" .github/workflows/php-unit.yml 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683' 'actions/checkout@v4' all
case_ "job-level permissions"       workflow-permissions "sets permissions" .github/workflows/php-unit.yml '    timeout-minutes: 15' '    timeout-minutes: 15
    permissions:
      contents: write'
case_ "workflow-wide write"         workflow-permissions "exactly contents: read" .github/workflows/php-unit.yml 'contents: read' 'contents: write'
case_ "continue-on-error"           workflow-hygiene "continue-on-error" .github/workflows/php-unit.yml '    timeout-minutes: 15' '    timeout-minutes: 15
    continue-on-error: true'
case_ "secret referenced"           workflow-hygiene "secrets" .github/workflows/php-unit.yml '        run: make check-fast' '        run: make check-fast
        env:
          K: ${{ secrets.K }}'
case_ "paths filter drops src"      workflow-paths "pinned file list" .github/workflows/php-unit.yml '      - "src/**"
      - "stubs/**"' '      - "stubs/**"'
case_ "workflow runs a custom step" workflow "outside the allowlist" .github/workflows/php-unit.yml 'run: make verify' 'run: make verify && true'
case_ "bad metric name"             metric-names "svc_" observability/emitted-metrics.yaml 'name: svc_build_info' 'name: build_info'
case_ "duplicate metric key"        observability "duplicate key" observability/emitted-metrics.yaml '  type: gauge
  labels: [revision]' '  type: gauge
  type: counter
  labels: [revision]'
# case_rm <name> <rule> <message fragment> <file>: the file is deleted (a missing file must be RED, never skipped)
case_rm() {
  local name="$1" rule="$2" frag="$3" f="$4"
  [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = "$rule" ] || return 0
  cp -p "$u/$f" "$work/orig"; rm -f "${u:?}/${f:?}"
  local o; o="$(run)"
  if grep -E -q "^FAIL $rule: .*($frag)" <<<"$o"; then ok "$name -> RED ($rule)"; else no "$name stayed green or lacks '$rule: $frag': $(head -c 200 <<<"$o" | tr '\n' '|')"; fi
  if grep -E -q "^FAIL $rule: .*($frag)" <<<"$o"; then echo "MUTATION-RED: $name -> RED ($rule)"; fi
  cp -p "$work/orig" "$u/$f"
}
case_add "a stray file in alerts/"  file-allowlist "not in the pinned file set" observability/alerts/x.txt 'x'
case_add "a second rules file"      file-allowlist "not in the pinned file set" observability/alerts/other.rules.yml 'groups: []
'
case_rm  "alert test file removed"  alert-rules "svc.rules.test.yml is missing" observability/alerts/svc.rules.test.yml
case_rm  "runbook removed"          alert-rules "RUNBOOK.md is missing" observability/RUNBOOK.md
case_rm  "alert lock removed"       alert-rules "image.lock is missing" observability/image.lock
case_ "runbook heading renamed"     alert-rules "SvcMetricsAbsent has no" observability/RUNBOOK.md '## SvcMetricsAbsent' '## Renamed'
case_ "runbook annotation moved"    alert-rules "points at #svcmetricsabsent2, want #svcmetricsabsent" observability/alerts/svc.rules.yml 'RUNBOOK.md#svcmetricsabsent"' 'RUNBOOK.md#svcmetricsabsent2"'
case_ "runbook annotation dropped"  alert-rules "SvcHttp5xxRatioHigh has no runbook annotation" observability/alerts/svc.rules.yml 'runbook: "RUNBOOK.md#svchttp5xxratiohigh"' 'note: "none"'
case_ "alert quiet case dropped"    alert-rules "SvcMetricsAbsent needs at least one firing case" observability/alerts/svc.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts: []' 'alertname: SvcMetricsAbsentX
    exp_alerts: []'
case_ "alert firing case dropped"   alert-rules "SvcMetricsAbsent needs at least one firing case" observability/alerts/svc.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts:
    - exp_labels:' 'alertname: SvcMetricsAbsentX
    exp_alerts:
    - exp_labels:'
case_ "runbook heading in a fence"  alert-rules "SvcMetricsAbsent has no" observability/RUNBOOK.md '## SvcMetricsAbsent' '```
## SvcMetricsAbsent
```'
case_ "prometheus tag latest"       alert-rules "never latest" observability/image.lock 'prometheus.tag = v3.16.0' 'prometheus.tag = latest'
# an exp_alerts nobody STATED (omitted, null, ~) is one finding per alert; [ ], a trailing comment and a key comment before a list are not
PT=observability/alerts/svc.rules.test.yml
PQ='alertname: SvcMetricsAbsent
    exp_alerts: []'
PX='
  - eval_time: 1m
    alertname: SvcMetricsAbsent'
case_ "exp_alerts omitted"  alert-rules "SvcMetricsAbsent: 1 alert_rule_test case\(s\) with no exp_alerts value" $PT "$PQ" "$PQ$PX"
case_ "exp_alerts null"     alert-rules "SvcMetricsAbsent: 1 alert_rule_test case\(s\) with no exp_alerts value" $PT "$PQ" "$PQ$PX
    exp_alerts: null"
case_ "exp_alerts tilde"    alert-rules "SvcMetricsAbsent: 1 alert_rule_test case\(s\) with no exp_alerts value" $PT "$PQ" "$PQ$PX
    exp_alerts: ~"
green "a quiet case written exp_alerts: [ ]" $PT 'exp_alerts: []' 'exp_alerts: [ ]'
green "a quiet case with a trailing comment" $PT 'exp_alerts: []' 'exp_alerts: []  # quiet'
case_ "severity under annotations"  alert-rules "SvcCommandsRejectedRatioHigh has no severity under its labels" observability/alerts/svc.rules.yml 'labels: {severity: warning}
        annotations:
          summary: "{{ $labels.job }} {{ $labels.instance }} rejects' 'labels: {team: x}
        annotations:
          severity: warning
          summary: "{{ $labels.job }} {{ $labels.instance }} rejects'
case_ "alert key not first in item" alert-rules "SvcMetricsAbsent has no severity under its labels" observability/alerts/svc.rules.yml '      - alert: SvcMetricsAbsent
        expr: absent(svc_build_info)
        for: 5m
        labels: {severity: page}' '      - expr: absent(svc_build_info)
        alert: SvcMetricsAbsent
        for: 5m
        labels: {team: x}'
case_ "prometheus digest truncated" alert-rules "64 hex" observability/image.lock 'sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd' 'sha256:93320545232'
case_ "prometheus tag dropped"      alert-rules "prometheus.tag exactly once" observability/image.lock 'prometheus.tag = v3.16.0' ''
PEM="$(printf '%s%s' '-----BEGIN RSA PRIVA' 'TE KEY-----')"
case_ "private key in the tree"     secrets "credential pattern" README.md '# <SERVICE>' "# <SERVICE>
$PEM"
case_add "extra phpstan.neon.dist"  file-allowlist "not in the pinned file set" phpstan.neon.dist 'parameters: {}
'
case_add "nested composer.json"     file-allowlist "not in the pinned file set" docker/composer.json '{}'
case_add "an .env file"             file-allowlist "not in the pinned file set" .env 'APP_AUTH_TOKEN=x'
case_add "a phar in src"            file-allowlist "only .php files" src/Shell/x.phar 'x'

if [ -n "$MANI" ] && { [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = manifest ]; }; then
  mkdir -p "$work/mod"; cp "$here/module.json" "$work/mod/module.json"
  python3 - "$work/mod/module.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["slots"].pop("OWNER"); json.dump(d, open(p, "w"))
PY
  o="$(python3 -I -B "$here/scripts/service-php-check.py" "$u" --manifest "$work/mod" 2>&1)"
  if grep -q "^FAIL manifest: slots" <<<"$o"; then ok "module.json without the OWNER slot -> RED (manifest)"; else no "manifest mutant stayed green"; fi
  if grep -q "^FAIL manifest: slots" <<<"$o"; then echo "MUTATION-RED: module.json without the OWNER slot -> RED (manifest)"; fi
fi

# the shipped wrapper, end to end: clean tree rc 0, broken tree rc 1 + a FAIL line; wrapper mutants must fail this probe
probe() { # <wrapper> -> 0 when it behaves
  local w="$1" r1 o2 r2
  bash "$w" "$u" >/dev/null 2>&1; r1=$?
  cp -p "$u/gates/in-php.sh" "$work/k"; printf '\n# drift\n' >>"$u/gates/in-php.sh"
  o2="$(bash "$w" "$u" 2>&1)"; r2=$?; cp -p "$work/k" "$u/gates/in-php.sh"
  [ $r1 -eq 0 ] && [ $r2 -eq 1 ] && grep -q "^FAIL pinned-infrastructure" <<<"$o2"
}
if [ -z "${ONLY_RULE:-}" ]; then
  probe "$wrapper" && ok "shipped wrapper: clean rc 0, broken rc 1 with a FAIL line" || no "shipped wrapper misbehaves"
  for m in 1 2; do mkdir -p "$work/m$m/scripts"; cp "$here/scripts/service-php-check.py" "$work/m$m/scripts/"; done
  sed 's/^exec python3 -I -B "\$py" "\$dir"$/python3 -I -B "$py" "$dir"; exit 0/' "$wrapper" >"$work/m1/scripts/service-php-check.sh"
  sed 's#^exec python3 -I -B "\$py" "\$dir"$#exec python3 -I -B "$py" "'"$fixture"'"#' "$wrapper" >"$work/m2/scripts/service-php-check.sh"
  cmp -s "$wrapper" "$work/m1/scripts/service-php-check.sh" && no "wrapper mutant 1 did not apply"
  cmp -s "$wrapper" "$work/m2/scripts/service-php-check.sh" && no "wrapper mutant 2 did not apply"
  probe "$work/m1/scripts/service-php-check.sh" && no "wrapper mutant (swallowed exit code) stayed GREEN" || ok "wrapper mutant (swallowed exit code) -> RED"
  probe "$work/m2/scripts/service-php-check.sh" && no "wrapper mutant (ignored directory argument) stayed GREEN" || ok "wrapper mutant (ignored directory argument) -> RED"
  if [ -d "$here/template" ]; then
    cmp -s "$wrapper" "$here/template/gates/unit-check.sh" && ok "gates/unit-check.sh is a byte copy of the wrapper" || no "gates/unit-check.sh drifted from the wrapper"
    probe "$here/template/gates/unit-check.sh" && ok "the wrapper shipped inside the unit behaves the same" || no "the unit's own wrapper misbehaves"
  fi
  python3 -I -B "$here/scripts/service-php-check.py" "$u" --list-rules >"$work/rules"
  [ "$(wc -l <"$work/rules")" -ge 30 ] && ok "the check lists $(wc -l <"$work/rules" | tr -d ' ') rules" || no "rule list too short"
fi
# ---- every wrapper that runs a container removes only the container THIS run created ----------------------------------------------------
# By the id `docker run --cidfile` wrote (only after a successful create), never by name: `timeout` or a signal above the wrapper kills only
# the docker CLIENT, and a name may belong to someone else's container. The cidfile is in a private `mktemp -d` that no -v mounts and its
# content must be exactly one 64-hex line. The client runs as a background job so a TERM/INT reaches the wrapper's trap at once (a foreground
# child would hold the signal until the container finished). A fake `docker` on PATH records its calls (see cleanup_cases); each mutant of a
# wrapper must go RED in the behaviour cases, and the static rule `container-cleanup` of the check must go RED on the wrapper text.
# cleanup-cases <work> <unit> <label> [groups]: behaviour of one container wrapper (gates/<label>.sh in the copy <unit>) against a fake `docker`
# on PATH. The fake records every call, honours --cidfile (writes a 64-hex id only after a successful create; refuses an existing file; `rm -f`
# kills the fake "container"), and can simulate a name conflict (FAKE_CONFLICT), a hang (FAKE_SLEEP), a foreign id written into every mounted
# path (FAKE_FOREIGN=<id>), a corrupt cidfile (FAKE_CIDCONTENT=garbage|two), a failing build (FAKE_BUILDFAIL), an existing image tag
# (FAKE_TAG_EXISTS), a build that takes FAKE_BUILD_SLEEP seconds and leaves a labelled partial image the moment it starts, a run that records the signals it receives (FAKE_SIGLOG) or ignores TERM (FAKE_IGNORE_TERM), and the run's exit code
# (FAKE_RC). [groups] = space-separated subset of: a b c d e g img build sig second stdin ign guard (default: all). Prints `ok <msg>` / `FAIL <msg>`.
cleanup_cases() {
  local work="$1" unit="$2" label="$3" groups="${4:-}" fb="$1/fakebin" log="$1/docker.log" created="$1/created" tmpd="$1/tmpd" sig="$1/siglog" pidf="$1/fake.pid"
  mkdir -p "$fb" "$tmpd"
  cat >"$fb/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
cid=""; prev=""
for a in "$@"; do
  [ "$prev" = --cidfile ] && cid="$a"
  if [ "$prev" = -v ] && [ -n "${FAKE_FOREIGN:-}" ]; then
    src="${a%%:*}"
    if [ -d "$src" ]; then
      for f in "$src/cid" "$src/sync.cid" "$src/run.cid"; do [ -e "$f" ] || echo "$FAKE_FOREIGN" >"$f"; done
      find "$src" -name '*cid*' -type f 2>/dev/null | while read -r f; do echo "$FAKE_FOREIGN" >"$f"; done
    fi
  fi
  prev="$a"
done
if [ "$1" = build ]; then
  [ -z "${FAKE_BUILDFAIL:-}" ] || exit 1
  lab=""; iid=""; p=""
  for a in "$@"; do [ "$p" = --label ] && lab="$a"; [ "$p" = --iidfile ] && iid="$a"; p="$a"; done
  img="sha256:$(printf '%064x' "$$")"
  [ -z "$lab" ] || echo "$lab $img" >>"$FAKE_IMGS"   # a build leaves a labelled (partial) image as soon as it starts
  trap 'exit 143' TERM; trap 'exit 130' INT
  n=0; while [ "$n" -lt $((${FAKE_BUILD_SLEEP:-0} * 5)) ]; do sleep 0.2; n=$((n + 1)); done
  [ -z "$iid" ] || printf '%s' "$img" >"$iid"        # the runtime writes it only when the build FINISHED
  exit 0
fi
if [ "$1" = image ] && [ "$2" = ls ]; then          # image ls -q --no-trunc --filter label=KEY=VALUE
  want=""; for a in "$@"; do case "$a" in label=*) want="${a#label=}" ;; esac; done
  [ -z "$want" ] || [ ! -s "$FAKE_IMGS" ] || while read -r l i; do [ "$l" != "$want" ] || echo "$i"; done <"$FAKE_IMGS"
  exit 0
fi
if [ "$1" = image ] && [ "$2" = inspect ]; then [ -n "${FAKE_TAG_EXISTS:-}" ]; exit; fi
if [ "$1" = rm ] && [ -s "$FAKE_PIDFILE" ]; then kill -9 "$(cat "$FAKE_PIDFILE")" 2>/dev/null; exit 0; fi
if [ "$1" = run ]; then
  [ -z "${FAKE_CONFLICT:-}" ] || { echo "name conflict" >&2; exit 125; }
  echo "$$" >"$FAKE_PIDFILE"
  log_sig() { [ -z "${FAKE_SIGLOG:-}" ] || echo "$1" >>"$FAKE_SIGLOG"; }
  if [ -n "${FAKE_IGNORE_TERM:-}" ]; then trap 'log_sig TERM' TERM; else trap 'log_sig TERM; exit 143' TERM; fi
  trap 'log_sig INT; exit 130' INT
  if [ -n "$cid" ]; then
    [ ! -e "$cid" ] || exit 125
    case "${FAKE_CIDCONTENT:-}" in
      garbage) echo "not-a-container-id" >"$cid" ;;
      two) printf '%s\n%s\n' "$(printf '%064x' 1)" "$(printf '%064x' 2)" >"$cid" ;;
      *) id="$(printf '%048x%016x' 0 "$$")"; echo "$id" >"$cid"; echo "$id" >"$FAKE_CREATED" ;;
    esac
  fi
  [ -z "${FAKE_STDIN:-}" ] || cat >"$FAKE_STDIN"
  if [ "${FAKE_SLEEP:-0}" != 0 ]; then
    n=0; while [ "$n" -lt $((FAKE_SLEEP * 5)) ]; do sleep 0.2; n=$((n + 1)); done
  fi
  case " $* " in *" --entrypoint "*) echo 1000 ;; esac
  exit "${FAKE_RC:-0}"
fi
exit 0
FAKE
  chmod +x "$fb/docker"
  export FAKE_IMGS="$work/imgs"
  local foreign=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee id64='^rm -f [0-9a-f]{64}$' rc o
  local -a extra=()
  case "$label" in in-ruby) extra=(IN_RUBY_TIMEOUT=120) ;; esac   # a hang guard only: a 1 s wrapper kill made every slow case read as a timeout under load
  want() { [ -z "$groups" ] && return 0; case " $groups " in *" $1 "*) return 0 ;; esac; return 1; }
  go() { # <env...>: run the wrapper once under a load-proof 30 s wall budget (a hang guard, never a speed check), against the fake; sets rc. A 124 is a SELFTEST BUG
    # (never an ok, never a FAIL: a mutant that timed out must not read as caught), except where GOKILL=1 says the run is meant to be killed.
    : >"$log"; : >"$FAKE_IMGS"; rm -f "$created" "$pidf"; rm -rf "$tmpd"; mkdir -p "$tmpd"
    env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" "$@" ${extra[@]+"${extra[@]}"} PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" \
      timeout "${GO_TMO:-30}" bash "$unit/gates/$label.sh" true >/dev/null 2>&1; rc=$?
    if [ "$rc" = 124 ] && [ "${GOKILL:-0}" != 1 ]; then echo "SELFTEST BUG: $label: the wrapper hit the ${GO_TMO:-30} s wall budget (rc 124): this case did not run to its point"; fi
  }
  sigrun() { # <signal> <watchdog s> <env...> [stdin from $work/in]: start the wrapper, wait until the fake created its container, signal ONLY the wrapper; sets rc
    local s="$1" wd="$2" wp wdp; shift 2
    : >"$log"; : >"$sig"; rm -f "$created" "$pidf"; rm -rf "$tmpd"; mkdir -p "$tmpd"
    # python3 starts it with SIGINT at its default (a background job of a non-interactive shell would inherit SIG_IGN, which no trap can undo)
    python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
      env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" FAKE_SIGLOG="$sig" FAKE_SLEEP=30 "$@" ${extra[@]+"${extra[@]}"} IN_RUBY_TIMEOUT=60 PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" \
      bash "$unit/gates/$label.sh" true >/dev/null 2>&1 </dev/null &
    wp=$!
    for _ in $(seq 1 50); do [ -s "$created" ] && break; sleep 0.1; done
    ( sleep "$wd"; kill -9 "$wp" 2>/dev/null ) >/dev/null 2>&1 &
    wdp=$!
    kill -s "${s%%+*}" "$wp"
    if [[ $s == *+* ]]; then sleep 0.5; kill -s "${s#*+}" "$wp"; fi   # "TERM+INT": a second signal while the first is being handled
    wait "$wp"; rc=$?
    kill "$wdp" 2>/dev/null; wait "$wdp" 2>/dev/null
    [ ! -s "$pidf" ] || kill -9 "$(cat "$pidf")" 2>/dev/null
    return 0
  }
  buildsig() { # a signal during the build: start the wrapper with a slow build, wait until the build has begun, TERM only the wrapper; sets rc
    local wp wdp
    : >"$log"; : >"$FAKE_IMGS"; rm -f "$created" "$pidf"; rm -rf "$tmpd"; mkdir -p "$tmpd"
    python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
      env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" FAKE_BUILD_SLEEP=30 FAKE_SLEEP=0 ${extra[@]+"${extra[@]}"} PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" \
      bash "$unit/gates/$label.sh" true >/dev/null 2>&1 </dev/null &
    wp=$!
    for _ in $(seq 1 50); do [ -s "$FAKE_IMGS" ] && break; sleep 0.1; done
    ( sleep 4; kill -9 "$wp" 2>/dev/null ) >/dev/null 2>&1 &
    wdp=$!
    kill -s TERM "$wp"; wait "$wp"; rc=$?
    kill "$wdp" 2>/dev/null; wait "$wdp" 2>/dev/null
    return 0
  }
  local name=""; case "$label" in in-ruby) name=IN_RUBY_NAME=someone-elses ;; esac
  if want a; then # (a) a name conflict (no container was created): nothing is removed
    go FAKE_CONFLICT=1 $name; if grep -q '^rm ' "$log"; then echo "FAIL $label: a name conflict removed something: $(grep '^rm ' "$log" | head -1)"; else echo "ok $label: a name conflict removes nothing"; fi
  fi
  if want b; then # (b) a timeout after the create: the container THIS run created is removed by its id, never by name
    case "$label" in
      in-ruby) sigrun TERM 15 FAKE_SLEEP=30 $name ;; # same exit trap as the wrapper's own timeout kill, but sent once the fake created its container (no 1 s clock race)
      *) sigrun TERM 15 FAKE_SLEEP=30 $name ;; # a TERM once the fake created its container: deterministic, no clock race
    esac
    if [ -s "$created" ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: a timeout removes the created container by its id"; else echo "FAIL $label: a timed-out run did not remove exactly its own id: $(grep '^rm ' "$log" | head -2 | tr '\n' '|')"; fi
  fi
  if want c; then # (c) a normal exit: only the created id is ever removed, and the exit code is the run's own
    go FAKE_RC=7 $name
    o="$(grep '^rm ' "$log" | grep -Ev "$id64" || true)"; if [ -z "$o" ]; then echo "ok $label: a normal exit removes nothing by name"; else echo "FAIL $label: a normal exit removed by name or a non-id: $(head -1 <<<"$o")"; fi
    case "$label" in image | live) ;; *) if [ "$rc" = 7 ]; then echo "ok $label: the exit trap keeps the run's exit code"; else echo "FAIL $label: the exit code was $rc, not the run's 7"; fi ;; esac
    if [ -z "$(find "$tmpd" -mindepth 1 -print -quit)" ]; then echo "ok $label: nothing of its own is left in TMPDIR"; else echo "FAIL $label: left $(find "$tmpd" -mindepth 1 | head -1) in TMPDIR"; fi
  fi
  if want d; then # (d) a container that writes a foreign id into every mounted path: that id is never removed
    go FAKE_SLEEP=0 FAKE_FOREIGN="$foreign" $name; o="$(grep '^rm ' "$log" || true)"; if [[ "$o" == *"$foreign"* ]]; then echo "FAIL $label: removed a foreign id a container wrote into a mounted path"; else echo "ok $label: a foreign id written into a mounted path is never removed"; fi
  fi
  if want e; then # (e) a garbage or two-line cidfile removes nothing
    go FAKE_SLEEP=0 FAKE_CIDCONTENT=garbage $name; if grep -q '^rm ' "$log"; then echo "FAIL $label: removed something on a garbage cidfile"; else echo "ok $label: a garbage cidfile removes nothing"; fi
    go FAKE_SLEEP=0 FAKE_CIDCONTENT=two $name; if grep -q '^rm ' "$log"; then echo "FAIL $label: removed something on a two-line cidfile"; else echo "ok $label: a two-line cidfile removes nothing"; fi
  fi
  if want g; then
    case "$label" in
      in-dotnet | in-php | in-ruby) # (g) a TMPDIR inside the mounted unit would make the cidfile writable from the container: refused before any run
        mkdir -p "$unit/scratch-tmp"; go FAKE_SLEEP=0 TMPDIR="$unit/scratch-tmp" $name
        if [ "$rc" = 2 ] && ! grep -q '^run ' "$log"; then echo "ok $label: a TMPDIR inside the mounted unit is refused (rc 2, no run)"; else echo "FAIL $label: ran with the cidfile directory inside the mounted unit (rc $rc)"; fi
        rm -rf "$unit/scratch-tmp" ;;
    esac
  fi
  if want img; then
    case "$label" in
      image | live) # the image removed is the one THIS run built, under a tag no other run shares; none when the build failed
        local t1 t2 i1
        go FAKE_SLEEP=0; t1="$(sed -n 's/^build .* -t \([^ ]*\) .*/\1/p' "$log" | head -1)"; o="$(grep '^rmi ' "$log")"; read -r _ i1 <"$FAKE_IMGS"
        go FAKE_SLEEP=0; t2="$(sed -n 's/^build .* -t \([^ ]*\) .*/\1/p' "$log" | head -1)"; 
        if [ -n "$t1" ] && [ -n "$i1" ] && [ "$o" = "rmi $i1" ] && [ "$t1" != "$t2" ]; then echo "ok $label: removes only the image it built (by its id, never by tag), under a tag unique to the run"; else echo "FAIL $label: tag '$t1' vs '$t2', image '$i1', removal '$o'"; fi
        go FAKE_SLEEP=0 FAKE_BUILDFAIL=1; if grep -q '^rmi ' "$log"; then echo "FAIL $label: removed an image after its own build failed"; else echo "ok $label: no image is removed when the build failed"; fi ;;
    esac
  fi
  if want build; then
    case "$label" in
      image | live | in-php) # (k) a signal DURING the build: the partial image this run began is removed by its label, nothing by name or tag, no container touched
        local i1; buildsig; read -r _ i1 <"$FAKE_IMGS"
        if [ "$rc" = 143 ] && [ -n "$i1" ] && [ "$(grep '^rmi ' "$log")" = "rmi $i1" ] && ! grep -q '^rm ' "$log"; then echo "ok $label: a signal during the build removes the partial image by its label (143), not by name or tag"; else echo "FAIL $label: interrupted build: rc $rc (want 143), image '$i1', removals '$(grep -E '^rmi? ' "$log" | head -2 | tr '\n' '|')'"; fi ;;
    esac
    case "$label" in
      in-php) # a FINISHED build of the cached dev image stays (it is the cache)
        go FAKE_SLEEP=0; if [ "$rc" = 0 ] && grep -q '^build ' "$log" && ! grep -q '^rmi ' "$log"; then echo "ok $label: a finished build of the cache image is kept"; else echo "FAIL $label: the cache image was removed or the run failed (rc $rc)"; fi ;;
    esac
  fi
  if want guard; then
    case "$label" in
      image | live) # an image that already has the run's tag is refused: never re-tagged, never removed
        go FAKE_SLEEP=0 FAKE_TAG_EXISTS=1
        if [ "$rc" != 0 ] && ! grep -q '^build ' "$log" && ! grep -q '^rmi ' "$log"; then echo "ok $label: a pre-existing image with the run's tag is refused (no build, no rmi)"; else echo "FAIL $label: built over or removed a pre-existing tag (rc $rc): $(grep -E '^(build|rmi) ' "$log" | head -1 | cut -c1-60)"; fi ;;
    esac
  fi
  if want sig; then # (h) TERM to the wrapper reaches the docker client promptly, the wrapper exits 143, the created container is removed by id; INT exits 130
    sigrun TERM 4 $name
    if [ "$rc" = 143 ] && grep -q '^TERM$' "$sig" && [ -s "$created" ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: TERM is forwarded to the client at once, exit 143, the container is removed by id"; else echo "FAIL $label: TERM: rc $rc (want 143), client saw '$(tr '\n' ' ' <"$sig")', removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
    sigrun INT 4 $name
    if [ "$rc" = 130 ] && grep -Eq '^(INT|TERM)$' "$sig" && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: INT reaches the client, exit 130, the container is removed by id"; else echo "FAIL $label: INT: rc $rc (want 130), client saw '$(tr '\n' ' ' <"$sig")', removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
  fi
  if want second; then # (l) a SECOND signal while the first is handled ends it at once, with the first signal's code (143 after TERM, 130 after INT)
    local s2 w2
    for s2 in TERM+TERM INT+INT; do
      w2=143; [[ $s2 == INT* ]] && w2=130
      sigrun "$s2" 4 FAKE_IGNORE_TERM=1 $name
      if [ "$rc" = "$w2" ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: a second signal ($s2) ends it at once with the first signal's code $w2, the container removed by id"; else echo "FAIL $label: $s2: rc $rc (want $w2), removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
    done
  fi
  if want ign; then # (i) a container that ignores TERM does not hang the wrapper: it gives up after its grace and removes the container by id
    sigrun TERM 20 FAKE_IGNORE_TERM=1 $name
    if [ "$rc" = 143 ] && [ "$(grep '^rm ' "$log")" = "rm -f $(cat "$created")" ]; then echo "ok $label: a client that ignores TERM is bounded (exit 143, then removed by id)"; else echo "FAIL $label: ignoring TERM: rc $rc (want 143), removals '$(grep '^rm ' "$log" | head -2 | tr '\n' '|')'"; fi
  fi
  if want stdin; then
    case "$label" in
      in-dotnet | in-php | in-ruby) # (j) the caller's stdin reaches the docker client (a background job would otherwise get /dev/null)
        : >"$log"; rm -f "$created" "$pidf" "$work/stdin"; rm -rf "$tmpd"; mkdir -p "$tmpd"
        printf 'hello-stdin' | env TMPDIR="$tmpd" FAKE_PIDFILE="$pidf" FAKE_STDIN="$work/stdin" FAKE_SLEEP=0 ${extra[@]+"${extra[@]}"} PATH="$fb:$PATH" FAKE_DOCKER_LOG="$log" FAKE_CREATED="$created" bash "$unit/gates/$label.sh" true >/dev/null 2>&1
        if [ "$(cat "$work/stdin" 2>/dev/null)" = hello-stdin ]; then echo "ok $label: the caller's stdin reaches the docker client"; else echo "FAIL $label: stdin did not reach the docker client"; fi ;;
    esac
  fi
}
cc_job() { # <id> <label> <groups> [<rel> <old> <new>]: fresh copy of the template (one literal replacement), then the behaviour cases; result in $work/cc.<id>
  local id="$1" label="$2" groups="$3" d="$work/cc-$1"
  rm -rf "$d"; mkdir -p "$d/w"; (cd "$fixture" && tar --exclude=./vendor --exclude=./scripts --exclude=./coverage -cf - .) | (cd "$d" && mkdir unit && cd unit && tar -xf -)
  if [ $# -gt 3 ]; then
    python3 -I -B - "$d/unit/$4" "$5" "$6" <<'PY' || { echo "SELFTEST BUG: mutation did not apply ($id)" >"$work/cc.$id"; return; }
import sys
p, old, new = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if old not in s:
    sys.exit(3)
open(p, "w", encoding="utf-8").write(s.replace(old, new, 1))
PY
  fi
  cleanup_cases "$d/w" "$d/unit" "$label" "$groups" >"$work/cc.$id" 2>&1
  grep -Eq '^(ok|FAIL)' "$work/cc.$id" || echo "SELFTEST BUG: the behaviour cases gave no verdict ($id)" >>"$work/cc.$id"   # an aborted run (bash 3.2: an empty array under set -u) must not read as green
  rm -rf "$d"
}
if [ -z "${ONLY_RULE:-}" ] && command -v timeout >/dev/null; then
  cc_job "in-php-real" in-php "" &
  cc_job 'in-php-name' in-php 'b e' gates/in-php.sh 'docker rm -f "$id"' 'docker rm -f "by-name"' &
  cc_job 'in-php-valid' in-php 'b e' gates/in-php.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true' &
  cc_job 'in-php-trap' in-php 'b e' gates/in-php.sh 'trap cleanup EXIT' ':' &
  cc_job 'in-php-nocid' in-php 'b e' gates/in-php.sh '--cidfile "$cidd/cid" ' '' &
  cc_job 'in-php-nofwd' in-php 'sig' gates/in-php.sh 'kill -s TERM "$child" 2>/dev/null || true' ':' &
  cc_job 'in-php-fg' in-php 'sig' gates/in-php.sh '  "$@" <&0 &
  child=$!
  local r=0
  wait "$child" || r=$?' '  local r=0
  "$@" <&0 || r=$?' &
  cc_job 'in-php-mask' in-php 'c' gates/in-php.sh 'rm -rf "$cidd"' 'rm -rf "$cidd"; exit 0 #' &
  cc_job 'in-php-nostdin' in-php 'stdin' gates/in-php.sh '"$@" <&0 &' '"$@" &' &
  cc_job "image-real" image "" &
  cc_job 'image-name' image 'b e' gates/image.sh 'docker rm -f "$id"' 'docker rm -f "by-name"' &
  cc_job 'image-valid' image 'b e' gates/image.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true' &
  cc_job 'image-trap' image 'b e' gates/image.sh 'trap cleanup EXIT' ':' &
  cc_job 'image-nocid' image 'b e' gates/image.sh '--cidfile "$cidd/cid" ' '' &
  cc_job 'image-nofwd' image 'sig' gates/image.sh 'kill -s TERM "$child" 2>/dev/null || true' ':' &
  cc_job 'image-fg' image 'sig' gates/image.sh '  "$@" <&0 &
  child=$!
  local r=0
  wait "$child" || r=$?' '  local r=0
  "$@" <&0 || r=$?' &
  cc_job 'image-noguard' image 'guard' gates/image.sh 'if docker image inspect "$tag" >/dev/null 2>&1; then' 'if false; then' &
  cc_job 'in-php-rmitag' in-php 'build' gates/in-php.sh 'docker rmi "$img"' 'docker rmi "$tag"' &
  cc_job 'in-php-nolabel' in-php 'build' gates/in-php.sh '--filter "label=$lab"' '--filter "label=none"' &
  cc_job 'in-php-nokeep' in-php 'build' gates/in-php.sh 'if [ ! -s "$cidd/iid" ]; then' 'if true; then' &
  cc_job 'image-rmitag' image 'img build' gates/image.sh 'docker rmi "$img"' 'docker rmi "$tag"' &
  cc_job 'image-nolabel' image 'build' gates/image.sh '--filter "label=$lab"' '--filter "label=none"' &
  cc_job 'in-php-nosecond' in-php 'second' gates/in-php.sh 'trap "exit $1" TERM INT' 'trap ":" TERM INT' &
  cc_job 'image-nosecond' image 'second' gates/image.sh 'trap "exit $1" TERM INT' 'trap ":" TERM INT' &
  wait
  if grep -q '^FAIL\|SELFTEST BUG' "$work/cc.in-php-real"; then no "in-php: a wrapper behaviour is wrong: $(grep -E '^(FAIL|SELFTEST BUG)' "$work/cc.in-php-real" | head -2 | tr '\n' '|')"; else ok "in-php: removes only the container it created and stops on TERM/INT ($(grep -c '^ok' "$work/cc.in-php-real") behaviours: conflict, timeout, exit code, foreign id, garbage cidfile, TMPDIR in the unit, signals, stdin, tag guard)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-name"; then no "in-php: mutant did not apply (name)"; elif grep -q '^FAIL' "$work/cc.in-php-name"; then ok "in-php: a trap that removes by name -> RED (behaviour)"; else no "in-php: a trap that removes by name stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-name" && grep -q '^FAIL' "$work/cc.in-php-name"; then echo "MUTATION-RED: in-php: a trap that removes by name -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-valid"; then no "in-php: mutant did not apply (valid)"; elif grep -q '^FAIL' "$work/cc.in-php-valid"; then ok "in-php: no 64-hex check on the cidfile -> RED (behaviour)"; else no "in-php: no 64-hex check on the cidfile stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-valid" && grep -q '^FAIL' "$work/cc.in-php-valid"; then echo "MUTATION-RED: in-php: no 64-hex check on the cidfile -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-trap"; then no "in-php: mutant did not apply (trap)"; elif grep -q '^FAIL' "$work/cc.in-php-trap"; then ok "in-php: no exit trap -> RED (behaviour)"; else no "in-php: no exit trap stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-trap" && grep -q '^FAIL' "$work/cc.in-php-trap"; then echo "MUTATION-RED: in-php: no exit trap -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-nocid"; then no "in-php: mutant did not apply (nocid)"; elif grep -q '^FAIL' "$work/cc.in-php-nocid"; then ok "in-php: no --cidfile on the run -> RED (behaviour)"; else no "in-php: no --cidfile on the run stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-nocid" && grep -q '^FAIL' "$work/cc.in-php-nocid"; then echo "MUTATION-RED: in-php: no --cidfile on the run -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-nofwd"; then no "in-php: mutant did not apply (nofwd)"; elif grep -q '^FAIL' "$work/cc.in-php-nofwd"; then ok "in-php: a signal that is not forwarded to the client -> RED (behaviour)"; else no "in-php: a signal that is not forwarded to the client stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-nofwd" && grep -q '^FAIL' "$work/cc.in-php-nofwd"; then echo "MUTATION-RED: in-php: a signal that is not forwarded to the client -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-fg"; then no "in-php: mutant did not apply (fg)"; elif grep -q '^FAIL' "$work/cc.in-php-fg"; then ok "in-php: the client back in the foreground -> RED (behaviour)"; else no "in-php: the client back in the foreground stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-fg" && grep -q '^FAIL' "$work/cc.in-php-fg"; then echo "MUTATION-RED: in-php: the client back in the foreground -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-mask"; then no "in-php: mutant did not apply (mask)"; elif grep -q '^FAIL' "$work/cc.in-php-mask"; then ok "in-php: a trap that masks the exit code -> RED (behaviour)"; else no "in-php: a trap that masks the exit code stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-mask" && grep -q '^FAIL' "$work/cc.in-php-mask"; then echo "MUTATION-RED: in-php: a trap that masks the exit code -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-nostdin"; then no "in-php: mutant did not apply (nostdin)"; elif grep -q '^FAIL' "$work/cc.in-php-nostdin"; then ok "in-php: a background client without the caller's stdin -> RED (behaviour)"; else no "in-php: a background client without the caller's stdin stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-nostdin" && grep -q '^FAIL' "$work/cc.in-php-nostdin"; then echo "MUTATION-RED: in-php: a background client without the caller's stdin -> RED (behaviour)"; fi
  if grep -q '^FAIL\|SELFTEST BUG' "$work/cc.image-real"; then no "image: a wrapper behaviour is wrong: $(grep -E '^(FAIL|SELFTEST BUG)' "$work/cc.image-real" | head -2 | tr '\n' '|')"; else ok "image: removes only the container it created and stops on TERM/INT ($(grep -c '^ok' "$work/cc.image-real") behaviours: conflict, timeout, exit code, foreign id, garbage cidfile, TMPDIR in the unit, signals, stdin, tag guard)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-name"; then no "image: mutant did not apply (name)"; elif grep -q '^FAIL' "$work/cc.image-name"; then ok "image: a trap that removes by name -> RED (behaviour)"; else no "image: a trap that removes by name stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-name" && grep -q '^FAIL' "$work/cc.image-name"; then echo "MUTATION-RED: image: a trap that removes by name -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-valid"; then no "image: mutant did not apply (valid)"; elif grep -q '^FAIL' "$work/cc.image-valid"; then ok "image: no 64-hex check on the cidfile -> RED (behaviour)"; else no "image: no 64-hex check on the cidfile stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-valid" && grep -q '^FAIL' "$work/cc.image-valid"; then echo "MUTATION-RED: image: no 64-hex check on the cidfile -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-trap"; then no "image: mutant did not apply (trap)"; elif grep -q '^FAIL' "$work/cc.image-trap"; then ok "image: no exit trap -> RED (behaviour)"; else no "image: no exit trap stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-trap" && grep -q '^FAIL' "$work/cc.image-trap"; then echo "MUTATION-RED: image: no exit trap -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-nocid"; then no "image: mutant did not apply (nocid)"; elif grep -q '^FAIL' "$work/cc.image-nocid"; then ok "image: no --cidfile on the run -> RED (behaviour)"; else no "image: no --cidfile on the run stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-nocid" && grep -q '^FAIL' "$work/cc.image-nocid"; then echo "MUTATION-RED: image: no --cidfile on the run -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-nofwd"; then no "image: mutant did not apply (nofwd)"; elif grep -q '^FAIL' "$work/cc.image-nofwd"; then ok "image: a signal that is not forwarded to the client -> RED (behaviour)"; else no "image: a signal that is not forwarded to the client stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-nofwd" && grep -q '^FAIL' "$work/cc.image-nofwd"; then echo "MUTATION-RED: image: a signal that is not forwarded to the client -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-fg"; then no "image: mutant did not apply (fg)"; elif grep -q '^FAIL' "$work/cc.image-fg"; then ok "image: the client back in the foreground -> RED (behaviour)"; else no "image: the client back in the foreground stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-fg" && grep -q '^FAIL' "$work/cc.image-fg"; then echo "MUTATION-RED: image: the client back in the foreground -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-noguard"; then no "image: mutant did not apply (noguard)"; elif grep -q '^FAIL' "$work/cc.image-noguard"; then ok "image: no refusal of a pre-existing image tag -> RED (behaviour)"; else no "image: no refusal of a pre-existing image tag stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-noguard" && grep -q '^FAIL' "$work/cc.image-noguard"; then echo "MUTATION-RED: image: no refusal of a pre-existing image tag -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-rmitag"; then no "in-php: mutant did not apply (rmitag)"; elif grep -q '^FAIL' "$work/cc.in-php-rmitag"; then ok "in-php: the partial dev image removed by tag, not by id -> RED (behaviour)"; else no "in-php: the partial dev image removed by tag, not by id stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-rmitag" && grep -q '^FAIL' "$work/cc.in-php-rmitag"; then echo "MUTATION-RED: in-php: the partial dev image removed by tag, not by id -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-nolabel"; then no "in-php: mutant did not apply (nolabel)"; elif grep -q '^FAIL' "$work/cc.in-php-nolabel"; then ok "in-php: no removal of the partial image by label -> RED (behaviour)"; else no "in-php: no removal of the partial image by label stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-nolabel" && grep -q '^FAIL' "$work/cc.in-php-nolabel"; then echo "MUTATION-RED: in-php: no removal of the partial image by label -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-nokeep"; then no "in-php: mutant did not apply (nokeep)"; elif grep -q '^FAIL' "$work/cc.in-php-nokeep"; then ok "in-php: a finished cache image removed too -> RED (behaviour)"; else no "in-php: a finished cache image removed too stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-nokeep" && grep -q '^FAIL' "$work/cc.in-php-nokeep"; then echo "MUTATION-RED: in-php: a finished cache image removed too -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-rmitag"; then no "image: mutant did not apply (rmitag)"; elif grep -q '^FAIL' "$work/cc.image-rmitag"; then ok "image: an image removed by tag, not by id -> RED (behaviour)"; else no "image: an image removed by tag, not by id stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-rmitag" && grep -q '^FAIL' "$work/cc.image-rmitag"; then echo "MUTATION-RED: image: an image removed by tag, not by id -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-nolabel"; then no "image: mutant did not apply (nolabel)"; elif grep -q '^FAIL' "$work/cc.image-nolabel"; then ok "image: no removal of the partial image by label -> RED (behaviour)"; else no "image: no removal of the partial image by label stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-nolabel" && grep -q '^FAIL' "$work/cc.image-nolabel"; then echo "MUTATION-RED: image: no removal of the partial image by label -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-php-nosecond"; then no "in-php: mutant did not apply (nosecond)"; elif grep -q '^FAIL' "$work/cc.in-php-nosecond"; then ok "in-php: no immediate exit on a second signal -> RED (behaviour)"; else no "in-php: no immediate exit on a second signal stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-php-nosecond" && grep -q '^FAIL' "$work/cc.in-php-nosecond"; then echo "MUTATION-RED: in-php: no immediate exit on a second signal -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.image-nosecond"; then no "image: mutant did not apply (nosecond)"; elif grep -q '^FAIL' "$work/cc.image-nosecond"; then ok "image: no immediate exit on a second signal -> RED (behaviour)"; else no "image: no immediate exit on a second signal stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.image-nosecond" && grep -q '^FAIL' "$work/cc.image-nosecond"; then echo "MUTATION-RED: image: no immediate exit on a second signal -> RED (behaviour)"; fi
fi
case_ 'in-php: a cidfile under the mounted unit' container-cleanup 'not the private' 'gates/in-php.sh' '--cidfile "$cidd/cid" ' '--cidfile "$unit/cid" '
case_ 'in-php: a run without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' '--cidfile "$cidd/cid" ' ''
case_ 'in-php: a removal by name' container-cleanup 'only .docker rm -f' 'gates/in-php.sh' 'docker rm -f "$id"' 'docker rm -f "by-name"'
case_ 'in-php: no 64-hex validation' container-cleanup 'not validated' 'gates/in-php.sh' '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true'
case_ 'in-php: no exit trap' container-cleanup 'no trap on EXIT' 'gates/in-php.sh' 'trap cleanup EXIT' ':'
case_ 'in-php: rm -rf of something that is not its own mktemp path' container-cleanup 'own mktemp path' 'gates/in-php.sh' 'rm -rf "$cidd"' 'rm -rf "$unit"'
case_ 'image: a cidfile under the mounted unit' container-cleanup 'not the private' 'gates/image.sh' '--cidfile "$cidd/cid" ' '--cidfile "$unit/cid" '
case_ 'image: a run without --cidfile' container-cleanup 'has no --cidfile' 'gates/image.sh' '--cidfile "$cidd/cid" ' ''
case_ 'image: a removal by name' container-cleanup 'only .docker rm -f' 'gates/image.sh' 'docker rm -f "$id"' 'docker rm -f "by-name"'
case_ 'image: no 64-hex validation' container-cleanup 'not validated' 'gates/image.sh' '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true'
case_ 'image: no exit trap' container-cleanup 'no trap on EXIT' 'gates/image.sh' 'trap cleanup EXIT' ':'
case_ 'image: rm -rf of something that is not its own mktemp path' container-cleanup 'own mktemp path' 'gates/image.sh' 'rm -rf "$cidd"' 'rm -rf "$unit"'
case_ 'in-php: `docker container run` without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg docker container run --rm --init '
case_ 'in-php: a line continuation between docker and run without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg docker \
  run --rm --init '
case_ 'in-php: `podman run` without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg podman run --rm --init '
case_ 'in-php: a variable-held binary ("$DOCKER" run) without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg "$DOCKER" run --rm --init '
case_ 'in-php: docker compose run without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg docker compose run --init '
case_ 'in-php: docker-compose run without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg docker-compose run --init '
case_ 'in-php: docker create (the start comes after) without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg docker create --init '
case_ 'in-php: nerdctl run without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg nerdctl run --init '
case_ 'in-php: nerdctl container run without --cidfile' container-cleanup 'has no --cidfile' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg nerdctl container run --init '
case_ 'in-php: a compose run says it can never comply' container-cleanup 'can never comply' 'gates/in-php.sh' 'run_fg docker run --rm --init --cidfile "$cidd/cid" ' 'run_fg docker compose run --init '
case_ 'image: a `podman rm` by name' container-cleanup 'only .docker rm -f' 'gates/image.sh' 'docker rm -f "$id"' 'podman rm -f "by-name"'
case_ 'image: a `docker image prune`' container-cleanup 'prune' 'gates/image.sh' 'rm -rf "$cidd"' 'docker image prune -f; rm -rf "$cidd"'
echo "service-php-selftest: $((SECONDS - t0)) s"
echo "service-php-selftest: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
