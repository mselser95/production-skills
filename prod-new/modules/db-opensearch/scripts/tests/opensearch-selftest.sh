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
utc_minus() { python3 -I -c 'import datetime,sys;print(datetime.datetime.now(datetime.timezone.utc).date()-datetime.timedelta(days=int(sys.argv[1])))' "$1"; }
# CLOCK: the suite must not expire with the real locks. Every case, the pristine control included, runs on a copy whose BOTH image.lock files carry
# verified_utc = LOCKDATE (UTC yesterday), whatever date the real locks hold: no case depends on today's date or on the real lock's literal, so a lock bump needs
# no edit here. The one case that reads the REAL locks is real_lock_fresh at the end: it goes red when a real lock is older than 365 days.
LOCKDATE=$(utc_minus 1)
for lk in opensearch/image.lock opensearch/observability/image.lock; do python3 -I - "$T/pristine/$lk" "$LOCKDATE" <<'PY' || { echo "BAD setup: $lk has no single verified_utc line"; exit 1; }
import re, sys
f, d = sys.argv[1:3]; s = open(f).read(); n, k = re.subn(r"(?m)^verified_utc = \d{4}-\d{2}-\d{2}$", "verified_utc = " + d, s)
if k != 1: sys.exit(1)
open(f, "w").write(n)
PY
done
OK=0; BAD=0
run_one() {  # run_one NAME RULE MESSAGE 'bash snippet run inside the copy'
  local n=$1 rule=$2 msg=$3 cmd=$4 d=$T/m/$1 out
  mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  ( cd "$d" && eval "$cmd" ) >"$T/m/$n.log" 2>&1 || { echo "BAD $n: mutation could not be applied: $(head -c 200 "$T/m/$n.log")"; return 1; }
  if diff -rq "$T/pristine" "$d" >/dev/null 2>&1; then echo "BAD $n: mutation changed nothing"; return 1; fi
  out=$(bash "$CHECK" --root "$d" "${MF[@]}" 2>&1); local rc=$?
  hit=$(grep -F -- "FAIL $rule:" <<<"$out")
  if [ "$rc" -ne 0 ] && [ -n "$hit" ] && grep -qF -- "$msg" <<<"$hit"; then echo "ok  $n -> $rule: $msg"; else echo "BAD $n: expected FAIL $rule containing [$msg] (rc=$rc): $(head -c 200 <<<"$out")"; return 1; fi
}
mkdir -p "$T/m"
MUTS=$(cat <<'LIST'
override|LISTING|unexpected file opensearch/compose.override.yml|printf 'services: {}\n' > opensearch/compose.override.yml
dotenv|LISTING|unexpected file opensearch/.env|printf 'COMPOSE_FILE=x\n' > opensearch/.env
internal_users|LISTING|unexpected file opensearch/secrets/os_internal_users|printf 'admin: {}\n' > opensearch/secrets/os_internal_users
manifest|MODULE-JSON|module.json is not the database/opensearch unit|sub module.json '"language": "opensearch"' '"language": "mysql"'
pin_digest|IMAGE-PIN|opensearch: image opensearchproject/opensearch:3.10.1@sha256|sub opensearch/compose.yml 02358b2be62b268a404a54581184d027ac0dfa8f875be15fe4c4fa3f8884f464 0000000000000000000000000000000000000000000000000000000000000000
pin_latest|IMAGE-PIN|image.lock: opensearch.tag is 'latest'|sub opensearch/image.lock 'opensearch.tag = 3.10.1' 'opensearch.tag = latest'
stale|STALE|image.lock verified_utc is |sub opensearch/image.lock "verified_utc = $LOCKDATE" 'verified_utc = 2020-01-01'
stale_edge_over|STALE|days old|sub opensearch/image.lock "verified_utc = $LOCKDATE" "verified_utc = $(utc_minus 366)"
env_password|SECRETS|opensearch: environment variable OPENSEARCH_INITIAL_ADMIN_PA|sub opensearch/compose.yml '      DISABLE_INSTALL_DEMO_CONFIG: "true"' '      DISABLE_INSTALL_DEMO_CONFIG: "true"\n      OPENSEARCH_INITIAL_ADMIN_PASSWORD: "x"'
argv_password|SECRETS|exporter: a credential-looking string in '--password=abc'|sub opensearch/compose.observability.yml '      - --es.timeout=10s' '      - --es.timeout=10s\n      - --password=abc'
url_password|SECRETS|exporter: a credential-looking string in '--es.uri=https://u|sub opensearch/compose.observability.yml '--es.uri=https://opensearch:9200' '--es.uri=https://u:p@opensearch:9200'
example_real|SECRETS|opensearch/secrets/os_app_ro_password.example is not a chang|printf 'hunter2hunter2' > opensearch/secrets/os_app_ro_password.example
hash_argv|SECRETS|hash-passwords.sh must hand the password to hash.sh through |sub opensearch/bootstrap/hash-passwords.sh '-env OS_PW' '-p secretvalue'
curl_u|SECRETS|opensearch/bootstrap/healthcheck.sh puts a credential on a c|printf 'curl -%s admin:%s https://x\n' u admin >> opensearch/bootstrap/healthcheck.sh
privileged|COMPOSE|securityadmin: key privileged is not allowed (privileged, ne|sub opensearch/compose.yml '    entrypoint: ["sh", "/bootstrap/secadmin.sh"]' '    entrypoint: ["sh", "/bootstrap/secadmin.sh"]\n    privileged: true'
hostnet|COMPOSE|hasher: key network_mode is not allowed (privileged, network|sub opensearch/compose.yml '    entrypoint: ["sh", "/bootstrap/hash-passwords.sh"]' '    entrypoint: ["sh", "/bootstrap/hash-passwords.sh"]\n    network_mode: host'
port_all|COMPOSE|opensearch: port '${OS_PORT:-}:9200' must bind 127.0.0.1 wit|sub opensearch/compose.yml '"127.0.0.1:${OS_PORT:-}:9200"' '"${OS_PORT:-}:9200"'
port_flow|COMPOSE|opensearch: published port without host_ip 127.0.0.1|sub opensearch/compose.yml '      - "127.0.0.1:${OS_PORT:-}:9200"' '      - { target: 9200, published: 9200 }'
heap|COMPOSE|opensearch: -Xms and -Xmx must both be set and equal|sub opensearch/compose.yml '-Xmx512m' '-Xmx900m'
caps|COMPOSE|exporter: cap_drop must be [ALL]|sub opensearch/compose.observability.yml 'cap_drop: [ALL]' 'cap_drop: [NET_RAW]'
rootuser|COMPOSE|opensearch: user must be a non-root uid|sub opensearch/compose.yml 'user: "1000:1000"' 'user: "0:0"'
docker_sock|COMPOSE|opensearch: mount '/var/run/docker.sock:/var/run/docker.sock|sub opensearch/compose.yml '      - ./bootstrap:/bootstrap:ro' '      - ./bootstrap:/bootstrap:ro\n      - /var/run/docker.sock:/var/run/docker.sock'
extra_service|COMPOSE|service extra is not in the allowlist|sub opensearch/compose.observability.yml 'secrets: [os_ca, os_monitor_cert, os_monitor_key]' 'secrets: [os_ca, os_monitor_cert, os_monitor_key]\n  extra:\n    image: x'
skip_verify|COMPOSE|exporter must use verified https|sub opensearch/compose.observability.yml '      - --es.timeout=10s' '      - --es.timeout=10s\n      - --es.ssl-skip-verify'
bare_compose|WRAPPER|opensearch/bootstrap/healthcheck.sh calls docker compose dir|printf 'docker compose up -d\n' >> opensearch/bootstrap/healthcheck.sh
own_compose|WRAPPER|scripts/opensearch-live.sh calls docker compose|printf 'docker compose up -d\n' >> scripts/opensearch-live.sh
own_cred|SECRETS|scripts/opensearch-live.sh puts a cred|printf 'curl -u $CRED https://x\n' >> scripts/opensearch-live.sh
unlisted|WRAPPER|scripts/new-tool.sh is placed by module.json|printf 'echo hi\n' > scripts/new-tool.sh
cred_inside|SECRETS|opensearch/bootstrap/healthcheck.sh puts a cred|printf 'curl -u $CRED https://x\n' >> opensearch/bootstrap/healthcheck.sh
wrapper_env|WRAPPER|lib.sh dc() lost '--env-file /dev/null'|sub opensearch/bootstrap/lib.sh '--env-file /dev/null' '--env-file .env'
sec_off|CONF|plugins.security.disabled is 'true', the table requires 'fal|sub opensearch/conf/opensearch.yml 'plugins.security.disabled: false' 'plugins.security.disabled: true'
sec_off_nested|CONF|plugins.security.disabled is 'true', the table requires 'fal|sub opensearch/conf/opensearch.yml 'plugins.security.disabled: false' 'plugins:\n  security:\n    disabled: true'
dup_key|CONF|opensearch/conf/opensearch.yml: duplicate key action.destruc|printf 'action.destructive_requires_name: false\n' >> opensearch/conf/opensearch.yml
destructive|CONF|action.destructive_requires_name is 'false', the table requi|sub opensearch/conf/opensearch.yml 'action.destructive_requires_name: true' 'action.destructive_requires_name: false'
autocreate|CONF|action.auto_create_index is 'true', the table requires '+.op|sub opensearch/conf/opensearch.yml 'action.auto_create_index: "+.opendistro-*,+.opensearch-*,+.plugins-*,-*"' 'action.auto_create_index: true'
tls_off|CONF|plugins.security.ssl.http.enabled is 'false', the table requ|sub opensearch/conf/opensearch.yml 'plugins.security.ssl.http.enabled: true' 'plugins.security.ssl.http.enabled: false'
demo_cert|CONF|plugins.security.ssl.http.pemcert_filepath must point under |sub opensearch/conf/opensearch.yml 'plugins.security.ssl.http.pemcert_filepath: /run/secrets/os_node_cert' 'plugins.security.ssl.http.pemcert_filepath: config/esnode.pem'
unknown_key|CONF|setting plugins.security.audit.type is not in the allowlist|printf 'plugins.security.audit.type: debug\n' >> opensearch/conf/opensearch.yml
table_weak|CONF|settings.table does not match its pinned checksum (a row was|sub opensearch/conf/settings.table 'plugins.security.disabled	false' 'plugins.security.disabled	true'
qt_soft_value|CONF|search.default_search_timeout is '-1', the table requires '30s'|sub opensearch/conf/opensearch.yml 'search.default_search_timeout: 30s' 'search.default_search_timeout: -1'
qt_soft_removed|CONF|required setting search.default_search_timeout is absent|sub opensearch/conf/opensearch.yml 'search.default_search_timeout: 30s' ''
qt_soft_commented|CONF|required setting search.default_search_timeout is absent|sub opensearch/conf/opensearch.yml 'search.default_search_timeout: 30s' '# search.default_search_timeout: 30s'
qt_hard_value|CONF|search.cancel_after_time_interval is '1h', the table requires '60s'|sub opensearch/conf/opensearch.yml 'search.cancel_after_time_interval: 60s' 'search.cancel_after_time_interval: 1h'
qt_hard_removed|CONF|required setting search.cancel_after_time_interval is absent|sub opensearch/conf/opensearch.yml 'search.cancel_after_time_interval: 60s' ''
qt_hard_nested|CONF|search.cancel_after_time_interval is '1h', the table requires '60s'|sub opensearch/conf/opensearch.yml 'search.cancel_after_time_interval: 60s' 'search:\n  cancel_after_time_interval: 1h'
qt_table_row_dropped|CONF|settings.table does not match its pinned checksum (a row was|grep -v '^search.cancel_after_time_interval' opensearch/conf/settings.table > t.tmp; mv t.tmp opensearch/conf/settings.table
qt_drill_unbounded|QUERY|the _search call's path lacks cancel_after_time_interval=5m|sub opensearch/gates/restore_drill.py 'cancel_after_time_interval=5m' 'x=1'
qt_drill_body_timeout|QUERY|must have "timeout": "5m"|sub opensearch/gates/restore_drill.py '"timeout": "5m"' '"x": "5m"'
qt_drill_partial_ok|QUERY|no `if <response>.get("timed_out")|sub opensearch/gates/restore_drill.py 'if r.get("timed_out"):' 'if r.get("x"):'
qt_drill_if_false|QUERY|no `if <response>.get("timed_out")|sub opensearch/gates/restore_drill.py 'if r.get("timed_out"):' 'if False:'
qt_drill_dead_constant|QUERY|the _search call's path lacks cancel_after_time_interval=5m|sub opensearch/gates/restore_drill.py 'cancel_after_time_interval=5m' 'x=1'; sub opensearch/gates/restore_drill.py '"timeout": "5m"' '"x": "5m"'; sub opensearch/gates/restore_drill.py 'if r.get("timed_out"):' 'if False:'; printf 'DEAD = {"timeout": "5m", "q": "cancel_after_time_interval=5m", "k": "timed_out"}\n' >> opensearch/gates/restore_drill.py
qt_drill_bound_on_other_call|QUERY|the _search call's path lacks cancel_after_time_interval=5m|sub opensearch/gates/restore_drill.py '/_search?cancel_after_time_interval=5m" % index, body)' '/_search" % index, body)\n        c.call("GET", "/x?cancel_after_time_interval=5m")'
qt_drill_body_dict_not_passed|QUERY|must have "timeout": "5m"|sub opensearch/gates/restore_drill.py 'track_total_hits": False, "timeout": "5m"}' 'track_total_hits": False}\n        other = {"timeout": "5m"}'
qt_drill_short_socket|QUERY|Client(...) must be built with timeout >= 330|sub opensearch/gates/restore_drill.py 'timeout=330' 'timeout=30'
qt_drill_two_arg_search|QUERY|found 2 _search call(s)|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'c.call("POST", "/x/_search")\n        s, r = c.call("POST",'
qt_drill_alias_call|QUERY|is used other than as a direct call|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'f = c.call\n        s, r = c.call("POST",'
qt_drill_getattr_call|QUERY|hides the search call from the check|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'getattr(c, "call")("POST", "/x/_search", {})\n        s, r = c.call("POST",'
qt_drill_starred_call|QUERY|starred or missing positional arguments|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'c.call(*["POST", "/x/_search"])\n        s, r = c.call("POST",'
qt_drill_no_shard_check|QUERY|get("_shards")|sub opensearch/gates/restore_drill.py 'if (r.get("_shards") or {}).get("failed"):' 'if False:'
qt_drill_shard_decoy_tuple|QUERY|get("_shards")|sub opensearch/gates/restore_drill.py 'if (r.get("_shards") or {}).get("failed"):' 'if r and ("_shards", "failed"):'
qt_drill_shard_decoy_unused_const|QUERY|get("_shards")|sub opensearch/gates/restore_drill.py 'if (r.get("_shards") or {}).get("failed"):' '_decoy = (r.get("_shards") or {}).get("failed")\n        if False:'
qt_drill_shard_wrong_response|QUERY|get("_shards")|sub opensearch/gates/restore_drill.py 'if (r.get("_shards") or {}).get("failed"):' 'if ({}.get("_shards") or {}).get("failed"):'
mig_lock_in_comment|MIGRATION|migrate.py lost '_create/_lock'|sub opensearch/bootstrap/migrate.py '_create/_lock' '_doc/_lock'; sub opensearch/bootstrap/migrate.py 'import argparse' '# _create/_lock\nimport argparse'
gate_lost_in_comment|QUERY|query_gate.py lost 'strict_dynamic_mapping_exception'|sub opensearch/gates/query_gate.py 'strict_dynamic_mapping_exception' 'something_else'; sub opensearch/gates/query_gate.py 'import argparse' '# strict_dynamic_mapping_exception\nimport argparse'
mig_lock_in_docstring|MIGRATION|migrate.py lost '_create/_lock'|sub opensearch/bootstrap/migrate.py '_create/_lock' '_doc/_lock'; sub opensearch/bootstrap/migrate.py 'import argparse' 'import argparse\ndef _decoy():\n    """_create/_lock"""\n'
gate_lost_in_docstring|QUERY|query_gate.py lost 'strict_dynamic_mapping_exception'|sub opensearch/gates/query_gate.py 'strict_dynamic_mapping_exception' 'something_else'; sub opensearch/gates/query_gate.py 'import argparse' 'import argparse\ndef _decoy():\n    """strict_dynamic_mapping_exception"""\n'
qt_drill_second_search_concat|QUERY|found 2 _search call(s)|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'c.call("POST", "/" + index + "/_search", {})\n        s, r = c.call("POST",'
qt_drill_second_search_fstring|QUERY|found 2 _search call(s)|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'c.call("POST", f"/{index}/_search", {})\n        s, r = c.call("POST",'
qt_drill_body_rekeyed|QUERY|keys may not be changed after the literal|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'body["timeout"] = "1ms"\n        s, r = c.call("POST",'
qt_drill_body_rebound|QUERY|must be ONE dict literal|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'body = dict(size=100)\n        s, r = c.call("POST",'
qt_drill_body_method|QUERY|a method call on the body|sub opensearch/gates/restore_drill.py 's, r = c.call("POST",' 'body.update(timeout="1ms")\n        s, r = c.call("POST",'
qt_drill_if_in_dead_function|QUERY|among the direct statements after the _search call|sub opensearch/gates/restore_drill.py 'if r.get("timed_out"):' 'def _never():\n            if r.get("timed_out"):\n                raise SystemExit("x")\n        if False:'
qt_drill_unused_client|QUERY|Client(...) must be built with timeout >= 330|sub opensearch/gates/restore_drill.py 'c = Client(a.url, a.ca, a.user, a.password_file, timeout=330)' '_u = Client(a.url, a.ca, a.user, a.password_file, timeout=330)\n    import osclient\n    c = osclient.Client(a.url, a.ca, a.user, a.password_file)'
qt_drill_client_built_elsewhere|QUERY|must be one Client(..., timeout >= 330)|sub opensearch/gates/restore_drill.py 'c = Client(a.url, a.ca, a.user, a.password_file, timeout=330)' '_u = Client(a.url, a.ca, a.user, a.password_file, timeout=330)\n    c = dict(url=a.url)'
demo_installer|CONF|the demo installer must be disabled (DISABLE_INSTALL_DEMO_CO|sub opensearch/compose.yml 'DISABLE_INSTALL_DEMO_CONFIG: "true"' 'DISABLE_INSTALL_DEMO_CONFIG: "false"'
anon|SECURITY|config.yml: anonymous_auth_enabled must be false|sub opensearch/bootstrap/security/config.yml 'anonymous_auth_enabled: false' 'anonymous_auth_enabled: true'
ro_write|SECURITY|role app_ro differs from the allowlist (least privilege cont|sub opensearch/bootstrap/security/roles.yml '"indices:admin/validate/query*"' '"indices:admin/validate/query*", "indices:data/write/*"'
role_star|SECURITY|role monitor differs from the allowlist (least privilege con|sub opensearch/bootstrap/security/roles.yml 'cluster_permissions: [cluster_monitor, "cluster:admin/snapshot/get"' 'cluster_permissions: ["*", "cluster:admin/snapshot/get"'
map_extra|SECURITY|role mapping app_ro must map exactly the user app_ro (no bac|sub opensearch/bootstrap/security/roles_mapping.yml 'app_ro: {users: [app_ro]}' 'app_ro: {users: [app_ro, app_rw]}'
admin_user|SECURITY|role mapping monitor must map exactly the user monitor (no b|sub opensearch/bootstrap/security/roles_mapping.yml 'monitor: {users: [monitor]}' 'monitor: {users: [monitor, admin]}'
strict_off|SCHEMA|mappings: dynamic must be strict|sub opensearch/schemas/app-orders.mappings.json '"dynamic": "strict"' '"dynamic": true'
fields_limit|SCHEMA|mapping.total_fields.limit must be set and <= 1000|sub opensearch/schemas/app-orders.settings.json '"limit": 40' '"limit": 100000'
float_money|SCHEMA|mappings.total_cents is double (money and quantities are int|sub opensearch/schemas/app-orders.mappings.json '"type": "long"' '"type": "double"'
no_retention|SCHEMA|ISM has no delete (retention) state|sub opensearch/schemas/app-orders.ism.json '{ "delete": {} }' '{ "read_only": {} }'
oversharded|SCHEMA|number_of_shards must be exactly 1 and auto_expand_replicas |sub opensearch/schemas/app-orders.settings.json '"number_of_shards": 1' '"number_of_shards": 50'
text_no_analyzer|SCHEMA|mappings.notes is text without a defined analyzer|sub opensearch/schemas/app-orders.mappings.json '"analyzer": "app_text"' '"analyzer": "nope"'
window|SCHEMA|max_result_window must be <= 10000 (deep from+size)|sub opensearch/schemas/app-orders.settings.json '"max_result_window": 1000' '"max_result_window": 1000000'
remove_index|MIGRATION|migrations/0008_rm.json: aliases: only add / remove actions |printf '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove_index":{"index":"app-orders-000001"}}]}}]}\n' > opensearch/migrations/0008_rm.json
create_settings|MIGRATION|migrations/0008_s.json: create_index: an index create may ca|printf '{"description":"x","ops":[{"method":"PUT","path":"/app-x-1","body":{"settings":{"number_of_replicas":0}}}]}\n' > opensearch/migrations/0008_s.json
replicas|SCHEMA|number_of_shards must be exactly 1 and auto_expand_replicas |sub opensearch/schemas/app-orders.settings.json '"auto_expand_replicas": "0-1"' '"auto_expand_replicas": "0-0"'
mig_close|MIGRATION|migrations/0008_x.json: POST /app-orders-000001/_close is no|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/app-orders-000001/_close"}]}' > opensearch/migrations/0008_x.json
mig_delete_by_query|MIGRATION|migrations/0008_x.json: POST /app-orders-000001/_delete_by_q|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/app-orders-000001/_delete_by_query","body":{}}]}' > opensearch/migrations/0008_x.json
mig_update_by_query|MIGRATION|migrations/0008_x.json: POST /app-orders-000001/_update_by_q|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/app-orders-000001/_update_by_query","body":{}}]}' > opensearch/migrations/0008_x.json
mig_forcemerge|MIGRATION|migrations/0008_x.json: POST /app-orders-000001/_forcemerge |printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/app-orders-000001/_forcemerge"}]}' > opensearch/migrations/0008_x.json
mig_snapshot_delete|MIGRATION|migrations/0008_x.json: DELETE /_snapshot/fs-local/s1 is not|printf '%s\n' '{"description":"x","ops":[{"method":"DELETE","path":"/_snapshot/fs-local/s1"}]}' > opensearch/migrations/0008_x.json
mig_security_api|MIGRATION|migrations/0008_x.json: PUT /_plugins/_security/api/roles/x |printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_security/api/roles/x","body":{}}]}' > opensearch/migrations/0008_x.json
mig_cluster_settings|MIGRATION|migrations/0008_x.json: PUT /_cluster/settings is not an all|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_cluster/settings","body":{"persistent":{}}}]}' > opensearch/migrations/0008_x.json
mig_reindex_remote|MIGRATION|migrations/0008_x.json: reindex: only {source: {index}, dest|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_reindex","body":{"source":{"index":"app-a-1","remote":{"host":"http://x:9200"}},"dest":{"index":"app-b-1"}}}]}' > opensearch/migrations/0008_x.json
mig_reindex_query|MIGRATION|migrations/0008_x.json: reindex: only {source: {index}, dest|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_reindex","body":{"source":{"index":"app-a-1","query":{"match_all":{}}},"dest":{"index":"app-b-1"}}}]}' > opensearch/migrations/0008_x.json
mig_percent|MIGRATION|path '/app-%6Frders-000009': percent-encoding, query strings|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-%6Frders-000009","body":{}}]}' > opensearch/migrations/0008_x.json
mig_double_slash|MIGRATION|path '//app-x-1': percent-encoding, query strings, double or|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"//app-x-1","body":{}}]}' > opensearch/migrations/0008_x.json
mig_trailing_slash|MIGRATION|path '/app-x-1/': percent-encoding, query strings, double or|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-x-1/","body":{}}]}' > opensearch/migrations/0008_x.json
mig_lower_method|MIGRATION|migrations/0008_x.json: method 'put' must be an exact upper-|printf '%s\n' '{"description":"x","ops":[{"method":"put","path":"/app-x-1","body":{}}]}' > opensearch/migrations/0008_x.json
mig_comma_names|MIGRATION|path '/app-a,app-b/_settings': percent-encoding, query strin|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-a,app-b/_settings","body":{"index.refresh_interval":"5s"}}]}' > opensearch/migrations/0008_x.json
mig_wildcard_name|MIGRATION|path '/app-*/_settings': percent-encoding, query strings, do|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-*/_settings","body":{"index.refresh_interval":"5s"}}]}' > opensearch/migrations/0008_x.json
mig_all|MIGRATION|path '/_all/_settings': percent-encoding, query strings, dou|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_all/_settings","body":{"index.refresh_interval":"5s"}}]}' > opensearch/migrations/0008_x.json
mig_dot_segment|MIGRATION|path '/app-x-1/../_cluster/settings': percent-encoding, quer|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-x-1/../_cluster/settings","body":{}}]}' > opensearch/migrations/0008_x.json
mig_query_string|MIGRATION|path '/app-x-1?wait_for_active_shards=0': percent-encoding, |printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-x-1?wait_for_active_shards=0","body":{}}]}' > opensearch/migrations/0008_x.json
mig_mapping_dynamic|MIGRATION|migrations/0008_x.json: add_mapping: only {properties: {...}|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000001/_mapping","body":{"properties":{"f":{"type":"keyword"}},"dynamic":true}}]}' > opensearch/migrations/0008_x.json
mig_untyped_field|MIGRATION|migrations/0008_x.json: add_mapping: field f needs an explic|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000001/_mapping","body":{"properties":{"f":{}}}}]}' > opensearch/migrations/0008_x.json
mig_settings_key|MIGRATION|migrations/0008_x.json: update_settings: setting key(s) ['in|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000001/_settings","body":{"index":{"blocks":{"write":false}}}}]}' > opensearch/migrations/0008_x.json
mig_remove_index|MIGRATION|migrations/0008_x.json: aliases: only add / remove actions (|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove_index":{"index":"app-orders-000001"}}]}}]}' > opensearch/migrations/0008_x.json
mig_alias_wildcard_remove|MIGRATION|migrations/0008_x.json: aliases: index must be an app-* name|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove":{"index":"app-*","alias":"app-orders-x"}}]}}]}' > opensearch/migrations/0008_x.json
mig_repo_type|MIGRATION|migrations/0008_x.json: snapshot_repo: only an fs repository|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_snapshot/r","body":{"type":"url","settings":{"url":"http://x"}}}]}' > opensearch/migrations/0008_x.json
mig_template_foreign|MIGRATION|migrations/0008_x.json: index_template: template name t is not one of the pinned |printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_index_template/t","body":{"index_patterns":["*"],"template":{}}}]}' > opensearch/migrations/0008_x.json
mig_delete_noguard|MIGRATION|migrations/0008_x.json: DELETE needs destructive:true and gu|printf '%s\n' '{"description":"x","ops":[{"method":"DELETE","path":"/app-orders-000001"}]}' > opensearch/migrations/0008_x.json
mig_delete_wild|MIGRATION|path '/app-*': percent-encoding, query strings, double or tr|printf '%s\n' '{"description":"x","ops":[{"method":"DELETE","path":"/app-*"}]}' > opensearch/migrations/0008_x.json
b1_command|COMPOSE|opensearch: command ['opensearch', '-Eplugins.security.disabled=true'] is not the pinned value None|sub opensearch/compose.yml '    environment:' '    command: ["opensearch","-Eplugins.security.disabled=true"]\n    environment:'
b1_entrypoint|COMPOSE|hasher: entrypoint|sub opensearch/compose.yml 'sh", "/bootstrap/hash-passwords.sh' 'sh", "-c", "id'
b1_healthcheck|COMPOSE|opensearch: healthcheck test differs|sub opensearch/compose.yml '/bootstrap/healthcheck.sh' '/bootstrap/healthcheck.sh", "--insecure'
b2_roles_enabled|CONF|plugins.security.restapi.roles_enabled|sub opensearch/conf/opensearch.yml 'plugins.security.restapi.roles_enabled: []' 'plugins.security.restapi.roles_enabled: ["all_access"]'
b2_xff|SECURITY|config.yml differs from the pinned|sub opensearch/bootstrap/security/config.yml 'xff: {enabled: false}' 'xff: {enabled: true, internalProxies: ".*"}'
w2_javaopts|COMPOSE|OPENSEARCH_JAVA_OPTS=|sub opensearch/compose.yml 'OPENSEARCH_JAVA_OPTS: "-Xms512m -Xmx512m"' 'OPENSEARCH_JAVA_OPTS: "-Xms512m -Xmx512m -Dx=1"'
b3_snapshot_role|SECURITY|role snapshot differs from the allowlist|sub opensearch/bootstrap/security/roles.yml '"indices:data/read/*", "indices:monitor/*"]' '"indices:*"]'
b4_alias_remove|MIGRATION|removes alias app-orders-read from app-orders-000001|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove":{"index":"app-orders-000001","alias":"app-orders-read"}}]}}]}' > opensearch/migrations/0008_x.json
b4_write_away|MIGRATION|moves is_write_index away from app-orders-000001|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"add":{"index":"app-orders-000001","alias":"app-orders","is_write_index":false}}]}}]}' > opensearch/migrations/0008_x.json
b5_shadow_pattern|MIGRATION|index_patterns must be exactly|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_index_template/app-orders","body":{"index_patterns":["app-*"],"priority":100,"composed_of":["app-orders-settings"],"template":{"settings":{"index":{"number_of_shards":1}},"mappings":{"dynamic":"strict","properties":{"order_no":{"type":"keyword"}}}}}}]}' > opensearch/migrations/0008_x.json
b5_priority|MIGRATION|index_patterns must be exactly|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_index_template/app-orders","body":{"index_patterns":["app-orders-*"],"priority":500,"composed_of":["app-orders-settings"],"template":{"settings":{"index":{"number_of_shards":1}},"mappings":{"dynamic":"strict","properties":{"order_no":{"type":"keyword"}}}}}}]}' > opensearch/migrations/0008_x.json
b5_blocks|MIGRATION|setting index.blocks.read_only is not allowlisted|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-settings","body":{"template":{"settings":{"index":{"blocks":{"read_only":true}}}}}}]}' > opensearch/migrations/0008_x.json
b5_shards|MIGRATION|setting index.number_of_shards=9 is outside the pinned values|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-settings","body":{"template":{"settings":{"index":{"number_of_shards":9}}}}}]}' > opensearch/migrations/0008_x.json
b5_dyn_nested|MIGRATION|mappings.items must be dynamic strict at every object level|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"items":{"type":"object","properties":{"a":{"type":"keyword"}}}}}}}}]}' > opensearch/migrations/0008_x.json
b5_dyn_templates|MIGRATION|carries keys outside dynamic/properties/_meta|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","dynamic_templates":[],"properties":{"a":{"type":"keyword"}}}}}}]}' > opensearch/migrations/0008_x.json
b5_dropfield|MIGRATION|drops field order_no but the file is not destructive:true|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"x":{"type":"keyword"}}}}}}]}' > opensearch/migrations/0008_x.json
b5_retype|MIGRATION|retypes field customer_id but the file is not destructive:true|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"order_no":{"type":"keyword"},"customer_id":{"type":"text","analyzer":"standard"}}}}}}]}' > opensearch/migrations/0008_x.json
b6_ism_close|MIGRATION|action ['close'] is not allowed|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":[{"name":"hot","actions":[{"close":{}}],"transitions":[]}]}}}]}' > opensearch/migrations/0008_x.json
b6_ism_renamed_delete|MIGRATION|a delete action is reachable after 0s, under the pinned minimum retention|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":[{"name":"hot","actions":[],"transitions":[{"state_name":"reaper"}]},{"name":"reaper","actions":[{"delete":{}}],"transitions":[]}]}}}]}' > opensearch/migrations/0008_x.json
b6_ism_pattern|MIGRATION|ism_template must be exactly|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":[{"name":"hot","actions":[],"transitions":[]}],"ism_template":[{"index_patterns":["*"],"priority":100}]}}}]}' > opensearch/migrations/0008_x.json
w1_guard_other|MIGRATION|a guard names the object it protects|printf '%s\n' '{"description":"x","destructive":true,"guard":{"index":"app-other","max_docs":1},"ops":[{"method":"DELETE","path":"/app-orders-000001"}]}' > opensearch/migrations/0008_x.json
w3_auth_header|SECRETS|a credential-looking string in|sub opensearch/compose.yml '/bootstrap/healthcheck.sh' '/bootstrap/healthcheck.sh\", \"-H\", \"Authorization: x'
c2_refresh_off|MIGRATION|index.refresh_interval='-1' is outside the pinned values|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000001/_settings","body":{"index":{"refresh_interval":"-1"}}}]}' > opensearch/migrations/0008_x.json
c2_refresh_ok_value|MIGRATION|index.refresh_interval='9m' is outside the pinned values|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000001/_settings","body":{"index":{"refresh_interval":"9m"}}}]}' > opensearch/migrations/0008_x.json
c2_replicas_big|MIGRATION|index.number_of_replicas=9 is outside the pinned values|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000001/_settings","body":{"index":{"number_of_replicas":9}}}]}' > opensearch/migrations/0008_x.json
w1_ism_add_other|MIGRATION|may only be attached to indices matching|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_plugins/_ism/add/app-payments-000001","body":{"policy_id":"app-orders-lifecycle"}}]}' > opensearch/migrations/0008_x.json
w1_ism_add_policy|MIGRATION|may only be attached to indices matching|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_plugins/_ism/add/app-orders-000001","body":{"policy_id":"other"}}]}' > opensearch/migrations/0008_x.json
w2_flat_object|MIGRATION|field blob has type 'flat_object' outside the pinned types|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"blob":{"type":"flat_object"}}}}}}]}' > opensearch/migrations/0008_x.json
w2_nested|MIGRATION|field items has type 'nested' outside the pinned types|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"items":{"type":"nested","properties":{"a":{"type":"keyword"}}}}}}}}]}' > opensearch/migrations/0008_x.json
w2_enabled_false|MIGRATION|carries keys ['enabled'] outside the pinned field keys|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"o":{"type":"object","enabled":false}}}}}}]}' > opensearch/migrations/0008_x.json
w2_join|MIGRATION|field j has type 'join' outside the pinned types|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"j":{"type":"join","relations":{"a":"b"}}}}}}}]}' > opensearch/migrations/0008_x.json
w3_template_alias|MIGRATION|alias app-payments must match the pinned family|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_index_template/app-orders","body":{"index_patterns":["app-orders-*"],"priority":100,"composed_of":["app-orders-settings"],"template":{"aliases":{"app-payments":{}}}}}]}' > opensearch/migrations/0008_x.json
w3_alias_action|MIGRATION|add/remove take index, alias (the pinned family|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"add":{"index":"app-orders-000001","alias":"app-payments"}}]}}]}' > opensearch/migrations/0008_x.json
w4_ism_template_dict|MIGRATION|malformed migration|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":[{"name":"hot","actions":[],"transitions":[]}],"ism_template":{"index_patterns":["app-orders-*"],"priority":100}}}}]}' > opensearch/migrations/0008_x.json
w4_states_str|MIGRATION|malformed migration|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":"hot"}}}]}' > opensearch/migrations/0008_x.json
w4_state_list|MIGRATION|malformed migration|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":["hot"]}}}]}' > opensearch/migrations/0008_x.json
w4_actions_dict|MIGRATION|is not allowed|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":[{"name":"hot","actions":{"delete":{}},"transitions":[]}]}}}]}' > opensearch/migrations/0008_x.json
w4_transitions_int|MIGRATION|malformed migration|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":[{"name":"hot","actions":[],"transitions":5}]}}}]}' > opensearch/migrations/0008_x.json
w4_policy_list|MIGRATION|malformed migration|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":[]}}]}' > opensearch/migrations/0008_x.json
w4_template_list|MIGRATION|template may carry settings, mappings|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-settings","body":{"template":[]}}]}' > opensearch/migrations/0008_x.json
w4_settings_str|MIGRATION|malformed migration|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-settings","body":{"template":{"settings":"x"}}}]}' > opensearch/migrations/0008_x.json
w4_props_list|MIGRATION|malformed migration|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":[1]}}}}]}' > opensearch/migrations/0008_x.json
w4_aliases_dict_val|MIGRATION|alias app-orders must match the pinned family|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000002","body":{"aliases":{"app-orders":5}}}]}' > opensearch/migrations/0008_x.json
w4_actions_str|MIGRATION|actions must be a list|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":"x"}}]}' > opensearch/migrations/0008_x.json
w4_ops_str|MIGRATION|not a migration file|printf '%s\n' '{"description":"x","ops":"x"}' > opensearch/migrations/0008_x.json
w5_dup_keys|MIGRATION|duplicate JSON key(s) ['index']|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000001/_settings","body":{"index":{"refresh_interval":"5s"},"index":{"refresh_interval":"-1"}}}]}' > opensearch/migrations/0008_x.json
w6_steal_write|MIGRATION|steals the write alias app-orders from app-orders-000001|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000002","body":{"aliases":{"app-orders":{"is_write_index":true}}}}]}' > opensearch/migrations/0008_x.json
w6_wild_write|MIGRATION|is_write_index true on a wildcard index is ambiguous|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"add":{"index":"app-orders-*","alias":"app-orders","is_write_index":true}}]}}]}' > opensearch/migrations/0008_x.json
w6_two_write|MIGRATION|two actions make the same alias write index|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"add":{"index":"app-orders-000002","alias":"app-orders","is_write_index":true}},{"add":{"index":"app-orders-000003","alias":"app-orders","is_write_index":true}}]}}]}' > opensearch/migrations/0008_x.json
w7_tmpfs_security|COMPOSE|is not the pinned list|sub opensearch/compose.yml '"/tmp", "/usr/share/opensearch/.cache' '"/tmp", "/usr/share/opensearch/config/opensearch-security", "/usr/share/opensearch/.cache'
w7_keystore_mode|COMPOSE|long-syntax secret 'os_keystore' not allowed|sub opensearch/compose.yml 'mode: 0444' 'mode: 0777'
b3_mem_limit|COMPOSE|mem_limit '1g' differs from the pinned settings.table row|sub opensearch/compose.yml 'mem_limit: 1536m' 'mem_limit: 1g'
b3_heap_third|COMPOSE|heap must be <= a third of mem_limit|sub opensearch/compose.yml 'mem_limit: 1536m' 'mem_limit: 1g'
limits_pin|MIGRATION|conf/migration-limits.json does not match its pinned checksum|sub opensearch/conf/migration-limits.json '"priority": 100' '"priority": 101'
b1_ism_perm|SECURITY|role migrator differs from the allowlist|sub opensearch/bootstrap/security/roles.yml 'allowed_actions: ["indices:admin/opensearch/ism/managedindex"]' 'allowed_actions: ["indices:data/read/*"]'
i1_alias_foreign_index|MIGRATION|index 'app-payments-000001' is outside the pinned index patterns|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"add":{"index":"app-payments-000001","alias":"app-orders-read"}}]}}]}' > opensearch/migrations/0008_x.json
i1_alias_remove_foreign|MIGRATION|index 'app-payments-000001' is outside the pinned index patterns|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove":{"index":"app-payments-000001","alias":"app-orders-read"}}]}}]}' > opensearch/migrations/0008_x.json
i1_reindex_foreign_src|MIGRATION|reindex source 'app-payments-000001' and dest 'app-orders-copy' must both match|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_reindex","body":{"source":{"index":"app-payments-000001"},"dest":{"index":"app-orders-copy"}}}]}' > opensearch/migrations/0008_x.json
i1_reindex_foreign_dest|MIGRATION|reindex source 'app-orders-000001' and dest 'app-payments-copy' must both match|printf '%s\n' '{"description":"x","ops":[{"method":"POST","path":"/_reindex","body":{"source":{"index":"app-orders-000001"},"dest":{"index":"app-payments-copy"}}}]}' > opensearch/migrations/0008_x.json
i1_create_foreign_alias|MIGRATION|an index carrying aliases must match the pinned index patterns|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-payments-000009","body":{"aliases":{"app-orders":{}}}}]}' > opensearch/migrations/0008_x.json
m2_fields_depth2|MIGRATION|field newf.x has type 'flat_object' outside the pinned types|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"newf":{"type":"keyword","fields":{"x":{"type":"flat_object","enabled":false}}}}}}}}]}' > opensearch/migrations/0008_x.json
m2_fields_in_props|MIGRATION|field a.b.c has type 'flat_object' outside the pinned types|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"o":{"type":"object","dynamic":"strict","properties":{"a":{"type":"keyword","fields":{"b":{"type":"keyword","fields":{"c":{"type":"flat_object"}}}}}}}}}}}}]}' > opensearch/migrations/0008_x.json
m2_fields_keys|MIGRATION|field newf.x carries keys ['enabled'] outside the pinned field keys|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"newf":{"type":"keyword","fields":{"x":{"type":"keyword","enabled":false}}}}}}}}]}' > opensearch/migrations/0008_x.json
m2_fields_not_object|MIGRATION|fields must be an object|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"newf":{"type":"keyword","fields":[1]}}}}}}]}' > opensearch/migrations/0008_x.json
role_index_only|SECURITY|role app_ro differs from the allowlist (least privilege cont|sub opensearch/bootstrap/security/roles.yml '"indices:admin/validate/query*"' '"indices:admin/validate/query*", "indices:data/write/*"'
perm_table|SECURITY|conf/permissions.json does not match its pinned checksum|sub opensearch/conf/permissions.json 'indices:data/read/mget*' 'indices:data/read/mget'
mig_role_wide|SECURITY|role migrator differs from the allowlist (least privilege co|sub opensearch/bootstrap/security/roles.yml '"indices:admin/delete"' '"indices:admin/delete", "indices:admin/close*"'
mig_ignore_other|MIGRATION|ignore_error_types may only name resource_already_exists_exception|printf '%s\n' '{"description":"x","ops":[{"method":"PUT","path":"/app-x-1","body":{},"ignore_error_types":["security_exception"]}]}' > opensearch/migrations/0008_x.json
gap|MIGRATION|migrations/0004_orders_ism_policy.json: numbers must be cont|mv opensearch/migrations/0003_orders_index_template.json opensearch/migrations/0009_orders_index_template.json
bad_op|MIGRATION|migrations/0008_cluster_settings.json: PUT /_cluster/setting|printf '{"description":"x","ops":[{"method":"PUT","path":"/_cluster/settings","body":{}}]}\n' > opensearch/migrations/0008_cluster_settings.json
ledger_op|MIGRATION|migrations/0008_ledger.json: POST /os_migrations/_delete_by_|printf '{"description":"x","ops":[{"method":"PUT","path":"/app-os_migrations","body":{}},{"method":"POST","path":"/os_migrations/_delete_by_query","body":{}}]}\n' > opensearch/migrations/0008_ledger.json
no_lock|MIGRATION|migrate.py lost '_create/_lock'|sub opensearch/bootstrap/migrate.py '_create/_lock' '_doc/_lock'
no_guard|MIGRATION|migrate.py lost 'max_docs'|sub opensearch/bootstrap/migrate.py 'max_docs' 'max_documents'
http_ok|MIGRATION|osclient.py must verify TLS and refuse http|sub opensearch/bootstrap/osclient.py 'create_default_context(cafile' 'create_default_context(capath'
leading_wc|QUERY|queries/bad.json: leading wildcard on customer_email: it can|printf '{"index":"app-orders","body":{"size":10,"query":{"wildcard":{"customer_email":{"value":"*example.com"}}}}}\n' > opensearch/queries/bad.json; cp opensearch/gates/expect/order_by_number.json opensearch/gates/expect/bad.json
type_mismatch|QUERY|queries/orders_by_customer_recent.json: field customer_id is|sub opensearch/gates/expect/orders_by_customer_recent.json '"customer_id": "keyword"' '"customer_id": "text"'
no_negative|QUERY|fewer than five negative queries|rm opensearch/gates/negative/leading_wildcard.json opensearch/gates/negative/script_score.json opensearch/gates/negative/deep_from.json
gate_lost|QUERY|query_gate.py lost 'strict_dynamic_mapping_exception'|sub opensearch/gates/query_gate.py 'strict_dynamic_mapping_exception' 'something_else'
lint_size|QUERY|negative gates/negative/unbounded_size.json is not refused b|sub opensearch/gates/query_lint.py 'MAX_SIZE = 100' 'MAX_SIZE = 10000000'
orphan_metric|METRICS|elasticsearch_orphan_total is used by no alert and is not ma|printf 'elasticsearch_orphan_total   # nothing\n' >> opensearch/observability/required-metrics.txt
unknown_metric|METRICS|OpenSearchDown uses elasticsearch_made_up which is not in re|sub opensearch/observability/alerts/opensearch.rules.yml 'expr: elasticsearch_clusterinfo_up == 0' 'expr: elasticsearch_made_up == 0'
no_alert_test|ALERT-TEST|OpenSearchDownX has no test where it fires|sub opensearch/observability/alerts/opensearch.rules.yml 'alert: OpenSearchDown' 'alert: OpenSearchDownX'
undecl_omitted|ALERT-TEST|has no exp_alerts value|add_case opensearch/observability/alerts/opensearch.rules.test.yml ''
undecl_bare|ALERT-TEST|has no exp_alerts value|add_case opensearch/observability/alerts/opensearch.rules.test.yml 'exp_alerts:'
undecl_null|ALERT-TEST|has no exp_alerts value|add_case opensearch/observability/alerts/opensearch.rules.test.yml 'exp_alerts: null'
undecl_tilde|ALERT-TEST|has no exp_alerts value|add_case opensearch/observability/alerts/opensearch.rules.test.yml 'exp_alerts: ~'
no_annotation|ALERT-TEST|OpenSearchDown lacks annotation summary|sub opensearch/observability/alerts/opensearch.rules.yml '          summary: "OpenSearch is not reachable by its exporter"' '          sum: "x"'
runbook_anchor|RUNBOOK|OpenSearchDown: runbook anchor is not a heading of RUNBOOK.m|sub opensearch/observability/RUNBOOK.md '## OpenSearchDown' '## OpenSearchDownn'
no_restore|BACKUP|README.md lost 'rename_pattern'|sub opensearch/README.md 'rename_pattern' 'rename'
no_repo|BACKUP|path.repo must be the snapshots mount|sub opensearch/conf/opensearch.yml 'path.repo: ["/usr/share/opensearch/snapshots"]' 'path.repo: ["/tmp"]'
client_tls|CLIENT|CLIENT.md lost 'VERIFY'|sub opensearch/CLIENT.md 'VERIFY' 'skip'
LIST
)
# the manifest case edits module.json, which the assembler never ships: in an assembled repository it is skipped, and the skip is printed
if [ "${#MF[@]}" -eq 0 ]; then MUTS=$(grep -v '^manifest|\|^unlisted|' <<<"$MUTS"); echo "skip manifest: no module.json (assembled repository)"; fi
# sibling cases: the check runs at the root of a REPOSITORY, where other units live. The two shapes the WRAPPER and SECRETS rules refuse inside
# this unit must not turn the unit red when they sit in a sibling (services/catalog/...): the walk covers only this unit and the module's scripts.
SIBS="sibling_compose|services/catalog/scripts/verify-standard.sh|docker compose up -d
sibling_cred|services/catalog/scripts/tests/load-rows-selftest.sh|curl -u \$CRED https://x
foreign_compose|scripts/root-tool.sh|docker compose ps
foreign_cred|scripts/cache-live.sh|curl -u \$CRED https://x"
DRILL_N=0; command -v openssl >/dev/null 2>&1 && DRILL_N=6  # the drill-http cases run only with openssl; the hook and the real run count them under this ONE condition
# GREEN controls for the alert test file: honest spellings of a quiet case must stay green
ALERTGREENS=$(cat <<'LIST'
g_quiet_space|exp_alerts: []|exp_alerts: [ ]
g_quiet_comment|exp_alerts: []|exp_alerts: []  # quiet
LIST
)
run_green_t() {  # run_green_t NAME OLD NEW (every quiet case respelled)
  local d=$T/m/$1 out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  python3 -I - "$d/opensearch/observability/alerts/opensearch.rules.test.yml" "$2" "$3" <<'PY' || { echo "BAD $1: the respelling could not be applied"; return 1; }
import sys
f, old, new = sys.argv[1:4]
s = open(f).read()
if old not in s: sys.exit("anchor not found")
open(f, "w").write(s.replace(old, new))
PY
  out=$(bash "$CHECK" --root "$d" "${MF[@]}" 2>&1)
  if [ "$out" = "FAIL 0" ]; then echo "ok  $1 -> an honest spelling stays green"; else echo "BAD $1: an honest spelling turned red: $(head -c 200 <<<"$out")"; return 1; fi
}
# GREEN controls: honest spellings of the two drill tests must NOT turn the unit red (each is the real restore_drill.py with that one line respelled).
GREENS=$(cat <<'LIST'
g_shards_get_default|'if (r.get("_shards") or {}).get("failed"):' 'if r.get("_shards", {}).get("failed"):'
g_shards_failed_default|'if (r.get("_shards") or {}).get("failed"):' 'if (r.get("_shards") or {}).get("failed", 0):'
g_shards_subscript|'if (r.get("_shards") or {}).get("failed"):' 'if r["_shards"]["failed"]:'
g_shards_gt_zero|'if (r.get("_shards") or {}).get("failed"):' 'if (r.get("_shards") or {}).get("failed", 0) > 0:'
g_shards_ne_zero|'if (r.get("_shards") or {}).get("failed"):' 'if (r.get("_shards") or {}).get("failed", 0) != 0:'
g_timed_out_default|'if r.get("timed_out"):' 'if r.get("timed_out", False):'
g_timed_out_subscript|'if r.get("timed_out"):' 'if r["timed_out"]:'
LIST
)
if [ "${SELFTEST_COUNT_ONLY:-}" = 1 ]; then echo "would run: $(( $(grep -c . <<<"$MUTS") + $(grep -c . <<<"$SIBS") + $(grep -c . <<<"$GREENS") + $(grep -c . <<<"$ALERTGREENS") + 4 + DRILL_N )) ok"; exit 0; fi
run_green() {  # run_green NAME OLD NEW
  local d=$T/m/$1 out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  sub "$d/opensearch/gates/restore_drill.py" "$2" "$3" || { echo "BAD $1: the respelling could not be applied"; return 1; }
  out=$(bash "$CHECK" --root "$d" "${MF[@]}" 2>&1)
  if [ "$out" = "FAIL 0" ]; then echo "ok  $1 -> an honest spelling stays green"; else echo "BAD $1: an honest spelling turned red: $(head -c 200 <<<"$out")"; return 1; fi
}
while IFS='|' read -r name old new; do [ -n "$name" ] || continue; eval "run_green $name $old $new" >"$T/m/$name.res" 2>&1; done <<<"$GREENS"
while IFS='|' read -r name old new; do [ -n "$name" ] || continue; run_green_t "$name" "$old" "$new" >"$T/m/$name.res" 2>&1; done <<<"$ALERTGREENS"
# a migrate.py that does not parse gives ONE 'does not parse' finding from the token rule and no "lost <token>" cascade (the loader rule reports its own, separate load failure)
run_parse() {
  local d=$T/m/parse_one_finding out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  sub "$d/opensearch/bootstrap/migrate.py" 'import argparse' 'import argparse\ndef (' || { echo "BAD parse_one_finding: the mutation could not be applied"; return 1; }
  out=$(bash "$CHECK" --root "$d" "${MF[@]}" 2>&1)
  if [ "$(grep -cF 'migrate.py does not parse' <<<"$out")" = 1 ] && ! grep -qF ' lost ' <<<"$out"; then echo "ok  parse_one_finding -> one 'does not parse' finding, no lost-token cascade"; else echo "BAD parse_one_finding: $(head -c 300 <<<"$out")"; return 1; fi
}
run_parse >"$T/m/parse_one_finding.res" 2>&1
# the REAL locks (not the copy with LOCKDATE): red when either is older than 365 days, so a stale real lock is still caught
run_real_lock() { local out; out=$(bash "$CHECK" --root "$MOD" "${MF[@]}" 2>&1); if [ "$out" = "FAIL 0" ]; then echo "ok  real_lock_fresh -> the real image.lock files are not stale"; else echo "BAD real_lock_fresh: $(head -c 200 <<<"$out")"; return 1; fi; }
run_real_lock >"$T/m/real_lock_fresh.res" 2>&1
ctl=$(bash "$CHECK" --root "$T/pristine" "${MF[@]}" 2>&1); [ "$ctl" = "FAIL 0" ] && echo "ok  control is green" || echo "BAD control: $ctl"
run_sib() {  # run_sib NAME RELPATH LINE: the pristine unit plus one offending file in a sibling directory must stay green
  local d=$T/m/$1 out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"; mkdir -p "$d/$(dirname "$2")"; printf '%s\n' "$3" > "$d/$2"
  out=$(bash "$CHECK" --root "$d" 2>&1)  # no --manifest: a monorepo carries no module.json, and root scripts/ is other modules' files
  if [ "$out" = "FAIL 0" ]; then echo "ok  $1 -> a sibling's $(basename "$2") does not turn the unit red"; else echo "BAD $1: a sibling file turned the unit red: $(head -c 200 <<<"$out")"; return 1; fi
}
while IFS='|' read -r name rel line; do [ -n "$name" ] && { run_sib "$name" "$rel" "$line" >"$T/m/$name.res" 2>&1; }; done <<<"$SIBS"
# STALE edges, TIGHT. The check's rule (opensearch-check.sh, IMAGE-PIN): age = UTC today - verified_utc in whole days; STALE iff age > 365. So 365 days ago is the
# LAST day that must stay green (stale_edge_under) and 366 the FIRST that must be red (stale_edge_over, in MUTS). Both are computed from today in UTC by utc_minus
# (python3 datetime, the same clock the check reads; no GNU/BSD date, so it runs on Linux and macOS). Assumption: the check and this suite run within the same UTC
# day; a run straddling 00:00 UTC can flip an edge once (rerun). Their anchor is LOCKDATE (see CLOCK above), not the real lock's literal.
run_fresh() {
  local d=$T/m/stale_edge_under out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  sub "$d/opensearch/image.lock" "verified_utc = $LOCKDATE" "verified_utc = $(utc_minus 365)" || { echo "BAD stale_edge_under: the mutation could not be applied"; return 1; }
  out=$(bash "$CHECK" --root "$d" "${MF[@]}" 2>&1)
  if [ "$out" = "FAIL 0" ]; then echo "ok  stale_edge_under -> a lock 365 days old (the last day inside the limit) is not STALE"; else echo "BAD stale_edge_under: a lock inside the limit turned red: $(head -c 200 <<<"$out")"; return 1; fi
}
run_fresh >"$T/m/stale_edge_under.res" 2>&1
N=0
while IFS='|' read -r name rule msg cmd; do
  [ -n "$name" ] || continue
  while [ "$(jobs -r | wc -l)" -ge 4 ]; do wait -n; done
  run_one "$name" "$rule" "$msg" "$cmd" >"$T/m/$name.res" 2>&1 &
  N=$((N + 1))
done <<<"$MUTS"
# DRIVEN drill: the real restore_drill.py runs against a stdlib TLS stub (127.0.0.1, no engine) that RECORDS every request it is sent. The AST rule above reads
# the source; this one watches what goes over the wire: each _search carries cancel_after_time_interval=5m in its query string and "timeout": "5m" in its body, a
# page answered with timed_out true or with a shard failure makes the drill exit non-zero. Three mutated drills prove each case CAN go red. Needs openssl for a
# throwaway certificate; without it the 6 cases are a COUNTED skip (DRILL_N is 0, SK grows by 6), the same condition the count-only hook uses.
mkdir -p "$T/m"
if [ "$DRILL_N" -gt 0 ]; then
  cat >"$T/drivehttp.py" <<'PYD'
import http.server, json, os, ssl, subprocess, sys, threading
wd, label, expect = sys.argv[1], sys.argv[2], sys.argv[3]  # expect: "green", or the name of the ONE case that must go red
os.makedirs(wd, exist_ok=True)
crt, key, pwf = wd + "/c.pem", wd + "/k.pem", wd + "/pw"
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", crt, "-days", "1", "-subj", "/CN=localhost",
                "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1"], check=True, capture_output=True)
