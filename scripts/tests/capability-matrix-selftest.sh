#!/usr/bin/env bash
# capability-matrix-selftest.sh -- scripts/capability-matrix.py on a hermetic fixture tree: db-mongo (every capability met,
# repo-level selftest) and svc (a `source` redirect to template/, a module-tree suite), with the REAL rules file.
# Part 1: the green control and one RED case per defect (missing file, stale/expired/unknown/duplicate/boilerplate/over-90-day
# row, ledger growth past the pin, owner, unknown kind, module without module.json, empty file, no shebang, substring registry
# match, blocked capability rows). Part 2: one mutation of the script per check, each asserted applied: a GUARD mutant
# must lose the message the original prints on the bad fixture, a SENSITIVITY mutant must start to print "differs"
# on the green fixture (the probe it breaks is what keeps the committed matrix honest).
# Hermetic, no network, private temp dir. Final line: "<N> ok". Exit: 0 ok - 1 a case failed.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="$here/scripts/capability-matrix.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/capmatrix.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); }
fail() { bad=$((bad + 1)); echo "FAIL $1"; }
TODAY=2026-12-06
run() { python3 -I -B "${CM:-$script}" --root "$1" --today "$TODAY" "${@:2}" >"$tmp/out" 2>"$tmp/err"; }
expect_red() { # name root needle
  if run "$2" --check; then fail "$1: expected RED, got green"
  elif ! grep -q -- "$3" "$tmp/err"; then fail "$1: red without '$3': $(head -c 200 "$tmp/err")"
  else pass; fi
}
expect_green() { if run "$2" --check; then pass; else fail "$1: expected green: $(head -c 300 "$tmp/err")"; fi; }
sh_file() { mkdir -p "$(dirname "$1")"; printf '#!/bin/sh\n:\n' >"$1"; }
txt_file() { mkdir -p "$(dirname "$1")"; echo x >"$1"; }
suite_file() { mkdir -p "$(dirname "$1")"; printf '#!/bin/sh\necho "1 ok"\n' >"$1"; }
lines_file() { mkdir -p "$(dirname "$1")"; { for i in $(seq 1 "$2"); do echo "line $i"; done; printf '%b' "${3:-}"; } >"$1"; }

# ledger helpers: the pin always equals the row count, as the real ledger demands
setpin() { local f="$1/benchmarks/capability-gaps.tsv" n; n=$(grep -vc '^#' "$f"); { echo "# max-rows: $n"; grep -v '^# max-rows' "$f"; } >"$f.n"; mv "$f.n" "$f"; }
autoledger() { # rewrite the ledger from the matrix: one row per gap cell, one '*' row per blocked capability
  local r="$1" f="$1/benchmarks/capability-gaps.tsv"
  { echo "# ledger"; awk -F'\t' '$4=="gap"{printf "%s\t%s\tmselser\treason for %s %s\t2027-01-01\n",$1,$2,$1,$2} $4=="blocked"&&!s[$2]++{printf "*\t%s\tmselser\treason for star %s\t2027-01-01\n",$2,$2}' "$r/benchmarks/capability-matrix.tsv"; } >"$f"
  setpin "$r"
}
row() { printf '%s\t%s\t%s\treason for %s %s\t%s\n' "$2" "$3" "${5:-mselser}" "$2" "$3" "$4" >>"$1/benchmarks/capability-gaps.tsv"; setpin "$1"; }
regen() { run "$1" || fail "regen: $(cat "$tmp/err")"; }

