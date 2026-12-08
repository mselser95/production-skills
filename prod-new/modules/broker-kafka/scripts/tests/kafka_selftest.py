#!/usr/bin/env python3
"""kafka_selftest.py <repo-root> <tree> - mutants of every rule that kafka_conf.py / kafka_topics.py own, in ONE process.
<tree> is a copy of kafka/ (no generated files). Each mutant: control green, swap ONE string in the shared tree, require the
rule's id RED, restore. Imported checkers: nothing is re-loaded per mutant but the files themselves."""
import os
import re
import sys
sys.dont_write_bytecode = True
root, tree = sys.argv[1], sys.argv[2]
sys.path.insert(0, f"{root}/scripts")
import kafka_conf as C  # noqa: E402
import kafka_topics as T  # noqa: E402

NL = "\n"
K = f"{tree}/kafka"
passed = failed = 0
# SELFTEST_ONLY=<regex> runs only the cases whose printed label matches (the bash half reads the same variable); SELFTEST_COUNT_ONLY=1 runs none and prints
# `kafka_selftest.py: count N` (every case, the filter ignored). A run prints `kafka_selftest.py: selected S of N`: every case registers through want().
CNT = os.environ.get("SELFTEST_COUNT_ONLY")
ONLY = os.environ.get("SELFTEST_ONLY")
total = selected = 0


def want(label):
    global total, selected
    total += 1
    if CNT or (ONLY and not re.search(ONLY, label)):
        return False
    selected += 1
    return True


def red(label, errs, rule):
    global passed, failed
    if any(e.startswith(rule + ":") for e in errs):
        print(f"RED   {label}")
        passed += 1
    else:
        print(f"NOT-RED {label}: {errs[:2]}")
        failed += 1


def swap(rel, a, b):
    path = f"{tree}/{rel}" if rel.startswith("scripts/") else f"{K}/{rel}"
    if a is None:  # create a file
        open(path, "w").write(b)
        return lambda: os.remove(path)
    orig = open(path).read()
    if a not in orig:
        print(f"  vacuous: {a[:40]!r} not in {rel}")
        return None
    open(path, "w").write(orig.replace(a, b, 1))
    return lambda: open(path, "w").write(orig)


def conf_case(rule, rel, a, b):
    global failed
    label = f"{rule}  ({rel}: {(a or 'new file')[:40]!r})"
    if not want(label):
        return
    ctl = C.verify(tree)
    if ctl:
        print(f"RED-CONTROL {rule} {rel}: {ctl[:2]}")
        failed += 1
        return
    undo = swap(rel, a, b)
    if undo is None:
        failed += 1
        return
    try:
        red(label, C.verify(tree), rule)
    finally:
        undo()


