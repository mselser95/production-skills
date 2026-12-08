#!/usr/bin/env bash
# mongo-selftest.sh - hermetic: drives scripts/mongo-check.sh over a scratch copy of the real module,
# ONE MUTATION PER RULE, each must turn exactly its rule RED; the unmutated control must be green.
# Needs bash, python3 and coreutils only. Run it in the pinned CI image, never needs docker.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/mongo-check.sh
if [ -f "$MOD/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
T=$(mktemp -d "${TMPDIR:-/tmp}/mongo-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; total=0; bad=0
# sub FILE OLD NEW [all]: literal replace; refuses to run when OLD is absent (a vacuous mutation).
sub() { local f=$1 old=$2 new=$3 s; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  if [ -n "${4:-}" ]; then s=${s//"$old"/"$new"}; else s=${s/"$old"/"$new"}; fi
  printf '%s\n' "$s" > "$f"; }
fresh() { rm -rf "$T/m"; mkdir -p "$T/m"; cp -R "$MOD/." "$T/m/"; }
# add_case FILE LINE: after the first `exp_alerts: []` line add one more case for the SAME alert whose exp_alerts is LINE ('' = key omitted):
# a case whose exp_alerts the rule tool would read as [] but nobody STATED (omitted, bare, null, ~). Fails when no such anchor exists.
add_case() { local f=$1 line=$2 out="" l ind name="" done_=0 re='^([[:space:]]*)exp_alerts:[[:space:]]*\[\][[:space:]]*$' are='^[[:space:]]*alertname:[[:space:]]*([A-Za-z0-9_]+)'
  while IFS= read -r l || [[ -n $l ]]; do
    out+="$l"$'\n'; [[ $l =~ $are ]] && name="${BASH_REMATCH[1]}"
    if ((done_ == 0)) && [[ $l =~ $re ]]; then ind="${BASH_REMATCH[1]}"; done_=1
      out+="${ind%??}- eval_time: 1m"$'\n'"${ind}alertname: $name"$'\n'; [[ -z $line ]] || out+="${ind}${line}"$'\n'; fi
  done <"$f"
  [[ $done_ == 1 && -n $name ]] || { echo "add_case: no quiet case in $f" >&2; return 1; }
  printf '%s' "$out" >"$f"; }
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` (the number of cases the full run counts as ok, counted by the SAME mut/bmut calls that drive it, with the
# same --manifest gate) and exit before any case executes; the repo-side guard compares it with the assembled run. Unset, nothing here changes.
CNT=${SELFTEST_COUNT_ONLY:-}
if [ -z "$CNT" ]; then
out=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$MOD" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q '^FAIL 0$' <<<"$out"; then echo "PASS control: real module is green"; else echo "FAIL control: $out" | head -n 8; bad=1; fi
fi
mut() { # mut RULE 'shell mutation'
  total=$((total+1)); [ -z "$CNT" ] || return 0; fresh
  if ! (cd "$T/m" && eval "$2") 2>"$T/err"; then echo "FAIL $1: mutation did not apply: $(head -c 150 "$T/err")"; bad=1; return; fi
  o=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$T/m" 2>&1)
  if grep -q "^FAIL $1:" <<<"$o"; then pass=$((pass+1)); echo "RED  $1"; else echo "FAIL $1: stayed green"; bad=1; fi
}
mutm() { # mutm RULE 'finding text' 'shell mutation': like mut, and one finding of the rule must carry that exact text (the right line went red, not another one of the rule)
  total=$((total+1)); [ -z "$CNT" ] || return 0; fresh
  if ! (cd "$T/m" && eval "$3") 2>"$T/err"; then echo "FAIL $1: mutation did not apply: $(head -c 150 "$T/err")"; bad=1; return; fi
  o=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$T/m" 2>&1)
  f=$(grep -F "FAIL $1: " <<<"$o" || true)
  if grep -qF -- "$2" <<<"$f"; then pass=$((pass+1)); echo "RED  $1 ($2)"; else echo "FAIL $1: no finding carrying '$2'"; bad=1; fi
}
keep() { # keep 'shell edit': a LEGITIMATE edit; the check must stay green (guards a rule against false reds)
  total=$((total+1)); [ -z "$CNT" ] || return 0; fresh
  if ! (cd "$T/m" && eval "$1") 2>"$T/err"; then echo "FAIL keep: edit did not apply: $(head -c 150 "$T/err")"; bad=1; return; fi
  o=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$T/m" 2>&1)
  if grep -q '^FAIL 0$' <<<"$o"; then pass=$((pass+1)); echo "GREEN ok-edit"; else echo "FAIL keep: a legitimate edit went red: $(head -n 2 <<<"$o" | head -c 200)"; bad=1; fi
}
[ -z "$MANI" ] || mut MODULE-JSON    'sub module.json "\"language\": \"mongodb\"" "\"language\": \"sql\""'
mut PIN-LOCK       'sub mongo/image.lock "mongo.tag = 8.0.34" "mongo.tag = latest"'
mut PIN-LOCK       'sub mongo/image.lock "mongo.digest = sha256:b992" "mongo.digest = sha256:zz"'
mut PIN-COMPOSE    'sub mongo/compose.yml "8.0.34@" "8.0.33@"'
mut MIGRATION-LINT 'printf "db.getSiblingDB(\"app\").dropDatabase();\n" > mongo/migrations/0002_bad.js'
mut MIGRATION-LINT 'printf "db.getSiblingDB(\"app\").items.dropIndex(\"sku_1\");\n" > mongo/migrations/0002_drop_declared.js'
mut MIGRATION-LINT 'rm scripts/mongo_migration_lint.py'
[ -z "$MANI" ] || mut PLACEMENT-PREFIX 'mkdir -p scripts/tests/js-lint-fixtures/bad && printf "x\n" > scripts/tests/js-lint-fixtures/bad/x.js'
mut REPO-YAML      'printf "units:\n  - id: other\n    kind: database\n    language: mongodb\n    path: mongo\n    meta:\n      id: mongo\n" > repo.yaml'
mut REPO-YAML      'printf "units: []\n" > repo.yaml && rm scripts/repo_units.py'
mut STALE          'sub mongo/image.lock "verified_utc = 2026-12-04" "verified_utc = 2020-01-01"'
mut CONF-AUTH      'sub mongo/conf/mongod.conf "authorization: enabled" "authorization: disabled"'
mut CONF-TLS       'sub mongo/conf/mongod.conf "mode: requireTLS" "mode: allowTLS"'
mut CONF-NOSCRIPT  'sub mongo/conf/mongod.conf "javascriptEnabled: false" "javascriptEnabled: true"'
mut CONF-KEYFILE   'sub mongo/conf/mongod.conf "  keyFile:" "  #keyFile:"'
mut NO-PORTS       'sub mongo/compose.yml "  mongo-init:" "    ports: [\"27017:27017\"]
  mongo-init:"'
mut HEALTHCHECK    'sub mongo/compose.yml isWritablePrimary ok all'
mut HARDENING      'sub mongo/compose.yml "read_only: true" "read_only: false" all'
mut SECRET-ENV     'sub mongo/compose.yml "      HOME: /tmp" "      HOME: /tmp
      MONGO_PASSWORD: hunter2x"'
mut SECRET-TREE    'printf "mongodb://app:s3cretpw@host/app\n" > mongo/leak.txt'
mut ROLES-SET      'sub mongo/bootstrap/10-roles.js "[\"readonly\"," "[\"readonlyx\","'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js "\"remove\"]" "\"remove\", \"createIndex\"]"'
mut ROLES-MIGRATOR 'sub mongo/bootstrap/10-roles.js "\"listIndexes\"]," "\"listIndexes\", \"dropDatabase\"],"'
mut SCHEMA         'sub mongo/schemas/items.json "\"additionalProperties\": false" "\"additionalProperties\": true"'
mut SCHEMA         'sub mongo/schemas/items.json "\"bsonType\": \"int\", \"minimum\": 0" "\"bsonType\": \"int\", \"minimum\": 0, \"\$ref\": \"x\""'
mut QUERIES        'sub mongo/queries/items.json "\"maxExaminedPerReturned\": 10" "\"maxExaminedPerReturned\": 5000"'
mut QUERIES        'sub mongo/gates/explain-check.js COLLSCAN COLLSCN all'
mut MIGRATION-NAME 'mv mongo/migrations/0001_items.js mongo/migrations/1_items.js'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js "[{ role: \"appRW\", db: \"admin\" }]" "[{ role: \"appRW\", db: \"admin\" }, { role: \"root\", db: \"admin\" }]"'
mut QUERIES        'printf "{\"maxExaminedPerReturned\":10,\"queries\":[]}" > mongo/queries/items.json'
mut CLIENT-DEFAULTS 'sub mongo/CLIENT.md "w=majority&readConcernLevel" "w=1&readConcernLevel"'
mut CLIENT-DEFAULTS 'sub mongo/CLIENT.md "w=majority" "w=1" all'
mut UNKNOWN-METRIC 'sub mongo/observability/alerts/mongo.rules.yml "expr: mongodb_up == 0" "expr: mongodb_bogus_total == 0"'
mut ORPHAN-METRIC  'printf "mongodb_orphan_x   # nobody uses me\n" >> mongo/observability/required-metrics.txt'
mut NO-FIRING-TEST 'sub mongo/observability/alerts/mongo.rules.test.yml "alertname: MongoDown" "alertname: MongoDownX" all'
mut NO-QUIET-TEST  'sub mongo/observability/alerts/mongo.rules.test.yml "exp_alerts: []" "exp_alerts: [{}]" all'
# an exp_alerts nobody STATED (omitted, bare, null, ~) is one finding per alert; [ ] and a trailing comment are still a quiet case
mut NO-QUIET-TEST  'add_case mongo/observability/alerts/mongo.rules.test.yml ""'
mut NO-QUIET-TEST  'add_case mongo/observability/alerts/mongo.rules.test.yml "exp_alerts:"'
mut NO-QUIET-TEST  'add_case mongo/observability/alerts/mongo.rules.test.yml "exp_alerts: null"'
mut NO-QUIET-TEST  'add_case mongo/observability/alerts/mongo.rules.test.yml "exp_alerts: ~"'
mut NO-QUIET-TEST  'add_case mongo/observability/alerts/mongo.rules.test.yml "exp_alerts: # nothing"'
keep 'sub mongo/observability/alerts/mongo.rules.test.yml "exp_alerts: []" "exp_alerts: [ ]" all'
keep 'sub mongo/observability/alerts/mongo.rules.test.yml "exp_alerts: []" "exp_alerts: []  # quiet" all'
keep 'sub mongo/observability/alerts/mongo.rules.test.yml "exp_alerts: []" "exp_alerts: [] # quiet" all'
mut ANNOTATION     'sub mongo/observability/alerts/mongo.rules.yml "summary:" "sumary:"'
mut RUNBOOK-ANCHOR 'sub mongo/observability/RUNBOOK.md "## MongoDown" "## MongoDownn"'
mut RUNBOOK-BACKUP 'sub mongo/observability/RUNBOOK.md "--oplog" "--nope" all'
mut EXPORTER-PIN   'sub mongo/compose.observability.yml "sha256:9703" "sha256:9704"'
mut EXPORTER-HARDENING 'sub mongo/compose.observability.yml "    user: \"65534:65534\"" ""'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js "[\"app\", process.env.APP_PW, [{ role: \"appRW\", db: \"admin\" }]]" "[\"app\", String(process.env.APP_PW), [{ role: \"appRW\", db: \"admin\" }, { role: \"root\", db: \"admin\" }]]"'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js "createRole({ role: name, privileges, roles: [] })" "createRole({ role: name, privileges, roles: [{ role: \"readWriteAnyDatabase\", db: \"admin\" }] })"'
mut ROLES-APP      'printf "admin.grantRolesToUser(\"app\", [{ role: \"root\", db: \"admin\" }]);\n" >> mongo/bootstrap/10-roles.js'
mut CLIENT-DEFAULTS 'sub mongo/CLIENT.md "&w=majority&" "&W=1&"'
mut CLIENT-DEFAULTS 'sub mongo/CLIENT.md "timeoutMS=5000&server" "timeoutMS=0&server"'
mut CLIENT-DEFAULTS 'sub mongo/CLIENT.md "&retryReads=true" "&w=majority"'
mut QUERIES        'sub mongo/queries/items.json "\"name\": \"recent-by-qty\"" "\"name\": \"by-sku\""'
mut QUERIES        'sub mongo/indexes/items.json "\"name\": \"qty_1_createdAt_-1\"" "\"name\": \"sku_1\""'
mut QUERIES        'sub mongo/indexes/items.json "\"key\": { \"qty\": 1, \"createdAt\": -1 }" "\"key\": { \"sku\": 1 }"'
mut CONF-PROFILER  'sub mongo/conf/mongod.conf "mode: slowOp" "mode: off"'
mut CONF-PROFILER  'sub mongo/conf/mongod.conf "slowOpThresholdMs: 100" "slowOpThresholdMs: 5000"'
mut TIME-LIMIT     'sub mongo/bootstrap/15-limits.js "readOperations: 30000" "readOperations: 0"'
# heredocs: only a BODY is ignored. A harmless heredoc of any spelling (backslash-quoted, digit, tab-stripped delimiter), a here-string and an arithmetic shift stay green;
# the required chmod sitting only inside a body (a decoy) is red, in each spelling
keep 'sub mongo/bootstrap/backup.sh "set -euo pipefail" "set -euo pipefail
cat <<\\EOD >/dev/null
x
EOD"'
keep 'sub mongo/bootstrap/backup.sh "set -euo pipefail" "set -euo pipefail
cat <<1 >/dev/null
x
1"'
keep 'sub mongo/bootstrap/backup.sh "set -euo pipefail" "set -euo pipefail
cat <<-EOD >/dev/null
	x
	EOD"'
keep 'sub mongo/bootstrap/backup.sh "set -euo pipefail" "set -euo pipefail
cat <<< ok >/dev/null"'
keep 'sub mongo/bootstrap/init.sh "set -euo pipefail" "set -euo pipefail
n=\$((1 << 2)); (( n <<= 1 ))"'
keep 'sub mongo/bootstrap/tls-init.sh "umask 077" "umask 077
cat > san0.ext <<EOF
subjectAltName=DNS:mongo
EOF"'
for sp in '<<\\EOD' '<<1' '<<-EOD'; do
  mutm BACKUP "must chmod 0644 the stamp" 'sub mongo/bootstrap/backup.sh "  chmod 0644 \"\$OUT/backup_last_success.prom.tmp\"" "  cat '"$sp"' >/dev/null
chmod 0644 \"\$OUT/backup_last_success.prom.tmp\"
'"${sp#<<}"'"'
done
# the init service lists its secrets as a YAML block list: legitimate, stays green; and a block list that drops a needed secret is red
keep 'sub mongo/compose.yml "secrets: [mongo_ca, mongo_root_password, mongo_app_password, mongo_readonly_password, mongo_migrator_password, mongo_monitor_password, mongo_backup_password]" "secrets:
      - mongo_ca
      - mongo_root_password
      - mongo_app_password
      - mongo_readonly_password
      - mongo_migrator_password
      - mongo_monitor_password
      - mongo_backup_password"'
mut BACKUP         'sub mongo/compose.yml "secrets: [mongo_ca, mongo_root_password, mongo_app_password, mongo_readonly_password, mongo_migrator_password, mongo_monitor_password, mongo_backup_password]" "secrets:
      - mongo_ca
      - mongo_root_password
      - mongo_app_password
      - mongo_readonly_password
      - mongo_migrator_password
      - mongo_monitor_password"'
mut TIME-LIMIT     'sub mongo/bootstrap/init.sh "--file /bootstrap/15-limits.js" "--file /bootstrap/migrate.js"'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js "{ role: \"backup\", db: \"admin\" }, { role: \"backupNoLimit\"" "{ role: \"backup\", db: \"admin\" }, { role: \"root\", db: \"admin\" }, { role: \"backupNoLimit\""'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js "{ role: \"backupNoLimit\", db: \"admin\" }]]" "{ role: \"root\", db: \"admin\" }]]"'
mut BACKUP         'sub mongo/bootstrap/backup.sh "    --oplog --gzip" "    --gzip"'
mut BACKUP         'sub mongo/bootstrap/backup.sh "mongodump --config \"\$cfg\"" "mongodump -p hunter2 --config \"\$cfg\""'
mut BACKUP         'sub mongo/compose.yml "profiles: [\"backup\"]" "profiles: [\"other\"]"'
mut UNKNOWN-METRIC 'sub mongo/observability/alerts/mongo.rules.yml "expr: time() - mongo_backup_last_success_timestamp_seconds" "expr: time() - mongo_backup_bogus_seconds"'
mut ORPHAN-METRIC  'printf "mongo_unused_external_x   # nobody uses me\n" >> mongo/observability/external-metrics.txt'
mut NO-FIRING-TEST 'sub mongo/observability/alerts/mongo.rules.test.yml "alertname: MongoBackupStale" "alertname: MongoBackupStaleX" all'
mut RUNBOOK-ANCHOR 'sub mongo/observability/RUNBOOK.md "## MongoBackupStale" "## MongoBackupStalee"'
mut README-SETTINGS 'sub mongo/README.md "defaultMaxTimeMS" "defaultMaxTime" all'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js ", { role: \"backupNoLimit\", db: \"admin\" }]]" "]]"'
mut BACKUP         'sub mongo/bootstrap/10-roles.js "actions: [\"bypassDefaultMaxTimeMS\"]" "actions: [\"find\"]"'
mut BACKUP         'sub mongo/bootstrap/backup.sh "  printf \"password:" "  printf \"mongo_backup_last_success_timestamp_seconds 1\\n\" > /tmp/early
  printf \"password:"'
mut BACKUP         'sub mongo/bootstrap/backup.sh "    --oplog --gzip" "    --gzip # --oplog"'
mut BACKUP         'sub mongo/compose.yml "secrets: [mongo_ca, mongo_backup_password]" "secrets: [mongo_ca]"'
# heredoc decoy (reviewer hole): the real stamp write replaced by a heredoc body that merely contains the mongodump/printf text
mut BACKUP         'sub mongo/bootstrap/backup.sh "  printf '"'"'mongo_backup_last_success_timestamp_seconds %s\\n'"'"' \"\$(date +%s)\" > \"\$OUT/backup_last_success.prom.tmp\"" "  cat <<EOD >/dev/null
mongodump --oplog
printf '"'"'mongo_backup_last_success_timestamp_seconds %s\\n'"'"'
EOD
  : > \"\$OUT/backup_last_success.prom.tmp\""'
# the init service loses a password init.sh reads (reviewer hole): only the mongo-backup service was parsed
mut BACKUP         'sub mongo/compose.yml "mongo_monitor_password, mongo_backup_password]" "mongo_monitor_password]"'
mut BACKUP         'sub mongo/bootstrap/backup.sh "chmod 0644" "chmod 0600"'
mut TIME-LIMIT     'sub mongo/bootstrap/init.sh "mongosh \"\${T[@]}\" --file /bootstrap/15-limits.js" "# mongosh \"\${T[@]}\" --file /bootstrap/15-limits.js"'
mut TIME-LIMIT     'sub mongo/bootstrap/15-limits.js "featureCompatibilityVersion" "fcvX" all'
# honest variants of the backup service's secrets (decided on the parsed structure, not the text): all stay green
BKS='secrets: [mongo_ca, mongo_backup_password]'
keep 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca, mongo_backup_password, extra_config]"'
keep 'sub mongo/compose.yml "'"$BKS"'" "secrets:
    - mongo_backup_password
    - mongo_ca"'
keep 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca,
        mongo_backup_password,
      ]"'
keep 'sub mongo/compose.yml "'"$BKS"'" "secrets:
      - source: mongo_ca
      - source: \"mongo_backup_password\"
        mode: 0400"'
keep 'sub mongo/compose.yml "'"$BKS"'" "secrets: [\"mongo_ca\", '"'"'mongo_backup_password'"'"']   # the two it needs"'
keep 'sub mongo/compose.yml "'"$BKS"'" "secrets:
      - target: ca
        source: mongo_ca
      - target: pw
        source: mongo_backup_password"'
keep 'sub mongo/compose.yml "  mongo-backup:" "  \"mongo-backup\":"'
keep 'sub mongo/bootstrap/init.sh "export ROOT_PW" "true; export ROOT_PW"'
keep 'sub mongo/bootstrap/tls-init.sh "\"mongo_\${r}_password\"; done" "\"mongo_\$r\"_password; done"'
mutm BACKUP "tls-init.sh must create the backup password" 'sub mongo/bootstrap/tls-init.sh "\"mongo_\${r}_password\"; done" "mongo_\$r_password; done"'
keep 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat" "X=\"a #b\"; BAK_PW=\$(cat"'
mutm BACKUP "reads mongo_backup_password into BAK_PW but it is not exported" 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat" "X=\"a #b\"; BAK_PW=\$(cat" && sub mongo/bootstrap/init.sh "MON_PW BAK_PW" "MON_PW"'
mutm BACKUP "service mongo-backup mounts mongo_ secrets that compose.yml does not declare" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca, mongo_backup_password, mongo_undeclared]"'
# ... a declared mongo_ secret that is not its own is a leak, whatever its name ends with; a flow list of maps is refused in plain words
mutm BACKUP "it also mounts ['mongo_root_password']" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca, mongo_backup_password, mongo_root_password]"'
mutm BACKUP "it also mounts ['mongo_exporter_env']" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca, mongo_backup_password, mongo_exporter_env]" && printf "  mongo_exporter_env: { file: ./exporter.env }\n" >> mongo/compose.yml'
mutm BACKUP "does not follow a flow list of {source: ...} maps in mongo-backup" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [{source: mongo_ca}, {source: mongo_backup_password}]"'
mutm BACKUP "does not follow \`extends:\`" 'sub mongo/compose.yml "  mongo-backup:" "  mongo-backup:
    extends: mongo-init"'
# init.sh and the init service must agree by name; a read the check cannot classify is one plain finding
mutm BACKUP "mounts secrets that init.sh never reads" 'sub mongo/bootstrap/init.sh "; BAK_PW=\$(cat \"\$S/mongo_backup_password\")" ""'
mutm BACKUP "reads mongo_monitor_password into MON_PW but it is not exported" 'sub mongo/bootstrap/init.sh "export ROOT_PW APP_PW RO_PW MIG_PW MON_PW BAK_PW" "export ROOT_PW APP_PW RO_PW MIG_PW BAK_PW"'
mutm BACKUP "reads mongo_monitor_password into MON_PW but it is not exported or not used through process.env" 'sub mongo/bootstrap/10-roles.js "process.env.MON_PW" "process.env.OTHER_PW" all'
mutm BACKUP "reads mongo_backup_password into BAK_PW but it is not exported" 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat \"\$S/mongo_backup_password\")" "BAK_PW=\"\$(cat \"\$S/mongo_backup_password\")\"" && sub mongo/bootstrap/init.sh "MON_PW BAK_PW" "MON_PW"'
mutm BACKUP "reads mongo_backup_password into BAK_PW but it is not exported" 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat \"\$S/mongo_backup_password\")" "BAK_PW=\$(<\"\$S/mongo_backup_password\")" && sub mongo/bootstrap/init.sh "MON_PW BAK_PW" "MON_PW"'
keep 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat \"\$S/mongo_backup_password\")" "BAK_PW=\"\$(cat \"\$S/mongo_backup_password\")\""'
keep 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat \"\$S/mongo_backup_password\")" "BAK_PW=\$(<\"\$S/mongo_backup_password\")"'
mutm BACKUP "read secrets as VAR=\$(cat" 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat \"\$S/mongo_backup_password\")" "read -r BAK_PW < \"\$S/mongo_backup_password\""'
# decoys: a statement that must RUN, present only inside a heredoc body or an echo
mutm TIME-LIMIT "does not run bootstrap/15-limits.js with mongosh (outside any heredoc body)" 'sub mongo/bootstrap/init.sh "mongosh \"\${T[@]}\" --file /bootstrap/15-limits.js" "cat <<EOD >/dev/null
mongosh --file /bootstrap/15-limits.js
EOD"'
mutm BACKUP "mounts secrets that init.sh never reads" 'sub mongo/bootstrap/init.sh "BAK_PW=\$(cat \"\$S/mongo_backup_password\")" "cat <<EOD >/dev/null
BAK_PW=\$(cat \"\$S/mongo_backup_password\")
EOD"'
mutm BACKUP "tls-init.sh must create the backup password" 'sub mongo/bootstrap/tls-init.sh "for r in root app readonly migrator monitor backup; do" "echo \"for r in root backup; do\"
for r in root app readonly migrator monitor; do"'
mutm BACKUP "tls-init.sh must create the backup password" 'sub mongo/bootstrap/tls-init.sh "for r in root app readonly migrator monitor backup; do" "cat <<EOD >/dev/null
for r in root app readonly migrator monitor backup; do
EOD
for r in root app readonly migrator monitor; do"'
# honest shapes of the same statements stay green
keep 'sub mongo/bootstrap/init.sh "--file /bootstrap/15-limits.js" "--file /bootstrap/15-limits.js || exit 1"'
keep 'sub mongo/bootstrap/init.sh "mongosh \"\${T[@]}\" --file /bootstrap/15-limits.js" "mongosh \"\${T[@]}\" \\
  --file /bootstrap/15-limits.js"'
keep 'sub mongo/bootstrap/tls-init.sh "for r in root app readonly migrator monitor backup; do" "for role in root app readonly migrator monitor backup
do" && sub mongo/bootstrap/tls-init.sh "\"mongo_\${r}_password\"; done" "\"mongo_\${role}_password\"
done"'
# the healthcheck test: string, flow list or block list all pass; one that no longer asks for the primary is red even when a comment names it
keep 'sub mongo/compose.yml "      test: [\"CMD-SHELL\", \"mongosh --quiet --tls --tlsCAFile /run/secrets/mongo_ca --host localhost --eval '"'"'quit(db.hello().isWritablePrimary ? 0 : 1)'"'"'\"]" "      test:
        - CMD-SHELL
        - mongosh --quiet --tls --tlsCAFile /run/secrets/mongo_ca --host localhost --eval quit(db.hello().isWritablePrimary ? 0 : 1)"'
mutm HEALTHCHECK "the mongo service needs a healthcheck whose test uses isWritablePrimary" 'sub mongo/compose.yml "db.hello().isWritablePrimary ? 0 : 1" "db.hello().ok ? 0 : 1"'
# ---- the migration lint (scripts/mongo_migration_lint.py): one bad and one good fixture per rule, the tokeniser's evasions, mutants of the lint itself ----
LINT="$MOD/scripts/mongo_migration_lint.py"; FXD="$MOD/scripts/tests/mongo-js-lint-fixtures"; DECL=(--declared "$MOD/mongo/indexes/items.json")
# lintc NAME EXPECT FILE... : EXPECT is a rule name (exit 1 and `FAIL <rule> `), `clean` (exit 0, no FAIL), or `exit:N`
lintc() { local name=$1 want=$2; shift 2; total=$((total+1)); [ -z "$CNT" ] || return 0; local o rc
  o=$(python3 -B -I "$LINT" "${DECL[@]}" "$@" 2>&1); rc=$?
  case $want in
    clean) [ "$rc" = 0 ] && ! grep -q '^FAIL ' <<<"$o" && { pass=$((pass+1)); echo "RED  lint: $name"; return; };;
    exit:*) [ "$rc" = "${want#exit:}" ] && { pass=$((pass+1)); echo "RED  lint: $name"; return; };;
    warn:*) [ "$rc" = 0 ] && grep -q "^WARN ${want#warn:} " <<<"$o" && ! grep -q '^FAIL ' <<<"$o" && { pass=$((pass+1)); echo "RED  lint: $name"; return; };;
    *) [ "$rc" = 1 ] && grep -q "^FAIL $want " <<<"$o" && { pass=$((pass+1)); echo "RED  lint: $name"; return; };;
  esac
  bad=1; echo "FAIL lint: $name (wanted $want, rc $rc): $(head -n 2 <<<"$o" | head -c 240)"; }
# lintm NAME 'old' 'new' EXPECT FILE : the lint with ONE edit must now fail the expectation the real lint meets (the fixture is what notices the edit)
# lm_apply NAME OLD NEW FILE: the lint with ONE edit applied to a copy placed like the real one; sets LM_O / LM_RC; returns 1 when the edit did not apply
lm_apply() { local d="$T/lintm.$total" ; mkdir -p "$d"; LM_M="$d/mongo_migration_lint.py"
  python3 -I - "$LINT" "$LM_M" "$2" "$3" <<'PYM' || return 1
import sys
src = open(sys.argv[1]).read()
if sys.argv[3] not in src: sys.exit(1)
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PYM
  LM_O=$(python3 -B -I "$LM_M" "${DECL[@]}" "$4" 2>&1); LM_RC=$?; }
# lm_judge WANT: 0 = the mutant changed the verdict (killed), 1 = it still gives the real verdict (survived), 2 = it crashed (harness failure, not a kill)
lm_judge() { local want=$1
  if grep -q "Traceback" <<<"$LM_O" || { [ "$LM_RC" != 0 ] && [ "$LM_RC" != 1 ]; }; then return 2; fi
  if [ "$want" = clean ]; then [ "$LM_RC" != 0 ] && return 0; return 1; fi
  { [ "$LM_RC" != 1 ] || ! grep -q "^FAIL $want " <<<"$LM_O"; } && return 0; return 1; }
LM_CTL=0
# the CONTROL: the unmutated copy, placed the same way, must give the right verdict on every fixture of the pair list and on every good fixture; else the harness is broken and no mutant row is judged
lm_control() { total=$((total+1)); [ -z "$CNT" ] || return 0; local d="$T/lintm.ctl" f bad_=0 pr; mkdir -p "$d"; cp "$LINT" "$d/mongo_migration_lint.py"
  for pr in $PAIRS; do f="$FXD/bad/${pr%%:*}.js"; w=${pr#*:}; case $w in warn:*) continue;; esac
    o=$(python3 -B -I "$d/mongo_migration_lint.py" "${DECL[@]}" "$f" 2>&1); grep -q "^FAIL $w " <<<"$o" || { bad_=1; echo "control: $f lost $w"; }; done
  for f in "$FXD"/good/*.js; do o=$(python3 -B -I "$d/mongo_migration_lint.py" "${DECL[@]}" "$f" 2>&1); rc=$?; [ "$rc" = 0 ] || { bad_=1; echo "control: $f is not clean"; }; done
  if [ "$bad_" = 0 ]; then LM_CTL=1; pass=$((pass+1)); echo "RED  lint mutants: the unmutated copy gives the right verdict on every fixture (control)"; else bad=1; echo "FAIL lint mutants: the mutation harness is broken (control)"; fi; }
lintm() { local name=$1 old=$2 new=$3 want=$4 file=$5; total=$((total+1)); [ -z "$CNT" ] || return 0
  [ "$LM_CTL" = 1 ] || { bad=1; echo "FAIL lint mutant: $name: the control failed, so no row is judged"; return; }
  lm_apply "$name" "$old" "$new" "$file" || { bad=1; echo "FAIL lint mutant: $name: the edit did not apply"; return; }
  lm_judge "$want"; case $? in 0) pass=$((pass+1)); echo "RED  lint mutant: $name";; 2) bad=1; echo "FAIL lint mutant: $name crashed (rc $LM_RC): $(tail -n 1 <<<"$LM_O" | head -c 160)";; *) bad=1; echo "FAIL lint mutant: $name stayed green";; esac; }
# the self-check row: an edit that applies but changes nothing must be reported as SURVIVED (so the judge can tell a dead mutant from a live one)
lintm_selfcheck() { total=$((total+1)); [ -z "$CNT" ] || return 0
  lm_apply selfcheck 'MIN_REASON = 10' 'MIN_REASON = 10' "$FXD/bad/suppression_reason_too_short.js" || { bad=1; echo "FAIL lint mutants: self-check: the no-op edit did not apply"; return; }
  lm_judge NO-REASON; if [ $? = 1 ]; then pass=$((pass+1)); echo "RED  lint mutants: a no-op edit is reported as survived (self-check)"; else bad=1; echo "FAIL lint mutants: self-check: a no-op edit was not reported as survived"; fi; }
PAIRS="suppression_cannot_admit_require:FORBIDDEN-IDENTIFIER suppression_cannot_admit_fs:FORBIDDEN-IDENTIFIER suppression_cannot_admit_process:FORBIDDEN-IDENTIFIER suppression_names_an_unsuppressible_rule:BAD-SUPPRESSION collection_run_command_drop:DROP-COLLECTION collection_run_command_compact:SERVER-ADMIN command_name_not_a_literal:DYNAMIC-COMMAND bulk_write_delete_many_empty_filter:UPDATE-MANY-UNBOUNDED bulk_write_update_many_without_filter:UPDATE-MANY-UNBOUNDED bulk_write_operations_not_literal:BULKWRITE-UNRESOLVED bulk_write_unknown_operation:UNRECOGNISED-OPERATION root_replica_set_helper:ROOT-IDENTIFIER root_sharding_helper:ROOT-IDENTIFIER root_connection_constructor:ROOT-IDENTIFIER root_connect_function:ROOT-IDENTIFIER root_quit:ROOT-IDENTIFIER root_bare_value:ROOT-IDENTIFIER user_defined_function_call:UNRECOGNISED-OPERATION call_through_another_function:CALL-APPLY-BIND optional_chaining_on_plain_data:OPTIONAL-CHAIN alias_passed_as_an_argument:HANDLE-AS-VALUE destructured_handle_method:HANDLE-AS-VALUE reflect_apply_on_a_handle_method:FORBIDDEN-IDENTIFIER optional_chain_call:OPTIONAL-CHAIN optional_chain_computed:OPTIONAL-CHAIN parenthesised_handle_computed:COMPUTED-MEMBER require_child_process:FORBIDDEN-IDENTIFIER alias_of_load:FORBIDDEN-IDENTIFIER dynamic_import:FORBIDDEN-IDENTIFIER process_exit:FORBIDDEN-IDENTIFIER handle_passed_as_an_argument:HANDLE-AS-VALUE handle_returned_from_a_function:HANDLE-AS-VALUE handle_member_read_without_a_call:HANDLE-AS-VALUE handle_member_bound:CALL-APPLY-BIND database_name_not_a_literal:HANDLE-AS-VALUE template_substitution:TEMPLATE-SUBSTITUTION tagged_template:TEMPLATE-SUBSTITUTION computed_member_on_a_plain_object:COMPUTED-MEMBER free_function_not_on_the_list:UNRECOGNISED-OPERATION constructor_not_on_the_list:UNRECOGNISED-OPERATION this_at_top_level:FORBIDDEN-IDENTIFIER constructor_chain:FORBIDDEN-IDENTIFIER slash_after_postfix_increment:AMBIGUOUS-SYNTAX slash_after_a_control_paren:AMBIGUOUS-SYNTAX regex_literal_after_an_equals_sign:AMBIGUOUS-SYNTAX  division_after_object_literal_hides_the_line:DROP-DATABASE regex_or_division_after_a_closing_brace:AMBIGUOUS-SYNTAX unicode_escape_spells_an_identifier:IDENT-ESCAPE  computed_member_concatenation:COMPUTED-MEMBER computed_member_variable:COMPUTED-MEMBER load_another_script:SERVER-JS  suppression_covers_two_drops_on_one_line:DROP-COLLECTION suppression_unused:UNUSED-SUPPRESSION suppression_reason_too_short:NO-REASON command_drop_indexes_star:DROP-ALL-INDEXES command_drop_indexes_declared:DROP-INDEX-DECLARED admin_command_drop_database:DROP-DATABASE convert_to_capped_method:CONVERT-TO-CAPPED convert_to_capped_command:CONVERT-TO-CAPPED aggregate_out:AGG-WRITE-STAGE aggregate_merge:AGG-WRITE-STAGE reindex:REINDEX unique_index_literal:UNIQUE-INDEX-ON-EXISTING delete_many_trivially_true_filter:UPDATE-MANY-UNBOUNDED update_many_ne_null_filter:UPDATE-MANY-UNBOUNDED majority_without_wtimeout:WRITE-CONCERN-NO-TIMEOUT bracket_access_drop:DROP-COLLECTION unknown_method_on_a_collection:UNRECOGNISED-OPERATION unknown_method_through_an_alias:UNRECOGNISED-OPERATION unknown_command:UNRECOGNISED-OPERATION command_insert_without_concern:WRITE-WITHOUT-CONCERN  background_in_create_indexes_command:warn:BACKGROUND-OPTION background_option:warn:BACKGROUND-OPTION block_comment_before_statement:DROP-DATABASE call_inside_a_template:DROP-DATABASE  collmod_quoted_keys:COLLMOD-VALIDATOR-NO-STAGING collmod_validator_explicit_strict_error:COLLMOD-VALIDATOR-NO-STAGING collmod_validator_no_staging:COLLMOD-VALIDATOR-NO-STAGING  comment_marker_inside_a_string:DROP-DATABASE delete_many_unbounded:UPDATE-MANY-UNBOUNDED drop_all_indexes:DROP-ALL-INDEXES drop_collection_command:DROP-COLLECTION  drop_collection_method:DROP-COLLECTION drop_database:DROP-DATABASE drop_index_declared_by_key:DROP-INDEX-DECLARED drop_index_declared_by_name:DROP-INDEX-DECLARED  drop_index_star:DROP-ALL-INDEXES line_comment_contains_a_block_opener:DROP-DATABASE line_comment_ends_at_newline:DROP-DATABASE regex_literal_looks_like_a_comment:AMBIGUOUS-SYNTAX rename_collection_command:RENAME-COLLECTION  rename_collection_method:RENAME-COLLECTION role_grant:ROLE-USER-CHANGE role_user_change:ROLE-USER-CHANGE server_admin:SERVER-ADMIN server_js_eval:SERVER-JS server_js_where:SERVER-JS  suppression_leaks_to_next_statement:DROP-COLLECTION suppression_unknown_rule:UNKNOWN-RULE suppression_without_reason:NO-REASON suppression_without_reason:DROP-COLLECTION  update_many_unbounded:UPDATE-MANY-UNBOUNDED update_multi_empty_filter:UPDATE-MANY-UNBOUNDED write_concern_weak_w0:WRITE-CONCERN-WEAK write_concern_weak_w1:WRITE-CONCERN-WEAK  write_without_concern:WRITE-WITHOUT-CONCERN"
for pair in $PAIRS; do
  lintc "bad ${pair%%:*} -> ${pair#*:}" "${pair#*:}" "$FXD/bad/${pair%%:*}.js"
done
for g in roots_callbacks_and_injected_data indexing_data_is_fine commands_and_aliases_done_right 0001_all_good decoys_in_comments_and_strings dynamic_options_are_not_judged reads_and_unrelated_names; do lintc "good $g is clean" clean "$FXD/good/$g.js"; done
lintc "the module's own migrations are clean" clean "$MOD/mongo/migrations"
mkdir -p "$T/emptydir"
lintc "a directory with no .js file is a failure, never a pass" NOTHING-SCANNED "$T/emptydir"
lintc "--allow-empty says so and exits 0" exit:0 --allow-empty "$T/emptydir"
lintc "a missing path is a usage error" exit:2 "$T/no-such-dir"
lm_control
lintm_selfcheck
lintm "comments are no longer comments" 'if raw.startswith("//", i):' 'if False:' DROP-DATABASE "$FXD/bad/line_comment_contains_a_block_opener.js"
lintm "template expressions not read as code" 'if raw.startswith("${", j):' 'if False:' DROP-DATABASE "$FXD/bad/call_inside_a_template.js"
lintm "string escapes ignored" 'if raw[j] == "\\" and j + 1 < n:
                    buf.append(raw[j + 1]); j += 2; continue
                buf.append' 'if False:
                    buf.append(raw[j + 1]); j += 2; continue
                buf.append' clean "$FXD/good/decoys_in_comments_and_strings.js"
lintm "a suppression needs no reason" 'if len(reason) < MIN_REASON:' 'if False:' NO-REASON "$FXD/bad/suppression_without_reason.js"
lintm "declared indexes ignored" 'if (nm is not None and nm == d["name"]) or (kd is not None and kd == d["key"]):
                        add("DROP-INDEX-DECLARED", i, "index %s is still declared and the explain gate'"'"'s queries need it" % d["name"]); break
        if name == "dropIndexes":' 'if False:
                        add("DROP-INDEX-DECLARED", i, "index %s is still declared and the explain gate'"'"'s queries need it" % d["name"]); break
        if name == "dropIndexes":' DROP-INDEX-DECLARED "$FXD/bad/drop_index_declared_by_name.js"
lintm "collMod needs no staging" 'if a != "dynamic" and l != "dynamic" and a != "warn" and l != "moderate":' 'if False:' COLLMOD-VALIDATOR-NO-STAGING "$FXD/bad/collmod_validator_no_staging.js"
lintm "a warn action no longer stages" 'a != "warn" and l != "moderate"' 'True' clean "$FXD/good/0001_all_good.js"
lintm "an empty filter is accepted" 'if empty and multi:' 'if False:' UPDATE-MANY-UNBOUNDED "$FXD/bad/update_many_unbounded.js"
lintm "a write concern of w 1 is accepted" 'in ("0", "1"):' 'in ("0",):' WRITE-CONCERN-WEAK "$FXD/bad/write_concern_weak_w1.js"
lintm "a write with a concern is flagged anyway" 'if not wc:' 'if True:' clean "$FXD/good/0001_all_good.js"
lintm "a suppression covers every statement on its line" 'if a[0] == rule and a[1] == sid' 'if a[0] == rule' DROP-COLLECTION "$FXD/bad/suppression_covers_two_drops_on_one_line.js"
lintm "the dropIndexes command is not read" 'if cmd == "dropIndexes":' 'if False:' DROP-ALL-INDEXES "$FXD/bad/command_drop_indexes_star.js"
lintm "convertToCapped accepted" 'if name == "convertToCapped":' 'if False:' CONVERT-TO-CAPPED "$FXD/bad/convert_to_capped_method.js"
lintm "\$out accepted" 'if name in ("$out", "$merge") and' 'if False and' AGG-WRITE-STAGE "$FXD/bad/aggregate_out.js"
lintm "an unknown method passes" 'if nm not in KNOWN_OPS:' 'if False:' UNRECOGNISED-OPERATION "$FXD/bad/unknown_method_on_a_collection.js"
lintm "aliases of the database handle not followed" 'aliases.add(toks[k + 1].text)' 'pass' UNRECOGNISED-OPERATION "$FXD/bad/unknown_method_through_an_alias.js"
lintm "bracket access not normalised" 'toks = normalise_brackets(toks)' 'pass' DROP-COLLECTION "$FXD/bad/bracket_access_drop.js"
lintm "an unknown command passes" 'if cmd is not None and cmd not in known:' 'if False:' UNRECOGNISED-OPERATION "$FXD/bad/unknown_command.js"
lintm "a trivially true filter is bounded" 'or bool(re.fullmatch(' 'or False and bool(re.fullmatch(' UPDATE-MANY-UNBOUNDED "$FXD/bad/delete_many_trivially_true_filter.js"
lintm "majority needs no wtimeout" 'if len(v) == 1 and v[0].text == "majority" and not' 'if False and not' WRITE-CONCERN-NO-TIMEOUT "$FXD/bad/majority_without_wtimeout.js"
lintm "an unused suppression accepted" 'if not a[4]:' 'if False:' UNUSED-SUPPRESSION "$FXD/bad/suppression_unused.js"
lintm "a one-word reason accepted" 'if len(reason) < MIN_REASON:' 'if False:' NO-REASON "$FXD/bad/suppression_reason_too_short.js"
lintm "reIndex accepted" 'if name == "reIndex":' 'if False:' REINDEX "$FXD/bad/reindex.js"
lintm "a unique index on existing data accepted" 'if k_ == "unique":' 'if False:' UNIQUE-INDEX-ON-EXISTING "$FXD/bad/unique_index_literal.js"
lintm "a / after } is not refused" 'if t.kind == "ambig":' 'if False:' AMBIGUOUS-SYNTAX "$FXD/bad/regex_or_division_after_a_closing_brace.js"
lintm "an escape in an identifier is not noticed" 'if t.kind == "punct" and t.text == "\\":' 'if False:' IDENT-ESCAPE "$FXD/bad/unicode_escape_spells_an_identifier.js"
lintm "load() is accepted" 'SERVER_JS_FNS = {"eval", "Function", "mapReduce", "load"}' 'SERVER_JS_FNS = {"eval", "Function", "mapReduce"}' SERVER-JS "$FXD/bad/load_another_script.js"
lintm "a forbidden identifier is accepted" 'if t.text in FORBIDDEN_IDENTS:' 'if False:' FORBIDDEN-IDENTIFIER "$FXD/bad/process_exit.js"
lintm "a constructor outside the list is accepted" 'if prev is not None and prev.text == "new" and t.text not in NEW_ALLOW' 'if False and t.text not in NEW_ALLOW' UNRECOGNISED-OPERATION "$FXD/bad/constructor_not_on_the_list.js"
lintm "call/apply/bind accepted" 'if member and t.text in ("call", "apply", "bind"):' 'if False:' CALL-APPLY-BIND "$FXD/bad/call_through_another_function.js"
lintm "a computed member access is accepted" '            if mem:
' '            if False:
' UNRECOGNISED-OPERATION "$FXD/bad/computed_member_on_a_plain_object.js"
lintm "a template substitution is accepted" 'if t.kind == "tmpl":' 'if False:' TEMPLATE-SUBSTITUTION "$FXD/bad/template_substitution.js"
lintm "a tagged template is not marked" 'if i > i0 and re.match(r"[\w$)\]]", raw[i - 1]):' 'if False:' TEMPLATE-SUBSTITUTION "$FXD/bad/tagged_template.js"
lintm "optional chaining is accepted" 'if t.kind == "punct" and t.text == "?" and k + 1 < n' 'if False and k + 1 < n' OPTIONAL-CHAIN "$FXD/bad/optional_chaining_on_plain_data.js"
lintm "a handle used as a value is accepted" 'if t.kind == "ident" and t.text in roots and k not in decl and not member:' 'if False and t.text in roots and k not in decl and not member:' HANDLE-AS-VALUE "$FXD/bad/handle_passed_as_an_argument.js"
lintm "a handle member read without a call is accepted" '            if not calls:
' '            if False:
' UNRECOGNISED-OPERATION "$FXD/bad/handle_member_read_without_a_call.js"
lintm "a database name that is not a literal is accepted" 'if nm in HANDLE_MAKERS and not (len(args) == 1 and args[0].kind == "str"):' 'if False:' HANDLE-AS-VALUE "$FXD/bad/database_name_not_a_literal.js"
lintm "a const alias is not tracked as a handle" 'roots.add(toks[k + 1].text); decl.add(k + 1)' 'pass' HANDLE-AS-VALUE "$FXD/bad/alias_passed_as_an_argument.js"
lintm "every / is a division" 'if not division:' 'if False:' AMBIGUOUS-SYNTAX "$FXD/bad/regex_literal_after_an_equals_sign.js"
lintm "a ) that closes an if head is a division" 'prev.text == ")" and not prev.ctrl' 'prev.text == ")"' AMBIGUOUS-SYNTAX "$FXD/bad/slash_after_a_control_paren.js"
lintm "a command named by a string is not read" 'string_form = len(first_) == 1 and first_[0].kind == "str"' 'string_form = False' DROP-COLLECTION "$FXD/bad/collection_run_command_drop.js"
lintm "a non-literal command is accepted" 'if not first_ or first_[0].text != "{" or cmd is None:' 'if False:' DYNAMIC-COMMAND "$FXD/bad/command_name_not_a_literal.js"
lintm "bulkWrite operations are not read" 'if name == "bulkWrite" and i > 0 and toks[i - 1].text == ".":' 'if False:' UPDATE-MANY-UNBOUNDED "$FXD/bad/bulk_write_delete_many_empty_filter.js"
lintm "a bulkWrite without a filter is accepted" 'if not fk or is_empty_filter(value_after(body_, fk[0][2])):' 'if False:' UPDATE-MANY-UNBOUNDED "$FXD/bad/bulk_write_update_many_without_filter.js"
lintm "a non-literal bulkWrite array is accepted" 'if not (ops and ops[0].text == "[" and ops[-1].text == "]"):' 'if False:' BULKWRITE-UNRESOLVED "$FXD/bad/bulk_write_operations_not_literal.js"
lintm "an unknown root identifier is accepted" 'if not member and not is_key and k not in bind and k not in decl and t.text not in allowed_roots' 'if False and not is_key and k not in bind and k not in decl and t.text not in allowed_roots' ROOT-IDENTIFIER "$FXD/bad/root_replica_set_helper.js"
lintm "a suppression of an unsuppressible rule is honoured" 'if rule in UNSUPPRESSIBLE:' 'if False:' BAD-SUPPRESSION "$FXD/bad/suppression_names_an_unsuppressible_rule.js"
lintm "a user-defined function may be called" 'if t.text not in KEYWORD_HEADS and t.text not in FREE_ALLOW and t.text not in roots and t.text not in FORBIDDEN_IDENTS and not (prev is not None and prev.text == "function"):' 'if False:' UNRECOGNISED-OPERATION "$FXD/bad/user_defined_function_call.js"
lintm "a declared name is not a root" 'allowed_roots = FREE_ALLOW | GLOBAL_ROOTS | INJECTED_ROOTS | JS_KEYWORDS | names' 'allowed_roots = FREE_ALLOW | GLOBAL_ROOTS | INJECTED_ROOTS | JS_KEYWORDS' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "the injected DECLARED is not a root" 'INJECTED_ROOTS = {"DECLARED"}' 'INJECTED_ROOTS = set()' clean "$FXD/good/roots_callbacks_and_injected_data.js"
[ -z "$CNT" ] || { echo "would run: $total ok"; exit 0; }   # every mut call ends in one ok when green
echo "mongo-selftest: $pass ok (mutations RED of $total)"
[ "$bad" = 0 ] && [ "$pass" = "$total" ]
