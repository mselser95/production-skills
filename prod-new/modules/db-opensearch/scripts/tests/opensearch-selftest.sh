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
  out=$(bash "$CHECK" --root "$d" ${MF[@]+"${MF[@]}"} 2>&1); local rc=$?
  hit=$(grep -F -- "FAIL $rule:" <<<"$out")
  if [ "$rc" -ne 0 ] && [ -n "$hit" ] && grep -qF -- "$msg" <<<"$hit"; then echo "ok  $n -> $rule: $msg"; else echo "BAD $n: expected FAIL $rule containing [$msg] (rc=$rc): $(head -c 200 <<<"$out")"; return 1; fi
  [ "$rc" -ne 0 ] && [ -n "$hit" ] && grep -qF -- "$msg" <<<"$hit" && echo "MUTATION-RED: $n"
}
mkdir -p "$T/m"
IFS= read -r -d '' MUTS <<'LIST'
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
IFS= read -r -d '' ALERTGREENS <<'LIST'
g_quiet_space|exp_alerts: []|exp_alerts: [ ]
g_quiet_comment|exp_alerts: []|exp_alerts: []  # quiet
LIST
run_green_t() {  # run_green_t NAME OLD NEW (every quiet case respelled)
  local d=$T/m/$1 out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  python3 -I - "$d/opensearch/observability/alerts/opensearch.rules.test.yml" "$2" "$3" <<'PY' || { echo "BAD $1: the respelling could not be applied"; return 1; }
import sys
f, old, new = sys.argv[1:4]
s = open(f).read()
if old not in s: sys.exit("anchor not found")
open(f, "w").write(s.replace(old, new))
PY
  out=$(bash "$CHECK" --root "$d" ${MF[@]+"${MF[@]}"} 2>&1)
  if [ "$out" = "FAIL 0" ]; then echo "ok  $1 -> an honest spelling stays green"; else echo "BAD $1: an honest spelling turned red: $(head -c 200 <<<"$out")"; return 1; fi
}
# GREEN controls: honest spellings of the two drill tests must NOT turn the unit red (each is the real restore_drill.py with that one line respelled).
IFS= read -r -d '' GREENS <<'LIST'
g_shards_get_default|'if (r.get("_shards") or {}).get("failed"):' 'if r.get("_shards", {}).get("failed"):'
g_shards_failed_default|'if (r.get("_shards") or {}).get("failed"):' 'if (r.get("_shards") or {}).get("failed", 0):'
g_shards_subscript|'if (r.get("_shards") or {}).get("failed"):' 'if r["_shards"]["failed"]:'
g_shards_gt_zero|'if (r.get("_shards") or {}).get("failed"):' 'if (r.get("_shards") or {}).get("failed", 0) > 0:'
g_shards_ne_zero|'if (r.get("_shards") or {}).get("failed"):' 'if (r.get("_shards") or {}).get("failed", 0) != 0:'
g_timed_out_default|'if r.get("timed_out"):' 'if r.get("timed_out", False):'
g_timed_out_subscript|'if r.get("timed_out"):' 'if r["timed_out"]:'
LIST
# The migration machinery's own cases (hostile migration files the check must refuse, each with a one-line un-fix of the guarding code; the runner against an in-memory
# cluster and two local sockets): one python driver, written here so the selftest reads nothing outside this module. It counts its own cases, so the hook below cannot drift.
cat >"$T/b120_cases.py" <<'PYB'
# b120_cases.py - the migration machinery's own cases (driven by opensearch-selftest.sh; python3 standard library only, no server).
#   count                        -> the number of cases run()
#   run CHECK PRISTINE WORK MF   -> every case; one `ok ...` / `BAD ...` line each
#   case BOOTSTRAP NAME SCRATCH -> one runner case against the code in BOOTSTRAP (JSON list of problems on stdout)
# Part 1 (CHECKS): a hostile migration file the module check must refuse (RED) and, for most, a one-line un-fix of the guarding code under which
# that refusal must DISAPPEAR (the mutation is asserted applied; a traceback or a check that did not finish is a harness failure).
# Part 2 (RUNNER): migrate.py / osclient.py run against an in-memory cluster (a fake Client) or two local HTTP sockets; each case lists what the runner
# did wrong, [] when it behaved; each has a one-line un-fix under which it must report a problem.
import concurrent.futures, contextlib, http.client, http.server, io, json, os, shutil, socket, ssl, subprocess, sys, tempfile, threading, time

CL = "opensearch/bootstrap/classify.py"
MG = "opensearch/bootstrap/migrate.py"
OC = "opensearch/bootstrap/osclient.py"
OK_OP = {"method": "PUT", "path": "/app-orders-000001", "body": {}}


def mig(ops, **kw):
    return json.dumps(dict({"description": "x", "ops": ops}, **kw)).encode()


def put(kind_path, body):
    return {"method": "PUT", "path": kind_path, "body": body}


def comp(settings=None, **extra):
    return put("/_component_template/app-orders-settings", dict({"template": {"settings": settings or {}}}, **extra))


def ism(states, **extra):
    return put("/_plugins/_ism/policies/app-orders-lifecycle", {"policy": dict({"description": "x", "default_state": "a", "states": states}, **extra)})


M8 = "opensearch/migrations/0008_x.json"
ANA = ("index.analysis.")
DEEP = {"a": None}
d = DEEP
for _ in range(40):
    d["a"] = {"a": None}
    d = d["a"]