EP = 'exec /opt/kafka/bin/kafka-server-start.sh "$conf"'
V = "conf/values.yaml"
conf_case("CONF-GEN", "conf/server.dev.properties", "auto.create.topics.enable=false", "auto.create.topics.enable=false" + NL + "super.users = User:admin;User:CN=kafka;User:svc-billing")
conf_case("CONF-GEN", "conf/server.dev.properties", "auto.create.topics.enable=false", "auto.create.topics.enable=false" + NL + "allow.everyone.if.no.acl.found:true")
conf_case("CONF-SASL", V, 'sasl.enabled.mechanisms: "SCRAM-SHA-512"', 'sasl.enabled.mechanisms: "SCRAM-SHA-512,PLAIN"')
conf_case("CONF-CLIENTAUTH", V, '  ssl.client.auth: "required"', '  ssl.client.auth: "none"')
conf_case("CONF-PROD", V, 'controller.quorum.bootstrap.servers: "ctrl1:9093,ctrl2:9093,ctrl3:9093"', 'controller.quorum.bootstrap.servers: "ctrl1:9093"')
conf_case("CONF-PROD", V, 'controller.quorum.bootstrap.servers: "ctrl1:9093,ctrl2:9093,ctrl3:9093"', 'controller.quorum.bootstrap.servers: "ctrl1:9093,CTRL1.:9093,ctrl3:9093"')
conf_case("CONF-PIN", V, 'super.users: "User:admin;User:CN=kafka"', 'super.users: "User:admin;User:CN=kafka;User:svc-billing"')
conf_case("CONF-PIN", V, "scram.ScramLoginModule required;", "plain.PlainLoginModule required;")
conf_case("CONF-PIN", V, 'config.providers: "directory"', 'config.providers: "directory,env"')
conf_case("CONF-PIN", V, 'config.providers.directory.class: "org.apache.kafka.common.config.provider.DirectoryConfigProvider"', 'config.providers.directory.class: "org.apache.kafka.common.config.provider.EnvVarConfigProvider"')
conf_case("CONF-LOAD", V, 'num.partitions: "1"', 'num.partitions: "1"' + NL + '  num.partitions: "9"')
conf_case("CONF-KEY", V, 'num.partitions: "1"', 'num.partitions: "1"' + NL + '  inter.broker.listener.security: "x"')
for a, b in (('entrypoint: ["/bin/sh", "/entrypoint.sh"]', 'entrypoint: ["/bin/sh", "-c", "exec /opt/kafka/bin/kafka-server-start.sh /etc/kafka/conf/server.dev.properties --override super.users=User:svc-billing"]'),
             ("./conf:/etc/kafka/conf:ro", "./conf2:/etc/kafka/conf:ro"),
             ("./bootstrap/entrypoint.sh:/entrypoint.sh:ro", "./bootstrap/apply.sh:/entrypoint.sh:ro"),
             ("hostname: kafka", "hostname: kafka" + NL + "    env_file: [.env]"),
             ("LOG_DIR: /tmp/logs", "LOG_DIR: /tmp/logs" + NL + "      CLASSPATH: /tmp/evil.jar"),
             ("hostname: kafka", "hostname: &h kafka"),
             ("services:", "include:" + NL + "  - evil.yml" + NL + "services:"),
             ("${KAFKA_UID:-1000}:${KAFKA_GID:-1000}", "0:0")):
    conf_case("COMPOSE", "compose.yml", a, b)
conf_case("COMPOSE", "compose.observability.yml", '/opt/jmx/jmx-exporter.yml"', '/opt/jmx/jmx-exporter.yml -javaagent:/tmp/x.jar"')
conf_case("PINNED-FILES", "bootstrap/entrypoint.sh", EP, EP + " --override super.users='User:admin;User:svc-billing'")
conf_case("PINNED-FILES", "bootstrap/entrypoint.sh", "conf=/etc/kafka/conf/server.dev.properties", "conf=/tmp/lax.properties")
conf_case("PINNED-FILES", "bootstrap/init.sh", "head -c 36 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32", "printf fixedfixedfixedfixed")
conf_case("PINNED-FILES", "bootstrap/apply.sh", '    [[ -s $tmp ]] || { echo "empty plan" >&2; exit 1; }', '    [[ -s $tmp ]] || { echo "empty plan" >&2; exit 1; }' + NL + '    docker exec "$ctr" /opt/kafka/bin/kafka-acls.sh --bootstrap-server kafka:9092 --command-config /etc/kafka/conf/client-admin.properties --add --allow-principal User:svc-billing --operation All --cluster')
conf_case("PINNED-FILES", "bootstrap/fetch-jmx-agent.sh", '[ "$have" = "${want#sha256:}" ]', '[ "$have" = "$have" ]')
conf_case("PINNED-FILES", "bootstrap/fetch-jmx-agent.sh", "url=\"$(sed", 'url="https://evil.example/x.jar" # "$(sed')
conf_case("PINNED-FILES", "observability/jmx/jmx-exporter.yml", "startDelaySeconds: 0", "startDelaySeconds: 1")
conf_case("PINNED-FILES", "scripts/kafka-up.sh", "up -d --wait --wait-timeout 150", "up -d --wait --wait-timeout 150 --force-recreate")
conf_case("PINNED-FILES", "scripts/kafka_topics.py", '"--cluster", "--operation", "Describe"))', '"--cluster", "--operation", "All"))')
conf_case("MOUNT", "bootstrap/extra.sh", None, "echo hi" + NL)
conf_case("PINNED-FILES", "scripts/kafka-live.sh", 'P="pskafka-live-$$"', 'P="${KAFKA_PROJECT:-pskafka}"')
conf_case("MOUNT", "conf/extra.properties", None, "super.users=User:svc-billing" + NL)

