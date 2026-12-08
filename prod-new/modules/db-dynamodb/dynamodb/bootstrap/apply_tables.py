#!/usr/bin/env python3
"""apply_tables.py [--endpoint URL] [--schema FILE] - idempotent create/update of the table definition against the EMULATOR.

Reads schemas/orders.table.json and brings the emulator to it:
  absent                      -> CreateTable (billing mode, GSI, deletion protection), then TTL, then point-in-time recovery
  present, same key schema    -> adds a missing GSI, sets TTL / deletion protection / PITR when they differ, else changes nothing
  present, different key schema -> REFUSED (exit 1): a key schema is immutable, a change is a new table plus a backfill
Prints one line per step: `create`, `update`, `unchanged`, or `emulator-ignored` for a setting the emulator does not apply.
The key design and billing rule live in the file; point-in-time recovery and deletion protection are CONTRACT here: the
emulator may accept or ignore them, only the service enforces them (README).
"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ddb import DdbError, call  # noqa: E402


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def settle(table, endpoint):
    """Wait until the table and every index are ACTIVE (the service takes seconds to minutes; the emulator is immediate)."""
    for _ in range(100):
        d = call("DescribeTable", {"TableName": table}, endpoint)["Table"]
        if d["TableStatus"] == "ACTIVE" and all(g.get("IndexStatus", "ACTIVE") == "ACTIVE" for g in d.get("GlobalSecondaryIndexes", [])):
            return d
        time.sleep(0.2)
    raise SystemExit("table %s did not become ACTIVE" % table)


def apply(schema, endpoint):
    name = schema["table_name"]
    steps = []
    try:
        cur = call("DescribeTable", {"TableName": name}, endpoint)["Table"]
    except DdbError as e:
        if e.code != "ResourceNotFoundException":
            raise
        cur = None
    if cur is None:
        req = {"TableName": name, "KeySchema": schema["key_schema"], "AttributeDefinitions": schema["attribute_definitions"],
               "BillingMode": schema["billing_mode"], "GlobalSecondaryIndexes": schema["global_secondary_indexes"],
               "DeletionProtectionEnabled": schema["deletion_protection"]}
        try:
            call("CreateTable", req, endpoint)
            steps.append("create table %s" % name)
        except DdbError as e:
            if e.code != "ResourceInUseException":
                raise   # another runner created it first: carry on and verify it below; anything else is real
            steps.append("table %s created by another runner" % name)
        cur = settle(name, endpoint)
    if cur["KeySchema"] != schema["key_schema"]:
        raise SystemExit("REFUSED: %s exists with another key schema %s; a key schema is immutable (new table + backfill)" % (name, cur["KeySchema"]))
    have = {g["IndexName"] for g in cur.get("GlobalSecondaryIndexes", [])}
    for g in schema["global_secondary_indexes"]:
        if g["IndexName"] not in have:
            call("UpdateTable", {"TableName": name, "AttributeDefinitions": schema["attribute_definitions"],
                                 "GlobalSecondaryIndexUpdates": [{"Create": g}]}, endpoint)
            steps.append("update add index %s" % g["IndexName"])
            settle(name, endpoint)
    if bool(cur.get("DeletionProtectionEnabled", False)) != schema["deletion_protection"]:
        call("UpdateTable", {"TableName": name, "DeletionProtectionEnabled": schema["deletion_protection"]}, endpoint)
        steps.append("update deletion protection %s" % schema["deletion_protection"])
    ttl = schema["ttl"]
    got = call("DescribeTimeToLive", {"TableName": name}, endpoint).get("TimeToLiveDescription", {})
    if got.get("TimeToLiveStatus") not in ("ENABLED", "ENABLING") or got.get("AttributeName") != ttl["attribute"]:
        call("UpdateTimeToLive", {"TableName": name, "TimeToLiveSpecification": {"Enabled": ttl["enabled"], "AttributeName": ttl["attribute"]}}, endpoint)
        steps.append("update ttl %s" % ttl["attribute"])
    try:
        pitr = call("DescribeContinuousBackups", {"TableName": name}, endpoint)["ContinuousBackupsDescription"]
        status = pitr.get("PointInTimeRecoveryDescription", {}).get("PointInTimeRecoveryStatus")
        if (status == "ENABLED") != schema["point_in_time_recovery"]:
            call("UpdateContinuousBackups", {"TableName": name, "PointInTimeRecoverySpecification": {"PointInTimeRecoveryEnabled": schema["point_in_time_recovery"]}}, endpoint)
            steps.append("update point-in-time recovery %s" % schema["point_in_time_recovery"])
    except DdbError as e:
        if e.code != "UnknownOperationException":
            raise   # only "the emulator does not implement it" is ignorable; AccessDenied, Validation, throttling are real
        steps.append("emulator-ignored point-in-time recovery (%s)" % e.code)
    return steps


def main(argv):
    endpoint = None
    schema_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "schemas", "orders.table.json")
    i = 1
    while i < len(argv):
        if argv[i] == "--endpoint" and i + 1 < len(argv):
            endpoint = argv[i + 1]; i += 2
        elif argv[i] == "--schema" and i + 1 < len(argv):
            schema_path = argv[i + 1]; i += 2
        else:
            print("usage: apply_tables.py [--endpoint URL] [--schema FILE]", file=sys.stderr); return 2
    steps = apply(load(schema_path), endpoint)
    for s in steps or ["unchanged"]:
        print(s)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