GUARD = {"destructive": True, "guard": {"index": "app-orders-000001", "max_docs": 0}}
CHECKS = [
    # name, {relpath: bytes | None (a directory) | ("link", target)}, message the check must print, [un-fix (file, old, new), ...]
    ("b120_an_synonyms_path", {M8: mig([comp({ANA + "filter.f.synonyms_path": "analysis/syn.txt"})])}, "pinned analysis grammar", [(CL, "            check_analysis(name, kind, k, v)", "            pass")]),
    ("b120_an_script_filter", {M8: mig([comp({ANA + "filter.f.type": "predicate_token_filter", ANA + "filter.f.script.source": "true"})])}, "pinned analysis grammar", [(CL, "            check_analysis(name, kind, k, v)", "            pass")]),
    ("b120_an_pattern_analyzer", {M8: mig([comp({ANA + "analyzer.a.type": "pattern"})])}, "pinned analysis grammar", [(CL, 'ok = isinstance(v, str) and v in A["types"]', "ok = True")]),
    ("b120_an_unlisted_filter", {M8: mig([comp({ANA + "analyzer.a.type": "custom", ANA + "analyzer.a.tokenizer": "standard", ANA + "analyzer.a.filter": ["stemmer_override"]})])}, "pinned analysis grammar",
     [(CL, 'ok = isinstance(v, list) and all(isinstance(x, str) and x in A["filters"] for x in v)', "ok = True")]),
    ("b120_an_unlisted_tokenizer", {M8: mig([comp({ANA + "analyzer.a.type": "custom", ANA + "analyzer.a.tokenizer": "pattern"})])}, "pinned analysis grammar",
     [(CL, 'ok = m.group(1) == "analyzer" and isinstance(v, str) and v in A["tokenizers"]', "ok = True")]),
    ("b120_delete_body", {M8: mig([{"method": "DELETE", "path": "/app-orders-000001", "body": {"query": {"match_all": {}}}}], **GUARD)}, "a DELETE carries no body", [(CL, 'bad("a DELETE carries no body")', "pass")]),
    ("b120_priority_float", {M8: mig([put("/_index_template/app-orders", {"index_patterns": ["app-orders-*"], "priority": 100.0, "composed_of": ["app-orders-settings"], "template": {}})])}, "index_patterns must be exactly",
     [(CL, "return json.dumps(a, sort_keys=True) == json.dumps(b, sort_keys=True)", "return a == b")]),
    ("b120_ism_action_key", {M8: mig([ism([{"name": "a", "actions": [{"rollover": {"min_size": "1gb", "surprise": 1}}], "transitions": []}])])}, "carries keys outside",
     [(CL, 'if not isinstance(arg, dict) or set(arg) - set(L["action_keys"][an[0]]):', "if False:")]),
    ("b120_ism_delete_arg", {M8: mig([ism([{"name": "a", "actions": [{"delete": {"x": 1}}], "transitions": []}])])}, "carries keys outside",
     [(CL, 'if not isinstance(arg, dict) or set(arg) - set(L["action_keys"][an[0]]):', "if False:")]),
    ("b120_ism_retry_key", {M8: mig([ism([{"name": "a", "actions": [{"read_only": {}, "retry": {"x": 1}}], "transitions": []}])])}, "retry takes count",
     [(CL, 'if "retry" in a and (not isinstance(a["retry"], dict) or set(a["retry"]) - {"count", "backoff", "delay"}):', "if False:")]),
    ("b120_ism_transition_key", {M8: mig([ism([{"name": "a", "actions": [], "transitions": [{"state_name": "a", "conditions": {"min_index_age": "30d"}, "foo": 1}]}])])}, "a transition takes state_name",
     [(CL, 'or set(t) - {"state_name", "conditions"}', "or False")]),
    ("b120_ism_condition_key", {M8: mig([ism([{"name": "a", "actions": [], "transitions": [{"state_name": "a", "conditions": {"cron": {"cron": {"expression": "* * * * *"}}}}]}])])}, "a transition takes state_name",
     [(CL, 'or set(c) - set(L["condition_keys"])', "or False")]),
    ("b120_json_nan", {M8: b'{"description":NaN,"ops":[{"method":"PUT","path":"/app-orders-000001","body":{}}]}'}, "non-finite number NaN", [(CL, 'raise Refuse(2, "the non-finite number %s is not JSON" % c)', "return 0")]),
    ("b120_json_infinity", {M8: b'{"description":-Infinity,"ops":[{"method":"PUT","path":"/app-orders-000001","body":{}}]}'}, "non-finite number -Infinity", [(CL, 'raise Refuse(2, "the non-finite number %s is not JSON" % c)', "return 0")]),
    ("b120_json_overflow", {M8: b'{"description":1e999,"ops":[{"method":"PUT","path":"/app-orders-000001","body":{}}]}'}, "overflows to a non-finite", [(CL, "if v != v or v in (float(\"inf\"), float(\"-inf\")):", "if False:")]),
    ("b120_json_bom", {M8: b"\xef\xbb\xbf" + mig([OK_OP])}, "byte-order mark", [(CL, 'if raw.startswith(b"\\xef\\xbb\\xbf"):', "if False:"), (CL, 'text = raw.decode("utf-8")', 'text = raw.decode("utf-8-sig")')]),
    ("b120_json_utf16", {M8: mig([OK_OP]).decode().encode("utf-16")}, "not UTF-8", [(CL, 'text = raw.decode("utf-8")', 'text = raw.decode("utf-16" if raw[:2] in (b"\\xff\\xfe", b"\\xfe\\xff") else "utf-8")')]),
    ("b120_json_bad_utf8", {M8: b'{"description":"\xff","ops":[{"method":"PUT","path":"/app-orders-000001","body":{}}]}'}, "not UTF-8", [(CL, 'text = raw.decode("utf-8")', 'text = raw.decode("utf-8", "replace")')]),
    ("b120_json_bigint", {M8: b'{"description":' + b"9" * 5000 + b',"ops":[{"method":"PUT","path":"/app-orders-000001","body":{}}]}'}, "an integer of 5000 digits", [(CL, "if len(t) > 40:", "if False:"), (CL, "except ValueError as e:", "except KeyError as e:")]),
    ("b120_json_deep", {M8: mig([put("/_component_template/app-orders-settings", {"_meta": DEEP})])}, "nested deeper", [(CL, 'if n > LIMITS["max_depth"]:', "if False:")]),
    ("b120_json_too_large", {M8: mig([OK_OP], description="x" * (1 << 21))}, "too large", [(CL, 'if len(raw) > LIMITS["max_file_bytes"]:', "if False:"), (MG, 'if os.path.getsize(path) > K.LIMITS["max_file_bytes"]:', "if False:")]),
    ("b120_too_many_ops", {M8: mig([OK_OP] * 51)}, "the pinned ceiling is 50", [(MG, 'if len(doc["ops"]) > K.LIMITS["max_ops"]:', "if False:")]),
    ("b120_stray_upper_json", {"opensearch/migrations/0008_x.JSON": mig([OK_OP])}, "stray entry", [(MG, 'files = [n for n in names if n != "README.md"]', "files = [n for n in names if FILE_RE.fullmatch(n)]")]),
    ("b120_stray_dotfile", {"opensearch/migrations/.0008_x.json": mig([OK_OP])}, "stray entry", [(MG, 'files = [n for n in names if n != "README.md"]', "files = [n for n in names if FILE_RE.fullmatch(n)]")]),
    ("b120_stray_bak", {"opensearch/migrations/0008_x.json.bak": mig([OK_OP])}, "stray entry", [(MG, 'files = [n for n in names if n != "README.md"]', "files = [n for n in names if FILE_RE.fullmatch(n)]")]),
    ("b120_stray_unicode_digits", {"opensearch/migrations/٠٠٠٨_x.json": mig([OK_OP])}, "stray entry", [(MG, 'FILE_RE = re.compile(r"([0-9]{4})', 'FILE_RE = re.compile(r"(\\d{4})')]),
    ("b120_dir_named_like_file", {"opensearch/migrations/0008_dir.json": None}, "is not a regular file", [(MG, "if os.path.islink(p) or not os.path.isfile(p):", "if False:")]),
    ("b120_symlink_migration", {"opensearch/migrations/0008_link.json": ("link", "0001_orders_settings_component.json")}, "is not a regular file", [(MG, "if os.path.islink(p) or not os.path.isfile(p):", "if False:")]),
    ("b120_body_and_body_file", {M8: mig([dict(OK_OP, body_file="schemas/app-orders.settings.json")])}, "ONE of body / body_file", [(MG, 'if "body" in op or not isinstance(op["body_file"], str):', 'if not isinstance(op["body_file"], str):')]),
    ("b120_body_file_int", {M8: mig([{"method": "PUT", "path": "/app-orders-000001", "body_file": 5}])}, "ONE of body / body_file", [(MG, 'if "body" in op or not isinstance(op["body_file"], str):', 'if "body" in op:')]),
    ("b120_body_file_missing", {M8: mig([{"method": "PUT", "path": "/app-orders-000001", "body_file": "schemas/nope.json"}])}, "is not an existing .json file", [(MG, "or not os.path.isfile(bf):", ":")]),
]
EMPTY_DIR = ("b120_empty_dir", "no migration files", [(MG, "if not files:", "if False:")])


def sub(path, old, new):
    s = open(path).read()
    if old not in s:
        raise SystemExit("mutation anchor not found in %s: %s" % (path, old))
    open(path, "w").write(s.replace(old, new))


def run_check(check, root, mf):
    r = subprocess.run(["bash", check, "--root", root] + (["--manifest"] if mf else []), capture_output=True, text=True, timeout=110)
    return r.stdout + r.stderr


