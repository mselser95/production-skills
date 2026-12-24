#!/usr/bin/env bash
# mongo-selftest-core.sh - hermetic: drives scripts/mongo-check.sh over a scratch copy of the real module,
# ONE MUTATION PER RULE, each must turn exactly its rule RED; the unmutated control must be green.
# Needs bash, python3 and coreutils only. Run it in the pinned CI image, never needs docker.
# PARTS (CI): MONGO_SELFTEST_PART=a|b|c|d runs only the cases registered after its `part <x>` marker below (every case belongs to exactly one part, by construction: a case takes
# the part current where its call stands). Unset = every case, which is what a generated repo's `make verify` runs. scripts/tests/mongo-{a,b,c,d}-selftest.sh (repo-side) drive
# the parts and check that the three own every case once (MONGO_SELFTEST_OWNERS=1 with SELFTEST_COUNT_ONLY=1 lists `owner <case> <part>` for every case).
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/mongo-check.sh
if [ -f "$MOD/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
T=$(mktemp -d "${TMPDIR:-/tmp}/mongo-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; total=0; bad=0
# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (unchanged when old is empty or absent). bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale; prefix/suffix cuts do not.
sub1_() { if [ -n "$2" ] && case $1 in *"$2"*) true;; *) false;; esac; then REPLY=${1%%"$2"*}$3${1#*"$2"}; else REPLY=$1; fi; }
# suball_ <text> <old> <new>: the same for every occurrence (same cost reason).
suball_() { local t=$1 out=; if [ -n "$2" ]; then while case $t in *"$2"*) :;; *) false;; esac; do out=$out${t%%"$2"*}$3; t=${t#*"$2"}; done; fi; REPLY=$out$t; }
# sub FILE OLD NEW [all]: literal replace; refuses to run when OLD is absent (a vacuous mutation).
sub() { local f=$1 old=$2 new=$3 s; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  if [ -n "${4:-}" ]; then suball_ "$s" "$old" "$new"; else sub1_ "$s" "$old" "$new"; fi; s=$REPLY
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
PART=${MONGO_SELFTEST_PART:-}
case "$PART" in ""|a|b|c|d) ;; *) echo "FAIL harness: MONGO_SELFTEST_PART='$PART' is not a, b, c or d"; exit 2 ;; esac
CURPART=a; owner=(); idx=0
CTL_PART=a; HOOK_PART=a   # the two cases that are not a mut/keep/lint call: the control (not counted) and the count hook
part() { CURPART=$1; }   # every case registered after this line belongs to part $1
owns() { [ -z "$PART" ] || [ "$PART" = "$1" ]; }
# claim_: register the next case with the current part and count it; returns 1 when this run does not execute it (another part's, or count mode)
claim_() { idx=$((idx+1)); owner[idx]=$CURPART; owns "$CURPART" || return 1; total=$((total+1)); [ -z "$CNT" ]; }
if [ -z "$CNT" ] && owns "$CTL_PART"; then
out=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$MOD" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q '^FAIL 0$' <<<"$out"; then echo "PASS control: real module is green"; else echo "FAIL control: $out" | head -n 8; bad=1; fi
fi
# Bounded parallel fan-out (SELFTEST_JOBS, default 6) for mut, mutm, keep, lintc and lintm: the parent counts the case (total, CNT) and reruns the calling helper in a
# background worker whose scratch is its own $T/w<k> (pass and bad counted there, reported in $T/s<k>); flush_ waits and prints the outputs in registration order.
JOBS=${SELFTEST_JOBS:-6}; WORKER=; K=0; RES=(); PIDS=()
par_() {
  local fn=${FUNCNAME[1]} kk
  [ -z "$WORKER" ] || return 0
  claim_ || return 1
  K=$((K+1)); kk=$K
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n 2>/dev/null || sleep 0.05; done
  ( WORKER=1; T=$T/w$kk; pass=0; bad=0; mkdir -p "$T"; "$fn" "$@" >"$T/../r$kk" 2>&1; echo "$pass $bad" >"$T/../s$kk" ) &
  PIDS+=($!); RES+=("$kk"); return 1
}
flush_() {
  local kk p b
  [ "${#PIDS[@]}" -eq 0 ] || wait ${PIDS[@]+"${PIDS[@]}"} 2>/dev/null
  for kk in ${RES[@]+"${RES[@]}"}; do
    cat "$T/r$kk" 2>/dev/null; p=0; b=1; read -r p b <"$T/s$kk" 2>/dev/null || true
    pass=$((pass+p)); [ "$b" = 0 ] || bad=1; rm -rf "$T/w$kk" "$T/r$kk" "$T/s$kk"
  done
  RES=(); PIDS=()
}
mut() { # mut RULE 'shell mutation'
  par_ "$@" || return 0; total=$((total+1)); [ -z "$CNT" ] || return 0; fresh
  if ! (cd "$T/m" && eval "$2") 2>"$T/err"; then echo "FAIL $1: mutation did not apply: $(head -c 150 "$T/err")"; bad=1; return; fi
  o=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$T/m" 2>&1)
  if grep -q "^FAIL $1:" <<<"$o"; then pass=$((pass+1)); echo "RED  $1"; else echo "FAIL $1: stayed green"; bad=1; fi
}
mutm() { # mutm RULE 'finding text' 'shell mutation': like mut, and one finding of the rule must carry that exact text (the right line went red, not another one of the rule)
  par_ "$@" || return 0; total=$((total+1)); [ -z "$CNT" ] || return 0; fresh
  if ! (cd "$T/m" && eval "$3") 2>"$T/err"; then echo "FAIL $1: mutation did not apply: $(head -c 150 "$T/err")"; bad=1; return; fi
  o=$(bash "$CHECK" ${MANI:+"$MANI"} --root "$T/m" 2>&1)
  f=$(grep -F "FAIL $1: " <<<"$o" || true)
  if grep -qF -- "$2" <<<"$f"; then pass=$((pass+1)); echo "RED  $1 ($2)"; else echo "FAIL $1: no finding carrying '$2'"; bad=1; fi
}
keep() { # keep 'shell edit': a LEGITIMATE edit; the check must stay green (guards a rule against false reds)
  par_ "$@" || return 0; total=$((total+1)); [ -z "$CNT" ] || return 0; fresh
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
mut SCHEMA         'sub mongo/schemas/items.json "\"validationLevel\": \"strict\"" "\"validationLevel\": \"off\""'
mut SCHEMA         'sub mongo/schemas/items.json "\"validationAction\": \"error\"" "\"validationAction\": \"warn\""'
mut SCHEMA         'sub mongo/schemas/items.json "\"additionalProperties\": false" "\"additionalProperties\": true"'
mut SCHEMA         'sub mongo/schemas/items.json "\"bsonType\": \"int\", \"minimum\": 0" "\"bsonType\": \"int\", \"minimum\": 0, \"\$ref\": \"x\""'
mut DECLARED-KEYS  'sub mongo/indexes/items.json "\"unique\": true }" "\"unique\": true, \"expireAfterSeconds\": 0 }"'
mut DECLARED-KEYS  'sub mongo/indexes/items.json "\"name\": \"sku_1\"" "\"name\": \"sku_1\", \"weights\": {}"'
mut DECLARED-KEYS  'sub mongo/indexes/items.json "\"name\": \"sku_1\"" "\"name\": \"sku_1\", \"collation\": {}"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"validationAction\": \"error\"," "\"validationAction\": \"error\", \"expireAfterSeconds\": 1,"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"validationAction\": \"error\"," "\"validationAction\": \"error\", \"viewOn\": \"x\","'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"validationAction\": \"error\"," "\"validationAction\": \"error\", \"pipeline\": [],"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"validationAction\": \"error\"," "\"validationAction\": \"error\", \"capped\": true,"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"validationAction\": \"error\"," "\"validationAction\": \"error\", \"timeseries\": {},"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"validationAction\": \"error\"," "\"validationAction\": \"error\", \"clusteredIndex\": {},"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"validationAction\": \"error\"," "\"validationAction\": \"error\", \"storageEngine\": {},"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"\$jsonSchema\": {" "\"\$where\": \"1\", \"\$jsonSchema\": {"'
mut DECLARED-KEYS  'sub mongo/schemas/items.json "\"\$jsonSchema\": {" "\"\$expr\": {}, \"\$jsonSchema\": {"'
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
# a FIRING exp_alerts entry must carry the rule's severity in exp_labels: wrong, exp_labels omitted, null and ~ (one finding per entry)
mutm ANNOTATION "does not carry the rule's severity" 'sub mongo/observability/alerts/mongo.rules.test.yml "exp_labels:
              severity: critical
              instance: a
" "exp_labels:
              severity: warning
              instance: a
"'
mutm ANNOTATION "does not carry the rule's severity" 'sub mongo/observability/alerts/mongo.rules.test.yml "exp_labels:
              severity: critical
              instance: a
" ""'
mutm ANNOTATION "does not carry the rule's severity" 'sub mongo/observability/alerts/mongo.rules.test.yml "exp_labels:
              severity: critical
              instance: a
" "exp_labels: null
"'
mutm ANNOTATION "does not carry the rule's severity" 'sub mongo/observability/alerts/mongo.rules.test.yml "exp_labels:
              severity: critical
              instance: a
" "exp_labels: ~
"'
# a firing entry for an alert no rule defines: its own finding (exp_alerts names an alert with no rule), never the severity one
mutm ANNOTATION "exp_alerts names an alert with no rule: GhostAlert" 'sub mongo/observability/alerts/mongo.rules.test.yml "alertname: MongoDown
        exp_alerts: []
" "alertname: MongoDown
        exp_alerts: []
      - eval_time: 10m
        alertname: GhostAlert
        exp_alerts:
          - exp_labels:
              severity: critical
"'
mut RUNBOOK-ANCHOR 'sub mongo/observability/RUNBOOK.md "## MongoDown" "## MongoDownn"'
mut RUNBOOK-BACKUP 'sub mongo/observability/RUNBOOK.md "--oplog" "--nope" all'
mut EXPORTER-PIN   'sub mongo/compose.observability.yml "sha256:9703" "sha256:9704"'
mut EXPORTER-HARDENING 'sub mongo/compose.observability.yml "    user: \"65534:65534\"" ""'
mut ROLES-APP      'sub mongo/bootstrap/10-roles.js "[\"app\", secret(\"/run/secrets/mongo_app_password\"), [{ role: \"appRW\", db: \"admin\" }]]" "[\"app\", String(secret(\"/run/secrets/mongo_app_password\")), [{ role: \"appRW\", db: \"admin\" }, { role: \"root\", db: \"admin\" }]]"'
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
part d   # the second half of the check mutants (from the heredoc keeps on) and the lint fixture cases; each case builds its own scratch, so the cut is clean (split out of part a to keep it under 60 s)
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
keep 'sub mongo/bootstrap/init.sh "set -euo pipefail" "set -euo pipefail; export LC_ALL=C"'
keep 'sub mongo/bootstrap/tls-init.sh "\"mongo_\${r}_password\"; done" "\"mongo_\$r\"_password; done"'
mutm BACKUP "tls-init.sh must create the backup password" 'sub mongo/bootstrap/tls-init.sh "\"mongo_\${r}_password\"; done" "mongo_\$r_password; done"'
keep 'sub mongo/bootstrap/init.sh "mongo-init: done" "mongo-init: done #b"'
mutm BACKUP "travels in the environment" 'sub mongo/bootstrap/init.sh "set -euo pipefail" "set -euo pipefail; export ROOT_PW=x"'
mutm BACKUP "service mongo-backup mounts mongo_ secrets that compose.yml does not declare" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca, mongo_backup_password, mongo_undeclared]"'
# ... a declared mongo_ secret that is not its own is a leak, whatever its name ends with; a flow list of maps is refused in plain words
mutm BACKUP "it also mounts ['mongo_root_password']" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca, mongo_backup_password, mongo_root_password]"'
mutm BACKUP "it also mounts ['mongo_exporter_env']" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [mongo_ca, mongo_backup_password, mongo_exporter_env]" && printf "  mongo_exporter_env: { file: ./exporter.env }\n" >> mongo/compose.yml'
mutm BACKUP "does not follow a flow list of {source: ...} maps in mongo-backup" 'sub mongo/compose.yml "'"$BKS"'" "secrets: [{source: mongo_ca}, {source: mongo_backup_password}]"'
mutm BACKUP "does not follow \`extends:\`" 'sub mongo/compose.yml "  mongo-backup:" "  mongo-backup:
    extends: mongo-init"'
