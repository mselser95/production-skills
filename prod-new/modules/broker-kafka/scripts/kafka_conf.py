#!/usr/bin/env python3
"""kafka_conf.py - values.yaml is the ONE source of truth for the four .properties files; they are GENERATED.

  kafka_conf.py render <values.yaml> <role>     canonical `key=value` text of one role (sorted, no comments)
  kafka_conf.py write  <values.yaml> <conf-dir>  regenerate the four files
  kafka_conf.py verify <repo-root>               rules on the DATA + the shipped files must be BYTE-IDENTICAL to the render

Why: a hand-written .properties file has several spellings (`k=v`, `k = v`, `k:v`, `k v`) and the LAST value wins, so a regex
over the text is not the same parser as Kafka's. Here the data is loaded strictly (a duplicate key, a non-string value or an
unknown role is an error), the rules run on the data, and the file is only accepted if it equals what the generator writes.

RULES (each prints `FAIL <ID>: ...`): CONF-LOAD, CONF-KEY (allowlist per role), CONF-GEN (byte compare), CONF-PIN (pinned security
values), CONF-PLAIN, CONF-SASL (mechanisms exactly SCRAM-SHA-512), CONF-CLIENTAUTH (every SSL-only listener requires client auth),
CONF-PROD (RF 3, min ISR 2, 3 distinct quorum voters), CONF-ROLES, CONF-SECRET.

CWE-59 (docs/adr/0007-safe-file-writes.md, proposed): every read, directory listing and write of a tree file goes through
_safe, which refuses a path whose directory resolves outside the root and a path that is itself a symlink; a refusal prints
one line on stderr and exits 1 (no traceback).
ACCEPTED RESIDUAL: a check-then-write race (a directory swapped for a symlink between _safe and mkstemp/os.replace) is NOT
closed. Winning it needs a CONCURRENT process running as the same user; the threat model is a static malicious branch, and
a same-uid process can already rewrite this script. See ADR-0007.
ACCEPTED RESIDUAL: a hard link to a file outside the root is accepted as a read input: it cannot be told apart from a
regular file, and the input is only read. An existing non-regular path (FIFO, directory) is refused before any open.
"""
import os
import re
import stat
import sys
import tempfile
import yaml

ROLES = ("dev", "broker", "controller", "client-admin")
FILES = {"dev": "server.dev.properties", "broker": "server.broker.properties",
         "controller": "server.controller.properties", "client-admin": "client-admin.properties"}
PIN = {"allow.everyone.if.no.acl.found": "false",
       "authorizer.class.name": "org.apache.kafka.metadata.authorizer.StandardAuthorizer",
       "super.users": "User:admin;User:CN=kafka", "auto.create.topics.enable": "false",
       "unclean.leader.election.enable": "false", "ssl.enabled.protocols": "TLSv1.3,TLSv1.2"}
PIN_ALL = {"config.providers": "directory",
           "config.providers.directory.class": "org.apache.kafka.common.config.provider.DirectoryConfigProvider"}
JAAS_SERVER = "org.apache.kafka.common.security.scram.ScramLoginModule required;"
JAAS_ADMIN = re.compile(r'org\.apache\.kafka\.common\.security\.scram\.ScramLoginModule required username="admin" password="\$\{directory:/run/secrets:kafka_admin_password\}";')
REF = re.compile(r"\$\{directory:/run/secrets:(kafka_admin_password|kafka_tls_password|kafka_exporter_password)\}")
SECRET_KEYS = ("ssl.keystore.password", "ssl.truststore.password")
COMMON = set(PIN) | {"process.roles", "node.id", "controller.quorum.bootstrap.servers", "controller.listener.names", "listeners",
                     "listener.security.protocol.map", "config.providers", "config.providers.directory.class", "ssl.keystore.type",
                     "ssl.keystore.location", "ssl.keystore.password", "ssl.truststore.type", "ssl.truststore.location",
                     "ssl.truststore.password", "ssl.client.auth", "listener.name.controller.ssl.client.auth",
                     "listener.name.broker.ssl.client.auth", "log.dirs"}
BROKERISH = {"advertised.listeners", "inter.broker.listener.name", "sasl.enabled.mechanisms",
             "listener.name.client.scram-sha-512.sasl.jaas.config", "delete.topic.enable", "num.partitions",
             "group.initial.rebalance.delay.ms", "default.replication.factor", "min.insync.replicas",
             "offsets.topic.replication.factor", "transaction.state.log.replication.factor", "transaction.state.log.min.isr",
             "share.coordinator.state.topic.replication.factor", "share.coordinator.state.topic.min.isr"}
ALLOW = {"dev": COMMON | BROKERISH, "broker": COMMON | BROKERISH | {"broker.rack"}, "controller": COMMON,
         "client-admin": {"security.protocol", "sasl.mechanism", "config.providers", "config.providers.directory.class",
                          "sasl.jaas.config", "ssl.truststore.type", "ssl.truststore.location", "ssl.truststore.password"}}


# The compose files, pinned BY VALUE: each file must parse (no anchors, aliases, merge keys, duplicate keys) to EXACTLY this
# structure. Any extra service, env_file, extends, profiles, command, entrypoint, volume, mount or env var is a difference.
EXPECT_COMPOSE = {'compose.yml': {'name': '${KAFKA_PROJECT:-pskafka}',
                 'services': {'kafka': {'image': '@kafka',
                                        'container_name': '${KAFKA_PROJECT:-pskafka}-kafka',
                                        'hostname': 'kafka',
                                        'user': '${KAFKA_UID:-1000}:${KAFKA_GID:-1000}',
                                        'entrypoint': ['/bin/sh', '/entrypoint.sh'],
                                        'environment': {'CLUSTER_ID': '${KAFKA_CLUSTER_ID:-MkU3OEVBNTcwNTJENDM2Qk}',
                                                        'KAFKA_HEAP_OPTS': '-Xms384m -Xmx384m',
                                                        'LOG_DIR': '/tmp/logs'},
                                        'ports': ['127.0.0.1:9092:9092'],
                                        'volumes': ['./conf:/etc/kafka/conf:ro',
                                                    './tls:/etc/kafka/tls:ro',
                                                    './bootstrap/entrypoint.sh:/entrypoint.sh:ro'],
                                        'secrets': ['kafka_admin_password', 'kafka_tls_password', 'kafka_exporter_password'],
                                        'read_only': True,
                                        'tmpfs': ['/tmp',
                                                  '/var/lib/kafka/data:uid=${KAFKA_UID:-1000},gid=${KAFKA_GID:-1000},mode=0700,size=512m'],
                                        'cap_drop': ['ALL'],
                                        'security_opt': ['no-new-privileges:true'],
                                        'pids_limit': 800,
                                        'cpus': 1,
                                        'mem_limit': '1g',
                                        'healthcheck': {'test': ['CMD-SHELL',
                                                                 'KAFKA_OPTS= KAFKA_HEAP_OPTS=-Xmx128m '
                                                                 '/opt/kafka/bin/kafka-broker-api-versions.sh --bootstrap-server '
                                                                 'kafka:9092 --command-config /etc/kafka/conf/client-admin.properties '
                                                                 '>/dev/null 2>&1'],
                                                        'interval': '10s',
                                                        'timeout': '20s',
                                                        'retries': 12,
                                                        'start_period': '20s'}}},
                 'secrets': {'kafka_admin_password': {'file': './secrets/kafka_admin_password'},
                             'kafka_tls_password': {'file': './secrets/kafka_tls_password'},
                             'kafka_exporter_password': {'file': './secrets/kafka_exporter_password'}}},
 'compose.observability.yml': {'services': {'kafka': {'environment': {'KAFKA_OPTS': '-javaagent:/opt/jmx/jmx_prometheus_javaagent.jar=0.0.0.0:9404:/opt/jmx/jmx-exporter.yml'},
                                                      'ports': ['127.0.0.1:9404:9404'],
                                                      'volumes': ['./observability/jmx:/opt/jmx:ro']},
                                            'kafka-exporter': {'image': '@exporter',
                                                               'container_name': '${KAFKA_PROJECT:-pskafka}-exporter',
                                                               'user': '65534:65534',
                                                               'command': ['--kafka.server=kafka:9092',
                                                                           '--sasl.enabled',
                                                                           '--sasl.mechanism=scram-sha512',
                                                                           '--sasl.username=exporter',
                                                                           '@/run/secrets/exporter_args',
                                                                           '--tls.enabled',
                                                                           '--tls.ca-file=/tls/ca.crt',
                                                                           '--tls.server-name=kafka',
                                                                           '--web.listen-address=:9308'],
                                                               'ports': ['127.0.0.1:9308:9308'],
                                                               'volumes': ['./tls/ca.crt:/tls/ca.crt:ro', './secrets/kafka_exporter_args:/run/secrets/exporter_args:ro'],
                                                               'depends_on': {'kafka': {'condition': 'service_healthy'}},
                                                               'read_only': True,
                                                               'cap_drop': ['ALL'],
                                                               'security_opt': ['no-new-privileges:true'],
                                                               'pids_limit': 200,
                                                               'cpus': 0.5,
                                                               'mem_limit': '256m'}}}}


