#!/usr/bin/env bash
# opensearch-live-mutants.sh - MANUAL lane (needs Docker, about 2 min per mutant; not in the default gate). Each mutant is applied to a COPY of the
# module; the copy's hermetic pre-flight (scripts/opensearch-check.sh) is replaced by a stub in THAT COPY ONLY, so the live probes alone must go red.
# Usage: opensearch-live-mutants.sh [name ...]   (default: all)   Prints `mutants N, each RED: K`; exits non-zero when one survives.
set -uo pipefail
MOD=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/os-mut.XXXXXX"); PROJS=""
teardown() {  # remove the containers, networks and volumes of the compose projects THIS script started (by project label), nothing else
  local p
  for p in $PROJS; do
    docker ps -aq --filter "label=com.docker.compose.project=$p" | xargs docker rm -f >/dev/null 2>&1
    docker network ls -q --filter "label=com.docker.compose.project=$p" | xargs docker network rm >/dev/null 2>&1
    docker volume ls -q --filter "label=com.docker.compose.project=$p" | xargs docker volume rm >/dev/null 2>&1
  done
}
trap 'teardown; rm -rf "$T"' EXIT
sub() { python3 -I - "$@" <<'PY'
import sys
f, old, new = sys.argv[1:4]
s = open(f).read()
if old not in s: sys.exit("mutation anchor not found in %s: %s" % (f, old))
open(f, "w").write(s.replace(old, new.replace("\\n", "\n"), 1))
PY
}
MUTANTS="b1_command b2_roles_enabled b3_snapshot_wide b4_alias_remove b5_template_diff b6_ism_loss w1_guard_object b1_ism_perm b2_value_unchecked i3_restart_mid_run"
# shellcheck disable=SC2016
mutate() {  # mutate NAME DIR
  case $1 in
    b1_command) sub "$2/opensearch/compose.yml" '    mem_limit: 1536m' '    command: ["opensearch","-Eplugins.security.disabled=true"]\n    mem_limit: 1536m';;
    i3_restart_mid_run) sub "$2/scripts/opensearch-live.sh" 'NX=$(printf' 'D restart opensearch >/dev/null 2>&1; sleep 5; PORT=$(D port opensearch 9200 | head -1 | sed "s/.*://"); URL=https://127.0.0.1:$PORT\nfor _ in $(seq 1 25); do [ "$(req monitor GET /_cluster/health)" = 200 ] && break; sleep 3; done\nNX=$(printf';;
    b2_roles_enabled) sub "$2/opensearch/conf/opensearch.yml" 'plugins.security.restapi.roles_enabled: []' 'plugins.security.restapi.roles_enabled: ["app_rw"]';;
    b3_snapshot_wide) sub "$2/opensearch/bootstrap/security/roles.yml" '["indices:data/read/*", "indices:monitor/*"]' '["indices:*"]';;
    b4_alias_remove) sub "$2/opensearch/bootstrap/classify.py" '            if k == "remove":' '            if False:';;
    b5_template_diff) sub "$2/opensearch/bootstrap/classify.py" '    if old is None:
        return None
    ot' '    if True:
        return None
    ot';;
    b6_ism_loss) sub "$2/opensearch/bootstrap/classify.py" '    nmin = ism_paths(new["policy"])' '    return None\n    nmin = ism_paths(new["policy"])';;
    w1_guard_object) sub "$2/opensearch/bootstrap/migrate.py" 'if g.get("index") != tgt:' 'if False:';;
    b1_ism_perm) sub "$2/opensearch/bootstrap/security/roles.yml" 'allowed_actions: ["indices:admin/opensearch/ism/managedindex"]' 'allowed_actions: ["indices:data/read/*"]';;
    b2_value_unchecked) sub "$2/opensearch/bootstrap/classify.py" '        check_settings(name, kind, b)  # the VALUES' '        pass  # the VALUES';;
    *) echo "unknown mutant $1"; return 1;;
  esac
}
SEL=${*:-$MUTANTS}; N=0; K=0
for m in $SEL; do
  N=$((N + 1)); d=$T/$m; mkdir -p "$d"; cp -R "$MOD/." "$d/"; echo "START $m ($(date +%H:%M:%S), deadline ${OS_MUT_DEADLINE:-420}s)"
  mutate "$m" "$d" || { echo "BAD $m: mutation not applied"; continue; }
  printf '#!/bin/sh\necho "FAIL 0 (pre-flight stub of the mutant copy)"\nexit 0\n' >"$d/scripts/opensearch-check.sh"
  P="oslm$$n$N"; PROJS="$PROJS $P"
  # the live run gets its OWN process group (set -m) so a deadline kills it, its sampler and its helpers together; the deadline is polled, not waited on
  set -m
  OS_LIVE_PROJECT=$P OS_LIVE_ROOT=$d bash "$d/scripts/opensearch-live.sh" >"$T/$m.log" 2>&1 &
  lp=$!
  set +m
  end=$(( $(date +%s) + ${OS_MUT_DEADLINE:-420} ))
  while kill -0 "$lp" 2>/dev/null; do
    if [ "$(date +%s)" -ge "$end" ]; then
      touch "$T/$m.timeout"; kill -TERM -- "-$lp" 2>/dev/null; sleep 3; kill -KILL -- "-$lp" 2>/dev/null; break
    fi
    sleep 2
  done
  wait "$lp" 2>/dev/null; rc=$?
  teardown
  if [ -e "$T/$m.timeout" ]; then echo "SURVIVED $m: timed out after ${OS_MUT_DEADLINE:-420}s (a hang is not a RED); last line: $(tail -n 1 "$T/$m.log" | cut -c1-120)"; continue; fi
  need=""; case $m in b1_ism_perm) need="plugin denial of indices:admin/opensearch/ism/managedindex";; i3_restart_mid_run) need="never restarted";; esac
  if [ -n "$need" ] && ! grep -q "^FAIL.*$need" "$T/$m.log"; then echo "SURVIVED $m: the specific probe '$need' did not go red (rc=$rc)"; continue; fi
  if [ "$rc" -ne 0 ] && grep -qE '^(FAIL|live:.* [1-9][0-9]* FAIL)' "$T/$m.log"; then K=$((K + 1)); echo "RED $m: $(grep -m1 '^FAIL' "$T/$m.log" | cut -c1-160)"; else echo "SURVIVED $m (rc=$rc)"; fi
done
echo "mutants $N, each RED: $K"
[ "$N" -eq "$K" ]