open(pwf, "w").write("pw\n")
rec = []; mode = {"m": "clean"}
HIT = lambda n: {"_source": {"order_no": n}, "sort": [n]}
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        rec.append((self.path, body))
        if "search_after" in body: out = {"timed_out": False, "hits": {"hits": []}}
        elif mode["m"] == "timed_out": out = {"timed_out": True, "hits": {"hits": [HIT("o1")]}}
        elif mode["m"] == "shards": out = {"timed_out": False, "_shards": {"total": 2, "failed": 1, "failures": [{"reason": {"type": "task_cancelled_exception"}}]}, "hits": {"hits": [HIT("o1")]}}
        else: out = {"timed_out": False, "_shards": {"total": 2, "failed": 0}, "hits": {"hits": [HIT("o1"), HIT("o2")]}}
        raw = json.dumps(out).encode(); self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(raw))); self.end_headers(); self.wfile.write(raw)
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(crt, key); srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
threading.Thread(target=srv.serve_forever, daemon=True).start()
env = {k: v for k, v in os.environ.items() if "proxy" not in k.lower()}
def drill():
    try:
        r = subprocess.run([sys.executable, "-I", os.environ["DRILL"], "--url", "https://127.0.0.1:%d" % srv.server_address[1], "--ca", crt, "--user", "u", "--password-file", pwf,
                            "--source", "a", "--restored", "b"], capture_output=True, text=True, timeout=60, env=env)
        return r.returncode, r.stdout + r.stderr
    except subprocess.TimeoutExpired: return 99, "drill did not finish in 60 s"
