#!/usr/bin/env bash
# opensearch-selftest.sh - hermetic: drives scripts/opensearch-check.sh over scratch copies of the real module, one or more mutations per
# rule (including the bypasses a reviewer would try: a nested spelling of a setting, a duplicate key, a flow-style port, an unhardened extra
# service, a widened role, a leading wildcard query, a weakened settings table...). Each mutation is asserted APPLIED (the tree differs afterwards)
# and must turn exactly its rule RED; the unmutated control must be green. bash, python3 and coreutils only; no docker. Mutations run 4 at a time.
# Prints `N ok, M failed`; exit 1 on any failure.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/opensearch-check.sh
# manifest cases need module.json, which the assembler never ships: they run in the module tree and are skipped in an assembled repository
if [ -f "$MOD/module.json" ]; then MF=(--manifest); echo "manifest cases: run"; else MF=(); echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ "${SELFTEST_ANNOUNCE_ONLY:-}" = 1 ] && exit 0
T=$(mktemp -d "${TMPDIR:-/tmp}/os-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
export PYTHONDONTWRITEBYTECODE=1
# sub FILE OLD NEW: literal replace; refuses when OLD is absent (a vacuous mutation).
sub() { python3 -I - "$@" <<'PY'
import sys
f, old, new = sys.argv[1:4]
s = open(f).read()
new = new.replace("\\n", "\n")
if old not in s: sys.exit("mutation anchor not found in %s: %s" % (f, old))
open(f, "w").write(s.replace(old, new))
PY
}
mkdir -p "$T/pristine"; cp -R "$MOD/." "$T/pristine/"
OK=0; BAD=0
run_one() {  # run_one NAME RULE 'bash snippet run inside the copy'
  local n=$1 rule=$2 cmd=$3 d=$T/m/$1 out
  mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  ( cd "$d" && eval "$cmd" ) >"$T/m/$n.log" 2>&1 || { echo "BAD $n: mutation could not be applied: $(head -c 200 "$T/m/$n.log")"; return 1; }
  if diff -rq "$T/pristine" "$d" >/dev/null 2>&1; then echo "BAD $n: mutation changed nothing"; return 1; fi
  out=$(bash "$CHECK" --root "$d" "${MF[@]}" 2>&1); local rc=$?
  if [ "$rc" -ne 0 ] && grep -q "^FAIL $rule:" <<<"$out"; then echo "ok  $n -> $rule"; else echo "BAD $n: expected FAIL $rule (rc=$rc): $(head -c 160 <<<"$out")"; return 1; fi
}
mkdir -p "$T/m"
ctl=$(bash "$CHECK" --root "$T/pristine" "${MF[@]}" 2>&1); [ "$ctl" = "FAIL 0" ] && echo "ok  control is green" || echo "BAD control: $ctl"
MUTS=$(cat <<'LIST'
override|LISTING|printf 'services: {}\n' > opensearch/compose.override.yml
dotenv|LISTING|printf 'COMPOSE_FILE=x\n' > opensearch/.env
internal_users|LISTING|printf 'admin: {}\n' > opensearch/secrets/os_internal_users
manifest|MODULE-JSON|sub module.json '"language": "opensearch"' '"language": "mysql"'
pin_digest|IMAGE-PIN|sub opensearch/compose.yml 02358b2be62b268a404a54581184d027ac0dfa8f875be15fe4c4fa3f8884f464 0000000000000000000000000000000000000000000000000000000000000000
pin_latest|IMAGE-PIN|sub opensearch/image.lock 'opensearch.tag = 3.10.1' 'opensearch.tag = latest'
stale|STALE|sub opensearch/image.lock 'verified_utc = 2026-12-07' 'verified_utc = 2020-01-01'
env_password|SECRETS|sub opensearch/compose.yml '      DISABLE_INSTALL_DEMO_CONFIG: "true"' '      DISABLE_INSTALL_DEMO_CONFIG: "true"\n      OPENSEARCH_INITIAL_ADMIN_PASSWORD: "x"'
argv_password|SECRETS|sub opensearch/compose.observability.yml '      - --es.timeout=10s' '      - --es.timeout=10s\n      - --password=abc'
url_password|SECRETS|sub opensearch/compose.observability.yml '--es.uri=https://opensearch:9200' '--es.uri=https://u:p@opensearch:9200'
example_real|SECRETS|printf 'hunter2hunter2' > opensearch/secrets/os_app_ro_password.example
hash_argv|SECRETS|sub opensearch/bootstrap/hash-passwords.sh '-env OS_PW' '-p secretvalue'
curl_u|SECRETS|printf 'curl -%s admin:%s https://x\n' u admin >> opensearch/bootstrap/healthcheck.sh
privileged|COMPOSE|sub opensearch/compose.yml '    entrypoint: ["sh", "/bootstrap/secadmin.sh"]' '    entrypoint: ["sh", "/bootstrap/secadmin.sh"]\n    privileged: true'
hostnet|COMPOSE|sub opensearch/compose.yml '    entrypoint: ["sh", "/bootstrap/hash-passwords.sh"]' '    entrypoint: ["sh", "/bootstrap/hash-passwords.sh"]\n    network_mode: host'
port_all|COMPOSE|sub opensearch/compose.yml '"127.0.0.1:${OS_PORT:-}:9200"' '"${OS_PORT:-}:9200"'
port_flow|COMPOSE|sub opensearch/compose.yml '      - "127.0.0.1:${OS_PORT:-}:9200"' '      - { target: 9200, published: 9200 }'
heap|COMPOSE|sub opensearch/compose.yml '-Xmx512m' '-Xmx900m'
caps|COMPOSE|sub opensearch/compose.observability.yml 'cap_drop: [ALL]' 'cap_drop: [NET_RAW]'
rootuser|COMPOSE|sub opensearch/compose.yml 'user: "1000:1000"' 'user: "0:0"'
docker_sock|COMPOSE|sub opensearch/compose.yml '      - ./bootstrap:/bootstrap:ro' '      - ./bootstrap:/bootstrap:ro\n      - /var/run/docker.sock:/var/run/docker.sock'
extra_service|COMPOSE|sub opensearch/compose.observability.yml 'secrets: [os_ca, os_monitor_cert, os_monitor_key]' 'secrets: [os_ca, os_monitor_cert, os_monitor_key]\n  extra:\n    image: x'
skip_verify|COMPOSE|sub opensearch/compose.observability.yml '      - --es.timeout=10s' '      - --es.timeout=10s\n      - --es.ssl-skip-verify'
bare_compose|WRAPPER|printf 'docker compose up -d\n' >> opensearch/bootstrap/healthcheck.sh
wrapper_env|WRAPPER|sub opensearch/bootstrap/lib.sh '--env-file /dev/null' '--env-file .env'
sec_off|CONF|sub opensearch/conf/opensearch.yml 'plugins.security.disabled: false' 'plugins.security.disabled: true'
sec_off_nested|CONF|sub opensearch/conf/opensearch.yml 'plugins.security.disabled: false' 'plugins:\n  security:\n    disabled: true'
dup_key|CONF|printf 'action.destructive_requires_name: false\n' >> opensearch/conf/opensearch.yml
destructive|CONF|sub opensearch/conf/opensearch.yml 'action.destructive_requires_name: true' 'action.destructive_requires_name: false'
autocreate|CONF|sub opensearch/conf/opensearch.yml 'action.auto_create_index: "+.opendistro-*,+.opensearch-*,+.plugins-*,-*"' 'action.auto_create_index: true'
tls_off|CONF|sub opensearch/conf/opensearch.yml 'plugins.security.ssl.http.enabled: true' 'plugins.security.ssl.http.enabled: false'
demo_cert|CONF|sub opensearch/conf/opensearch.yml 'plugins.security.ssl.http.pemcert_filepath: /run/secrets/os_node_cert' 'plugins.security.ssl.http.pemcert_filepath: config/esnode.pem'
unknown_key|CONF|printf 'plugins.security.audit.type: debug\n' >> opensearch/conf/opensearch.yml
table_weak|CONF|sub opensearch/conf/settings.table 'plugins.security.disabled	false' 'plugins.security.disabled	true'
demo_installer|CONF|sub opensearch/compose.yml 'DISABLE_INSTALL_DEMO_CONFIG: "true"' 'DISABLE_INSTALL_DEMO_CONFIG: "false"'
anon|SECURITY|sub opensearch/bootstrap/security/config.yml 'anonymous_auth_enabled: false' 'anonymous_auth_enabled: true'
ro_write|SECURITY|sub opensearch/bootstrap/security/roles.yml '"indices:admin/validate/query*"' '"indices:admin/validate/query*", "indices:data/write/*"'
role_star|SECURITY|sub opensearch/bootstrap/security/roles.yml 'cluster_permissions: [cluster_monitor, "cluster:admin/snapshot/get"' 'cluster_permissions: ["*", "cluster:admin/snapshot/get"'
map_extra|SECURITY|sub opensearch/bootstrap/security/roles_mapping.yml 'app_ro: {users: [app_ro]}' 'app_ro: {users: [app_ro, app_rw]}'
admin_user|SECURITY|sub opensearch/bootstrap/security/roles_mapping.yml 'monitor: {users: [monitor]}' 'monitor: {users: [monitor, admin]}'
strict_off|SCHEMA|sub opensearch/schemas/app-orders.mappings.json '"dynamic": "strict"' '"dynamic": true'
fields_limit|SCHEMA|sub opensearch/schemas/app-orders.settings.json '"limit": 40' '"limit": 100000'
float_money|SCHEMA|sub opensearch/schemas/app-orders.mappings.json '"type": "long"' '"type": "double"'
no_retention|SCHEMA|sub opensearch/schemas/app-orders.ism.json '{ "delete": {} }' '{ "read_only": {} }'
oversharded|SCHEMA|sub opensearch/schemas/app-orders.settings.json '"number_of_shards": 1' '"number_of_shards": 50'
text_no_analyzer|SCHEMA|sub opensearch/schemas/app-orders.mappings.json '"analyzer": "app_text"' '"analyzer": "nope"'
window|SCHEMA|sub opensearch/schemas/app-orders.settings.json '"max_result_window": 1000' '"max_result_window": 1000000'
remove_index|MIGRATION|printf '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove_index":{"index":"app-orders-000001"}}]}}]}\n' > opensearch/migrations/0008_rm.json
create_settings|MIGRATION|printf '{"description":"x","ops":[{"method":"PUT","path":"/app-x-1","body":{"settings":{"number_of_replicas":0}}}]}\n' > opensearch/migrations/0008_s.json
replicas|SCHEMA|sub opensearch/schemas/app-orders.settings.json '"auto_expand_replicas": "0-1"' '"auto_expand_replicas": "0-0"'
gap|MIGRATION|mv opensearch/migrations/0003_orders_index_template.json opensearch/migrations/0009_orders_index_template.json
bad_op|MIGRATION|printf '{"description":"x","ops":[{"method":"PUT","path":"/_cluster/settings","body":{}}]}\n' > opensearch/migrations/0008_cluster_settings.json
ledger_op|MIGRATION|printf '{"description":"x","ops":[{"method":"PUT","path":"/app-os_migrations","body":{}},{"method":"POST","path":"/os_migrations/_delete_by_query","body":{}}]}\n' > opensearch/migrations/0008_ledger.json
no_lock|MIGRATION|sub opensearch/bootstrap/migrate.py '_create/_lock' '_doc/_lock'
no_guard|MIGRATION|sub opensearch/bootstrap/migrate.py 'max_docs' 'max_documents'
http_ok|MIGRATION|sub opensearch/bootstrap/osclient.py 'create_default_context(cafile' 'create_default_context(capath'
leading_wc|QUERY|printf '{"index":"app-orders","body":{"size":10,"query":{"wildcard":{"customer_email":{"value":"*example.com"}}}}}\n' > opensearch/queries/bad.json; cp opensearch/gates/expect/order_by_number.json opensearch/gates/expect/bad.json
type_mismatch|QUERY|sub opensearch/gates/expect/orders_by_customer_recent.json '"customer_id": "keyword"' '"customer_id": "text"'
no_negative|QUERY|rm opensearch/gates/negative/leading_wildcard.json opensearch/gates/negative/script_score.json opensearch/gates/negative/deep_from.json
gate_lost|QUERY|sub opensearch/gates/query_gate.py 'strict_dynamic_mapping_exception' 'something_else'
lint_size|QUERY|sub opensearch/gates/query_lint.py 'MAX_SIZE = 100' 'MAX_SIZE = 10000000'
orphan_metric|METRICS|printf 'elasticsearch_orphan_total   # nothing\n' >> opensearch/observability/required-metrics.txt
unknown_metric|METRICS|sub opensearch/observability/alerts/opensearch.rules.yml 'expr: elasticsearch_clusterinfo_up == 0' 'expr: elasticsearch_made_up == 0'
no_alert_test|ALERT-TEST|sub opensearch/observability/alerts/opensearch.rules.yml 'alert: OpenSearchDown' 'alert: OpenSearchDownX'
no_annotation|ALERT-TEST|sub opensearch/observability/alerts/opensearch.rules.yml '          summary: "OpenSearch is not reachable by its exporter"' '          sum: "x"'
runbook_anchor|RUNBOOK|sub opensearch/observability/RUNBOOK.md '## OpenSearchDown' '## OpenSearchDownn'
no_restore|BACKUP|sub opensearch/README.md 'rename_pattern' 'rename'
no_repo|BACKUP|sub opensearch/conf/opensearch.yml 'path.repo: ["/usr/share/opensearch/snapshots"]' 'path.repo: ["/tmp"]'
client_tls|CLIENT|sub opensearch/CLIENT.md 'VERIFY' 'skip'
LIST
)
N=0
while IFS='|' read -r name rule cmd; do
  [ -n "$name" ] || continue
  while [ "$(jobs -r | wc -l)" -ge 4 ]; do wait -n; done
  run_one "$name" "$rule" "$cmd" >"$T/m/$name.res" 2>&1 &
  N=$((N + 1))
done <<<"$MUTS"
wait
cat "$T"/m/*.res | sort
OK=$(cat "$T"/m/*.res | grep -c '^ok'); BAD=$(cat "$T"/m/*.res | grep -c '^BAD')
[ "$ctl" = "FAIL 0" ] && OK=$((OK + 1)) || BAD=$((BAD + 1))
echo "$OK ok, $BAD failed"
[ "$BAD" -eq 0 ]