mk_build() { # the control fixture at $1: matrix generated, ledger holds only the '*' row of the blocked baseline cell
  local r="$1" m="$1/prod-new/modules/db-mongo" s="$1/prod-new/modules/svc"
  mkdir -p "$r/benchmarks" "$r/prod-db-expert/packs" "$r/scripts/tests"
  cp "$here/benchmarks/capability-rules.tsv" "$r/benchmarks/"
  mkdir -p "$m"; echo '{"id":"db-mongo","unit_kind":"database","units":[{"id":"mongo"}]}' >"$m/module.json"
  sh_file "$m/scripts/mongo-check.sh"; sh_file "$m/scripts/mongo-live.sh"; suite_file "$r/scripts/tests/db-mongo-selftest.sh"; suite_file "$r/scripts/tests/other-selftest.sh"; { printf 'SUITE_GLOBS=(\n'; sed -n "/^SUITE_GLOBS=(/,/^)/p" "$here/scripts/evidence-record.sh" | sed '1d;$d'; printf ')\n'; } >"$r/scripts/evidence-record.sh"
  grep '^SUITES=(' "$here/scripts/mutation-baseline.sh" >"$r/scripts/mutation-baseline.sh"
  for f in mongo/observability/required-metrics.txt mongo/observability/alerts/mongo.rules.yml mongo/observability/alerts/mongo.rules.test.yml \
    mongo/migrations/0001.js mongo/image.lock mongo/README.md mongo/observability/image.lock mongo/secrets/a.example \
    mongo/compose.yml; do txt_file "$m/$f"; done
  printf 'services:\n  m:\n    environment:\n      PASSWORD_FILE: /run/secrets/a\n      TOKEN: ${TOKEN}\n' >"$m/mongo/compose.yml"
  sh_file "$m/mongo/bootstrap/tls-init.sh"; mkdir -p "$m/mongo/conf" "$m/mongo/bootstrap"; echo '  tls: { mode: requireTLS }' >"$m/mongo/conf/mongod.conf"
  echo 'db.grantRolesToUser("app", ["readWrite"])' >"$m/mongo/bootstrap/10-roles.js"; printf '#!/bin/sh\nmongosh 10-roles.js\n' >"$m/mongo/bootstrap/init.sh"
  echo '      - alert: MongoDown' >"$m/mongo/observability/alerts/mongo.rules.yml"; lines_file "$m/mongo/observability/RUNBOOK.md" 20 '## MongoDown\n'
  lines_file "$s/template/RUNBOOK.md" 22; : >"$r/prod-db-expert/packs/db-mongo.md"; echo x >"$r/prod-db-expert/packs/db-mongo.md"
  mkdir -p "$s"; echo '{"id":"svc","unit_kind":"service","source":"template","unit":{"kind":"service"}}' >"$s/module.json"
  sh_file "$s/template/scripts/svc-check.sh"; suite_file "$s/scripts/tests/svc-selftest.sh"
  txt_file "$s/template/README.md"; txt_file "$s/template/uv.lock"
  printf 'prod-new/modules/svc/scripts/tests/svc-selftest.sh\t2\nscripts/tests/db-mongo-selftest.sh\t4\n' >"$r/benchmarks/selftest-weights.tsv"
  printf '| `db-mongo-selftest.sh` | 4 |\n' >"$r/benchmarks/mutation-baseline.md"
  printf '# ledger\n' >"$r/benchmarks/capability-gaps.tsv"
  regen "$r"
  row "$r" '*' mutation-baseline-row 2027-01-01
}
mk_build "$tmp/tpl"
mk() { cp -R "$tmp/tpl" "$1"; }  # every case starts from a copy of the built control
cell() { grep -q "^$2	$3	$4	$5\$" "$1/benchmarks/capability-matrix.tsv"; }

# ---- part 1: cases
mk "$tmp/c"; expect_green "control" "$tmp/c"
cell "$tmp/c" db-mongo required-metrics database ok && pass || fail "control: required-metrics cell"
cell "$tmp/c" db-mongo selftest database ok && pass || fail "control: repo-level suite found by file name prefix"
cell "$tmp/c" db-mongo mutation-baseline-row database ok && pass || fail "control: tick row of scripts/tests suite"
cell "$tmp/c" svc docs-readme service ok && pass || fail "control: source redirect reaches template/README.md"
cell "$tmp/c" svc mutation-baseline-row service blocked && pass || fail "control: module-tree suite is blocked, not ok"
cell "$tmp/c" db-mongo migrations database ok && pass || fail "control: migrations"
cell "$tmp/c" svc migrations service na && pass || fail "control: kind filter"
cell "$tmp/c" db-mongo no-secret-literal database ok && pass || fail "control: compose without a literal"

mk "$tmp/m1"; rm "$tmp/m1/prod-new/modules/db-mongo/mongo/observability/required-metrics.txt"
expect_red "missing required-metrics (drift)" "$tmp/m1" "differs"
regen "$tmp/m1"; expect_red "missing required-metrics, no ledger row" "$tmp/m1" "gap without a ledger row: db-mongo/required-metrics"
row "$tmp/m1" db-mongo required-metrics 2027-01-01; expect_green "gap ledgered" "$tmp/m1"
row "$tmp/m1" db-mongo selftest 2027-01-01; expect_red "ledger row for a satisfied cell" "$tmp/m1" "stale row, db-mongo/selftest is ok"
mk "$tmp/m3"; rm "$tmp/m3/prod-new/modules/db-mongo/mongo/README.md"; regen "$tmp/m3"; row "$tmp/m3" db-mongo docs-readme 2026-12-05
expect_red "expired row" "$tmp/m3" "expired on 2026-12-05"
mk "$tmp/m4"; echo tamper >>"$tmp/m4/benchmarks/capability-matrix.tsv"; expect_red "matrix != regenerated" "$tmp/m4" "differs"

