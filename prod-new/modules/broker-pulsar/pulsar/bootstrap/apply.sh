#!/usr/bin/env bash
# apply.sh - the ADMIN step: tenants, namespaces (retention, backlog quota, TTL, dedup, schema policy), topics, schemas
# and the per-role grants, from namespaces/namespaces.json. Runs ONE `pulsar-shell -f` session (one JVM, ~15 s instead
# of one JVM per command) inside the broker container as the bootstrap-admin superuser (conf/client.conf).
# Idempotent: `create` of an existing object answers "already exist" and is tolerated; every `set-*` and
# `grant-permission` overwrites with the spec's value. App roles never run this.
# Doc: https://pulsar.apache.org/docs/4.2.x/administration-pulsar-shell/ (pulsar-shell -f, `admin <pulsar-admin args>`)
# Usage: PULSAR_CONTAINER=<container id> bash bootstrap/apply.sh
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
plan=$here/../scripts/pulsar_plan.py; spec=$here/namespaces/namespaces.json
c=${PULSAR_CONTAINER:?set PULSAR_CONTAINER to the broker container}
# the schema files go in over stdin: the container's filesystem is read-only and /tmp is a tmpfs `docker cp` cannot reach
docker exec "$c" mkdir -p /tmp/schemas </dev/null || { echo "apply: FAIL 1 (container not reachable)"; exit 1; }
while IFS=$'\t' read -r _ f; do
  docker exec -i "$c" sh -c 'cat > "/tmp/schemas/$0"' "$(basename "$f")" <"$here/$f" || { echo "FAIL    copy $f"; exit 1; }
done < <(python3 -I "$plan" schemas "$spec" | sort -u -t$'\t' -k2,2)
script=$({ python3 -I "$plan" plan "$spec" | cut -f2; python3 -I "$plan" schemas "$spec" | awk -F'\t' '{n=split($2,a,"/"); print "schemas upload -f /tmp/schemas/" a[n] " " $1}'; } | sed 's/^/admin /')
want=$(printf '%s\n' "$script" | wc -l | tr -d ' ')
out=$(printf '%s\n' "$script" | docker exec -i -e HOME=/tmp "$c" bin/pulsar-shell -np -f /dev/stdin 2>&1)
ran=$(printf '%s\n' "$out" | grep -c 'Executing admin')
# an error prints `Reason: <text>`; an already-existing object is the idempotent case
fails=$(printf '%s\n' "$out" | grep '^Reason:' | grep -vc 'already exist')
[ "$ran" -eq "$want" ] || { echo "FAIL    shell ran $ran of $want commands"; fails=$((fails+1)); }
printf '%s\n' "$out" | grep -E '^Reason:|Executing admin' | grep -v 'already exist' | sed 's/^\[[0-9]*\/[0-9]*\] //' | tail -n 60
echo "apply: $ran/$want commands, FAIL $fails"
[ "$fails" -eq 0 ]
