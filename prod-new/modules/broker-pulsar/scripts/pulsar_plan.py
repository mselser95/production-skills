#!/usr/bin/env python3
"""pulsar_plan.py - turn pulsar/namespaces/namespaces.json into the admin step's command list.

  plan <spec>        one `<kind>\\t<pulsar-admin args>` per line (kind: create | set)
  schemas <spec>     one `<persistent topic>\\t<schema file relative to pulsar/>` per line (upload commands: `schemas upload -f /tmp/schemas/<basename> <topic>`)
  app-roles <spec>   the role names that hold permissions (one per line)
  expect <spec> <namespace> <field>   the value the live broker must report for a namespace policy: retention_mb,
                     retention_min, quota_bytes, quota_age, quota_policy, ttl, perms (sorted JSON), dedup

Flags verified against `bin/pulsar-admin <group> <cmd> --help` of the pinned image (4.2.5) and
https://pulsar.apache.org/docs/4.2.x/admin-api-namespaces/ (set-retention, set-backlog-quota, set-message-ttl).
Run with `python3 -I`: no environment, no cwd imports.
"""
import json
import sys


def load(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def plan(spec):
    out = []
    for t in spec.get("tenants", []):
        out.append(("create", f"tenants create {t['name']} --allowed-clusters {spec['cluster']}"))
    for ns in spec.get("namespaces", []):
        n = ns["name"]
        out.append(("create", f"namespaces create {n} --clusters {spec['cluster']}"))
        r, b = ns["retention"], ns["backlog_quota"]
        out.append(("set", f"namespaces set-retention --size {r['size']} --time {r['time']} {n}"))
        out.append(("set", f"namespaces set-backlog-quota --limit {b['size']} --policy {b['policy']} --type destination_storage {n}"))
        out.append(("set", f"namespaces set-backlog-quota --limitTime {b['age_seconds']} --policy {b['policy']} --type message_age {n}"))
        out.append(("set", f"namespaces set-message-ttl --messageTTL {ns['message_ttl_seconds']} {n}"))
        out.append(("set", f"namespaces set-deduplication {'--enable' if ns['deduplication'] else '--disable'} {n}"))
        s = ns["schema"]
        out.append(("set", f"namespaces set-schema-compatibility-strategy --compatibility {s['compatibility']} {n}"))
        out.append(("set", f"namespaces set-is-allow-auto-update-schema {'--enable' if s['auto_update'] else '--disable'} {n}"))
        out.append(("set", f"namespaces set-schema-validation-enforce {'--enable' if s['validation_enforce'] else '--disable'} {n}"))
        out.append(("set", f"namespaces set-auto-topic-creation --disable {n}"))
        for role, actions in ns["permissions"].items():
            out.append(("set", f"namespaces grant-permission --role {role} --actions {','.join(actions)} {n}"))
        for tp in ns["topics"]:
            fq = f"persistent://{n}/{tp['name']}"
            if tp["partitions"] > 0:
                out.append(("create", f"topics create-partitioned-topic --partitions {tp['partitions']} {fq}"))
            else:
                out.append(("create", f"topics create {fq}"))
    return out


def schemas(spec):
    out = []
    for ns in spec.get("namespaces", []):
        for tp in ns["topics"]:
            if tp.get("schema_file"):
                out.append((f"persistent://{ns['name']}/{tp['name']}", tp["schema_file"]))
    return out


def app_roles(spec):
    seen = []
    for ns in spec.get("namespaces", []):
        for role in ns["permissions"]:
            if role not in seen:
                seen.append(role)
    return seen


def _mb(size):
    return int(size[:-1]) * (1024 if size[-1] in "gG" else 1)


def expect(spec, name, field):
    ns = next(n for n in spec["namespaces"] if n["name"] == name)
    r, b = ns["retention"], ns["backlog_quota"]
    t = r["time"]
    table = {
        "retention_mb": _mb(r["size"]),
        "retention_min": int(t[:-1]) * (60 if t[-1] == "h" else 1),
        "quota_bytes": _mb(b["size"]) * 1024 * 1024,
        "quota_age": b["age_seconds"],
        "quota_policy": b["policy"],
        "ttl": ns["message_ttl_seconds"],
        "perms": json.dumps({k: sorted(v) for k, v in sorted(ns["permissions"].items())}, sort_keys=True),
        "dedup": str(ns["deduplication"]).lower(),
    }
    return table[field]


def main(argv):
    if argv[1:2] == ["expect"] and len(argv) == 5:
        print(expect(load(argv[2]), argv[3], argv[4]))
        return 0
    if len(argv) != 3 or argv[1] not in ("plan", "schemas", "app-roles"):
        print(__doc__, file=sys.stderr)
        return 2
    spec = load(argv[2])
    if argv[1] == "plan":
        for kind, cmd in plan(spec):
            print(f"{kind}\t{cmd}")
    elif argv[1] == "schemas":
        for topic, f in schemas(spec):
            print(f"{topic}\t{f}")
    else:
        for role in app_roles(spec):
            print(role)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