mk "$tmp/h1"; row "$tmp/h1" db-nope selftest 2027-01-01; expect_red "unknown module" "$tmp/h1" "unknown module db-nope"
mk "$tmp/h2"; row "$tmp/h2" db-mongo bogus 2027-01-01; expect_red "unknown capability" "$tmp/h2" "unknown capability bogus"
mk "$tmp/h3"; rm "$tmp/h3/prod-new/modules/db-mongo/mongo/README.md"; regen "$tmp/h3"
row "$tmp/h3" db-mongo docs-readme 2027-01-01; row "$tmp/h3" db-mongo docs-readme 2027-01-01; expect_red "duplicate row" "$tmp/h3" "duplicate row"
mk "$tmp/h4"; row "$tmp/h4" db-mongo docs-readme tomorrow; expect_red "bad date" "$tmp/h4" "not YYYY-MM-DD"
mk "$tmp/h5"; printf 'db-mongo\tdocs-readme\n' >>"$tmp/h5/benchmarks/capability-gaps.tsv"; expect_red "short row" "$tmp/h5" "want module"
mk "$tmp/h6"; printf 'x\tdatabase\tweird\tx\n' >>"$tmp/h6/benchmarks/capability-rules.tsv"; expect_red "bad probe" "$tmp/h6" "probe"
mk "$tmp/h7"; rm "$tmp/h7/prod-new/modules/db-mongo/mongo/README.md"; regen "$tmp/h7"; row "$tmp/h7" db-mongo docs-readme 2027-06-01
expect_red "expiry more than 90 days out" "$tmp/h7" "more than 90 days"
mk "$tmp/h8"; rm "$tmp/h8/prod-new/modules/db-mongo/mongo/README.md"; regen "$tmp/h8"; row "$tmp/h8" db-mongo docs-readme 2027-01-01 unassigned
expect_red "owner must be a name" "$tmp/h8" "real name"
mk "$tmp/h9"; rm "$tmp/h9/prod-new/modules/db-mongo/mongo/README.md" "$tmp/h9/prod-new/modules/db-mongo/mongo/image.lock"; regen "$tmp/h9"
row "$tmp/h9" db-mongo docs-readme 2027-01-01; row "$tmp/h9" db-mongo image-pin 2027-01-01
sed -i.bak 's/reason for db-mongo image-pin/reason for db-mongo docs-readme/' "$tmp/h9/benchmarks/capability-gaps.tsv"
expect_red "boilerplate reason" "$tmp/h9" "reason repeats"
mk "$tmp/g1"; rm "$tmp/g1/prod-new/modules/db-mongo/mongo/README.md"; regen "$tmp/g1"; row "$tmp/g1" db-mongo docs-readme 2027-01-01
sed -i.bak 's/^# max-rows: 2$/# max-rows: 1/' "$tmp/g1/benchmarks/capability-gaps.tsv"
expect_red "ledger growth past the pin" "$tmp/g1" "pins max-rows 1"
mk "$tmp/g2"; grep -v '^# max-rows' "$tmp/g2/benchmarks/capability-gaps.tsv" >"$tmp/g2/l"; mv "$tmp/g2/l" "$tmp/g2/benchmarks/capability-gaps.tsv"
expect_red "no pin line" "$tmp/g2" "no '# max-rows"
mk "$tmp/b1"; grep -v $'^\\*' "$tmp/b1/benchmarks/capability-gaps.tsv" >"$tmp/b1/l"; mv "$tmp/b1/l" "$tmp/b1/benchmarks/capability-gaps.tsv"; setpin "$tmp/b1"
expect_red "blocked capability without its * row" "$tmp/b1" "blocked capability without"
mk "$tmp/b2"; rm -r "$tmp/b2/prod-new/modules/svc"; regen "$tmp/b2"; expect_red "* row with no blocked cell is stale" "$tmp/b2" "stale capability row"
mk "$tmp/b3"; row "$tmp/b3" svc mutation-baseline-row 2027-01-01; expect_red "per-module row for a blocked cell" "$tmp/b3" "stale row, svc/mutation-baseline-row is blocked"

# module/kind refusals
mk "$tmp/k1"; echo '{"id":"db-mongo","unit_kind":"weird"}' >"$tmp/k1/prod-new/modules/db-mongo/module.json"; expect_red "unknown kind" "$tmp/k1" "unit_kind"
mk "$tmp/k2"; echo '{"id":"db-mongo"}' >"$tmp/k2/prod-new/modules/db-mongo/module.json"; expect_red "missing kind" "$tmp/k2" "unit_kind"
mk "$tmp/k3"; mkdir -p "$tmp/k3/prod-new/modules/orphan/x"; txt_file "$tmp/k3/prod-new/modules/orphan/x/README.md"; expect_red "module dir without module.json" "$tmp/k3" "has no module.json"
mk "$tmp/k4"; echo '{"id":"svc","unit_kind":"service","source":"../../../../etc","unit":{}}' >"$tmp/k4/prod-new/modules/svc/module.json"; expect_red "source outside the repo" "$tmp/k4" "not a directory inside the repo"
mk "$tmp/s1"; echo '{"id":"svc","unit_kind":"service","unit":{}}' >"$tmp/s1/prod-new/modules/svc/module.json"; expect_red "source redirect dropped" "$tmp/s1" "differs"