def place(root, files):
    for rel, v in files.items():
        p = os.path.join(root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        if v is None:
            os.makedirs(p)
        elif isinstance(v, tuple):
            os.symlink(v[1], p)
        else:
            open(p, "wb").write(v)


def check_case(check, pristine, work, mf, name, files, msg, fixes, rm_all=False):
    out = []
    for phase in ("red", "unfix"):
        if phase == "unfix" and not fixes:
            continue
        label = name if phase == "red" else name + "_unfixed"
        root = os.path.join(work, label)
        shutil.copytree(pristine, root, symlinks=True)
        if rm_all:
            for f in os.listdir(root + "/opensearch/migrations"):
                if f != "README.md":
                    os.remove(root + "/opensearch/migrations/" + f)
        place(root, files)
        if phase == "unfix":
            for rel, old, new in fixes:
                sub(os.path.join(root, rel), old, new)
        try:
            text = run_check(check, root, mf)
        except subprocess.TimeoutExpired:
            out.append("BAD %s: the check did not finish in 110 s" % label)
            continue
        hit = [l for l in text.splitlines() if l.startswith("FAIL MIGRATION:") and msg in l]
        fails = [l for l in text.splitlines() if l.startswith("FAIL ")]
        broken = [l for l in fails if l.startswith("FAIL MIGRATION: cannot load ") or "does not parse" in l or " lost '" in l]  # a SyntaxError / NameError in the edit is not a kill
        finished = "Traceback" not in text and bool(fails) and not broken
        if phase == "red":
            out.append(("ok  %s -> MIGRATION: %s" % (label, msg)) if hit else "BAD %s: expected FAIL MIGRATION containing [%s]: %s" % (label, msg, text[:200].replace("\n", " ")))
        elif not finished:
            out.append("BAD %s: the un-fixed copy crashed or did not finish (a harness failure): %s" % (label, text[:200].replace("\n", " ")))
        else:
            out.append(("ok  %s -> without the guard the refusal [%s] is gone" % (label, msg)) if not hit else "BAD %s: the refusal stayed under the un-fix (the guard is not what refuses it)" % label)
    return out


# ------------------------------------------------------------------ part 2: the runner against an in-memory cluster
class Fake:
    """An in-memory cluster behind the Client interface: `rules` answers a (method, path-prefix) before the default behaviour."""
    def __init__(self, rules=None, docs=None, raise_on=None, total=None, raise_exc=None, steal_on=None):
        self.log, self.docs, self.rules, self.raise_on, self.total = [], dict(docs or {}), rules or {}, raise_on, total
        self.raise_exc = raise_exc or (lambda: OSError("connection reset"))
        self.steal_on, self.lock = steal_on, None  # lock = (_seq_no, _primary_term) of the lock document, None when absent

    def __call__(self, *a, **k):
        return self

    def call(self, method, path, body=None, ndjson=None):
        self.log.append((method, path))
        if self.raise_on and (method, path.split("?")[0]) == self.raise_on:
            raise self.raise_exc()
        if self.steal_on and (method, path.split("?")[0]) == self.steal_on:
            self.lock = ((self.lock or (0, 1))[0] + 10, 1)  # an operator ran --unlock and ANOTHER runner took the lock
        for (m, pfx), resp in self.rules.items():
            if m == method and path.startswith(pfx):
                return resp
        if method == "PUT" and path == "/os_migrations":
            return 200, {"acknowledged": True}
        if "/_create/_lock" in path:
            self.lock = (7, 1)
            return 201, {"_seq_no": 7, "_primary_term": 1}
        if method == "DELETE" and "/os_migrations/_doc/_lock" in path:
            if self.lock is None:
                return 404, {}
            q = dict(kv.split("=") for kv in path.partition("?")[2].split("&") if "=" in kv)
            if "if_seq_no" in q and (int(q["if_seq_no"]), int(q["if_primary_term"])) != self.lock:
                return 409, {"error": {"type": "version_conflict_engine_exception"}}
            self.lock = None
            return 200, {}
        if method == "PUT" and "/os_migrations/_doc/" in path:
            self.docs[path.split("/")[3].split("?")[0]] = body
            return 200, {}
        if path.startswith("/os_migrations/_search"):
            hits = [{"_id": k, "_source": v} for k, v in self.docs.items()]
            return 200, {"hits": {"total": {"value": self.total if self.total is not None else len(hits)}, "hits": hits}}
        if method == "GET":
            return 404, {}
        return 200, {"acknowledged": True, "shards_acknowledged": True}

    def writes(self):
        return [l for l in self.log if l[0] in ("PUT", "POST", "DELETE") and "os_migrations" not in l[1]]


TB = []  # the type of every exception the runner let escape in this process


def drive(M, scratch, files, fake, guarded=False, args=()):
    d = tempfile.mkdtemp(dir=scratch)
    os.makedirs(d + "/migrations")
    for n, c in files.items():
        p = d + "/migrations/" + n
        if c is None:
            os.makedirs(p)
        elif isinstance(c, tuple):
            os.symlink(c[1], p)
        else:
            open(p, "wb").write(c if isinstance(c, bytes) else json.dumps(c).encode())
    open(d + "/pw", "w").write("x\n")
    M.Client = fake
    sys.argv = ["migrate", "--url", "https://h", "--ca", "c", "--user", "u", "--password-file", d + "/pw", "--dir", d + "/migrations", *args]
    err = io.StringIO()
    try:
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            rc = M.guarded() if guarded else M.main()
    except SystemExit as e:
        rc = e.code
    except BaseException as e:  # a traceback out of the runner is itself the finding
        rc = "TRACEBACK %s" % type(e).__name__
        TB.append(type(e).__name__)
    return rc, err.getvalue(), fake


def expect(label, got, want_rc, want_msg, problems, fake=None, writes=None, status=None):
    rc, err, f = got
    if rc != want_rc or want_msg not in err:
        problems.append("%s: rc=%r (want %r), stderr %r lacks [%s]" % (label, rc, want_rc, err[-100:], want_msg))
    if writes is not None and len(f.writes()) != writes:
        problems.append("%s: %d cluster writes (want %d)" % (label, len(f.writes()), writes))
    if status is not None and {v.get("status") for v in f.docs.values()} != {status}:
        problems.append("%s: ledger %r (want %s)" % (label, {k: v.get("status") for k, v in f.docs.items()}, status))


OK1 = {"description": "x", "ops": [OK_OP]}
REINDEX = {"description": "x", "ops": [{"method": "POST", "path": "/_reindex", "body": {"source": {"index": "app-orders-000001"}, "dest": {"index": "app-orders-000002"}}}]}
REINDEX_DEL = {"description": "x", "destructive": True, "guard": {"index": "app-orders-000001", "max_docs": 5}, "ops": [{"method": "DELETE", "path": "/app-orders-000001"}]}
SNAP = {"description": "x", "ops": [{"method": "PUT", "path": "/_snapshot/r", "body": {"type": "fs", "settings": {"location": "/usr/share/opensearch/snapshots/r"}}}]}
POL31 = {"description": "x", "ops": [ism([{"name": "a", "actions": [], "transitions": [{"state_name": "d", "conditions": {"min_index_age": "31d"}}]}, {"name": "d", "actions": [{"delete": {}}], "transitions": []}])]}
TPL = {"description": "x", "ops": [comp({"index.number_of_replicas": 0})]}
ALIAS = {"description": "x", "ops": [{"method": "POST", "path": "/_aliases", "body": {"actions": [{"add": {"index": "app-orders-000002", "alias": "app-orders", "is_write_index": True}}]}}]}


def first_run_ledger(M, scratch):
    f = Fake()
    drive(M, scratch, {"0001_x.json": OK1}, f)
    return f.docs["0001"]


def c_empty_dir(M, K, s):
    p = []
    expect("empty dir", drive(M, s, {}, Fake()), 2, "no migration files", p, writes=0)
    return p


def c_dir_entry(M, K, s):
    p = []
    expect("directory named like a migration", drive(M, s, {"0001_x.json": None}, Fake()), 2, "not a regular file", p, writes=0)
    expect("symlink named like a migration", drive(M, s, {"0001_x.json": OK1, "0002_y.json": ("link", "0001_x.json")}, Fake()), 2, "not a regular file", p, writes=0)
    return p


def c_stray(M, K, s):
    p = []
    for n in ("0002_y.JSON", ".0002_y.json", "0002_y.json.bak", "٠٠٠٢_y.json"):
        expect("stray %r" % n, drive(M, s, {"0001_x.json": OK1, n: OK1}, Fake()), 2, "stray entry", p, writes=0)
    return p


def c_body_file(M, K, s):
    p = []
    both = {"description": "x", "ops": [dict(OK_OP, body_file="schemas/app-orders.settings.json")]}
    expect("body and body_file", drive(M, s, {"0001_x.json": both}, Fake()), 2, "ONE of body / body_file", p, writes=0)
    expect("body_file int", drive(M, s, {"0001_x.json": {"description": "x", "ops": [{"method": "PUT", "path": "/app-orders-000001", "body_file": 5}]}}, Fake()), 2, "ONE of body / body_file", p, writes=0)
    expect("body_file missing", drive(M, s, {"0001_x.json": {"description": "x", "ops": [{"method": "PUT", "path": "/app-orders-000001", "body_file": "schemas/nope.json"}]}}, Fake()), 2, "not an existing .json file", p, writes=0)
    return p


def c_ledger_deleted(M, K, s):
    p, row = [], first_run_ledger(M, s)
    gone = {"0001": row, "0002": {"version": "0002", "name": "0002_gone.json", "checksum": "z", "status": "applied"}}
    expect("an applied row whose file was deleted", drive(M, s, {"0001_x.json": OK1}, Fake(docs=gone)), 4, "has no file in the directory", p, writes=0)
    return p


def c_ledger_name(M, K, s):
    p, row = [], first_run_ledger(M, s)
    expect("a row for another file name", drive(M, s, {"0001_x.json": OK1}, Fake(docs={"0001": dict(row, name="0001_renamed.json")})), 4, "does not match its file", p, writes=0)
    return p


def c_ledger_status(M, K, s):
    p, row = [], first_run_ledger(M, s)
    expect("a row with a garbage status", drive(M, s, {"0001_x.json": OK1}, Fake(docs={"0001": dict(row, status="weird")})), 4, "does not match its file", p, writes=0)
    return p


def c_ledger_partial(M, K, s):
    p, row = [], first_run_ledger(M, s)
    expect("a ledger of 1500 rows of which 1 was read", drive(M, s, {"0001_x.json": OK1}, Fake(docs={"0001": row}, total=1500)), 1, "partial ledger", p, writes=0)
    return p


def c_ack_false(M, K, s):
    p = []
    for body in ({"acknowledged": False}, {"acknowledged": True, "shards_acknowledged": False}):
        expect("HTTP 200 %r" % body, drive(M, s, {"0001_x.json": SNAP}, Fake({("PUT", "/_snapshot"): (200, body)})), 1, "not acknowledged", p, writes=1, status="started")
    return p


def c_reindex_failures(M, K, s):
    p = []
    f = Fake({("POST", "/_reindex"): (200, {"total": 5, "created": 1, "failures": [{"cause": "x"}]})})
    expect("a reindex that answers 200 with failures", drive(M, s, {"0001_x.json": REINDEX}, f), 1, "errors / failures / a timeout", p, writes=1, status="started")
    return p


def c_non_json_200(M, K, s):
    p = []
    expect("HTTP 200 with an HTML page", drive(M, s, {"0001_x.json": SNAP}, Fake({("PUT", "/_snapshot"): (200, "<html>proxy</html>")})), 1, "not a JSON object", p, writes=1, status="started")
    return p


def c_unreadable(M, K, s):
    p = []
    expect("reindex, destination GET 500", drive(M, s, {"0001_x.json": REINDEX}, Fake({("GET", "/app-orders-000002"): (500, {})})), 1, "never taken as 'absent'", p, writes=0)
    expect("template replace, GET 500", drive(M, s, {"0001_x.json": TPL}, Fake({("GET", "/_component_template"): (500, {})})), 1, "never taken as 'absent'", p, writes=0)
    expect("write-index move, GET 503", drive(M, s, {"0001_x.json": ALIAS}, Fake({("GET", "/_alias"): (503, {})})), 1, "never taken as 'absent'", p, writes=0)
    expect("ISM replace, GET 500", drive(M, s, {"0001_x.json": POL31}, Fake({("GET", "/_plugins/_ism/policies"): (500, {})})), 1, "never taken as 'absent'", p, writes=0)
    return p


def c_oserror(M, K, s):
    p = []
    got = drive(M, s, {"0001_x.json": SNAP}, Fake(raise_on=("PUT", "/_snapshot/r")), guarded=True)
    expect("a connection reset on a write", got, 1, "outcome is UNKNOWN", p, status="started")
    import osclient
    for exc in (osclient.ResponseRefused, osclient.DeadlineExceeded, osclient.ResponseTruncated):
        f = Fake(raise_on=("PUT", "/_snapshot/r"), raise_exc=lambda e=exc: e("x"))
        expect("a write answered past the cap / deadline: %s" % exc.__name__, drive(M, s, {"0001_x.json": SNAP}, f, guarded=True), 1, "outcome is UNKNOWN", p, status="started")
        if sum(1 for m, q in f.log if (m, q) == ("PUT", "/_snapshot/r")) != 1:
            p.append("%s: the write was sent more than once" % exc.__name__)
    return p


def c_redirect(M, K, s):
    import urllib.request
    p, seen = [], []

    class B(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            seen.append((self.command, self.headers.get("Authorization")))
            self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}")
        do_POST = do_GET
        def log_message(self, *a): pass
    b = http.server.HTTPServer(("127.0.0.1", 0), B)

    class A(B):
        def do_GET(self):
            self.send_response(302); self.send_header("Location", "http://127.0.0.1:%d/x" % b.server_address[1]); self.send_header("Content-Length", "0"); self.end_headers()
        do_POST = do_GET
    a = http.server.HTTPServer(("127.0.0.1", 0), A)
    for srv in (a, b):
        threading.Thread(target=srv.serve_forever, daemon=True).start()
    orig = ssl.create_default_context
    ssl.create_default_context = lambda cafile=None, **k: orig()
    try:
        import osclient
        pw = os.path.join(s, "pw")
        open(pw, "w").write("secret-not-real\n")
        c = osclient.Client("https://127.0.0.1:1", "x", "u", pw)
        c.url = "http://127.0.0.1:%d" % a.server_address[1]
        for m, body in (("GET", None), ("POST", {})):
            st = c.call(m, "/x", body)[0]
            if st != 302:
                p.append("%s through a 302 answered %r: the redirect was followed" % (m, st))
        if seen:
            p.append("the redirect target received %r (credentials follow a redirect)" % seen)
    finally:
        ssl.create_default_context = orig
        a.shutdown(); b.shutdown()
    return p


def c_client_url(M, K, s):
    import osclient
    p = []
    pw = os.path.join(s, "pw2")
    open(pw, "w").write("secret-not-real\n")
    orig = ssl.create_default_context
    ssl.create_default_context = lambda cafile=None, **k: orig()
    try:
        for u in ("https://u@evil.example:1", "https://good.example/../x", "https://good.example:9200?x=1"):
            try:
                osclient.Client(u, "x", "u", pw)
                p.append("the url %r was accepted" % u)
            except SystemExit:
                pass
        osclient.Client("https://opensearch:9200", "x", "u", pw)
    finally:
        ssl.create_default_context = orig
    return p


def c_client_path(M, K, s):
    import osclient
    p = []
    pw = os.path.join(s, "pw3")
    open(pw, "w").write("secret-not-real\n")
    orig = ssl.create_default_context
    ssl.create_default_context = lambda cafile=None, **k: orig()
    try:
        c = osclient.Client("https://127.0.0.1:1", "x", "u", pw)
        osclient.time.sleep = lambda x: None
        for m, path in (("GET", "/x\r\nX-Evil: 1"), ("GET", "/x y"), ("GET", "//evil/x\\y"), ("get", "/x")):
            try:
                c.call(m, path)
                p.append("%s %r was sent" % (m, path))
            except ValueError as e:
                if "osclient: refusing" not in str(e):
                    p.append("%s %r was stopped by the library, not by the client: %s" % (m, path, str(e)[:60]))
            except Exception as e:
                p.append("%s %r reached the network layer (%s)" % (m, path, type(e).__name__))
    finally:
        ssl.create_default_context = orig
    return p


def _mk_client(s, port):
    import osclient
    pw = os.path.join(s, "pwc")
    open(pw, "w").write("secret-not-real\n")
    orig = ssl.create_default_context
    ssl.create_default_context = lambda cafile=None, **k: orig()
    try:
        c = osclient.Client("https://127.0.0.1:1", "x", "u", pw)
    finally:
        ssl.create_default_context = orig
    c.url = "http://127.0.0.1:%d" % port
    return c


def _serve(script):
    """A raw local socket server: script(conn) answers each request; hits records every request line it saw."""
    srv, hits = socket.socket(), []
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(8)

    def handle(conn):
        try:
            data = b""
            while b"\r\n\r\n" not in data:
                ch = conn.recv(4096)
                if not ch:
                    return
                data += ch
            hits.append(data.split(b"\r\n")[0])
            script(conn)
        except OSError:
            pass
        finally:
            # a close with the request body still unread makes the kernel send RST, which can discard the answer in flight (ConnectionResetError at the client):
            # finish the way a real server does: FIN, then drain what the client sent until it hangs up
            try:
                conn.shutdown(socket.SHUT_WR)
                conn.settimeout(2)
                while conn.recv(65536):
                    pass
            except OSError:
                pass
            conn.close()

    def loop():
        while True:
            try:
                conn, _ = srv.accept()
            except OSError:
                return
            threading.Thread(target=handle, args=(conn,), daemon=True).start()
    threading.Thread(target=loop, daemon=True).start()
    return srv, hits


def _drip(raw, gap, last=None):
    """One byte per gap. `last`, when given, is set just BEFORE the final byte goes out: it records that the answer was about to be complete."""
    def script(conn):
        for i, b in enumerate(raw):
            if last is not None and i == len(raw) - 1:
                last.set()
            conn.sendall(bytes([b]))
            time.sleep(gap)
    return script


def _timed(c, p, label, last):
    """The call must be refused with DeadlineExceeded WHILE the server is still dripping (`last` unset). No wall-clock bound: a stalled box (a CI runner
    frozen for seconds) moves the watchdog and the drip together, so "was the answer still incomplete" is stall-proof where "did it take < Ns" is not."""
    import osclient
    try:
        r = c.call("GET", "/x")
        p.append("%s: returned %r instead of refusing" % (label, r[0]))
    except osclient.DeadlineExceeded:
        pass
    except Exception as e:
        p.append("%s: raised %s, not the deadline refusal" % (label, type(e).__name__))
    if last.is_set():
        p.append("%s: the deadline fired only after the server was about to finish (it is not enforced over the whole answer)" % label)


def c_client_drip_header(M, K, s):
    p = []
    last = threading.Event()
    srv, hits = _serve(_drip(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}", 0.1, last))
    try:
        c = _mk_client(s, srv.getsockname()[1])
        c.deadline = 1.0
        _timed(c, p, "a status line dripped one byte per interval", last)
    finally:
        srv.close()
    return p


def c_client_drip_body(M, K, s):
    p = []
    last = threading.Event()
    srv, hits = _serve(lambda conn: (conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n"), _drip(b"x" * 40, 0.1, last)(conn)))
    try:
        c = _mk_client(s, srv.getsockname()[1])
        c.deadline = 1.0
        _timed(c, p, "a body dripped one byte per interval", last)
    finally:
        srv.close()
    return p


def c_client_no_resend(M, K, s):
    p = []
    srv, hits = _serve(_drip(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}", 0.1))
    try:
        c = _mk_client(s, srv.getsockname()[1])
        c.deadline = 1.0
        try:
            c.call("PUT", "/x", {})
        except OSError:
            pass
        time.sleep(0.3)
        if len(hits) != 1:
            p.append("a write that hit the deadline reached the server %d times (it must be sent once)" % len(hits))
    finally:
        srv.close()
    return p


def c_client_oversize(M, K, s):
    import osclient
    p = []

    def announced(conn):
        conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 5000\r\n\r\n" + b"x" * 5000)

    def streamed(conn):
        conn.sendall(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n")
        for _ in range(30):
            conn.sendall(b"y" * 100)

    def small(conn):
        conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}")
    for label, fn, refused in (("an announced oversized body", announced, True), ("an unannounced oversized stream", streamed, True), ("a small answer", small, False)):
        srv, hits = _serve(fn)
        try:
            c = _mk_client(s, srv.getsockname()[1])
            c.max_bytes = 1000
            try:
                st = c.call("GET", "/x")[0]
                if refused:
                    p.append("%s was accepted (HTTP %s)" % (label, st))
            except osclient.ResponseRefused:
                if not refused:
                    p.append("%s was refused" % label)
            except Exception as e:
                p.append("%s raised %s, not the size refusal" % (label, type(e).__name__))
        finally:
            srv.close()
    return p


def _settle(base, limit=3.0):
    """Wait (bounded) for the threads a case started to end; the count it returns is compared with the baseline."""
    t0 = time.monotonic()
    while threading.active_count() > base and time.monotonic() - t0 < limit:
        time.sleep(0.05)
    return threading.active_count()


def c_client_race_stress(M, K, s):
    """Two requests back to back, the first answering just before its deadline: the second must never fail, and no watchdog is left behind."""
    p = []
    ok = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}"
    lock = threading.Lock()
    seen = []

    def script(conn):
        with lock:
            seen.append(1)
            n = len(seen)
        if n % 2 == 1:
            time.sleep(0.11)
        conn.sendall(ok)
    srv, hits = _serve(script)
    try:
        c = _mk_client(s, srv.getsockname()[1])
        base = threading.active_count()
        for i in range(50):
            c.deadline = 0.12
            try:
                c.call("GET", "/first")
            except OSError:
                pass  # the first may legitimately miss a 0.12s deadline on a loaded box
            c.deadline = 30  # the second request's own watchdog is out of the picture: only the first call's can fail it
            try:
                c.call("GET", "/second")
            except Exception as e:
                p.append("iteration %d: the second request failed (%s): a previous call's watchdog shut its socket" % (i, type(e).__name__))
                break
        if _settle(base) > base:
            p.append("%d thread(s) left behind after 50 iterations (baseline %d)" % (threading.active_count() - base, base))
    finally:
        srv.close()
    return p


def c_client_race_forced(M, K, s):
    """The race FORCED: the first call's watchdog is held between its last check and the shutdown while the first call ends and the second one is connected."""
    p = []
    ok = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}"
    in_hook, release, seen = threading.Event(), threading.Event(), []

    def script(conn):
        seen.append(1)
        if len(seen) == 1:
            in_hook.wait(10)  # the answer arrives only once the watchdog is past its check, deadline already hit
        else:
            release.set()  # the second request is on the wire: let the first watchdog shut whatever it holds
            time.sleep(0.3)
        conn.sendall(ok)

    def hook():
        if not in_hook.is_set():
            in_hook.set()
            release.wait(10)
    srv, hits = _serve(script)
    try:
        c = _mk_client(s, srv.getsockname()[1])
        c.deadline = 0.6
        c._before_shutdown = hook
        base = threading.active_count()
        try:
            c.call("GET", "/first")
        except OSError:
            pass  # its answer arrived after the deadline: refused, rightly
        c.deadline = 30  # the second request has its own watchdog out of the picture: only the FIRST call's can fail it
        try:
            st = c.call("GET", "/second")[0]
            if st != 200:
                p.append("the second request answered %r" % st)
        except Exception as e:
            p.append("the second request failed (%s): the first call's watchdog shut ITS socket" % type(e).__name__)
        if _settle(base) > base:
            p.append("%d thread(s) left behind (baseline %d)" % (threading.active_count() - base, base))
    finally:
        srv.close()
    return p


def c_client_truncated(M, K, s):
    """A Content-Length larger than the body that arrived is a truncated answer, for a read and for a write (sent once); a complete one and a HEAD are not."""
    import osclient
    p = []

    def short(conn):
        conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n" + b"x" * 10)

    def whole(conn):
        conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}")

    def head(conn):
        conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n")
    for label, fn, method, refused in (("a short body on a read", short, "GET", True), ("a short body on a write", short, "PUT", True),
                                       ("a complete body", whole, "GET", False), ("a HEAD announcing a length", head, "HEAD", False)):
        srv, hits = _serve(fn)
        try:
            c = _mk_client(s, srv.getsockname()[1])
            try:
                st = c.call(method, "/x", {} if method == "PUT" else None)[0]
                if refused:
                    p.append("%s was accepted as a complete answer (HTTP %s)" % (label, st))
            except osclient.ResponseTruncated:
                if not refused:
                    p.append("%s was refused as truncated" % label)
            except Exception as e:
                p.append("%s raised %s, not the truncation refusal" % (label, type(e).__name__))
            time.sleep(0.1)
            if len(hits) != 1:
                p.append("%s reached the server %d times (it must be sent once)" % (label, len(hits)))
        finally:
            srv.close()
    return p


def c_lock_ours(M, K, s):
    p = []
    f = Fake()
    drive(M, s, {"0001_x.json": OK1}, f)
    if not any(m == "DELETE" and "if_seq_no=7&if_primary_term=1" in q for m, q in f.log):
        p.append("the lock was released without this run's if_seq_no / if_primary_term: %r" % [q for m, q in f.log if m == "DELETE"])
    return p


def c_lock_stolen(M, K, s):
    p = []
    f = Fake(steal_on=("PUT", "/_snapshot/r"))
    got = drive(M, s, {"0001_x.json": SNAP}, f)
    expect("a lock taken over mid-run", got, 1, "not ours any more", p)
    if f.lock != (17, 1):
        p.append("the other runner's lock was deleted (now %r)" % (f.lock,))
    return p


def c_lock_cleanup_keeps_code(M, K, s):
    p, row = [], first_run_ledger(M, s)
    gone = {"0001": row, "0002": {"version": "0002", "name": "0002_gone.json", "checksum": "z", "status": "applied"}}
    f = Fake(docs=gone, raise_on=("DELETE", "/os_migrations/_doc/_lock"))
    expect("a failed lock release after an exit-4 condition", drive(M, s, {"0001_x.json": OK1}, f), 4, "has no file in the directory", p)
    if "could not be released" not in drive(M, s, {"0001_x.json": OK1}, Fake(docs=gone, raise_on=("DELETE", "/os_migrations/_doc/_lock")))[1]:
        p.append("the cleanup failure was not appended to the message")
    return p


def c_incomplete_read(M, K, s):
    p = []
    f = Fake(raise_on=("PUT", "/_snapshot/r"), raise_exc=lambda: http.client.IncompleteRead(b"x", 5))
    expect("a truncated body", drive(M, s, {"0001_x.json": SNAP}, f, guarded=True), 1, "outcome is UNKNOWN", p, status="started")
    return p


def c_malformed_count(M, K, s):
    p = []
    g = dict(REINDEX_DEL)
    for body in ({"count": "7"}, {"count": True}, [], {}):
        f = Fake({("GET", "/app-orders-000001/_count"): (200, body)})
        expect("a count answered %r" % (body,), drive(M, s, {"0001_x.json": g}, f, args=("--destructive", "--expect-docs", "10")), 1, "malformed answer", p, writes=0)
    return p


def c_malformed_ledger(M, K, s):
    p = []
    for body in ({"hits": {"hits": [], "total": "x"}}, {"hits": {"hits": [1], "total": {"value": 1}}}, {"hits": []}, []):
        f = Fake({("POST", "/os_migrations/_search"): (200, body)})
        expect("a ledger page %r" % (body,), drive(M, s, {"0001_x.json": OK1}, f), 1, "malformed answer", p, writes=0)
    return p


def c_malformed_ism_seq(M, K, s):
    p = []
    pol = POL31["ops"][0]["body"]["policy"]
    for body in (dict(policy=pol, _seq_no="1", _primary_term=1), dict(policy=pol, _seq_no=1), dict(policy=pol, _seq_no=True, _primary_term=1)):
        f = Fake({("GET", "/_plugins/_ism/policies"): (200, body)})
        expect("an ISM read answered %r" % ({k: v for k, v in body.items() if k != "policy"},), drive(M, s, {"0001_x.json": POL31}, f), 1, "nothing of this op was sent", p, writes=0, status="started")
    return p


def c_malformed_shards(M, K, s):
    p = []
    for body in ({"acknowledged": True, "_shards": "x"}, {"acknowledged": True, "_shards": {"failed": "0"}}, {"acknowledged": True, "_shards": {"failed": 1}}):
        expect("an answer %r" % (body,), drive(M, s, {"0001_x.json": SNAP}, Fake({("PUT", "/_snapshot"): (200, body)})), 1, "failed shards", p, writes=1, status="started")
    return p


def c_ack_strict(M, K, s):
    p = []
    for body in ({"acknowledged": "false"}, {"acknowledged": "true"}, {"acknowledged": 1}, {"acknowledged": None}, {}):
        expect("an answer %r" % (body,), drive(M, s, {"0001_x.json": SNAP}, Fake({("PUT", "/_snapshot"): (200, body)})), 1, "acknowledged is not the JSON boolean true", p, writes=1, status="started")
    expect("a create without shards_acknowledged", drive(M, s, {"0001_x.json": OK1}, Fake({("PUT", "/app-orders-000001"): (200, {"acknowledged": True})})), 1, "shards_acknowledged", p, writes=1, status="started")
    return p


def c_errors_strict(M, K, s):
    p = []
    for body in ({"acknowledged": True, "errors": "false"}, {"acknowledged": True, "errors": True}, {"acknowledged": True, "timed_out": "false"}):
        expect("an answer %r" % (body,), drive(M, s, {"0001_x.json": SNAP}, Fake({("PUT", "/_snapshot"): (200, body)})), 1, "is not the JSON boolean false", p, writes=1, status="started")
    return p


def c_failures_strict(M, K, s):
    p = []
    for body in ({"acknowledged": True, "failures": "none"}, {"acknowledged": True, "failures": True}, {"acknowledged": True, "failures": [1]}, {"acknowledged": True, "failed_indices": [1]}):
        expect("an answer %r" % (body,), drive(M, s, {"0001_x.json": SNAP}, Fake({("PUT", "/_snapshot"): (200, body)})), 1, "errors / failures / a timeout", p, writes=1, status="started")
    return p


def c_bounded_read(M, K, s):
    p, opened = [], []
    d = tempfile.mkdtemp(dir=s)
    os.makedirs(d + "/migrations")
    os.makedirs(d + "/schemas")
    with open(d + "/schemas/big.json", "wb") as fh:
        fh.truncate(3 << 20)
    open(d + "/migrations/0001_x.json", "w").write(json.dumps({"description": "x", "ops": [{"method": "PUT", "path": "/app-orders-000001", "body_file": "schemas/big.json"}]}))
    real = open
    M.open = lambda path, *a, **k: (opened.append(str(path)) if str(path).endswith("big.json") else None, real(path, *a, **k))[1]
    err = io.StringIO()
    try:
        with contextlib.redirect_stderr(err):
            M.load(d, d + "/migrations/0001_x.json")
        p.append("an oversized body_file was loaded")
    except SystemExit as e:
        if e.code != 2 or "too large" not in err.getvalue():
            p.append("exit %r / %r instead of a size refusal" % (e.code, err.getvalue()[-80:]))
    finally:
        del M.open
    if opened:
        p.append("the oversized body_file was opened (read whole) before its size was checked")
    return p


RUNNER = {n[2:]: f for n, f in list(globals().items()) if n.startswith("c_") and callable(f)}
RMUT = [  # (case, [(file, old, new), ...], the ONE exception type a traceback out of the mutated runner may be, or None when none may escape)
    ('empty_dir', [(MG, 'if not files:', 'if False:')], None),
    ('dir_entry', [(MG, 'if os.path.islink(p) or not os.path.isfile(p):', 'if False:')], None),
    ('stray', [(MG, 'files = [n for n in names if n != "README.md"]', 'files = [n for n in names if FILE_RE.fullmatch(n)]')], None),
    ('body_file', [(MG, 'if "body" in op or not isinstance(op["body_file"], str):', 'if not isinstance(op["body_file"], str):')], None),
    ('ledger_deleted', [(MG, 'for ver, row in sorted(led.items()):', 'for ver, row in []:')], None),
    ('ledger_name', [(MG, 'or row.get("name") != planned[ver]', 'or False')], None),
    ('ledger_status', [(MG, 'row.get("status") not in ("started", "applied")', 'False')], None),
    ('ledger_partial', [(MG, 'if total > len(led):', 'if False:')], None),
    ('ack_false', [(MG, 'if kind in ACK_KINDS and r.get("acknowledged") is not True or "acknowledged" in r and r["acknowledged"] is not True:', 'if False:')], None),
    ('ack_false', [(MG, 'if kind == "create_index" and r.get("shards_acknowledged") is not True or "shards_acknowledged" in r and r["shards_acknowledged"] is not True:', 'if False:')], None),
    ('reindex_failures', [(MG, 'if kind == "reindex" and (r.get("failures") != [] or r.get("timed_out") is not False):', 'if False:'), (MG, 'if "failures" in r and r["failures"] != [] and r["failures"] is not False:', 'if False:')], None),
    ('non_json_200', [(MG, 'return "the answer is not a JSON object"', 'return None')], None),
    ('unreadable', [(MG, 'if s not in (200, 404):', 'if False:')], None),
    ('oserror', [(MG, 'except (OSError, http.client.HTTPException) as e:  # URLError, a timeout', 'except KeyError as e:  # URLError, a timeout')], 'OSError,ResponseRefused,DeadlineExceeded,ResponseTruncated'),

    ('redirect', [(OC, 'build_opener(_NoRedirect, ', 'build_opener(')], None),
    ('client_url', [(OC, 'raise SystemExit("osclient: the url must be https://host[:port] with no userinfo, path or query")', 'pass')], None),
    ('client_path', [(OC, 'raise ValueError("osclient: refusing method', 'print("osclient: refusing method')], None),
    ("incomplete_read", [(MG, "except (OSError, http.client.HTTPException) as e:  # URLError", "except OSError as e:  # URLError")], "IncompleteRead"),
    ("malformed_count", [(MG, 'n = shape(r2, ("count", int))', "n = 0")], None),
    ("malformed_ledger", [(MG, 'hits, total = shape(r, ("hits", dict), ("hits", list)), shape(r, ("hits", dict), ("total", dict), ("value", int))', "hits, total = [], 0")], None),
    ("malformed_ism_seq", [(MG, 'shape(r, ("_seq_no", int))', 'int(r["_seq_no"])')], None),
    ("malformed_shards", [(MG, 'if not isinstance(sh, dict) or ("failed" in sh and (type(sh["failed"]) is not int or sh["failed"] != 0)):', "if False:")], None),
    ("ack_strict", [(MG, 'if kind in ACK_KINDS and r.get("acknowledged") is not True or "acknowledged" in r and r["acknowledged"] is not True:', 'if r.get("acknowledged") is False:')], None),
    ("ack_strict", [(MG, 'if kind == "create_index" and r.get("shards_acknowledged") is not True or "shards_acknowledged" in r and r["shards_acknowledged"] is not True:', 'if r.get("shards_acknowledged") is False:')], None),
    ("errors_strict", [(MG, "if k in r and r[k] is not False:", "if r.get(k) is True:")], None),
    ("failures_strict", [(MG, 'if "failures" in r and r["failures"] != [] and r["failures"] is not False:', 'if r.get("failures") is True:')], None),
    ("failures_strict", [(MG, 'if "failed_indices" in r and r["failed_indices"] != []:', "if False:")], None),
    ("lock_stolen", [(MG, '"/%s/_doc/_lock?if_seq_no=%d&if_primary_term=%d&refresh=true" % (LEDGER, own[0], own[1])', '"/%s/_doc/_lock?refresh=true" % LEDGER')], None),
    ("lock_ours", [(MG, '"/%s/_doc/_lock?if_seq_no=%d&if_primary_term=%d&refresh=true" % (LEDGER, own[0], own[1])', '"/%s/_doc/_lock?refresh=true" % LEDGER')], None),
    ("lock_cleanup_keeps_code", [(MG, "raise first", "return 1")], None),
    ("bounded_read", [(MG, "b = _bounded(bf)", 'b = open(bf, "rb").read()')], None),
    ("client_drip_header", [(OC, "if done.wait(self.deadline):", "if True:")], None),
    ("client_drip_body", [(OC, "if done.wait(self.deadline):", "if True:"), (OC, "if time.monotonic() > end:", "if False:")], None),
    ("client_no_resend", [(OC, "except urllib.error.URLError as e:", "except (OSError, http.client.HTTPException) as e:"), (OC, "if not isinstance(e.reason, ConnectionRefusedError) or attempt == 3:", "if attempt == 3:")], None),
    ("client_oversize", [(OC, 'if cl is not None and cl.strip().isdigit() and int(cl) > self.max_bytes:', "if False:"), (OC, "if len(buf) > self.max_bytes:", "if False:")], None),
    ("client_oversize", [(OC, "if len(buf) > self.max_bytes:", "if False:")], None),
    ("client_race_forced", [(OC, "self._tl = threading.local()", "self._shared = {'sock': None}; self._tl = threading.local()"), (OC, 'holder = {"sock": None}  # this call', 'holder = self._shared  # this call')], None),
    ("client_truncated", [(OC, 'if not announced.strip().isdigit() or int(announced) != len(buf):', "if False:")], None),
]


def unit_copy(src, dst):
    for part in ("bootstrap", "conf"):
        shutil.copytree(os.path.join(src, "opensearch", part), os.path.join(dst, "opensearch", part))
    return os.path.join(dst, "opensearch", "bootstrap")


def run_case(bootstrap, name, scratch):
    r = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), "case", bootstrap, name, scratch], capture_output=True, text=True, timeout=100)
    try:
        return r.returncode, json.loads(r.stdout.strip().splitlines()[-1]), r.stderr
    except (ValueError, IndexError):
        return r.returncode, None, r.stderr


