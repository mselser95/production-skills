#!/usr/bin/env python3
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