# EVERY file the containers execute or read, or that decides what the admin principal does at start-up, is pinned BY FULL CONTENT
# below and byte-compared (rule PINNED-FILES): the entrypoint, init.sh (generates the passwords), apply.sh (runs as admin),
# fetch-jmx-agent.sh (the agent that runs inside the broker), the agent's rules, kafka-up.sh (starts compose), kafka_topics.py
# (derives every ACL) and kafka-py.sh. A hash in a sidecar could be edited alongside the file; this block is reviewed as a diff.
# To change one: edit the file, then `python3 scripts/kafka_conf.py pin .` and review the diff of this block.
PIN_PATHS = ["kafka/bootstrap/entrypoint.sh", "kafka/bootstrap/init.sh", "kafka/bootstrap/apply.sh", "kafka/bootstrap/fetch-jmx-agent.sh",
             "kafka/observability/jmx/jmx-exporter.yml", "scripts/kafka-up.sh", "scripts/kafka-py.sh", "scripts/kafka_topics.py", "scripts/kafka-live.sh"]
# BEGIN PINNED
PINNED = {
    'kafka/bootstrap/entrypoint.sh': r'''#!/bin/sh
# entrypoint.sh - format KRaft storage on first start (with the SCRAM users admin and exporter) then start Kafka.
# Passwords come from docker secrets. `--add-scram` puts them on this process's command line for the
# one-shot format only; the server process never sees them. DEV only (single node, --standalone).
set -eu
conf=/etc/kafka/conf/server.dev.properties   # fixed: no env or argument may name another file
if [ ! -f /var/lib/kafka/data/meta.properties ]; then
  /opt/kafka/bin/kafka-storage.sh format --config "$conf" --cluster-id "${CLUSTER_ID:?}" --standalone \
    --add-scram "SCRAM-SHA-512=[name=admin,password=$(cat /run/secrets/kafka_admin_password)]" \
    --add-scram "SCRAM-SHA-512=[name=exporter,password=$(cat /run/secrets/kafka_exporter_password)]"
fi
exec /opt/kafka/bin/kafka-server-start.sh "$conf"
''',
    'kafka/bootstrap/init.sh': r'''#!/bin/sh
# init.sh - create the DEV secrets and the DEV CA + keystores into ./secrets and ./tls (both gitignored),
# and fetch the jmx agent jar (sha256-pinned). Run with the broker image's own openssl/keytool:
#   docker run --rm --user 1000:1000 -v "$PWD":/k -w /k --entrypoint sh <kafka image> /k/bootstrap/init.sh
# Idempotent: existing files are kept. DEV only: a real deployment issues certificates from its own CA.
set -eu
umask 077   # secrets, the CA key and the keystores are 0600 and their directories 0700: readable only by the uid that runs this
mkdir -p secrets tls observability/jmx
chmod 700 secrets tls observability/jmx
gen() { [ -s "secrets/$1" ] || { head -c 36 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32 > "secrets/$1"; }; }
gen kafka_admin_password; gen kafka_tls_password; gen kafka_exporter_password
pw="$(cat secrets/kafka_tls_password)"
if [ ! -s tls/keystore.p12 ]; then
  openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 30 -subj "/CN=dev-ca" -keyout tls/ca.key -out tls/ca.crt 2>/dev/null
  openssl req -newkey rsa:3072 -sha256 -nodes -subj "/CN=kafka" -keyout tls/server.key -out tls/server.csr 2>/dev/null
  printf 'subjectAltName=DNS:kafka,DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth,clientAuth\n' > tls/ext.cnf
  openssl x509 -req -sha256 -days 30 -in tls/server.csr -CA tls/ca.crt -CAkey tls/ca.key -CAcreateserial -extfile tls/ext.cnf -out tls/server.crt 2>/dev/null
  openssl pkcs12 -export -in tls/server.crt -inkey tls/server.key -certfile tls/ca.crt -name kafka -passout "pass:$pw" -out tls/keystore.p12
  keytool -importcert -noprompt -alias dev-ca -file tls/ca.crt -keystore tls/truststore.p12 -storetype PKCS12 -storepass "$pw" >/dev/null
  rm -f tls/server.csr tls/ext.cnf tls/ca.srl
fi
chmod 600 secrets/kafka_admin_password secrets/kafka_tls_password secrets/kafka_exporter_password tls/*.key tls/*.p12
chmod 644 tls/ca.crt   # public certificate: the exporter container (another uid) mounts it
sh bootstrap/fetch-jmx-agent.sh
''',
    'kafka/bootstrap/apply.sh': r'''#!/usr/bin/env bash
# apply.sh - converge the cluster to topics/topics.yaml: topics, topic configs and the ACLs derived from the
# producers/consumers lists. Idempotent (--if-not-exists + --alter --add-config + ACL add). Runs the broker image's
# own tools INSIDE the broker container as the admin principal. Profile dev (default here) = one broker.
#   apply.sh [apply|drift] [dev|prod]
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
mode="${1:-apply}"; profile="${2:-dev}"
ctr="${KAFKA_PROJECT:-pskafka}-kafka"
case "$mode" in
  apply)
    # The plan is argv lists (NUL separated, an empty arg ends a command): no shell ever sees a value from the YAML.
    tmp="$(mktemp "${TMPDIR:-/tmp}/kafka-plan.XXXXXX")"; trap 'rm -f -- "$tmp"' EXIT
    "$root/scripts/kafka-py.sh" plan kafka/topics/topics.yaml --profile "$profile" >"$tmp" || exit 1
    [[ -s $tmp ]] || { echo "empty plan" >&2; exit 1; }
    args=()
    while IFS= read -r -d '' a; do
      if [[ -z $a ]]; then
        docker exec -e KAFKA_OPTS= -e KAFKA_HEAP_OPTS="-Xmx192m -XX:TieredStopAtLevel=1" "$ctr" ${args[@]+"${args[@]}"} </dev/null >/dev/null || { echo "FAIL: ${args[*]:0:3}" >&2; exit 1; }
        args=()
      else args+=("$a"); fi
    done <"$tmp" ;;
  drift)
    # Shown by the broker itself: one `Topic: ...` line per topic with its topic-level configs.
    docker exec "$ctr" sh -c 'KAFKA_OPTS= KAFKA_HEAP_OPTS="-Xmx192m -XX:TieredStopAtLevel=1" /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9092 --command-config /etc/kafka/conf/client-admin.properties --describe' \
      | "$root/scripts/kafka-py.sh" drift kafka/topics/topics.yaml --profile "$profile" ;;
  *) echo "usage: apply.sh [apply|drift] [dev|prod]" >&2; exit 2 ;;
esac
''',
    'kafka/bootstrap/fetch-jmx-agent.sh': r'''#!/bin/sh
# fetch-jmx-agent.sh - download the jmx_prometheus_javaagent jar named in image.lock and verify its sha256.
# A jar that does not match is deleted and the script fails: a supply-chain pin, not a hint.
set -eu
lock="${LOCK:-image.lock}"
url="$(sed -n 's/^jmx.url *= *//p' "$lock")"; want="$(sed -n 's/^jmx.sha256 *= *//p' "$lock")"
out="observability/jmx/jmx_prometheus_javaagent.jar"
if [ ! -s "$out" ]; then
  mkdir -p observability/jmx
  wget -q -O "$out" "$url"
fi
have="$(sha256sum "$out" | cut -d' ' -f1)"
[ "$have" = "${want#sha256:}" ] || { rm -f "$out"; echo "FAIL JMX-SHA: $have != $want" >&2; exit 1; }
echo "jmx agent ok: $have"
''',
    'kafka/observability/jmx/jmx-exporter.yml': r'''# jmx-exporter.yml - ALLOWLIST rules for the jmx_prometheus_javaagent on the broker (port 9404).
# Only the MBeans named here are queried (includeObjectNames) and only the rules below emit: bounded cardinality,
# literal metric names that scripts/kafka-check.sh matches against required-metrics.txt. The bean names were MEASURED
# on apache/kafka:4.4.0 with a catch-all rule on 2026-12-04 (ReplicaManager, KafkaController, ControllerStats,
# RequestMetrics all exist with these exact names).
startDelaySeconds: 0
lowercaseOutputName: true
lowercaseOutputLabelNames: true
includeObjectNames:
  - "kafka.server:type=ReplicaManager,name=*"
  - "kafka.controller:type=KafkaController,name=*"
  - "kafka.controller:type=ControllerStats,name=UncleanLeaderElectionsPerSec"
  - "kafka.network:type=RequestMetrics,name=TotalTimeMs,request=*"
rules:
  - pattern: 'kafka.server<type=ReplicaManager, name=UnderReplicatedPartitions><>Value'
    name: kafka_server_under_replicated_partitions
    type: GAUGE
  - pattern: 'kafka.server<type=ReplicaManager, name=UnderMinIsrPartitionCount><>Value'
    name: kafka_server_under_min_isr_partitions
    type: GAUGE
  - pattern: 'kafka.server<type=ReplicaManager, name=AtMinIsrPartitionCount><>Value'
    name: kafka_server_at_min_isr_partitions
    type: GAUGE
  - pattern: 'kafka.server<type=ReplicaManager, name=IsrShrinksPerSec><>Count'
    name: kafka_server_isr_shrinks_total
    type: COUNTER
  - pattern: 'kafka.server<type=ReplicaManager, name=IsrExpandsPerSec><>Count'
    name: kafka_server_isr_expands_total
    type: COUNTER
  - pattern: 'kafka.controller<type=KafkaController, name=OfflinePartitionsCount><>Value'
    name: kafka_controller_offline_partitions
    type: GAUGE
  - pattern: 'kafka.controller<type=KafkaController, name=ActiveControllerCount><>Value'
    name: kafka_controller_active_controller_count
    type: GAUGE
  - pattern: 'kafka.controller<type=ControllerStats, name=UncleanLeaderElectionsPerSec><>Count'
    name: kafka_controller_unclean_leader_elections_total
    type: COUNTER
  - pattern: 'kafka.network<type=RequestMetrics, name=TotalTimeMs, request=(Produce|FetchConsumer)><>99thPercentile'
    name: kafka_network_request_total_time_ms_p99
    type: GAUGE
    labels:
      request: "$1"
''',
    'scripts/kafka-up.sh': r'''#!/usr/bin/env bash
# kafka-up.sh - start (or stop with `down`) the dev stack with the observability overlay.
# The exporter password reaches kafka_exporter through an ARGUMENT FILE, never its argv or environment: this script writes
# secrets/kafka_exporter_args (one flag per line, only the SASL password) and the exporter expands `@<file>` itself
# (kingpin v2.4.0 parser.go ExpandArgsFromFile, enabled by default: https://github.com/alecthomas/kingpin/blob/v2.4.0/parser.go).
# kafka_exporter v1.11.0 has no password-file flag (https://github.com/danielqsj/kafka_exporter#flags); its other route is the SASL_USER_PASSWORD
# environment variable, which is what this replaces. UNPROVEN in the image: a live run must see the exporter scrape (kafka_up 1) and
# `docker inspect` / `ps` show no password.
set -euo pipefail
cd "${KAFKA_DIR:-$(dirname "${BASH_SOURCE[0]}")/../kafka}"
# printf is a shell builtin (no argv). 0644: the exporter runs as uid 65534, another uid; secrets/ is 0700 and git-ignored, so the host side stays closed.
# The 0644 file is only safe inside a directory no other host user can enter: refuse to write it otherwise.
sdmode=$(stat -c %a secrets 2>/dev/null || stat -f %Lp secrets 2>/dev/null)
[ "${sdmode}" = 700 ] || { echo "kafka-up: refusing to write the exporter argument file: secrets/ is mode '${sdmode}', not 700" >&2; exit 1; }
( umask 077; printf -- '--sasl.password=%s\n' "$(cat secrets/kafka_exporter_password)" >secrets/kafka_exporter_args ); chmod 644 secrets/kafka_exporter_args
f=(-f compose.yml -f compose.observability.yml)
case "${1:-up}" in
  up) docker compose "${f[@]}" up -d --wait --wait-timeout 150 ;;
  down) docker compose "${f[@]}" down -v ;;
  *) echo "usage: kafka-up.sh [up|down]" >&2; exit 2 ;;
esac
''',
    'scripts/kafka-py.sh': r'''#!/usr/bin/env bash
# kafka-py.sh - run scripts/kafka_topics.py (needs PyYAML) from the repo root: host python3 when it has PyYAML,
# else a throwaway container of the CI image. Paths in "$@" are relative to the repo root.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
if python3 -I -c 'import yaml' 2>/dev/null; then exec python3 -I -B scripts/kafka_topics.py "$@"; fi
exec docker run --rm -i --init --cpus 1 --memory 256m --pids-limit 200 --user 1000:1000 \
  -v "$root":/m:ro -w /m "${KAFKA_CI_IMAGE:-ps-ci:26.04}" python3 -I -B scripts/kafka_topics.py "$@"
''',
    'scripts/kafka_topics.py': r'''#!/usr/bin/env python3
"""kafka_topics.py - topics-as-code tool. Hermetic: no docker, no network. Needs python3 + PyYAML.

  kafka_topics.py check <topics.yaml> [--schemas DIR] [--base OLD.yaml] [--dev]
      static rules, one `FAIL <RULE>: ...` line each, exit 1 on any
  kafka_topics.py plan <topics.yaml> [--profile dev|prod]
      (after `check` passes) prints NUL-separated argv lists (empty arg ends a command), run WITHOUT a shell by
      bootstrap/apply.sh: create topics, converge configs, derive ACLs from producers/consumers
  kafka_topics.py lock <topics.yaml>   the committed partition floor (topics.lock); --base topics.lock enforces it
  kafka_topics.py drift <topics.yaml> [--profile dev|prod] < `kafka-topics.sh --describe` output
      compares partitions, RF and the topic-level configs with the spec; exit 1 on any difference

RULES (check): NAME, COLLISION, OWNER, RF (>=3 unless --dev), MINISR (2 <= min < RF unless --dev),
CLEANUP (delete|compact|compact,delete), RETENTION (set, positive, or -1 only with unbounded: true; compact needs no
retention), DLQ (every topic has a dlq that exists, or no_dlq with a reason), SCHEMA (schema exists in schemas/),
PRINCIPAL (svc-<name> only, no wildcard, never admin), PARTITIONS (never fewer than --base), MAXBYTES (set).
"""
import re
import sys
import yaml

NAME = re.compile(r"^[a-z][a-z0-9._-]*$")
PRINCIPAL = re.compile(r"^svc-[a-z0-9-]+$")
CLEANUP = {"delete", "compact", "compact,delete"}


def load(path):
    with open(path) as f:
        return yaml.safe_load(f)["topics"]


def schemas_in(d):
    import glob
    found = set()
    for p in glob.glob(d + "/**/*.proto", recursive=True):
        text = open(p).read()
        pkg = re.search(r"^package\s+([\w.]+);", text, re.M)
        for m in re.finditer(r"^message\s+(\w+)", text, re.M):
            found.add((pkg.group(1) + "." if pkg else "") + m.group(1))
    return found


def isint(x):
    return isinstance(x, int) and not isinstance(x, bool)


def check(topics, schemas, base, dev):
    errs = []
    if not topics:
        errs.append("NAME: the topic list is empty")
    names = [t.get("name", "") for t in topics]
    fold = {}
    for n in names:
        if not NAME.match(n):
            errs.append(f"NAME: {n!r} does not match {NAME.pattern}")
        k = n.replace(".", "_")
        if fold.setdefault(k, n) != n:
            errs.append(f"COLLISION: {n} and {fold[k]} differ only by '.' vs '_' (metric names fold them)")
    if len(set(names)) != len(names):
        errs.append("NAME: duplicate topic name")
    old = {t["name"]: t for t in (base or [])}
    for t in topics:
        n = t.get("name", "?")
        rf, mi = t.get("replication_factor"), t.get("min_insync_replicas")
        if not t.get("owner"):
            errs.append(f"OWNER: {n} has no owner")
        pt = t.get("partitions")
        if not isint(pt):
            errs.append(f"TYPE: {n} partitions {pt!r} is not an integer")
        elif pt < 1:
            errs.append(f"PARTITIONS: {n} partitions {pt} < 1")
        if not isint(rf) or rf < 1 or rf > (1 if dev else 3) or (not dev and rf < 3):
            errs.append(f"RF: {n} replication_factor {rf!r} must be an integer, 3 for prod (the broker count), 1 for dev")
        if not isint(mi) or (not dev and not (2 <= mi < (rf if isint(rf) else 0))):
            errs.append(f"MINISR: {n} min_insync_replicas {mi!r} must satisfy 2 <= min < RF ({rf!r})")
        cp = t.get("cleanup_policy")
        if cp not in CLEANUP:
            errs.append(f"CLEANUP: {n} cleanup_policy {cp!r} not in {sorted(CLEANUP)}")
        ret = t.get("retention_ms")
        if cp == "delete" or cp == "compact,delete":
            if not isint(ret) or ret == 0 or (ret < 0 and not (ret == -1 and t.get("unbounded") is True)):
                errs.append(f"RETENTION: {n} retention_ms {ret!r} must be positive (or -1 with unbounded: true)")
        elif cp == "compact" and ret == -1 and t.get("unbounded") is not True:
            errs.append(f"RETENTION: {n} retention_ms -1 needs unbounded: true")
        if not isint(t.get("max_message_bytes")):
            errs.append(f"MAXBYTES: {n} max_message_bytes not set")
        d, nd = t.get("dlq"), t.get("no_dlq")
        if d:
            if d not in names:
                errs.append(f"DLQ: {n} dlq {d!r} is not a topic in the spec")
        elif not (isinstance(nd, str) and nd.strip()):
            errs.append(f"DLQ: {n} has neither dlq nor a no_dlq reason")
        s = t.get("schema")
        if s is not None and schemas is not None and s not in schemas:
            errs.append(f"SCHEMA: {n} schema {s!r} not found in schemas/")
        for p in (t.get("producers") or []) + (t.get("consumers") or []):
            if not PRINCIPAL.match(str(p)) or "*" in str(p):
                errs.append(f"PRINCIPAL: {n} principal {p!r} must match {PRINCIPAL.pattern}")
        if base is not None and isint(pt):
            if n not in old:
                errs.append(f"LOCK: {n} is not in topics.lock (regenerate: kafka_topics.py lock)")
            elif pt < old[n]["partitions"]:
                errs.append(f"PARTITIONS: {n} {old[n]['partitions']} -> {pt} (partition count never decreases; topics.lock is the committed floor)")
            elif pt > old[n]["partitions"]:
                errs.append(f"LOCK: {n} has {pt} partitions, topics.lock says {old[n]['partitions']} (regenerate and commit topics.lock)")
    return errs


def eff(t, profile):
    rf = 1 if profile == "dev" else t["replication_factor"]
    mi = 1 if profile == "dev" else t["min_insync_replicas"]
    cfg = {"cleanup.policy": t["cleanup_policy"], "retention.ms": str(t["retention_ms"]),
           "min.insync.replicas": str(mi), "max.message.bytes": str(t["max_message_bytes"]),
           "unclean.leader.election.enable": "false"}
    return rf, cfg


def plan(topics, profile):
    """argv lists, run with NO shell (docker exec argv). Every value was validated by check() first."""
    pre = ["/opt/kafka/bin/%s", "--bootstrap-server", "kafka:9092", "--command-config", "/etc/kafka/conf/client-admin.properties"]
    cmd = lambda tool, *rest: [pre[0] % tool] + pre[1:] + list(rest)
    out = []
    for t in topics:
        rf, cfg = eff(t, profile)
        cl = [x for k, v in cfg.items() for x in ("--config", f"{k}={v}")]
        out.append(cmd("kafka-topics.sh", "--create", "--if-not-exists", "--topic", t["name"], "--partitions", str(t["partitions"]),
                       "--replication-factor", str(rf), *cl))
        out.append(cmd("kafka-configs.sh", "--alter", "--entity-type", "topics", "--entity-name", t["name"], "--add-config",
                       ",".join(f"{k}={v}" for k, v in cfg.items())))
    seen = set()
    for t in topics:
        n = t["name"]
        for p in t.get("producers") or []:
            seen.add((p, "--topic", n, ("Write", "Describe")))
        for p in t.get("consumers") or []:
            seen.add((p, "--topic", n, ("Read", "Describe")))
            seen.add((p, "--group", p, ("Read",)))
    for r, nm in (("--topic", "*"), ("--group", "*")):
        seen.add(("exporter", r, nm, ("Describe",)))
    for p, r, nm, ops in sorted(seen):
        out.append(cmd("kafka-acls.sh", "--add", "--allow-principal", f"User:{p}", r, nm, *[x for o in ops for x in ("--operation", o)]))
    out.append(cmd("kafka-acls.sh", "--add", "--allow-principal", "User:exporter", "--cluster", "--operation", "Describe"))
    return out


def lock(topics):
    return yaml.safe_dump({"topics": [{"name": t["name"], "partitions": t["partitions"]} for t in topics]}, sort_keys=False)


def drift(topics, profile, text):
    live = {}
    for line in text.splitlines():
        m = re.match(r"Topic: (\S+)\s.*?PartitionCount: (\d+)\s+ReplicationFactor: (\d+)\s+Configs: ?(.*)$", line.strip())
        if m:
            cfg = dict(kv.split("=", 1) for kv in m.group(4).split(",") if "=" in kv)
            live[m.group(1)] = (int(m.group(2)), int(m.group(3)), cfg)
    errs = []
    spec = {t["name"] for t in topics}
    for t in topics:
        n = t["name"]
        if n not in live:
            errs.append(f"DRIFT: {n} missing in the cluster")
            continue
        rf, cfg = eff(t, profile)
        p, lrf, lcfg = live[n]
        if p != t["partitions"]:
            errs.append(f"DRIFT: {n} partitions {p} != spec {t['partitions']}")
        if lrf != rf:
            errs.append(f"DRIFT: {n} replication factor {lrf} != spec {rf}")
        for k, v in cfg.items():
            if k == "unclean.leader.election.enable":
                if lcfg.get(k, "false") != "false":
                    errs.append(f"DRIFT: {n} {k}={lcfg[k]} != false")
            elif lcfg.get(k) != v:
                errs.append(f"DRIFT: {n} {k}={lcfg.get(k)!r} != spec {v!r}")
        for k in lcfg:
            if k not in cfg and not k.startswith("segment.") :
                errs.append(f"DRIFT: {n} has config {k}={lcfg[k]} not in the spec")
    for n in sorted(set(live) - spec):
        if not n.startswith("__"):
            errs.append(f"DRIFT: topic {n} exists in the cluster but not in the spec")
    return errs


def main(argv):
    if len(argv) < 3 or argv[1] not in ("check", "plan", "drift", "lock"):
        print(__doc__, file=sys.stderr)
        return 2
    cmd, path, rest = argv[1], argv[2], argv[3:]
    opt = lambda f: rest[rest.index(f) + 1] if f in rest else None
    topics = load(path)
    if cmd == "check":
        sd = opt("--schemas")
        errs = check(topics, schemas_in(sd) if sd else None, load(opt("--base")) if opt("--base") else None, "--dev" in rest)
    elif cmd == "lock":
        sys.stdout.write(lock(topics))
        return 0
    elif cmd == "plan":
        profile = opt("--profile") or "prod"
        errs = check(topics, None, None, False)  # the spec is the prod truth; dev only changes the applied RF
        if errs:
            for e in errs:
                print("FAIL " + e, file=sys.stderr)
            return 1
        for argv_ in plan(topics, profile):
            sys.stdout.write("\0".join(argv_) + "\0\0")
        return 0
    else:
        errs = drift(topics, opt("--profile") or "prod", sys.stdin.read())
    for e in errs:
        print("FAIL " + e)
    print(f"{cmd}: {'FAIL ' + str(len(errs)) if errs else 'ok'} ({len(topics)} topics)")
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
''',
    'scripts/kafka-live.sh': r'''#!/usr/bin/env bash
# kafka-live.sh - the LIVE test: a real broker (the pinned apache/kafka image, one combined KRaft node, SASL_SSL + SCRAM,
# ACLs default-deny), driven only by the image's own kafka-*.sh tools. NOT part of the hermetic selftest (needs docker,
# ~2-3 minutes on one CPU). Run from the module root (or a scratch copy of it):  bash scripts/kafka-live.sh
#   1. start the stack (+ jmx agent + kafka_exporter), 2. apply topics.yaml twice (idempotent), drift = 0,
#   3. an out-of-band retention change is DRIFT, apply heals it, 4. SCRAM users + the ACLs derived from the spec,
#   5. an unauthorised user and a wrong password are refused, the authorised producer succeeds,
#   6. an idempotent acks=all producer (a producer id exists on the partition; idempotence with acks=1 is refused),
#   7. a consumer group reads, 8. both exporters expose every name in required-metrics.txt (lag value checked),
#   Runs in its own compose project (pskafka-live-<pid>); `down -v` only ever hits that project; KAFKA_LIVE_KEEP=1 keeps only it.
#   9. buf breaking turns RED on a removed field (control green). Tears the stack down unless KAFKA_LIVE_KEEP=1.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; k="$root/kafka"; cd "$k" || exit 2
P="pskafka-live-$$"; export KAFKA_PROJECT="$P"; C="$P-kafka"   # its OWN project: never touches a running dev stack
# (fixed host ports 9092/9404/9308: if a dev stack holds them this run fails to start, it does not wipe anything)
lockref() { awk -F' *= *' -v k="$1" '$1==k".image"{i=$2} $1==k".tag"{t=$2} $1==k".digest"{d=$2} END{print i":"t"@"d}' image.lock; }
fails=0; ok() { echo "PASS $*"; }; bad() { echo "FAIL $*"; fails=$((fails + 1)); }
t0=$SECONDS
tool() { docker exec -i "$C" sh -c "KAFKA_OPTS= KAFKA_HEAP_OPTS='-Xmx192m -XX:TieredStopAtLevel=1' /opt/kafka/bin/$*"; }
BS="--bootstrap-server kafka:9092"; ADM="--command-config /etc/kafka/conf/client-admin.properties"
cleanup() { [[ ${KAFKA_LIVE_KEEP:-0} == 1 ]] || bash "$root/scripts/kafka-up.sh" down >/dev/null 2>&1; [[ -n ${buftmp:-} ]] && rm -rf -- "$buftmp"; }
trap cleanup EXIT

KAFKA_UID="$(id -u)"; KAFKA_GID="$(id -g)"; export KAFKA_UID KAFKA_GID   # init.sh output is 0600: the broker runs as the SAME uid
docker run --rm --cpus 2 --user "$KAFKA_UID:$KAFKA_GID" -v "$k":/k -w /k --entrypoint sh "$(lockref kafka)" /k/bootstrap/init.sh >/dev/null 2>&1 || { bad "init.sh"; exit 1; }
bash "$root/scripts/kafka-up.sh" up >/tmp/kafka-live-up.log 2>&1 && ok "stack up and healthy ($((SECONDS - t0))s)" || { bad "stack did not become healthy"; docker logs "$C" 2>&1 | tail -5; exit 1; }
echo "broker uid: $(docker exec "$C" id -u) (expected $KAFKA_UID)"
[[ "$(docker exec "$C" id -u)" == "$KAFKA_UID" ]] && ok "broker runs as the uid that owns the 0600 secrets" || bad "broker uid differs from the init.sh uid"
modes="$(stat -c %a secrets/kafka_admin_password secrets/kafka_tls_password secrets/kafka_exporter_password tls/ca.key tls/server.key tls/keystore.p12 tls/truststore.p12 2>/dev/null || stat -f %Lp secrets/kafka_admin_password secrets/kafka_tls_password secrets/kafka_exporter_password tls/ca.key tls/server.key tls/keystore.p12 tls/truststore.p12)"
[[ "$(sort -u <<<"$modes")" == 600 ]] && ok "secrets, CA/server keys and keystores are mode 600 on the host" || bad "loose file modes: $modes"
# Docker Desktop bind mounts hide uid checks, so prove the mechanism on a tmpfs: a 0600 file is readable by its uid and refused to another
docker rm -f "$P-permprobe" >/dev/null 2>&1
docker run -d --rm --name "$P-permprobe" --cpus 0.5 --memory 128m --user 1000:1000 --tmpfs /t --entrypoint sleep "$(lockref kafka)" 60 >/dev/null
docker exec -u root "$P-permprobe" sh -c 'echo s > /t/f; chown 4242:4242 /t/f; chmod 600 /t/f'
docker exec -u 4242 "$P-permprobe" cat /t/f >/dev/null 2>&1 && ok "same uid reads its 0600 file" || bad "same uid cannot read"
docker exec -u 4243 "$P-permprobe" cat /t/f >/dev/null 2>&1 && bad "another uid read a 0600 file" || ok "another uid is refused (0600)"
docker rm -f "$P-permprobe" >/dev/null 2>&1

# 2/3 topics as code
bash bootstrap/apply.sh apply dev && bash bootstrap/apply.sh apply dev && ok "apply twice (idempotent)" || bad "apply"
bash bootstrap/apply.sh drift dev >/dev/null && ok "drift = 0 after apply" || bad "drift after apply"
tool "kafka-configs.sh $BS $ADM --alter --entity-type topics --entity-name orders.created.v1 --add-config retention.ms=1000" >/dev/null 2>&1
dout="$(bash bootstrap/apply.sh drift dev 2>&1)"
if grep -q 'DRIFT: orders.created.v1 retention.ms' <<<"$dout"; then ok "out-of-band retention.ms change is reported as drift"; else bad "drift not detected"; fi
bash bootstrap/apply.sh apply dev && bash bootstrap/apply.sh drift dev >/dev/null && ok "apply heals the drift" || bad "heal"

# 4. users: svc-orders (producer), svc-billing (consumer), svc-intruder (valid user, no ACL)
# per-user passwords in PW_<user, - -> _> (bash 3.2 has no associative arrays)
pwget() { local v="PW_${1//-/_}"; printf '%s' "${!v}"; }
for u in svc-orders svc-billing svc-intruder; do
  printf -v "PW_${u//-/_}" '%s' "$(head -c 30 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24)"
  # The password travels on stdin into a 0600 file on the container's tmpfs and kafka-configs reads it with --add-config-file: it is on no argv (host or container).
  # Value form in a file is `SCRAM-SHA-512=password=<pw>` (the brackets of --add-config are stripped by its parser; a file value is not parsed that way).
  # Docs: https://kafka.apache.org/documentation/#security_sasl_scram_credentials  (UNPROVEN in the image: a live run must show the user authenticates, see section 4 below)
  docker exec -i "$C" sh -c "umask 077; cat > /tmp/add-$u.properties" >/dev/null 2>&1 <<EOP || bad "write credential file $u"
SCRAM-SHA-512=password=$(pwget "$u")
EOP
  tool "kafka-configs.sh $BS $ADM --alter --entity-type users --entity-name $u --add-config-file /tmp/add-$u.properties" >/dev/null 2>&1 || bad "create user $u"
  docker exec "$C" rm -f "/tmp/add-$u.properties" >/dev/null 2>&1
done
mkprops() { # mkprops <name> <user> <password> : client file inside the container's tmpfs
  docker exec -i "$C" sh -c "umask 077; cat > /tmp/$1.properties" <<EOP
security.protocol=SASL_SSL
sasl.mechanism=SCRAM-SHA-512
sasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username="$2" password="$3";
ssl.truststore.type=PKCS12
ssl.truststore.location=/etc/kafka/tls/truststore.p12
ssl.truststore.password=$(cat secrets/kafka_tls_password)
EOP
}
for u in svc-orders svc-billing svc-intruder; do mkprops "$u" "$u" "$(pwget "$u")"; done
mkprops svc-orders-wrongpw svc-orders "not-the-password"
produce() { # produce <props> <extra producer args...> ; stdin = records
  local p="$1"; shift
  tool "kafka-console-producer.sh $BS --producer.config /tmp/$p.properties --topic orders.created.v1 --producer-property max.block.ms=8000 --producer-property request.timeout.ms=6000 --producer-property delivery.timeout.ms=9000 $*" 2>&1
}

# 5. authorisation and authentication
out="$(printf 'x\n' | produce svc-intruder)"
grep -qE 'TopicAuthorizationException|Not authorized' <<<"$out" && ok "unauthorised user svc-intruder is refused (no ACL)" || { bad "intruder was not refused"; echo "${out:0:300}"; }
out="$(printf 'x\n' | produce svc-orders-wrongpw)"
grep -qE 'Authentication failed|SaslAuthenticationException' <<<"$out" && ok "wrong password is refused (authentication)" || { bad "wrong password not refused"; echo "${out:0:300}"; }

# CONTROL for both refusals: the SAME produce by the SAME intruder succeeds once the ACL is granted, and is refused again once removed
tool "kafka-acls.sh $BS $ADM --add --allow-principal User:svc-intruder --operation Write --operation Describe --topic orders.created.v1" >/dev/null 2>&1
out="$(printf 'c1\n' | produce svc-intruder)"
grep -qiE 'exception|error|not authorized' <<<"$out" && bad "control: intruder still refused WITH the ACL" || ok "control: the same user is accepted once the ACL exists (the refusal was the ACL)"
tool "kafka-acls.sh $BS $ADM --remove --force --allow-principal User:svc-intruder --operation Write --operation Describe --topic orders.created.v1" >/dev/null 2>&1
out="$(printf 'x\n' | produce svc-intruder)"
grep -qE 'TopicAuthorizationException|Not authorized' <<<"$out" && ok "refused again after the ACL is removed" || bad "ACL removal did not restore the refusal"
# EFFECTIVE broker config, not the file: what the running broker reports
eff="$(tool "kafka-configs.sh $BS $ADM --describe --entity-type brokers --entity-name 1 --all" 2>&1)"
for kv in auto.create.topics.enable=false unclean.leader.election.enable=false; do
  grep -qE "^[[:space:]]*${kv//./\\.}[[:space:]]" <<<"$eff" && ok "effective broker config: $kv" || bad "effective broker config lacks $kv"
done

# A regular service user (svc-billing, a valid consumer) cannot ADMINISTER: no topic creation, no ACL changes; the admin control succeeds
BC="--command-config /tmp/svc-billing.properties"
out="$(tool "kafka-topics.sh $BS $BC --create --topic probe.tmp.v1 --partitions 1 --replication-factor 1" 2>&1)"
grep -qiE 'not authorized|authorization' <<<"$out" && ok "svc-billing cannot create a topic (refused)" || { bad "svc-billing topic create was not refused"; echo "${out:0:200}"; }
out="$(tool "kafka-acls.sh $BS $BC --add --allow-principal User:svc-billing --operation All --topic orders.created.v1" 2>&1)"
grep -qiE 'not authorized|authorization' <<<"$out" && ok "svc-billing cannot add ACLs (refused)" || { bad "svc-billing ACL add was not refused"; echo "${out:0:200}"; }
out="$(tool "kafka-topics.sh $BS $ADM --create --topic probe.tmp.v1 --partitions 1 --replication-factor 1" 2>&1)"
grep -q 'Created topic' <<<"$out" && ok "control: admin creates the same topic" || bad "control: admin create failed: ${out:0:200}"
tool "kafka-topics.sh $BS $ADM --delete --topic probe.tmp.v1" >/dev/null 2>&1

# 6. idempotent producer, acks=all
out="$(printf 'o1\no2\no3\n' | produce svc-orders --producer-property acks=all --producer-property enable.idempotence=true)"
if grep -qiE 'exception|error|not authorized' <<<"$out"; then bad "authorised idempotent producer failed"; echo "${out:0:400}"; else ok "svc-orders produced 3 records (acks=all, enable.idempotence=true)"; fi
pid=0
for p in 0 1 2; do
  n="$(tool "kafka-transactions.sh $BS $ADM describe-producers --topic orders.created.v1 --partition $p" 2>/dev/null | grep -cE '^[0-9]+[[:space:]]')"; pid=$((pid + n))
done
((pid >= 1)) && ok "broker holds $pid producer id(s) for the topic: the producer was idempotent" || bad "no producer id on any partition"
out="$(printf 'x\n' | produce svc-orders --producer-property acks=1 --producer-property enable.idempotence=true)"
grep -q 'acks' <<<"$out" && ok "idempotence with acks=1 is rejected by the client" || { bad "acks=1 + idempotence was accepted"; echo "${out:0:200}"; }

# 7. consumer group reads 2 of 3 and commits
out="$(tool "kafka-console-consumer.sh $BS --consumer.config /tmp/svc-billing.properties --topic orders.created.v1 --group svc-billing --from-beginning --max-messages 2 --timeout-ms 25000" 2>&1)"
n="$(grep -cE '^[co][0-9]$' <<<"$out")"; ((n == 2)) && ok "svc-billing consumed 2 records" || { bad "consumer got $n records"; echo "${out:0:300}"; }

# 8. both exporters, required metrics, real names
jmx="$(curl -s --max-time 20 http://127.0.0.1:9404/metrics)"; exp="$(curl -s --max-time 20 http://127.0.0.1:9308/metrics)"
miss=0
while read -r src name; do
  [[ -z ${src:-} || $src == \#* ]] && continue
  body="$jmx"; [[ $src == exporter ]] && body="$exp"
  grep -qE "^$name(\{| )" <<<"$body" || { bad "metric $name missing from $src"; miss=1; }
done <observability/required-metrics.txt
((miss == 0)) && ok "every name in required-metrics.txt is exposed (jmx $(grep -c '^kafka_' <<<"$jmx") series, exporter $(grep -c '^kafka_' <<<"$exp") series)"
lag="$(awk '/^kafka_consumergroup_lag\{/ && /consumergroup="svc-billing"/ && /topic="orders.created.v1"/ {s+=$NF} END{print s+0}' <<<"$exp")"
[[ $lag == 2 ]] && ok "kafka_consumergroup_lag{svc-billing, orders.created.v1} sums to 2 (4 produced, 2 consumed)" || bad "consumer lag is $lag, expected 2"
apc="$(awk '/^kafka_controller_active_controller_count/ {print $NF}' <<<"$jmx")"; [[ $apc == 1.0 ]] && ok "ActiveControllerCount = 1" || bad "ActiveControllerCount = $apc"

# 9. buf breaking: removing a field is RED, the untouched copy is green
buftmp="$(mktemp -d "${TMPDIR:-/tmp}/kafka-buf.XXXXXX")"; cp -R schemas "$buftmp/old"; cp -R schemas "$buftmp/new"
buf() { docker run --rm --init --cpus 1 --memory 512m --user "$(id -u):$(id -g)" -e HOME=/tmp --tmpfs /tmp -v "$buftmp":/w -w /w "$(lockref buf)" "$@" 2>&1; }
buf breaking new --against old >/dev/null && ok "buf breaking: unchanged schema is green" || bad "buf breaking control"
grep -v 'currency = 4' "$buftmp/old/orders/v1/order_created.proto" >"$buftmp/new/orders/v1/order_created.proto"
bout="$(buf breaking new --against old)"; brc=$?; ((brc != 0)) && grep -q currency <<<"$bout" && ok "buf breaking: removing a field is RED (nonzero exit, names the field)" || bad "buf breaking did not catch the removal"

echo "kafka-live: $fails failed, $((SECONDS - t0))s"
((fails == 0))
''',
}
# END PINNED
# Files each mounted directory may contain (the broker/agent reads them): anything else is a MOUNT error.
FILESETS = {"conf": {"values.yaml"} | set(FILES.values()),
            "bootstrap": {"entrypoint.sh", "init.sh", "apply.sh", "fetch-jmx-agent.sh"}, "observability/jmx": {"jmx-exporter.yml", "jmx_prometheus_javaagent.jar"}}


