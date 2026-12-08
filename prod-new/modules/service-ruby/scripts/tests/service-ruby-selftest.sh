#!/usr/bin/env bash
# service-ruby-selftest.sh: drives the SHIPPED check wrapper (scripts/service-ruby-check.sh) end to end against
# the real template (green control) and against one mutation per rule; each mutation is asserted APPLIED
# (the file changed) and must print `FAIL <rule>:` AND the rule's message fragment. Then wrapper mutants
# (swallow the failure rc, ignore the directory argument) must be caught by the same end-to-end probe.
# Hermetic (bash + python3), about 10 s. Last line: `service-ruby-selftest: N ok, M failed, Ts`.
# shellcheck disable=SC2016,SC1003
set -uo pipefail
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
# sub FILE OLD NEW: literal replace in pure bash (no fork), asserted applied. A no-op is a selftest failure, not a pass.
sub() { local f="$work/u/$1" c new="$3"; IFS= read -r -d '' c <"$f" || true
  [[ "$c" == *"$2"* ]] || { echo "SELFTEST BUG: mutation did not apply to $1"; exit 3; }
  printf '%s' "${c/"$2"/$new}" >"$f"; }
add() { mkdir -p "$(dirname "$work/u/$1")"; printf '%s\n' "$2" >>"$work/u/$1"; }   # append a line (creates the file)
expect() { # name rule fragment  (runs after the mutation)
  [ -z "${SELFTEST_RULE:-}" ] || [ "$2" = "$SELFTEST_RULE" ] || return 0
  local out; out="$("$check" $MANI "$work/u" 2>&1 || true)"
  if grep -Eq "^FAIL $2: .*($3)" <<<"$out"; then ok "$1 -> RED ($2)"; else bad "$1 not caught by $2 ($3): $(head -c 160 <<<"$out" | tr '\n' ' ')"; fi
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
fresh; rm "$work/u/.github/workflows/ruby-unit.yml"; expect "workflow deleted (single layout)" pinned-infra 'ruby-unit.yml is missing'
# the monorepo layout: the one workflow copy sits at the repo root above the unit; a changed root copy is still caught
mkdir -p "$work/mono/.github/workflows" "$work/mono/services"; cp "$pristine/.github/workflows/ruby-unit.yml" "$work/mono/.github/workflows/"
rm -rf "$work/mono/services/x"; cp -R "$pristine" "$work/mono/services/x"; rm -rf "$work/mono/services/x/.github"
if out="$("$check" $MANI "$work/mono/services/x" 2>&1)"; then ok "monorepo layout: unit without its own workflow passes (root copy pinned)"; else bad "monorepo layout control: $out"; fi
echo '# x' >>"$work/mono/.github/workflows/ruby-unit.yml"
out="$("$check" $MANI "$work/mono/services/x" 2>&1 || true)"; if grep -q '^FAIL pinned-infra: .*ruby-unit.yml changed' <<<"$out"; then ok "monorepo layout: edited root workflow -> RED (pinned-infra)"; else bad "edited root workflow stayed green: $out"; fi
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
    git -C "$d" rm -q -f --cached "$unit/vendor/bundle/x.rb"; rm -rf "$unit/vendor"
    ln -s ../shell "$unit/lib/svc/core/sub"; git -C "$d" add -f "$unit/lib/svc/core/sub"
    out="$("$check" "$unit" 2>&1 || true)"
    if grep -q '^FAIL closed-world: .*lib/svc/core/sub.*symbolic link' <<<"$out"; then ok "inside git ($layout): a tracked core/sub -> ../shell symlink -> RED"; else bad "tracked symlink not caught ($layout): $(head -c 200 <<<"$out" | tr '\n' ' ')"; fi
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