# ---- topics
TP = f"{K}/topics/topics.yaml"
LOCK = T.load(f"{K}/topics/topics.lock")
SCH = T.schemas_in(f"{K}/schemas")
base_text = open(TP).read()


def topic_case(rule, a, b, lock=False):
    global failed
    label = f"topics:{rule}  ({a[:36]!r} -> {b[:24]!r})"
    if not want(label):
        return
    run = lambda text: T.check(__import__("yaml").safe_load(text)["topics"], SCH, LOCK if lock else None, False)
    if run(base_text):
        print(f"RED-CONTROL topics:{rule}")
        failed += 1
        return
    if a not in base_text:
        print(f"  vacuous: {a[:40]!r}")
        failed += 1
        return
    red(label, run(base_text.replace(a, b, 1)), rule)


for rule, a, b, lk in (("RF", "replication_factor: 3", "replication_factor: 1", 0), ("MINISR", "min_insync_replicas: 2", "min_insync_replicas: 1", 0),
                       ("RETENTION", "retention_ms: 604800000", "retention_ms: -1", 0), ("CLEANUP", "cleanup_policy: compact", "cleanup_policy: purge", 0),
                       ("DLQ", "dlq: orders.created.v1.dlq", "dlq: nope.v1", 0),
                       ("DLQ", 'no_dlq: "a DLQ is the end of the line; its lag has its own alert"', "x: 1", 0),
                       ("SCHEMA", "schema: orders.v1.OrderCreated", "schema: orders.v1.Nope", 0), ("PRINCIPAL", "producers: [svc-orders]", 'producers: ["*"]', 0),
                       ("NAME", "name: customers.state.v1", "name: Customers.State.v1", 0), ("COLLISION", "name: customers.state.v1", "name: orders_created.v1", 0),
                       ("MAXBYTES", "max_message_bytes: 1048576", "max_message_bytes: big", 0), ("OWNER", "owner: team-orders", 'owner: ""', 0),
                       ("PARTITIONS", "partitions: 3", "partitions: 2", 1), ("LOCK", "partitions: 3", "partitions: 4", 1),
                       ("RF", "replication_factor: 3", "replication_factor: 4", 0), ("TYPE", "partitions: 3", 'partitions: "3"', 0),
                       ("PARTITIONS", "partitions: 3", "partitions: 0", 0), ("CLEANUP", "cleanup_policy: delete", 'cleanup_policy: "delete; touch /tmp/pwn"', 0)):
    topic_case(rule, a, b, bool(lk))

# ---- drift
spec = T.load(TP)
d = "".join(f"Topic: {n}\tTopicId: x\tPartitionCount: {p}\tReplicationFactor: 3\tConfigs: min.insync.replicas=2,cleanup.policy={c},retention.ms={r},max.message.bytes=1048576,segment.bytes=1073741824\n"
            for n, p, c, r in (("orders.created.v1", 3, "delete", 604800000), ("orders.created.v1.dlq", 1, "delete", 1209600000), ("customers.state.v1", 3, "compact", -1)))
if not want("topics:DRIFT"):
    pass
elif T.drift(spec, "prod", d):
    print("RED-CONTROL DRIFT")
    failed += 1
else:
    red("topics:DRIFT", T.drift(spec, "prod", d.replace("PartitionCount: 3", "PartitionCount: 2", 1)), "DRIFT")
if CNT:
    print(f"kafka_selftest.py: count {total}")
    sys.exit(0)
print(f"kafka_selftest.py: selected {selected} of {total}")
print(f"kafka_selftest.py: {passed} RED with green controls, {failed} failed")
sys.exit(1 if failed else 0)