class Strict(yaml.SafeLoader):
    pass


def _map(loader, node):
    seen = {}
    for k, v in node.value:
        key = loader.construct_object(k)
        if key in seen:
            raise ValueError(f"duplicate key {key!r}")
        seen[key] = loader.construct_object(v)
    return seen


Strict.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _map)


def load(path):
    p = os.path.abspath(path)
    tail = "/kafka/conf/values.yaml"
    root, rel = (p[:-len(tail)] or "/", tail[1:]) if p.endswith(tail) else (os.path.dirname(p), os.path.basename(p))
    data = yaml.load(_read(root, rel), Loader=Strict)
    if not isinstance(data, dict) or set(data) != set(ROLES):
        raise ValueError(f"roles must be exactly {list(ROLES)}")
    for r, kv in data.items():
        if not isinstance(kv, dict) or not kv:
            raise ValueError(f"role {r} is empty or not a mapping")
        for k, v in kv.items():
            if not isinstance(k, str) or not re.fullmatch(r"[A-Za-z0-9._-]+", k):
                raise ValueError(f"{r}: bad key {k!r}")
            if not isinstance(v, str) or v != v.strip() or "\n" in v or "\r" in v or not v:
                raise ValueError(f"{r}.{k}: value must be a non-empty single-line STRING without edge whitespace (quote it)")
    return data