# empty file / no shebang / substring registry evasion
mk "$tmp/e1"; : >"$tmp/e1/prod-new/modules/db-mongo/mongo/README.md"; regen "$tmp/e1"; cell "$tmp/e1" db-mongo docs-readme database gap && pass || fail "empty README must not satisfy docs-readme"
row "$tmp/e1" db-mongo docs-readme 2027-01-01; expect_green "empty README ledgered" "$tmp/e1"
mk "$tmp/e2"; printf 'echo hi\n' >"$tmp/e2/prod-new/modules/db-mongo/scripts/mongo-check.sh"; regen "$tmp/e2"; cell "$tmp/e2" db-mongo check-script database gap && pass || fail "script without shebang must not count"
row "$tmp/e2" db-mongo check-script 2027-01-01; expect_green "no-shebang ledgered" "$tmp/e2"
mk "$tmp/e3"; : >"$tmp/e3/scripts/tests/db-mongo-selftest.sh"; regen "$tmp/e3"; cell "$tmp/e3" db-mongo selftest database gap && pass || fail "empty suite must not count"
mk "$tmp/e4"; printf '| `xdb-mongo-selftest.sh.bak` | 4 |\n' >"$tmp/e4/benchmarks/mutation-baseline.md"; regen "$tmp/e4"
cell "$tmp/e4" db-mongo mutation-baseline-row database gap && pass || fail "substring of a baseline cell must not match, and a producer-covered suite is a gap, not blocked"; row "$tmp/e4" db-mongo mutation-baseline-row 2027-01-01
mk "$tmp/e5"; printf 'scripts/tests/db-mongo-selftest.sh.old\t4\nprod-new/modules/svc/scripts/tests/svc-selftest.sh\t2\n' >"$tmp/e5/benchmarks/selftest-weights.tsv"; regen "$tmp/e5"
cell "$tmp/e5" db-mongo weights-row database gap && pass || fail "path prefix of a weights row must not match"; row "$tmp/e5" db-mongo weights-row 2027-01-01
mk "$tmp/e6"; printf '    TOKEN: abcd1234\n' >>"$tmp/e6/prod-new/modules/db-mongo/mongo/compose.yml"; regen "$tmp/e6"
cell "$tmp/e6" db-mongo no-secret-literal database gap && pass || fail "a literal secret in compose must be a gap"; row "$tmp/e6" db-mongo no-secret-literal 2027-01-01
mk "$tmp/e7"; rm "$tmp/e7/prod-new/modules/db-mongo/mongo/compose.yml" "$tmp/e7/prod-new/modules/db-mongo/mongo/conf/mongod.conf"; regen "$tmp/e7"
cell "$tmp/e7" db-mongo no-secret-literal database gap && pass || fail "no compose file at all must not pass the no-literal probe"
mk "$tmp/e8"; suite_file "$tmp/e8/scripts/tests/db-mongo-extra-selftest.sh"; regen "$tmp/e8"
cell "$tmp/e8" db-mongo weights-row database gap && pass || fail "weights-row needs EVERY suite listed (module has one, unlisted)"; row "$tmp/e8" db-mongo weights-row 2027-01-01; row "$tmp/e8" db-mongo mutation-baseline-row 2027-01-01

