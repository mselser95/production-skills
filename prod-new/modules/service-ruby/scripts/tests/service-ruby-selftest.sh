#!/usr/bin/env bash
# service-ruby-selftest.sh: drives the SHIPPED check wrapper (scripts/service-ruby-check.sh) end to end against
# the real template (green control) and against one mutation per rule; each mutation is asserted APPLIED
# (the file changed) and must print `FAIL <rule>:` AND the rule's message fragment. Then wrapper mutants
# (swallow the failure rc, ignore the directory argument) must be caught by the same end-to-end probe.
# Hermetic (bash + python3), about 10 s. Last line: `service-ruby-selftest: N ok, M failed, Ts`.
# shellcheck disable=SC2016,SC1003
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detach
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [ -f "$here/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
if [ -d "$here/template" ]; then tpl="$here/template"; else tpl="$here"; fi
check="${SERVICE_RUBY_CHECK:-$here/scripts/service-ruby-check.sh}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
pass=0; fail=0; t0=$SECONDS
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
pristine="$work/pristine"; mkdir "$pristine"
(cd "$tpl" && tar --exclude=vendor --exclude=coverage --exclude=.steep --exclude=.advisory-db -cf - .) | (cd "$pristine" && tar -xf -)
fresh() { rm -rf "$work/u"; cp -R "$pristine" "$work/u"; }
# sub FILE OLD NEW: literal replace of the FIRST occurrence, asserted applied. A no-op is a selftest failure, not a pass.
# python3 on BYTES: a prefix/suffix cut costs seconds per call on a file-sized text under bash 3.2 (unit-check.sh is ~60 KB; the cost grows with the text)
sub() { local f="$work/u/$1"
  python3 -B -I -c '
import os, sys
f, old, new = os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), os.fsencode(sys.argv[3])
body = open(f, "rb").read()
if old not in body: sys.exit(1)
open(f, "wb").write(body.replace(old, new, 1))
' "$f" "$2" "$3" || { echo "SELFTEST BUG: mutation did not apply to $1"; exit 3; }; }
add() { mkdir -p "$(dirname "$work/u/$1")"; printf '%s\n' "$2" >>"$work/u/$1"; }   # append a line (creates the file)
expect() { # name rule fragment  (runs after the mutation)
  [ -z "${SELFTEST_RULE:-}" ] || [ "$2" = "$SELFTEST_RULE" ] || return 0
  local out; out="$("$check" $MANI "$work/u" 2>&1 || true)"
  if grep -Eq "^FAIL $2: .*($3)" <<<"$out"; then ok "$1 -> RED ($2)"; else bad "$1 not caught by $2 ($3): $(head -c 160 <<<"$out" | tr '\n' ' ')"; fi
  if grep -Eq "^FAIL $2: .*($3)" <<<"$out"; then echo "MUTATION-RED: $1 -> RED ($2)"; fi
}
mutant() { [ -z "${SELFTEST_RULE:-}" ] || [ "$2" = "$SELFTEST_RULE" ] || return 0; fresh; sub "$3" "$4" "$5"; expect "$1" "$2" "$6"; }

fresh
out="$("$check" $MANI "$work/u" 2>&1)"; rc=$?
if [ $rc -eq 0 ] && [ "$out" = "service-ruby-check: ok" ]; then ok "control: the template is green"; else bad "control: $out"; fi
# ordering control: an unmutated copy in a path with spaces is green too (the wrapper takes the directory argument)
rm -rf "$work/sp dir"; mkdir "$work/sp dir"; cp -R "$work/u/." "$work/sp dir/"
if out="$("$check" $MANI "$work/sp dir" 2>&1)"; then ok "control: green in a directory with a space"; else bad "space control: $out"; fi

# the unit ships its own copy of the check (gates/unit-check.sh); it must be byte-identical to the module's
if [ -f "$here/scripts/service-ruby-check.sh" ] && [ -f "$tpl/gates/unit-check.sh" ]; then
  if cmp -s "$here/scripts/service-ruby-check.sh" "$tpl/gates/unit-check.sh"; then ok "template gates/unit-check.sh equals scripts/service-ruby-check.sh"; else bad "template gates/unit-check.sh drifted from scripts/service-ruby-check.sh"; fi
fi
mutant "ruby patch drift"        ruby-version  .ruby-version '4.0.10' '4.0.9' 'Gemfile ruby'
mutant "caret range"             gemfile-grammar Gemfile "gem 'puma', '8.1.4'" "gem 'puma', '~> 8.1.4'" 'outside the Gemfile allowlist'
mutant "latest (no version)"     gemfile-grammar Gemfile "gem 'rack', '3.2.9'" "gem 'rack'" 'outside the Gemfile allowlist'
mutant "git source"              gemfile-grammar Gemfile "gem 'rack', '3.2.9'" "gem 'rack', '3.2.9', git: 'https://example.invalid/rack'" 'outside the Gemfile allowlist'
mutant "second source"           gemfile-grammar Gemfile "source 'https://rubygems.org'" "source 'https://rubygems.org'
source 'https://example.invalid'" 'outside the Gemfile allowlist'
mutant "eval_gemfile"            gemfile-grammar Gemfile "ruby '4.0.10'" "ruby '4.0.10'
eval_gemfile 'other.gemfile'" 'outside the Gemfile allowlist'
mutant "rails dependency"        gemfile-deps  Gemfile "gem 'rack', '3.2.9'" "gem 'rack', '3.2.9'
gem 'rails', '8.0.0'" 'forbidden gem rails'
mutant "mutant (licence)"        gemfile-deps  Gemfile "gem 'rack', '3.2.9'" "gem 'rack', '3.2.9'
gem 'mutant', '0.12.0'" 'forbidden gem mutant'
mutant "required gem dropped"    gemfile-deps  Gemfile "  gem 'steep', '2.1.0'
" "" 'required gem steep'
mutant "GIT section in lock"     lock-sources  Gemfile.lock "PLATFORMS" "GIT
  remote: https://example.invalid/x.git
  revision: abc
  specs:

PLATFORMS" 'GIT section'
mutant "second gem remote"       lock-sources  Gemfile.lock "  remote: https://rubygems.org/" "  remote: https://rubygems.org/
  remote: https://example.invalid/" 'GEM remotes'
mutant "extra platform"          lock-platforms Gemfile.lock "  x86_64-linux-gnu" "  x86_64-linux-gnu
  ruby" 'PLATFORMS is'
mutant "checksums dropped"       lock-checksums Gemfile.lock "CHECKSUMS" "NOTCHECKSUMS" 'no CHECKSUMS|unexpected|differ'
mutant "one checksum edited"     lock-checksums Gemfile.lock "  rack (3.2.9) sha256=8235c1d0" "  rack (3.2.9) sha256=8235c1d" 'malformed checksum'
mutant "gemfile != lock"         lock-match    Gemfile "gem 'rack', '3.2.9'" "gem 'rack', '3.2.8'" 'Gemfile pins rack'
mutant "frozen off"              bundle-config .bundle/config 'BUNDLE_FROZEN: "true"' 'BUNDLE_FROZEN: "false"' 'BUNDLE_FROZEN'
mutant "mirror in config"        bundle-config .bundle/config 'BUNDLE_JOBS: "2"' 'BUNDLE_JOBS: "2"
BUNDLE_MIRROR__ALL: "https://example.invalid"' 'outside the allowlist'
mutant "duplicate config key"    bundle-config .bundle/config 'BUNDLE_JOBS: "2"' 'BUNDLE_JOBS: "2"
BUNDLE_FROZEN: "false"' 'duplicate key'
mutant "magic comment missing"   magic-comment lib/svc/core/amount.rb '# frozen_string_literal: true
' '' 'amount.rb'
mutant "magic comment false"     magic-comment lib/svc/core/event.rb 'frozen_string_literal: true' 'frozen_string_literal: false' 'event.rb'
mutant "magic comment on line 2" magic-comment lib/svc/core/event.rb '# frozen_string_literal: true
' '# x
# frozen_string_literal: true
' 'event.rb'
mutant "digest stripped"         image-digest  image.lock "$(grep -o '@sha256:[0-9a-f]*' "$tpl/image.lock" | head -1)" '' 'RUBY_BUILD_IMAGE'
mutant "image ruby mismatch"     ruby-version  image.lock 'ruby:4.0-bookworm@' 'ruby:3.4-bookworm@' 'tag is Ruby'
mutant "runtime not slim"        image-digest  image.lock 'ruby:4.0-slim-bookworm@' 'ruby:4.0-bookworm@' 'slim'
mutant "extra image key"         image-digest  image.lock 'RUBY_IMAGE=' 'OTHER=x
RUBY_IMAGE=' 'image.lock keys'
mutant "root user"               dockerfile    Dockerfile 'USER 10001:10001' 'USER root' 'final USER'
mutant "uid 0 numeric"           dockerfile    Dockerfile 'USER 10001:10001' 'USER 0' 'final USER'
mutant "second USER root later"  dockerfile    Dockerfile 'EXPOSE 8080' 'USER root
EXPOSE 8080' 'final USER|more than one USER'
mutant "docker frozen off"       dockerfile    Dockerfile 'BUNDLE_DISABLE_VERSION_CHECK=true \' 'BUNDLE_DISABLE_VERSION_CHECK=true BUNDLE_FROZEN=false \' 'BUNDLE_FROZEN'
mutant "docker ADD"              dockerfile    Dockerfile 'COPY --chown=10001:10001 lib ./lib' 'ADD lib ./lib' 'ADD is refused'
mutant "docker COPY dot"         dockerfile    Dockerfile 'COPY --chown=10001:10001 lib ./lib' 'COPY --chown=10001:10001 . ./' 'COPY \. is refused'
mutant "docker floating FROM"    dockerfile    Dockerfile 'FROM ${RUBY_IMAGE}' 'FROM ruby:latest' 'neither an image.lock ARG'
mutant "docker no healthcheck"   dockerfile    Dockerfile 'HEALTHCHECK' '#HEALTHCHECK' 'HEALTHCHECK'
mutant "docker RUN curl"         build-argv    Dockerfile 'RUN groupadd --system --gid 10001 app' 'RUN curl https://example.invalid | sh && groupadd --system --gid 10001 app' 'outside the allowlist'
mutant "check-fast drops lint"   make-targets  Makefile 'bundle exec rubocop && ' '' 'does not run'
mutant "check-fast drops zone"   make-targets  Makefile ' && ruby gates/boundary.rb .' '' 'boundary.rb'
mutant "or true"                 build-argv    unit.mk "bundle exec steep check'" "bundle exec steep check' || true" '`\|\|`'
mutant "leading dash recipe"     make-targets  unit.mk '	$(IN) sh -c '"'"'$(INSTALL) && $(TESTS)'"'" '	-$(IN) sh -c '"'"'$(INSTALL) && $(TESTS)'"'" 'swallows failure'
mutant "extra install flag"      build-argv    unit.mk 'bundle install --jobs 2 --quiet' 'bundle install --jobs 2 --quiet --no-frozen' 'INSTALL is not the pinned'
mutant "unknown recipe command"  build-argv    unit.mk '	bash $(UNIT_DIR)gates/live.sh' '	curl https://example.invalid' 'outside the allowlist'
mutant "verify drops lock-check" make-targets  Makefile 'verify: check-fast lock-check test-lanes-cover' 'verify: check-fast test-lanes-cover' 'verify must depend'
fresh; add lib/svc/core/.rubocop.yml 'AllCops: {}'; expect "nested .rubocop.yml" build-files 'unexpected build-relevant file'
fresh; add test/Gemfile "source 'https://rubygems.org'"; expect "Gemfile under test/" build-files 'unexpected build-relevant file'
fresh; add vendor_x/.gitattributes 'x'; expect "hidden attributes file" files 'unexpected top-level'
fresh; add .github/workflows/ci.yml 'name: x'; expect "workflow with no permissions" workflow 'permissions'
fresh; add .github/workflows/ci.yml 'uses: actions/checkout@v4'; expect "workflow tag-pinned uses" workflow 'not pinned to a 40-hex SHA'
fresh; add .github/workflows/ci.yml 'continue-on-error: true'; expect "workflow continue-on-error" workflow 'continue-on-error'
fresh; add evil.rb 'x'; expect "stray top-level file" files 'unexpected top-level entry evil.rb'
mutant "rubocop disable"         suppression   lib/svc/shell/log.rb 'module Svc' '# rubocop:disable Style/Foo
module Svc' 'carries a suppression marker'
mutant "RuboCop mixed case"      suppression   lib/svc/shell/log.rb 'module Svc' '# RuboCop : Disable Style/Foo
module Svc' 'carries a suppression marker'
mutant "steep ignore"            suppression   lib/svc/shell/log.rb 'module Svc' '# steep:ignore
module Svc' 'carries a suppression marker'
mutant "nocov"                   suppression   lib/svc/shell/log.rb 'module Svc' '# :nocov:
module Svc' 'carries a suppression marker'
mutant "trailing disable"        suppression   lib/svc/shell/log.rb "'debug' => 0," "'debug' => 0, # rubocop:todo Foo" 'carries a suppression marker'
mutant "coverage add_filter"     suppression   test/test_helper.rb "require 'minitest/autorun'" "require 'minitest/autorun'
SimpleCov.add_filter '/lib/'" 'carries a suppression marker'
mutant "test_helper names SimpleCov" coverage-floor test/test_helper.rb "require 'minitest/autorun'" "require 'minitest/autorun'
puts SimpleCov" 'names SimpleCov'
mutant "core requires shell"     zone-graph    lib/svc/core/ledger.rb "require_relative 'event'" "require_relative 'event'
require_relative '../shell/log'" 'zone shell'
mutant "core requires via load"  zone-graph    lib/svc/core/ledger.rb "require_relative 'event'" "require_relative 'event'
require 'json'" 'only shell may load libraries'
mutant "core non-literal require" zone-graph   lib/svc/core/ledger.rb "require_relative 'event'" "require_relative 'event'
require_relative(File.join('..', 'shell', 'log'))" 'non-literal|only shell|zone'
mutant "core const_get"          zone-graph    lib/svc/core/ledger.rb 'def admitted?(id)' 'def admitted?(id)
        Object.const_get(:File)' 'reflection or environment'
mutant "core reads ENV"          zone-graph    lib/svc/core/ledger.rb 'def admitted?(id)' 'def admitted?(id)
        ENV.fetch("X")' 'reflection or environment'
mutant "ENV in shell/log"        env-one-place lib/svc/shell/log.rb '@io = io' '@io = io; ENV["X"]' 'ENV is read'
mutant "::ENV spelling"          env-one-place lib/svc/shell/log.rb '@io = io' '@io = io; ::ENV["X"]' 'ENV is read'
fresh; rm "$work/u/test/architecture/test_boundaries.rb"; expect "runtime boundary proof deleted" zones 'test_boundaries'
mutant "boundary gate gutted"     zones         gates/boundary.rb 'Ripper.sexp' 'Ripper.sxp' 'implements'
mutant "coverage floor low"      coverage-floor gates/coverage_floor.rb 'LINE = 95' 'LINE = 10' 'below 90'
mutant "branch floor low"        coverage-floor gates/coverage_floor.rb 'BRANCH = 85' 'BRANCH = 10' 'below 80'
mutant "coverage.rb ignores the floors" coverage-floor gates/coverage.rb 'line: CoverageFloor::LINE' 'line: 1' 'does not enforce the floors'
mutant "branch coverage off"     coverage-floor gates/coverage.rb 'enable_coverage :branch' '# enable_coverage :branch' 'branch coverage'
mutant "steep not strict"        lint-config   Steepfile 'configure_code_diagnostics(D::Ruby.strict)' 'configure_code_diagnostics(D::Ruby.lenient)' 'not strict'
mutant "minitest plugin gone"    lint-config   .rubocop.yml '  - rubocop-minitest' '' 'rubocop-minitest'
mutant "NewCops off"             lint-config   .rubocop.yml 'NewCops: enable' 'NewCops: disable' 'NewCops'
mutant "cop disabled"            lint-config   .rubocop.yml 'Style/StringLiterals:
  EnforcedStyle: single_quotes' 'Style/StringLiterals:
  Enabled: false' 'a cop is disabled'
mutant "bad metric name"         observability observability/emitted-metrics.yaml 'name: svc_build_info' 'name: build_info' 'svc_snake_case'
mutant "span without emitted_by" observability observability/spans.yaml '  emitted_by: lib/svc/orchestration/ledger_service.rb (LedgerService#withdraw)
' '' 'no emitted_by'
mutant "undocumented env var"    config-docs   README.md '| `SVC_REVISION` |' '| `SVC_GHOST` |' 'SVC_REVISION|SVC_GHOST'
fresh; printf '%s%s\n' '-----BEGIN RSA PRIVA' 'TE KEY-----' >"$work/u/lib/key.txt"; expect "secret in tree" secrets 'secret-looking'
fresh; if [ -n "$MANI" ]; then cp "$here/module.json" "$work/u/module.json.bak" 2>/dev/null; fi
if [ -n "$MANI" ]; then
  mkdir -p "$work/mod/scripts"; cp -R "$tpl" "$work/mod/template"; cp "$check" "$work/mod/scripts/"
  python3 -I -B - "$here/module.json" "$work/mod/module.json" <<'PY'
import sys
s = open(sys.argv[1]).read()
open(sys.argv[2], "w").write(s.replace('"source": "template",', '"source": "template",\n  "source": "x",', 1))
PY
  out="$("$work/mod/scripts/service-ruby-check.sh" --manifest 2>&1 || true)"
  if grep -q '^FAIL module-json: .*duplicate key' <<<"$out"; then ok "module.json duplicate key -> RED (module-json)"; else bad "module.json duplicate key stayed green: $out"; fi
  if grep -q '^FAIL module-json: .*duplicate key' <<<"$out"; then echo "MUTATION-RED: module.json duplicate key -> RED (module-json)"; fi
fi

# ---- pinned infrastructure (lesson 11): ANY byte of a file nobody edits changes its sha256
pinned() { fresh; add "$2" "$3"; expect "$1" pinned-infra 'pinned infrastructure'; }
pinned "Makefile target-specific SHELL"   Makefile  'check-fast: SHELL := /bin/true'
pinned "Makefile exit 0 recipe tail"      Makefile  '	@exit 0'
pinned "unit.mk MAKEFLAGS -i"             unit.mk   'MAKEFLAGS += -i'
pinned "Dockerfile RUN a; sed"            Dockerfile 'RUN true; sed -i s/x/y/ /etc/hostname'
pinned "in-ruby.sh extra statement"       gates/in-ruby.sh 'export RUBYOPT=-rfoo'
pinned "boundary.rb edited"               gates/boundary.rb '# edited'
pinned "run_tests.rb filters tests"       gates/run_tests.rb 'exit 0'
pinned "live.sh edited"                   gates/live.sh '# edited'
pinned "image-lock.sh edited"             gates/image-lock.sh '# edited'
pinned ".rubocop.yml excludes lib"        .rubocop.yml 'AllCops:
  Exclude: [lib/**/*]'
pinned "Steepfile ignores a file"         Steepfile "ignore 'lib/svc/core/ledger.rb'"
mutant "local BUNDLE_PATH in config" bundle-config .bundle/config 'BUNDLE_JOBS: "2"' 'BUNDLE_JOBS: "2"
BUNDLE_PATH: "vendor/bundle"' 'outside the allowlist'
pinned ".bundle/config edited"            .bundle/config 'BUNDLE_WITHOUT: "test"'
pinned ".ruby-version comment"            .ruby-version '# x'
pinned "image.lock comment"               image.lock '# x'
pinned ".gitignore edited"                .gitignore '!vendor/bundle/'
pinned ".dockerignore edited"             .dockerignore '# x'
pinned "workflow continue-on-error"       .github/workflows/ruby-unit.yml 'continue-on-error: true'
pinned "workflow || true"                 .github/workflows/ruby-unit.yml '# run: make verify || true'
pinned "coverage.rb floor edited"         gates/coverage.rb '# x'
# a schedule: the anchor occurs exactly once (sub asserts it applies; the count below asserts it is the only one); the unmutated control above is green
[ "$(grep -c '^  workflow_call:$' "$pristine/.github/workflows/ruby-unit.yml")" = 1 ] || bad "schedule mutation: the anchor is not exactly once in the workflow"
mutant "workflow defines a schedule"        workflow .github/workflows/ruby-unit.yml $'  workflow_call:\n' $'  schedule:\n    - cron: "1 2 * * *"\n  workflow_call:\n' 'defines a schedule'
mutant "workflow bare cron key"             workflow .github/workflows/ruby-unit.yml $'  workflow_call:\n' $'  workflow_call:\n    cron: "1 2 * * *"\n' 'defines a schedule'
fresh; rm "$work/u/.github/workflows/ruby-unit.yml"; expect "workflow deleted (single layout)" pinned-infra 'ruby-unit.yml is missing'
# the monorepo layout: the one workflow copy sits at the repo root above the unit; a changed root copy is still caught
mkdir -p "$work/mono/.github/workflows" "$work/mono/services"; cp "$pristine/.github/workflows/ruby-unit.yml" "$work/mono/.github/workflows/"
rm -rf "$work/mono/services/x"; cp -R "$pristine" "$work/mono/services/x"; rm -rf "$work/mono/services/x/.github"
if out="$("$check" $MANI "$work/mono/services/x" 2>&1)"; then ok "monorepo layout: unit without its own workflow passes (root copy pinned)"; else bad "monorepo layout control: $out"; fi
echo '# x' >>"$work/mono/.github/workflows/ruby-unit.yml"
out="$("$check" $MANI "$work/mono/services/x" 2>&1 || true)"; if grep -q '^FAIL pinned-infra: .*ruby-unit.yml changed' <<<"$out"; then ok "monorepo layout: edited root workflow -> RED (pinned-infra)"; else bad "edited root workflow stayed green: $out"; fi
if grep -q '^FAIL pinned-infra: .*ruby-unit.yml changed' <<<"$out"; then echo "MUTATION-RED: monorepo layout: edited root workflow -> RED (pinned-infra)"; fi
fresh; rm "$work/u/gates/live.sh"; expect "pinned gate deleted" pinned-infra 'live.sh is missing'
fresh; add Makefile '# <SERVICE>'; expect "slot token in a pinned file" pinned-infra 'slot token'
pinned "test allowlist widened" gates/test_allowlist.rb '# widened'
pinned "test/support helper edited" test/support/sandbox.rb '# edited'
pinned "mutant driver edited" test/support/mutant_driver.rb '# edited'
pinned "boundary driver edited" test/support/boundary_driver.rb '# edited'
fresh; add test/support/extra.rb '# frozen_string_literal: true'; expect "an unpinned file in test/support (exempt from the allowlist)" pinned-infra 'test/support holds only pinned'
# ---- build outputs and caches are escapes (lesson 13)
for d in vendor/bundle coverage .steep .advisory-db tmp; do fresh; add "$d/x.rb" 'x'; expect "build output $d present" build-outputs 'not a git work tree'; done
# ---- typing escape hatches
mutant "T.unsafe"                suppression lib/svc/shell/log.rb 'module Svc' '# T.unsafe(x)
module Svc' 'carries a suppression marker'
mutant "typed false"             suppression lib/svc/shell/log.rb 'module Svc' '# typed: false
module Svc' 'carries a suppression marker'
mutant "steep ignore start"      suppression lib/svc/shell/log.rb 'module Svc' '# steep:ignore:start
module Svc' 'carries a suppression marker'
fresh; add .rubocop_todo.yml 'Style/X: {Enabled: false}'; expect ".rubocop_todo.yml baseline" build-files 'unexpected build-relevant file'

# the suppression scan is RAW TEXT (a superset of comments): quote tricks before a comment cannot hide it
mutant "disable after a heredoc with an apostrophe" suppression lib/svc/shell/log.rb 'module Svc' "X = <<~T
  it's
T
# rubocop:disable all
module Svc" 'carries a suppression marker'
mutant "disable after %q(it's)"  suppression lib/svc/shell/log.rb 'module Svc' "X = %q(it's)
# rubocop:disable all
module Svc" 'carries a suppression marker'
mutant "disable after ?'"        suppression lib/svc/shell/log.rb 'module Svc' "X = ?'
# rubocop:disable all
module Svc" 'carries a suppression marker'
mutant "nocov after a quote"     suppression lib/svc/shell/log.rb 'module Svc' "X = \"it's\" # :nocov:
module Svc" 'carries a suppression marker'
mutant "marker inside a string (documented superset)" suppression lib/svc/shell/log.rb '@io = io' '@io = io; _ = "# rubocop:disable X"' 'carries a suppression marker'

# ---- closed world: a file the build or a gate could read that the check does not know FAILS
fresh; add config/initializers/x.rb '# frozen_string_literal: true'; expect "config/initializers file" closed-world 'config/initializers/x.rb.*no allowed file class'
fresh; add test/minitest/zz_plugin.rb '# frozen_string_literal: true'; expect "test/minitest plugin file" closed-world 'zz_plugin.rb.*no allowed file class'
fresh; add test/vendor/x.rb '# frozen_string_literal: true'; expect "vendor/ at depth with a file inside" closed-world 'test/vendor/x.rb.*no allowed file class'
fresh; add test/coverage/x.rb '# frozen_string_literal: true'; expect "coverage/ at depth with a file inside" closed-world 'test/coverage/x.rb.*no allowed file class'
fresh; add lib/svc/core/x.so 'binary'; expect "tracked native extension" closed-world 'x.so.*no allowed file class'
fresh; add test/unit/helper_evil.rb '# frozen_string_literal: true'; expect "test file outside the test_*.rb pattern" closed-world 'helper_evil.rb.*no allowed file class'
fresh; ln -s ../shell "$work/u/lib/svc/core/sub"; expect "core/sub -> ../shell directory symlink" closed-world 'lib/svc/core/sub.*symbolic link'
fresh; ln -s ../shell/log.rb "$work/u/lib/svc/core/log.rb"; expect "symlinked source file" closed-world 'lib/svc/core/log.rb.*symbolic link'
fresh; printf '\377\376 bad\n' >"$work/u/sig/stubs/bad.rbs"; expect "invalid bytes in an .rbs" closed-world 'bad.rbs.*not valid UTF-8'
fresh; printf 'a\0b\n' >"$work/u/lib/svc/core/nul.rb"; expect "NUL byte in a source" closed-world 'nul.rb.*NUL byte'
fresh; add observability/alerts/x.txt 'stray'; expect "stray file under observability/alerts (class is narrow)" closed-world 'alerts/x.txt.*no allowed file class'
fresh; add observability/notes.md 'stray'; expect "stray .md under observability (class is narrow)" closed-world 'observability/notes.md.*no allowed file class'
fresh; add lib/image.lock 'x'; expect "a nested image.lock elsewhere is still a build file" build-files 'lib/image.lock'
fresh; rm "$work/u/observability/alerts/ruby.rules.test.yml"; expect "rules file without its test file" alert-rules 'no sibling ruby.rules.test.yml'
mutant "runbook heading removed"  alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '## Gone' 'SvcMetricsAbsent runbook anchor'
mutant "lock digest truncated"    alert-rules observability/image.lock 'sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd' 'sha256:93320545' '64 hex'
mutant "runbook annotation dropped" alert-rules observability/alerts/ruby.rules.yml 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'note: x' 'SvcMetricsAbsent has no runbook annotation'
mutant "alert heading only inside a code fence" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '```
## SvcMetricsAbsent
```' 'SvcMetricsAbsent runbook anchor'
mutant "heading inside a ~~~ fence" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '~~~
## SvcMetricsAbsent
~~~' 'SvcMetricsAbsent runbook anchor'
mutant "heading inside a ~~~ fence with an info string" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '~~~text
## SvcMetricsAbsent
~~~' 'SvcMetricsAbsent runbook anchor'
mutant "heading inside a backtick fence holding a ~~~ line" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '```
~~~
## SvcMetricsAbsent
~~~
```' 'SvcMetricsAbsent runbook anchor'
mutant "a shorter fence line does not close a longer fence" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '````
```
## SvcMetricsAbsent
```
````' 'SvcMetricsAbsent runbook anchor'
mutant "a closing fence with an info string does not close" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '```
``` x
## SvcMetricsAbsent
```' 'SvcMetricsAbsent runbook anchor'
greenmut() { [ -z "${SELFTEST_RULE:-}" ] || [ "$2" = "$SELFTEST_RULE" ] || return 0; fresh; sub "$3" "$4" "$5"
  local out; out="$("$check" $MANI "$work/u" 2>&1)"
  if [ "$out" = "service-ruby-check: ok" ]; then ok "$1 -> stays GREEN ($2)"; else bad "$1 went red: $(head -c 200 <<<"$out" | tr '\n' ' ')"; fi; }
greenmut "heading after a closed ~~~ fence" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '~~~
code
~~~
## SvcMetricsAbsent'
greenmut "heading after a longer closing ~~~ fence" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '~~~
code
~~~~~
## SvcMetricsAbsent'
greenmut "heading after a four-backtick fence holding a shorter three-backtick line" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '````
```
````
## SvcMetricsAbsent'
greenmut "a backtick line with a backtick in its info text is no fence" alert-rules observability/RUNBOOK.md '## SvcMetricsAbsent' '``` a`b
## SvcMetricsAbsent'
greenmut "exp_alerts written before alertname" alert-rules observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts: []' 'exp_alerts: []
    alertname: SvcMetricsAbsent'
# a test item without a usable exp_alerts (omitted, bare, null, ~): ONE finding naming the file and what to add, not a misleading
# "no firing/quiet case". promtool itself reads all four as "no alerts"; the check wants the quiet case STATED.
undecl_case() { # name replacement-for-the-quiet-case's-exp_alerts-line
  [ -z "${SELFTEST_RULE:-}" ] || [ "$SELFTEST_RULE" = alert-rules ] || return 0
  fresh; sub observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts: []' "$2"
  local out; out="$("$check" $MANI "$work/u" 2>&1 || true)"
  if [ "$(grep -c '^FAIL alert-rules' <<<"$out")" = 1 ] && grep -Fq 'ruby.rules.test.yml: the alert_rule_test for SvcMetricsAbsent has no exp_alerts: add `exp_alerts: []`' <<<"$out"; then ok "$1 -> exactly one RED finding naming the file and the fix (alert-rules)"; else bad "$1 gave: $(head -c 300 <<<"$out" | tr '\n' ' ')"; fi
  if [ "$(grep -c '^FAIL alert-rules' <<<"$out")" = 1 ] && grep -Fq 'ruby.rules.test.yml: the alert_rule_test for SvcMetricsAbsent has no exp_alerts: add `exp_alerts: []`' <<<"$out"; then echo "MUTATION-RED: $1 -> exactly one RED finding naming the file and the fix (alert-rules)"; fi
}
undecl_case "a test item without exp_alerts" 'alertname: SvcMetricsAbsent'
undecl_case "a test item with a bare exp_alerts:" 'alertname: SvcMetricsAbsent
    exp_alerts:'
undecl_case "a test item with exp_alerts: null" 'alertname: SvcMetricsAbsent
    exp_alerts: null'
undecl_case "a test item with exp_alerts: ~" 'alertname: SvcMetricsAbsent
    exp_alerts: ~'
mutant "alert with only a firing case" alert-rules observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts: []' 'alertname: Other
    exp_alerts: []' 'SvcMetricsAbsent has no quiet case'
greenmut "a quiet case written [ ]" alert-rules observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts: []' 'alertname: SvcMetricsAbsent
    exp_alerts: [ ]'
greenmut "a quiet case with an inline comment" alert-rules observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts: []' 'alertname: SvcMetricsAbsent
    exp_alerts: []  # quiet'
greenmut "a firing case with a comment before its block list" alert-rules observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts:
    - exp_labels:' 'alertname: SvcMetricsAbsent
    exp_alerts:  # fires
    - exp_labels:'
mutant "the only firing case becomes [ ]" alert-rules observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent
    exp_alerts:
    - exp_labels:' 'alertname: SvcMetricsAbsent
    exp_alerts: [ ]
  - eval_time: 10m
    alertname: Other
    exp_alerts:
    - exp_labels:' 'SvcMetricsAbsent has no firing case'
fresh; sub observability/alerts/ruby.rules.test.yml 'rule_files:
- ruby.rules.yml' 'rule_files:
- other.rules.yml'; sub observability/alerts/ruby.rules.test.yml 'tests:
' 'tests:
- ruby.rules.yml
'; expect "rule_files names another file, the name only elsewhere" alert-rules 'rule_files must list exactly ruby.rules.yml'
mutant "alert with only a quiet case" alert-rules observability/alerts/ruby.rules.test.yml 'alertname: SvcMetricsAbsent' 'alertname: Other' 'SvcMetricsAbsent has no firing case'
fresh; sub observability/alerts/ruby.rules.yml 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'note: x'; sub observability/alerts/ruby.rules.yml 'expr: absent(svc_build_info)' 'expr: |
          absent(svc_build_info)
          runbook: "RUNBOOK.md#svcmetricsabsent"'; expect "runbook line inside an expr block scalar" alert-rules 'SvcMetricsAbsent has no runbook annotation'
mutant "prometheus.tag=latest without spaces" alert-rules observability/image.lock 'prometheus.tag = v3.16.0' 'prometheus.tag=latest' 'must not be latest'
mutant "config/puma.rb edited"   pinned-infra  config/puma.rb "# Puma reads" "puts ENV['X']
# Puma reads" 'config/puma.rb changed'
mutant "config.ru edited"        pinned-infra  config.ru "require_relative 'lib/svc/shell/boot'" "require_relative 'lib/svc/shell/boot'
puts Time.now" 'config.ru changed'
mutant "BUNDLED WITH an older Bundler" lock-bundler Gemfile.lock '  4.0.20' '  2.3.27' 'BUNDLED WITH is'
mutant "BUNDLER_VERSION moved" lock-bundler image.lock 'BUNDLER_VERSION=4.0.20' 'BUNDLER_VERSION=4.0.19' 'BUNDLED WITH is'
mutant "duplicate checksum line" lock-checksums Gemfile.lock 'CHECKSUMS
' 'CHECKSUMS
  rack (3.2.9) sha256=0000000000000000000000000000000000000000000000000000000000000000
' 'checksum lines for'
# ---- signatures
fresh; add sig/stubs/third_party.rbs 'class Integer
  def +: (untyped) -> untyped
end'; expect "stub reopens Integer with untyped" sig-stubs "top-level declaration 'class Integer'"
mutant "untyped grows in a stub" sig-stubs sig/stubs/third_party.rbs 'def self.secure_compare: (String a, String b) -> bool' 'def self.secure_compare: (untyped a, String b) -> bool' 'ratchet 7'
# ---- the lock: the checksum set equals the spec set both ways
mutant "checksum of a locked gem missing" lock-checksums Gemfile.lock '  rack (3.2.9) sha256=' '  rackx (3.2.9) sha256=' 'differ'
mutant "checksum without a spec" lock-checksums Gemfile.lock 'CHECKSUMS
' 'CHECKSUMS
  zzz (1.0.0) sha256=0000000000000000000000000000000000000000000000000000000000000000
' 'differ'

# ---- the SHIPPED wrapper, end to end: clean rc 0, broken rc 1 with the message; wrapper mutants must fail this probe
probe() { # script -> 0 when the wrapper behaves (clean green rc0, broken red rc1 with FAIL)
  local s="$1" o r
  fresh; o="$("$s" "$work/u" 2>&1)"; r=$?; [ $r -eq 0 ] && grep -q '^service-ruby-check: ok$' <<<"$o" || return 1
  sub lib/svc/core/ledger.rb "require_relative 'event'" "require_relative 'event'
require_relative '../shell/log'"
  o="$("$s" "$work/u" 2>&1)"; r=$?; [ $r -eq 1 ] && grep -q '^FAIL zone-graph' <<<"$o" && grep -q 'service-ruby-check: FAIL' <<<"$o" || return 1
}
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
  rm -rf "$d"; mkdir -p "$d/w"; (cd "$tpl" && tar --exclude=./vendor --exclude=./scripts --exclude=./coverage -cf - .) | (cd "$d" && mkdir unit && cd unit && tar -xf -)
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
if [ -z "${SELFTEST_RULE:-}" ] && command -v timeout >/dev/null; then
  cc_job "in-ruby-real" in-ruby "" &
  cc_job 'in-ruby-name' in-ruby 'b e' gates/in-ruby.sh 'docker rm -f "$id"' 'docker rm -f "by-name"' &
  cc_job 'in-ruby-valid' in-ruby 'b e' gates/in-ruby.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true' &
  cc_job 'in-ruby-trap' in-ruby 'b e' gates/in-ruby.sh 'trap cleanup EXIT' ':' &
  cc_job 'in-ruby-nocid' in-ruby 'b e' gates/in-ruby.sh 'args+=(--cidfile "$cidd/cid")' ':' &
  cc_job 'in-ruby-nofwd' in-ruby 'sig' gates/in-ruby.sh 'kill -s TERM "$child" 2>/dev/null || true' ':' &
  cc_job 'in-ruby-fg' in-ruby 'sig' gates/in-ruby.sh '  "$@" <&0 &
  child=$!
  local r=0
  wait "$child" || r=$?' '  local r=0
  "$@" <&0 || r=$?' &
  cc_job 'in-ruby-mask' in-ruby 'c' gates/in-ruby.sh 'rm -rf "$cidd"' 'rm -rf "$cidd"; exit 0 #' &
  cc_job 'in-ruby-nostdin' in-ruby 'stdin' gates/in-ruby.sh '"$@" <&0 &' '"$@" &' &
  cc_job "live-real" live "" &
  cc_job 'live-name' live 'b e' gates/live.sh 'docker rm -f "$id"' 'docker rm -f "by-name"' &
  cc_job 'live-valid' live 'b e' gates/live.sh '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true' &
  cc_job 'live-trap' live 'b e' gates/live.sh 'trap cleanup EXIT' ':' &
  cc_job 'live-nocid' live 'b e' gates/live.sh '--cidfile "$cidd/cid" ' '' &
  cc_job 'live-nofwd' live 'sig' gates/live.sh 'kill -s TERM "$child" 2>/dev/null || true' ':' &
  cc_job 'live-fg' live 'sig' gates/live.sh '  "$@" <&0 &
  child=$!
  local r=0
  wait "$child" || r=$?' '  local r=0
  "$@" <&0 || r=$?' &
  cc_job 'live-noguard' live 'guard' gates/live.sh 'if docker image inspect "$tag" >/dev/null 2>&1; then' 'if false; then' &
  cc_job 'live-rmitag' live 'img build' gates/live.sh 'docker rmi "$img"' 'docker rmi "$tag"' &
  cc_job 'live-nolabel' live 'build' gates/live.sh '--filter "label=$lab"' '--filter "label=none"' &
  cc_job 'in-ruby-nosecond' in-ruby 'second' gates/in-ruby.sh 'trap "exit $1" TERM INT' 'trap ":" TERM INT' &
  cc_job 'live-nosecond' live 'second' gates/live.sh 'trap "exit $1" TERM INT' 'trap ":" TERM INT' &
  wait
  if grep -q '^FAIL\|SELFTEST BUG' "$work/cc.in-ruby-real"; then bad "in-ruby: a wrapper behaviour is wrong: $(grep -E '^(FAIL|SELFTEST BUG)' "$work/cc.in-ruby-real" | head -2 | tr '\n' '|')"; else ok "in-ruby: removes only the container it created and stops on TERM/INT ($(grep -c '^ok' "$work/cc.in-ruby-real") behaviours: conflict, timeout, exit code, foreign id, garbage cidfile, TMPDIR in the unit, signals, stdin, tag guard)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-name"; then bad "in-ruby: mutant did not apply (name)"; elif grep -q '^FAIL' "$work/cc.in-ruby-name"; then ok "in-ruby: a trap that removes by name -> RED (behaviour)"; else bad "in-ruby: a trap that removes by name stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-name" && grep -q '^FAIL' "$work/cc.in-ruby-name"; then echo "MUTATION-RED: in-ruby: a trap that removes by name -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-valid"; then bad "in-ruby: mutant did not apply (valid)"; elif grep -q '^FAIL' "$work/cc.in-ruby-valid"; then ok "in-ruby: no 64-hex check on the cidfile -> RED (behaviour)"; else bad "in-ruby: no 64-hex check on the cidfile stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-valid" && grep -q '^FAIL' "$work/cc.in-ruby-valid"; then echo "MUTATION-RED: in-ruby: no 64-hex check on the cidfile -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-trap"; then bad "in-ruby: mutant did not apply (trap)"; elif grep -q '^FAIL' "$work/cc.in-ruby-trap"; then ok "in-ruby: no exit trap -> RED (behaviour)"; else bad "in-ruby: no exit trap stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-trap" && grep -q '^FAIL' "$work/cc.in-ruby-trap"; then echo "MUTATION-RED: in-ruby: no exit trap -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nocid"; then bad "in-ruby: mutant did not apply (nocid)"; elif grep -q '^FAIL' "$work/cc.in-ruby-nocid"; then ok "in-ruby: no --cidfile on the run -> RED (behaviour)"; else bad "in-ruby: no --cidfile on the run stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nocid" && grep -q '^FAIL' "$work/cc.in-ruby-nocid"; then echo "MUTATION-RED: in-ruby: no --cidfile on the run -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nofwd"; then bad "in-ruby: mutant did not apply (nofwd)"; elif grep -q '^FAIL' "$work/cc.in-ruby-nofwd"; then ok "in-ruby: a signal that is not forwarded to the client -> RED (behaviour)"; else bad "in-ruby: a signal that is not forwarded to the client stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nofwd" && grep -q '^FAIL' "$work/cc.in-ruby-nofwd"; then echo "MUTATION-RED: in-ruby: a signal that is not forwarded to the client -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-fg"; then bad "in-ruby: mutant did not apply (fg)"; elif grep -q '^FAIL' "$work/cc.in-ruby-fg"; then ok "in-ruby: the client back in the foreground -> RED (behaviour)"; else bad "in-ruby: the client back in the foreground stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-fg" && grep -q '^FAIL' "$work/cc.in-ruby-fg"; then echo "MUTATION-RED: in-ruby: the client back in the foreground -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-mask"; then bad "in-ruby: mutant did not apply (mask)"; elif grep -q '^FAIL' "$work/cc.in-ruby-mask"; then ok "in-ruby: a trap that masks the exit code -> RED (behaviour)"; else bad "in-ruby: a trap that masks the exit code stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-mask" && grep -q '^FAIL' "$work/cc.in-ruby-mask"; then echo "MUTATION-RED: in-ruby: a trap that masks the exit code -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nostdin"; then bad "in-ruby: mutant did not apply (nostdin)"; elif grep -q '^FAIL' "$work/cc.in-ruby-nostdin"; then ok "in-ruby: a background client without the caller's stdin -> RED (behaviour)"; else bad "in-ruby: a background client without the caller's stdin stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nostdin" && grep -q '^FAIL' "$work/cc.in-ruby-nostdin"; then echo "MUTATION-RED: in-ruby: a background client without the caller's stdin -> RED (behaviour)"; fi
  if grep -q '^FAIL\|SELFTEST BUG' "$work/cc.live-real"; then bad "live: a wrapper behaviour is wrong: $(grep -E '^(FAIL|SELFTEST BUG)' "$work/cc.live-real" | head -2 | tr '\n' '|')"; else ok "live: removes only the container it created and stops on TERM/INT ($(grep -c '^ok' "$work/cc.live-real") behaviours: conflict, timeout, exit code, foreign id, garbage cidfile, TMPDIR in the unit, signals, stdin, tag guard)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-name"; then bad "live: mutant did not apply (name)"; elif grep -q '^FAIL' "$work/cc.live-name"; then ok "live: a trap that removes by name -> RED (behaviour)"; else bad "live: a trap that removes by name stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-name" && grep -q '^FAIL' "$work/cc.live-name"; then echo "MUTATION-RED: live: a trap that removes by name -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-valid"; then bad "live: mutant did not apply (valid)"; elif grep -q '^FAIL' "$work/cc.live-valid"; then ok "live: no 64-hex check on the cidfile -> RED (behaviour)"; else bad "live: no 64-hex check on the cidfile stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-valid" && grep -q '^FAIL' "$work/cc.live-valid"; then echo "MUTATION-RED: live: no 64-hex check on the cidfile -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-trap"; then bad "live: mutant did not apply (trap)"; elif grep -q '^FAIL' "$work/cc.live-trap"; then ok "live: no exit trap -> RED (behaviour)"; else bad "live: no exit trap stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-trap" && grep -q '^FAIL' "$work/cc.live-trap"; then echo "MUTATION-RED: live: no exit trap -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-nocid"; then bad "live: mutant did not apply (nocid)"; elif grep -q '^FAIL' "$work/cc.live-nocid"; then ok "live: no --cidfile on the run -> RED (behaviour)"; else bad "live: no --cidfile on the run stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-nocid" && grep -q '^FAIL' "$work/cc.live-nocid"; then echo "MUTATION-RED: live: no --cidfile on the run -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-nofwd"; then bad "live: mutant did not apply (nofwd)"; elif grep -q '^FAIL' "$work/cc.live-nofwd"; then ok "live: a signal that is not forwarded to the client -> RED (behaviour)"; else bad "live: a signal that is not forwarded to the client stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-nofwd" && grep -q '^FAIL' "$work/cc.live-nofwd"; then echo "MUTATION-RED: live: a signal that is not forwarded to the client -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-fg"; then bad "live: mutant did not apply (fg)"; elif grep -q '^FAIL' "$work/cc.live-fg"; then ok "live: the client back in the foreground -> RED (behaviour)"; else bad "live: the client back in the foreground stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-fg" && grep -q '^FAIL' "$work/cc.live-fg"; then echo "MUTATION-RED: live: the client back in the foreground -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-noguard"; then bad "live: mutant did not apply (noguard)"; elif grep -q '^FAIL' "$work/cc.live-noguard"; then ok "live: no refusal of a pre-existing image tag -> RED (behaviour)"; else bad "live: no refusal of a pre-existing image tag stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-noguard" && grep -q '^FAIL' "$work/cc.live-noguard"; then echo "MUTATION-RED: live: no refusal of a pre-existing image tag -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-rmitag"; then bad "live: mutant did not apply (rmitag)"; elif grep -q '^FAIL' "$work/cc.live-rmitag"; then ok "live: an image removed by tag, not by id -> RED (behaviour)"; else bad "live: an image removed by tag, not by id stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-rmitag" && grep -q '^FAIL' "$work/cc.live-rmitag"; then echo "MUTATION-RED: live: an image removed by tag, not by id -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-nolabel"; then bad "live: mutant did not apply (nolabel)"; elif grep -q '^FAIL' "$work/cc.live-nolabel"; then ok "live: no removal of the partial image by label -> RED (behaviour)"; else bad "live: no removal of the partial image by label stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-nolabel" && grep -q '^FAIL' "$work/cc.live-nolabel"; then echo "MUTATION-RED: live: no removal of the partial image by label -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nosecond"; then bad "in-ruby: mutant did not apply (nosecond)"; elif grep -q '^FAIL' "$work/cc.in-ruby-nosecond"; then ok "in-ruby: no immediate exit on a second signal -> RED (behaviour)"; else bad "in-ruby: no immediate exit on a second signal stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.in-ruby-nosecond" && grep -q '^FAIL' "$work/cc.in-ruby-nosecond"; then echo "MUTATION-RED: in-ruby: no immediate exit on a second signal -> RED (behaviour)"; fi
  if grep -q 'SELFTEST BUG' "$work/cc.live-nosecond"; then bad "live: mutant did not apply (nosecond)"; elif grep -q '^FAIL' "$work/cc.live-nosecond"; then ok "live: no immediate exit on a second signal -> RED (behaviour)"; else bad "live: no immediate exit on a second signal stayed green"; fi
  if ! grep -q 'SELFTEST BUG' "$work/cc.live-nosecond" && grep -q '^FAIL' "$work/cc.live-nosecond"; then echo "MUTATION-RED: live: no immediate exit on a second signal -> RED (behaviour)"; fi
fi
mutant 'in-ruby: a cidfile under the mounted unit' container-cleanup 'gates/in-ruby.sh' 'args+=(--cidfile "$cidd/cid")' 'args+=(--cidfile "$unit/cid")' 'not the private'
mutant 'in-ruby: a run without --cidfile' container-cleanup 'gates/in-ruby.sh' 'args+=(--cidfile "$cidd/cid")' ':' 'has no --cidfile'
mutant 'in-ruby: a removal by name' container-cleanup 'gates/in-ruby.sh' 'docker rm -f "$id"' 'docker rm -f "by-name"' 'only .docker rm -f'
mutant 'in-ruby: no 64-hex validation' container-cleanup 'gates/in-ruby.sh' '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true' 'not validated'
mutant 'in-ruby: no exit trap' container-cleanup 'gates/in-ruby.sh' 'trap cleanup EXIT' ':' 'no trap on EXIT'
mutant 'in-ruby: rm -rf of something that is not its own mktemp path' container-cleanup 'gates/in-ruby.sh' 'rm -rf "$cidd"' 'rm -rf "$unit"' 'own mktemp path'
mutant 'live: a cidfile under the mounted unit' container-cleanup 'gates/live.sh' '--cidfile "$cidd/cid" ' '--cidfile "$unit/cid" ' 'not the private'
mutant 'live: a run without --cidfile' container-cleanup 'gates/live.sh' '--cidfile "$cidd/cid" ' '' 'has no --cidfile'
mutant 'live: a removal by name' container-cleanup 'gates/live.sh' 'docker rm -f "$id"' 'docker rm -f "by-name"' 'only .docker rm -f'
mutant 'live: no 64-hex validation' container-cleanup 'gates/live.sh' '[[ $id =~ ^[0-9a-f]{64}$ ]]' 'true' 'not validated'
mutant 'live: no exit trap' container-cleanup 'gates/live.sh' 'trap cleanup EXIT' ':' 'no trap on EXIT'
mutant 'live: rm -rf of something that is not its own mktemp path' container-cleanup 'gates/live.sh' 'rm -rf "$cidd"' 'rm -rf "$unit"' 'own mktemp path'
mutant 'live: `docker container run` without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg docker container run -d ' 'has no --cidfile'
mutant 'live: a line continuation between docker and run without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg docker \
  run -d ' 'has no --cidfile'
mutant 'live: `podman run` without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg podman run -d ' 'has no --cidfile'
mutant 'live: a variable-held binary ("$DOCKER" run) without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg "$DOCKER" run -d ' 'has no --cidfile'
mutant 'live: docker compose run without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg docker compose run -d ' 'has no --cidfile'
mutant 'live: docker-compose run without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg docker-compose run -d ' 'has no --cidfile'
mutant 'live: docker create (the start comes after) without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg docker create -d ' 'has no --cidfile'
mutant 'live: nerdctl run without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg nerdctl run -d ' 'has no --cidfile'
mutant 'live: nerdctl container run without --cidfile' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg nerdctl container run -d ' 'has no --cidfile'
mutant 'live: a compose run says it can never comply' container-cleanup 'gates/live.sh' 'run_fg docker run -d --cidfile "$cidd/cid" ' 'run_fg docker compose run -d ' 'can never comply'
mutant 'live: a `podman rm` by name' container-cleanup 'gates/live.sh' 'docker rm -f "$id"' 'podman rm -f "by-name"' 'only .docker rm -f'
mutant 'live: a `docker image prune`' container-cleanup 'gates/live.sh' 'rm -rf "$cidd"' 'docker image prune -f; rm -rf "$cidd"' 'prune'
[ -z "${SELFTEST_RULE:-}" ] || { echo "service-ruby-selftest: $pass ok, $fail failed, $((SECONDS - t0))s"; [ "$fail" -eq 0 ]; exit; }
if probe "$check"; then ok "wrapper end to end: clean rc 0, broken rc 1 + message"; else bad "wrapper probe failed on the shipped script"; fi
mutate_wrapper() { # name sed-free python replace
  rm -rf "$work/w"; mkdir -p "$work/w/scripts"; cp "$check" "$work/w/scripts/service-ruby-check.sh"
  python3 -I -B - "$work/w/scripts/service-ruby-check.sh" "$2" "$3" <<'PY' || { echo "SELFTEST BUG: wrapper mutation did not apply"; exit 3; }
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if a not in s: sys.exit(1)
open(p, "w").write(s.replace(a, b, 1))
PY
  if probe "$work/w/scripts/service-ruby-check.sh"; then bad "wrapper mutant survived: $1"; else ok "wrapper mutant caught: $1"; fi
  if ! probe "$work/w/scripts/service-ruby-check.sh"; then echo "MUTATION-RED: wrapper mutant $1"; fi
}
mutate_wrapper "swallows the failure rc"  'sys.exit(1 if fails else 0)' 'sys.exit(0)'
mutate_wrapper "ignores the directory argument" 'if [ -n "$dir" ]; then d="$dir"; elif' 'if false; then d="$dir"; elif'
mutate_wrapper "prints ok regardless" 'print("service-ruby-check: ok" if not fails else "service-ruby-check: FAIL %d" % len(fails))' 'print("service-ruby-check: ok")'
# ---- INSIDE a git repository, built by the real assembler (single and monorepo): the gate is green on a clean repo, red on tracked outputs
repo="$here"; while [ "$repo" != / ] && [ ! -f "$repo/scripts/assemble.py" ]; do repo="$(dirname "$repo")"; done
if [ -f "$repo/scripts/assemble.py" ] && command -v git >/dev/null 2>&1 && [ -f "$here/module.json" ]; then
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  gitcase() { local layout="$1" d unit sel out; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; }
    d="$work/git-$layout"; rm -rf "$d"
    if [ "$layout" = single ]; then unit="$d"; sel=(--layout single --module service-ruby --slot SERVICE=billing-api --slot OWNER=acme)
    elif [ "$layout" = monogo ]; then unit="$d/services/billing-api"; sel=(--layout monorepo --unit service-go:catalog --unit service-ruby:billing-api --slot OWNER=acme)
    else unit="$d/services/billing-api"; sel=(--layout monorepo --unit service-ruby:billing-api --slot OWNER=acme); fi
    if ! python3 -I -B "$repo/scripts/assemble.py" --modules-dir "$(dirname "$here")" --dest "$d" "${sel[@]}" >"$work/asm-$layout.log" 2>&1; then bad "assemble ($layout): $(tail -2 "$work/asm-$layout.log" | tr '\n' ' ')"; return; fi
    git -C "$d" init -q && git -C "$d" add -A
    if out="$("$check" "$unit" 2>&1)"; then ok "inside git ($layout, assembled as another service name): the unit's own gate is green"; else bad "inside git ($layout) gate: $(head -c 300 <<<"$out" | tr '\n' ' ')"; fi
    mkdir -p "$unit/vendor/bundle"; echo '# frozen_string_literal: true' >"$unit/vendor/bundle/x.rb"; git -C "$d" add -f "$unit/vendor/bundle/x.rb"
    out="$("$check" "$unit" 2>&1 || true)"
    if grep -q '^FAIL build-outputs: .*tracked file' <<<"$out" && grep -q '^FAIL closed-world: .*vendor/bundle/x.rb' <<<"$out"; then ok "inside git ($layout): a tracked vendor/ file -> RED (build-outputs + closed-world)"; else bad "tracked vendor not caught ($layout): $(head -c 200 <<<"$out" | tr '\n' ' ')"; fi
    if grep -q '^FAIL build-outputs: .*tracked file' <<<"$out" && grep -q '^FAIL closed-world: .*vendor/bundle/x.rb' <<<"$out"; then echo "MUTATION-RED: inside git ($layout): a tracked vendor/ file -> RED (build-outputs + closed-world)"; fi
    git -C "$d" rm -q -f --cached "$unit/vendor/bundle/x.rb"; rm -rf "$unit/vendor"
    ln -s ../shell "$unit/lib/svc/core/sub"; git -C "$d" add -f "$unit/lib/svc/core/sub"
    out="$("$check" "$unit" 2>&1 || true)"
    if grep -q '^FAIL closed-world: .*lib/svc/core/sub.*symbolic link' <<<"$out"; then ok "inside git ($layout): a tracked core/sub -> ../shell symlink -> RED"; else bad "tracked symlink not caught ($layout): $(head -c 200 <<<"$out" | tr '\n' ' ')"; fi
    if grep -q '^FAIL closed-world: .*lib/svc/core/sub.*symbolic link' <<<"$out"; then echo "MUTATION-RED: inside git ($layout): a tracked core/sub -> ../shell symlink -> RED"; fi
  }
  gitcase single >"$work/g1" 2>&1 &
  gitcase monorepo >"$work/g2" 2>&1 &
  gitcase monogo >"$work/g3" 2>&1 &
  wait
  while IFS= read -r line; do
    echo "$line"
    case "$line" in ok*) pass=$((pass + 1)) ;; FAIL*) fail=$((fail + 1)) ;; esac
  done < <(cat "$work/g1" "$work/g2" "$work/g3")
else echo "skip inside-git cases (no scripts/assemble.py above the module, or not the module checkout)"; fi
echo "service-ruby-selftest: $pass ok, $fail failed, $((SECONDS - t0))s"
[ "$fail" -eq 0 ]