def render(kv):
    return "".join(f"{k}={kv[k].replace(chr(92), chr(92) * 2)}\n" for k in sorted(kv))


def listeners(kv):
    return [x.split("://")[0] for x in kv.get("listeners", "").split(",") if x]


def rules(data):
    errs = []
    for role, kv in data.items():
        for k in sorted(set(kv) - ALLOW[role]):
            errs.append(f"CONF-KEY: {role}: key {k} is not in the allowlist")
        if "PLAINTEXT" in " ".join(kv.values()).upper():
            errs.append(f"CONF-PLAIN: {role}: a PLAINTEXT value")
        for k, v in PIN_ALL.items():
            if kv.get(k) != v:
                errs.append(f"CONF-PIN: {role}: {k} must be {v!r} (no other config provider, e.g. env or file)")
        for k, v in kv.items():
            if "${" in v and REF.sub("", v).find("${") >= 0:
                errs.append(f"CONF-PIN: {role}: {k} has a ${{...}} reference that is not a pinned docker secret")
        if role == "client-admin":
            if not JAAS_ADMIN.fullmatch(kv.get("sasl.jaas.config", "")):
                errs.append("CONF-PIN: client-admin: sasl.jaas.config must be the ScramLoginModule with the admin secret reference")
            if kv.get("security.protocol") != "SASL_SSL" or kv.get("sasl.mechanism") != "SCRAM-SHA-512":
                errs.append("CONF-PIN: client-admin: security.protocol=SASL_SSL and sasl.mechanism=SCRAM-SHA-512 required")
            if not kv.get("ssl.truststore.password", "").startswith("${directory:"):
                errs.append("CONF-SECRET: client-admin: truststore password must be a config-provider reference")
            continue
        if role != "controller" and kv.get("listener.name.client.scram-sha-512.sasl.jaas.config") != JAAS_SERVER:
            errs.append(f"CONF-PIN: {role}: the listener JAAS config must be exactly {JAAS_SERVER!r}")
        for k, v in PIN.items():
            if kv.get(k) != v:
                errs.append(f"CONF-PIN: {role}: {k} must be {v!r}, is {kv.get(k)!r}")
        for k in SECRET_KEYS:
            if not kv.get(k, "").startswith("${directory:"):
                errs.append(f"CONF-SECRET: {role}: {k} must be a config-provider reference")
        want = {"dev": "broker,controller", "broker": "broker", "controller": "controller"}[role]
        if kv.get("process.roles") != want:
            errs.append(f"CONF-ROLES: {role}: process.roles must be {want!r}, is {kv.get('process.roles')!r}")
        if role != "controller" and kv.get("sasl.enabled.mechanisms") != "SCRAM-SHA-512":
            errs.append(f"CONF-SASL: {role}: sasl.enabled.mechanisms must be exactly SCRAM-SHA-512")
        pmap = dict(x.split(":", 1) for x in kv.get("listener.security.protocol.map", "").split(",") if ":" in x)
        for name in listeners(kv):
            proto = pmap.get(name)
            if proto not in ("SASL_SSL", "SSL"):
                errs.append(f"CONF-PLAIN: {role}: listener {name} has protocol {proto!r}, only SASL_SSL or SSL are allowed")
            elif proto == "SSL":
                eff = kv.get(f"listener.name.{name.lower()}.ssl.client.auth", kv.get("ssl.client.auth"))
                if eff != "required":
                    errs.append(f"CONF-CLIENTAUTH: {role}: SSL listener {name} has ssl.client.auth={eff!r}, must be required")
        voters, bad = [], False
        for x in kv.get("controller.quorum.bootstrap.servers", "").split(","):
            m = re.fullmatch(r"(?:(\d+)@)?([a-z0-9][a-z0-9.-]*?)\.?:(\d{1,5})", x.strip().lower())
            bad = bad or not m
            voters.append(m.groups() if m else None)
        n_want = 1 if role == "dev" else 3
        hosts = {v[1] for v in voters if v}
        ids = [v[0] for v in voters if v and v[0]]
        if bad or len(voters) != n_want or len(hosts) != n_want or len(set(ids)) != len(ids):
            errs.append(f"CONF-PROD: {role}: controller.quorum.bootstrap.servers needs {n_want} well-formed voters with distinct hosts (case and trailing dot normalised), has {voters}")
        if role == "broker":
            for k, n in (("default.replication.factor", 3), ("min.insync.replicas", 2), ("offsets.topic.replication.factor", 3),
                         ("transaction.state.log.replication.factor", 3), ("transaction.state.log.min.isr", 2),
                         ("share.coordinator.state.topic.replication.factor", 3), ("share.coordinator.state.topic.min.isr", 2)):
                if kv.get(k) != str(n):
                    errs.append(f"CONF-PROD: broker: {k} must be {n}, is {kv.get(k)!r}")
    return errs