# blocked only when EVERY suite is outside the producer's dirs; the dirs are read from the runner scripts
mk "$tmp/p1"; sed -i.bak 's|^SUITES=(|SUITES=(prod-new/modules/*/scripts/tests/*-selftest.sh |' "$tmp/p1/scripts/mutation-baseline.sh"; regen "$tmp/p1"
cell "$tmp/p1" svc mutation-baseline-row service gap && pass || fail "producer dirs must come from mutation-baseline.sh SUITES"
grep -v $'^\\*' "$tmp/p1/benchmarks/capability-gaps.tsv" >"$tmp/p1/l"; mv "$tmp/p1/l" "$tmp/p1/benchmarks/capability-gaps.tsv"; setpin "$tmp/p1"; row "$tmp/p1" svc mutation-baseline-row 2027-01-01
expect_green "producer widened: gap row instead of * row" "$tmp/p1"
# suites are what the runner executes, and must print a summary
mk "$tmp/r1"; grep -v "^  'scripts/tests/\*-selftest.sh'" "$tmp/r1/scripts/evidence-record.sh" >"$tmp/r1/l"; mv "$tmp/r1/l" "$tmp/r1/scripts/evidence-record.sh"; regen "$tmp/r1"
cell "$tmp/r1" db-mongo selftest database gap && pass || fail "a selftest the runner does not execute is not a suite"
row "$tmp/r1" db-mongo selftest 2027-01-01; row "$tmp/r1" db-mongo weights-row 2027-01-01; row "$tmp/r1" db-mongo mutation-baseline-row 2027-01-01; expect_green "unrun suite ledgered" "$tmp/r1"
mk "$tmp/r2"; printf '#!/bin/sh\nexit 0\n' >"$tmp/r2/scripts/tests/db-mongo-selftest.sh"; regen "$tmp/r2"
cell "$tmp/r2" db-mongo selftest database gap && pass || fail "a shebang-only file with no summary is not a suite"
row "$tmp/r2" db-mongo selftest 2027-01-01; row "$tmp/r2" db-mongo weights-row 2027-01-01; row "$tmp/r2" db-mongo mutation-baseline-row 2027-01-01; expect_green "summary-less suite ledgered" "$tmp/r2"
# secrets: per-key literal detection
sec() { # dir file-relative-to-mongo line
  mk "$1"; mkdir -p "$(dirname "$1/prod-new/modules/db-mongo/mongo/$2")"; printf '%b\n' "$3" >>"$1/prod-new/modules/db-mongo/mongo/$2"; regen "$1"
  if cell "$1" db-mongo no-secret-literal database gap; then pass; else fail "secret literal not caught: $3"; fi
  row "$1" db-mongo no-secret-literal 2027-01-01
}
sec "$tmp/x1" compose.yml '      SVC_PASSWORD: ${SVC_PASSWORD:-hunter2secret}'
sec "$tmp/x2" compose.yml '      SVC_PASSWORD: hunter2secret # not _FILE'
sec "$tmp/x3" .env 'API_TOKEN=hunter2hunter2'
sec "$tmp/x4" compose.yml '      - DB_PASSWORD=hunter2'
sec "$tmp/x5" compose.yml '    command: ["--requirepass", "hunter2"]'
sec "$tmp/x6" secrets/b.example 'Zx81kdlqPw0aB93'
mk "$tmp/x7"; M7="$tmp/x7/prod-new/modules/db-mongo/mongo"
printf '    environment:\n      A_PASSWORD_FILE: /run/secrets/a\n      B_TOKEN: ${B_TOKEN:?need}\n      C_PASSWORD: ${C_PASSWORD}\n      E_TOKEN: ${E_TOKEN} # default hunter2\n      H_PASSWORD: $H_PASSWORD\n      I_KEY_FILE: /etc/ssl/key.pem\n      J_PASSWORD: "/var/run/secrets/j"\n      PASSTHROUGH: abcdefgh\n      AUTHOR: someone\n      X_ENABLED: true\n      ALLOW_EMPTY_PASSWORD: yes\n      # F_TOKEN: abcd1234\n    command: ["--requirepass", "${PW}"]\n    secrets: [a_secret, b_secret]\n      VALKEY_ADDR: valkey:6379\n      - PGPASSWORD="$$(cat /run/secrets/pw)" PGCONNECT_TIMEOUT=3\nsecrets:\n  a_password: { file: "${D:-./s}/a" }\n' >>"$M7/compose.yml"
printf 'changeme-changeme\n' >"$M7/secrets/a.example"; printf 'password: "changeme"\n' >"$M7/secrets/auth.example.conf"
printf 'password_encryption = %s\nrequirepass ${PW}\n' "'scram-sha-256'" >"$M7/conf/pg.conf"; regen "$tmp/x7"; expect_green "clean forms stay ok" "$tmp/x7"
cell "$tmp/x7" db-mongo no-secret-literal database ok && pass || fail "clean secret forms must be ok"
sec "$tmp/y1" compose.yml '      SVC_PASSWORD: $$hunter2secret'
sec "$tmp/y2" compose.yml '      SVC_PASSWORD: /hunter2secret'
sec "$tmp/y3" compose.yml '      SVC_PASSWORD: ./hunter2secret'
sec "$tmp/y4" compose.yml '      SVC_PASSWORD: "[hunter2secret]"'
sec "$tmp/y5" compose.yml '      SVC_TOKEN: [hunter2secret]'
sec "$tmp/y6" compose.yml '      REDIS_AUTH: hunter2secret'
sec "$tmp/y7" compose.yml '      SVC_PASSWORD: true'
sec "$tmp/y8" conf/extra.conf 'requirepass hunter2secret'
sec "$tmp/y9" compose.yml '    ADMIN_TOKEN:\n      - hunter2secret'
sec "$tmp/yb" compose.yml '      SVC_PASSWORD: /run/secrets/../../hunter2secret'
sec "$tmp/yc" compose.yml '      SVC_KEY: { file: hunter2secret }'
sec "$tmp/yd" compose.yml '      SVC_APIKEY: hunter2secret'
sec "$tmp/ye" compose.yml '      PGPASS: hunter2secret'
sec "$tmp/yf" compose.yml '    - PGPASSWORD=hunter2secret PGCONNECT_TIMEOUT=3'
sec "$tmp/ya" compose.yml '      SVC_KEY_FILE: hunter2secret'
# tls only in an overlay compose is not TLS by default
mk "$tmp/t4"; rm "$tmp/t4/prod-new/modules/db-mongo/mongo/conf/mongod.conf"; echo '    command: --tlsMode requireTLS' >"$tmp/t4/prod-new/modules/db-mongo/mongo/compose.tls.yml"; regen "$tmp/t4"
cell "$tmp/t4" db-mongo tls database gap && pass || fail "tls enabled only in an overlay compose must be a gap"; autoledger "$tmp/t4"; expect_green "overlay-only tls ledgered" "$tmp/t4"
# suite crediting: engine name and README/module.json naming
mk "$tmp/cr1"; M="$tmp/cr1/prod-new/modules/db-mongo"; rm "$tmp/cr1/scripts/tests/db-mongo-selftest.sh"; suite_file "$M/scripts/tests/mongo-selftest.sh"; suite_file "$tmp/cr1/scripts/tests/mongo-contract-selftest.sh"; regen "$tmp/cr1"
cell "$tmp/cr1" db-mongo mutation-baseline-row database gap && pass || fail "a covered suite credited by engine name makes the cell a gap, not blocked"; autoledger "$tmp/cr1"; expect_green "engine-name crediting ledgered" "$tmp/cr1"
mk "$tmp/cr2"; echo 'tests: other-selftest.sh' >"$tmp/cr2/prod-new/modules/svc/README.md"; regen "$tmp/cr2"
cell "$tmp/cr2" svc mutation-baseline-row service gap && pass || fail "a covered suite named in the module README makes the cell a gap, not blocked"; autoledger "$tmp/cr2"; expect_green "README crediting ledgered" "$tmp/cr2"
# tls / roles / runbook need content, not file names
mk "$tmp/t1"; rm "$tmp/t1/prod-new/modules/db-mongo/mongo/conf/mongod.conf"; printf '#!/bin/sh\nexit 0\n' >"$tmp/t1/prod-new/modules/db-mongo/mongo/bootstrap/tls-init.sh"; regen "$tmp/t1"
cell "$tmp/t1" db-mongo tls database gap && pass || fail "a stub tls-init.sh is not TLS"; row "$tmp/t1" db-mongo tls 2027-01-01
mk "$tmp/t2"; grep -v '^@tls.db-mongo' "$tmp/t2/benchmarks/capability-rules.tsv" >"$tmp/t2/l"; mv "$tmp/t2/l" "$tmp/t2/benchmarks/capability-rules.tsv"; regen "$tmp/t2"
cell "$tmp/t2" db-mongo tls database gap && pass || fail "an engine without an @tls row is a gap"; row "$tmp/t2" db-mongo tls 2027-01-01
mk "$tmp/t3"; printf '@tls\tdb-mongo\trequireTLS\tplaintext\n' >>"$tmp/t3/benchmarks/capability-rules.tsv"; grep -v '^@tls.db-mongo.requireTLS.-' "$tmp/t3/benchmarks/capability-rules.tsv" >"$tmp/t3/l"; mv "$tmp/t3/l" "$tmp/t3/benchmarks/capability-rules.tsv"
echo 'plaintext: 27017' >>"$tmp/t3/prod-new/modules/db-mongo/mongo/conf/mongod.conf"; regen "$tmp/t3"
cell "$tmp/t3" db-mongo tls database gap && pass || fail "a published plaintext listener must fail tls"; row "$tmp/t3" db-mongo tls 2027-01-01
mk "$tmp/o1"; rm "$tmp/o1/prod-new/modules/db-mongo/mongo/bootstrap/init.sh"; regen "$tmp/o1"
cell "$tmp/o1" db-mongo least-privilege-roles database gap && pass || fail "an unreferenced roles file must not count"; row "$tmp/o1" db-mongo least-privilege-roles 2027-01-01
mk "$tmp/o2"; echo 'nothing' >"$tmp/o2/prod-new/modules/db-mongo/mongo/bootstrap/10-roles.js"; regen "$tmp/o2"
cell "$tmp/o2" db-mongo least-privilege-roles database gap && pass || fail "a roles file that grants nothing must not count"; row "$tmp/o2" db-mongo least-privilege-roles 2027-01-01
mk "$tmp/u1"; lines_file "$tmp/u1/prod-new/modules/db-mongo/mongo/observability/RUNBOOK.md" 5 '## MongoDown\n'; regen "$tmp/u1"
cell "$tmp/u1" db-mongo runbook database gap && pass || fail "a 6-line runbook must not count"; row "$tmp/u1" db-mongo runbook 2027-01-01
mk "$tmp/u2"; echo '      - alert: MongoOther' >>"$tmp/u2/prod-new/modules/db-mongo/mongo/observability/alerts/mongo.rules.yml"; regen "$tmp/u2"
cell "$tmp/u2" db-mongo runbook database gap && pass || fail "an alert without a runbook heading must not count"; row "$tmp/u2" db-mongo runbook 2027-01-01