def judge(row, rc, out, err, expect_exc):
    """-> ("killed"|"survived", detail) when the mutated copy RAN TO A VERDICT, else ("harness", why). A verdict needs: the case process finished, and every
    exception the runner let escape is the ONE named type of the row (a SyntaxError / NameError from a broken substitution is a harness failure, not a kill)."""
    if rc != 0 or out is None:
        return "harness", "the case process crashed (%s)" % err[-160:].replace("\n", " ")
    allowed = set((expect_exc or "").split(",")) - {""}
    stray = [t for t in out["tb"] if t not in allowed]
    if stray:
        return "harness", "an unexpected exception escaped the runner: %s" % sorted(set(stray))[0]
    if allowed and not set(out["tb"]) & allowed:
        return "survived", "the named exception %s did not occur" % sorted(allowed)[0]
    if out["problems"]:
        return "killed", out["problems"][0][:90]
    return "survived", "the case stayed green"


def count():
    return len(CHECKS) * 2 + 2 + 3 + len(RUNNER) + len(RMUT)


def apply_row(work, pristine, tag, subs):
    u = os.path.join(work, tag)
    boot = unit_copy(pristine, u)
    changed = False
    for rel, old, new in subs:
        before = open(os.path.join(u, rel)).read()
        sub(os.path.join(u, rel), old, new)
        changed = changed or open(os.path.join(u, rel)).read() != before
    return boot, changed


