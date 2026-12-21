#!/usr/bin/env bash
# cassandra-selftest.sh - hermetic: drives scripts/cassandra-check.sh over a scratch copy of the real module, one or more mutations per
# rule (including every bypass a reviewer found in the earlier database modules: a quoted or schema-qualified name, a second spelling of
# a privilege, a duplicate yaml key, a key under the wrong section, flow-style ports, an unhardened extra service...). Each mutation is
# asserted APPLIED (the tree differs afterwards) and must turn exactly its rule RED WITH ITS MESSAGE; the unmutated control must be green.
# bash, python3 and coreutils only; no docker. Prints `N ok, M failed`; exit 1 on any failure.
# ONLY_RULE=RULE runs only that rule's mutations (scripts/tests/cassandra-neuter.sh uses it).
# shellcheck disable=SC2016,SC2034  # the mutation strings (and the variables they name) are single-quoted on purpose: they are eval-ed inside the scratch copy
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detach
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/cassandra-check.sh
if [ -f "$MOD/module.json" ]; then MF=(--manifest); echo "manifest cases: run"; else MF=(); echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ "${SELFTEST_ANNOUNCE_ONLY:-}" != 1 ] || exit 0
T=$(mktemp -d "${TMPDIR:-/tmp}/cassandra-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
# ONE read of the module (a bind mount can cost 0.7 s per full copy); every case copies from this scratch (tmpfs-speed) copy
PRIST=$T/pristine; mkdir -p "$PRIST"; cp -R "$MOD/." "$PRIST/"
# the first occurrence is replaced with prefix/suffix cuts: bash 3.2's ${s/"old"/new} is ~13 s per 19 KB under a UTF-8 locale
sub() { local f=$1 old=$2 new=$3 s t; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  t=${s%%"$old"*}$new${s#*"$old"}; [ "$s" != "$t" ] || { echo "mutation changed nothing in $f" >&2; return 1; }
  printf '%s\n' "$t" > "$f"; }
appendf() { printf '%s\n' "$2" >> "$1"; }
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
C=cassandra; CNF=$C/conf/cassandra.yaml; CMP=$C/compose.yml; OBS=$C/compose.observability.yml; RL=$C/bootstrap/10-roles.cql; QC=$C/bootstrap/cqlclass.py
AL=$C/observability/alerts/cassandra.rules.yml; AT=$C/observability/alerts/cassandra.rules.test.yml
DG=sha256:259578bbeac315a7326c2a99e60eab86f3415e9e895207bf2a032af4de8c16b5
n=0; ok=0; bad=0
out=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$MOD" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q '^FAIL 0$' <<<"$out"; then echo "PASS control: real module is green"; ok=$((ok+1)); else echo "FAIL control: $(head -n 6 <<<"$out")"; bad=$((bad+1)); fi
# witness: the pin block (every hash the check holds) is attested HERE; a module change that repins moves it, so the diff shows it twice
WITNESS=f791a148b0c29b1c465a991891df524eee4eaddab7bd5e0b916e56098f30ab3a
w=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$MOD" --witness 2>&1)
if [ "$w" = "$WITNESS" ]; then echo "PASS witness: the pin block is the one this selftest attests"; ok=$((ok+1)); else echo "FAIL witness: the pin block moved ($w); if the repin is intended, update WITNESS in this file in the same change"; bad=$((bad+1)); fi
hg=$(CASSANDRA_HEAP=384M bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$MOD" 2>&1); if grep -q '^FAIL 0$' <<<"$hg"; then echo "GREEN heap 384M within bounds (env var, no edit)"; ok=$((ok+1)); else echo "FAIL GREEN heap 384M: $(grep -m1 '^FAIL' <<<"$hg")"; bad=$((bad+1)); fi
for hv in 2G 100M junk; do hg=$(CASSANDRA_HEAP=$hv bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$MOD" 2>&1); if grep -q 'FAIL COMPOSE: heap' <<<"$hg"; then echo "RED  COMPOSE: heap $hv out of bounds"; ok=$((ok+1)); else echo "FAIL COMPOSE: heap $hv accepted"; bad=$((bad+1)); fi; done
# entrypoint heap guard (hermetic: validate-only mode, a stubbed memory-limit file, Cassandra never starts)
EP=$MOD/cassandra/bootstrap/entrypoint.sh; printf '1610612736\n' > "$T/memlimit"; printf 'max\n' > "$T/memmax"
hguard() { local want=$1 h=$2 lf=$3 o rc; o=$(MAX_HEAP_SIZE=$h ENTRYPOINT_VALIDATE_ONLY=1 CASS_MEMLIMIT_FILE=$lf bash "$EP" 2>&1); rc=$?
  if [ "$want" = ok ]; then if [ "$rc" = 0 ]; then echo "GREEN entrypoint accepts heap $h"; ok=$((ok+1)); else echo "FAIL entrypoint refused heap $h: $o"; bad=$((bad+1)); fi
  elif [ "$rc" != 0 ] && grep -qF -- "$want" <<<"$o"; then echo "RED  entrypoint refuses heap $h ($want)"; ok=$((ok+1)); else echo "FAIL entrypoint heap $h: rc=$rc expected '$want' got: $o"; bad=$((bad+1)); fi; }
hguard ok 384M "$T/memlimit"; hguard ok 640M "$T/memlimit"; hguard ok 512M "$T/memmax"
hguard "outside 256M..640M" 1400M "$T/memlimit"; hguard "outside 256M..640M" 2G "$T/memlimit"; hguard "outside 256M..640M" 100M "$T/memlimit"
hguard "not <number>M or <number>G" junk "$T/memlimit"; hguard "not <number>M or <number>G" "" "$T/memlimit"
printf '1000000000\n' > "$T/memsmall"; hguard "half of the container memory limit" 512M "$T/memsmall"
printf '1258291200\n' > "$T/mem1200"; printf '1048576000\n' > "$T/mem1000"
hguard "not <number>M or <number>G" 0640M "$T/mem1200"; hguard "not <number>M or <number>G" 0590M "$T/mem1000"; hguard "not <number>M or <number>G" 08M "$T/memlimit"
hguard "not <number>M or <number>G" 0x280M "$T/memlimit"; hguard "not <number>M or <number>G" " 640M" "$T/memlimit"; hguard "not <number>M or <number>G" 640MB "$T/memlimit"
printf 'abc\n' > "$T/membad"; hguard "neither a number nor max" 512M "$T/membad"
HEAP_NEWSIZE=0128M hguard "HEAP_NEWSIZE" 512M "$T/memlimit"
# case_ ID RULE FRAGMENT CMD: build ONE mutated copy and assert it differs (the check runs later, in two batch processes)
case_() {
  # SELFTEST_COUNT_ONLY=1 needs the NUMBER of cases (n, counted by the caller), not a mutated copy per case: no tree is built, the apply/vacuity check is the full run's job (p654)
  [ "${SELFTEST_COUNT_ONLY:-}" != 1 ] || return 0
  local id=$1 rule=$2 frag=$3 cmd=$4 d=$T/m$1
  mkdir -p "$d"; cp -R "$PRIST/." "$d/"
  if ! (cd "$d" && eval "$cmd") 2>"$T/err$id"; then echo "FAIL $rule: mutation did not apply: $(head -c 150 "$T/err$id")"; : > "$T/r.$id.bad"; return; fi
  if diff -rq "$PRIST" "$d" >/dev/null 2>&1; then echo "FAIL $rule: mutation left the tree identical"; : > "$T/r.$id.bad"; return; fi
  if [[ $rule == R:* ]]; then   # the mutated copy is re-pinned by ITS OWN script, then judged by it: only a RULE (not a pin) can still be red
    rule=${rule#R:}; printf '%s' "$rule" > "$T/job.$id"; printf '%s' "$frag" > "$T/frag.$id"; printf '%s' "$cmd" > "$T/cmd.$id"; : > "$T/self.$id"
    bash "$d/scripts/cassandra-check.sh" ${MF[@]+"${MF[@]}"} --root "$d" > "$T/out.$id" 2>&1; echo $? > "$T/rc.$id"; return
  fi
  printf '%s' "$rule" > "$T/job.$id"; printf '%s' "$frag" > "$T/frag.$id"; printf '%s' "$cmd" > "$T/cmd.$id"
}
while IFS='|' read -r rule frag cmd; do
  [ -n "$rule" ] || continue
  case $rule in MODULE-JSON) [ "${#MF[@]}" -gt 0 ] || continue;; esac
  case $cmd in *"> scripts/"*) [ "${#MF[@]}" -gt 0 ] || continue;; esac   # the scripts/ closed set is a module-tree rule (an assembled repo shares scripts/ with other units)
  [ -z "${ONLY_RULE:-}" ] || [ "${rule#R:}" = "$ONLY_RULE" ] || continue
  n=$((n+1)); case_ "$n" "$rule" "$frag" "$cmd" &
  while [ "$(jobs -rp | wc -l)" -ge 6 ]; do sleep 0.2; done   # no `wait -n`: bash 3.2 has none
done <<'MUTATIONS'
MODULE-JSON|differs from the contract|sub module.json '"language": "cassandra"' '"language": "sql"'
MODULE-JSON|differs from the contract|sub module.json '"cassandra/**": "root",' ''
TREE|unexpected file|printf x > $C/compose.override.yml
TREE|unexpected file|printf x > $C/conf/extra.cnf
TREE|unexpected directory|mkdir $C/hooks
TREE|symlink|ln -s /etc/hosts $C/conf/link.yaml
TREE|unexpected file|printf x > $C/bootstrap/.cassandra-env.sh
TREE|unexpected file|printf x > $C/migrations/notes.txt
IMAGE-PIN|not a pinned tag|sub $C/image.lock 'cassandra.tag = 5.0.8' 'cassandra.tag = latest'
IMAGE-PIN|not an index digest|sub $C/image.lock 'cassandra.digest = sha256:2595' 'cassandra.digest = sha256:zz'
IMAGE-PIN|must equal the lock|sub $CMP 'cassandra:5.0.8@sha256:259578' 'cassandra:5.0.7@sha256:259578'
IMAGE-PIN|must equal the lock|sub $OBS 'jmx-exporter:1.3.0@sha256:2a3d' 'jmx-exporter:latest@sha256:2a3e'
IMAGE-PIN|days old|sub $C/image.lock 'verified_utc = 2026-12-07' 'verified_utc = 2020-01-01'
IMAGE-PIN|5.x.y|sub $C/image.lock 'cassandra.tag = 5.0.8' 'cassandra.tag = 4.1.9'
COMPOSE|cap_drop|sub $CMP 'cap_drop: [ALL]' 'cap_drop: []'
COMPOSE|read_only|sub $CMP 'read_only: true' 'read_only: false'
COMPOSE|non-root|sub $CMP 'user: "999:999"' 'user: "0:0"'
COMPOSE|outside the allowlist|sub $CMP '    read_only: true' $'    privileged: true\n    read_only: true'
COMPOSE|publishes|sub $CMP '"127.0.0.1:${CASSANDRA_PORT:-9042}:9042"' '"0.0.0.0:9042:9042"'
COMPOSE|publishes|sub $CMP '"127.0.0.1:${CASSANDRA_PORT:-9042}:9042"' '"127.0.0.1:7199:7199"'
COMPOSE|network_mode|sub $CMP 'network_mode: "service:cassandra"' 'network_mode: host'
COMPOSE|outside the allowlist|sub $CMP '      HOME: /tmp' $'      HOME: /tmp\n      CASSANDRA_PASSWORD: x'
COMPOSE|mount|sub $CMP '- ./queries:/queries:ro' '- ./queries:/queries'
COMPOSE|mount|sub $CMP '- ./queries:/queries:ro' $'- type: bind\n        source: /\n        target: /host'
COMPOSE|heap|sub $CMP 'MAX_HEAP_SIZE: "${CASSANDRA_HEAP:-512M}"' 'MAX_HEAP_SIZE: 1024M'
COMPOSE|has no mem_limit|sub $CMP '    mem_limit: 1536m' ''
COMPOSE|top-level key|sub $CMP $'volumes:\n  cassandra-data: {}' $'include: [other.yml]\nvolumes:\n  cassandra-data: {}'
COMPOSE|expected exactly|sub $OBS $'\nsecrets:\n  cassandra_exporter_config:' $'\n  extra:\n    image: cassandra:5.0.8@'$DG$'\nsecrets:\n  cassandra_exporter_config:'
COMPOSE|credential|sub $CMP 'test: ["CMD", "/bootstrap/healthcheck.sh"]' 'test: ["CMD", "nodetool", "--password=abc12345"]'
COMPOSE|must run as|sub $OBS 'user: "1001:1001"' 'user: root'
COMPOSE|share the database|sub $OBS 'network_mode: "service:cassandra"' 'hostname: x'
CONF|authenticator.class_name is AllowAllAuthenticator|sub $CNF 'class_name: PasswordAuthenticator' 'class_name: AllowAllAuthenticator'
CONF|client_encryption_options.optional is true|sub $CNF 'optional: false' 'optional: true'
CONF|client_encryption_options.enabled is false|sub $CNF '  enabled: true' '  enabled: false'
CONF|allow_filtering_enabled is true|sub $CNF 'allow_filtering_enabled: false' 'allow_filtering_enabled: true'
CONF|materialized_views_enabled is true|sub $CNF 'materialized_views_enabled: false' 'materialized_views_enabled: true'
CONF|tombstone_failure_threshold is 100000|sub $CNF 'tombstone_failure_threshold: 10000' 'tombstone_failure_threshold: 100000'
CONF|does not set|sub $CNF $'sasi_indexes_enabled: false\n' ''
CONF|outside the allowlist|appendf $CNF 'start_rpc: true'
CONF|outside the allowlist|sub $CNF $'server_encryption_options:\n  internode_encryption: none' $'server_encryption_options:\n  internode_encryption: none\n  require_client_auth: false'
CONF|duplicate key|appendf $CNF 'num_tokens: 8'
CONF|listen_address must be|sub $CNF 'listen_address: "@LISTEN@"' 'listen_address: 0.0.0.0'
CONF|keystore_password|sub $CNF 'keystore_password: "@KEYSTORE_PASSWORD@"' 'keystore_password: "changeit"'
CONF|pinned checksum|sub $C/conf/settings.table $'allow_filtering_enabled | false | both\n' ''
CONF|pinned checksum|sub $C/conf/settings.table 'tombstone_warn_threshold | 1000 | both' 'tombstone_warn_threshold | 100000 | both'
CONF|LOCAL_JMX=yes|sub $C/bootstrap/entrypoint.sh 'export LOCAL_JMX=no' 'export LOCAL_JMX=yes'
CONF|authenticate=false|sub $C/bootstrap/entrypoint.sh 'export LOCAL_JMX=no' $'export LOCAL_JMX=no\nexport X="-Dcom.sun.management.jmxremote.authenticate=false"'
CONF|jmxremote.access must be|appendf $C/conf/jmxremote.access 'guest readwrite'
CONF|jmxremote.access must be|sub $C/conf/jmxremote.access 'monitor readonly' 'monitor readwrite'
CLASSIFIER|expected refuse|sub $QC '"SizeTieredCompactionStrategy": {},' '"SizeTieredCompactionStrategy": {}, "org.example.Evil": {},'
CLASSIFIER|expected refuse|sub $QC '"decimal", "double"' '"decimal", "counter", "double"'
CLASSIFIER|expected refuse|sub $QC 'if ks not in keyspaces:' 'if False:'
CLASSIFIER|expected refuse|sub $QC 'toks, out, cur = tokenize(text), [], []' 'toks, out, cur = tokenize(text + ";"), [], []'
CLASSIFIER|must run the shared classifier|sub $C/bootstrap/migrate.sh '$CL classify' 'true classify'
CLASSIFIER|carries its own statement filter|appendf $C/bootstrap/migrate.sh 'if grep -qi drop "$f"; then exit 1; fi'
CLASSIFIER|holds|printf '# nothing\n' > $C/gates/classifier.cases
ROLE|EXTRA grant|appendf $RL 'GRANT MODIFY ON KEYSPACE app TO app_ro;'
ROLE|EXTRA grant|appendf $RL 'GRANT DROP ON KEYSPACE app TO app_migrator;'
ROLE|grants.table but not granted|sub $RL $'GRANT MODIFY ON KEYSPACE app TO app_rw;\n' ''
ROLE|is not allowed|appendf $RL 'GRANT SELECT ON KEYSPACE system_auth TO app_ro;'
ROLE|permission|appendf $RL 'GRANT ALL PERMISSIONS ON KEYSPACE app TO app_ro;'
ROLE|roles created|sub $RL "app_rw WITH PASSWORD = '@PW:app_rw@' AND LOGIN = true AND SUPERUSER = false" "app_rw WITH PASSWORD = '@PW:app_rw@' AND LOGIN = true AND SUPERUSER = true"
ROLE|placeholder|sub $RL "PASSWORD = '@PW:app_ro@'" "PASSWORD = 'abc12345'"
ROLE|roles created|appendf $RL "CREATE ROLE IF NOT EXISTS intruder WITH PASSWORD = '@PW:app_ro@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};"
ROLE|must DROP ROLE|printf -- '-- nothing\n' > $C/bootstrap/20-drop-default.cql
ROLE|application role app_ro|sub $C/conf/grants.table 'app_ro | true | false | SELECT | <keyspace app>' 'app_ro | true | false | SELECT | <keyspace app> '"| x"
ROLE|pinned checksum|sub $C/conf/denials.table 'monitor | SELECT email' '# monitor | SELECT email'
ROLE|privilege CQL outside|appendf $C/bootstrap/probe.sh 'echo "GRANT SELECT ON KEYSPACE app TO app_ro"'
ROLE|privilege CQL outside|printf 'GRANT ALL ON KEYSPACE app TO app_ro;\n' > $C/queries/zz.cql
ROLE|limited to|sub $RL "app_ro WITH PASSWORD = '@PW:app_ro@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'}" "app_ro WITH PASSWORD = '@PW:app_ro@' AND LOGIN = true AND SUPERUSER = false"
MIGRATION|not allowed|printf 'DROP TABLE app.customers_by_id;\n' > $C/migrations/0006_drop.cql
MIGRATION|not allowed|printf 'TRUNCATE app.customers_by_id;\n' > $C/migrations/0006_trunc.cql
MIGRATION|only ADD|printf 'ALTER TABLE app.customers_by_id DROP tier;\n' > $C/migrations/0006_dropcol.cql
MIGRATION|only ADD|printf 'ALTER TABLE app.customers_by_id WITH default_time_to_live = 5;\n' > $C/migrations/0006_ttl.cql
MIGRATION|outside the allowlist|printf "ALTER TABLE app.customers_by_id ADD z map<text,text>;\n" > $C/migrations/0006_map.cql
MIGRATION|quoted identifier|printf 'CREATE TABLE "app"."X" (id int PRIMARY KEY);\n' > $C/migrations/0006_quoted.cql
MIGRATION|not allowed here|printf 'CREATE TABLE app_ledger.schema_migrations2 (id int PRIMARY KEY);\n' > $C/migrations/0006_ledger.cql
MIGRATION|not allowed|printf 'INSERT INTO app.customers_by_id (customer_id) VALUES (uuid());\n' > $C/migrations/0006_data.cql
MIGRATION|without gaps|mv $C/migrations/0005_customers_add_tier.cql $C/migrations/0007_customers_add_tier.cql
MIGRATION|unterminated|printf 'ALTER TABLE app.customers_by_id ADD z int\n' > $C/migrations/0006_noterm.cql
MIGRATION|compaction class|sub $C/migrations/0002_customers.cql "{'class': 'SizeTieredCompactionStrategy'}" "{'class': 'Evil'}"
MIGRATION|state the compaction|sub $C/migrations/0002_customers.cql $'  AND comment = \'customer by id\'' ''
MIGRATION|needs default_time_to_live|sub $C/migrations/0001_readings.cql $'  AND default_time_to_live = 2592000\n' ''
MIGRATION|gc_grace_seconds|sub $C/migrations/0001_readings.cql 'gc_grace_seconds = 864000' 'gc_grace_seconds = 1'
MIGRATION|CLUSTERING ORDER|sub $C/migrations/0001_readings.cql $') WITH CLUSTERING ORDER BY (ts DESC)\n  AND compaction' ') WITH compaction'
MIGRATION|time bucket|sub $C/migrations/0001_readings.cql 'day date,' 'dd date,' && sub $C/migrations/0001_readings.cql '((device_id, day), ts)' '((device_id, dd), ts)'
QUERY|ALLOW FILTERING|sub $C/queries/orders_recent.cql 'LIMIT 50;' 'LIMIT 50 ALLOW FILTERING;'
QUERY|LIMIT|sub $C/queries/orders_recent.cql ' LIMIT 50' ''
QUERY|partition_key|sub $C/queries/orders_recent.cql ' AND month = ?' ''
QUERY|consistency|sub $C/queries/orders_recent.cql 'LOCAL_QUORUM' 'ONE'
QUERY|unbounded_in|sub $C/queries/customer_by_id.cql 'customer_id = ?' 'customer_id IN ?'
QUERY|unindexed|sub $C/queries/orders_recent.cql 'LIMIT 50;' 'AND total > 5 LIMIT 50;'
QUERY|index_without_partition|sub $C/queries/orders_open.cql 'customer_id = ? AND month = ? AND ' ''
QUERY|high_cardinality_index|sub $C/schemas/indexes.json '"cardinality": "low"' '"cardinality": "high"'
QUERY|not declared|printf '{"indexes": []}\n' > $C/schemas/indexes.json
QUERY|clustering|sub $C/queries/orders_recent.cql 'LIMIT 50;' 'AND order_id = ? LIMIT 50;'
QUERY|order_by|sub $C/queries/readings_range.cql 'ORDER BY ts DESC' 'ORDER BY value DESC'
QUERY|star|sub $C/queries/customer_by_id.cql 'SELECT customer_id, email, name, tier' 'SELECT *'
QUERY|fewer than 7|rm -f $C/gates/negative/weak_consistency.cql $C/gates/negative/no_limit.cql
QUERY|expected a refusal tagged|sub $C/gates/negative/allow_filtering.cql ' ALLOW FILTERING;' ';'
OBS|no FIRING case|sub $AT $'        exp_alerts:\n          - exp_labels:\n              severity: critical\n              instance: a\n            exp_annotations:\n              summary: "The JMX exporter cannot read Cassandra"' $'        exp_alerts: []\n        zz_unused:\n          - exp_labels:\n              severity: critical\n              instance: a\n            exp_annotations:\n              summary: "The JMX exporter cannot read Cassandra"'
OBS|CassandraNodesDown has no|sub $AT 'alertname: CassandraNodesDown' 'alertname: CassandraNodesDownX'
OBS|runbook anchor|sub $AL 'RUNBOOK.md#cassandrahintsbacklog' 'RUNBOOK.md#nonexistent'
OBS|severity|sub $AL 'severity: warning' 'severity: info'
OBS|neither required|sub $AL 'cassandra_hints_in_progress > 0' 'cassandra_made_up_total > 0'
OBS|dashboard-only|sub $C/observability/required-metrics.txt 'dashboard-only: heap used' 'heap used'
OBS|no rule in conf|appendf $C/observability/required-metrics.txt 'cassandra_ghost_metric   # alert CassandraNodesDown'
OBS|no catch-all|sub $C/conf/jmx_exporter.yml "pattern: 'org.apache.cassandra.metrics<type=Compaction, name=PendingTasks><>Value'" "pattern: '.*'"
OBS|holds no login|appendf $C/conf/jmx_exporter.yml 'password: x'
OBS|hostPort|sub $C/conf/jmx_exporter.yml 'hostPort: 127.0.0.1:7199' 'hostPort: 0.0.0.0:7199'
OBS|evaluates before|sub $AL 'for: 15m' 'for: 5h'
OBS|must cover|sub $C/observability/RUNBOOK.md '## Schema disagreement' '## Other'
SECRETS|placeholder text|printf 'k8Jd92hf73hdkw82hd7s\n' > $C/secrets/cassandra_app_rw_password.example
SECRETS|install -m 0400|sub $C/bootstrap/tls-init.sh 'install -m 0400' 'install -m 0644'
SECRETS|password on argv|appendf $C/bootstrap/probe.sh 'cqlsh -u admin -p hunter2 -e x'
SECRETS|password on argv|appendf $C/bootstrap/probe.sh 'PASSWORD=hunter2 cqlsh'
SECRETS|password on argv|appendf $C/bootstrap/backup.sh 'nodetool -u backup -pw hunter2 status'
SHELL|bypass|appendf $C/bootstrap/migrate.sh 'SKIP_CLASSIFY=1'
SHELL|bypass|appendf $C/bootstrap/init.sh 'AGENT_GUARD_DISABLE=1 true'
SHELL|calls docker compose directly|appendf $C/bootstrap/backup.sh 'docker compose exec cassandra true'
SHELL|no shebang|sub $C/bootstrap/seed.sh '#!/bin/bash' '# no shebang'
DOCS|Known limits|sub $C/README.md 'Known limits' 'Notes'
DOCS|Apache-2.0|sub $C/README.md 'Apache-2.0' 'open source'
PIN|differs from its pinned|sub $C/compose.yml 'entrypoint: ["/bootstrap/entrypoint.sh"]' 'entrypoint: ["docker-entrypoint.sh"]'
PIN|bootstrap/entrypoint.sh differs|appendf $C/bootstrap/entrypoint.sh "sed -i 's/PasswordAuthenticator/AllowAllAuthenticator/' /tmp/cassandra.yaml"
PIN|differs from its pinned|sub $C/bootstrap/entrypoint.sh 'exec ' 'JVM_EXTRA_OPTS=-Dcassandra.config=file:///etc/other.yaml exec '
PIN|compose.yml differs|sub $C/compose.yml 'test: ["CMD", "/bootstrap/healthcheck.sh"]' 'test: ["NONE"]'
PIN|healthcheck.sh differs|appendf $C/bootstrap/healthcheck.sh 'nodetool -u monitor -p hunter2 status'
PIN|cassandra.yaml differs|sub $CNF 'auto_snapshot: true' 'auto_snapshot: false'
PIN|cassandra.yaml differs|appendf $CNF 'accepted_protocols_x: [TLSv1]'
PIN|jmx_exporter.yml differs|appendf $C/conf/jmx_exporter.yml "  - pattern: '.+'"
PIN|cqlclass.py differs|sub $QC 'raise Refuse("statement kind not allowed: %s%s" % (head, hint))' 'return {"kind": "x", "target": "x", "table": "x"}'
PIN|classifier.cases differs|appendf $C/gates/classifier.cases '# a loosened case'
PIN|cassandra.rules.yml differs|sub $AL 'cassandra_compaction_pending_tasks > 100' 'cassandra_compaction_pending_tasks > 100000'
PIN|required-metrics.txt differs|sub $C/observability/required-metrics.txt 'cassandra_jvm_gc_collection_ms_total' '# gone'
PIN|cassandra.rules.test.yml differs|appendf $AT '# loosened'
PIN|is not pinned|printf x > scripts/tests/cassandra-extra.sh
TREE|unexpected file|printf x > scripts/tests/cassandra-neuter.sh.bak
TREE|unexpected file|printf x > scripts/extra.sh
ROLE|EXTRA grant|appendf $RL "GRANT ALTER ON KEYSPACE app TO app_migrator;"
MIGRATION|outside 1 day|sub $C/migrations/0001_readings.cql 'default_time_to_live = 2592000' 'default_time_to_live = 1'
MIGRATION|ttl-reviewed|sub $C/migrations/0002_customers.cql '-- ttl-reviewed:' '-- reviewed:'
GREEN|new table via a new migration|sed 's/customers_by_id/events_by_id/g' $C/migrations/0002_customers.cql > $C/migrations/0006_events.cql
GREEN|new application role with SELECT on a table|appendf $RL "CREATE ROLE IF NOT EXISTS app_report WITH PASSWORD = '@PW:report@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};"; appendf $RL "GRANT SELECT ON TABLE app.customers_by_id TO app_report;"; appendf $C/conf/grants.table "app_report | true | false | SELECT | <table app.customers_by_id>"; cp $C/secrets/cassandra_app_ro_password.example $C/secrets/roles/cassandra_report_password.example
MIGRATION|ttl-reviewed|sed 's/customers_by_id/events_by_id/g; /ttl-reviewed/d' $C/migrations/0002_customers.cql > $C/migrations/0006_events.cql
MIGRATION|ttl-reviewed|sub $C/migrations/0002_customers.cql 'ttl-reviewed: customers_by_id' 'ttl-reviewed: other_table'
ROLE|only admin|appendf $RL "CREATE ROLE IF NOT EXISTS app_evil WITH PASSWORD = '@PW:evil@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};"; appendf $RL "GRANT AUTHORIZE ON KEYSPACE app TO app_evil;"; appendf $RL "GRANT ALTER ON KEYSPACE app TO app_evil;"; appendf $RL "GRANT CREATE ON KEYSPACE app TO app_evil;"; for p_ in AUTHORIZE ALTER CREATE; do appendf $C/conf/grants.table "app_evil | true | false | $p_ | <keyspace app>"; done; cp $C/secrets/cassandra_app_ro_password.example $C/secrets/roles/cassandra_evil_password.example
ROLE|monitor holds MODIFY|appendf $RL "GRANT MODIFY ON KEYSPACE system_views TO monitor;"; appendf $C/conf/grants.table "monitor | true | false | MODIFY | <keyspace system_views>"
ROLE|nothing grants on system|appendf $RL "GRANT SELECT ON KEYSPACE system_auth TO app_ro;"; appendf $C/conf/grants.table "app_ro | true | false | SELECT | <keyspace system_auth>"
R:CONF|accepted_protocols|sub $CNF '- TLSv1.2' '- TLSv1'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
R:CONF|AllowAllAuthenticator|sub $CNF 'class_name: PasswordAuthenticator' 'class_name: AllowAllAuthenticator'; sub $C/conf/settings.table 'authenticator.class_name | PasswordAuthenticator' 'authenticator.class_name | AllowAllAuthenticator'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
R:CONF|auto_snapshot|sub $CNF 'auto_snapshot: true' 'auto_snapshot: false'; sub $C/conf/settings.table 'auto_snapshot | true' 'auto_snapshot | false'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
R:CONF|optional|sub $CNF '  optional: false' '  optional: true'; sub $C/conf/settings.table 'client_encryption_options.optional | false' 'client_encryption_options.optional | true'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
SECRETS|not an example file|printf 'k8Jd92hf73hdkw82hd7s\n' > $C/secrets/cassandra_admin_password
TABLE|needs 5 columns|sub $C/conf/grants.table 'app_ro | true | false | SELECT | <keyspace app>' 'app_ro | true | false | SELECT'
GREEN|repo.yaml in block style|printf 'units:\n  - id: "cassandra"\n    kind: "database"\n    language: "cassandra"\n    path: "cassandra"\n' > repo.yaml
GREEN|repo.yaml with reordered keys|printf 'units:\n  - { path: "cassandra", language: "cassandra", kind: "database", id: "cassandra" }\n' > repo.yaml
REPO-YAML|has no unit database/database/cassandra|printf 'units:\n  - id: "cassandra"\n    kind: "database"\n    language: "mysql"\n    path: "cassandra"\n' > repo.yaml
PIN|is not pinned|printf '#!/bin/bash\n' > scripts/cassandra-extra.sh
REPO-YAML|has no unit database/database/cassandra|printf 'units:\n  - { id: "x", kind: "database", language: "mysql", path: "x" }\n' > repo.yaml
GREEN|repo.yaml listing this unit|printf 'units:\n  - { id: "cassandra", kind: "database", language: "cassandra", path: "cassandra" }\n' > repo.yaml
MISSING|jmxremote.access|mv $C/conf/jmxremote.access $C/conf/jmxremote.access.gone
GREEN|a table named subsystem_log (and a role granted SELECT on it) is not a system keyspace|sed 's/customers_by_id/subsystem_log/g' $C/migrations/0002_customers.cql > $C/migrations/0006_subsystem.cql; appendf $RL "CREATE ROLE IF NOT EXISTS app_report WITH PASSWORD = '@PW:report@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};"; appendf $RL "GRANT SELECT ON TABLE app.subsystem_log TO app_report;"; appendf $C/conf/grants.table "app_report | true | false | SELECT | <table app.subsystem_log>"; cp $C/secrets/cassandra_app_ro_password.example $C/secrets/roles/cassandra_report_password.example
ROLE|nothing grants on system|appendf $C/conf/grants.table "app_ro | true | false | SELECT | <table system_auth.roles>"
ROLE|nothing grants on system|appendf $C/conf/grants.table "app_ro | true | false | SELECT | <table system.local>"
ROLE|nothing grants on system|appendf $C/conf/grants.table "app_ro | true | false | SELECT | <keyspace System_Auth>"
ROLE|nothing grants on system|appendf $C/conf/grants.table 'app_ro | true | false | SELECT | <keyspace "system">'
ROLE|nothing grants on system|appendf $C/conf/grants.table 'app_ro | true | false | SELECT | <table "System_Schema".tables>'
ROLE|is defined twice|appendf $RL "CREATE ROLE IF NOT EXISTS monitor WITH PASSWORD = '@PW:monitor@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};"; appendf $RL "GRANT SELECT ON KEYSPACE system_views TO monitor;"; appendf $C/conf/grants.table "monitor | true | false | SELECT | <keyspace system_views>"; cp $C/secrets/cassandra_monitor_password.example $C/secrets/roles/cassandra_monitor_password.example
ROLE|shares secret|appendf $RL "CREATE ROLE IF NOT EXISTS app_twin WITH PASSWORD = '@PW:monitor@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};"; appendf $C/conf/grants.table "app_twin | true | false | - | -"
ROLE|duplicate row|appendf $C/conf/grants.table "app_rw | true | false | MODIFY | <keyspace app>"
GREEN|the README's example migration, dropped in as the next version|sed -n '/example-migration:begin/,/example-migration:end/p' $C/README.md | grep -v 'example-migration\|^```' > $C/migrations/0006_widgets.cql; test -s $C/migrations/0006_widgets.cql
MIGRATION|state the compaction class|sed -n '/example-migration:begin/,/example-migration:end/p' $C/README.md | grep -v 'example-migration\|^```' | sed "s/^) WITH.*/);/; /AND comment/d" > $C/migrations/0006_widgets.cql; test -s $C/migrations/0006_widgets.cql
OBS|no exp_alerts value|add_case $AT ''
OBS|no exp_alerts value|add_case $AT 'exp_alerts:'
OBS|no exp_alerts value|add_case $AT 'exp_alerts: null'
OBS|no exp_alerts value|add_case $AT 'exp_alerts: ~'
OBS|does not carry the rule's severity|sub $AT $'exp_labels:\n              severity: critical\n              instance: a\n' $'exp_labels:\n              severity: warning\n              instance: a\n'
OBS|does not carry the rule's severity|sub $AT $'exp_labels:\n              severity: critical\n              instance: a\n            exp_annotations:' $'exp_annotations:'
OBS|does not carry the rule's severity|sub $AT $'exp_labels:\n              severity: critical\n              instance: a\n' $'exp_labels: null\n'
OBS|does not carry the rule's severity|sub $AT $'exp_labels:\n              severity: critical\n              instance: a\n' $'exp_labels: ~\n'
R:GREEN|a quiet case written exp_alerts: [ ]|sub $AT 'exp_alerts: []' 'exp_alerts: [ ]'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
R:GREEN|a quiet case with a trailing comment|sub $AT 'exp_alerts: []' 'exp_alerts: []  # quiet'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
MIGRATION-LINT|NOT-IDEMPOTENT|printf 'CREATE TABLE app.w (id uuid PRIMARY KEY);\n' > $C/migrations/0006_w.cql
MIGRATION-LINT|DESTRUCTIVE-OUTSIDE-LANE|printf 'DROP TABLE IF EXISTS app.customers_by_id;\n' > $C/migrations/0006_x.cql
MIGRATION-LINT|INDEX-NOT-DECLARED|printf 'CREATE INDEX IF NOT EXISTS w_idx ON app.orders_by_customer_month (total);\n' > $C/migrations/0006_w.cql
MIGRATION-LINT|GC-GRACE-LOW|printf 'CREATE TABLE IF NOT EXISTS app.w (id uuid PRIMARY KEY) WITH gc_grace_seconds = 0;\n' > $C/migrations/0006_w.cql
MIGRATION-LINT|1 suppression(s)|printf -- '-- cassandra-lint-allow NOT-IDEMPOTENT: a reason\nCREATE TABLE app.w (id uuid PRIMARY KEY);\n' > $C/migrations/0006_w.cql
MIGRATION-LINT|lint error|printf "CREATE TABLE IF NOT EXISTS app.w (id uuid PRIMARY KEY) WITH comment = 'open;\n" > $C/migrations/0006_w.cql
MIGRATION-LINT|lint error|printf '{"indexes": 3}\n' > $C/schemas/indexes.json
PIN|differs from its pinned checksum|printf '# edit\n' >> $C/gates/migration_lint.py
TREE|unexpected file|printf x > $C/gates/migration_lint.cfg
TREE|unexpected file|printf x > $C/migrations/destructive/notes.txt
MIGRATION|destructive/x.cql|printf 'CREATE TABLE IF NOT EXISTS app.x (id uuid PRIMARY KEY);\n' > $C/migrations/destructive/x.cql
MIGRATION-LINT|RUNNER-REFUSES|printf 'CREATE TABLE IF NOT EXISTS app.x (id uuid PRIMARY KEY);\n' > $C/migrations/destructive/x.cql
MIGRATION-LINT|NOT-IDEMPOTENT|printf 'DROP TABLE app.customers_by_id;\n' > $C/migrations/destructive/drop_customers.cql
GREEN|a reviewed destructive file may live in migrations/destructive|printf 'DROP TABLE IF EXISTS app.customers_by_id;\n' > $C/migrations/destructive/drop_customers.cql
GREEN|a column added by a guarded migration lints clean|printf 'ALTER TABLE app.customers_by_id ADD plan text;\n' > $C/migrations/0006_plan.cql
MUTATIONS
wait
# ---- migration lint (cassandra/gates/migration_lint.py): data first, so the count hook below knows how many cases run ----
# CASES: ID|EXPECT|TEXT. `\n` = newline, `@@` = next file (0001, 0002, ...), ids starting dz_ go to migrations/destructive/.
# EXPECT: OK (exit 0, no finding) | RULE[,RULE] (exit 1, exactly that set; RUNNER-REFUSES is ignored unless listed) | ERR (exit 2); optional /K=n (suppressions in the
# summary) and /F=n (finding lines). Every non-ERR case is ALSO checked against bootstrap/cqlclass.py: it refuses the case <=> the lint reports RUNNER-REFUSES.
read -r -d '' LINTCASES <<'LC'
good_create|OK|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY, c text, status text) WITH comment = 'x';
good_alter_add|OK|ALTER TABLE app.t ADD d text;
good_alter_two|OK|ALTER TABLE app.t ADD d text;\nALTER TABLE app.t ADD e text;
good_index|OK|CREATE INDEX IF NOT EXISTS i ON app.t (status);
good_alter_guarded|RUNNER-REFUSES|ALTER TABLE app.t ADD IF NOT EXISTS d text;
good_rename_pk|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS app.t (id uuid, c text, PRIMARY KEY (id));@@ALTER TABLE app.t RENAME id TO ident;
good_rename_pk2|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS app.t (a uuid, b text, c text, PRIMARY KEY ((a, b), c));@@ALTER TABLE app.t RENAME b TO bb AND c TO cc;
good_rename_inline_pk|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY, c text);@@ALTER TABLE app.t RENAME id TO ident;
dz_good_drop|OK|DROP TABLE IF EXISTS app.t;
dz_good_truncate|OK|TRUNCATE app.t;
dz_good_alter_drop|OK|ALTER TABLE app.t DROP c;
dz_good_alter_comment|OK|ALTER TABLE app.t WITH comment = 'x';
dz_bad_create|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);
bad_drop_table|DESTRUCTIVE-OUTSIDE-LANE|DROP TABLE IF EXISTS app.t;
bad_drop_ks|DESTRUCTIVE-OUTSIDE-LANE|DROP KEYSPACE IF EXISTS k;
bad_drop_index|DESTRUCTIVE-OUTSIDE-LANE|DROP INDEX IF EXISTS i;
bad_drop_mv|DESTRUCTIVE-OUTSIDE-LANE|DROP MATERIALIZED VIEW IF EXISTS v;
bad_drop_type|DESTRUCTIVE-OUTSIDE-LANE|DROP TYPE IF EXISTS ty;
bad_truncate|DESTRUCTIVE-OUTSIDE-LANE|TRUNCATE TABLE app.t;
bad_alter_drop|DESTRUCTIVE-OUTSIDE-LANE|ALTER TABLE app.t DROP c;
bad_alter_with|DESTRUCTIVE-OUTSIDE-LANE|ALTER TABLE app.t WITH comment = 'x';
bad_alter_type|ALTER-COLUMN-TYPE|ALTER TABLE app.t ALTER c TYPE blob;
bad_rename_nonkey|RENAME-NON-KEY-COLUMN|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY, c text);@@ALTER TABLE app.t RENAME c TO d;
bad_rename_nonkey2|RENAME-NON-KEY-COLUMN/F=1|CREATE TABLE IF NOT EXISTS app.t (a uuid, b text, c text, PRIMARY KEY ((a, b), c));@@ALTER TABLE app.t RENAME b TO bb AND x TO y;
bad_rename_unknown|RENAME-NON-KEY-COLUMN|ALTER TABLE app.zz RENAME id TO x;
bad_index_undeclared|INDEX-NOT-DECLARED|CREATE INDEX IF NOT EXISTS i ON app.t (c);
bad_index_other_table|INDEX-NOT-DECLARED|CREATE INDEX IF NOT EXISTS i ON app.u (status);
bad_index_collection|INDEX-NOT-DECLARED|CREATE INDEX IF NOT EXISTS i ON app.t (KEYS(status));
bad_index_custom|CUSTOM-INDEX|CREATE CUSTOM INDEX IF NOT EXISTS i ON app.t (status) USING 'org.apache.cassandra.index.sasi.SASIIndex';
bad_index_custom_kw|CUSTOM-INDEX|CREATE CUSTOM INDEX IF NOT EXISTS i ON app.t (status);
bad_index_using|CUSTOM-INDEX|CREATE INDEX IF NOT EXISTS i ON app.t (status) USING 'org.apache.cassandra.index.sasi.SASIIndex';
bad_mv|MATERIALIZED-VIEW|CREATE MATERIALIZED VIEW IF NOT EXISTS app.v AS SELECT * FROM app.t WHERE id IS NOT NULL AND c IS NOT NULL PRIMARY KEY (c, id);
bad_create_noguard|NOT-IDEMPOTENT|CREATE TABLE app.t (id uuid PRIMARY KEY);
bad_index_noguard|NOT-IDEMPOTENT|CREATE INDEX i ON app.t (status);
bad_type_noguard|NOT-IDEMPOTENT|CREATE TYPE app.addr (s text);
bad_ks_noguard|NOT-IDEMPOTENT|CREATE KEYSPACE k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 3};
dz_bad_drop_noguard|NOT-IDEMPOTENT|DROP TABLE app.t;
bad_insert|DATA-IN-MIGRATION|INSERT INTO app.t (id) VALUES (uuid());
bad_update|DATA-IN-MIGRATION|UPDATE app.t SET c = 'x' WHERE id = uuid();
bad_delete|DATA-IN-MIGRATION|DELETE FROM app.t WHERE id = uuid();
bad_select|DATA-IN-MIGRATION|SELECT * FROM app.t WHERE id = uuid();
bad_batch|DATA-IN-MIGRATION/F=1|BEGIN BATCH INSERT INTO app.t (id) VALUES (uuid()); INSERT INTO app.t (id) VALUES (uuid()); APPLY BATCH;
bad_allow_filtering|ALLOW-FILTERING,DATA-IN-MIGRATION|SELECT * FROM app.t WHERE c = 'x' ALLOW FILTERING;
bad_using_timestamp|USING-TIMESTAMP,DATA-IN-MIGRATION|INSERT INTO app.t (id) VALUES (uuid()) USING TTL 5 AND TIMESTAMP 7;
bad_using_timestamp_only|USING-TIMESTAMP,DATA-IN-MIGRATION|INSERT INTO app.t (id) VALUES (uuid()) USING TIMESTAMP 7;
good_using_ttl|DATA-IN-MIGRATION|INSERT INTO app.t (id) VALUES (uuid()) USING TTL 5;
bad_simple|KEYSPACE-SIMPLESTRATEGY|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'SimpleStrategy', 'replication_factor': 3};
bad_simple_rf1|KEYSPACE-SIMPLESTRATEGY,KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'SimpleStrategy', 'replication_factor': 1};
rf_3|RUNNER-REFUSES|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 3};
rf_str3|RUNNER-REFUSES|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': '3'};
rf_5|RUNNER-REFUSES|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 5, 'dc2': 3};
bad_rf_2|KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 2};
bad_rf_1|KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 1};
bad_rf_str1|KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': '1'};
bad_rf_one_dc|KEYSPACE-RF-BELOW-PRODUCTION/F=1|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 3, 'dc2': 2};
bad_rf_missing|KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy'};
bad_rf_neg|KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': -1};
bad_rf_frac|KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 3.5};
bad_rf_word|KEYSPACE-RF-BELOW-PRODUCTION|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 'three'};
bad_rf_alter|KEYSPACE-RF-BELOW-PRODUCTION|ALTER KEYSPACE k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': '2'};
bad_ks_map_shape|UNRECOGNISED-STATEMENT|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class' 'NetworkTopologyStrategy', 'dc1': 3};
bad_ks_class|UNRECOGNISED-STATEMENT|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'LocalStrategy'};
bad_ks_no_replication|UNRECOGNISED-STATEMENT|CREATE KEYSPACE IF NOT EXISTS k WITH durable_writes = true;
durable_true|RUNNER-REFUSES|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 3} AND durable_writes = true;
bad_durable|KEYSPACE-DURABLE-WRITES-OFF|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 3} AND durable_writes = false;
bad_durable_junk|KEYSPACE-DURABLE-WRITES-OFF|CREATE KEYSPACE IF NOT EXISTS k WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 3} AND durable_writes = maybe;
gc_3600|OK|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH gc_grace_seconds = 3600;
gc_864000|OK|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH gc_grace_seconds = 864000;
gc_col_name|OK|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY, gc_grace_seconds int);
bad_gc_3599|GC-GRACE-LOW|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH gc_grace_seconds = 3599;
bad_gc0|GC-GRACE-LOW|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH gc_grace_seconds = 0;
bad_gc_neg|GC-GRACE-LOW|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH gc_grace_seconds = -1;
bad_gc_frac|GC-GRACE-LOW|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH gc_grace_seconds = 3600.5;
bad_gc_word|GC-GRACE-LOW|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH gc_grace_seconds = abc;
bad_gc_alter|GC-GRACE-LOW,DESTRUCTIVE-OUTSIDE-LANE|ALTER TABLE app.t WITH gc_grace_seconds = 10;
dz_bad_compaction|COMPACTION-REPLACED|ALTER TABLE app.t WITH compaction = {'class': 'LeveledCompactionStrategy'};
bad_grant|UNRECOGNISED-STATEMENT|GRANT SELECT ON KEYSPACE app TO r;
bad_use|UNRECOGNISED-STATEMENT|USE app;
bad_create_role|UNRECOGNISED-STATEMENT|CREATE ROLE r WITH LOGIN = true;
bad_alter_masked|UNRECOGNISED-ALTER|ALTER TABLE app.t ALTER c MASKED WITH DEFAULT;
bad_alter_other|UNRECOGNISED-ALTER|ALTER TABLE app.t FROBNICATE c;
bad_alter_role|UNRECOGNISED-ALTER|ALTER ROLE r WITH PASSWORD = 'x';
bad_unterminated|UNTERMINATED-STATEMENT|ALTER TABLE app.t ADD d text
bad_empty|EMPTY-MIGRATION|-- only a comment
refuse_type|RUNNER-REFUSES|CREATE TYPE IF NOT EXISTS app.addr (s text);
refuse_unqualified|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS t1 (id uuid PRIMARY KEY);
refuse_foreign_keyspace|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS other.t1 (id uuid PRIMARY KEY);
refuse_list_type|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY, l list<text>);
tok_string_kw|OK|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = 'DROP TABLE app.x; TRUNCATE app.y';
tok_line_dash|OK|-- DROP TABLE app.x;\nCREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);
tok_line_slash|OK|// TRUNCATE app.x; DROP TABLE app.y;\nCREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);
tok_block|OK|/* DROP TABLE app.x;\nTRUNCATE app.y; */\nCREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);
tok_dollar|OK|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = $$ DROP TABLE app.x; it's ; TRUNCATE app.y $$;
tok_qid|RUNNER-REFUSES|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY, "drop" text, "truncate table" text);
tok_doubled_quote|OK|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = 'it''s; DROP TABLE x';
tok_mixed_case|DESTRUCTIVE-OUTSIDE-LANE|dRoP TaBlE iF eXiStS app.t;
tok_split_lines|DESTRUCTIVE-OUTSIDE-LANE|DROP\nTABLE\n  IF EXISTS\n  app.t\n;
tok_after_string|DESTRUCTIVE-OUTSIDE-LANE/F=1|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = 'it''s';\nDROP TABLE IF EXISTS app.t;
tok_after_comment|DESTRUCTIVE-OUTSIDE-LANE|/* x; */ -- y;\nDROP TABLE IF EXISTS app.t;
tok_after_dollar|DESTRUCTIVE-OUTSIDE-LANE/F=1|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = $$ ; $$;\nDROP TABLE IF EXISTS app.t;
tok_err_string|ERR|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = 'open;
tok_err_block|ERR|/* never closed;\nCREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);
tok_err_dollar|ERR|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = $$ open;
tok_err_qid|ERR|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY, "open text);
sup_ok|OK/K=1|-- cassandra-lint-allow NOT-IDEMPOTENT: grandfathered, reviewed in the PR\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_slash|OK/K=1|// cassandra-lint-allow NOT-IDEMPOTENT: grandfathered, reviewed in the PR\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_trailing|OK/K=1|CREATE TABLE app.t (id uuid PRIMARY KEY); -- cassandra-lint-allow NOT-IDEMPOTENT: reason given
sup_inside|OK/K=1|CREATE TABLE app.t (id uuid PRIMARY KEY\n  -- cassandra-lint-allow NOT-IDEMPOTENT: reason given\n);
sup_scoped|NOT-IDEMPOTENT/K=1/F=1|-- cassandra-lint-allow NOT-IDEMPOTENT: only the first\nCREATE TABLE app.t (id uuid PRIMARY KEY);\nCREATE TABLE app.u (id uuid PRIMARY KEY);
sup_unused|UNUSED-SUPPRESSION|-- cassandra-lint-allow GC-GRACE-LOW: nothing here\nCREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);
sup_wrong_rule|NOT-IDEMPOTENT,UNUSED-SUPPRESSION|-- cassandra-lint-allow GC-GRACE-LOW: other rule\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_unknown|UNKNOWN-SUPPRESSION|-- cassandra-lint-allow NO-SUCH-RULE: reason\nCREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);
sup_noreason|BAD-SUPPRESSION,NOT-IDEMPOTENT|-- cassandra-lint-allow NOT-IDEMPOTENT:\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_nospace|BAD-SUPPRESSION,NOT-IDEMPOTENT|-- cassandra-lint-allowNOT-IDEMPOTENT: reason\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_noprefix_colon|BAD-SUPPRESSION,NOT-IDEMPOTENT|-- cassandra-lint-allow NOT-IDEMPOTENT reason\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_fixed_rule|BAD-SUPPRESSION,UNRECOGNISED-STATEMENT|-- cassandra-lint-allow UNRECOGNISED-STATEMENT: reason\nGRANT SELECT ON KEYSPACE app TO r;
sup_runner_rule|BAD-SUPPRESSION,RUNNER-REFUSES|-- cassandra-lint-allow RUNNER-REFUSES: reason\nCREATE TABLE IF NOT EXISTS other.t1 (id uuid PRIMARY KEY);
sup_block|BAD-SUPPRESSION,NOT-IDEMPOTENT|/* cassandra-lint-allow NOT-IDEMPOTENT: reason */\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_two_rules|BAD-SUPPRESSION,NOT-IDEMPOTENT|-- cassandra-lint-allow NOT-IDEMPOTENT GC-GRACE-LOW: reason\nCREATE TABLE app.t (id uuid PRIMARY KEY);
sup_in_string|NOT-IDEMPOTENT/K=0|CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY) WITH comment = '-- cassandra-lint-allow NOT-IDEMPOTENT: x';\nCREATE TABLE app.u (id uuid PRIMARY KEY);
LC
# MUTANTS (detector level): RULE|BAD cases|GOOD cases|ANCHOR|REPLACEMENT. A copy of the lint gets ANCHOR replaced by REPLACEMENT (\n = newline); the mutation
# must APPLY (the copy differs), and the rule's fixtures must then behave differently from the real lint on at least one case, bad or good side. Every rule
# needs at least one row (parity with `--rules`); a boundary has a row on each side (3599/3600, RF 2/3).
read -r -d '' LINTMUT <<'LM'
DESTRUCTIVE-OUTSIDE-LANE|bad_drop_table,bad_truncate|dz_good_drop|        if lane != "destructive":|        if lane == "destructive":
DESTRUCTIVE-OUTSIDE-LANE|bad_drop_table,bad_alter_drop|dz_good_drop|        if lane != "destructive":|        if False:
DESTRUCTIVE-OUTSIDE-LANE|bad_alter_with|dz_good_alter_comment|            lane_check("ALTER TABLE ... WITH")|            pass
ALTER-COLUMN-TYPE|bad_alter_type|bad_alter_masked|W(toks, j + 2) == "type"|W(toks, j + 2) == "types"
RENAME-NON-KEY-COLUMN|bad_rename_nonkey,bad_rename_nonkey2|good_rename_pk,good_rename_pk2,good_rename_inline_pk|                elif s not in known:|                elif s in known:
RENAME-NON-KEY-COLUMN|bad_rename_unknown|good_rename_pk|                if known is None:|                if known is None:\n                    continue\n                if False:
INDEX-NOT-DECLARED|bad_index_undeclared,bad_index_other_table|good_index|not in ctx["declared"]:|in ctx["declared"]:
INDEX-NOT-DECLARED|bad_index_other_table|good_index|if (tbl.lower(), inner[0][1].lower()) not in|if (inner[0][1].lower()) not in [c for _, c in ctx["declared"]] and (tbl.lower(), inner[0][1].lower()) not in
INDEX-NOT-DECLARED|bad_index_collection|good_index|            else:\n                add("INDEX-NOT-DECLARED", "an index on a collection form|            elif False:\n                add("INDEX-NOT-DECLARED", "an index on a collection form
CUSTOM-INDEX|bad_index_custom_kw|good_index| or custom:|:
CUSTOM-INDEX|bad_index_using|good_index|"using" for t in toks[close:]|"usingx" for t in toks[close:]
MATERIALIZED-VIEW|bad_mv|good_create|elif w1 == "materialized" and w2 == "view":\n            guard(3, "if", "not"|elif w1 == "materialized" and w2 == "viewx":\n            guard(3, "if", "not"
NOT-IDEMPOTENT|bad_create_noguard,bad_index_noguard,dz_bad_drop_noguard|good_create,good_index,dz_good_drop|        if not seq(toks, i, *words):|        if seq(toks, i, *words):
NOT-IDEMPOTENT|bad_create_noguard|good_create|            guard(i, "if", "not", "exists", what="CREATE TABLE")|            pass
NOT-IDEMPOTENT|bad_index_noguard|good_index|                guard(i, "if", "not", "exists", what="CREATE INDEX")|                pass
NOT-IDEMPOTENT|dz_bad_drop_noguard|dz_good_drop|            guard(2, "if", "exists", what="DROP %s" % w1.upper())|            pass
NOT-IDEMPOTENT|bad_type_noguard|rf_3|            guard(2, "if", "not", "exists", what="CREATE TYPE")|            pass
NOT-IDEMPOTENT|bad_ks_noguard|rf_3|            guard(2, "if", "not", "exists", what="CREATE KEYSPACE")|            pass
DATA-IN-MIGRATION|bad_delete|bad_alter_type|("insert", "update", "delete", "select")|("insert", "update", "select")
DATA-IN-MIGRATION|bad_select|bad_alter_type|("insert", "update", "delete", "select")|("insert", "update", "delete")
DATA-IN-MIGRATION|bad_update|bad_alter_type|("insert", "update", "delete", "select")|("insert", "delete", "select")
DATA-IN-MIGRATION|bad_insert|bad_alter_type|("insert", "update", "delete", "select")|("update", "delete", "select")
DATA-IN-MIGRATION|bad_batch|bad_alter_type|(w0 == "begin" and "batch" in (W(toks, 1), W(toks, 2)))|False
USING-TIMESTAMP|bad_using_timestamp,bad_using_timestamp_only|good_using_ttl|if W(toks, j) == "timestamp":|if W(toks, j) == "timestampx":
USING-TIMESTAMP|bad_using_timestamp|good_using_ttl|if W(toks, j) == "ttl":|if W(toks, j) == "ttlx":
ALLOW-FILTERING|bad_allow_filtering|bad_select|seq(toks, i, "allow", "filtering")|seq(toks, i, "allow", "filteringx")
KEYSPACE-SIMPLESTRATEGY|bad_simple|rf_3|cls.endswith("simplestrategy")|cls.endswith("simplestrategyx")
KEYSPACE-RF-BELOW-PRODUCTION|bad_rf_2,bad_rf_1|rf_3,rf_5|elif n < PRODUCTION_RF:|elif n < 2:
KEYSPACE-RF-BELOW-PRODUCTION|bad_rf_2|rf_3|elif n < PRODUCTION_RF:|elif n <= PRODUCTION_RF:
KEYSPACE-RF-BELOW-PRODUCTION|bad_rf_word,bad_rf_frac|rf_3|val.isascii() and val.isdigit() else None|val.isascii() and val.isdigit() else 99
KEYSPACE-RF-BELOW-PRODUCTION|bad_rf_neg,bad_rf_frac,bad_rf_word|rf_3|                if n is None:|                if n is None:\n                    continue\n                if False:
KEYSPACE-RF-BELOW-PRODUCTION|bad_rf_missing|rf_3|            if not rfs:|            if False:
KEYSPACE-RF-BELOW-PRODUCTION|bad_rf_one_dc|rf_5|            for key, val in rfs:|            for key, val in rfs[:1]:
KEYSPACE-DURABLE-WRITES-OFF|bad_durable,bad_durable_junk|durable_true|if W(toks, i + 2) != "true":|if W(toks, i + 2) == "true":
KEYSPACE-DURABLE-WRITES-OFF|bad_durable_junk|durable_true|if W(toks, i + 2) != "true":|if W(toks, i + 2) == "false":
GC-GRACE-LOW|bad_gc_3599|gc_3600|GC_GRACE_FLOOR = 3600|GC_GRACE_FLOOR = 3599
GC-GRACE-LOW|bad_gc_3599|gc_3600|GC_GRACE_FLOOR = 3600|GC_GRACE_FLOOR = 3601
GC-GRACE-LOW|bad_gc_neg,bad_gc_frac,bad_gc_word|gc_3600|                if v is None:|                if v is None:\n                    continue\n                if False:
GC-GRACE-LOW|bad_gc0|gc_col_name|and toks[i + 1][:2] == ("p", "="):   # `name =`|and toks[i + 1][:2] == ("p", "x"):   # `name =`
COMPACTION-REPLACED|dz_bad_compaction|dz_good_alter_comment|if alter and W(toks, i) == "compaction"|if alter and W(toks, i) == "compactionx"
RUNNER-REFUSES|refuse_type,refuse_unqualified,refuse_foreign_keyspace|good_create|    for ln, why in runner_verdict(cq, text, lane):|    for ln, why in []:
RUNNER-REFUSES|dz_bad_create|dz_good_drop|            cq.PARSERS[lane](toks)|            cq.PARSERS["normal"](toks)
UNRECOGNISED-STATEMENT|bad_grant,bad_use|good_create|    else:\n        return [("UNRECOGNISED-STATEMENT", "statement %r|    elif False:\n        return [("UNRECOGNISED-STATEMENT", "statement %r
UNRECOGNISED-ALTER|bad_alter_masked,bad_alter_other|good_alter_add|            else:\n                return [("UNRECOGNISED-ALTER", "ALTER TABLE ... ALTER form|            elif False:\n                return [("UNRECOGNISED-ALTER", "ALTER TABLE ... ALTER form
UNRECOGNISED-ALTER|bad_alter_role|good_alter_add|    elif w0 == "alter":|    elif w0 == "alterx":
UNTERMINATED-STATEMENT|bad_unterminated|good_create|    if left:|    if False:
EMPTY-MIGRATION|bad_empty|good_create|    if not stmts and not left:|    if False:
UNUSED-SUPPRESSION|sup_unused,sup_wrong_rule|sup_ok|        if not hit:|        if False:
UNUSED-SUPPRESSION|sup_trailing|sup_ok|            if sp[0] <= cl <= sp[1]:|            if False:
NOT-IDEMPOTENT|sup_scoped|sup_ok|        target[2][:] = [x for x in target[2] if x[0] != rule_]|        for sp_ in spans:\n            sp_[2][:] = [x for x in sp_[2] if x[0] != rule_]
UNKNOWN-SUPPRESSION|sup_unknown|sup_ok|        if rule_ not in RULES:|        if False:
BAD-SUPPRESSION|sup_fixed_rule,sup_runner_rule|sup_ok|        if rule_ in FIXED:|        if False:
BAD-SUPPRESSION|sup_block|sup_ok|        if style != "line":|        if False:
BAD-SUPPRESSION|sup_noreason,sup_two_rules|sup_ok|        if not reason.strip() or " " in rule_ or not rule_:|        if False:
BAD-SUPPRESSION|sup_nospace|sup_ok|        if not rest[:1].isspace() or ":" not in rest:|        if ":" not in rest:
BAD-SUPPRESSION|sup_nospace|sup_ok|        if not rest[:1].isspace() or ":" not in rest:|        if not rest[:1].isspace() or ":" in rest:
LM
LINT_FIXED=10   # harness control (1) + harness self-check (1) + tokenizer differential (1) + parity of the rule set (1) + invalid UTF-8, link named *.cql, bad index list, missing dir, empty dir, usage (6)
lint_declared=$(( $(grep -c . <<<"$LINTCASES") + $(grep -c . <<<"$LINTMUT") + LINT_FIXED ))
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` (the same count the full run ends with) and stop before the batch checks run. N = the mutation
# cases read above + the fixed cases (control, witness, heap, entrypoint guard) + the git-tree pair + the two layout cases.
if [ "${SELFTEST_COUNT_ONLY:-}" = 1 ]; then
  fixed=23; if [ -z "${ONLY_RULE:-}" ]; then command -v git >/dev/null 2>&1 && fixed=$((fixed+2)); [ "${#MF[@]}" -gt 0 ] && fixed=$((fixed+5)); fixed=$((fixed+lint_declared)); fi
  echo "would run: $((n + fixed)) ok"; exit 0
fi
# the lint section is independent of the mutation/batch phase (it reads only $MOD and writes $T/lc.*, $T/mutunit, $T/lerr): it runs in a background subshell
# DURING the batch checks, its output is buffered and printed (and its ok/bad merged) at the end, where the lines always were, so the case list is unchanged
lint_section() {
  # the lint driver (python, one launch per phase): `cases` = the real lint + the runner's classifier on every fixture; `mutants` = control, detector mutants, no-op self-check
  read -r -d '' LINTDRV <<'PYD'
import contextlib, glob, importlib.util, io, os, re, sys, traceback
sys.dont_write_bytecode = True
mode = sys.argv[1]
FOUND = re.compile(r"FINDING [^ ]+: ([A-Z-]+):")
def found(text):   # the rules a lint output names, as a set (bash lint_found keeps first-seen order; only membership is used)
    return {m.group(1) for m in map(FOUND.match, text.split("\n")) if m}
def run_lint(code, path, mig, idx):   # = `python3 -I path --migrations mig --indexes idx 2>&1`: (exit code, combined output)
    buf = io.StringIO(); g = {"__name__": "__main__", "__file__": path}; argv = sys.argv
    sys.argv = [path, "--migrations", mig, "--indexes", idx]
    try:
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
            try: exec(code, g); rc = 0
            except SystemExit as e: rc = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
            except BaseException: traceback.print_exc(file=buf); rc = 1
    finally: sys.argv = argv
    return rc, buf.getvalue().rstrip("\n")
def read(p, e="utf-8"):
    with open(p, encoding=e) as f: return f.read()
def lcdirs(T): return sorted(d for d in glob.glob(os.path.join(T, "lc.*")) if os.path.isdir(os.path.join(d, "mig")))
if mode == "cases":
    lint, cq, T = sys.argv[2:5]
    code = compile(read(lint), lint, "exec")
    sp = importlib.util.spec_from_file_location("cqlclass", cq); q = importlib.util.module_from_spec(sp); sp.loader.exec_module(q)
    for d in lcdirs(T):
        mig = os.path.join(d, "mig"); rc, out = run_lint(code, lint, mig, os.path.join(d, "idx.json"))
        open(os.path.join(d, "real.out"), "w").write(out); open(os.path.join(d, "real.rc"), "w").write(str(rc))
        bad = False   # does the RUNNER'S classifier refuse any file of the case, in the lane of its directory?
        for lane, dd in (("normal", mig), ("destructive", os.path.join(mig, "destructive"))):
            for f in sorted(os.listdir(dd)) if os.path.isdir(dd) else []:
                if f.endswith(".cql"):
                    try: q.classify_text(open(os.path.join(dd, f), encoding="utf-8").read(), lane)
                    except q.Refuse: bad = True
                    except Exception: pass
        open(os.path.join(d, "real.rv"), "w").write("refuse" if bad else "accept")
else:
    lint, MUTD, T, rows = sys.argv[2:6]
    mpath = os.path.join(MUTD, "gates", "migration_lint.py"); real = read(lint); dirs = lcdirs(T)
    def put(src):
        with open(mpath, "w", encoding="utf-8") as f: f.write(src)
    def judge(rule, cids):   # (red, crash)
        red = False; mcode = compile(read(mpath), mpath, "exec")
        for cid in cids:
            d = os.path.join(T, "lc." + cid)
            if not os.path.isdir(d): return False, "no case " + cid
            rf = found(read(os.path.join(d, "real.out")))
            mrc, mo = run_lint(mcode, mpath, os.path.join(d, "mig"), os.path.join(d, "idx.json"))
            if mrc > 1 or "Traceback" in mo: return False, "the mutated lint crashed on %s (rc %d): %s" % (cid, mrc, mo.split("\n")[0][:100])
            if (rule in rf) != (rule in found(mo)): red = True
        return red, ""
    def sub(src, old, new):   # the first occurrence, as the bash sub() did
        if old not in src: raise ValueError("mutation anchor not found in %s: %s" % (mpath, old))
        t = src.replace(old, new, 1)
        if t == src: raise ValueError("mutation changed nothing in %s" % mpath)
        return t
    # CONTROL: the UNMUTATED lint copied into the mutants' own tree must give the real lint's exact output and exit code on every fixture
    put(real); ccode = compile(real, mpath, "exec"); harness_ok = True
    for d in dirs:
        r1 = int(read(os.path.join(d, "real.rc"))); a1 = read(os.path.join(d, "real.out"))
        r2, a2 = run_lint(ccode, mpath, os.path.join(d, "mig"), os.path.join(d, "idx.json"))
        if r1 != r2 or a1 != a2:
            harness_ok = False; print("@- FAIL lint: the mutation harness is broken: the unmutated copy does not behave like the lint (%s: rc %d vs %d)" % (os.path.basename(d), r1, r2)); break
    if harness_ok: print("@+ PASS lint: the unmutated copy in the mutants' tree behaves exactly like the lint on every fixture")
    for row in read(rows).split("\n"):
        if not row: continue
        rule, badids, goodids, anchor, repl = (row.split("|", 4) + [""] * 5)[:5]
        if not harness_ok: continue
        anchor = anchor.replace("\\n", "\n"); repl = repl.replace("\\n", "\n")
        try: put(sub(real, anchor, repl))
        except ValueError as e: print("@- FAIL lint mutant %s [%s]: did not apply: %s" % (rule, anchor, str(e)[:120])); continue
        try: compile(read(mpath), mpath, "exec")
        except SyntaxError: print("@- FAIL lint mutant %s [%s]: the mutated lint is not valid python" % (rule, anchor)); continue
        red, crash = judge(rule, badids.split(",") + goodids.split(","))
        if crash: print("@- FAIL lint mutant %s [%s]: %s" % (rule, anchor, crash))
        elif red: print("@+ RED  lint mutant %s: [%s] -> [%s]" % (rule, anchor, repl))
        else: print("@- FAIL lint mutant %s [%s]: the rule's finding did not appear or disappear on any fixture (bad: %s; good: %s)" % (rule, anchor, badids, goodids))
    # HARNESS SELF-CHECK: a no-op edit that APPLIES (a comment) must be judged SURVIVED (no crash, no finding moved): the harness can say "not killed"
    try: put(sub(real, 'PREFIX = "cassandra-lint-allow"', 'PREFIX = "cassandra-lint-allow"  # no-op edit'))
    except ValueError: print("@- FAIL lint harness self-check: the no-op edit did not apply")
    else:
        red, crash = judge("GC-GRACE-LOW", ["bad_gc_3599", "gc_3600"])
        if not crash and not red: print("@+ PASS lint harness self-check: a no-op edit that applies SURVIVES (the harness can report 'not killed')")
        else: print("@- FAIL lint harness self-check: a no-op edit was judged killed (%s)" % crash)
print("@END")
PYD
# ---- migration lint cases: one fixture set per case, generated at run time under $T (nothing outside this module is read) ----
if [ -z "${ONLY_RULE:-}" ]; then
  LINT=$MOD/cassandra/gates/migration_lint.py; CQ=$MOD/cassandra/bootstrap/cqlclass.py; lint_run=0
  lint() { python3 -I "$LINT" "$@" 2>&1; }
  lint_idx() { printf '{"indexes": [{"table": "t", "column": "status", "cardinality": "low", "note": "fixture"}]}\n' > "$1"; }
  lint_found() { local line rules=" " r; while IFS= read -r line; do [[ $line =~ ^FINDING\ [^\ ]+:\ ([A-Z-]+): ]] || continue; r=${BASH_REMATCH[1]}; [[ $rules == *" $r "* ]] || rules+="$r "; done <<<"$1"; printf '%s' "$rules"; }
  lint_mkcase() { local id=$1 text=$2 d=$T/lc.$1 rest seg k=0 sub=; mkdir -p "$d/mig/destructive"; lint_idx "$d/idx.json"; rest=$text; [[ $id == dz_* ]] && sub=destructive/
    while :; do k=$((k+1)); seg=${rest%%@@*}; printf '%b\n' "$seg" > "$d/mig/${sub}000$k""_c.cql"; [[ $rest == *@@* ]] || break; rest=${rest#*@@}; done; }
  lint_verdict() { local o rc; o=$(python3 -I "${2:-$LINT}" --migrations "$1/mig" --indexes "$1/idx.json" 2>&1); rc=$?; printf '%s:%s' "$rc" "$(lint_found "$o")"; }
  while IFS='|' read -r id expect text; do [ -n "$id" ] || continue; lint_mkcase "$id" "$text"; done <<<"$LINTCASES"
  python3 -I -c "$LINTDRV" cases "$LINT" "$CQ" "$T" > "$T/lintdrv.cases.out" 2>&1 || { echo "FAIL lint: the case driver failed: $(head -n 3 "$T/lintdrv.cases.out")"; bad=$((bad+1)); }
  while IFS='|' read -r id expect text; do
    [ -n "$id" ] || continue; lint_run=$((lint_run+1)); d=$T/lc.$id
    o=$(<"$d/real.out"); rc=$(<"$d/real.rc"); spec=${expect%%/*}; extra=${expect#"$spec"}; found=$(lint_found "$o"); good=1; rv=
    summ=$(grep -m1 '^cassandra-migration-lint: [0-9]* file' <<<"$o"); nf=$(grep -c '^FINDING ' <<<"$o"); [[ ",${expect%%/*}," == *,RUNNER-REFUSES,* ]] || nf=$((nf - $(grep -c '^FINDING [^ ]*: RUNNER-REFUSES:' <<<"$o")))   # /F=n counts the lint's own findings
    if [ "$spec" != ERR ]; then   # the differential: the runner refuses the case <=> the lint says so
      rv=$(<"$d/real.rv"); if [ "$rv" = refuse ]; then [[ $found == *" RUNNER-REFUSES "* ]] || good=0; else [[ $found != *" RUNNER-REFUSES "* ]] || good=0; fi
    fi
    if [ "$spec" = OK ]; then [ "$rc" = 0 ] && [ "$nf" = 0 ] && [ -n "$summ" ] || good=0
    elif [ "$spec" = ERR ]; then [ "$rc" = 2 ] && grep -q '^cassandra-migration-lint: ERROR' <<<"$o" && [ -z "$summ" ] || good=0
    else
      [ "$rc" = 1 ] || good=0; want=0; cmp=$found; [[ ",$spec," == *,RUNNER-REFUSES,* ]] || cmp=${found// RUNNER-REFUSES / }
      for r in ${spec//,/ }; do want=$((want+1)); [[ $cmp == *" $r "* ]] || good=0; done
      [ "$(wc -w <<<"$cmp" | tr -d ' ')" = "$want" ] || good=0
    fi
    if [[ $extra == */K=* ]]; then k=${extra#*/K=}; k=${k%%/*}; [[ $summ == *", $k suppression(s)" ]] || good=0; fi
    if [[ $extra == */F=* ]]; then k=${extra#*/F=}; k=${k%%/*}; [ "$nf" = "$k" ] || good=0; fi
    if [ "$good" = 1 ]; then echo "PASS lint $id ($spec)"; ok=$((ok+1)); else echo "FAIL lint $id: expected $expect, rc=$rc found=[$found] runner=$rv: $(head -n 2 <<<"$o" | tr '\n' ' ')"; bad=$((bad+1)); fi
  done <<<"$LINTCASES"
  # DETECTOR-LEVEL mutants: the condition itself is changed in a copy of the lint; the mutation must apply, and the rule's fixtures (bad AND nearest good side) must then
  # have the rule's OWN finding appear or disappear on at least one of them; the mutated lint must still RUN (exit 0 or 1, no traceback): a crash is a harness failure
  # ONE interpreter judges the control, every mutant and the no-op self-check (the real lint's output per case was kept by the case loop in $d/real.out and
  # $d/real.rc): a python launch per mutant per fixture was most of this suite's CPU. Output lines are `+ text` (counts ok) and `- text` (counts bad).
  seen=" "; muts=0; MUTD=$T/mutunit; mkdir -p "$MUTD/gates" "$MUTD/bootstrap"; cp "$CQ" "$MUTD/bootstrap/cqlclass.py"   # the copy sits in a unit-shaped tree: the lint finds the runner's classifier relative to itself
  lint_run=$((lint_run+1))   # the control
  while IFS='|' read -r rule badids goodids anchor repl; do [ -n "$rule" ] || continue; lint_run=$((lint_run+1)); muts=$((muts+1)); seen+="$rule "; done <<<"$LINTMUT"
  lint_run=$((lint_run+1))   # the no-op self-check
  printf '%s\n' "$LINTMUT" > "$T/lintmut.txt"
  mend=0; while IFS= read -r mline; do
    [[ $mline == "@+ RED  lint mutant "* ]] && echo "MUTATION-RED: lint mutant ${mline#@+ RED  lint mutant }"
    case $mline in "@+ "*) echo "${mline#@+ }"; ok=$((ok+1));; "@- "*) echo "${mline#@- }"; bad=$((bad+1));; "@END") mend=1;; *) echo "$mline";; esac   # a continuation line (a multi-line replacement) passes through
  done <<<"$(python3 -I -c "$LINTDRV" mutants "$LINT" "$MUTD" "$T" "$T/lintmut.txt" 2>&1)"
  [ "$mend" = 1 ] || { echo "FAIL lint: the mutant driver did not finish"; bad=$((bad+1)); }
  lint_run=$((lint_run+1)); have=" "; for r in $(lint --rules); do have+="$r "; done
  same=1; for r in $have; do [[ $seen == *" $r "* ]] || same=0; done; for r in $seen; do [[ $have == *" $r "* ]] || same=0; done
  if [ "$same" = 1 ]; then echo "PASS lint: every rule the lint reports has a detector mutant ($muts mutants)"; ok=$((ok+1)); else echo "FAIL lint: rules [$have] != mutant table [$seen]"; bad=$((bad+1)); fi
  # TOKENIZER DIFFERENTIAL: the lint's lexer and cqlclass's splitter are two tokenizers. Over every fixture file plus a generated corpus (each fixture wrapped in each
  # comment style, with a `;` inside a string, a `$$` literal and a quoted identifier, and every 3-atom combination of hostile pieces) they must agree on the NUMBER of
  # statements, or the runner's classifier must refuse the text (then the lint reports RUNNER-REFUSES) or one of them must refuse to tokenize.
  lint_run=$((lint_run+1))
  td=$(python3 -I - "$LINT" "$CQ" "$T" <<'PY'
import glob, importlib.util, itertools, sys
sys.dont_write_bytecode = True
def load(n, p):
    sp = importlib.util.spec_from_file_location(n, p); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
L, Q = load("ml", sys.argv[1]), load("cq", sys.argv[2])
def counts(text):
    try:
        toks, _ = L.tokenize(text); st, left = L.split_statements(toks); a = len(st) + (1 if left else 0)
    except L.LintError:
        return None, None, "lint-refuses"
    try: b = len(Q.statements(text))
    except Q.Refuse: return a, None, "cqlclass-refuses"
    return a, b, ""
def runner_refuses(text):
    return bool(L.runner_verdict(Q, text, "normal"))
corpus = []
for f in sorted(glob.glob(sys.argv[3] + "/lc.*/mig/*.cql") + glob.glob(sys.argv[3] + "/lc.*/mig/destructive/*.cql")):
    corpus.append(open(f, encoding="utf-8").read())
base = list(corpus)
wraps = ["-- it's; \"x\" $$\n%s", "// it's; $$ \"\n%s", "/* ; ' $$ \" */ %s", "%s\n-- ; '\n", "%s\n// ; $$\n", "%s\n/* ; */",
         "%s\nCREATE TABLE IF NOT EXISTS app.g (id uuid PRIMARY KEY) WITH comment = 'a;b''c;';", "%s\nCREATE TABLE IF NOT EXISTS app.g (id uuid PRIMARY KEY) WITH comment = $$ a;b ' $$;",
         "%s\nCREATE TABLE IF NOT EXISTS app.g (id uuid PRIMARY KEY, \"a;b\" text);"]
for t in base:
    for w in wraps:
        corpus.append((w % t).replace("\\n", "\n"))
atoms = ["'a;b'", "$$;$$", "\"x;y\"", "-- ;\n", "// ;\n", "/* ; */", ";", "''", "'it''s;'", "$$ ' $$", "/* ' */", "-- '\n", "-- $$\n", "-- \"\n", "'--'", "'/*'", "$$--$$", "\"\"\"\"", "1--2\n", "a/*b*/c"]
for combo in itertools.product(atoms, repeat=3):
    corpus.append("SELECT " + " ".join(combo) + ";")
bad = []
for t in corpus:
    a, b, why = counts(t)
    if a is not None and b is not None and a != b and not runner_refuses(t):
        bad.append((a, b, t))
print("DISAGREE %d of %d" % (len(bad), len(corpus)))
for a, b, t in bad[:5]:
    print("  lint=%d cqlclass=%d: %r" % (a, b, t[:140]))
PY
)
  if [ "${td%%$'\n'*}" = "DISAGREE 0 of ${td##*of }" ] && [ "${td#DISAGREE 0 of }" -gt 3000 ] 2>/dev/null; then echo "PASS lint: the lexer and cqlclass's splitter agree on the statement count (or the runner refuses) over ${td#DISAGREE 0 of } texts"; ok=$((ok+1)); else echo "FAIL lint tokenizer differential: $td"; bad=$((bad+1)); fi
  # error cases that need more than a text file
  lint_err() { local what=$1 want=$2 o rc; shift 2; o=$(lint "$@"); rc=$?; lint_run=$((lint_run+1)); if [ "$rc" = 2 ] && grep -q "$want" <<<"$o" && ! grep -q 'finding(s)' <<<"$o"; then echo "PASS lint error: $what (exit 2)"; ok=$((ok+1)); else echo "FAIL lint error: $what: rc=$rc $(head -n 2 <<<"$o")"; bad=$((bad+1)); fi; }
  E=$T/lerr; mkdir -p "$E/u/mig" "$E/l/mig" "$E/e/mig" "$E/b/mig"; lint_idx "$E/idx.json"
  printf '\377\376; DROP;\n' > "$E/u/mig/0001_x.cql"; lint_err "undecodable bytes" "cannot read" --migrations "$E/u/mig" --indexes "$E/idx.json"
  ln -s "$E/nowhere" "$E/l/mig/0001_x.cql"; lint_err "a dangling link named *.cql" "not a regular file" --migrations "$E/l/mig" --indexes "$E/idx.json"
  printf 'CREATE TABLE IF NOT EXISTS app.t (id uuid PRIMARY KEY);\n' > "$E/b/mig/0001_x.cql"; printf '{"indexes": 3}\n' > "$E/bad.json"; lint_err "a malformed index list" "indexes" --migrations "$E/b/mig" --indexes "$E/bad.json"
  lint_err "a missing migrations directory" "not a directory" --migrations "$E/nodir" --indexes "$E/idx.json"
  lint_err "no migration files" "no \*.cql files" --migrations "$E/e/mig" --indexes "$E/idx.json"
  lint_err "usage" "usage" --bogus
  if [ "$lint_run" = "$lint_declared" ]; then echo "PASS lint: $lint_run cases ran = $lint_declared declared"; else echo "FAIL lint: ran $lint_run, declared $lint_declared (the count hook is wrong)"; bad=$((bad+1)); fi
fi
}
LINT_PID=; if [ -z "${ONLY_RULE:-}" ]; then ( ok=0; bad=0; lint_section; echo "$ok $bad" > "$T/lint.cnt" ) > "$T/lint.out" 2>&1 & LINT_PID=$!; fi
t_cases=$SECONDS
man=0; [ "${#MF[@]}" -gt 0 ] && man=1
: > "$T/b1.lst"; : > "$T/b2.lst"; k=0
for jf in "$T"/job.*; do
  [ -e "$jf" ] || continue
  id=${jf##*/job.}; [ ! -e "$T/self.$id" ] || continue; k=$((k+1)); only=$(<"$jf"); [ "$only" != GREEN ] || only=
  printf '%s\t%s\t%s\n' "$T/m$id" "$man" "$only" >> "$T/b$((k%2+1)).lst"
done
bp=; for h in 1 2; do bash "$CHECK" --batch "$T/b$h.lst" > "$T/b$h.out" 2>&1 & bp+="$! "; done
wait $bp   # the pids only: a bare wait would also wait for the lint section
echo "timing: control+cases ${t_cases}s, batch checks $((SECONDS-t_cases))s" >&2
cat "$T/b1.out" "$T/b2.out" | awk -v T="$T" '/^### /{ if (f != "") close(f); id=$2; sub(/.*\/m/, "", id); f=T "/out." id; print $3 > (T "/rc." id); close(T "/rc." id); next } { if (f != "") print >> f }'
for jf in "$T"/job.*; do
  [ -e "$jf" ] || continue
  id=${jf##*/job.}; rule=$(<"$jf"); frag=$(<"$T/frag.$id"); rc=$(cat "$T/rc.$id" 2>/dev/null || echo missing); o=$(cat "$T/out.$id" 2>/dev/null || true)
  if [ "$rule" = GREEN ]; then
    if [ "$rc" = 0 ] && grep -q '^FAIL 0$' <<<"$o"; then echo "GREEN $frag (no repin, no check edit)"; ok=$((ok+1)); else echo "FAIL GREEN $frag: an ordinary change is red: $(grep -m2 '^FAIL' <<<"$o" | tr '\n' ' ')"; bad=$((bad+1)); fi
  elif [ "$rc" != 0 ] && [ "$rc" != missing ] && grep -qF -- "$frag" <<<"$(grep -F "FAIL $rule:" <<<"$o")"; then echo "RED  $rule: $frag"; ok=$((ok+1))
  [ "$rule" != GREEN ] && [ "$rc" != 0 ] && [ "$rc" != missing ] && grep -qF -- "$frag" <<<"$(grep -F "FAIL $rule:" <<<"$o")" && echo "MUTATION-RED: $rule $frag"
  else echo "FAIL $rule: expected '$frag' [$(head -c 80 "$T/cmd.$id")] got: $(grep -m1 '^FAIL' <<<"$o")"; bad=$((bad+1)); fi
done
for f in "$T"/r.*.bad; do [ -e "$f" ] && bad=$((bad+1)); done
# a working copy that ran bring-up holds generated secrets (git-ignored): green; a TRACKED non-example secret: red
if command -v git >/dev/null 2>&1 && [ -z "${ONLY_RULE:-}" ]; then
  mkdir -p "$T/g"; cp -R "$PRIST/." "$T/g/"; ( cd "$T/g" && git init -q . && printf 'x\n' > cassandra/secrets/cassandra_admin_password && git add -A . 2>/dev/null )
  g1=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$T/g" --only SECRETS 2>&1)
  if grep -q 'FAIL SECRETS: .*is not an example file\|FAIL SECRETS: .*tracked' <<<"$g1"; then echo "RED  SECRETS: the generated file is git-ignored in a git tree, so it must NOT fail"; bad=$((bad+1)); else echo "PASS git tree: an ignored generated secret is green"; ok=$((ok+1)); fi
  ( cd "$T/g" && git add -f cassandra/secrets/cassandra_admin_password )
  g2=$(bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$T/g" --only SECRETS 2>&1)
  if grep -q 'FAIL SECRETS: .*is tracked by git' <<<"$g2"; then echo "RED  SECRETS: tracked secret in a git tree"; ok=$((ok+1)); else echo "FAIL SECRETS: tracked secret not caught: $(head -n 2 <<<"$g2")"; bad=$((bad+1)); fi
  grep -q "FAIL SECRETS: .*is tracked by git" <<<"$g2" && echo "MUTATION-RED: tracked secret in a git tree"
fi
# the assembler never ships module.json: the shipped check (no --manifest) must pass on a copy without it
if [ "${#MF[@]}" -gt 0 ] && [ -z "${ONLY_RULE:-}" ]; then
  mkdir -p "$T/asm"; cp -R "$PRIST/." "$T/asm/"; rm -f "$T/asm/module.json"
  a=$(bash "$CHECK" --root "$T/asm" 2>&1); if grep -q '^FAIL 0$' <<<"$a"; then echo "PASS assembled layout (no module.json, no --manifest) is green"; ok=$((ok+1)); else echo "FAIL assembled layout: $(head -n 3 <<<"$a")"; bad=$((bad+1)); fi
fi
# an assembled monorepo shares scripts/ with the root's own tooling: foreign files there are not this module's business (and the manifest-less run must stay green)
if [ "${#MF[@]}" -gt 0 ] && [ -z "${ONLY_RULE:-}" ]; then
  mkdir -p "$T/mono"; cp -R "$PRIST/." "$T/mono/"; rm -f "$T/mono/module.json"; printf 'x\n' > "$T/mono/scripts/monorepo_check.py"; printf 'x\n' > "$T/mono/scripts/tests/mongo-selftest.sh"; mkdir -p "$T/mono/services/catalog/scripts"; printf '#!/bin/bash\ndocker compose up -d\ncurl -u $CRED https://x\nSKIP_ALL=1\n' > "$T/mono/services/catalog/scripts/verify-standard.sh"; printf '#!/bin/bash\ndocker compose ps\nSKIP_ALL=1\n' > "$T/mono/scripts/cache-live.sh"; printf '#!/bin/bash\ndocker compose ps\n' > "$T/mono/scripts/root-tool.sh";
  a=$(bash "$CHECK" --root "$T/mono" 2>&1); if grep -q '^FAIL 0$' <<<"$a"; then echo "PASS assembled monorepo: foreign files in a shared scripts/ are green"; ok=$((ok+1)); else echo "FAIL assembled monorepo: $(head -n 3 <<<"$a")"; bad=$((bad+1)); fi
  mkdir -p "$T/mono2"; cp -R "$T/mono/." "$T/mono2/"; printf '#!/bin/bash\n' > "$T/mono2/scripts/cassandra-extra.sh"
  a=$(bash "$CHECK" --root "$T/mono2" 2>&1); if grep -q 'FAIL PIN: scripts/cassandra-extra.sh is not pinned' <<<"$a"; then echo "RED  PIN: an own-prefixed extra script in an assembled monorepo (foreign scripts/cache-live.sh stays green)"; ok=$((ok+1)); else echo "FAIL PIN: extra own script accepted in a monorepo: $(head -n 2 <<<"$a")"; bad=$((bad+1)); fi
  grep -q "FAIL PIN: scripts/cassandra-extra.sh is not pinned" <<<"$a" && echo "MUTATION-RED: own-prefixed extra script in monorepo"
  mkdir -p "$T/asm2"; cp -R "$T/asm/." "$T/asm2/"; printf '#!/bin/bash\n' > "$T/asm2/scripts/cassandra-extra.sh"
  a=$(bash "$CHECK" --root "$T/asm2" 2>&1); if grep -q 'FAIL PIN: scripts/cassandra-extra.sh is not pinned' <<<"$a"; then echo "RED  PIN: an own-prefixed extra script in an assembled single repo"; ok=$((ok+1)); else echo "FAIL PIN: extra own script accepted in a single repo: $(head -n 2 <<<"$a")"; bad=$((bad+1)); fi
  grep -q "FAIL PIN: scripts/cassandra-extra.sh is not pinned" <<<"$a" && echo "MUTATION-RED: own-prefixed extra script in assembled repo"
  a=$(bash "$CHECK" --manifest --root "$T/mono" 2>&1); if grep -q 'FAIL TREE: unexpected file scripts/monorepo_check.py' <<<"$a"; then echo "RED  TREE: in the module tree (--manifest) a foreign scripts/ file is still refused"; ok=$((ok+1)); else echo "FAIL TREE: foreign scripts/ file accepted under --manifest"; bad=$((bad+1)); fi
  grep -q "FAIL TREE: unexpected file scripts/monorepo_check.py" <<<"$a" && echo "MUTATION-RED: foreign scripts file in module tree"
fi
if [ -n "$LINT_PID" ]; then wait "$LINT_PID"; cat "$T/lint.out"; read -r lok lbad < "$T/lint.cnt" 2>/dev/null || { lok=0; lbad=1; echo "FAIL lint: the lint section did not finish"; }; ok=$((ok+lok)); bad=$((bad+lbad)); fi
echo "$ok ok, $bad failed"
[ "$bad" = 0 ]