def _nodes(text):
    for ev in yaml.parse(text, Loader=Strict):
        if isinstance(ev, yaml.AliasEvent) or getattr(ev, "anchor", None):
            raise ValueError("YAML anchors and aliases are not allowed")
        if isinstance(ev, yaml.ScalarEvent) and ev.value == "<<" and ev.style is None:
            raise ValueError("YAML merge keys are not allowed")


def _diff(a, b, path=""):
    if isinstance(a, dict) and isinstance(b, dict):
        for k in sorted(set(a) | set(b), key=str):
            if k not in a or k not in b:
                return f"{path}/{k} is {'extra' if k in a else 'missing'}"
            d = _diff(a[k], b[k], f"{path}/{k}")
            if d:
                return d
        return None
    return None if a == b else f"{path} is {a!r}, expected {b!r}"


def compose_errs(root):
    errs, lock = [], {}
    try:
        lock_text = _read(root, "kafka/image.lock")
    except UnsafePath as e:
        return [f"COMPOSE: {e}"]
    for l in lock_text.splitlines():
        m = re.match(r"^([a-z0-9._/]+)\s*=\s*(.*)$", l.strip())
        if m:
            lock[m[1]] = m[2]
    ref = {"@" + k: f"{lock.get(k + '.image')}:{lock.get(k + '.tag')}@{lock.get(k + '.digest')}" for k in ("kafka", "exporter")}
    for fname, want in EXPECT_COMPOSE.items():
        try:
            text = _read(root, f"kafka/{fname}")
            _nodes(text)
            have = yaml.load(text, Loader=Strict)
        except Exception as e:  # noqa: BLE001
            errs.append(f"COMPOSE: {fname}: {e}")
            continue
        want = yaml.safe_load(yaml.safe_dump(want))
        for sv in want["services"].values():
            if sv.get("image") in ref:
                sv["image"] = ref[sv["image"]]
        d = _diff(have, want)
        if d:
            errs.append(f"COMPOSE: {fname}: {d} (the service definitions are pinned by value)")
    return errs