# ---- part 2: one mutation of the script per check
mutate() { # name sed-expr -> $tmp/mut-name.py, asserted applied
  sed "$2" "$script" >"$tmp/mut-$1.py"
  if cmp -s "$tmp/mut-$1.py" "$script"; then fail "mutant $1 not applied"; return 1; fi
}
ogreen() { # the original is green on fixture $1 (asked once per fixture)
  local rc
  if [ ! -e "$1/.og" ]; then run "$1" --check; echo $? >"$1/.og"; fi
  read -r rc <"$1/.og"; [ "$rc" = 0 ]
}
guard() { # name sed-expr fixture needle: the mutant loses the message that the part-1 case asserted for this fixture
  mutate "$1" "$2" || return
  CM="$tmp/mut-$1.py" run "$3" --check
  if grep -q -- "$4" "$tmp/err"; then fail "mutant $1: still prints '$4'"
  elif grep -q Traceback "$tmp/err"; then fail "mutant $1 crashed instead of going quiet"
  else pass; fi
}
sens() { # name sed-expr fixture: green with the original, the mutant makes the matrix differ
  mutate "$1" "$2" || return
  ogreen "$3" || { fail "mutant $1: original must be green on its fixture"; return; }
  CM="$tmp/mut-$1.py" run "$3" --check
  if grep -q differs "$tmp/err"; then pass; else fail "mutant $1: matrix did not change, the probe guards nothing"; fi
}
guard drift 's/if committed != render(cells):/if False:/' "$tmp/m4" "differs"
mk "$tmp/m5"; rm "$tmp/m5/prod-new/modules/db-mongo/mongo/README.md"; regen "$tmp/m5"
guard unledgered 's/if s == "gap" and (m, cap) not in seen:/if False:/' "$tmp/m5" "gap without a ledger row"
guard stale 's/status\[(mod, cap)\] != "gap"/status[(mod, cap)] == "never"/' "$tmp/m1" "stale row"
guard expired 's/if when < today:/if False:/' "$tmp/m3" "expired on"
guard far-expiry 's/elif (when - today).days > MAX_DAYS:/elif False:/' "$tmp/h7" "more than 90 days"
guard unknown-module 's/if mod != "\*" and mod not in mods:/if False:/' "$tmp/h1" "unknown module"
guard unknown-cap 's/if cap not in caps:/if False:/' "$tmp/h2" "unknown capability"
guard duplicate 's/if (mod, cap) in seen:/if False:/' "$tmp/h3" "duplicate row"
guard owner 's/if owner.lower() in BAD_OWNERS:/if False:/' "$tmp/h8" "real name"
guard reason 's/if reason in reasons:/if False:/' "$tmp/h9" "reason repeats"
guard pin 's/if pin is not None and len(ledger) != pin:/if False:/' "$tmp/g1" "pins max-rows"
guard pin-missing 's/if pin is None:/if False:/' "$tmp/g2" "no '# max-rows"
guard blocked-row 's/if s == "blocked" and ("\*", cap) not in seen:/if False:/' "$tmp/b1" "blocked capability without"
guard blocked-stale 's/if mod == "\*" and cap not in blocked_caps:/if False:/' "$tmp/b2" "stale capability row"
guard kind 's/if data.get("unit_kind") not in KINDS:/if False:/' "$tmp/k1" "unit_kind"
guard no-module-json 's/errs.append("module dir %s has no module.json" % name)/pass/' "$tmp/k3" "has no module.json"
guard source-escape 's/or not os.path.isdir(src):/and False:/' "$tmp/k4" "not a directory inside the repo"
sens source-redirect 's/data.get("source", ".")/"."/' "$tmp/c"
sens empty-file 's/if os.path.getsize(path) == 0:/if False:/' "$tmp/e1"
sens no-shebang 's/return fh.read(2) == b"#!"/return True/' "$tmp/e2"
sens substring-tick 's/os.path.basename(s) in ticks/any(os.path.basename(s) in t for t in ticks)/' "$tmp/e4"
sens weights-prefix 's/all(s in firsts for s in suites)/all(any(f.startswith(s) for f in firsts) for s in suites)/' "$tmp/e5"
sens weights-every 's/all(s in firsts for s in suites)/any(s in firsts for s in suites)/' "$tmp/e8"

