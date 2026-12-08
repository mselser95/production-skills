#!/usr/bin/env python3
"""probe.py [--endpoint URL] [--table NAME] [--dir DIR] [--out FILE] - the state of the table, its indexes and the migration ledger as Prometheus text. EMULATOR ONLY.

The series a module CAN produce and test: what DescribeTable, DescribeTimeToLive, DescribeContinuousBackups and the migration ledger say, compared with the
declared files (schemas/orders.table.json, migrations/). It reads only; it never writes and never scans (the ledger is read by GetItem per declared step, as
migrate.run does). The pure part is collect(read, ...): `read(op, payload)` is any callable returning the API's JSON, so the same rules run over a scripted fake in
the hermetic tests. main() binds it to ddb.call through retry.call_with_retry, which talks to the emulator only (ddb.ALLOWED_HOSTS): there is NO SigV4 client here, so
this file does not read the real service. A deployment that wants these series from the service feeds collect() a read bound to its own SDK client (README).

What the emulator reports, and what a series therefore means here (observed on DynamoDB Local 3.3.2; README "Probe series"):
  reported:    TableStatus, IndexStatus (CREATING is visible for about a second after the UpdateTable, longer with more data), ItemCount, TableSizeBytes, billing mode,
               key schema, index set, deletion protection, TTL status and attribute.
  NOT reported: point-in-time recovery (DescribeContinuousBackups is UnknownOperationException): its dynamodb_setting_reported is 0 and it has NO drift series, never a
               false 0. The service also refreshes ItemCount / TableSizeBytes only about every six hours: dashboard-only, never alerted.
Output is deterministic (sorted), one `# HELP` and `# TYPE` per family, and written whole to --out through a temp file and a rename (a textfile collector never reads half).
"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ddb import DdbError  # noqa: E402
import migrate  # noqa: E402
import retry  # noqa: E402

FAMILIES = (
    ("dynamodb_probe_up", "gauge", "1 when the probe read the table state, 0 when the read failed (the other series are then absent)"),
    ("dynamodb_probe_scrape_timestamp_seconds", "gauge", "unix time of the read"),
    ("dynamodb_table_present", "gauge", "1 when DescribeTable finds the declared table"),
    ("dynamodb_table_active", "gauge", "1 when the table is present and TableStatus is ACTIVE"),
    ("dynamodb_table_items", "gauge", "ItemCount of DescribeTable (the service refreshes it about every six hours)"),
    ("dynamodb_table_size_bytes", "gauge", "TableSizeBytes of DescribeTable (the service refreshes it about every six hours)"),
    ("dynamodb_index_active", "gauge", "1 when the index is ACTIVE, 0 when CREATING, UPDATING or DELETING; one series per live index"),
    ("dynamodb_setting_reported", "gauge", "1 when the endpoint reports the setting, 0 when it does not (point-in-time recovery on the emulator)"),
    ("dynamodb_setting_drift", "gauge", "1 when the live setting differs from the declared one (an index differs by name, key schema or projection); only for settings the endpoint reports"),
    ("dynamodb_migration_ledger_present", "gauge", "1 when the ledger table exists"),
    ("dynamodb_migration_steps", "gauge", "declared steps by ledger state: applied, pending (no row), started_live (lease running), started_expired (lease over, never released), released (failed, lease set to 0)"),
    ("dynamodb_migration_checksum_mismatch", "gauge", "applied steps whose recorded fingerprint differs from the step file and the files it applies (an edited history)"),
    ("dynamodb_migration_orphan_rows", "gauge", "ledger rows for a step number beyond the last step file (a deleted file)"),
)
SETTINGS = ("key_schema", "billing_mode", "indexes", "ttl", "deletion_protection", "point_in_time_recovery")
STEP_STATES = ("applied", "pending", "started_live", "started_expired", "released")


def _ix(g):
    """What makes an index the declared one: its name, key schema and projection (type and included attributes)."""
    pr = g.get("Projection", {})
    return (g["IndexName"], json.dumps(g.get("KeySchema"), sort_keys=True), pr.get("ProjectionType"), sorted(pr.get("NonKeyAttributes", [])))


def _enabled_ttl(d):
    return d.get("TimeToLiveStatus") in ("ENABLED", "ENABLING")


def collect(read, schema, steps, now):
    """Samples (name, labels, value) for the declared table `schema` and the declared `steps`; `read(op, payload)` answers like the API, raising DdbError on a service error."""
    table = schema["table_name"]
    lab = {"table": table}
    out = [("dynamodb_probe_up", {}, 1), ("dynamodb_probe_scrape_timestamp_seconds", {}, now)]
    try:
        d = read("DescribeTable", {"TableName": table})["Table"]
    except DdbError as e:
        if e.code != "ResourceNotFoundException":
            raise
        out.append(("dynamodb_table_present", lab, 0))
        out.append(("dynamodb_table_active", lab, 0))
        d = None
    if d is not None:
        out.append(("dynamodb_table_present", lab, 1))
        out.append(("dynamodb_table_active", lab, 1 if d.get("TableStatus") == "ACTIVE" else 0))
        out.append(("dynamodb_table_items", lab, d.get("ItemCount", 0)))
        out.append(("dynamodb_table_size_bytes", lab, d.get("TableSizeBytes", 0)))
        live = d.get("GlobalSecondaryIndexes", [])
        for g in live:
            out.append(("dynamodb_index_active", {"table": table, "index": g["IndexName"]}, 1 if g.get("IndexStatus", "ACTIVE") == "ACTIVE" else 0))
        reported = {"key_schema": True, "billing_mode": True, "indexes": True, "deletion_protection": True}
        drift = {"key_schema": d.get("KeySchema") != schema["key_schema"],
                 "billing_mode": d.get("BillingModeSummary", {}).get("BillingMode", "PROVISIONED") != schema["billing_mode"],
                 "indexes": sorted(map(_ix, live), key=str) != sorted(map(_ix, schema["global_secondary_indexes"]), key=str),
                 "deletion_protection": bool(d.get("DeletionProtectionEnabled", False)) != schema["deletion_protection"]}
        ttl = read("DescribeTimeToLive", {"TableName": table}).get("TimeToLiveDescription", {})
        reported["ttl"] = True
        want = schema["ttl"]
        drift["ttl"] = _enabled_ttl(ttl) != want["enabled"] or (want["enabled"] and ttl.get("AttributeName") != want["attribute"])
        try:
            pitr = read("DescribeContinuousBackups", {"TableName": table})["ContinuousBackupsDescription"]
            status = pitr.get("PointInTimeRecoveryDescription", {}).get("PointInTimeRecoveryStatus")
            reported["point_in_time_recovery"] = True
            drift["point_in_time_recovery"] = (status == "ENABLED") != schema["point_in_time_recovery"]
        except DdbError as e:
            if e.code != "UnknownOperationException":
                raise   # only "the emulator does not implement it" is a setting that is not reported; AccessDenied and the rest are a failed read
            reported["point_in_time_recovery"] = False
        for k in SETTINGS:
            out.append(("dynamodb_setting_reported", {"table": table, "setting": k}, 1 if reported[k] else 0))
            if reported[k]:
                out.append(("dynamodb_setting_drift", {"table": table, "setting": k}, 1 if drift[k] else 0))
    out.extend(_ledger(read, table, steps, now))
    return out


def _ledger(read, table, steps, now):
    name = table + migrate.LEDGER_SUFFIX
    lab = {"table": table}
    try:
        read("DescribeTable", {"TableName": name})
    except DdbError as e:
        if e.code != "ResourceNotFoundException":
            raise
        # no ledger: nothing was ever claimed, every declared step is pending
        return [("dynamodb_migration_ledger_present", lab, 0), *[("dynamodb_migration_steps", {"table": table, "state": k}, len(steps) if k == "pending" else 0) for k in STEP_STATES],
                ("dynamodb_migration_checksum_mismatch", lab, 0), ("dynamodb_migration_orphan_rows", lab, 0)]
    counts = {k: 0 for k in STEP_STATES}
    mismatch = 0
    for st in steps:
        rec = read("GetItem", {"TableName": name, "Key": {"step_id": {"S": st["step"]}}, "ConsistentRead": True}).get("Item")
        if not rec:
            counts["pending"] += 1
        elif rec["state"]["S"] == "APPLIED":
            counts["applied"] += 1
            if migrate._changed(rec, st):
                mismatch += 1
        else:
            lease = int(rec["lease_until"]["N"])
            counts["released" if lease == 0 else "started_live" if lease >= now else "started_expired"] += 1   # migrate._claim takes a step over when lease_until < now
    extra = read("GetItem", {"TableName": name, "Key": {"step_id": {"S": "%04d" % (len(steps) + 1)}}, "ConsistentRead": True}).get("Item")
    return [("dynamodb_migration_ledger_present", lab, 1), *[("dynamodb_migration_steps", {"table": table, "state": k}, counts[k]) for k in STEP_STATES],
            ("dynamodb_migration_checksum_mismatch", lab, mismatch), ("dynamodb_migration_orphan_rows", lab, 1 if extra else 0)]


def _esc(v):
    return str(v).replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


def render(samples):
    """Prometheus text format, families in FAMILIES order, series sorted by labels."""
    lines = []
    for fam, typ, help_ in FAMILIES:
        rows = sorted((tuple(sorted(l.items())), v) for n, l, v in samples if n == fam)
        if not rows:
            continue
        lines.append("# HELP %s %s" % (fam, help_))
        lines.append("# TYPE %s %s" % (fam, typ))
        for lbl, v in rows:
            lines.append("%s%s %s" % (fam, "{%s}" % ",".join('%s="%s"' % (k, _esc(x)) for k, x in lbl) if lbl else "", v))
    return "\n".join(lines) + "\n"


def probe(read, schema, steps, now):
    """The text of one scrape: collect(), or `dynamodb_probe_up 0` when the read failed (a failed read is a series, never a crash and never a stale file)."""
    try:
        return render(collect(read, schema, steps, now))
    except (DdbError, KeyError, ValueError, TypeError, migrate.MigrationError, *retry.TRANSPORT_ERRORS):   # a malformed ledger row or reply is a failed read too
        return render([("dynamodb_probe_up", {}, 0), ("dynamodb_probe_scrape_timestamp_seconds", {}, now)])


def reader(endpoint=None, send=None):
    """`read(op, payload)` over retry.call_with_retry for the four reads the probe makes (one literal call per operation: nothing else can be sent through it)."""
    kw = {"endpoint": endpoint, "send": send}

    def read(op, payload):
        if op == "DescribeTable":
            return retry.call_with_retry("DescribeTable", payload, **kw)
        if op == "DescribeTimeToLive":
            return retry.call_with_retry("DescribeTimeToLive", payload, **kw)
        if op == "DescribeContinuousBackups":
            return retry.call_with_retry("DescribeContinuousBackups", payload, **kw)
        if op == "GetItem":
            return retry.call_with_retry("GetItem", payload, **kw)
        raise ValueError("the probe reads only DescribeTable, DescribeTimeToLive, DescribeContinuousBackups and GetItem, not %s" % op)
    return read


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    endpoint, table, directory, out = None, None, os.path.join(here, "..", "migrations"), None
    i = 1
    while i < len(argv):
        if argv[i] in ("--endpoint", "--table", "--dir", "--out") and i + 1 < len(argv):
            v = argv[i + 1]
            if argv[i] == "--endpoint":
                endpoint = v
            elif argv[i] == "--table":
                table = v
            elif argv[i] == "--dir":
                directory = v
            else:
                out = v
            i += 2
        else:
            print("usage: probe.py [--endpoint URL] [--table NAME] [--dir DIR] [--out FILE]", file=sys.stderr)
            return 2
    with open(migrate.SCHEMA_PATH, encoding="utf-8") as f:
        schema = json.load(f)
    if table:
        schema["table_name"] = table
    try:
        steps = migrate.load_steps(directory)
    except migrate.MigrationError as e:
        print("FAILED: %s" % e, file=sys.stderr)
        return 1
    text = probe(reader(endpoint), schema, steps, int(time.time()))
    if out:
        tmp = out + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(tmp, out)
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