def case_bounds():
    rec.clear(); mode["m"] = "clean"; rc, o = drill(); bad = []
    if rc != 0: bad.append("a clean run exited %d: %s" % (rc, o[-160:]))
    if len(rec) < 4: bad.append("expected >= 4 search requests, saw %d" % len(rec))
    for path, body in rec:
        if "cancel_after_time_interval=5m" not in path.split("?", 1)[-1] or "/_search" not in path: bad.append("path %r lacks cancel_after_time_interval=5m" % path)
        if body.get("timeout") != "5m": bad.append("body for %s lacks timeout 5m" % path)
    return bad
def refusal(m, word):
    def f():
        mode["m"] = m; rc, o = drill()
        return [] if rc != 0 and word in o else ["a %s page did not fail the drill (exit %d): %s" % (m, rc, o[-120:])]
    return f
CASES = {"bounds": case_bounds, "timed_out": refusal("timed_out", "timed out"), "shards": refusal("shards", "shard")}
for name, fn in CASES.items():
    if expect not in ("green", name): continue
    bad = fn()
    if expect == "green": print(("ok  %s_%s -> the stub saw what the drill must send / refuse" % (label, name)) if not bad else "BAD %s_%s: %s" % (label, name, "; ".join(bad[:2])))
    else: print(("ok  %s_%s -> the stub test went RED under the mutation: %s" % (label, name, bad[0][:70])) if bad else "BAD %s_%s: the stub test stayed GREEN under the mutation" % (label, name))
