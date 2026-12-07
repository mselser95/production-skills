#!/usr/bin/env bash
# service-php-selftest.sh: hermetic (bash + python3, no PHP, no docker, no network). Runs the SHIPPED wrapper over the
# real template (control) and over one mutation per case; each case asserts the mutation APPLIED (the file changed)
# and that the check went RED with the rule NAME and a fragment of the MESSAGE. Wrapper mutants (swallowed exit code,
# ignored directory argument) must be caught by the same end-to-end probe. Env: ONLY_RULE=<rule> runs the cases of one
# rule, NEUTER=<rule> neuters that rule inside the check (service-php-neuter.sh proves each rule is killed).
set -uo pipefail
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
  cp -p "$work/orig" "$u/$f"
}
# case_add <name> <rule> <message fragment> <new file> <content>
case_add() {
  local name="$1" rule="$2" frag="$3" f="$4"
  [ -z "${ONLY_RULE:-}" ] || [ "$ONLY_RULE" = "$rule" ] || return 0
  mkdir -p "$(dirname "$u/$f")"; printf '%s' "$5" >"$u/$f"
  local o; o="$(run)"
  if grep -E -q "^FAIL $rule: .*($frag)" <<<"$o"; then ok "$name -> RED ($rule)"; else no "$name stayed green or lacks '$rule: $frag': $(head -c 200 <<<"$o" | tr '\n' '|')"; fi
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

L=src/Core/Ledger.php
case_ "strict_types=0"              strict-types "switches strict_types off" src/Core/Amount.php 'strict_types=1' 'strict_types=0'
case_ "strict_types missing (test)" strict-types "tests/Unit/LedgerTest.php does not open" tests/Unit/LedgerTest.php 'declare(strict_types=1);' '// none'
case_ "core uses the shell"         zones "depends on App.Shell.Config" $L 'final readonly class Ledger' 'use App\Shell\Config;
final readonly class Ledger'
case_ "core fully qualified psr"    zones "Psr.Log" src/Core/InvalidInput.php 'extends \DomainException' 'extends \Psr\Log\NullLogger'
case_ "core group use"              zones "App.Shell.Config" $L 'final readonly class Ledger' 'use App\{Shell\Config, Core\Amount};
final readonly class Ledger'
case_ "core aliased import"         zones "App.Shell.Config" $L 'final readonly class Ledger' 'use App\Shell\Config as Cfg;
final readonly class Ledger'
case_ "core class name in a string" zones "loading by name" $L 'return new self(0, []);' "\$x = 'App\\Shell\\Config'; return new self(0, []);"
case_ "core calls getenv"           zones "getenv" $L 'return new self(0, []);' "getenv('X'); return new self(0, []);"
case_ "core uses a float"           zones "float" $L 'return new self(0, []);' 'return new self((int) 1.5, []);'
case_ "core calls a variable function" zones "dynamic, impure" $L 'return new self(0, []);' '$f = "time"; $f(); return new self(0, []);'
case_ "core reflection"             zones "Reflection" $L 'return new self(0, []);' 'new \ReflectionClass(self::class); return new self(0, []);'
case_ "orchestration uses the shell" zones "depends on App.Shell.MemoryEventLog" src/Orchestration/LedgerService.php 'final class LedgerService' 'use App\Shell\MemoryEventLog;
final class LedgerService'
case_ "namespace does not follow the path" zones "does not follow its path" src/Core/Kind.php 'namespace App\Core;' 'namespace App\Shell;'
case_add "a fourth zone"            zones "exactly the zones" src/Extra/Thing.php '<?php

declare(strict_types=1);

namespace App\Extra;

final class Thing {}
'
case_ "env read in Service"         config-one-place "found in" src/Shell/Service.php '$logger->info(' 'getenv("X"); $logger->info('
case_ "undocumented config key"     config-keys "README documents" README.md '`APP_REVISION`' '`APP_GHOST`'
case_ "stan level 8"                phpstan-level "must be max" phpstan.neon 'level: max' 'level: 8'
case_ "stan baseline"               phpstan "baseline" phpstan.neon '    treatPhpDocTypesAsCertain: false' '    treatPhpDocTypesAsCertain: false
    baseline: b.neon'
case_ "stan ignoreErrors"           phpstan "ignoreErrors" phpstan.neon '    treatPhpDocTypesAsCertain: false' '    treatPhpDocTypesAsCertain: false
    ignoreErrors:
        - "#x#"'
case_ "stan strict rules dropped"   phpstan "includes must be exactly" phpstan.neon '    - vendor/phpstan/phpstan-strict-rules/rules.neon
' ''
case_ "suppression comment"         suppressions "suppression comment" src/Core/Kind.php 'enum Kind' '// @phpstan-ignore-next-line
enum Kind'
case_ "suppression spelled PHPStan-Ignore" suppressions "suppression comment" src/Core/Kind.php 'enum Kind' '/* PHPStan-Ignore line */
enum Kind'
case_ "coverage ignore"             suppressions "suppression comment" src/Core/Kind.php 'enum Kind' '/** @codeCoverageIgnore */
enum Kind'
case_ "infection ignore"            suppressions "suppression comment" src/Core/Kind.php 'enum Kind' '// @infection-ignore-all
enum Kind'
case_ "error silencing operator"    suppressions "error silencing" src/Shell/Service.php '$logger->info(' '@file_get_contents("x"); $logger->info('
case_ "ini_set in code"             suppressions "ini_set" src/Shell/Service.php '$logger->info(' 'ini_set("display_errors", "1"); $logger->info('
green "suppression text inside a string literal" src/Core/Kind.php 'enum Kind' 'const X = "@phpstan-ignore"; enum Kind'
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
    git -C "$u" rm -q -f --cached vendor/tracked.php 2>/dev/null; rm -rf "${u:?}/vendor" "${u:?}/.git"
  fi
fi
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
fi

# the shipped wrapper, end to end: clean tree rc 0, broken tree rc 1 + a FAIL line; wrapper mutants must fail this probe
probe() { # <wrapper> -> 0 when it behaves
  local w="$1" r1 o2 r2
  bash "$w" "$u" >/dev/null 2>&1; r1=$?
  cp -p "$u/src/Core/Kind.php" "$work/k"; printf '\n// @phpstan-ignore-next-line\n' >>"$u/src/Core/Kind.php"
  o2="$(bash "$w" "$u" 2>&1)"; r2=$?; cp -p "$work/k" "$u/src/Core/Kind.php"
  [ $r1 -eq 0 ] && [ $r2 -eq 1 ] && grep -q "^FAIL suppressions" <<<"$o2"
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
echo "service-php-selftest: $((SECONDS - t0)) s"
echo "service-php-selftest: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