def run(check, pristine, work, mf):
    jobs = [(c[0], c[1], c[2], c[3], False) for c in CHECKS] + [(EMPTY_DIR[0], {}, EMPTY_DIR[1], EMPTY_DIR[2], True)]
    with concurrent.futures.ThreadPoolExecutor(4) as ex:
        futs = [ex.submit(check_case, check, pristine, work, mf, *j) for j in jobs]
        for f in futs:
            for line in f.result():
                print(line)
    row = next(c for c in CHECKS if c[0] == "b120_delete_body")  # the self-check of the check-driven rows: a no-op "un-fix" must be reported as NOT having removed the refusal
    lines = check_case(check, pristine, work, mf, "b123_selfcheck_noop", row[1], row[2], [(CL, 'bad("a DELETE carries no body")', 'bad("a DELETE carries no body")')])
    print("ok  b123_check_selfcheck_noop -> a no-op edit that applies is reported as survived (the refusal stayed)" if len(lines) == 2 and lines[0].startswith("ok") and "stayed" in lines[1] else "BAD b123_check_selfcheck_noop: %s" % lines)
    # the runner part: every item below is independent (its own copy under work/, its own case process) and prints ONE group of lines, so the items run
    # in a pool and are printed in submission order (one item's output never interleaves with another's); the order of the printed lines is the old order.
    boot = unit_copy(pristine, os.path.join(work, "unit_green"))
    cboot, _ = apply_row(work, pristine, "unit_mut_control", [])
    nboot, _ = apply_row(work, pristine, "unit_mut_noop", [(MG, "if not files:", "if not files:")])

    def runner_green(name):
        rc, out, err = run_case(boot, name, tempfile.mkdtemp(dir=work))
        if rc != 0 or out is None:
            return ["BAD runner_%s: the case crashed (a harness failure): %s" % (name, err[-200:].replace("\n", " "))]
        if out["problems"] or out["tb"]:
            return ["BAD runner_%s: the runner misbehaved: %s %s" % (name, "; ".join(out["problems"])[:300], out["tb"])]
        return ["ok  runner_%s -> the runner behaves" % name]

    def control_case(name):  # an unmutated copy in the same placement as every mutant must give the right verdict on EVERY case, else the harness itself is broken
        rc, out, err = run_case(cboot, name, tempfile.mkdtemp(dir=work))
        v = judge(name, rc, out, err, None)
        return None if v[0] == "survived" else "%s: %s %s" % (name, v[0], v[1])

    def selfcheck_noop():  # an edit that applies and changes nothing must be reported as SURVIVED, or a mutation row could never fail
        rc, out, err = run_case(nboot, "empty_dir", tempfile.mkdtemp(dir=work))
        v = judge("noop", rc, out, err, None)
        return ["ok  runner_mut_selfcheck_noop -> a no-op edit that applies is reported as survived" if v[0] == "survived" else "BAD runner_mut_selfcheck_noop: a no-op edit was judged %s (%s)" % v]

    def runner_mut(i, name, subs, exc):
        mboot, changed = apply_row(work, pristine, "unit_mut%d" % i, subs)
        if not changed:
            return ["BAD runner_mut_%s#%d: the un-fix changed nothing" % (name, i)]
        rc, out, err = run_case(mboot, name, tempfile.mkdtemp(dir=work))
        v = judge(name, rc, out, err, exc)
        if v[0] == "killed":
            print("MUTATION-RED: runner_mut_%s#%d" % (name, i))
            return ["ok  runner_mut_%s#%d -> RED without the guard: %s" % (name, i, v[1])]
        if v[0] == "harness":
            return ["BAD runner_mut_%s#%d: a harness failure, not a kill: %s" % (name, i, v[1])]
        return ["BAD runner_mut_%s#%d: the mutant SURVIVED (%s)" % (name, i, v[1])]

    with concurrent.futures.ThreadPoolExecutor(4) as ex:
        greens = [ex.submit(runner_green, n) for n in sorted(RUNNER)]
        ctrls = [ex.submit(control_case, n) for n in sorted(RUNNER)]
        noop = ex.submit(selfcheck_noop)
        muts = [ex.submit(runner_mut, i, *r) for i, r in enumerate(RMUT)]
        for g in greens:
            for line in g.result():
                print(line)
        broken = [b for b in (c.result() for c in ctrls) if b]
        print(("ok  runner_mut_control -> an unmutated copy in the mutants' placement is green on all %d cases" % len(RUNNER)) if not broken else "BAD runner_mut_control: the mutation harness is broken: %s" % "; ".join(broken)[:300])
        for line in noop.result():
            print(line)
        for m in muts:
            for line in m.result():
                print(line)