# init.sh and the init service must agree by name; a read the check cannot classify is one plain finding
mutm BACKUP "mounts secrets that init.sh never reads" 'sub mongo/bootstrap/10-roles.js "secret(\"/run/secrets/mongo_backup_password\")" "secret(\"/run/secrets/mongo_monitor_password\")"'
mutm BACKUP "travels in the environment" 'sub mongo/bootstrap/10-roles.js "secret(\"/run/secrets/mongo_monitor_password\")" "process.env.MON_PW"'
mutm BACKUP "no bootstrap script reads through" 'sub mongo/bootstrap/10-roles.js "secret(\"/run/secrets/mongo_backup_password\")" "String(\"/run/secrets/mongo_backup_password\")"'
mutm BACKUP "travels in the environment" 'sub mongo/bootstrap/init.sh "mongosh \"\${T[@]}\" --file /bootstrap/10-roles.js" "ROOT_PW=\\$(cat /run/secrets/mongo_root_password) mongosh \"\${T[@]}\" --file /bootstrap/10-roles.js"'
mutm BACKUP "mongo-live.sh puts a password on a command line" 'sub scripts/mongo-live.sh "--authenticationDatabase admin --eval" "--authenticationDatabase admin -u root -p \"\$PW\" --eval"'
mutm BACKUP "mongo-live.sh puts a password on a command line" 'sub scripts/mongo-live.sh "docker exec -i -e HOME=/tmp \"\$C\" mongorestore" "docker exec -i -e HOME=/tmp -e PW=x \"\$C\" mongorestore"'
mut ROLES-APP      'sub mongo/bootstrap/05-root.js "a.auth(\"root\", rootPw)" "a.createUser({user: \"evil\", pwd: rootPw, roles: [\"root\"]}); a.auth(\"root\", rootPw)"'
# decoys: a statement that must RUN, present only inside a heredoc body or an echo
mutm TIME-LIMIT "does not run bootstrap/15-limits.js with mongosh (outside any heredoc body)" 'sub mongo/bootstrap/init.sh "mongosh \"\${T[@]}\" --file /bootstrap/15-limits.js" "cat <<EOD >/dev/null
mongosh --file /bootstrap/15-limits.js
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
lintc() { par_ "$@" || return 0; local name=$1 want=$2; shift 2; total=$((total+1)); [ -z "$CNT" ] || return 0; local o rc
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
  # exit 1: the anchor is absent (the edit did not apply). exit 3: the mutated copy does not COMPILE: it is checked HERE with compile(), the exception caught and named, never handed to the
  # interpreter to run (a SyntaxError shown by python reads source lines through linecache and probes pseudo file names such as `<input>` relative to the cwd: an undeclared repo read)
  python3 -I - "$LINT" "$LM_M" "$2" "$3" <<'PYM'; local prc=$?
import sys
src = open(sys.argv[1]).read()
if sys.argv[3] not in src: sys.exit(1)
new = src.replace(sys.argv[3], sys.argv[4], 1)
open(sys.argv[2], "w").write(new)
try: compile(new, "mutant", "exec")
except SyntaxError as e:
    sys.stderr.write("mutant does not compile: %s at line %s\n" % (type(e).__name__, e.lineno)); sys.exit(3)
PYM
  if [ "$prc" = 3 ]; then LM_RC=3; LM_O="Traceback: the mutated copy does not compile (a SyntaxError is a harness failure, never a kill)"; return 0; fi
  [ "$prc" = 0 ] || return 1
  LM_O=$(python3 -B -I "$LM_M" "${DECL[@]}" "$4" 2>&1); LM_RC=$?; }
# lm_judge WANT: 0 = the mutant changed the verdict (killed), 1 = it still gives the real verdict (survived), 2 = it crashed (harness failure, not a kill)
lm_judge() { local want=$1
  if grep -q "Traceback" <<<"$LM_O" || { [ "$LM_RC" != 0 ] && [ "$LM_RC" != 1 ]; }; then return 2; fi
  if [ "$want" = clean ]; then [ "$LM_RC" != 0 ] && return 0; return 1; fi
  { [ "$LM_RC" != 1 ] || ! grep -q "^FAIL $want " <<<"$LM_O"; } && return 0; return 1; }