class UnsafePath(OSError):
    """A path that leaves the root or is a symlink (CWE-59)."""


def _safe(root, rel, want_dir=False):
    """root/rel, refused when its directory resolves outside root, the path is a symlink, or it exists and is not a
    regular file (a FIFO would hang a read, a directory would raise); want_dir=True asks for a directory instead."""
    top = os.path.realpath(root)
    dest = f"{root}/{rel}"
    parent = os.path.realpath(os.path.dirname(dest))
    if parent != top and not parent.startswith(top + os.sep):
        raise UnsafePath(f"refusing {rel}: its directory resolves outside the root")
    if os.path.islink(dest):
        raise UnsafePath(f"refusing {rel}: it is a symlink")
    try:
        mode = os.lstat(dest).st_mode
    except FileNotFoundError:
        return dest
    if not (stat.S_ISDIR(mode) if want_dir else stat.S_ISREG(mode)):
        raise UnsafePath(f"refusing {rel}: it is not a regular {'directory' if want_dir else 'file'}")
    return dest


def _read(root, rel):
    with open(_safe(root, rel)) as f:
        return f.read()


def _write(root, rel, text):
    """Write root/rel via a temp file in the same directory and os.replace, after _safe."""
    dest = _safe(root, rel)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(dest), prefix=".kc-")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.chmod(tmp, os.stat(dest).st_mode & 0o7777 if os.path.exists(dest) else 0o644)
        os.replace(tmp, dest)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def mount_errs(root):
    errs = []
    for rel, want in PINNED.items():
        try:
            if _read(root, rel) != want:
                errs.append(f"PINNED-FILES: {rel} differs from the content pinned in kafka_conf.py (review, then: kafka_conf.py pin .)")
        except UnsafePath as e:
            errs.append(f"PINNED-FILES: {e}")
        except OSError:
            errs.append(f"PINNED-FILES: {rel} is missing")
    if set(PINNED) != set(PIN_PATHS):
        errs.append("PINNED-FILES: the pinned set differs from PIN_PATHS (run: kafka_conf.py pin .)")
    for rel, allowed in FILESETS.items():
        try:
            names = os.listdir(_safe(root, f"kafka/{rel}", want_dir=True))
        except UnsafePath as e:
            errs.append(f"MOUNT: {e}")
            continue
        for f in sorted(set(names) - allowed):
            errs.append(f"MOUNT: kafka/{rel}/{f} is not an allowed file of that directory")
    return errs