sens blocked-only-outside 's/elif blocked and suites and not any(in_producer(os.path.dirname(s), ctx) for s in suites):/elif blocked and suites:/' "$tmp/e4"
sens producer-hardcoded 's/return globs, sorted({os.path.dirname(g) for g in m.group(1).split()})/return globs, ["_shared\/probes", "scripts\/tests"]/' "$tmp/p1"
sens runner-list 's/if to_regex(g).match(f)})/if "selftest" in f})/' "$tmp/r1"
sens suite-summary 's/if SUMMARY.search(fh.read()):/if True:/' "$tmp/r2"
sens comment-strip 's/else re.sub(r"\\s#.\*$", "", s)/else s/' "$tmp/x7"
sens env-file 's/"\*\*\/.env", "\*\*\/\*.env", //' "$tmp/x3"
sens example-real 's/if len(val) >= 12 and/if False and/' "$tmp/x6"
sens tls-pattern 's/and bool(re.search(pats\[0\], text, re.M)) and (/and (/' "$tmp/t1"
sens tls-unknown-engine 's/return pats is not None and bool(/return pats is None or bool(/' "$tmp/t2"
sens tls-plaintext 's/(pats\[1\] == "-" or not re.search(pats\[1\], text, re.M))/True/' "$tmp/t3"
sens roles-referenced 's/any(os.path.basename(rel) in t for t in others)/True/' "$tmp/o1"
sens roles-grant 's/if GRANT.search(read(mod\["tree"\]\[rel\])) and/if True and/' "$tmp/o2"
sens runbook-lines 's/>= 20 and all(/>= 0 and all(/' "$tmp/u1"
sens runbook-alerts 's/all(any(a in h for h in heads) for a in alerts)/True/' "$tmp/u2"

