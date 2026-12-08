#!/usr/bin/env bash
# cassandra-selftest.sh - hermetic: drives scripts/cassandra-check.sh over a scratch copy of the real module, one or more mutations per
# rule (including every bypass a reviewer found in the earlier database modules: a quoted or schema-qualified name, a second spelling of
# a privilege, a duplicate yaml key, a key under the wrong section, flow-style ports, an unhardened extra service...). Each mutation is
# asserted APPLIED (the tree differs afterwards) and must turn exactly its rule RED WITH ITS MESSAGE; the unmutated control must be green.
# bash, python3 and coreutils only; no docker. Prints `N ok, M failed`; exit 1 on any failure.
# ONLY_RULE=RULE runs only that rule's mutations (scripts/tests/cassandra-neuter.sh uses it).
# shellcheck disable=SC2016,SC2034  # the mutation strings (and the variables they name) are single-quoted on purpose: they are eval-ed inside the scratch copy
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/cassandra-check.sh
if [ -f "$MOD/module.json" ]; then MF=(--manifest); echo "manifest cases: run"; else MF=(); echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ "${SELFTEST_ANNOUNCE_ONLY:-}" != 1 ] || exit 0
T=$(mktemp -d "${TMPDIR:-/tmp}/cassandra-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
# ONE read of the module (a bind mount can cost 0.7 s per full copy); every case copies from this scratch (tmpfs-speed) copy
PRIST=$T/pristine; mkdir -p "$PRIST"; cp -R "$MOD/." "$PRIST/"
sub() { local f=$1 old=$2 new=$3 s t; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  t=${s/"$old"/"$new"}; [ "$s" != "$t" ] || { echo "mutation changed nothing in $f" >&2; return 1; }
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
WITNESS=049c85d24f945468e28f4423d0831c06af3d247b9569f3f001d31b2d3103a48a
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
  while [ "$(jobs -rp | wc -l)" -ge 6 ]; do wait -n; done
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
OBS|has no exp_alerts value|add_case $AT ''
OBS|has no exp_alerts value|add_case $AT 'exp_alerts:'
OBS|has no exp_alerts value|add_case $AT 'exp_alerts: null'
OBS|has no exp_alerts value|add_case $AT 'exp_alerts: ~'
R:GREEN|a quiet case written exp_alerts: [ ]|sub $AT 'exp_alerts: []' 'exp_alerts: [ ]'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
R:GREEN|a quiet case with a trailing comment|sub $AT 'exp_alerts: []' 'exp_alerts: []  # quiet'; bash scripts/cassandra-check.sh --root . --repin >/dev/null
MUTATIONS
wait
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` (the same count the full run ends with) and stop before the batch checks run. N = the mutation
# cases read above + the fixed cases (control, witness, heap, entrypoint guard) + the git-tree pair + the two layout cases.
if [ "${SELFTEST_COUNT_ONLY:-}" = 1 ]; then
  fixed=23; if [ -z "${ONLY_RULE:-}" ]; then command -v git >/dev/null 2>&1 && fixed=$((fixed+2)); [ "${#MF[@]}" -gt 0 ] && fixed=$((fixed+5)); fi
  echo "would run: $((n + fixed)) ok"; exit 0
fi
t_cases=$SECONDS
man=0; [ "${#MF[@]}" -gt 0 ] && man=1
: > "$T/b1.lst"; : > "$T/b2.lst"; k=0
for jf in "$T"/job.*; do
  [ -e "$jf" ] || continue
  id=${jf##*/job.}; [ ! -e "$T/self.$id" ] || continue; k=$((k+1)); only=$(<"$jf"); [ "$only" != GREEN ] || only=
  printf '%s\t%s\t%s\n' "$T/m$id" "$man" "$only" >> "$T/b$((k%2+1)).lst"
done
for h in 1 2; do bash "$CHECK" --batch "$T/b$h.lst" > "$T/b$h.out" 2>&1 & done
wait
echo "timing: control+cases ${t_cases}s, batch checks $((SECONDS-t_cases))s" >&2
cat "$T/b1.out" "$T/b2.out" | awk -v T="$T" '/^### /{ if (f != "") close(f); id=$2; sub(/.*\/m/, "", id); f=T "/out." id; print $3 > (T "/rc." id); close(T "/rc." id); next } { if (f != "") print >> f }'
for jf in "$T"/job.*; do
  [ -e "$jf" ] || continue
  id=${jf##*/job.}; rule=$(<"$jf"); frag=$(<"$T/frag.$id"); rc=$(cat "$T/rc.$id" 2>/dev/null || echo missing); o=$(cat "$T/out.$id" 2>/dev/null || true)
  if [ "$rule" = GREEN ]; then
    if [ "$rc" = 0 ] && grep -q '^FAIL 0$' <<<"$o"; then echo "GREEN $frag (no repin, no check edit)"; ok=$((ok+1)); else echo "FAIL GREEN $frag: an ordinary change is red: $(grep -m2 '^FAIL' <<<"$o" | tr '\n' ' ')"; bad=$((bad+1)); fi
  elif [ "$rc" != 0 ] && [ "$rc" != missing ] && grep -qF -- "$frag" <<<"$(grep -F "FAIL $rule:" <<<"$o")"; then echo "RED  $rule: $frag"; ok=$((ok+1))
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
  mkdir -p "$T/asm2"; cp -R "$T/asm/." "$T/asm2/"; printf '#!/bin/bash\n' > "$T/asm2/scripts/cassandra-extra.sh"
  a=$(bash "$CHECK" --root "$T/asm2" 2>&1); if grep -q 'FAIL PIN: scripts/cassandra-extra.sh is not pinned' <<<"$a"; then echo "RED  PIN: an own-prefixed extra script in an assembled single repo"; ok=$((ok+1)); else echo "FAIL PIN: extra own script accepted in a single repo: $(head -n 2 <<<"$a")"; bad=$((bad+1)); fi
  a=$(bash "$CHECK" --manifest --root "$T/mono" 2>&1); if grep -q 'FAIL TREE: unexpected file scripts/monorepo_check.py' <<<"$a"; then echo "RED  TREE: in the module tree (--manifest) a foreign scripts/ file is still refused"; ok=$((ok+1)); else echo "FAIL TREE: foreign scripts/ file accepted under --manifest"; bad=$((bad+1)); fi
fi
echo "$ok ok, $bad failed"
[ "$bad" = 0 ]