PYD
  mkdrill() { local d="$T/dm/$1"; mkdir -p "$d/gates" "$d/bootstrap"; cp "$MOD/opensearch/gates/restore_drill.py" "$d/gates/"; cp "$MOD/opensearch/bootstrap/osclient.py" "$d/bootstrap/"
              sub "$d/gates/restore_drill.py" "$2" "$3" || echo "BAD $1: the mutation could not be applied"; }
  { DRILL="$MOD/opensearch/gates/restore_drill.py" python3 -I "$T/drivehttp.py" "$T/dh0" drill_http green || echo "BAD drill_http: the driver crashed"
    mkdrill nocancel '?cancel_after_time_interval=5m' '' >&2
    DRILL="$T/dm/nocancel/gates/restore_drill.py" python3 -I "$T/drivehttp.py" "$T/dh1" drill_mut_nocancel bounds || echo "BAD drill_mut_nocancel: the driver crashed"
    mkdrill notimedout 'if r.get("timed_out"):' 'if False:' >&2
    DRILL="$T/dm/notimedout/gates/restore_drill.py" python3 -I "$T/drivehttp.py" "$T/dh2" drill_mut_notimedout timed_out || echo "BAD drill_mut_notimedout: the driver crashed"
    mkdrill noshards 'if (r.get("_shards") or {}).get("failed"):' 'if False:' >&2
    DRILL="$T/dm/noshards/gates/restore_drill.py" python3 -I "$T/drivehttp.py" "$T/dh3" drill_mut_noshards shards || echo "BAD drill_mut_noshards: the driver crashed"; } >"$T/m/drill_http.res" 2>&1
else echo "skip drill_http: openssl not installed (6 cases skipped, counted)"; fi
wait
cat "$T"/m/*.res | sort
OK=$(cat "$T"/m/*.res | grep -c '^ok'); BAD=$(cat "$T"/m/*.res | grep -c '^BAD')
[ "$ctl" = "FAIL 0" ] && OK=$((OK + 1)) || BAD=$((BAD + 1))
SK=0; [ "${#MF[@]}" -gt 0 ] || SK=1; [ "$DRILL_N" -gt 0 ] || SK=$((SK + 6))
echo "$OK ok, $BAD failed, $SK skipped"
[ "$BAD" -eq 0 ]