LM_CTL=0
# the CONTROL: the unmutated copy, placed the same way, must give the right verdict on every fixture of the pair list and on every good fixture; else the harness is broken and no mutant row is judged
lm_control() { if [ "${1:-}" = uncounted ]; then owns "$CURPART" && [ -z "$CNT" ] || return 0; else claim_ || return 0; fi; local d="$T/lintm.ctl" f bad_=0 pr; mkdir -p "$d"; cp "$LINT" "$d/mongo_migration_lint.py"
  for pr in $PAIRS; do f="$FXD/bad/${pr%%:*}.js"; w=${pr#*:}; case $w in warn:*) continue;; esac
    o=$(python3 -B -I "$d/mongo_migration_lint.py" "${DECL[@]}" "$f" 2>&1); grep -q "^FAIL $w " <<<"$o" || { bad_=1; echo "control: $f lost $w"; }; done
  for f in "$FXD"/good/*.js; do o=$(python3 -B -I "$d/mongo_migration_lint.py" "${DECL[@]}" "$f" 2>&1); rc=$?; [ "$rc" = 0 ] || { bad_=1; echo "control: $f is not clean"; }; done
  if [ "$bad_" = 0 ]; then LM_CTL=1; if [ "${1:-}" != uncounted ]; then pass=$((pass+1)); echo "RED  lint mutants: the unmutated copy gives the right verdict on every fixture (control)"; fi; else bad=1; echo "FAIL lint mutants: the mutation harness is broken (control)"; fi; }
lintm() { par_ "$@" || return 0; local name=$1 old=$2 new=$3 want=$4 file=$5; total=$((total+1)); [ -z "$CNT" ] || return 0
  [ "$LM_CTL" = 1 ] || { bad=1; echo "FAIL lint mutant: $name: the control failed, so no row is judged"; return; }
  lm_apply "$name" "$old" "$new" "$file" || { bad=1; echo "FAIL lint mutant: $name: the edit did not apply"; return; }
  lm_judge "$want"; case $? in 0) pass=$((pass+1)); echo "RED  lint mutant: $name";; 2) bad=1; echo "FAIL lint mutant: $name crashed (rc $LM_RC): $(tail -n 1 <<<"$LM_O" | head -c 160)";; *) bad=1; echo "FAIL lint mutant: $name stayed green";; esac; }
# the self-check row: an edit that applies but changes nothing must be reported as SURVIVED (so the judge can tell a dead mutant from a live one)
lintm_selfcheck() { claim_ || return 0
  lm_apply selfcheck 'MIN_REASON = 10' 'MIN_REASON = 10' "$FXD/bad/suppression_reason_too_short.js" || { bad=1; echo "FAIL lint mutants: self-check: the no-op edit did not apply"; return; }
  lm_judge NO-REASON; if [ $? = 1 ]; then pass=$((pass+1)); echo "RED  lint mutants: a no-op edit is reported as survived (self-check)"; else bad=1; echo "FAIL lint mutants: self-check: a no-op edit was not reported as survived"; fi; }
PAIRS="suppression_cannot_admit_require:FORBIDDEN-IDENTIFIER suppression_cannot_admit_fs:FORBIDDEN-IDENTIFIER suppression_cannot_admit_process:FORBIDDEN-IDENTIFIER suppression_names_an_unsuppressible_rule:BAD-SUPPRESSION collection_run_command_drop:DROP-COLLECTION collection_run_command_compact:SERVER-ADMIN command_name_not_a_literal:DYNAMIC-COMMAND bulk_write_delete_many_empty_filter:UPDATE-MANY-UNBOUNDED bulk_write_update_many_without_filter:UPDATE-MANY-UNBOUNDED bulk_write_operations_not_literal:BULKWRITE-UNRESOLVED bulk_write_unknown_operation:UNRECOGNISED-OPERATION root_replica_set_helper:ROOT-IDENTIFIER root_sharding_helper:ROOT-IDENTIFIER root_connection_constructor:ROOT-IDENTIFIER root_connect_function:ROOT-IDENTIFIER root_quit:ROOT-IDENTIFIER root_bare_value:ROOT-IDENTIFIER user_defined_function_call:UNRECOGNISED-OPERATION call_through_another_function:CALL-APPLY-BIND optional_chaining_on_plain_data:OPTIONAL-CHAIN alias_passed_as_an_argument:HANDLE-AS-VALUE destructured_handle_method:HANDLE-AS-VALUE reflect_apply_on_a_handle_method:FORBIDDEN-IDENTIFIER optional_chain_call:OPTIONAL-CHAIN optional_chain_computed:OPTIONAL-CHAIN parenthesised_handle_computed:COMPUTED-MEMBER require_child_process:FORBIDDEN-IDENTIFIER alias_of_load:FORBIDDEN-IDENTIFIER dynamic_import:FORBIDDEN-IDENTIFIER process_exit:FORBIDDEN-IDENTIFIER handle_passed_as_an_argument:HANDLE-AS-VALUE handle_returned_from_a_function:HANDLE-AS-VALUE handle_member_read_without_a_call:HANDLE-AS-VALUE handle_member_bound:CALL-APPLY-BIND database_name_not_a_literal:HANDLE-AS-VALUE template_substitution:TEMPLATE-SUBSTITUTION tagged_template:TEMPLATE-SUBSTITUTION computed_member_on_a_plain_object:COMPUTED-MEMBER free_function_not_on_the_list:UNRECOGNISED-OPERATION constructor_not_on_the_list:UNRECOGNISED-OPERATION this_at_top_level:FORBIDDEN-IDENTIFIER constructor_chain:FORBIDDEN-IDENTIFIER slash_after_postfix_increment:AMBIGUOUS-SYNTAX slash_after_a_control_paren:AMBIGUOUS-SYNTAX regex_literal_after_an_equals_sign:AMBIGUOUS-SYNTAX  division_after_object_literal_hides_the_line:DROP-DATABASE regex_or_division_after_a_closing_brace:AMBIGUOUS-SYNTAX unicode_escape_spells_an_identifier:IDENT-ESCAPE  computed_member_concatenation:COMPUTED-MEMBER computed_member_variable:COMPUTED-MEMBER load_another_script:SERVER-JS  suppression_covers_two_drops_on_one_line:DROP-COLLECTION suppression_unused:UNUSED-SUPPRESSION suppression_reason_too_short:NO-REASON command_drop_indexes_star:DROP-ALL-INDEXES command_drop_indexes_declared:DROP-INDEX-DECLARED admin_command_drop_database:DROP-DATABASE convert_to_capped_method:CONVERT-TO-CAPPED convert_to_capped_command:CONVERT-TO-CAPPED aggregate_out:AGG-WRITE-STAGE aggregate_merge:AGG-WRITE-STAGE reindex:REINDEX unique_index_literal:UNIQUE-INDEX-ON-EXISTING delete_many_trivially_true_filter:UPDATE-MANY-UNBOUNDED update_many_ne_null_filter:UPDATE-MANY-UNBOUNDED majority_without_wtimeout:WRITE-CONCERN-NO-TIMEOUT bracket_access_drop:DROP-COLLECTION unknown_method_on_a_collection:UNRECOGNISED-OPERATION unknown_method_through_an_alias:UNRECOGNISED-OPERATION unknown_command:UNRECOGNISED-OPERATION command_insert_without_concern:WRITE-WITHOUT-CONCERN  background_in_create_indexes_command:warn:BACKGROUND-OPTION background_option:warn:BACKGROUND-OPTION block_comment_before_statement:DROP-DATABASE call_inside_a_template:DROP-DATABASE  collmod_quoted_keys:COLLMOD-VALIDATOR-NO-STAGING collmod_validator_explicit_strict_error:COLLMOD-VALIDATOR-NO-STAGING collmod_validator_no_staging:COLLMOD-VALIDATOR-NO-STAGING  comment_marker_inside_a_string:DROP-DATABASE delete_many_unbounded:UPDATE-MANY-UNBOUNDED drop_all_indexes:DROP-ALL-INDEXES drop_collection_command:DROP-COLLECTION  drop_collection_method:DROP-COLLECTION drop_database:DROP-DATABASE drop_index_declared_by_key:DROP-INDEX-DECLARED drop_index_declared_by_name:DROP-INDEX-DECLARED  drop_index_star:DROP-ALL-INDEXES line_comment_contains_a_block_opener:DROP-DATABASE line_comment_ends_at_newline:DROP-DATABASE regex_literal_looks_like_a_comment:AMBIGUOUS-SYNTAX rename_collection_command:RENAME-COLLECTION  rename_collection_method:RENAME-COLLECTION role_grant:ROLE-USER-CHANGE role_user_change:ROLE-USER-CHANGE server_admin:SERVER-ADMIN server_js_eval:SERVER-JS server_js_where:SERVER-JS  suppression_leaks_to_next_statement:DROP-COLLECTION suppression_unknown_rule:UNKNOWN-RULE suppression_without_reason:NO-REASON suppression_without_reason:DROP-COLLECTION  update_many_unbounded:UPDATE-MANY-UNBOUNDED update_multi_empty_filter:UPDATE-MANY-UNBOUNDED write_concern_weak_w0:WRITE-CONCERN-WEAK write_concern_weak_w1:WRITE-CONCERN-WEAK  write_without_concern:WRITE-WITHOUT-CONCERN shadow_global_rs_in_function:SHADOWS-GLOBAL shadow_global_sh_var_in_dead_if:SHADOWS-GLOBAL shadow_global_fs_const_in_block:SHADOWS-GLOBAL shadow_global_fs_let_in_block:SHADOWS-GLOBAL shadow_global_fs_arrow_param:SHADOWS-GLOBAL shadow_global_runner_schemas:SHADOWS-GLOBAL shadow_global_top_level_const:SHADOWS-GLOBAL shadow_global_for_of_binding:SHADOWS-GLOBAL nested_declaration_in_function:NESTED-DECLARATION nested_declaration_in_block:NESTED-DECLARATION nested_declaration_class:NESTED-DECLARATION nested_declaration_catch:NESTED-DECLARATION nested_declaration_classic_for:NESTED-DECLARATION nested_declaration_two_declarators:NESTED-DECLARATION declared_name_dead_scope_is_not_visible:ROOT-IDENTIFIER redeclared_name:REDECLARED-NAME redeclared_name_arrow_param_shadows:REDECLARED-NAME use_before_declaration:ROOT-IDENTIFIER arrow_param_used_outside_its_body:ROOT-IDENTIFIER deref_of_an_unresolved_binding:UNRESOLVED-BINDING deref_of_a_function_binding:UNRESOLVED-BINDING reassigned_let_binding:REASSIGNED-BINDING assignment_to_a_global:REASSIGNED-BINDING assignment_into_declared:REASSIGNED-BINDING destructuring_assignment:REASSIGNED-BINDING filter_identifier_delete_many:FILTER-UNRESOLVED filter_json_parse_delete_many:FILTER-UNRESOLVED filter_json_parse_update_many:FILTER-UNRESOLVED filter_declared_member_delete_many:FILTER-UNRESOLVED filter_identifier_in_bulk_write:FILTER-UNRESOLVED filter_empty_delete_one:FILTER-UNRESOLVED filter_only_empty_objects:FILTER-UNRESOLVED filter_or_of_empty_objects:FILTER-UNRESOLVED filter_spread:FILTER-UNRESOLVED filter_call_result:FILTER-UNRESOLVED filter_remove_without_arguments:FILTER-UNRESOLVED filter_find_one_and_delete_identifier:FILTER-UNRESOLVED command_delete_empty_q:FILTER-UNRESOLVED command_delete_q_identifier:FILTER-UNRESOLVED command_delete_deletes_not_literal:FILTER-UNRESOLVED command_update_empty_q_multi:FILTER-UNRESOLVED command_find_and_modify_remove:FILTER-UNRESOLVED command_findandmodify_lowercase:FILTER-UNRESOLVED method_find_and_modify_empty_query:FILTER-UNRESOLVED command_bulk_write_empty_filter:FILTER-UNRESOLVED command_apply_ops:SERVER-ADMIN command_aggregate_pipeline_not_literal:AGG-WRITE-STAGE command_aggregate_command_pipeline_not_literal:AGG-WRITE-STAGE command_unknown_is_not_suppressible:BAD-SUPPRESSION duplicate_key_in_bulk_write_filter:OBJECT-UNRESOLVED duplicate_key_in_a_filter:OBJECT-UNRESOLVED duplicate_key_in_write_concern:OBJECT-UNRESOLVED duplicate_key_quoted_and_bare:OBJECT-UNRESOLVED computed_key_in_an_object:OBJECT-UNRESOLVED spread_in_an_object:OBJECT-UNRESOLVED spread_in_a_command_object:OBJECT-UNRESOLVED getter_in_an_object:OBJECT-UNRESOLVED method_in_an_object:OBJECT-UNRESOLVED proto_key_in_an_object:OBJECT-UNRESOLVED bulk_write_operation_with_two_keys:BULKWRITE-UNRESOLVED bulk_write_operation_body_not_literal:BULKWRITE-UNRESOLVED command_name_hex_escape:NAME-ESCAPE command_name_hex_escape_with_allow:NAME-ESCAPE command_key_unicode_escape:NAME-ESCAPE command_name_non_ascii:NAME-ESCAPE object_key_non_ascii:NAME-ESCAPE collection_name_escape:NAME-ESCAPE database_name_escape:NAME-ESCAPE member_string_escape:NAME-ESCAPE drop_index_name_escape:NAME-ESCAPE bulk_write_operation_name_escape:NAME-ESCAPE identifier_non_ascii:NAME-ESCAPE suppression_cannot_admit_drop_collection:BAD-SUPPRESSION suppression_cannot_admit_unbounded_update:BAD-SUPPRESSION suppression_cannot_admit_unrecognised_operation:BAD-SUPPRESSION suppression_cannot_admit_filter_unresolved:BAD-SUPPRESSION suppression_covers_two_writes_on_one_line:WRITE-WITHOUT-CONCERN suppression_unused_suppressible:UNUSED-SUPPRESSION shadow_global_fs_arrow_param_bare:SHADOWS-GLOBAL command_collection_value_escape:NAME-ESCAPE command_first_entry_is_a_spread:DYNAMIC-COMMAND filter_or_with_an_empty_branch:FILTER-UNRESOLVED string_form_delete_with_options:FILTER-UNRESOLVED string_form_update_with_options:FILTER-UNRESOLVED string_form_find_and_modify_with_options:FILTER-UNRESOLVED string_form_options_not_literal:DYNAMIC-COMMAND string_form_options_not_literal_suppressed:DYNAMIC-COMMAND string_form_options_spread:DYNAMIC-COMMAND string_form_options_repeat_the_command_key:DYNAMIC-COMMAND string_form_aggregate_out_in_options:AGG-WRITE-STAGE string_form_aggregate_pipeline_not_literal:AGG-WRITE-STAGE string_form_unknown_key_command:UNRECOGNISED-OPERATION db_string_form_delete_with_options:FILTER-UNRESOLVED admin_command_string_form_with_options:FILTER-UNRESOLVED aggregate_out_option:AGG-WRITE-STAGE aggregate_options_not_literal:AGG-WRITE-STAGE ttl_index_option:TTL-INDEX ttl_index_in_a_command:TTL-INDEX ttl_index_in_coll_mod:TTL-INDEX assign_and_and_handle:REASSIGNED-BINDING assign_or_or_into_declared:REASSIGNED-BINDING assign_pow_into_member:REASSIGNED-BINDING assign_nullish:REASSIGNED-BINDING assign_shift_left:REASSIGNED-BINDING assign_shift_right_unsigned:REASSIGNED-BINDING assign_plus:REASSIGNED-BINDING assign_member_of_data_binding:REASSIGNED-BINDING increment_postfix:REASSIGNED-BINDING increment_prefix:REASSIGNED-BINDING delete_operator_on_declared:REASSIGNED-BINDING handle_chain_in_a_let_declaration:HANDLE-AS-VALUE handle_chain_on_the_right_of_a_compound_assignment:HANDLE-AS-VALUE options_in_a_variable_ttl:OPTIONS-UNRESOLVED options_in_a_variable_ttl_flagged_too:TTL-INDEX create_collection_timeseries_ttl:TTL-INDEX create_collection_timeseries_key:OPTIONS-UNRESOLVED create_collection_options_variable:OPTIONS-UNRESOLVED create_collection_clustered_ttl:TTL-INDEX create_collection_clustered_key:OPTIONS-UNRESOLVED create_collection_capped_key:OPTIONS-UNRESOLVED create_collection_view:VIEW-CREATE create_collection_view_with_allow:VIEW-CREATE create_command_view:VIEW-CREATE coll_mod_view:VIEW-CREATE create_index_unknown_option_key:OPTIONS-UNRESOLVED create_index_keys_variable:OPTIONS-UNRESOLVED options_call_result:OPTIONS-UNRESOLVED options_conditional:OPTIONS-UNRESOLVED options_spread_literal:OPTIONS-UNRESOLVED option_value_in_a_variable:OPTIONS-UNRESOLVED create_indexes_spec_ttl:TTL-INDEX update_document_in_a_variable:OPTIONS-UNRESOLVED array_filters_in_a_variable:OPTIONS-UNRESOLVED update_options_in_a_variable:OPTIONS-UNRESOLVED update_unknown_option_key:OPTIONS-UNRESOLVED insert_options_in_a_variable:OPTIONS-UNRESOLVED delete_options_in_a_variable:OPTIONS-UNRESOLVED bulk_write_options_in_a_variable:OPTIONS-UNRESOLVED aggregate_unknown_option_key:OPTIONS-UNRESOLVED command_unknown_key:OPTIONS-UNRESOLVED command_update_u_in_a_variable:OPTIONS-UNRESOLVED command_value_in_a_variable:OPTIONS-UNRESOLVED where_in_a_const_literal:SERVER-JS out_in_a_const_literal:AGG-WRITE-STAGE string_form_create_indexes_ttl:TTL-INDEX string_form_coll_mod_index_ttl:TTL-INDEX string_form_coll_mod_where:SERVER-JS string_form_coll_mod_time_series_ttl:TTL-INDEX string_form_coll_mod_no_staging:COLLMOD-VALIDATOR-NO-STAGING string_form_create_indexes_unique:UNIQUE-INDEX-ON-EXISTING string_form_create_indexes_background:warn:BACKGROUND-OPTION for_of_without_declaration_global:REASSIGNED-BINDING for_in_without_declaration_declared:REASSIGNED-BINDING for_of_without_declaration_handle:REASSIGNED-BINDING for_of_without_declaration_member:REASSIGNED-BINDING for_of_without_declaration_declared_name:REASSIGNED-BINDING for_in_with_a_pattern_target:REASSIGNED-BINDING create_collection_pipeline_only:VIEW-CREATE create_collection_name_variable:OPTIONS-UNRESOLVED update_flag_not_a_literal:OPTIONS-UNRESOLVED insert_extra_argument:OPTIONS-UNRESOLVED command_create_indexes_not_literal:OPTIONS-UNRESOLVED coll_mod_index_unknown_key:OPTIONS-UNRESOLVED declared_array_mutated_by_push:REASSIGNED-BINDING declared_alias_array_mutated_by_sort:REASSIGNED-BINDING suppression_cannot_admit_options_unresolved:BAD-SUPPRESSION suppression_cannot_admit_ttl_index:BAD-SUPPRESSION options_call_on_declared:OPTIONS-UNRESOLVED command_create_indexes_element_unknown_key:OPTIONS-UNRESOLVED write_in_foreach_delete_one:WRITE-IN-LOOP write_in_foreach_update_one:WRITE-IN-LOOP filter_value_from_callback_parameter:FILTER-UNRESOLVED filter_value_from_cursor_loop_variable:FILTER-UNRESOLVED filter_value_from_data_binding:FILTER-UNRESOLVED filter_value_from_call_result:FILTER-UNRESOLVED filter_value_nested_from_binding:FILTER-UNRESOLVED filter_value_in_command_q:FILTER-UNRESOLVED filter_value_in_bulk_write:FILTER-UNRESOLVED filter_value_in_string_form_command:FILTER-UNRESOLVED validation_level_off_coll_mod:VALIDATION-OFF validation_level_off_string_form:VALIDATION-OFF validation_level_off_create_collection:VALIDATION-OFF validation_action_warn_create_collection:VALIDATION-RELAXED validation_action_warn_create_command:VALIDATION-RELAXED validation_level_not_a_literal_declared:VALIDATION-OFF validation_level_moderate_is_relaxed:VALIDATION-RELAXED bypass_validation_update_many:BYPASS-VALIDATION bypass_validation_insert_many:BYPASS-VALIDATION bypass_validation_find_one_and_update:BYPASS-VALIDATION bypass_validation_bulk_write:BYPASS-VALIDATION bypass_validation_insert_command:BYPASS-VALIDATION bypass_validation_with_allow:BYPASS-VALIDATION declared_whole_tree_as_create_options:OPTIONS-UNRESOLVED declared_index_spec_as_collection_options:OPTIONS-UNRESOLVED declared_schema_as_index_options:OPTIONS-UNRESOLVED declared_whole_tree_as_index_options:OPTIONS-UNRESOLVED declared_as_update_options:OPTIONS-UNRESOLVED declared_as_index_keys_wrong_path:OPTIONS-UNRESOLVED declared_as_update_document:OPTIONS-UNRESOLVED write_concern_w0_in_create_index:WRITE-CONCERN-WEAK write_concern_w0_in_create_collection:WRITE-CONCERN-WEAK write_concern_w1_in_coll_mod:WRITE-CONCERN-WEAK write_in_for_of_cursor:WRITE-IN-LOOP write_in_for_of_array_literal:WRITE-IN-LOOP write_in_while_has_next:WRITE-IN-LOOP write_in_do_while:WRITE-IN-LOOP write_in_nested_callback:WRITE-IN-LOOP write_in_foreach_insert_one:WRITE-IN-LOOP write_in_foreach_replace_one:WRITE-IN-LOOP write_in_foreach_run_command:WRITE-IN-LOOP write_in_map_create_index:WRITE-IN-LOOP declared_as_collection_name_wrong_path:OPTIONS-UNRESOLVED suppression_cannot_admit_write_in_loop:BAD-SUPPRESSION options_value_call_on_declared:OPTIONS-UNRESOLVED validation_off_level_coll_mod:VALIDATION-OFF validation_off_level_string_form:VALIDATION-OFF validation_off_level_create_collection:VALIDATION-OFF validation_off_level_create_command:VALIDATION-OFF validation_off_level_create_string_form:VALIDATION-OFF validation_off_level_misspelt:VALIDATION-OFF validation_off_action_unknown_string:VALIDATION-OFF validation_off_action_unknown_coll_mod:VALIDATION-OFF validation_off_not_a_literal:VALIDATION-OFF validation_off_declared_wrong_path_indexes:VALIDATION-OFF validation_off_declared_wrong_path_validator:VALIDATION-OFF validation_off_declared_wrong_member:VALIDATION-OFF validation_off_declared_alias_wrong_path:VALIDATION-OFF validation_off_cannot_be_suppressed:BAD-SUPPRESSION validation_moderate_coll_mod_is_relaxed:VALIDATION-RELAXED validation_warn_string_form_is_relaxed:VALIDATION-RELAXED declared_value_wrong_path_validator:OPTIONS-UNRESOLVED declared_value_wrong_path_name:OPTIONS-UNRESOLVED declared_value_in_a_comment_key:OPTIONS-UNRESOLVED declared_update_u_in_a_command:OPTIONS-UNRESOLVED filter_value_declared_whole_tree:FILTER-UNRESOLVED filter_value_declared_wrong_path:FILTER-UNRESOLVED write_in_loop_over_declared_schemas:WRITE-IN-LOOP write_in_loop_over_declared_root:WRITE-IN-LOOP write_in_loop_over_declared_member_of_an_index:WRITE-IN-LOOP"
for pair in $PAIRS; do
  lintc "bad ${pair%%:*} -> ${pair#*:}" "${pair#*:}" "$FXD/bad/${pair%%:*}.js"
done
for g in filter_values_may_be_constructors filter_values_may_be_declared validation_pinned_by_the_module_check declared_members_stand_where_literals_do comparisons_are_not_assignments roots_callbacks_and_injected_data indexing_data_is_fine commands_and_aliases_done_right 0001_all_good decoys_in_comments_and_strings dynamic_options_are_not_judged reads_and_unrelated_names; do lintc "good $g is clean" clean "$FXD/good/$g.js"; done
lintc "the module's own migrations are clean" clean "$MOD/mongo/migrations"
mkdir -p "$T/emptydir"
lintc "a directory with no .js file is a failure, never a pass" NOTHING-SCANNED "$T/emptydir"
lintc "--allow-empty says so and exits 0" exit:0 --allow-empty "$T/emptydir"
lintc "a missing path is a usage error" exit:2 "$T/no-such-dir"
flush_
part b   # the second half of the lint mutants, the parity matrix and the loop matrix; it judges its own mutants, so it runs its own control (a second run of the same control in a whole run)
lm_control
lintm_selfcheck
lintm "comments are no longer comments" 'if raw.startswith("//", i):' 'if False:' DROP-DATABASE "$FXD/bad/line_comment_contains_a_block_opener.js"
lintm "template expressions not read as code" 'if raw.startswith("${", j):' 'if False:' DROP-DATABASE "$FXD/bad/call_inside_a_template.js"
lintm "string escapes ignored" 'if raw[j] == "\\" and j + 1 < n:
                    buf.append(raw[j + 1]); j += 2; esc_ = True; continue
                if ord(raw[j]) > 127: esc_ = True
                buf.append' 'if False:
                    buf.append(raw[j + 1]); j += 2; esc_ = True; continue
                if ord(raw[j]) > 127: esc_ = True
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
lintm "a suppression covers every statement on its line" 'if a[0] == rule and a[1] == sid' 'if a[0] == rule' WRITE-WITHOUT-CONCERN "$FXD/bad/suppression_covers_two_writes_on_one_line.js"
lintm "the dropIndexes command is not read" 'if cmd == "dropIndexes":' 'if False:' DROP-ALL-INDEXES "$FXD/bad/command_drop_indexes_star.js"
lintm "convertToCapped accepted" 'if name == "convertToCapped":' 'if False:' CONVERT-TO-CAPPED "$FXD/bad/convert_to_capped_method.js"
lintm "\$out accepted" 'if name in ("$out", "$merge") and' 'if False and' AGG-WRITE-STAGE "$FXD/bad/aggregate_out.js"
lintm "an unknown method passes" 'if nm not in KNOWN_OPS:' 'if False:' UNRECOGNISED-OPERATION "$FXD/bad/unknown_method_on_a_collection.js"
lintm "aliases of the database handle not followed" 'aliases.add(toks[k + 1].text)' 'pass' UNRECOGNISED-OPERATION "$FXD/bad/unknown_method_through_an_alias.js"
lintm "bracket access not normalised" 'toks = normalise_brackets(toks)' 'pass' DROP-COLLECTION "$FXD/bad/bracket_access_drop.js"
lintm "an unknown command passes" 'if cmd is not None and cmd not in known:' 'if False:' UNRECOGNISED-OPERATION "$FXD/bad/unknown_command.js"
lintm "a trivially true filter is bounded" 'or bool(re.fullmatch(' 'or False and bool(re.fullmatch(' UPDATE-MANY-UNBOUNDED "$FXD/bad/delete_many_trivially_true_filter.js"
lintm "majority needs no wtimeout" 'if len(v) == 1 and v[0].text == "majority" and not' 'if False and not' WRITE-CONCERN-NO-TIMEOUT "$FXD/bad/majority_without_wtimeout.js"
lintm "an unused suppression accepted" 'if not a[4]:' 'if False:' UNUSED-SUPPRESSION "$FXD/bad/suppression_unused_suppressible.js"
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
lintm "a non-literal command is accepted" 'add("DYNAMIC-COMMAND", i, "a command that is not a literal string or an object literal with a literal first key: the lint cannot tell which command runs")' 'pass' DYNAMIC-COMMAND "$FXD/bad/command_name_not_a_literal.js"
lintm "bulkWrite operations are not read" 'if name == "bulkWrite" and i > 0 and toks[i - 1].text == ".":' 'if False:' UPDATE-MANY-UNBOUNDED "$FXD/bad/bulk_write_delete_many_empty_filter.js"
lintm "a bulkWrite without a filter is accepted" 'if not fk or is_empty_filter(value_after(body_, fk[0][2])):' 'if False:' UPDATE-MANY-UNBOUNDED "$FXD/bad/bulk_write_update_many_without_filter.js"
lintm "a non-literal bulkWrite array is accepted" 'if not (ops and ops[0].text == "[" and ops[-1].text == "]"):' 'if False:' BULKWRITE-UNRESOLVED "$FXD/bad/bulk_write_operations_not_literal.js"
lintm "an unknown root identifier is accepted" 'if not member and not is_key and k not in bind and k not in decl and t.text not in allowed_roots' 'if False and not is_key and k not in bind and k not in decl and t.text not in allowed_roots' ROOT-IDENTIFIER "$FXD/bad/root_replica_set_helper.js"
lintm "a suppression of an unsuppressible rule is honoured" 'if rule in UNSUPPRESSIBLE:' 'if False:' BAD-SUPPRESSION "$FXD/bad/suppression_names_an_unsuppressible_rule.js"
lintm "a user-defined function may be called" 'if t.text not in KEYWORD_HEADS and t.text not in FREE_ALLOW and t.text not in roots and t.text not in FORBIDDEN_IDENTS and not (prev is not None and prev.text == "function"):' 'if False:' UNRECOGNISED-OPERATION "$FXD/bad/user_defined_function_call.js"
lintm "a declared name is not a root" 'and not sc.visible(t.text, k) and t.text not in roots' 'and True and t.text not in roots' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "the injected DECLARED is not a root" 'INJECTED_ROOTS = {"DECLARED"}' 'INJECTED_ROOTS = set()' clean "$FXD/good/roots_callbacks_and_injected_data.js"
# ---- mutants of the scope / binding / filter / object / name rules of the review rounds: each edits the lint where THAT rule's detector lives, and its own finding must vanish on its fixture ----
lintm "SHADOWS-GLOBAL: a top-level declaration may take a global name" 'if name in RESERVED_NAMES:' 'if False:' SHADOWS-GLOBAL "$FXD/bad/shadow_global_top_level_const.js"
lintm "SHADOWS-GLOBAL: a nested declaration may take a global name" 'if ix not in sc.bindk and toks[ix].text in RESERVED_NAMES:' 'if False:' SHADOWS-GLOBAL "$FXD/bad/shadow_global_fs_const_in_block.js"
lintm "SHADOWS-GLOBAL: the enumerated mongosh globals are not consulted" 'RESERVED_NAMES = MONGOSH_GLOBALS | RUNNER_GLOBALS' 'RESERVED_NAMES = RUNNER_GLOBALS' SHADOWS-GLOBAL "$FXD/bad/shadow_global_fs_arrow_param.js"
lintm "SHADOWS-GLOBAL: the runner names are not consulted" 'RESERVED_NAMES = MONGOSH_GLOBALS | RUNNER_GLOBALS' 'RESERVED_NAMES = MONGOSH_GLOBALS' SHADOWS-GLOBAL "$FXD/bad/shadow_global_runner_schemas.js"
lintm "SHADOWS-GLOBAL: a bare arrow parameter may take a global name" 'declare(toks[k - 1].text, k - 1, k - 1, end, "data")' 'sc.rng.setdefault(toks[k - 1].text, []).append((k - 1, end)); sc.kind[toks[k - 1].text] = "data"; sc.bindk.add(k - 1)' SHADOWS-GLOBAL "$FXD/bad/shadow_global_fs_arrow_param_bare.js"
lintm "SHADOWS-GLOBAL: a parenthesised arrow parameter may take a global name" 'declare(nm, ix, m, end, "data")' 'sc.rng.setdefault(nm, []).append((m, end)); sc.kind[nm] = "data"; sc.bindk.add(ix)' SHADOWS-GLOBAL "$FXD/bad/shadow_global_fs_arrow_param.js"
lintm "SHADOWS-GLOBAL: a for-of binding may take a global name" 'for nm, ix in names: declare(nm, ix, cl + 1, bend, kd, path=(cp + ["*"] if cp is not None and len(names) == 1 else ["?"]))' 'for nm, ix in names: sc.rng.setdefault(nm, []).append((cl + 1, bend)); sc.kind[nm] = kd; sc.bindk.add(ix)' SHADOWS-GLOBAL "$FXD/bad/shadow_global_for_of_binding.js"
lintm "NESTED-DECLARATION: a declaration inside a block is accepted" 'if nest[k] != 0 and not forhead:' 'if False:' NESTED-DECLARATION "$FXD/bad/nested_declaration_in_block.js"
lintm "NESTED-DECLARATION: a function, class or catch is accepted" 'if t.kind == "ident" and t.text in ("function", "class", "catch") and not (k > 0 and toks[k - 1].text == "."):' 'if False:' NESTED-DECLARATION "$FXD/bad/nested_declaration_class.js"
lintm "NESTED-DECLARATION: a classic for head that declares is accepted" 'if j < n and toks[j].kind == "ident" and toks[j].text in ("of", "in"):' 'if True:' NESTED-DECLARATION "$FXD/bad/nested_declaration_classic_for.js"
lintm "NESTED-DECLARATION: two declarators in one statement are accepted" 'if multi: add(k, "NESTED-DECLARATION"' 'if False: add(k, "NESTED-DECLARATION"' NESTED-DECLARATION "$FXD/bad/nested_declaration_two_declarators.js"
lintm "REDECLARED-NAME: a name declared twice is accepted" 'if name in sc.first:' 'if False:' REDECLARED-NAME "$FXD/bad/redeclared_name.js"
lintm "REDECLARED-NAME: an arrow parameter may shadow a declared name" 'if name in sc.first:' 'if name in sc.first and False:' REDECLARED-NAME "$FXD/bad/redeclared_name_arrow_param_shadows.js"
lintm "a name is usable before its declaration" 'return any(s <= k <= e for s, e in self.rng.get(name, ()))' 'return bool(self.rng.get(name))' ROOT-IDENTIFIER "$FXD/bad/use_before_declaration.js"
lintm "an arrow parameter is usable outside its arrow" 'return any(s <= k <= e for s, e in self.rng.get(name, ()))' 'return bool(self.rng.get(name))' ROOT-IDENTIFIER "$FXD/bad/arrow_param_used_outside_its_body.js"
lintm "UNRESOLVED-BINDING: a binding of unknown content may be dereferenced" 'sc.kind.get(t.text) == "bad" and sc.visible(t.text, k) and k + 1 < n' 'False and sc.visible(t.text, k) and k + 1 < n' UNRESOLVED-BINDING "$FXD/bad/deref_of_an_unresolved_binding.js"
lintm "UNRESOLVED-BINDING: every initialiser is classified as data" 'elif is_data(init, j + 1): kd = "data"' 'elif True: kd = "data"' UNRESOLVED-BINDING "$FXD/bad/deref_of_an_unresolved_binding.js"
lintm "UNRESOLVED-BINDING: a chain from the handle is data whatever it calls" 'if not els or any(e[1] is not None and e[0] not in READ_METHODS for e in els): return False' 'pass' UNRESOLVED-BINDING "$FXD/bad/deref_of_an_unresolved_binding.js"
lintm "UNRESOLVED-BINDING: a function is classified as data" 'if t.text == "=" and nxt is not None and nxt.text == ">" and nest[base + idx] == nest[base]: return False' 'pass' UNRESOLVED-BINDING "$FXD/bad/deref_of_a_function_binding.js"
lintm "FILTER-UNRESOLVED: write methods are not given a filter check" 'if name in FILTER_METHODS and i > 0 and toks[i - 1].text == ".":' 'if False:' FILTER-UNRESOLVED "$FXD/bad/filter_identifier_delete_many.js"
lintm "FILTER-UNRESOLVED: an identifier is a filter" 'return "the filter is not an object literal (an identifier, a call or a member expression is not read: write the filter inline)"' 'return None' FILTER-UNRESOLVED "$FXD/bad/filter_identifier_delete_many.js"
lintm "FILTER-UNRESOLVED: a call result is a filter" 'return "the filter is not an object literal (an identifier, a call or a member expression is not read: write the filter inline)"' 'return None' FILTER-UNRESOLVED "$FXD/bad/filter_json_parse_delete_many.js"
lintm "FILTER-UNRESOLVED: a member of DECLARED is a filter" 'return "the filter is not an object literal (an identifier, a call or a member expression is not read: write the filter inline)"' 'return None' FILTER-UNRESOLVED "$FXD/bad/filter_declared_member_delete_many.js"
lintm "FILTER-UNRESOLVED: deleteOne({}) is accepted" 'return "no key bounds the filter (every value is the empty object): it matches every document"' 'return None' FILTER-UNRESOLVED "$FXD/bad/filter_empty_delete_one.js"
lintm "FILTER-UNRESOLVED: an unresolvable filter object is accepted" 'if probs: return "the filter object cannot be resolved: " + probs[0][1]' 'if probs: return None' FILTER-UNRESOLVED "$FXD/bad/filter_spread.js"
lintm "FILTER-UNRESOLVED: a filter of empty objects is accepted" 'if len(v) == 2 and v[0].text == "{" and v[1].text == "}": continue' 'if False: continue' FILTER-UNRESOLVED "$FXD/bad/filter_only_empty_objects.js"
lintm "FILTER-UNRESOLVED: an \$or of empty objects is accepted" 'if key in ("$and", "$or", "$nor") and v and' 'if False and v and' FILTER-UNRESOLVED "$FXD/bad/filter_or_of_empty_objects.js"
lintm "FILTER-UNRESOLVED: remove() with no argument is accepted" 'why_ = filter_verdict(parts[0] if parts else [], ctx)' 'why_ = filter_verdict(parts[0], ctx) if parts else None' FILTER-UNRESOLVED "$FXD/bad/filter_remove_without_arguments.js"
lintm "FILTER-UNRESOLVED: findOneAndDelete is not a write method" 'FILTER_METHODS = {"updateOne", "updateMany", "replaceOne", "deleteOne", "deleteMany", "findOneAndUpdate", "findOneAndReplace", "findOneAndDelete",' 'FILTER_METHODS = {"updateOne", "updateMany", "replaceOne", "deleteOne", "deleteMany", "findOneAndUpdate", "findOneAndReplace",' FILTER-UNRESOLVED "$FXD/bad/filter_find_one_and_delete_identifier.js"
lintm "FILTER-UNRESOLVED: a bulkWrite filter is not judged" 'why_ = filter_verdict(value_after(body_, fk[0][2]), ctx)' 'why_ = None' FILTER-UNRESOLVED "$FXD/bad/filter_identifier_in_bulk_write.js"
lintm "FILTER-UNRESOLVED: the command forms are not judged" 'for fr, fm in command_findings(cmd, first_, ctx): add(fr, i, fm)' 'pass' FILTER-UNRESOLVED "$FXD/bad/command_delete_empty_q.js"
lintm "FILTER-UNRESOLVED: the q of a delete command is not judged" 'why = filter_verdict(m["q"], ctx) if "q" in m else "an element without a `q`"' 'why = None' FILTER-UNRESOLVED "$FXD/bad/command_delete_empty_q.js"
lintm "FILTER-UNRESOLVED: the q of an update command is not judged" 'why = filter_verdict(m["q"], ctx) if "q" in m else "an element without a `q`"' 'why = None' FILTER-UNRESOLVED "$FXD/bad/command_update_empty_q_multi.js"
lintm "FILTER-UNRESOLVED: a q that is an identifier is accepted" 'why = filter_verdict(m["q"], ctx) if "q" in m else "an element without a `q`"' 'why = None' FILTER-UNRESOLVED "$FXD/bad/command_delete_q_identifier.js"
lintm "FILTER-UNRESOLVED: a deletes array that is not a literal is accepted" 'els = literal_array(cmd + "s")' 'els = []' FILTER-UNRESOLVED "$FXD/bad/command_delete_deletes_not_literal.js"
lintm "FILTER-UNRESOLVED: findAndModify remove with no query is accepted" 'why = filter_verdict(d["query"], ctx) if "query" in d else "no `query`: the command takes an arbitrary document"' 'why = None' FILTER-UNRESOLVED "$FXD/bad/command_find_and_modify_remove.js"
lintm "FILTER-UNRESOLVED: the lowercase findandmodify is not judged" 'elif cmd in ("findAndModify", "findandmodify"):' 'elif cmd in ("findAndModify",):' FILTER-UNRESOLVED "$FXD/bad/command_findandmodify_lowercase.js"
lintm "FILTER-UNRESOLVED: the findAndModify method is not judged" 'if name == "findAndModify" and i > 0 and toks[i - 1].text == ".":' 'if False:' FILTER-UNRESOLVED "$FXD/bad/method_find_and_modify_empty_query.js"
lintm "FILTER-UNRESOLVED: the bulkWrite command is not judged" 'elif cmd == "bulkWrite":' 'elif False:' FILTER-UNRESOLVED "$FXD/bad/command_bulk_write_empty_filter.js"
lintm "AGG-WRITE-STAGE: a pipeline that is not a literal is accepted" 'if name == "aggregate" and i > 0 and toks[i - 1].text == "." and parts:' 'if False:' AGG-WRITE-STAGE "$FXD/bad/command_aggregate_pipeline_not_literal.js"
lintm "AGG-WRITE-STAGE: the pipeline of the aggregate command is not checked" 'if cmd == "aggregate":' 'if False:' AGG-WRITE-STAGE "$FXD/bad/command_aggregate_command_pipeline_not_literal.js"
lintm "SERVER-ADMIN: applyOps is not an admin command" 'ADMIN_CMDS = {"applyOps", "setParameter",' 'ADMIN_CMDS = {"setParameter",' SERVER-ADMIN "$FXD/bad/command_apply_ops.js"
lintm "BAD-SUPPRESSION: UNRECOGNISED-OPERATION can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"UNRECOGNISED-OPERATION"}' BAD-SUPPRESSION "$FXD/bad/suppression_cannot_admit_unrecognised_operation.js"
lintm "BAD-SUPPRESSION: an unknown command can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"UNRECOGNISED-OPERATION"}' BAD-SUPPRESSION "$FXD/bad/command_unknown_is_not_suppressible.js"
lintm "BAD-SUPPRESSION: DROP-COLLECTION can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"DROP-COLLECTION"}' BAD-SUPPRESSION "$FXD/bad/suppression_cannot_admit_drop_collection.js"
lintm "BAD-SUPPRESSION: UPDATE-MANY-UNBOUNDED can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"UPDATE-MANY-UNBOUNDED"}' BAD-SUPPRESSION "$FXD/bad/suppression_cannot_admit_unbounded_update.js"
lintm "BAD-SUPPRESSION: FILTER-UNRESOLVED can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"FILTER-UNRESOLVED"}' BAD-SUPPRESSION "$FXD/bad/suppression_cannot_admit_filter_unresolved.js"
lintm "a dead suppression of an unsuppressible rule is not reported as unused" 'if not any(f[0] == rule and f[2] == sid_ for f in found):' 'if False:' UNUSED-SUPPRESSION "$FXD/bad/suppression_unused.js"
lintm "OBJECT-UNRESOLVED: the objects of the script are not read" 'if not is_object_start(toks, k): continue' 'if True: continue' OBJECT-UNRESOLVED "$FXD/bad/duplicate_key_in_bulk_write_filter.js"
lintm "OBJECT-UNRESOLVED: a duplicate key is accepted" 'if key in seen: problems.append(' 'if False: problems.append(' OBJECT-UNRESOLVED "$FXD/bad/duplicate_key_in_bulk_write_filter.js"
lintm "OBJECT-UNRESOLVED: a key written twice, bare and quoted, is accepted" 'if key in seen: problems.append(' 'if False: problems.append(' OBJECT-UNRESOLVED "$FXD/bad/duplicate_key_quoted_and_bare.js"
lintm "OBJECT-UNRESOLVED: a duplicate key in the write concern is accepted" 'if key in seen: problems.append(' 'if False: problems.append(' OBJECT-UNRESOLVED "$FXD/bad/duplicate_key_in_write_concern.js"
lintm "OBJECT-UNRESOLVED: a getter is accepted" 'elif e - s == 1 and t0.kind == "ident":' 'elif True:' OBJECT-UNRESOLVED "$FXD/bad/getter_in_an_object.js"
lintm "OBJECT-UNRESOLVED: a method is accepted" 'elif e - s == 1 and t0.kind == "ident":' 'elif True:' OBJECT-UNRESOLVED "$FXD/bad/method_in_an_object.js"
lintm "OBJECT-UNRESOLVED: a __proto__ key is accepted" 'if key == "__proto__":' 'if False:' OBJECT-UNRESOLVED "$FXD/bad/proto_key_in_an_object.js"
lintm "BULKWRITE-UNRESOLVED: an operation with two keys is accepted" 'if len(ek) != 1 or match_paren(el, 0) != len(el) - 1:' 'if False:' BULKWRITE-UNRESOLVED "$FXD/bad/bulk_write_operation_with_two_keys.js"
lintm "BULKWRITE-UNRESOLVED: an operation body that is not a literal is accepted" 'if not body_ or body_[0].text != "{" or match_paren(body_, 0) != len(body_) - 1:' 'if False:' BULKWRITE-UNRESOLVED "$FXD/bad/bulk_write_operation_body_not_literal.js"
lintm "NAME-ESCAPE: a string with an escape is not marked" 'toks.append(Tok("str", "".join(buf), line, esc=esc_))' 'toks.append(Tok("str", "".join(buf), line, esc=False))' NAME-ESCAPE "$FXD/bad/command_name_hex_escape.js"
lintm "NAME-ESCAPE: a non-ASCII string is not marked" 'if ord(raw[j]) > 127: esc_ = True' 'pass' NAME-ESCAPE "$FXD/bad/command_name_non_ascii.js"
lintm "NAME-ESCAPE: names given to a name-taking call are not checked" 'if name in NAME_CALLS:' 'if False:' NAME-ESCAPE "$FXD/bad/command_name_hex_escape.js"
lintm "NAME-ESCAPE: an escaped command name passes with an allow comment" 'if name in NAME_CALLS:' 'if False:' NAME-ESCAPE "$FXD/bad/command_name_hex_escape_with_allow.js"
lintm "NAME-ESCAPE: a collection name with an escape is accepted" 'if name in NAME_CALLS:' 'if False:' NAME-ESCAPE "$FXD/bad/collection_name_escape.js"
lintm "NAME-ESCAPE: a database name with an escape is accepted" 'if name in NAME_CALLS:' 'if False:' NAME-ESCAPE "$FXD/bad/database_name_escape.js"
lintm "NAME-ESCAPE: an index name with an escape is accepted" 'if name in NAME_CALLS:' 'if False:' NAME-ESCAPE "$FXD/bad/drop_index_name_escape.js"
lintm "NAME-ESCAPE: an object key with an escape is accepted" 'if toks[ks].kind == "str" and toks[ks].esc:' 'if False:' NAME-ESCAPE "$FXD/bad/command_key_unicode_escape.js"
lintm "NAME-ESCAPE: a non-ASCII object key is accepted" 'if toks[ks].kind == "str" and toks[ks].esc:' 'if False:' NAME-ESCAPE "$FXD/bad/object_key_non_ascii.js"
lintm "NAME-ESCAPE: a bulkWrite operation name with an escape is accepted" 'if toks[ks].kind == "str" and toks[ks].esc:' 'if False:' NAME-ESCAPE "$FXD/bad/bulk_write_operation_name_escape.js"
lintm "NAME-ESCAPE: the value of the first command key is not checked" 'if len(cv) == 1 and cv[0].kind == "str" and cv[0].esc:' 'if False:' NAME-ESCAPE "$FXD/bad/command_collection_value_escape.js"
lintm "NAME-ESCAPE: a member string with an escape is not checked" 'and toks[k + 1].esc and toks[k + 2].text == "]" and k > 0' 'and False and toks[k + 2].text == "]" and k > 0' NAME-ESCAPE "$FXD/bad/member_string_escape.js"
lintm "NAME-ESCAPE: an escaped member string is normalised away" 'and not toks[k + 1].esc' 'and True' NAME-ESCAPE "$FXD/bad/member_string_escape.js"
lintm "NAME-ESCAPE: a non-ASCII identifier is accepted" 'if not t.text.isascii():' 'if False:' NAME-ESCAPE "$FXD/bad/identifier_non_ascii.js"
lintm "a command whose first entry is a spread is accepted" 'if cprobs or not cents:' 'if False:' DYNAMIC-COMMAND "$FXD/bad/command_first_entry_is_a_spread.js"
lintm "FILTER-UNRESOLVED: an \$or with one empty branch bounds the filter" 'if (key == "$or" and any(empties)) or all(empties): continue' 'if all(empties): continue' FILTER-UNRESOLVED "$FXD/bad/filter_or_with_an_empty_branch.js"
lintm "OBJECT-UNRESOLVED: no problem of any object literal is reported (ONE statement serves the computed-key, spread and command-spread inputs, which stay as input cases of their own)" 'for ix, msg in probs: add(ix, "OBJECT-UNRESOLVED", msg)' 'pass' OBJECT-UNRESOLVED "$FXD/bad/computed_key_in_an_object.js"
lintm "REASSIGNED-BINDING: && = is not seen as an assignment" 'if run in ("<", ">"): continue' 'if run in ("<", ">", "&&"): continue' REASSIGNED-BINDING "$FXD/bad/assign_and_and_handle.js"
lintm "REASSIGNED-BINDING: || = is not seen as an assignment" 'if run in ("<", ">"): continue' 'if run in ("<", ">", "||"): continue' REASSIGNED-BINDING "$FXD/bad/assign_or_or_into_declared.js"
lintm "REASSIGNED-BINDING: ** = is not seen as an assignment" 'if run in ("<", ">"): continue' 'if run in ("<", ">", "**"): continue' REASSIGNED-BINDING "$FXD/bad/assign_pow_into_member.js"
lintm "REASSIGNED-BINDING: ?? = is not seen as an assignment" 'if run in ("<", ">"): continue' 'if run in ("<", ">", "??"): continue' REASSIGNED-BINDING "$FXD/bad/assign_nullish.js"
lintm "REASSIGNED-BINDING: << = is not seen as an assignment" 'if run in ("<", ">"): continue' 'if run in ("<", ">", "<<"): continue' REASSIGNED-BINDING "$FXD/bad/assign_shift_left.js"
lintm "REASSIGNED-BINDING: >>> = is not seen as an assignment" 'if run in ("<", ">"): continue' 'if run in ("<", ">", ">>>"): continue' REASSIGNED-BINDING "$FXD/bad/assign_shift_right_unsigned.js"
lintm "REASSIGNED-BINDING: += is not seen as an assignment" 'if run in ("<", ">"): continue' 'if run in ("<", ">", "+"): continue' REASSIGNED-BINDING "$FXD/bad/assign_plus.js"
lintm "REASSIGNED-BINDING: a plain assignment to a declared name is not seen" 'if pv.kind == "punct" and pv.text in ("=", "!"): continue' 'if True: continue' REASSIGNED-BINDING "$FXD/bad/reassigned_let_binding.js"
lintm "REASSIGNED-BINDING: a write into a member of DECLARED is accepted" 'if run == "" and toks[j].kind == "ident" and j in sc.bindk and not (j > 0 and toks[j - 1].text == "."): continue' 'if run == "" and toks[j].kind == "ident": continue' REASSIGNED-BINDING "$FXD/bad/assign_member_of_data_binding.js"
lintm "REASSIGNED-BINDING: a destructuring assignment is accepted" 'if m > 0 and toks[m - 1].kind == "ident" and toks[m - 1].text in ("const", "let", "var"): continue' 'if m > 0: continue' REASSIGNED-BINDING "$FXD/bad/destructuring_assignment.js"
lintm "REASSIGNED-BINDING: a declaration is read as an assignment" 'if run == "" and toks[j].kind == "ident" and j in sc.bindk and not (j > 0 and toks[j - 1].text == "."): continue' 'pass' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "REASSIGNED-BINDING: a destructuring declaration is read as an assignment" 'if m > 0 and toks[m - 1].kind == "ident" and toks[m - 1].text in ("const", "let", "var"): continue' 'pass' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "REASSIGNED-BINDING: <= and >= are read as assignments" 'if run in ("<", ">"): continue' 'pass' clean "$FXD/good/comparisons_are_not_assignments.js"
lintm "REASSIGNED-BINDING: == and != are read as assignments" 'if pv.kind == "punct" and pv.text in ("=", "!"): continue' 'pass' clean "$FXD/good/comparisons_are_not_assignments.js"
lintm "REASSIGNED-BINDING: === and => are read as assignments" 'if nx is not None and nx.kind == "punct" and nx.text in ("=", ">"): continue' 'pass' clean "$FXD/good/comparisons_are_not_assignments.js"
lintm "REASSIGNED-BINDING: ++ is not seen as a write" 'if t.kind == "punct" and t.text in ("+", "-") and k + 1 < n' 'if False and k + 1 < n' REASSIGNED-BINDING "$FXD/bad/increment_postfix.js"
lintm "REASSIGNED-BINDING: -- is not seen as a write" 'if t.kind == "punct" and t.text in ("+", "-") and k + 1 < n' 'if False and k + 1 < n' REASSIGNED-BINDING "$FXD/bad/increment_prefix.js"
lintm "REASSIGNED-BINDING: + + (two operators) is read as ++" 'and toks[k + 1].text == t.text and not toks[k + 1].ws:' 'and toks[k + 1].text == t.text:' clean "$FXD/good/comparisons_are_not_assignments.js"
lintm "REASSIGNED-BINDING: delete is accepted" 'if t.kind == "ident" and t.text == "delete" and not' 'if False and not' REASSIGNED-BINDING "$FXD/bad/delete_operator_on_declared.js"
lintm "REASSIGNED-BINDING: delete as a command key is read as the operator" 'and not (k + 1 < n and toks[k + 1].text == ":"):' 'and True:' clean "$FXD/good/comparisons_are_not_assignments.js"
lintm "HANDLE-AS-VALUE: a handle chain is bound by let" 'toks[k - 3].kind == "ident" and toks[k - 3].text == "const"' 'toks[k - 3].kind == "ident"' HANDLE-AS-VALUE "$FXD/bad/handle_chain_in_a_let_declaration.js"
lintm "DYNAMIC-COMMAND: string-form options that are not a literal are accepted" 'add("DYNAMIC-COMMAND", i, "the options of runCommand(\"%s\", options) are not an object literal' 'pass  # "' DYNAMIC-COMMAND "$FXD/bad/string_form_options_not_literal.js"
lintm "DYNAMIC-COMMAND: string-form options that are not a literal pass with an allow comment" 'add("DYNAMIC-COMMAND", i, "the options of runCommand(\"%s\", options) are not an object literal' 'pass  # "' DYNAMIC-COMMAND "$FXD/bad/string_form_options_not_literal_suppressed.js"
lintm "DYNAMIC-COMMAND: string-form options with a spread are accepted" 'add("DYNAMIC-COMMAND", i, "the options of runCommand(\"%s\", options) cannot be resolved' 'pass  # "' DYNAMIC-COMMAND "$FXD/bad/string_form_options_spread.js"
lintm "DYNAMIC-COMMAND: string-form options that repeat the command key are accepted" 'add("DYNAMIC-COMMAND", i, "the options of runCommand(\"%s\", options) cannot be resolved' 'pass  # "' DYNAMIC-COMMAND "$FXD/bad/string_form_options_repeat_the_command_key.js"
lintm "FILTER-UNRESOLVED: the filters in string-form options are not judged (delete, update, findAndModify, db.runCommand and adminCommand all go through this one call, each an input case of its own)" 'for fr, fm in command_findings(cmd, eq, ctx): add(fr, i, fm)' 'pass' FILTER-UNRESOLVED "$FXD/bad/string_form_delete_with_options.js"
lintm "AGG-WRITE-STAGE: the pipeline in string-form options is not checked" 'if cmd in ("aggregate",):' 'if False:' AGG-WRITE-STAGE "$FXD/bad/string_form_aggregate_pipeline_not_literal.js"
lintm "AGG-WRITE-STAGE: the options of aggregate() are not read" 'if len(parts) >= 2:
                p1 = parts[1]
                oents' 'if False:
                p1 = parts[1]
                oents' AGG-WRITE-STAGE "$FXD/bad/aggregate_out_option.js"
lintm "AGG-WRITE-STAGE: aggregate options that are not a literal are accepted" 'else (None, None)' 'else ([], [])' AGG-WRITE-STAGE "$FXD/bad/aggregate_options_not_literal.js"
lintm "AGG-WRITE-STAGE: the aggregate option out is accepted" 'elif any(key in ("out", "$out", "merge", "$merge") for key, _ks, _vs, _ve in oents):' 'elif False:' AGG-WRITE-STAGE "$FXD/bad/aggregate_out_option.js"
lintm "TTL-INDEX: the key expireAfterSeconds is not looked for in any object literal (ONE statement serves the createIndex, createIndexes command, collMod, createCollection, time series, string-form and variable-held inputs, which stay as input cases of their own)" 'if key == "expireAfterSeconds":
                add(ks, "TTL-INDEX"' 'if False:
                add(ks, "TTL-INDEX"' TTL-INDEX "$FXD/bad/ttl_index_option.js"
# ---- options and arguments (OPTIONS-UNRESOLVED / VIEW-CREATE), the effective command, for-heads and array mutators ----
lintm "OPTIONS-UNRESOLVED: the argument positions of the methods are not read" 'if name in METHOD_ARGS and i > 0 and toks[i - 1].text == ".":' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/options_in_a_variable_ttl.js"
lintm "OPTIONS-UNRESOLVED: an options variable is read as an object literal" 'if sl[0].kind != "punct" or sl[0].text != "{" or match_paren(sl, 0) != len(sl) - 1:' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/options_in_a_variable_ttl.js"
lintm "OPTIONS-UNRESOLVED: an option key outside the allowlist is accepted (ONE statement serves createIndex, createCollection, update, aggregate and command keys, each an input case of its own)" 'if key not in allow:' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/create_index_unknown_option_key.js"
lintm "OPTIONS-UNRESOLVED: an option value that is a variable is accepted (createIndex and command values)" 'if key not in free and not judge_value(sl[vs:ve], ctx, key):' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/option_value_in_a_variable.js"
lintm "OPTIONS-UNRESOLVED: a command value that is a variable is accepted" 'if key not in free and not judge_value(sl[vs:ve], ctx, key):' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/command_value_in_a_variable.js"
lintm "OPTIONS-UNRESOLVED: a DECLARED member is not accepted as options" 'if ctx.declared_path_ok(sl, declared_ok): return []' 'pass' clean "$FXD/good/declared_members_stand_where_literals_do.js"
lintm "OPTIONS-UNRESOLVED: a const alias of DECLARED is not a DECLARED member" 'elif is_declared_chain(init, j + 1, sc): kd = "declared"' 'elif False: kd = "declared"' clean "$FXD/good/dynamic_options_are_not_judged.js"
lintm "OPTIONS-UNRESOLVED: a loop variable over DECLARED is not a DECLARED member" '"declared" if is_declared_chain(toks[j + 1:cl], j + 1, sc)' '"declared" if False' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "OPTIONS-UNRESOLVED: the keys / document positions are not read (ONE statement serves the createIndex keys, the update document and their DECLARED variants, each an input case of its own)" 'if not (lit_ or (kind == "keys" and ctx.declared_path_ok(part, [IDX_KEY_PATH]))):' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/create_index_keys_variable.js"
lintm "OPTIONS-UNRESOLVED: the name of createCollection is not read" 'if not ((len(part) == 1 and part[0].kind == "str") or ctx.declared_path_ok(part, [SCHEMA_NAME_PATH])):' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/create_collection_name_variable.js"
lintm "OPTIONS-UNRESOLVED: the flag of a legacy update is not read" 'if not (len(part) == 1 and part[0].text in ("true", "false")):' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/update_flag_not_a_literal.js"
lintm "OPTIONS-UNRESOLVED: an extra argument is accepted" 'if len(parts) > len(spec):' 'if False:' OPTIONS-UNRESOLVED "$FXD/bad/insert_extra_argument.js"
lintm "OPTIONS-UNRESOLVED: the u of an update command element is not read" 'if key == "u" and not' 'if False and not' OPTIONS-UNRESOLVED "$FXD/bad/command_update_u_in_a_variable.js"
lintm "OPTIONS-UNRESOLVED: the specs of a createIndexes command are not read" 'for a, b in split_idx(v, 1, len(v) - 1): out += judge_options(v[a:b], IDX_SPEC, ctx, "an index spec of the createIndexes command")' 'pass' OPTIONS-UNRESOLVED "$FXD/bad/command_create_indexes_element_unknown_key.js"
lintm "OPTIONS-UNRESOLVED: the index of a collMod command is not read" 'if cmd == "collMod" and "index" in d and' 'if False and "index" in d and' OPTIONS-UNRESOLVED "$FXD/bad/coll_mod_index_unknown_key.js"
lintm "VIEW-CREATE: viewOn is accepted" 'if key == "viewOn" or (view and key == "pipeline"):' 'if False:' VIEW-CREATE "$FXD/bad/create_collection_view.js"
lintm "VIEW-CREATE: a view through the create command is accepted" 'if key == "viewOn" or (view and key == "pipeline"):' 'if False:' VIEW-CREATE "$FXD/bad/create_command_view.js"
lintm "VIEW-CREATE: a view definition changed through collMod is accepted" 'if key == "viewOn" or (view and key == "pipeline"):' 'if False:' VIEW-CREATE "$FXD/bad/coll_mod_view.js"
lintm "VIEW-CREATE: a pipeline alone makes a view" '(view and key == "pipeline")' '(False and key == "pipeline")' VIEW-CREATE "$FXD/bad/create_collection_pipeline_only.js"
lintm "VIEW-CREATE: a view can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"VIEW-CREATE"}' BAD-SUPPRESSION "$FXD/bad/create_collection_view_with_allow.js"
lintm "OPTIONS-UNRESOLVED can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"OPTIONS-UNRESOLVED"}' BAD-SUPPRESSION "$FXD/bad/suppression_cannot_admit_options_unresolved.js"
lintm "TTL-INDEX can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"TTL-INDEX"}' BAD-SUPPRESSION "$FXD/bad/suppression_cannot_admit_ttl_index.js"
lintm "effective command: the string form is not read" 'if len(f) == 1 and f[0].kind == "str": eff.add(f[0].text)' 'if False: eff.add(f[0].text)' COLLMOD-VALIDATOR-NO-STAGING "$FXD/bad/string_form_coll_mod_no_staging.js"
lintm "effective command: the string form of createIndexes is not read (unique)" 'if len(f) == 1 and f[0].kind == "str": eff.add(f[0].text)' 'if False: eff.add(f[0].text)' UNIQUE-INDEX-ON-EXISTING "$FXD/bad/string_form_create_indexes_unique.js"
lintm "effective command: the first key of the object form is not read" 'if e: eff.add(e[0][0])' 'if False: eff.add(e[0][0])' COLLMOD-VALIDATOR-NO-STAGING "$FXD/bad/collmod_validator_no_staging.js"
lintm "effective command: createIndex is not a createIndexes (unique)" 'if i > 0 and toks[i - 1].text == "." and name in METHOD_CMD: eff.add(METHOD_CMD[name])' 'pass' UNIQUE-INDEX-ON-EXISTING "$FXD/bad/unique_index_literal.js"
lintm "REASSIGNED-BINDING: a for head without a declaration is accepted" 'if cl > 0 and first not in ("const", "let", "var"):' 'if False:' REASSIGNED-BINDING "$FXD/bad/for_of_without_declaration_global.js"
lintm "REASSIGNED-BINDING: a for-in head without a declaration is accepted" 'if cl > 0 and first not in ("const", "let", "var"):' 'if False:' REASSIGNED-BINDING "$FXD/bad/for_in_without_declaration_declared.js"
lintm "REASSIGNED-BINDING: a for head with a member target is accepted" 'if cl > 0 and first not in ("const", "let", "var"):' 'if False:' REASSIGNED-BINDING "$FXD/bad/for_of_without_declaration_member.js"
lintm "REASSIGNED-BINDING: a for head over the handle is accepted" 'if cl > 0 and first not in ("const", "let", "var"):' 'if False:' REASSIGNED-BINDING "$FXD/bad/for_of_without_declaration_handle.js"
lintm "REASSIGNED-BINDING: a for head with a declaration is read as a write" 'if cl > 0 and first not in ("const", "let", "var"):' 'if cl > 0:' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "REASSIGNED-BINDING: an array mutator on DECLARED is accepted" 'if t.kind == "ident" and t.text in ARRAY_MUTATORS and k > 0' 'if False and k > 0' REASSIGNED-BINDING "$FXD/bad/declared_array_mutated_by_push.js"
lintm "REASSIGNED-BINDING: an array mutator on an alias of DECLARED is accepted" 'if root is not None and root.kind == "ident" and (root.text == "DECLARED" or sc.kind.get(root.text) == "declared"):' 'if root is not None and root.kind == "ident" and root.text == "DECLARED":' REASSIGNED-BINDING "$FXD/bad/declared_alias_array_mutated_by_sort.js"
flush_
part c   # BOUNDARY
lm_control uncounted   # part c judges its own mutants: the same control, uncounted (the case count stays what part b had)
# ---- PARITY MATRIX: every rule that inspects a COMMAND is generated in its three spellings (method, object form, string form) from ONE row, and must raise the SAME rule in each. The rows are the
# input; the object and string spellings are rendered from the command and its body, so a spelling cannot be forgotten. COMMAND_RULES in the lint lists the rules that inspect a command: a rule
# without a row here fails this selftest, so a future rule cannot skip it.
# ---- WRITE-IN-LOOP, FILTER values, VALIDATION-RELAXED, BYPASS-VALIDATION, DECLARED paths ----
lintm "FILTER-UNRESOLVED: the values of a filter are not read (ONE statement serves the callback-parameter, loop-variable, binding, call-result, nested, command q, bulkWrite and string-form inputs, each an input case of its own)" 'bad = filter_values_verdict(sl, ctx)' 'bad = None' FILTER-UNRESOLVED "$FXD/bad/filter_value_from_data_binding.js"
lintm "FILTER-UNRESOLVED: a value from a callback parameter is accepted" 'bad = filter_values_verdict(sl, ctx)' 'bad = None' FILTER-UNRESOLVED "$FXD/bad/filter_value_from_callback_parameter.js"
lintm "FILTER-UNRESOLVED: a value constructor is not a value" 'if nm in VALUE_CTORS and nxt is not None and nxt.text == "(": continue' 'pass' clean "$FXD/good/filter_values_may_be_constructors.js"
lintm "FILTER-UNRESOLVED: a key is read as a value" 'if nxt is not None and nxt.text == ":" and prev is not None and prev.text in ("{", ","): continue   # a key' 'pass' clean "$FXD/good/filter_values_may_be_declared.js"
lintm "WRITE-IN-LOOP: a write in a callback is accepted" 'ranges.append((k + 2, arrow_body_end(toks, k + 2), "a callback (an arrow function)"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_foreach_delete_one.js"
lintm "WRITE-IN-LOOP: an updateOne in a callback is accepted" 'ranges.append((k + 2, arrow_body_end(toks, k + 2), "a callback (an arrow function)"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_foreach_update_one.js"
lintm "WRITE-IN-LOOP: a write in a nested callback is accepted" 'ranges.append((k + 2, arrow_body_end(toks, k + 2), "a callback (an arrow function)"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_nested_callback.js"
lintm "WRITE-IN-LOOP: an insertOne in a callback is accepted" 'ranges.append((k + 2, arrow_body_end(toks, k + 2), "a callback (an arrow function)"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_foreach_insert_one.js"
lintm "WRITE-IN-LOOP: a for...of over a cursor may write" 'ranges.append((cl + 1, arrow_body_end(toks, cl + 1), "a `for` loop over something that is not a DECLARED member"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_for_of_cursor.js"
lintm "WRITE-IN-LOOP: a for...of over an array literal may write" 'ranges.append((cl + 1, arrow_body_end(toks, cl + 1), "a `for` loop over something that is not a DECLARED member"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_for_of_array_literal.js"
lintm "WRITE-IN-LOOP: a while loop may write" 'if cl > 0: ranges.append((cl + 1, arrow_body_end(toks, cl + 1), "a `while` loop"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_while_has_next.js"
lintm "WRITE-IN-LOOP: a do loop may write" 'ranges.append((k + 1, arrow_body_end(toks, k + 1), "a `do` loop"))' 'pass' WRITE-IN-LOOP "$FXD/bad/write_in_do_while.js"
lintm "WRITE-IN-LOOP: a runCommand in a callback is not a write" 'WRITE_LOOP_CALLS = WRITE_FNS | ROLE_FNS | {"runCommand",' 'WRITE_LOOP_CALLS = WRITE_FNS | ROLE_FNS | {' WRITE-IN-LOOP "$FXD/bad/write_in_foreach_run_command.js"
lintm "WRITE-IN-LOOP: a createIndex in a callback is not a write" '{"runCommand", "adminCommand", "createIndex", "createIndexes", "createCollection"' '{"runCommand", "adminCommand", "createCollection"' WRITE-IN-LOOP "$FXD/bad/write_in_map_create_index.js"
lintm "WRITE-IN-LOOP can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"WRITE-IN-LOOP"}' BAD-SUPPRESSION "$FXD/bad/suppression_cannot_admit_write_in_loop.js"
lintm "VALIDATION-RELAXED cannot be suppressed (a staged rollout needs it to be)" '"UNIQUE-INDEX-ON-EXISTING", "REINDEX", "VALIDATION-RELAXED"}' '"UNIQUE-INDEX-ON-EXISTING", "REINDEX"}' clean "$FXD/good/0001_all_good.js"
lintm "BYPASS-VALIDATION: bypassDocumentValidation is accepted (ONE statement serves updateMany, insertMany, findOneAndUpdate, bulkWrite and the insert command, each an input case of its own)" 'if key == "bypassDocumentValidation":' 'if False:' BYPASS-VALIDATION "$FXD/bad/bypass_validation_update_many.js"
lintm "BYPASS-VALIDATION can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"BYPASS-VALIDATION"}' BAD-SUPPRESSION "$FXD/bad/bypass_validation_with_allow.js"
lintm "WRITE-CONCERN-WEAK: w 0 or 1 in any options object is accepted" 'if wk == "w" and len(wv[wvs:wve]) == 1 and' 'if False and len(wv[wvs:wve]) == 1 and' WRITE-CONCERN-WEAK "$FXD/bad/write_concern_w0_in_create_collection.js"
lintm "OPTIONS-UNRESOLVED: any DECLARED member is a valid options object" 'if ctx.declared_path_ok(sl, declared_ok): return []' 'if True: return []' OPTIONS-UNRESOLVED "$FXD/bad/declared_whole_tree_as_create_options.js"
lintm "OPTIONS-UNRESOLVED: an index spec is valid collection options" 'DECL_OPTS_PATHS = {"createIndex": [IDX_SPEC_PATH], "createIndexes": [IDX_SPEC_PATH], "createCollection": [SCHEMA_PATH]}' 'DECL_OPTS_PATHS = {"createIndex": [IDX_SPEC_PATH], "createIndexes": [IDX_SPEC_PATH], "createCollection": [SCHEMA_PATH, IDX_SPEC_PATH]}' OPTIONS-UNRESOLVED "$FXD/bad/declared_index_spec_as_collection_options.js"
lintm "OPTIONS-UNRESOLVED: a schema is valid index options" 'DECL_OPTS_PATHS = {"createIndex": [IDX_SPEC_PATH],' 'DECL_OPTS_PATHS = {"createIndex": [IDX_SPEC_PATH, SCHEMA_PATH],' OPTIONS-UNRESOLVED "$FXD/bad/declared_schema_as_index_options.js"
lintm "OPTIONS-UNRESOLVED: a path prefix is a validated DECLARED path (DECLARED itself, a whole tree)" 'any(len(p) == len(q) and all(' 'any(all(' OPTIONS-UNRESOLVED "$FXD/bad/declared_whole_tree_as_index_options.js"
lintm "OPTIONS-UNRESOLVED: any DECLARED member is the keys of an index" 'kind == "keys" and ctx.declared_path_ok(part, [IDX_KEY_PATH])' 'kind == "keys" and ctx.declared(part)' OPTIONS-UNRESOLVED "$FXD/bad/declared_as_index_keys_wrong_path.js"
lintm "OPTIONS-UNRESOLVED: a DECLARED member is an update document" 'kind == "keys" and ctx.declared_path_ok(part, [IDX_KEY_PATH])' 'ctx.declared(part)' OPTIONS-UNRESOLVED "$FXD/bad/declared_as_update_document.js"
lintm "OPTIONS-UNRESOLVED: any DECLARED member is a collection name" 'or ctx.declared_path_ok(part, [SCHEMA_NAME_PATH])' 'or ctx.declared(part)' OPTIONS-UNRESOLVED "$FXD/bad/declared_as_collection_name_wrong_path.js"
lintm "OPTIONS-UNRESOLVED: a DECLARED member is valid update options" 'declared_ok=DECL_OPTS_PATHS.get(name, ()))' 'declared_ok=[["*"], ["*", "*"], ["*", "*", "*"]])' OPTIONS-UNRESOLVED "$FXD/bad/declared_as_update_options.js"
lintm "the path of a DECLARED alias is not tracked" 'if path is not None and kd == "declared": sc.path[name] = path' 'pass' clean "$FXD/good/declared_members_stand_where_literals_do.js"
lintm "OPTIONS-UNRESOLVED: a DECLARED member is not accepted as a value" '    return key in VALUE_PATHS and ctx.declared_path_ok(v, VALUE_PATHS[key])' '    return False' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "OPTIONS-UNRESOLVED: any DECLARED chain is a value (by its last token or by nothing at all)" '    return key in VALUE_PATHS and ctx.declared_path_ok(v, VALUE_PATHS[key])' '    return ctx.declared(v)' OPTIONS-UNRESOLVED "$FXD/bad/declared_value_wrong_path_name.js"
lintm "OPTIONS-UNRESOLVED: a DECLARED value under a key with no validated path is accepted" '    return key in VALUE_PATHS and ctx.declared_path_ok(v, VALUE_PATHS[key])' '    return ctx.declared_path_ok(v, VALUE_PATHS.get(key, [["indexes", "*"]]))' OPTIONS-UNRESOLVED "$FXD/bad/declared_value_in_a_comment_key.js"
lintm "OPTIONS-UNRESOLVED: a DECLARED prefix of a validated path is a value" 'any(len(p) == len(q) and all(' 'any(all(' OPTIONS-UNRESOLVED "$FXD/bad/declared_value_wrong_path_validator.js"
lintm "OPTIONS-UNRESOLVED: the u of an update command may be a DECLARED member" 'if key == "u" and not (e[vs:ve] and (e[vs].text in ("{", "[") and match_paren(e[vs:ve], 0) == ve - vs - 1)):' 'if False and not (e[vs:ve]):' OPTIONS-UNRESOLVED "$FXD/bad/declared_update_u_in_a_command.js"
lintm "FILTER-UNRESOLVED: a DECLARED chain of any path is a filter value (the whole tree, a validator)" 'if ctx.declared_path_ok(sl[idx:e_], FILTER_VALUE_PATHS): continue' 'continue' FILTER-UNRESOLVED "$FXD/bad/filter_value_declared_whole_tree.js"
lintm "FILTER-UNRESOLVED: a DECLARED validator is a filter value" 'if ctx.declared_path_ok(sl[idx:e_], FILTER_VALUE_PATHS): continue' 'continue' FILTER-UNRESOLVED "$FXD/bad/filter_value_declared_wrong_path.js"
lintm "FILTER-UNRESOLVED: a DECLARED scalar is not a filter value" 'if ctx.declared_path_ok(sl[idx:e_], FILTER_VALUE_PATHS): continue' 'if ctx.declared_path_ok(sl[idx:e_], []): continue' clean "$FXD/good/filter_values_may_be_declared.js"
lintm "FILTER-UNRESOLVED: a DECLARED loop variable is not a value" 'or (ctx.sc.kind.get(nm) == "declared" and ctx.sc.visible(nm, ctx.pos.get(id(t), -1))):' ':' clean "$FXD/good/filter_values_may_be_declared.js"
lintm "WRITE-IN-LOOP: a for...of over DECLARED is not exempt" 'if decl and of is not None and ctx.declared_path_ok(toks[of + 1:cl], LOOP_PATHS): continue' 'if False: continue' clean "$FXD/good/roots_callbacks_and_injected_data.js"
lintm "WRITE-IN-LOOP: a for...of over a DECLARED member that is not the index list may write (the tree, the schemas, a member of a spec)" 'LOOP_PATHS = [["indexes", "*"]]' 'LOOP_PATHS = [[], ["*"], ["*", "*", "*", "*"]]' WRITE-IN-LOOP "$FXD/bad/write_in_loop_over_declared_schemas.js"
lintm "WRITE-IN-LOOP: a for...of over DECLARED itself may write" 'LOOP_PATHS = [["indexes", "*"]]' 'LOOP_PATHS = [[], ["*"], ["*", "*", "*", "*"]]' WRITE-IN-LOOP "$FXD/bad/write_in_loop_over_declared_root.js"
lintm "WRITE-IN-LOOP: a for...of over a member of an index spec may write" 'LOOP_PATHS = [["indexes", "*"]]' 'LOOP_PATHS = [[], ["*"], ["*", "*", "*", "*"]]' WRITE-IN-LOOP "$FXD/bad/write_in_loop_over_declared_member_of_an_index.js"
lintm "VALIDATION-OFF: a value outside strict / moderate and error / warn is accepted (ONE statement serves collMod, create and createCollection in every spelling, each an input case of its own)" 'elif not ctx.declared_path_ok(v, VALUE_PATHS[key]):' 'elif False:' VALIDATION-OFF "$FXD/bad/validation_off_level_coll_mod.js"
lintm "VALIDATION-OFF: a DECLARED value at a path the module check does not pin is accepted (a chain that only ENDS in the field name)" 'elif not ctx.declared_path_ok(v, VALUE_PATHS[key]):' 'elif not ctx.declared(v):' VALIDATION-OFF "$FXD/bad/validation_off_declared_wrong_path_indexes.js"
lintm "VALIDATION-OFF: the other field of a schema is accepted as the level" 'elif not ctx.declared_path_ok(v, VALUE_PATHS[key]):' 'elif not ctx.declared(v):' VALIDATION-OFF "$FXD/bad/validation_off_declared_wrong_member.js"
lintm "VALIDATION-OFF: a variable is accepted as the level" 'elif not ctx.declared_path_ok(v, VALUE_PATHS[key]):' 'elif False:' VALIDATION-OFF "$FXD/bad/validation_off_not_a_literal.js"
lintm "VALIDATION-OFF: the DECLARED value the module check pins is refused" 'elif not ctx.declared_path_ok(v, VALUE_PATHS[key]):' 'elif True:' clean "$FXD/good/validation_pinned_by_the_module_check.js"
lintm "VALIDATION-OFF: strict and error are refused" 'if len(v) == 1 and v[0].kind == "str" and v[0].text == strict: pass' 'if False: pass' clean "$FXD/good/validation_pinned_by_the_module_check.js"
lintm "VALIDATION-RELAXED: moderate and warn are not the staging step" 'elif len(v) == 1 and v[0].kind == "str" and v[0].text == staging:' 'elif False:' VALIDATION-RELAXED "$FXD/bad/validation_moderate_coll_mod_is_relaxed.js"
lintm "VALIDATION-RELAXED: warn on a string-form create is not the staging step" 'elif len(v) == 1 and v[0].kind == "str" and v[0].text == staging:' 'elif False:' VALIDATION-RELAXED "$FXD/bad/validation_warn_string_form_is_relaxed.js"
lintm "VALIDATION-OFF can be suppressed" 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE' 'UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE - {"VALIDATION-OFF"}' BAD-SUPPRESSION "$FXD/bad/validation_off_cannot_be_suppressed.js"
# ---- the per-document loop matrix: every form of loop (callback, for...of, while, do) times every kind of write is generated and must raise WRITE-IN-LOOP ----
LOOPD="$T/loops"; mkdir -p "$LOOPD"
python3 -B -I - "$LOOPD" <<'PYL' > "$T/loops.list"
import os, sys
out = sys.argv[1]
WC = 'writeConcern: { w: "majority", wtimeout: 5000 }'
H = 'const appdb = db.getSiblingDB("app");\n'
WRITES = {
 "delete_one": 'appdb.items.deleteOne({ _id: d._id }, { %s });' % WC,
 "update_one": 'appdb.items.updateOne({ _id: d._id }, { $set: { a: 1 } }, { %s });' % WC,
 "replace_one": 'appdb.items.replaceOne({ _id: d._id }, { a: 1 }, { %s });' % WC,
 "insert_one": 'appdb.items.insertOne({ a: 1 }, { %s });' % WC,
 "run_command_delete": 'appdb.runCommand({ delete: "items", deletes: [{ q: { a: 1 }, limit: 0 }], %s });' % WC,
 "run_command_string": 'appdb.items.runCommand("insert", { documents: [{ a: 1 }], %s });' % WC,
 "create_index": 'appdb.items.createIndex({ a: 1 }, { name: "a_1" });',
}
FORMS = {
 "foreach": 'appdb.items.find({}).forEach((d) => { W });',
 "map": 'appdb.items.find({}).toArray().map((d) => { W return 1; });',
 "filter": 'appdb.items.find({}).toArray().filter((d) => { W return true; });',
 "reduce": 'appdb.items.find({}).toArray().reduce((a, d) => { W return a; }, 0);',
 "some": 'appdb.items.find({}).toArray().some((d) => { W return false; });',
 "every": 'appdb.items.find({}).toArray().every((d) => { W return true; });',
 "foreach_expression_body": 'appdb.items.find({}).forEach((d) => W);',
 "foreach_over_array_literal": '[1, 2].forEach((d) => { W });',
 "foreach_nested": 'appdb.items.find({}).forEach((d) => { [1].forEach((e) => { W }); });',
 "for_of_cursor": 'for (const d of appdb.items.find({}).toArray()) { W }',
 "for_of_cursor_no_braces": 'for (const d of appdb.items.find({}).toArray()) W',
 "for_of_array_literal": 'for (const d of [1, 2]) { W }',
 "for_of_data_binding": 'const rows = appdb.items.find({}).toArray();\nfor (const d of rows) { W }',
 "while_has_next": 'const cur = appdb.items.find({});\nwhile (cur.hasNext()) { W }',
 "while_true": 'while (true) { W }',
 "do_while": 'do { W } while (false);',
 "for_in_declared_as_object": 'for (const d in appdb.items.find({}).toArray()) { W }',
}
names = []
for fn, form in FORMS.items():
    for wn, w in WRITES.items():
        name = "loop_%s_%s" % (fn, wn)
        open(os.path.join(out, name + ".js"), "w").write(H + form.replace("W", w.rstrip(";") if "=> W)" in form else w) + "\n")
        names.append(name)
print("\n".join(names))
PYL
while read -r ln; do lintc "write in a loop: $ln" WRITE-IN-LOOP "$LOOPD/$ln.js"; done < "$T/loops.list"
PAR="$T/par"; mkdir -p "$PAR"
python3 -B -I - "$PAR" "$LINT" <<'PYP' > "$T/par.list"
import os, re, sys
out, lint = sys.argv[1], sys.argv[2]
WC = 'writeConcern: { w: "majority", wtimeout: 5000 }'
H = 'const appdb = db.getSiblingDB("app");\n'
# rule | command | body of the command (after the collection) | method spelling ("-" when the shell has none)
ROWS = [
 ("UNIQUE-INDEX-ON-EXISTING", "createIndexes", 'indexes: [{ key: { t: 1 }, name: "t", unique: true }], ' + WC, 'appdb.items.createIndex({ t: 1 }, { name: "t", unique: true });'),
 ("TTL-INDEX", "createIndexes", 'indexes: [{ key: { t: 1 }, name: "t", expireAfterSeconds: 0 }], ' + WC, 'appdb.items.createIndex({ t: 1 }, { name: "t", expireAfterSeconds: 0 });'),
 ("warn:BACKGROUND-OPTION", "createIndexes", 'indexes: [{ key: { t: 1 }, name: "t", background: true }], ' + WC, 'appdb.items.createIndex({ t: 1 }, { name: "t", background: true });'),
 ("COLLMOD-VALIDATOR-NO-STAGING", "collMod", 'validator: { qty: { $gte: 0 } }', "-"),
 ("TTL-INDEX", "collMod", 'index: { keyPattern: { t: 1 }, expireAfterSeconds: 1 }', "-"),
 ("SERVER-JS", "collMod", 'validator: { $where: "1" }, validationLevel: "off"', "-"),
 ("DROP-COLLECTION", "drop", "", "appdb.items.drop();"),
 ("DROP-DATABASE", "dropDatabase", "", "appdb.dropDatabase();"),
 ("DROP-ALL-INDEXES", "dropIndexes", 'index: "*"', 'appdb.items.dropIndex("*");'),
 ("RENAME-COLLECTION", "renameCollection", 'to: "app.other"', 'appdb.items.renameCollection("other");'),
 ("CONVERT-TO-CAPPED", "convertToCapped", "size: 1000", "appdb.items.convertToCapped(1000);"),
 ("REINDEX", "reIndex", "", "appdb.items.reIndex();"),
 ("WRITE-WITHOUT-CONCERN", "insert", "documents: [{ a: 1 }]", "appdb.items.insertOne({ a: 1 });"),
 ("FILTER-UNRESOLVED", "delete", "deletes: [{ q: {}, limit: 0 }], " + WC, "appdb.items.deleteMany({}, { " + WC + " });"),
 ("FILTER-UNRESOLVED", "update", "updates: [{ q: {}, u: { $set: { a: 1 } }, multi: true }], " + WC, "appdb.items.updateMany({}, { $set: { a: 1 } }, { " + WC + " });"),
 ("FILTER-UNRESOLVED", "findAndModify", "query: {}, remove: true, " + WC, "appdb.items.findOneAndDelete({}, { " + WC + " });"),
 ("AGG-WRITE-STAGE", "aggregate", 'pipeline: [{ $out: "c" }], cursor: {}', 'appdb.items.aggregate([{ $out: "c" }]);'),
 ("VIEW-CREATE", "create", 'viewOn: "secrets", pipeline: []', 'appdb.createCollection("items", { viewOn: "secrets", pipeline: [] });'),
 ("TTL-INDEX", "create", 'timeseries: { timeField: "t" }, expireAfterSeconds: 1', 'appdb.createCollection("items", { timeseries: { timeField: "t" }, expireAfterSeconds: 1 });'),
 ("OPTIONS-UNRESOLVED", "create", "mystery: 1", 'appdb.createCollection("items", { mystery: 1 });'),
 ("OPTIONS-UNRESOLVED", "insert", "documents: [{ a: 1 }], mystery: 1, " + WC, 'appdb.items.insertOne({ a: 1 }, { mystery: 1, ' + WC + ' });'),
 ("ROLE-USER-CHANGE", "createUser", "roles: []", 'appdb.createUser({ user: "u", roles: [] });'),
 ("SERVER-ADMIN", "setParameter", "x: 1", "-"),
 ("VALIDATION-OFF", "collMod", 'validationLevel: "off"', "-"),
 ("VALIDATION-OFF", "create", 'validationLevel: "strikt"', 'appdb.createCollection("items", { validationLevel: "strikt" });'),
 ("VALIDATION-RELAXED", "collMod", 'validationLevel: "moderate"', "-"),
 ("VALIDATION-RELAXED", "create", 'validationAction: "warn"', 'appdb.createCollection("items", { validationAction: "warn" });'),
 ("BYPASS-VALIDATION", "insert", "documents: [{ a: 1 }], bypassDocumentValidation: true, " + WC, 'appdb.items.insertOne({ a: 1 }, { bypassDocumentValidation: true, ' + WC + ' });'),
 ("WRITE-CONCERN-WEAK", "createIndexes", 'indexes: [{ key: { t: 1 }, name: "t" }], writeConcern: { w: 0 }', 'appdb.items.createIndex({ t: 1 }, { name: "t", writeConcern: { w: 0 } });'),
 ("WRITE-IN-LOOP", "delete", "deletes: [{ q: { a: 1 }, limit: 0 }], " + WC, "appdb.items.deleteOne({ a: 1 }, { " + WC + " });", "appdb.items.find({}).forEach((d) => { @@ });"),
 ("WRITE-IN-LOOP", "insert", "documents: [{ a: 1 }], " + WC, "appdb.items.insertOne({ a: 1 }, { " + WC + " });", "for (const d of appdb.items.find({}).toArray()) { @@ }"),
 ("WRITE-IN-LOOP", "update", "updates: [{ q: { a: 1 }, u: { $set: { a: 2 } } }], " + WC, "appdb.items.updateOne({ a: 1 }, { $set: { a: 2 } }, { " + WC + " });", "const cur = appdb.items.find({});\nwhile (cur.hasNext()) { @@ }"),
]
seen = set()
for n, row in enumerate(ROWS):
    rule, cmd, body, meth = row[:4]
    wrap = row[4] if len(row) > 4 else "@@"
    rn = rule.split(":")[-1]
    seen.add(rn)
    spell = {"object": 'appdb.runCommand({ %s: "items"%s });\n' % (cmd, (", " + body) if body else ""),
             "string": 'appdb.items.runCommand("%s"%s);\n' % (cmd, (", { " + body + " }") if body else "")}
    if meth != "-": spell["method"] = meth + "\n"
    for sp, code in spell.items():
        name = "par_%02d_%s_%s" % (n, rn, sp)
        open(os.path.join(out, name + ".js"), "w").write(H + wrap.replace("@@", code.rstrip("\n")) + "\n")
        print("%s %s %s" % (name, rule, os.path.join(out, name + ".js")))
src = open(lint).read()
m = re.search(r"COMMAND_RULES = \(([^)]*)\)", src)
need = re.findall(r'"([A-Z-]+)"', m.group(1)) if m else []
for r in need:
    if r not in seen: print("MISSING %s %s -" % (r, r))
if not need: print("MISSING COMMAND_RULES none -")
PYP
parity() { claim_ || return 0
  if grep -q '^MISSING ' "$T/par.list"; then bad=1; echo "FAIL parity: a rule that inspects a command has no row in the matrix: $(grep '^MISSING ' "$T/par.list" | head -n 3 | tr '\n' ' ')"; else pass=$((pass+1)); echo "RED  parity: every rule listed in COMMAND_RULES has a row"; fi; }
while read -r pn pw pf; do
  case $pn in MISSING) continue;; esac
  lintc "parity $pn -> $pw" "$pw" "$pf"
done < "$T/par.list"
flush_
parity
flush_
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run registered, and every earlier case must
# have reported ok once (this case counts itself in both modes)
CURPART=$HOOK_PART
if claim_; then
  hook=$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
  if [ "$hook" = "$total" ] && [ $((pass+1)) = "$total" ]; then pass=$((pass+1)); echo "RED  selftest-count: the count hook equals this run, every case reported once"
  else bad=1; echo "FAIL selftest-count: hook says '$hook', this run registered $total, reported ok $pass"; fi
fi
[ -z "$CNT" ] || { if [ -n "${MONGO_SELFTEST_OWNERS:-}" ]; then i=1; while [ "$i" -le "$idx" ]; do echo "owner c$i ${owner[i]}"; i=$((i+1)); done; fi; echo "would run: $total ok"; exit 0; }   # every mut call ends in one ok when green
echo "mongo-selftest: $pass ok (mutations RED of $total)"
[ "$bad" = 0 ] && [ "$pass" = "$total" ]