lit() { # name old new fixture: literal (not regex) replacement in a copy of the script
  local s; s=$(cat "$script"; echo x); s=${s%x}
  case "$s" in *"$2"*) ;; *) fail "mutant $1 not applied"; return ;; esac
  printf '%s' "${s/"$2"/"$3"}" >"$tmp/mut-$1.py"
  ogreen "$4" || { fail "mutant $1: original must be green on its fixture"; return; }
  CM="$tmp/mut-$1.py" run "$4" --check
  if grep -q differs "$tmp/err"; then pass; else fail "mutant $1: matrix did not change, the probe guards nothing"; fi
}
sens suite-prefix 's/base.startswith(name + "-")/True/' "$tmp/c"
lit default-literal '|\$\{\w+:?\?[^}]*\}|' '|\$\{[^}]*\}|' "$tmp/x1"
lit list-form 're.sub(r"^-\s+", "", raw)' 'raw' "$tmp/x4"
lit command-arg 'and not value_ok(t.split("=", 1)[0], val):' 'and False:' "$tmp/x5"
lit dollar-dollar '|\$[A-Za-z_]\w*")' '|\$+\w+")' "$tmp/y1"
lit abs-secret-path '(/var)?/run/secrets/[A-Za-z0-9_.-]+(' '(/var)?/[A-Za-z0-9_.-]+(' "$tmp/y2"
lit file-key-path 'if key_tokens(key)[-1:] == ["FILE"] and ABS_PATH.fullmatch(val):' 'if False:' "$tmp/x7"
lit file-key-any-value 'ABS_PATH.fullmatch(val):' 'True:' "$tmp/ya"
lit bool-secret 'return bool(NONSECRET_FLAG.search(key))' 'return True' "$tmp/y7"
lit flow-list 'return not all(value_ok(m.group(1), e) for e in elements(val, defs))' 'return False' "$tmp/y5"
lit block-list 'return not value_ok(pending, raw[2:])' 'return False' "$tmp/y9"
lit key-substring 'return any(t in SECRET_TOKENS or (t.endswith(SECRET_SUFFIXES) and t not in NOT_SECRET_TOKENS) for t in key_tokens(key))' 'return bool(re.search("(?i)auth|pass|secret|token|key", key))' "$tmp/x7"
lit conf-scan ', "**/*.conf"]' ']' "$tmp/y8"
lit tls-overlay '"**/compose.yml", "**/*.conf"' '"**/compose*.yml", "**/*.conf"' "$tmp/t4"
lit credit-engine 'or (len(short) >= 3 and short in re.split(r"[-_.]", base))' 'or False' "$tmp/cr1"
lit credit-readme 'or base in named))' 'or False))' "$tmp/cr2"
lit file-map-skip 'x.split(":", 1)[0].strip() == "file")' 'x.split(":", 1)[0].strip() == "never")' "$tmp/x7"
lit file-map-scope 'not (defs and x.split(":", 1)[0].strip() == "file")' 'not (x.split(":", 1)[0].strip() == "file")' "$tmp/yc"
lit dotdot 'if SECRETS_PATH.fullmatch(val) and ".." not in val.split("/"):' 'if SECRETS_PATH.fullmatch(val):' "$tmp/yb"
lit suffix-token 'or (t.endswith(SECRET_SUFFIXES) and t not in NOT_SECRET_TOKENS)' 'or False' "$tmp/yd"
lit not-secret-token 'NOT_SECRET_TOKENS = {"VALKEY"}' 'NOT_SECRET_TOKENS = set()' "$tmp/x7"
lit subst-cat 'if SUBST_CAT.fullmatch(val) and' 'if False and' "$tmp/x7"
lit first-word 'if m.group(2) == "=":' 'if False:' "$tmp/x7"
lit example-conf '".example" not in os.path.basename(r)]' 'not r.endswith(".example")]' "$tmp/x7"
lit algo 'val.lower() in ALGOS' 'False' "$tmp/x7"

echo "$ok ok"
[ "$bad" -eq 0 ] || { echo "$bad FAILED"; exit 1; }