if __name__ == "__main__":
    if sys.argv[1] == "count":
        print(count())
    elif sys.argv[1] == "run":
        run(*sys.argv[2:5], sys.argv[5] == "1")
    elif sys.argv[1] == "case":
        boot, name, scratch = sys.argv[2:5]
        sys.dont_write_bytecode = True
        sys.path.insert(0, boot)
        import migrate as M
        import classify as K
        probs = RUNNER[name](M, K, scratch)
        print(json.dumps({"problems": probs, "tb": TB}))
PYB
B120_N=$(python3 -I "$T/b120_cases.py" count) || { echo "BAD b120: the case driver cannot count"; exit 1; }
if [ "${SELFTEST_COUNT_ONLY:-}" = 1 ]; then echo "would run: $(( $(grep -c . <<<"$MUTS") + $(grep -c . <<<"$SIBS") + $(grep -c . <<<"$GREENS") + $(grep -c . <<<"$ALERTGREENS") + 4 + DRILL_N + B120_N + 1 )) ok"; exit 0; fi   # + the count-hook case
# the case driver is the longest single mechanism (its runner part is ~110 child processes), so it starts FIRST and the bash cases below fill the other CPU
mkdir -p "$T/m" "$T/b120work"
{ python3 -I "$T/b120_cases.py" run "$CHECK" "$T/pristine" "$T/b120work" "$([ "${#MF[@]}" -gt 0 ] && echo 1 || echo 0)" || echo "BAD b120: the case driver crashed"
} >"$T/m/b120.res" 2>&1 &
run_green() {  # run_green NAME OLD NEW
  local d=$T/m/$1 out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  sub "$d/opensearch/gates/restore_drill.py" "$2" "$3" || { echo "BAD $1: the respelling could not be applied"; return 1; }
  out=$(bash "$CHECK" --root "$d" ${MF[@]+"${MF[@]}"} 2>&1)
  if [ "$out" = "FAIL 0" ]; then echo "ok  $1 -> an honest spelling stays green"; else echo "BAD $1: an honest spelling turned red: $(head -c 200 <<<"$out")"; return 1; fi
}
while IFS='|' read -r name old new; do [ -n "$name" ] || continue; { eval "run_green $name $old $new"; } >"$T/m/$name.res" 2>&1 & done <<<"$GREENS"
while IFS='|' read -r name old new; do [ -n "$name" ] || continue; run_green_t "$name" "$old" "$new" >"$T/m/$name.res" 2>&1 & done <<<"$ALERTGREENS"
# a migrate.py that does not parse gives ONE 'does not parse' finding from the token rule and no "lost <token>" cascade (the loader rule reports its own, separate load failure)
run_parse() {
  local d=$T/m/parse_one_finding out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  sub "$d/opensearch/bootstrap/migrate.py" 'import argparse' 'import argparse\ndef (' || { echo "BAD parse_one_finding: the mutation could not be applied"; return 1; }
  out=$(bash "$CHECK" --root "$d" ${MF[@]+"${MF[@]}"} 2>&1)
  if [ "$(grep -cF 'migrate.py does not parse' <<<"$out")" = 1 ] && ! grep -qF ' lost ' <<<"$out"; then echo "ok  parse_one_finding -> one 'does not parse' finding, no lost-token cascade"; else echo "BAD parse_one_finding: $(head -c 300 <<<"$out")"; return 1; fi
}
run_parse >"$T/m/parse_one_finding.res" 2>&1 &
# the REAL locks (not the copy with LOCKDATE): red when either is older than 365 days, so a stale real lock is still caught
run_real_lock() { local out; out=$(bash "$CHECK" --root "$MOD" ${MF[@]+"${MF[@]}"} 2>&1); if [ "$out" = "FAIL 0" ]; then echo "ok  real_lock_fresh -> the real image.lock files are not stale"; else echo "BAD real_lock_fresh: $(head -c 200 <<<"$out")"; return 1; fi; }
run_real_lock >"$T/m/real_lock_fresh.res" 2>&1 &
ctl=$(bash "$CHECK" --root "$T/pristine" ${MF[@]+"${MF[@]}"} 2>&1); [ "$ctl" = "FAIL 0" ] && echo "ok  control is green" || echo "BAD control: $ctl"
run_sib() {  # run_sib NAME RELPATH LINE: the pristine unit plus one offending file in a sibling directory must stay green
  local d=$T/m/$1 out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"; mkdir -p "$d/$(dirname "$2")"; printf '%s\n' "$3" > "$d/$2"
  out=$(bash "$CHECK" --root "$d" 2>&1)  # no --manifest: a monorepo carries no module.json, and root scripts/ is other modules' files
  if [ "$out" = "FAIL 0" ]; then echo "ok  $1 -> a sibling's $(basename "$2") does not turn the unit red"; else echo "BAD $1: a sibling file turned the unit red: $(head -c 200 <<<"$out")"; return 1; fi
}
while IFS='|' read -r name rel line; do [ -n "$name" ] && { run_sib "$name" "$rel" "$line" >"$T/m/$name.res" 2>&1 & }; done <<<"$SIBS"
# STALE edges, TIGHT. The check's rule (opensearch-check.sh, IMAGE-PIN): age = UTC today - verified_utc in whole days; STALE iff age > 365. So 365 days ago is the
# LAST day that must stay green (stale_edge_under) and 366 the FIRST that must be red (stale_edge_over, in MUTS). Both are computed from today in UTC by utc_minus
# (python3 datetime, the same clock the check reads; no GNU/BSD date, so it runs on Linux and macOS). Assumption: the check and this suite run within the same UTC
# day; a run straddling 00:00 UTC can flip an edge once (rerun). Their anchor is LOCKDATE (see CLOCK above), not the real lock's literal.
run_fresh() {
  local d=$T/m/stale_edge_under out; mkdir -p "$d"; cp -R "$T/pristine/." "$d/"
  sub "$d/opensearch/image.lock" "verified_utc = $LOCKDATE" "verified_utc = $(utc_minus 365)" || { echo "BAD stale_edge_under: the mutation could not be applied"; return 1; }
  out=$(bash "$CHECK" --root "$d" ${MF[@]+"${MF[@]}"} 2>&1)
  if [ "$out" = "FAIL 0" ]; then echo "ok  stale_edge_under -> a lock 365 days old (the last day inside the limit) is not STALE"; else echo "BAD stale_edge_under: a lock inside the limit turned red: $(head -c 200 <<<"$out")"; return 1; fi
}
run_fresh >"$T/m/stale_edge_under.res" 2>&1 &
N=0
while IFS='|' read -r name rule msg cmd; do
  [ -n "$name" ] || continue
  while [ "$(jobs -r | wc -l)" -ge 4 ]; do sleep 0.2; done   # no `wait -n`: bash 3.2 has none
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
_drill = drill
def drill():  # a mutated drill that crashed, hung or does not parse is no evidence the case went red: end the driver before any ok / MUTATION-RED line
    rc, o = _drill()
    if expect != "green" and (rc == 99 or "Traceback" in o or "SyntaxError" in o): raise SystemExit("mutated drill crashed, hung or does not parse (a crash is not a rule break): " + o[-160:].replace("\n", " "))
    return rc, o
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
    if expect != "green" and bad: print("MUTATION-RED: %s_%s" % (label, name))
PYD
  mkdrill() { local d="$T/dm/$1"; mkdir -p "$d/gates" "$d/bootstrap" "$d/conf"; cp "$MOD/opensearch/gates/restore_drill.py" "$d/gates/"; cp "$MOD/opensearch/bootstrap/osclient.py" "$d/bootstrap/"; cp "$MOD/opensearch/conf/migration-limits.json" "$d/conf/"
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
[ "$(grep -c '^ok' "$T/m/b120.res")" -eq "$B120_N" ] || echo "BAD b120_count: $(grep -c '^ok' "$T/m/b120.res") of $B120_N cases are ok" >>"$T/m/b120.res"
cat "$T"/m/*.res | sort
OK=$(cat "$T"/m/*.res | grep -c '^ok'); BAD=$(cat "$T"/m/*.res | grep -c '^BAD')
[ "$ctl" = "FAIL 0" ] && OK=$((OK + 1)) || BAD=$((BAD + 1))
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run reported, itself included
_hook=$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
if [ "$_hook" = "$((OK + BAD + 1))" ]; then OK=$((OK + 1)); echo "ok selftest-count: the count hook equals this run, every case reported once"
else BAD=$((BAD + 1)); echo "BAD selftest-count: hook says '$_hook', this run reported $((OK + BAD))"; fi
SK=0; [ "${#MF[@]}" -gt 0 ] || SK=1; [ "$DRILL_N" -gt 0 ] || SK=$((SK + 6))
echo "$OK ok, $BAD failed, $SK skipped"
[ "$BAD" -eq 0 ]