def pin(root):
    body = "PINNED = {\n"
    for rel in PIN_PATHS:
        c = _read(root, rel)
        assert "'''" not in c, rel
        body += f"    {rel!r}: r'''" + c + "''',\n"
    body += "}\n"
    t = _read(root, "scripts/kafka_conf.py")
    a, b = t.index("# BEGIN PINNED"), t.index("# END PINNED")
    _write(root, "scripts/kafka_conf.py", t[:a] + "# BEGIN PINNED\n" + body + t[b:])


def verify(root):
    try:
        data = load(f"{root}/kafka/conf/values.yaml")
    except Exception as e:  # noqa: BLE001 - any load problem is one RED line
        return [f"CONF-LOAD: {e}"]
    errs = rules(data) + compose_errs(root) + mount_errs(root)
    for role in ROLES:
        try:
            have = _read(root, f"kafka/conf/{FILES[role]}")
        except OSError:
            errs.append(f"CONF-GEN: {FILES[role]} is missing")
            continue
        if have != render(data[role]):
            errs.append(f"CONF-GEN: {FILES[role]} differs from what values.yaml renders (regenerate: kafka_conf.py write)")
    return errs


def _main(a):
    if len(a) >= 3 and a[1] == "render":
        sys.stdout.write(render(load(a[2])[a[3]]))
        return 0
    if len(a) >= 4 and a[1] == "write":
        d = load(a[2])
        for r in ROLES:
            _write(a[3], FILES[r], render(d[r]))
        return 0
    if len(a) >= 3 and a[1] == "pin":
        pin(a[2])
        return 0
    if len(a) >= 3 and a[1] == "verify":
        errs = verify(a[2])
        for e in errs:
            print("FAIL " + e)
        print("kafka_conf: " + (f"FAIL {len(errs)}" if errs else "ok"))
        return 1 if errs else 0
    print(__doc__, file=sys.stderr)
    return 2


def main(a):
    try:
        return _main(a)
    except UnsafePath as e:
        print(f"kafka_conf: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
